--!strict
-- Runs a launcher's post-session report plug once after a session ends.
-- Expands `{home}` from the environment (`USERPROFILE` then `HOME`), passes
-- the session's reader events on stdin as JSON lines, and reads one JSON
-- object from stdout: `{ "models": ["<name>", ...] }` or `{}`. Any failure
-- returns an error reason rather than throwing, so a failing report plug
-- never fails the session.

local runtime = require("@runtime")
local types = require("./types")

export type ReportOptions = {
	-- Human-readable name for the report plug in failure messages.
	name: string?,
	-- Maximum seconds to wait for the report plug to exit.
	timeout: number?,
	cwd: string?,
	-- Environment lookup used to expand `{home}`; defaults to `runtime.env`.
	env: ((name: string) -> string?)?,
	-- Extra environment variables passed to the report process.
	processEnv: { [string]: string }?,
}

local report = {}

-- Default time limit for a report plug to finish, in seconds.
report.DEFAULT_TIMEOUT = 10

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "/+$", "") :: string
	return out
end

local function homeOf(env: ((name: string) -> string?)?): string?
	local lookup = env or runtime.env
	local home = lookup("USERPROFILE")
	if not home or home == "" then
		home = lookup("HOME")
	end
	if not home or home == "" then
		return nil
	end
	return normalizePath(home)
end

local function programOf(command: { string }): (string, { string })
	local program = command[1]
	if program == "lune" and runtime.name == "lune" then
		program = runtime.executable
	end
	local args: { string } = {}
	table.move(command, 2, #command, 1, args)
	return program, args
end

local function preview(text: string): string
	local clean = string.gsub(text, "[\r\n]+", " ")
	if #clean > 120 then
		return string.sub(clean, 1, 120) .. "..."
	end
	return clean
end

-- Encodes one reader event with JSON-array markers on list fields so empty
-- lists serialize as `[]` rather than `{}`.
local function encodeEvent(event: types.Event): string
	local raw = event :: any
	local copy: { [string]: any } = table.clone(raw)
	if raw.kind == "init" and typeof(raw.init) == "table" then
		local initCopy = table.clone(raw.init)
		for _, field in { "tools", "skills", "commands", "plugins", "builtins", "agents" } do
			if typeof(initCopy[field]) == "table" then
				initCopy[field] = runtime.jsonArray(initCopy[field])
			end
		end
		if typeof(initCopy.mcpServers) == "table" then
			initCopy.mcpServers = runtime.jsonArray(initCopy.mcpServers)
		end
		copy.init = initCopy
	elseif raw.kind == "call" and typeof(raw.paths) == "table" then
		copy.paths = runtime.jsonArray(raw.paths)
	elseif raw.kind == "plan" and typeof(raw.entries) == "table" then
		copy.entries = runtime.jsonArray(raw.entries)
	elseif raw.kind == "permission" and typeof(raw.paths) == "table" then
		copy.paths = runtime.jsonArray(raw.paths)
	elseif raw.kind == "done" then
		if typeof(raw.refusedCommands) == "table" then
			copy.refusedCommands = runtime.jsonArray(raw.refusedCommands)
		end
		if typeof(raw.refusedPaths) == "table" then
			copy.refusedPaths = runtime.jsonArray(raw.refusedPaths)
		end
	end
	return runtime.jsonEncode(copy)
end

local function encodeEvents(events: { types.Event }): string
	if #events == 0 then
		return ""
	end
	local lines: { string } = {}
	for _, event in events do
		table.insert(lines, encodeEvent(event))
	end
	return table.concat(lines, "\n") .. "\n"
end

local function expandHome(command: { string }, env: ((name: string) -> string?)?, label: string): ({ string }?, string?)
	local needsHome = false
	for _, part in command do
		if string.find(part, "{home}", 1, true) ~= nil then
			needsHome = true
			break
		end
	end
	local home: string? = nil
	if needsHome then
		home = homeOf(env)
		if not home then
			return nil, `report {label}: could not find the home folder (neither USERPROFILE nor HOME is set)`
		end
	end
	local out: { string } = {}
	for _, part in command do
		if home then
			table.insert(out, (string.gsub(part, "{home}", function()
				return home :: string
			end)))
		else
			table.insert(out, part)
		end
	end
	return out, nil
end

local function parseOutput(output: string, label: string): (types.Reported?, string?)
	local trimmed = string.match(output, "^%s*(.-)%s*$") or ""
	if trimmed == "" then
		return nil, `report {label} printed nothing`
	end
	if string.sub(trimmed, 1, 1) ~= "{" then
		return nil, `report {label} printed output that is not a JSON object: {preview(output)}`
	end
	local ok, decoded = pcall(runtime.jsonDecode, trimmed)
	if not ok or typeof(decoded) ~= "table" then
		return nil, `report {label} printed output that is not a JSON object: {preview(output)}`
	end
	local tbl = decoded :: { [any]: unknown }
	if next(tbl) ~= nil and tbl[1] ~= nil then
		return nil, `report {label} printed output that is not a JSON object: {preview(output)}`
	end
	if tbl.models == nil then
		return {}, nil
	end
	if typeof(tbl.models) ~= "table" then
		return nil, `report {label} printed invalid models: expected a JSON array of non-empty strings`
	end
	local rawModels = tbl.models :: { [any]: unknown }
	local count = 0
	for key in rawModels do
		if typeof(key) ~= "number" or key < 1 or key % 1 ~= 0 then
			return nil, `report {label} printed invalid models: expected a JSON array of non-empty strings`
		end
		count += 1
	end
	local models: { string } = {}
	local seen: { [string]: boolean } = {}
	for index = 1, count do
		local item = rawModels[index]
		if typeof(item) ~= "string" or item == "" then
			return nil, `report {label} printed invalid models[{index}]: expected a non-empty string`
		end
		if not seen[item] then
			seen[item] = true
			table.insert(models, item)
		end
	end
	if #models == 0 then
		return {}, nil
	end
	return { models = models }, nil
end

-- Runs `command` once with `events` written as JSON lines on stdin.
-- Returns `(reported, nil)` on exit 0 with valid JSON object output, or
-- `(nil, reason)` on any failure.
function report.run(command: { string }, events: { types.Event }, options: ReportOptions?): (types.Reported?, string?)
	local label = (options and options.name) or table.concat(command, " ")
	if #command == 0 then
		return nil, `report {label}: command is empty`
	end
	if runtime.lacks.spawn then
		return nil, `report {label}: {runtime.name} cannot run a report process ({runtime.lacks.spawn})`
	end
	local expanded, homeErr = expandHome(command, options and options.env, label)
	if not expanded then
		return nil, homeErr
	end
	local timeout = (options and options.timeout) or report.DEFAULT_TIMEOUT
	local program, args = programOf(expanded)
	local okSpawn, spawned = pcall(runtime.spawn, program, args, {
		cwd = options and options.cwd,
		env = options and options.processEnv,
	})
	if not okSpawn then
		return nil, `report {label} could not start: {tostring(spawned)}`
	end
	local child = spawned :: runtime.Child
	local timedOut = false
	local cancel = runtime.after(timeout, function()
		timedOut = true
		pcall(child.kill, child)
	end)
	local payload = encodeEvents(events)
	runtime.defer(function()
		if payload ~= "" then
			pcall(child.write, child, payload)
		end
		pcall(child.closeStdin, child)
	end)
	local lines: { string } = {}
	while true do
		local readOk, line = pcall(child.readLine, child)
		if not readOk or line == nil then
			break
		end
		table.insert(lines, line)
	end
	local waitOk, status = pcall(child.wait, child)
	cancel()
	if timedOut then
		return nil, `report {label} did not finish within {timeout} second(s)`
	end
	if not waitOk or typeof(status) ~= "table" then
		return nil, `report {label} failed while waiting to exit`
	end
	local exitStatus = status :: { ok: boolean, code: number }
	if not exitStatus.ok then
		return nil, `report {label} exited with {exitStatus.code}`
	end
	return parseOutput(table.concat(lines, "\n"), label)
end

return table.freeze(report)
