--!strict
-- Review notes that name a command the agent may not run:
--
-- - unit tests for @workflow/note: backtick, single-quote and double-quote
--   spans whose first word matches an allowed command warn when not exact,
--   naming the disallowed commands and allowed alternatives; exact matches
--   (including trimmed whitespace), unquoted prose, quoted file names or error
--   messages, and prose apostrophes do not warn;
-- - end-to-end revise through limen run --resume: prints the warning before the
--   run resumes, still applies the answer, writes a schema-valid answer.warned
--   event to events.jsonl, shows the warning in report.md, and adds the client
--   refusal line under ## Commands in the reopened node's packet;
-- - non-warning revise notes (exact allowed command, unquoted prose, quoted
--   file name) and accept notes produce no warning and no answer.warned event.
--
-- Run from tests/run or tests/only note-commands.

local agent = require("@work/agent")
local events = require("@workflow/events")
local fixtures = require("./fixtures/sprint/fixture")
local noteCommands = require("@workflow/note")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function limen(f: fixtures.Fixture, verb: string, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "" } })
end

local function cleanup(f: fixtures.Fixture, dir: string)
	local view = workflow.read(dir)
	local tree = view.checkpoint.state.worktree
	if tree then
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/limen/{view.run.id}`
	if runtime.isDir(temp) then
		pcall(workspace.remove, runtime, temp)
	end
	pcall(workspace.remove, runtime, f.base)
end

local function commandsSection(text: string): string
	return string.match(text, "\n## Commands\n(.-)\n## ") or ""
end

local function checkEventLog(
	dir: string,
	eventListSchema: { [string]: any },
	loadedSchemas: { [string]: { [string]: any } }
): (boolean, { schema.RunEvent }, string)
	local path = `{dir}/{events.LOG}`
	if not runtime.isFile(path) then
		return false, {}, `{path} does not exist`
	end
	local decoded: { schema.RunEvent } = {}
	local lineNo = 0
	for line in string.gmatch(runtime.readFile(path), "[^\r\n]+") do
		lineNo += 1
		local ok, value = pcall(runtime.jsonDecode, line)
		if not ok or typeof(value) ~= "table" then
			return false, decoded, `line {lineNo}: invalid JSON`
		end
		local event = value :: schema.RunEvent
		if event.seq ~= lineNo then
			return false, decoded, `line {lineNo}: expected seq {lineNo}, got {tostring(event.seq)}`
		end
		local validated, valIssues = schema.validate.runEvent(event)
		if not validated or #valIssues > 0 then
			return false, decoded, `line {lineNo}: validator={joined(valIssues)}`
		end
		table.insert(decoded, event)
	end
	local issues, errs = schema.checker.check(eventListSchema, decoded, {
		root = "events",
		schemas = loadedSchemas,
	})
	if #errs > 0 or issues == nil or #issues > 0 then
		return false, decoded, `schema={joined(errs)}; value={joined(issues)}`
	end
	return true, decoded, `{#decoded} event(s)`
end

return function(report: Report)
	local loadedSchemas, schemaIssues = schema.load.schemas("schemas")
	if not loadedSchemas or not loadedSchemas["run-event.json"] then
		report(false, "schemas/run-event.json loads for note-commands tests", joined(schemaIssues))
		return
	end
	local eventListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/run-event.json" },
	}

	-- 1. Unit tests for @workflow/note matching and warning formatting.
	do
		local allowed = { "lint -p host", "make test" }

		local backtick = noteCommands.check("Please run `lint -p host --all-targets -- -D warnings` before finishing.", allowed)
		report(
			backtick ~= nil
				and #backtick.disallowed == 1
				and backtick.disallowed[1] == "lint -p host --all-targets -- -D warnings"
				and contains(backtick.warning, "`lint -p host --all-targets -- -D warnings`")
				and contains(backtick.warning, "`lint -p host`")
				and contains(backtick.warning, "`make test`"),
			"a backtick-quoted disallowed command warns and names the command and allowed alternatives",
			if backtick then backtick.warning else "nil"
		)

		local quotes = noteCommands.check("Don't skip 'lint -p host --strict' or \"make check\", and don't repeat 'lint -p host --strict'.", allowed)
		report(
			quotes ~= nil
				and #quotes.disallowed == 2
				and quotes.disallowed[1] == "lint -p host --strict"
				and quotes.disallowed[2] == "make check"
				and contains(quotes.warning, "commands")
				and contains(quotes.warning, "`lint -p host --strict`")
				and contains(quotes.warning, "`make check`")
				and contains(quotes.warning, "`lint -p host`"),
			"single-quoted and double-quoted disallowed commands are found, deduplicated, and unaffected by prose apostrophes",
			if quotes then quotes.warning else "nil"
		)

		local exact = noteCommands.check("Run `lint -p host`, '  lint -p host  ', and \"make test\" again.", allowed)
		report(
			exact == nil,
			"an allowed command quoted exactly gives no warning, including with surrounding whitespace trimmed",
			if exact then exact.warning else "no warning"
		)

		local unquoted = noteCommands.check("Please run lint -p host --all-targets and make check without quotes.", allowed)
		report(
			unquoted == nil,
			"unquoted prose naming a disallowed command gives no warning",
			if unquoted then unquoted.warning else "no warning"
		)

		local nonCommands = noteCommands.check("Check `src/workflow/command.luau`, \"expected string, got nil\", and 'docs/guide.md'.", allowed)
		report(
			nonCommands == nil,
			"quoted file names and error messages give no warning",
			if nonCommands then nonCommands.warning else "no warning"
		)

		local noQuotes = noteCommands.check("Keep the helper pure and tighten the error message.", allowed)
		local emptyAllowed = noteCommands.check("Run `lint -p host --all-targets`.", {})
		local possessive = noteCommands.check("Check `foo`'s helper and run 'lint -p host --strict'.", allowed)
		report(
			noQuotes == nil
				and emptyAllowed == nil
				and possessive ~= nil
				and #possessive.disallowed == 1
				and possessive.disallowed[1] == "lint -p host --strict",
			"plain notes and empty allowed lists do not warn, and a possessive after backticks does not swallow a later single-quoted command",
			if possessive then possessive.warning else "nil"
		)
	end

	-- 2. End-to-end sprint fixture: revise via CLI with a disallowed command warns
	--    before the run resumes, applies the answer, writes answer.warned, shows
	--    the warning in report.md, and adds the refusal line to implement-2.md.
	do
		local impl = shared.registry()
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f)
		local dir = shared.start(f, "interactive", wf, impl).dir
		shared.drive(dir, "good", impl)

		local beforePacket = runtime.readFile(`{dir}/packets/implement-1.md`)
		local disallowedCmd = "lune run build.luau --all-targets"
		local allowedCmd = "lune run build.luau"
		local noteText = `Please run \`{disallowedCmd}\` and check \`src/hello.txt\`.`
		local res = limen(f, "run", { "--resume", dir, "--answer", "revise", "--to", "implement", "--note", noteText })

		local combined = res.stdout .. res.stderr
		local warnPos = string.find(combined, "warning: review note names", 1, true)
		local awaitPos = string.find(combined, "awaiting implement", 1, true)
		local namesDisallowed = contains(combined, "`" .. disallowedCmd .. "`")
		local namesAllowed = contains(combined, "`" .. allowedCmd .. "`")
		local noFalseFile = not contains(combined, "`src/hello.txt`")

		report(
			res.code == 0
				and warnPos ~= nil
				and awaitPos ~= nil
				and warnPos < awaitPos
				and namesDisallowed
				and namesAllowed
				and noFalseFile,
			"limen run --resume with a disallowed command in --note warns before resuming, names the command and allowed alternatives, and ignores quoted file names",
			`code={res.code}; warnPos={tostring(warnPos)}; awaitPos={tostring(awaitPos)}; out={(string.gsub(combined, "\r?\n", " | "))}`
		)

		local after = workflow.read(dir)
		local reopenedPacket = runtime.readFile(`{dir}/packets/implement-2.md`)
		report(
			after.awaiting ~= nil
				and after.awaiting.node == "implement"
				and after.awaiting.attempt == 2
				and contains(reopenedPacket, noteText),
			"the revise answer is still applied and reopens implement with the reviewer's note",
			`awaiting={if after.awaiting then `{after.awaiting.node}#{tostring(after.awaiting.attempt)}` else after.checkpoint.status}`
		)

		local logOk, logEvents, logDetail = checkEventLog(dir, eventListSchema, loadedSchemas)
		local givenIdx: number?, warnedIdx: number? = nil, nil
		local warnedEvent: schema.RunEvent? = nil
		for idx, ev in logEvents do
			if ev.kind == "answer.given" and ev.node == "review" and ev.option == "revise" then
				givenIdx = idx
			elseif ev.kind == "answer.warned" then
				warnedIdx = idx
				warnedEvent = ev
			end
		end
		report(
			logOk
				and givenIdx ~= nil
				and warnedIdx ~= nil
				and givenIdx < warnedIdx
				and warnedEvent ~= nil
				and warnedEvent.node == "review"
				and warnedEvent.to == "implement"
				and warnedEvent.commands ~= nil
				and #warnedEvent.commands == 1
				and warnedEvent.commands[1] == disallowedCmd
				and warnedEvent.allowed ~= nil
				and table.find(warnedEvent.allowed, allowedCmd) ~= nil
				and typeof(warnedEvent.warning) == "string"
				and contains(warnedEvent.warning, disallowedCmd),
			"answer.warned is written to events.jsonl after answer.given and validates against schemas/run-event.json",
			`{logDetail}; given={tostring(givenIdx)}; warned={tostring(warnedIdx)}; event={if warnedEvent then runtime.jsonEncode(warnedEvent) else "nil"}`
		)

		local runReport = runtime.readFile(`{dir}/report.md`)
		report(
			contains(runReport, "## Warnings")
				and contains(runReport, disallowedCmd)
				and contains(runReport, allowedCmd),
			"the run's report shows the warning under ## Warnings",
			string.match(runReport, "## Warnings\n\n([^\n]+)") or "no Warnings section"
		)

		local reopenedCommands = commandsSection(reopenedPacket)
		local initialCommands = commandsSection(beforePacket)
		local legacyPacket = agent.render({
			packet = 8,
			run = "legacy-run",
			node = "implement",
			attempt = 2,
			workspace = "/tmp/ws",
			branch = "main",
			commands = { allowedCmd },
			show = "show",
			done = "done",
			told = { by = "Reviewer", note = noteText, to = "implement", from = "review" },
		})
		report(
			contains(reopenedCommands, "refused by the client")
				and contains(reopenedCommands, "commit plan")
				and contains(reopenedCommands, "rather than stopping")
				and not contains(initialCommands, "refused by the client")
				and not contains(commandsSection(legacyPacket), "refused by the client"),
			"the reopened node's packet adds the client refusal line under ## Commands without altering initial or legacy packets",
			string.match(reopenedCommands, "(A command not on this list[^\n]*)") or "missing line"
		)

		cleanup(f, dir)
	end

	-- 3. Non-warning revise notes (exact allowed command, unquoted prose, quoted
	--    file name) and an accept note with a quoted disallowed command do not warn.
	do
		local impl = shared.registry()
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f)
		local dir = shared.start(f, "interactive", wf, impl).dir
		shared.drive(dir, "good", impl)

		local logs: { string } = {}
		local cleanNote = 'Re-run `  lune run build.luau  `, check "src/hello.txt", and avoid lune run build.luau --extra.'
		local resumed, err = workflow.resume({
			dir = dir,
			answer = "revise",
			to = "implement",
			note = cleanNote,
			by = "Reviewer",
			implementations = impl,
			log = function(line: string)
				table.insert(logs, line)
			end,
		})
		local joinedLogs = table.concat(logs, "\n")
		local logOk, logEvents, logDetail = checkEventLog(dir, eventListSchema, loadedSchemas)
		local warnedCount = 0
		for _, ev in logEvents do
			if ev.kind == "answer.warned" then
				warnedCount += 1
			end
		end
		local runReport = runtime.readFile(`{dir}/report.md`)
		local reopenedCommands = commandsSection(runtime.readFile(`{dir}/packets/implement-2.md`))
		report(
			err == nil
				and resumed ~= nil
				and resumed.awaiting ~= nil
				and resumed.awaiting.node == "implement"
				and logOk
				and warnedCount == 0
				and not contains(joinedLogs, "warning: review note names")
				and not contains(runReport, "## Warnings")
				and contains(reopenedCommands, "refused by the client"),
			"a revise note with an exact allowed command, unquoted prose, and a quoted file name does not warn or emit answer.warned, while the reopened packet still carries the refusal line",
			`{logDetail}; warnedCount={warnedCount}; err={tostring(err)}`
		)

		-- Finish the revised pass and verify accept with a quoted disallowed command does not warn.
		shared.drive(dir, "good", impl)
		local acceptLogs: { string } = {}
		local accepted, acceptErr = workflow.resume({
			dir = dir,
			answer = "accept",
			note = "Reviewed after checking `lune run build.luau --all-targets` locally.",
			by = "Reviewer",
			implementations = impl,
			log = function(line: string)
				table.insert(acceptLogs, line)
			end,
		})
		local acceptOk, acceptEvents = checkEventLog(dir, eventListSchema, loadedSchemas)
		local acceptWarned = 0
		for _, ev in acceptEvents do
			if ev.kind == "answer.warned" then
				acceptWarned += 1
			end
		end
		report(
			acceptErr == nil
				and accepted ~= nil
				and accepted.checkpoint.status == "finished"
				and acceptOk
				and acceptWarned == 0
				and not contains(table.concat(acceptLogs, "\n"), "warning: review note names"),
			"an accept answer whose note quotes a disallowed command does not warn or emit answer.warned",
			`status={if accepted then accepted.checkpoint.status else "nil"}; warned={acceptWarned}; err={tostring(acceptErr)}`
		)

		cleanup(f, dir)
	end
end
