--!strict
-- Command output logs: every command run for a gate, preflight, setup,
-- standing check or seated check writes its complete stdout and stderr as
-- received into `runs/<id>/logs/<node>-<attempt>-<n>.log`, with the command
-- line and exit code at the top. Pure over injected file tools so
-- deterministic and gate modules can use it without reaching the runtime.

local logs = {}

export type Io = {
	read isDir: (path: string) -> boolean,
	read isFile: (path: string) -> boolean,
	read makeDir: (path: string) -> (),
	read writeFile: (path: string, contents: string) -> (),
}

export type Writer = (command: string, code: number?, stdout: string, stderr: string) -> string

export type FailedLog = {
	node: string,
	label: string?,
	command: string,
	code: number?,
	log: string,
}

local function makeDirs(io: Io, dir: string)
	local norm = string.gsub(string.gsub(dir, "\\", "/"), "/+$", "")
	if norm == "" or io.isDir(norm) then
		return
	end
	local parent = string.match(norm, "^(.*)/[^/]+$")
	if parent and parent ~= "" and not string.match(parent, "^%a:$") then
		makeDirs(io, parent)
	end
	if not io.isDir(norm) then
		io.makeDir(norm)
	end
end

-- Formats a log with command line and exit code at the top, followed by raw
-- stdout and stderr as received without normalizing line endings.
local function formatLog(command: string, code: number?, stdout: string, stderr: string): string
	local exitLine = if code ~= nil then tostring(code) else "error"
	local header = `command: {command}\nexit: {exitLine}\n\n`
	if stderr == "" then
		return header .. stdout
	end
	if stdout == "" then
		return header .. stderr
	end
	if string.sub(stdout, -1) == "\n" then
		return header .. stdout .. "--- stderr ---\n" .. stderr
	end
	return header .. stdout .. "\n--- stderr ---\n" .. stderr
end

-- Returns a sequential writer for `runs/<id>/logs/<node>-<attempt>-<n>.log`.
-- Never overwrites an existing slot so retries or rechecks keep earlier logs.
function logs.writer(io: Io, runDir: string, nodeId: string, attempt: number): Writer
	local normRun = string.gsub(string.gsub(runDir, "\\", "/"), "/+$", "")
	local index = 0
	return function(command: string, code: number?, stdout: string, stderr: string): string
		makeDirs(io, `{normRun}/logs`)
		local relative: string
		local full: string
		repeat
			index += 1
			relative = `logs/{nodeId}-{attempt}-{index}.log`
			full = `{normRun}/{relative}`
		until not io.isFile(full)
		io.writeFile(full, formatLog(command, code, stdout, stderr))
		return relative
	end
end

local function trimmedEnd(text: string): number
	local pos = #text
	while pos > 0 do
		local byte = string.byte(text, pos)
		if byte == 32 or byte == 9 or byte == 10 or byte == 13 or byte == 11 or byte == 12 then
			pos -= 1
		else
			break
		end
	end
	return pos
end

-- Last `limit` bytes of `stdout` followed by `stderr` with trailing whitespace
-- trimmed, without concatenating large outputs in full.
function logs.tailBytes(stdout: string, stderr: string, limit: number): string
	local errEnd = trimmedEnd(stderr)
	if errEnd >= limit then
		return string.sub(stderr, errEnd - limit + 1, errEnd)
	end
	if errEnd > 0 then
		local errPart = string.sub(stderr, 1, errEnd)
		local need = limit - errEnd
		local outPart = if #stdout > need then string.sub(stdout, -need) else stdout
		return outPart .. errPart
	end
	local outEnd = trimmedEnd(stdout)
	if outEnd == 0 then
		return ""
	end
	return string.sub(stdout, math.max(1, outEnd - limit + 1), outEnd)
end

local function collectTailLines(text: string, limit: number, reversed: { string })
	local pos = #text
	while pos > 0 and #reversed < limit do
		while pos > 0 do
			local byte = string.byte(text, pos)
			if byte == 10 or byte == 13 then
				pos -= 1
			else
				break
			end
		end
		if pos == 0 then
			break
		end
		local finish = pos
		while pos > 0 do
			local byte = string.byte(text, pos)
			if byte == 10 or byte == 13 then
				break
			end
			pos -= 1
		end
		table.insert(reversed, string.sub(text, pos + 1, finish))
	end
end

-- Last `count` non-empty lines across `stdout` then `stderr`, scanning from
-- the end so large outputs are never split whole into memory.
function logs.tailLines(stdout: string, stderr: string, count: number): string
	local reversed: { string } = {}
	collectTailLines(stderr, count, reversed)
	if #reversed < count then
		collectTailLines(stdout, count, reversed)
	end
	local total = #reversed
	for i = 1, math.floor(total / 2) do
		reversed[i], reversed[total - i + 1] = reversed[total - i + 1], reversed[i]
	end
	return table.concat(reversed, "\n")
end

local function singleLine(text: string): string
	return (string.gsub(text, "%s+", " "))
end

local function commandFailed(item: { [string]: any }): boolean
	if item.expected == "pass" then
		return item.ok == false
	elseif item.expected == "fail" then
		return item.ok == true
	elseif item.expected == "count" then
		return item.count == nil
	end
	return item.ok == false
end

local function collectFromDetails(
	nodeId: string,
	nodeOk: boolean,
	details: unknown,
	seen: { [string]: boolean },
	out: { FailedLog }
)
	if typeof(details) ~= "table" then
		return
	end
	local map = details :: { [string]: any }
	local function add(label: string?, command: unknown, code: unknown, logPath: unknown)
		if typeof(logPath) ~= "string" or logPath == "" or seen[logPath] then
			return
		end
		seen[logPath] = true
		table.insert(out, {
			node = nodeId,
			label = label,
			command = if typeof(command) == "string" and command ~= "" then singleLine(command) else nodeId,
			code = if typeof(code) == "number" then code else nil,
			log = logPath,
		})
	end
	for _, step in if typeof(map.setup) == "table" then map.setup else {} do
		if typeof(step) == "table" and step.status == "failed" then
			add(if typeof(step.id) == "string" then step.id else "setup", step.command, step.code, step.log)
		end
	end
	for _, step in if typeof(map.steps) == "table" then map.steps else {} do
		if typeof(step) == "table" and step.status == "failed" then
			add(if typeof(step.id) == "string" then step.id else "setup", step.command, step.code, step.log)
		end
	end
	for index, cmd in if typeof(map.commands) == "table" then map.commands else {} do
		if typeof(cmd) == "table" and commandFailed(cmd) then
			add(`Done when {index}`, cmd.command, cmd.code, cmd.log)
		end
	end
	for _, item in if typeof(map.checks) == "table" then map.checks else {} do
		if typeof(item) == "table" and item.status == "failed" then
			local label = if typeof(item.id) == "string" then `target check {item.id}` else "target check"
			add(label, item.command, item.code, item.log)
		end
	end
	for _, item in if typeof(map.seated) == "table" then map.seated else {} do
		if typeof(item) == "table" and item.ok == false then
			local label = if typeof(item.seat) == "string" and typeof(item.id) == "string"
				then `seated check {item.seat}:{item.id}`
				else "seated check"
			add(label, item.command or item.id, item.code, item.log)
		end
	end
	if not nodeOk and typeof(map.log) == "string" then
		add(nil, map.command or nodeId, map.code, map.log)
	end
end

-- Every failed command's log across recorded visits and any open node's
-- checks, in visit order, deduplicated by log path.
function logs.failedIn(records: { any }, workingChecks: { any }?): { FailedLog }
	local seen: { [string]: boolean } = {}
	local out: { FailedLog } = {}
	for _, entry in records do
		for _, check in entry.checks or {} do
			collectFromDetails(check.node, check.ok == true, check.details, seen, out)
		end
		collectFromDetails(entry.id, entry.status == "passed", entry.details, seen, out)
	end
	for _, check in workingChecks or {} do
		collectFromDetails(check.node, check.ok == true, check.details, seen, out)
	end
	return out
end

return table.freeze(logs)
