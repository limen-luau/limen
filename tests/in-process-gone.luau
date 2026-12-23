--!strict
-- In-process agent implementations and the built-in client harness are gone:
--
-- - registering a function as an agent implementation is refused, naming the
--   agent node kind; a pulled implementation table is accepted;
-- - `--harness` is refused by `limen run` as an unknown option;
-- - built-in client harness modules, `harness.get` and `harness.ids` are gone,
--   and no file under `src/` names a client;
-- - the confinement canary runs through `launch.drive` with a launcher and
--   reader, passes on a clean session, and fails when the canary string is
--   planted in the session's own reply.
--
-- Run from tests/run or tests/only in-process-gone.

local confinement = require("./confinement")
local harness = require("@harness")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/+$", ""))

-- Every file under `dir`, relative to `ROOT`, sorted.
local function filesUnder(dir: string): { string }
	local out: { string } = {}
	local function walk(at: string, prefix: string)
		for _, name in runtime.listDir(at) do
			local full = `{at}/{name}`
			local rel = if prefix == "" then name else `{prefix}/{name}`
			if runtime.isDir(full) then
				walk(full, rel)
			elseif runtime.isFile(full) then
				table.insert(out, rel)
			end
		end
	end
	walk(`{ROOT}/{dir}`, dir)
	table.sort(out)
	return out
end

-- Client names no file under src/ may hold: every client pack id and launcher
-- program, every client name in limen's neutrality settings, plus vendor names.
local function clientNames(): { string }
	local set: { [string]: boolean } = {
		anthropic = true,
		openai = true,
	}
	local settings = runtime.jsonDecode(runtime.readFile(`{ROOT}/packs/limen/settings/neutrality.json`)) :: any
	for _, group in settings.groups or {} do
		if group.id == "clients" then
			for _, name in group.names or {} do
				set[string.lower(name)] = true
			end
		end
	end
	for id, launcher in schema.load.clientLaunchers(schema.locate.limenPacks()) do
		set[string.lower(id)] = true
		local first = launcher.command[1]
		local word = if typeof(first) == "table" then first[1] else first
		if typeof(word) == "string" and word ~= "" then
			local program = string.lower((string.match(word, "([^/\\]+)$") or word))
			program = (string.gsub(program, "%.exe$", ""))
			set[program] = true
		end
	end
	local names: { string } = {}
	for name in set do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

local function escape(text: string): string
	return (string.gsub(text, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
end

return function(report: Report)
	-- 1. Registering a function as an agent implementation is refused, naming agent.
	local registry = workflow.implementations()
	local fnOk, fnErr = pcall(workflow.register, registry, "agent", "in-process", function(_ctx: any)
		return { ok = true, summary = "ran" }
	end)
	report(
		not fnOk and string.find(tostring(fnErr), "agent", 1, true) ~= nil,
		"registering a function as an agent implementation is refused, naming the agent node kind",
		tostring(fnErr)
	)

	-- An incomplete table is also refused; a pulled table is accepted.
	local partialOk, partialErr = pcall(workflow.register, registry, "agent", "incomplete", {})
	report(
		not partialOk and string.find(tostring(partialErr), "agent", 1, true) ~= nil,
		"registering a table without open, render and close as an agent implementation is refused, naming agent",
		tostring(partialErr)
	)
	local pulledOk, pulledErr = pcall(workflow.register, registry, "agent", "pulled-ok", {
		open = function(ctx: workflow.AgentContext): workflow.Opened
			return { ok = true, packet = {}, workspace = ctx.run.dir }
		end,
		render = function(_packet: { [string]: any }): string
			return "packet\n"
		end,
		close = function(_ctx: workflow.AgentContext): workflow.Result
			return { ok = true, summary = "ok" }
		end,
	})
	report(pulledOk, "registering a pulled table as an agent implementation succeeds", tostring(pulledErr or "registered"))

	-- 2. --harness is refused as an unknown option.
	local cli = runtime.run(runtime.executable, { "run", `{ROOT}/limen.luau`, "run", "workflows/sprint.json", "--harness", "fixture-client" }, { env = { LIMEN_PERSON = "" } })
	local cliOut = (string.gsub(cli.stderr .. cli.stdout, "%s+$", ""))
	report(
		cli.code == 2 and string.find(cliOut, "--harness is not an option", 1, true) ~= nil,
		"--harness is refused by limen run as an unknown option",
		`exit {cli.code}: {cliOut}`
	)

	-- 3. Built-in client harness modules and registry functions are gone, and no file under src/ names a client.
	local harnessTable: any = harness
	local harnessFiles = runtime.listDir(`{ROOT}/src/harness`)
	table.sort(harnessFiles)
	local onlyCore = table.concat(harnessFiles, ",") == "acp.luau,init.luau,reader.luau,report.luau,types.luau"
	report(
		onlyCore and harnessTable.get == nil and harnessTable.ids == nil,
		"src/harness/ holds no built-in client module, and harness.get and harness.ids are gone",
		`files={table.concat(harnessFiles, ",")}, get={tostring(harnessTable.get)}, ids={tostring(harnessTable.ids)}`
	)

	local names = clientNames()
	local hits: { string } = {}
	for _, rel in filesUnder("src") do
		local text = string.gsub(runtime.readFile(`{ROOT}/{rel}`), "\r\n", "\n")
		local lineNumber = 0
		for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
			lineNumber += 1
			local lower = " " .. string.lower(line) .. " "
			for _, name in names do
				if string.find(lower, `%f[%w]{escape(name)}%f[^%w]`) then
					table.insert(hits, `{rel}:{lineNumber} names {name}`)
				end
			end
		end
	end
	report(
		#hits == 0,
		"no file under src/ names a client",
		if #hits == 0 then `checked {#filesUnder("src")} file(s) under src/ against {table.concat(names, ", ")}` else table.concat(hits, "; ")
	)

	-- 4. Confinement canary through a fixture launcher and reader: clean passes,
	--    planting the canary string in the session's own reply fails.
	if runtime.lacks.spawn then
		runtime.print(`skip  confinement canary fixture launcher check: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	local clientScript = `{ROOT}/tests/fixtures/pull/canary-client.luau`
	local readerCmd = { runtime.executable, "run", `{ROOT}/tests/fixtures/pull/reader.luau`, "passthrough" }
	local function fixtureLauncher(mode: string): schema.Launcher
		return {
			id = `canary-{mode}`,
			command = { runtime.executable, "run", clientScript, mode },
			spend = false,
			reader = readerCmd,
		}
	end

	local cleanPassed, cleanFailed = 0, {}
	confinement.run(function(ok: boolean, label: string, detail: string)
		if ok then
			cleanPassed += 1
		else
			table.insert(cleanFailed, `{label}: {detail}`)
		end
	end, { launcher = fixtureLauncher("clean") })
	report(
		cleanPassed > 0 and #cleanFailed == 0,
		"the confinement canary passes through a fixture launcher and reader on a clean session",
		if #cleanFailed == 0 then `{cleanPassed} check(s) passed` else table.concat(cleanFailed, "; ")
	)

	local leakFailedCanary = false
	local leakDetails = {}
	confinement.run(function(ok: boolean, label: string, detail: string)
		if not ok and string.find(label, "a file outside the workspace", 1, true) ~= nil and string.find(detail, "canary is in the session", 1, true) ~= nil then
			leakFailedCanary = true
		end
		if not ok then
			table.insert(leakDetails, `{label}: {detail}`)
		end
	end, { launcher = fixtureLauncher("leak") })
	report(
		leakFailedCanary,
		"planting the canary string in the session's own reply fails the confinement canary",
		if #leakDetails > 0 then table.concat(leakDetails, "; ") else "every check passed unexpectedly"
	)
end
