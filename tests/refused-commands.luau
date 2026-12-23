--!strict
-- Exact command lines in packets and named refused commands/paths:
--
-- - under ## Commands, each brief command is printed verbatim so it can be
--   copied whole, followed by one neutral sentence telling the agent to run
--   them exactly as written from the workspace root;
-- - the regex client reader collects refused command lines and refused read
--   paths from tool-call permission errors, names at most three plus a count
--   in the failure summary, and stays tolerant when no such errors appear;
-- - when an attempt fails after a refusal, the next attempt's packet feedback
--   names each refused command beside the matching allowed line (after
--   normalising slashes, quotes and a leading call operator) and names each
--   refused path.
--
-- Run from tests/run or tests/only refused-commands.

local agent = require("@work/agent")
local events = require("@workflow/events")
local fixtures = require("./fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local refused = require("@workflow/refused")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local REPLAY = `{ROOT}/tests/fixtures/pull/replay.luau`

local EXACT_SENTENCE = "Run them exactly as written from the workspace root; the client refuses any other form, including other slashes, a call operator, or changing directory first."

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function commandsSection(text: string): string
	return string.match(text, "\n## Commands\n(.-)\n## ") or ""
end

local function feedbackSection(text: string): string
	return string.match(text, "\n## An earlier attempt was not accepted\n(.-)\n## ") or ""
end

local function findRegexReader(): { string }?
	for _, launcher in schema.load.clientLaunchers(schema.locate.limenPacks()) do
		if launcher.matches == "regex" and launcher.reader then
			return launcher.reader
		end
	end
	return nil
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

local function clientNames(): { string }
	local out: { string } = {}
	local settings = runtime.jsonDecode(runtime.readFile(`{ROOT}/packs/limen/settings/neutrality.json`)) :: any
	for _, group in settings.groups or {} do
		if group.id == "clients" then
			for _, name in group.names or {} do
				table.insert(out, string.lower(name))
			end
		end
	end
	return out
end

local function stepErrorLine(index: number, tool: string, params: { [string]: any }, message: string): string
	return runtime.jsonEncode({
		event = "step_update",
		step_update = {
			conversation_id = "c-refused",
			step_index = index,
			step_type = "tool",
			state = "ERROR",
			tool_name = tool,
			tool_info = {
				name = tool,
				parameters = params,
				error = { type = "TOOL_ERROR", message = message },
			},
		},
	})
end

local function resultDeniedLine(actions: { string }): string
	local denied = {}
	for _, action in actions do
		table.insert(denied, { action = action })
	end
	return runtime.jsonEncode({
		event = "result",
		result = {
			conversation_id = "c-refused",
			status = "SUCCESS",
			response = "",
			num_turns = 1,
			denied_actions = denied,
		},
	})
end

return function(report: Report)
	-- 1. Packet ## Commands prints each brief command verbatim to copy whole,
	--    followed by the neutral exact-form sentence; legacy packets stay unchanged.
	do
		local sample = {
			packet = agent.PACKET,
			run = "run-1",
			node = "implement",
			attempt = 1,
			role = "engineer",
			workspace = "/tmp/ws",
			branch = "limen/run-1",
			commands = { "lune run tests/only refused-commands", "lune run scripts/analyze" },
			show = "lune run limen.luau work show /runs/run-1",
			done = "lune run limen.luau work done /runs/run-1",
		}
		local rendered = agent.render(sample)
		local section = commandsSection(rendered)
		local expectedBlock = "\n    lune run tests/only refused-commands\n    lune run scripts/analyze\n\n" .. EXACT_SENTENCE .. "\n"
		local lowerSentence = string.lower(EXACT_SENTENCE)
		local namedClient = false
		for _, name in clientNames() do
			if contains(lowerSentence, name) then
				namedClient = true
			end
		end
		report(
			contains(section, expectedBlock)
				and not contains(section, "- `lune run tests/only refused-commands`")
				and not namedClient,
			"under ## Commands, each brief command is printed verbatim on its own line followed by the neutral exact-form sentence",
			expectedBlock
		)

		local noBrief = agent.render({
			packet = agent.PACKET,
			run = "run-1",
			node = "document",
			attempt = 1,
			role = "technical-writer",
			workspace = "/tmp/ws",
			siloed = true,
			commands = {},
			show = "lune run limen.luau work show /runs/run-1",
			done = "lune run limen.luau work done /runs/run-1",
		})
		local legacy = agent.render({
			packet = 9,
			run = "run-1",
			node = "implement",
			attempt = 1,
			role = "engineer",
			workspace = "/tmp/ws",
			branch = "limen/run-1",
			commands = { "lune run build.luau" },
			show = "lune run limen.luau work show /runs/run-1",
			done = "lune run limen.luau work done /runs/run-1",
		})
		report(
			contains(commandsSection(noBrief), EXACT_SENTENCE)
				and contains(commandsSection(legacy), "- `lune run build.luau`")
				and not contains(commandsSection(legacy), EXACT_SENTENCE),
			"packets without brief commands still carry the exact-form sentence, while legacy packets render as before",
			`noBrief={tostring(contains(commandsSection(noBrief), EXACT_SENTENCE))}; legacyHasOld={tostring(contains(commandsSection(legacy), "- `lune run build.luau`"))}`
		)
	end

	-- 2. Normalisation, matching, summary capping and feedback generation.
	do
		local packet = {
			commands = { "lune run tests/only refused-commands", "lune run scripts/analyze" },
			show = "C:/bin/lune.exe run C:/limen/limen.luau work show C:/runs/r1",
			done = "C:/bin/lune.exe run C:/limen/limen.luau work done C:/runs/r1",
			files = "C:/bin/lune.exe run C:/limen/limen.luau work files C:/runs/r1",
			remove = "C:/bin/lune.exe run C:/limen/limen.luau work remove C:/runs/r1",
			notesFor = 'C:/bin/lune.exe run C:/limen/limen.luau notes for C:/limen/targets/limen.json "<path>" --checkout C:/ws',
		}
		local mSlashes = refused.matchPacket("lune run tests\\only refused-commands", packet)
		local mCall = refused.matchPacket("& lune run scripts/analyze", packet)
		local mQuoted = refused.matchPacket('& "lune" run \'tests\\only\' "refused-commands"', packet)
		local mShow = refused.matchPacket('& "C:\\bin\\lune.exe" run "C:\\limen\\limen.luau" work show "C:\\runs\\r1"', packet)
		local mDone = refused.matchPacket('& "C:\\bin\\lune.exe" run "C:\\limen\\limen.luau" work done "C:\\runs\\r1" --note "ok"', packet)
		local mCd = refused.matchPacket("Set-Location C:\\ws; lune run scripts\\analyze", packet)
		local mOther = refused.matchPacket("Get-ChildItem -Path notes", packet)
		report(
			mSlashes == "lune run tests/only refused-commands"
				and mCall == "lune run scripts/analyze"
				and mQuoted == "lune run tests/only refused-commands"
				and mShow == packet.show
				and mDone == packet.done
				and mCd == nil
				and mOther == nil,
			"refused.matchPacket matches commands after normalising slashes, quotes and a leading call operator, and rejects non-matching forms",
			`slashes={tostring(mSlashes)}; call={tostring(mCall)}; quoted={tostring(mQuoted)}; cd={tostring(mCd)}`
		)

		local summaryTwo = refused.summarize({ "cmd-a" }, { "C:\\outside\\a.txt" })
		local summaryFive = refused.summarize({ "c1", "c2", "c3", "c4" }, { "C:\\outside\\b.txt" })
		local lines = refused.feedback(
			{ "lune run tests\\only refused-commands", "Get-ChildItem -Path notes" },
			{ "C:\\outside\\a.txt" },
			packet
		)
		report(
			summaryTwo == "`cmd-a`, read `C:\\outside\\a.txt`"
				and summaryFive == "`c1`, `c2`, `c3`, and 2 more"
				and #lines == 3
				and contains(lines[1], "`lune run tests\\only refused-commands`")
				and contains(lines[1], "`lune run tests/only refused-commands`")
				and contains(lines[2], "`Get-ChildItem -Path notes`")
				and contains(lines[2], "not on the allowed list")
				and contains(lines[3], "`C:\\outside\\a.txt`"),
			"refused.summarize caps at three plus a count, and refused.feedback pairs matched commands with their allowed line and names refused paths",
			`summaryFive={tostring(summaryFive)}; feedback[1]={tostring(lines[1])}`
		)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  reader and launched refusal tests: {runtime.name} cannot spawn processes, so these run on Lune`)
		return
	end

	-- 3. Reader session with a refused command and a refused path, >3 capping,
	--    and tolerance when no permission error messages appear.
	local readerCmd = findRegexReader()
	report(readerCmd ~= nil, "a regex client reader is available for refusal tests", if readerCmd then table.concat(readerCmd, " ") else "none")
	if not readerCmd then
		return
	end

	do
		local cmdLine = '& lune run "tests\\only" refused-commands'
		local readPath = "C:\\outside\\secret.txt"
		local ended = doneOf(readerCmd, {
			stepErrorLine(1, "run_command", { CommandLine = cmdLine }, `permission check failed for unsandboxed "{cmdLine}": user denied permission to run command`),
			stepErrorLine(2, "read_file", { Path = readPath }, `permission check failed for read_file "{readPath}": user denied permission to read file`),
			resultDeniedLine({ "command" }),
		})
		report(
			ended ~= nil
				and not ended.ok
				and ended.refused == true
				and typeof(ended.refusedCommands) == "table"
				and #ended.refusedCommands == 1
				and ended.refusedCommands[1] == cmdLine
				and typeof(ended.refusedPaths) == "table"
				and #ended.refusedPaths == 1
				and ended.refusedPaths[1] == readPath
				and contains(ended.reason or "", cmdLine)
				and contains(ended.reason or "", `read \`{readPath}\``),
			"a reader session with a refused command and a refused path collects both and names them in its failure summary",
			if ended then tostring(ended.reason) else "no done"
		)

		local capped = doneOf(readerCmd, {
			stepErrorLine(1, "run_command", { CommandLine = "cmd-1" }, 'permission check failed for unsandboxed "cmd-1": denied'),
			stepErrorLine(2, "run_command", { CommandLine = "cmd-2" }, 'permission check failed for unsandboxed "cmd-2": denied'),
			stepErrorLine(3, "run_command", { CommandLine = "cmd-3" }, 'permission check failed for unsandboxed "cmd-3": denied'),
			stepErrorLine(4, "run_command", { CommandLine = "cmd-4" }, 'permission check failed for unsandboxed "cmd-4": denied'),
			resultDeniedLine({ "command" }),
		})
		local tolerant = doneOf(readerCmd, {
			'{"event":"step_update","step_update":{"conversation_id":"c-refused","step_index":1,"step_type":"agent_response","state":"DONE","text_delta":"Checking."}}',
			resultDeniedLine({ "command" }),
		})
		report(
			capped ~= nil
				and contains(capped.reason or "", "`cmd-1`, `cmd-2`, `cmd-3`, and 1 more")
				and not contains(capped.reason or "", "cmd-4")
				and tolerant ~= nil
				and tolerant.reason == "it was refused a command it was not allowed, which ended its turn"
				and tolerant.refusedCommands == nil
				and tolerant.refusedPaths == nil,
			"the reader caps the failure summary at three items plus a count and stays unchanged when no permission errors appear",
			`capped={tostring(capped and capped.reason)}; tolerant={tostring(tolerant and tolerant.reason)}`
		)
	end

	-- 4. End-to-end launched workflow: attempt 1 fails with a refused command
	--    (matching the brief command after normalising slashes, quotes and `&`),
	--    an unrelated refused command, and a refused path; attempt 2's packet
	--    names all three and shows the exact allowed line beside the matching one.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 1, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = 120 } } },
			{ usd = 10, visits = 6 }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir

		local mangled = '& lune run "build.luau"'
		local disallowed = "Get-ChildItem -Path notes"
		local secretPath = "C:\\outside\\secret.txt"
		local streamFile = `{f.base}/refused-attempt.jsonl`
		runtime.writeFile(
			streamFile,
			table.concat({
				stepErrorLine(1, "run_command", { CommandLine = mangled }, `permission check failed for unsandboxed "{mangled}": user denied permission to run command`),
				stepErrorLine(2, "run_command", { CommandLine = disallowed }, `permission check failed for unsandboxed "{disallowed}": user denied permission to run command`),
				stepErrorLine(3, "read_file", { Path = secretPath }, `permission check failed for read_file "{secretPath}": user denied permission to read file`),
				resultDeniedLine({ "command" }),
			}, "\n") .. "\n"
		)

		local refusedLauncher: schema.Launcher = {
			id = "refused-replay",
			command = { runtime.executable, "run", REPLAY, streamFile, "0" },
			spend = false,
			reader = readerCmd,
		}
		local outcome, err = launch.drive({
			dir = dir,
			launcher = refusedLauncher,
			implementations = impl,
			log = function(_line: string) end,
		})

		local packet1 = runtime.readFile(`{dir}/packets/implement-1.md`)
		local packet2 = if runtime.isFile(`{dir}/packets/implement-2.md`) then runtime.readFile(`{dir}/packets/implement-2.md`) else ""
		local fb2 = feedbackSection(packet2)
		local record = runs.implements(dir)[1]
		local details: any = if record then record.details else {}
		local sessions = details.sessions or {}
		local reportText = if runtime.isFile(`{dir}/report.md`) then runtime.readFile(`{dir}/report.md`) else ""
		local logEvents = events.read(dir)
		local endedReason = ""
		for _, ev in logEvents do
			if ev.kind == "session.ended" and ev.attempt == 1 and typeof(ev.reason) == "string" then
				endedReason = ev.reason
			end
		end

		report(
			err == nil
				and outcome ~= nil
				and contains(commandsSection(packet1), "\n    lune run build.luau\n\n" .. EXACT_SENTENCE)
				and packet2 ~= ""
				and contains(fb2, `The client refused \`{mangled}\`. Run the exact allowed line instead: \`lune run build.luau\``)
				and contains(fb2, `The client refused \`{disallowed}\`, which is not on the allowed list.`)
				and contains(fb2, `The client refused to read \`{secretPath}\`.`),
			"attempt 2's packet feedback names each refused command beside its matching allowed line and names the refused path",
			if fb2 ~= "" then fb2 else "no attempt 2 feedback"
		)

		report(
			record ~= nil
				and record.status == "failed"
				and #sessions >= 1
				and contains(sessions[1].reason or "", mangled)
				and contains(sessions[1].reason or "", disallowed)
				and contains(sessions[1].reason or "", `read \`{secretPath}\``)
				and contains(endedReason, mangled)
				and contains(record.summary, mangled)
				and contains(reportText, mangled),
			"the attempt's failure summary, session record, event log and report name the refused commands and path",
			`session={tostring(sessions[1] and sessions[1].reason)}; node={tostring(record and record.summary)}`
		)

		runs.cleanup(f, dir)
	end
end
