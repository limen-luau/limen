--!strict
-- The Antigravity CLI client pack: its launcher template (hardened and bare,
-- with and without wall time, quoting and chaining rules), its upward files,
-- its program refusal in deterministic tools, and its reader process on
-- recorded stream-json sessions (run, refused, timed out, unstarted, scratch).
--
-- Run from tests/run. No client is started but the fixture's.

local fixtures = require("../../tests/fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local regex = require("../../tests/fixtures/regex")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("../../tests/fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local PULL = `{ROOT}/tests/fixtures/pull`
local FIXTURES = `{ROOT}/packs/antigravity/fixtures`

local function events(readerCommand: { string }, file: string): { harness.Event }
	local reader, openErr = harness.openReader(readerCommand)
	if not reader then
		error(openErr :: string)
	end
	local found: { harness.Event } = {}
	for line in string.gmatch(runtime.readFile(`{FIXTURES}/{file}`), "[^\r\n]+") do
		local produced, readErr = reader:read(line)
		if readErr then
			reader:close()
			error(readErr)
		end
		for _, event in produced :: { harness.Event } do
			table.insert(found, event)
		end
	end
	reader:close()
	return found
end

local function doneOf(readerCommand: { string }, lines: { string }): any
	local reader, openErr = harness.openReader(readerCommand)
	if not reader then
		error(openErr :: string)
	end
	local done: any = nil
	for _, line in lines do
		local found, readErr = reader:read(line)
		if readErr then
			reader:close()
			error(readErr)
		end
		for _, event in found :: { harness.Event } do
			if event.kind == "done" then
				done = event
			end
		end
	end
	reader:close()
	return done
end

local function first(found: { harness.Event }, kind: string): any
	for _, event in found do
		if event.kind == kind then
			return event
		end
	end
	return nil
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function back(path: string): string
	return (string.gsub(path, "/", "\\"))
end

return function(report: Report)
	local agyPack = schema.load.pack(`{ROOT}/packs/antigravity`, { person = false })
	local agy = agyPack and agyPack.launchers.antigravity
	local readerExpanded = agy ~= nil
		and agy.reader ~= nil
		and agy.reader[1] == "lune"
		and agy.reader[2] == "run"
		and string.find(agy.reader[3] or "", "/packs/antigravity/reader.luau", 1, true) ~= nil
		and string.find(agy.reader[3] or "", "{pack}", 1, true) == nil
	local reportExpanded = agy ~= nil
		and agy.report ~= nil
		and agy.report[1] == "lune"
		and agy.report[2] == "run"
		and string.find(agy.report[3] or "", "/packs/antigravity/report.luau", 1, true) ~= nil
		and string.find(agy.report[3] or "", "{pack}", 1, true) == nil
		and agy.report[4] == "{home}"
	report(
		agy ~= nil and agy.spend == false and readerExpanded and reportExpanded and agy.matches == "regex",
		"the antigravity client pack holds an Antigravity CLI launcher that reports no spend, names its reader and report with {pack} expanded, and matches allowed commands by regular expression",
		if agy then `{agy.id} ({table.concat(agy.reader or {}, " ")}; {table.concat(agy.report or {}, " ")})` else "missing"
	)
	if not agy then
		return
	end

	-- Second launcher: antigravity-acp over ACP.
	do
		local agyAcp = agyPack and agyPack.launchers["antigravity-acp"]
		local lookedUp, lookupIssues = schema.load.clientLauncher(`{ROOT}/packs`, "antigravity-acp")
		local allClient = schema.load.clientLaunchers(`{ROOT}/packs`)
		local acpReportExpanded = agyAcp ~= nil
			and agyAcp.report ~= nil
			and agyAcp.report[1] == "lune"
			and agyAcp.report[2] == "run"
			and string.find(agyAcp.report[3] or "", "/packs/antigravity/report.luau", 1, true) ~= nil
			and agyAcp.report[4] == "{home}"
		report(
			agyAcp ~= nil
				and agyAcp.protocol == "acp"
				and #agyAcp.command == 2
				and agyAcp.command[1] == "agy"
				and agyAcp.command[2] == "acp"
				and agyAcp.spend == false
				and agyAcp.slashes == "either"
				and agyAcp.reader == nil
				and acpReportExpanded
				and agyAcp.config == "~/.gemini"
				and lookedUp ~= nil
				and #lookupIssues == 0
				and lookedUp.id == "antigravity-acp"
				and allClient["antigravity-acp"] ~= nil,
			"the antigravity client pack also declares antigravity-acp running agy acp over ACP, discoverable as a client launcher",
			if agyAcp then `{agyAcp.id}: protocol={tostring(agyAcp.protocol)}, cmd={table.concat(agyAcp.command :: any, " ")}` else "missing"
		)
	end

	-- Forbidden program: deterministic tools refuse agy.
	do
		local programs = harness.programs()
		local tools = workflow.tools(function(_line: string) end)
		local ok, err = pcall(tools.run, "agy", { "--version" }, nil)
		report(
			programs.agy == true and not ok and string.find(tostring(err), "may not start", 1, true) ~= nil,
			"harness.programs() includes agy and deterministic tools refuse it",
			tostring(err)
		)
	end

	-- The template, hardened and bare, with and without a wall time.
	local allowed = { "lune run build.luau", "lune run limen work done /r *", 'lune run limen notes for t.json "*" --checkout c' }
	local values: launch.Values = { prompt = "PROMPT", workspace = "/w", run = "/r", allow = allowed, model = "gemini-4-neon-medium", seconds = 600 }
	local program, hardened = launch.argv(agy, values)
	local _, bare = launch.argv(agy, values, true)
	local untimed = table.clone(values)
	untimed.seconds = nil
	local _, noLimit = launch.argv(agy, untimed)
	local joined = table.concat(hardened, " ")
	local settings = hardened[#hardened]
	local ok, decoded = pcall(runtime.jsonDecode, settings)
	local rules = if ok and typeof(decoded) == "table" then table.concat((decoded :: any).permissions.allow, " | ") else settings
	report(
		program == "agy"
			and string.find(joined, "-p PROMPT --model gemini-4-neon-medium --output-format stream-json --disable-slash-commands --print-timeout 600s --mode accept-edits --settings ", 1, true) == 1
			and string.find(joined, "dangerously", 1, true) == nil
			and string.find(table.concat(noLimit, " "), "print-timeout", 1, true) == nil,
		"its template runs headless in accept-edits mode with stream-json, its own time limit the node's wall time when there is one, and never skips its permissions when hardened",
		joined
	)
	local any = launch.ANYTHING
	report(
		rules
			== "command(regex:^(& )?lune run build\\.luau$)"
				.. ` | command(regex:^(& )?lune run limen work done ("[/\\\\]r"|'[/\\\\]r'|[/\\\\]r) {any}$)`
				.. ` | command(regex:^(& )?lune run limen notes for t\\.json "?{any}"? --checkout c$)`,
		"its hardening allows each allowed command whole, as a PowerShell call too, its text literal, its slashes either way, each path it names bare or in quotes, its other quotes optional, and each * a run that cannot chain another command, inside one settings object",
		rules
	)
	local chaining = 0
	for _, char in { ";", "&", "|", "$", "(", ")", "`", "\\n" } do
		if string.find(any, char, 1, true) then
			chaining += 1
		end
	end
	report(
		string.sub(any, 1, 2) == "[^" and chaining == 8,
		"a * matches no character that ends a command, chains one, or substitutes one into it",
		any
	)
	report(
		table.concat(bare, " ") == "-p PROMPT --model gemini-4-neon-medium --output-format stream-json --disable-slash-commands --print-timeout 600s --dangerously-skip-permissions",
		"without its hardening it skips every permission instead, so a bare client still works unattended",
		table.concat(bare, " ")
	)
	local upward = {}
	for _, entry in agy.upward or {} do
		table.insert(upward, entry.name)
	end
	report(
		table.concat(upward, " ") == "AGENTS.md GEMINI.md .agents .agent" and agy.config == "~/.gemini",
		"what it reads from above its workspace, found by experiment, is named, so a workspace under any of them is refused",
		table.concat(upward, " ")
	)
	local description = agy.description or ""
	report(
		string.find(description, "not what confines it", 1, true) ~= nil and string.find(description, "gates are the boundary", 1, true) ~= nil,
		"its description says skipping permissions is the mechanism and the gates the boundary",
		description
	)

	-- Quoting and chaining against the Antigravity launcher's regex rules.
	do
		local LIMEN = "C:/Users/someone/limen/limen.luau"
		local RUN = "C:/Users/someone/limen/runs/20261126T190825Z-3efcd3"
		local SHOW = `lune run {LIMEN} work show {RUN}`
		local DONE = `lune run {LIMEN} work done {RUN}`
		local FILES = `lune run {LIMEN} work files {RUN}`
		local _, qArgs = launch.argv(agy, { prompt = "PROMPT", workspace = "/w", run = RUN, allow = { SHOW, DONE, `{DONE} *`, FILES, `{FILES} *` } })
		local qRules: { string } = (runtime.jsonDecode(qArgs[#qArgs]) :: any).permissions.allow
		local function matches(command: string): boolean
			for _, rule in qRules do
				if regex.matches(regex.inside(rule), command) then
					return true
				end
			end
			return false
		end
		report(
			matches(SHOW)
				and matches(`& {SHOW}`)
				and matches(`lune run "{back(LIMEN)}" work show "{back(RUN)}"`)
				and matches(`lune run '{back(LIMEN)}' work show '{back(RUN)}'`)
				and not matches(`{SHOW}; Set-Content -Path chained.txt -Value x`),
			"the Antigravity launcher's regex allow rules accept bare and quoted paths with either slash and refuse chained commands",
			`{#qRules} rule(s)`
		)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  the Antigravity reader process and self-timing client: {runtime.name} cannot run a reader or stop a client it starts, so this runs on Lune`)
		return
	end

	-- The reader, run as a process, on what the client printed.
	local readerCmd = agy.reader :: { string }
	local ran = events(readerCmd, "stream.jsonl")
	local init = first(ran, "init")
	local call = first(ran, "call")
	local done = first(ran, "done")
	report(
		init ~= nil
			and #init.init.tools == 60
			and init.init.mcpServers == nil
			and init.init.model == nil
			and init.init.session == "00000000-0000-0000-0000-000000000001"
			and init.init.cwd == "C:\\work\\example",
		"the reader takes the session's tools, conversation id, and directory from its init, and leaves its MCP servers and model unreported when the stream omits them",
		if init then `{#init.init.tools} tools in {init.init.cwd}; session={tostring(init.init.session)}; model={tostring(init.init.model)}` else "no init"
	)
	local scratches: { string } = {}
	local others = 0
	for _, event in ran do
		if event.kind == "scratch" then
			table.insert(scratches, event.path)
		else
			others += 1
		end
	end
	report(
		call ~= nil and call.tool == "run_command" and call.input.command == "echo hello > out.txt" and others == 6,
		"a tool call is read once, its command line under the name the paths gate reads",
		if call then `{call.tool}: {tostring(call.input.command)}; {others} event(s)` else "no call"
	)
	report(
		#scratches == 1 and string.match(scratches[1], "^~/%.gemini/antigravity%-cli/brain/[%w%-]+$") ~= nil,
		"the reader reports the conversation's own folder once",
		table.concat(scratches, ", ")
	)
	report(
		done ~= nil and done.ok and done.turns == 1 and done.cost == 0 and done.output == "done\n" and done.timedOut == nil,
		"the end is read as a success with the turns the client counted, its response as the output, and no spend",
		if done then `{done.turns} turn(s), {runtime.jsonEncode(done.output)}` else "no end"
	)
	local refused = events(readerCmd, "refused.jsonl")
	local refusedEnd = first(refused, "done")
	local failed = nil
	for _, event in refused do
		if event.kind == "result" and event.isError then
			failed = event
		end
	end
	local readCall = first(refused, "call")
	report(
		readCall ~= nil
			and readCall.tool == "read_file"
			and readCall.paths[1] == "C:\\work\\example\\notes\\a.md"
			and failed ~= nil
			and string.find(failed.text, "denied permission", 1, true) ~= nil
			and refusedEnd ~= nil
			and not refusedEnd.ok
			and refusedEnd.interrupted == nil
			and refusedEnd.refused == true
			and string.find(refusedEnd.reason or "", "refused a command", 1, true) ~= nil
			and string.find(refusedEnd.reason or "", "Get-ChildItem -Path notes", 1, true) ~= nil
			and typeof(refusedEnd.refusedCommands) == "table"
			and #refusedEnd.refusedCommands == 1
			and refusedEnd.refusedCommands[1] == "Get-ChildItem -Path notes"
			and refusedEnd.refusedPaths == nil,
		"a session refused a command it was not allowed ends unsuccessful, naming the command, though the client calls it a success, and is not marked interrupted",
		if refusedEnd then tostring(refusedEnd.reason) else "no end"
	)

	-- Refused commands and paths: collected from tool errors, capped at three
	-- plus a count in the summary, and tolerant when no such errors appear.
	do
		local mixed = doneOf(readerCmd, {
			'{"event":"step_update","step_update":{"conversation_id":"c","step_index":1,"step_type":"tool","state":"ERROR","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"& lune run tests\\\\only antigravity"},"error":{"type":"TOOL_ERROR","message":"permission check failed for unsandboxed \\"& lune run tests\\\\only antigravity\\": user denied permission to run command"}}}}',
			'{"event":"step_update","step_update":{"conversation_id":"c","step_index":2,"step_type":"tool","state":"ERROR","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"C:\\\\outside\\\\secret.txt"},"error":{"type":"TOOL_ERROR","message":"permission check failed for read_file \\"C:\\\\outside\\\\secret.txt\\": user denied permission to read file"}}}}',
			'{"event":"result","result":{"status":"SUCCESS","response":"","num_turns":1,"denied_actions":[{"action":"command"}]}}',
		})
		report(
			mixed ~= nil
				and not mixed.ok
				and mixed.refused == true
				and typeof(mixed.refusedCommands) == "table"
				and #mixed.refusedCommands == 1
				and mixed.refusedCommands[1] == "& lune run tests\\only antigravity"
				and typeof(mixed.refusedPaths) == "table"
				and #mixed.refusedPaths == 1
				and mixed.refusedPaths[1] == "C:\\outside\\secret.txt"
				and string.find(mixed.reason or "", "& lune run tests\\only antigravity", 1, true) ~= nil
				and string.find(mixed.reason or "", "read `C:\\outside\\secret.txt`", 1, true) ~= nil,
			"the reader collects both refused commands and refused read_file paths and names them in the failure reason",
			if mixed then tostring(mixed.reason) else "no end"
		)

		local many = doneOf(readerCmd, {
			'{"event":"step_update","step_update":{"conversation_id":"c","step_index":1,"step_type":"tool","state":"ERROR","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"cmd-1"},"error":{"type":"TOOL_ERROR","message":"permission check failed for unsandboxed \\"cmd-1\\": denied"}}}}',
			'{"event":"step_update","step_update":{"conversation_id":"c","step_index":2,"step_type":"tool","state":"ERROR","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"cmd-2"},"error":{"type":"TOOL_ERROR","message":"permission check failed for unsandboxed \\"cmd-2\\": denied"}}}}',
			'{"event":"step_update","step_update":{"conversation_id":"c","step_index":3,"step_type":"tool","state":"ERROR","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"cmd-3"},"error":{"type":"TOOL_ERROR","message":"permission check failed for unsandboxed \\"cmd-3\\": denied"}}}}',
			'{"event":"step_update","step_update":{"conversation_id":"c","step_index":4,"step_type":"tool","state":"ERROR","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"cmd-4"},"error":{"type":"TOOL_ERROR","message":"permission check failed for unsandboxed \\"cmd-4\\": denied"}}}}',
			'{"event":"step_update","step_update":{"conversation_id":"c","step_index":5,"step_type":"tool","state":"ERROR","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"C:\\\\secret\\\\a.txt"},"error":{"type":"TOOL_ERROR","message":"permission check failed for read_file \\"C:\\\\secret\\\\a.txt\\": denied"}}}}',
			'{"event":"result","result":{"status":"SUCCESS","response":"","num_turns":1,"denied_actions":[{"action":"command"}]}}',
		})
		report(
			many ~= nil
				and not many.ok
				and typeof(many.refusedCommands) == "table"
				and #many.refusedCommands == 4
				and typeof(many.refusedPaths) == "table"
				and #many.refusedPaths == 1
				and string.find(many.reason or "", "`cmd-1`, `cmd-2`, `cmd-3`, and 2 more", 1, true) ~= nil
				and string.find(many.reason or "", "cmd-4", 1, true) == nil,
			"a refusal reason names at most three refused items followed by a count of the rest",
			if many then tostring(many.reason) else "no end"
		)

		local plain = doneOf(readerCmd, {
			'{"event":"step_update","step_update":{"conversation_id":"c","step_index":1,"step_type":"agent_response","state":"DONE","text_delta":"Trying."}}',
			'{"event":"result","result":{"status":"SUCCESS","response":"","num_turns":1,"denied_actions":[{"action":"command"}]}}',
		})
		report(
			plain ~= nil
				and not plain.ok
				and plain.refused == true
				and plain.refusedCommands == nil
				and plain.refusedPaths == nil
				and plain.reason == "it was refused a command it was not allowed, which ended its turn",
			"a refused session with no permission error messages behaves exactly as before",
			if plain then tostring(plain.reason) else "no end"
		)
	end
	local stopped = first(events(readerCmd, "timeout.jsonl"), "done")
	report(
		stopped ~= nil and not stopped.ok and stopped.timedOut == true and stopped.interrupted == nil and string.find(stopped.reason or "", "print timeout", 1, true) ~= nil,
		"a session that stopped at its own time limit is read as timed out, not interrupted",
		if stopped then tostring(stopped.reason) else "no end"
	)
	local interruptedEnd = first(events(readerCmd, "interrupted.jsonl"), "done")
	local modelRefused = doneOf(readerCmd, {
		'{"event":"step_update","step_update":{"conversation_id":"c","step_index":1,"step_type":"agent_response","state":"DONE","text_delta":"Looking."}}',
		'{"event":"result","result":{"status":"ERROR","error":"model refused the request","num_turns":1,"finished_reason":"error"}}',
	})
	report(
		interruptedEnd ~= nil
			and not interruptedEnd.ok
			and interruptedEnd.interrupted == true
			and interruptedEnd.unstarted == nil
			and string.find(interruptedEnd.reason or "", "connection dropped", 1, true) ~= nil
			and modelRefused ~= nil
			and not modelRefused.ok
			and modelRefused.interrupted == nil,
		"the Antigravity reader marks an interrupted stream with its reason, and does not mark a refused one",
		`interrupted={tostring(interruptedEnd and interruptedEnd.interrupted)} ({tostring(interruptedEnd and interruptedEnd.reason)}); refused={tostring(modelRefused and modelRefused.interrupted)}`
	)

	-- The account's own quota, named in its error text, read as seconds until it resets.
	local quotaDone = doneOf(readerCmd, {
		'{"event":"result","result":{"status":"ERROR","error":"Individual quota reached for this account. Resets in 1h2m3s","num_turns":0}}',
	})
	report(
		quotaDone ~= nil and not quotaDone.ok and quotaDone.quota == 1 * 3600 + 2 * 60 + 3 and quotaDone.interrupted == true,
		"the Antigravity reader reads its account's quota from the error text as seconds until it resets",
		if quotaDone then `quota={tostring(quotaDone.quota)}` else "no end"
	)

	-- Unstarted vs after-turn and after-step errors.
	local agyUnstarted = doneOf(readerCmd, { trim(runtime.readFile(`{FIXTURES}/unstarted.jsonl`)) })
	local agyLater = doneOf(readerCmd, {
		'{"event":"step_update","step_update":{"conversation_id":"c","step_index":1,"step_type":"agent_response","state":"DONE","text_delta":"Looking."}}',
		'{"event":"result","result":{"status":"ERROR","error":"the connection dropped","num_turns":1,"finished_reason":"error"}}',
	})
	local agyStepped = doneOf(readerCmd, {
		'{"event":"step_update","step_update":{"conversation_id":"c","step_index":1,"step_type":"tool","state":"DONE","tool_info":{"name":"view_file","parameters":{}}}}',
		'{"event":"result","result":{"status":"ERROR","error":"the connection dropped","num_turns":0,"finished_reason":"error"}}',
	})
	report(
		agyUnstarted ~= nil
			and agyUnstarted.unstarted == true
			and string.find(agyUnstarted.reason or "", "not recognized", 1, true) ~= nil
			and agyLater ~= nil
			and agyLater.unstarted == nil
			and agyStepped ~= nil
			and agyStepped.unstarted == nil,
		"the Antigravity reader says an error result with no turn and no step never started, with the client's message; not one after a step or a turn",
		`unstarted {tostring(agyUnstarted and agyUnstarted.unstarted)}: {tostring(agyUnstarted and agyUnstarted.reason)}; after a turn {tostring(agyLater and agyLater.unstarted)}; after a step {tostring(agyStepped and agyStepped.unstarted)}`
	)

	-- Scratch folder deduplication and rejection of non-plain conversation ids.
	do
		local reader = harness.openReader(readerCmd) :: harness.Reader
		local foundScratches: { string } = {}
		local lines = {
			'{"event":"step_update","step_update":{"conversation_id":"aaaa-1111","step_index":1,"step_type":"agent_response","text_delta":"hi"}}',
			'{"event":"step_update","step_update":{"conversation_id":"aaaa-1111","step_index":2,"step_type":"agent_response","text_delta":"again"}}',
			'{"event":"step_update","step_update":{"conversation_id":"../../etc","step_index":1,"step_type":"agent_response","text_delta":"x"}}',
		}
		for _, line in lines do
			local produced, err = reader:read(line)
			if err then
				reader:close()
				error(err)
			end
			for _, event in produced :: { harness.Event } do
				if event.kind == "scratch" then
					table.insert(foundScratches, (event :: any).path)
				end
			end
		end
		reader:close()
		local want = "~/.gemini/antigravity-cli/brain/aaaa-1111"
		report(
			#foundScratches == 1 and foundScratches[1] == want,
			"the agy reader reports a conversation's own folder once, and no folder for an id that is not a plain name",
			table.concat(foundScratches, ", ")
		)
	end

	-- Neutral session log on stream.jsonl: validates against session-event
	-- and has no more lines than the transcript.
	do
		local loadedSchemas, schemaIssues = schema.load.schemas(`{ROOT}/schemas`)
		local sessionEventSchema = loadedSchemas and loadedSchemas["session-event.json"]
		local sf = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			sf,
			{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 },
			{ "plan" }
		)
		local started = shared.start(sf, "chained", wfFile, impl)
		local dir = started.dir
		local replayLauncher: schema.Launcher = {
			id = "antigravity-stream",
			command = { runtime.executable, "run", `{PULL}/replay.luau`, `{FIXTURES}/stream.jsonl`, "0" },
			spend = false,
			reader = readerCmd,
		}
		local outcome, driveErr = launch.drive({
			dir = dir,
			launcher = replayLauncher,
			implementations = impl,
			log = function(_line: string) end,
		})
		local transcriptPath = `{dir}/sessions/implement-1-1.txt`
		local eventsPath = `{dir}/sessions/implement-1-1.events.jsonl`
		local transcriptLines, eventLines = 0, 0
		if runtime.isFile(transcriptPath) then
			for _ in string.gmatch(runtime.readFile(transcriptPath), "[^\r\n]+") do
				transcriptLines += 1
			end
		end
		local validAll = sessionEventSchema ~= nil and runtime.isFile(eventsPath)
		local invalidDetail = ""
		local sawInitWithoutModel = false
		if validAll then
			local list: { any } = {}
			for line in string.gmatch(runtime.readFile(eventsPath), "[^\r\n]+") do
				eventLines += 1
				local decOk, decoded = pcall(runtime.jsonDecode, line)
				if not decOk or typeof(decoded) ~= "table" then
					validAll = false
					invalidDetail = `line {eventLines}: invalid JSON`
					break
				end
				local item = decoded :: any
				if item.seq ~= eventLines then
					validAll = false
					invalidDetail = `line {eventLines}: expected seq {eventLines}, got {tostring(item.seq)}`
					break
				end
				if item.kind == "init" and typeof(item.init) == "table" and item.init.model == nil then
					sawInitWithoutModel = true
				end
				local val, valIssues = schema.validate.sessionEvent(item)
				if not val or #valIssues > 0 then
					validAll = false
					invalidDetail = `line {eventLines}: {table.concat(valIssues, "; ")}`
					break
				end
				table.insert(list, item)
			end
			if validAll and loadedSchemas then
				local issues, errs = schema.checker.check(
					{ type = "array", items = { ["$ref"] = "schema:/session-event.json" } },
					list,
					{ root = "sessionEvents", schemas = loadedSchemas }
				)
				if #errs > 0 or issues == nil or #issues > 0 then
					validAll = false
					invalidDetail = `schema={table.concat(errs, "; ")}; value={table.concat(issues or {}, "; ")}`
				end
			end
		else
			invalidDetail = if sessionEventSchema == nil then table.concat(schemaIssues, "; ") else "missing events file"
		end
		report(
			driveErr == nil
				and outcome ~= nil
				and validAll
				and sawInitWithoutModel
				and eventLines > 0
				and eventLines <= transcriptLines,
			"on stream.jsonl the neutral session log validates against session-event, omits init.model, and has no more lines than the transcript",
			if validAll then `{eventLines} event line(s) <= {transcriptLines} transcript line(s)` else invalidDetail
		)
		local tree = workflow.read(dir).checkpoint.state.worktree
		if tree then
			pcall(workspace.removeWorktree, runtime :: any, tree, true)
		end
		pcall(workspace.remove, runtime, `{runtime.tempDir()}/limen/{workflow.read(dir).run.id}`)
		workspace.remove(runtime, sf.base)
	end

	-- Post-session report plug: reads distinct models in order of first use
	-- from a fixture conversation log under a fake home, returns {} when absent
	-- or unstarted, and exits 2 on bad input.
	do
		local reportCmd = agy.report :: { string }
		local fakeBase = `{runtime.tempDir()}/limen-agy-report-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
		local fakeHome = `{fakeBase}/home`
		local emptyHome = `{fakeBase}/empty-home`
		local logDir = `{fakeHome}/.gemini/antigravity-cli/brain/00000000-0000-0000-0000-000000000001/.system_generated/logs`
		workspace.makeDirs(runtime :: any, logDir)
		workspace.makeDirs(runtime :: any, emptyHome)
		runtime.writeFile(`{logDir}/transcript.jsonl`, runtime.readFile(`{FIXTURES}/transcript.jsonl`))

		local function envWithHome(home: string): (name: string) -> string?
			return function(name: string): string?
				local upper = string.upper(name)
				if upper == "USERPROFILE" or upper == "HOME" then
					return home
				end
				return runtime.env(name)
			end
		end

		local found, foundErr = harness.runReport(reportCmd, ran, { name = "antigravity", env = envWithHome(fakeHome) })
		local models = if found and found.models then found.models else {}
		report(
			foundErr == nil and #models == 2 and models[1] == "gemini-3-pro" and models[2] == "gemini-3-flash",
			"report.luau reads distinct models in order of first use from the conversation log under a fake home",
			if foundErr then foundErr else table.concat(models, ", ")
		)

		local missing, missingErr = harness.runReport(reportCmd, ran, { name = "antigravity", env = envWithHome(emptyHome) })
		report(
			missingErr == nil and missing ~= nil and missing.models == nil,
			"report.luau returns {} when the conversation log is absent",
			if missingErr then missingErr else runtime.jsonEncode(missing or {})
		)

		local unstartedEvents = events(readerCmd, "unstarted.jsonl")
		local noInit, noInitErr = harness.runReport(reportCmd, unstartedEvents, { name = "antigravity", env = envWithHome(fakeHome) })
		report(
			noInitErr == nil and noInit ~= nil and noInit.models == nil,
			"report.luau returns {} when the session never emitted an init event",
			if noInitErr then noInitErr else runtime.jsonEncode(noInit or {})
		)

		local unsafeEvents: { harness.Event } = {
			{
				kind = "init",
				init = {
					tools = {},
					skills = {},
					commands = {},
					plugins = {},
					builtins = {},
					agents = {},
					session = "../../etc",
					cwd = "",
				},
			},
		}
		local unsafeRes, unsafeErr = harness.runReport(reportCmd, unsafeEvents, { name = "antigravity", env = envWithHome(fakeHome) })
		report(
			unsafeErr == nil and unsafeRes ~= nil and unsafeRes.models == nil,
			"report.luau returns {} for a conversation id that is not a plain identifier",
			if unsafeErr then unsafeErr else runtime.jsonEncode(unsafeRes or {})
		)

		local noArg = runtime.run(runtime.executable, { "run", `{ROOT}/packs/antigravity/report.luau` })
		local badChild = runtime.spawn(runtime.executable, { "run", `{ROOT}/packs/antigravity/report.luau`, fakeHome })
		badChild:write("not valid json\n")
		badChild:closeStdin()
		while badChild:readLine() ~= nil do end
		local badStatus = badChild:wait()
		report(
			noArg.code == 2 and badStatus.code == 2,
			"report.luau exits 2 on missing home argument or malformed stdin",
			`noArg={noArg.code}; badStdin={badStatus.code}`
		)
		workspace.remove(runtime, fakeBase)
	end

	-- A client that stops itself at the limit its launcher gave it is recorded
	-- as timed out, and the run waits on the same attempt to resume.
	local f = fixtures.new(nil)
	fixtures.launcher(f, {
		id = "self-timing",
		command = { runtime.executable, "run", `{PULL}/replay.luau`, `{FIXTURES}/timeout.jsonl`, "3", { "--print-timeout", "{seconds}s" } },
		spend = false,
		reader = readerCmd,
	})
	fixtures.fastScripted(f, "scripted", "good")
	local override = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 4 } } },
		nil,
		{ "plan" }
	)
	local function child(args: { string }): runtime.RunResult
		local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "" } })
	end
	local began = os.clock()
	local first_ = child({ override, "--input", `brief={f.brief}`, "--policy", "chained", "--launcher", "self-timing" })
	local took = os.clock() - began
	local id = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		if runtime.isFile(`{f.base}/runs/{name}/run.json`) then
			id = name
		end
	end
	local dir = `{f.base}/runs/{id}`
	local view = workflow.read(dir)
	local session = ((view.checkpoint.working or {} :: any).sessions or {})[1] or {}
	local transcript = if typeof(session.transcript) == "string" then runtime.readFile(`{dir}/{session.transcript}`) else ""
	local header = runtime.jsonDecode(string.match(transcript, "^[^\n]+") or "{}") :: any
	local args = table.concat(header.args or {}, " ")
	report(
		first_.code == 1
			and session.timedOut == true
			and session.reason == "timed out after 4 seconds"
			and view.awaiting ~= nil
			and view.awaiting.node == "implement"
			and string.find(args, "--print-timeout 4s", 1, true) ~= nil
			and took < 30,
		"a client given the node's wall time that stops itself there is recorded as timed out, before the runner would stop it, and the run waits on the same attempt",
		`exit {first_.code}; {tostring(session.reason)}; given {args}; {string.format("%.1f", took)}s`
	)
	local resumed = child({ "--resume", dir, "--launcher", "scripted" })
	local after = workflow.read(dir)
	local recordFile = `{f.repo}/{f.layout.root}/{f.layout.records}/say-hello.md`
	local record = if runtime.isFile(recordFile) then runtime.readFile(recordFile) else ""
	report(
		resumed.ok
			and after.checkpoint.status == "finished"
			and string.find(record, "| self-timing | client default | not reported | not reported | not reported | 1 | stopped: timed out after 4 seconds |", 1, true) ~= nil
			and string.find(record, "- `implement`, attempt 1, 60: ask_custom_permission, ask_permission,", 1, true) ~= nil,
		"the run resumes and finishes, and its record lists the stopped session's tools from its init and says its MCP servers were not reported",
		`{after.checkpoint.status}; {trim(string.sub(resumed.stdout .. resumed.stderr, -200))}`
	)
	workspace.remove(runtime, f.base)
end
