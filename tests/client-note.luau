--!strict
-- A note given with `limen run --resume <id> [--launcher <id>] --note "<text>"`
-- when a run waits on a client at an agent node opens the next attempt with
-- the note in its packet, records who gave it in events.jsonl, keeps the
-- worktree's changes, reaches only that next attempt (never later attempts or
-- later nodes), leaves `--resume --launcher` without a note unchanged, and is
-- refused when the run is not waiting on a client at an agent node.
--
-- Run from tests/run or tests/only client-note.

local events = require("@workflow/events")
local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local NOTE = "the test suite hung waiting on stdin; pass --non-interactive"
local WIP_HELLO = "hello, work in progress\n"
local WIP_FILE = "src/wip.txt"
local WIP_CONTENT = "work left by attempt 1 before timeout\n"

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function messageOf(result: runtime.RunResult): string
	return trim(if result.stderr ~= "" then result.stderr else result.stdout)
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function limen(f: fixtures.Fixture, file: string, verb: string, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "", LIMEN_TEST_WORKFLOW = file } })
end

local function only(f: fixtures.Fixture): string
	local id = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		if runtime.isFile(`{f.base}/runs/{name}/run.json`) then
			id = name
		end
	end
	return `{f.base}/runs/{id}`
end

local function waitsOn(dir: string): string
	local view = workflow.read(dir)
	return if view.awaiting then `{view.awaiting.node}#{view.awaiting.attempt or 0}` else view.checkpoint.status
end

local function packetText(dir: string, name: string): string
	local file = `{dir}/packets/{name}.md`
	return if runtime.isFile(file) then runtime.readFile(file) else ""
end

local function packetData(dir: string, name: string): { [string]: any }
	local file = `{dir}/packets/{name}.json`
	return if runtime.isFile(file) then runtime.jsonDecode(runtime.readFile(file)) :: any else {}
end

local function heldHash(data: { [string]: any }, path: string): string?
	for _, entry in if typeof(data.held) == "table" then data.held else {} do
		if typeof(entry) == "table" and entry.path == path then
			return entry.sha256
		end
	end
	return nil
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

-- Checks every line of events.jsonl against schemas/run-event.json and
-- schema.validate.runEvent with strict sequential numbering.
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
		report(false, "schemas/run-event.json loads for client-note tests", joined(schemaIssues))
		return
	end
	local eventListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/run-event.json" },
	}
	local impl = shared.registry()

	-- 1. Timed-out agent node resumed with --note: next attempt gets the note,
	--    attempt.noted event is written, worktree keeps its uncommitted work,
	--    later nodes never see the note, and notes at review or after finish
	--    are refused.
	do
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f, {
			implement = { retries = 1, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 2 } },
		})
		local dir = shared.start(f, "interactive", wf, impl).dir
		local worktreeDir = workflow.read(dir).checkpoint.state.worktree.dir :: string
		-- Uncommitted work left in the worktree during attempt 1.
		runtime.writeFile(`{worktreeDir}/src/hello.txt`, WIP_HELLO)

		if not runtime.lacks.spawn then
			fixtures.fastScripted(f, "scripted-hang", "hang")
			fixtures.fastScripted(f, "scripted", "good")
			local stopped = limen(f, wf, "run", { "--resume", dir, "--launcher", "scripted-hang" })
			local hungView = workflow.read(dir)
			local firstSession = ((hungView.checkpoint.working or {} :: any).sessions or {})[1] or {}
			report(
				stopped.code == 1 and firstSession.timedOut == true and waitsOn(dir) == "implement#1",
				"a client that hangs is stopped at its wall-time limit, leaving implement#1 waiting",
				`code={stopped.code}; reason={tostring(firstSession.reason)}; waits={waitsOn(dir)}`
			)
		else
			workflow.launch(dir, { launcher = "scripted-hang", attempt = 1 })
			workflow.client(dir, { launcher = "scripted-hang", attempt = 1, workspace = worktreeDir, seconds = 2, ok = false, timedOut = true, reason = "timed out after 2 seconds" })
			report(waitsOn(dir) == "implement#1", "run waits on a client at implement#1 after a timed-out session", waitsOn(dir))
		end

		-- Blank note is refused and leaves attempt 1 untouched.
		local blank = limen(f, wf, "run", { "--resume", dir, "--launcher", "none", "--note", "   " })
		local blankOut = messageOf(blank)
		report(
			blank.code == 2
				and contains(blankOut, "must not be empty")
				and waitsOn(dir) == "implement#1"
				and not runtime.isFile(`{dir}/packets/implement-2.md`),
			"a blank --note on a waiting client is refused without opening attempt 2",
			`code={blank.code}; output={blankOut}`
		)

		-- Resume with --note (and --launcher scripted when spawn is available).
		local resumeArgs = if not runtime.lacks.spawn
			then { "--resume", dir, "--launcher", "scripted", "--note", NOTE }
			else { "--resume", dir, "--launcher", "none", "--note", NOTE }
		local resumed = limen(f, wf, "run", resumeArgs)
		if runtime.lacks.spawn then
			shared.drive(dir, "good", impl)
		end

		local p2Data = packetData(dir, "implement-2")
		local p2Text = packetText(dir, "implement-2")
		local told = p2Data.told
		local giver = if typeof(told) == "table" and typeof(told.by) == "string" then told.by else ""
		local expectedLine = `\n{giver}, who sent the work back to implement, said: {NOTE}\n`
		report(
			resumed.ok
				and typeof(told) == "table"
				and giver ~= ""
				and told.note == NOTE
				and told.to == "implement"
				and contains(p2Text, "\n## An earlier attempt was not accepted\n")
				and contains(p2Text, expectedLine),
			"resuming with --note starts implement attempt 2 with the note in its packet in review-note place and form",
			if p2Text ~= "" then string.match(p2Text, "## An earlier attempt was not accepted\n\n(.-)\n## ") or "no section" else trim(resumed.stdout .. resumed.stderr)
		)

		-- Attempt 2 opened on the worktree's exact uncommitted content from attempt 1.
		local wipHash = runtime.sha256(WIP_HELLO)
		report(
			heldHash(p2Data, "src/hello.txt") == wipHash and contains(p2Text, "\n- src/hello.txt, left by attempt 1\n"),
			"the worktree kept its uncommitted changes when attempt 2 opened, and attempt 2's packet listed them",
			`heldHash={tostring(heldHash(p2Data, "src/hello.txt"))}; want={wipHash}`
		)

		-- Event log: attempt.noted written with who gave it, ordered before attempt.started for attempt 2.
		local logOk, logEvents, logDetail = checkEventLog(dir, eventListSchema, loadedSchemas)
		local notedIdx: number?, started2Idx: number? = nil, nil
		local notedEvent: schema.RunEvent? = nil
		for idx, ev in logEvents do
			if ev.kind == "attempt.noted" then
				notedIdx = idx
				notedEvent = ev
			elseif ev.kind == "attempt.started" and ev.node == "implement" and ev.attempt == 2 then
				started2Idx = idx
			end
		end
		report(
			logOk
				and notedIdx ~= nil
				and started2Idx ~= nil
				and notedIdx < started2Idx
				and notedEvent ~= nil
				and notedEvent.node == "implement"
				and notedEvent.attempt == 2
				and notedEvent.by == "person"
				and notedEvent.name == giver
				and notedEvent.note == NOTE,
			"attempt.noted is written to events.jsonl naming who gave the note before attempt.started and validates against schemas/run-event.json",
			`{logDetail}; notedIdx={tostring(notedIdx)}; started2Idx={tostring(started2Idx)}; event={if notedEvent then runtime.jsonEncode(notedEvent) else "nil"}`
		)

		-- Trap: later nodes (condense, document) never receive the note.
		local condenseText = packetText(dir, "condense-1")
		local documentText = packetText(dir, "document-1")
		report(
			waitsOn(dir) == "review#0"
				and condenseText ~= ""
				and documentText ~= ""
				and packetData(dir, "condense-1").told == nil
				and packetData(dir, "document-1").told == nil
				and not contains(condenseText, NOTE)
				and not contains(documentText, NOTE),
			"the client note reaches only implement and never leaks to later nodes (condense, document)",
			`waits={waitsOn(dir)}; condenseLen={#condenseText}; documentLen={#documentText}; condenseTold={tostring(packetData(dir, "condense-1").told ~= nil)}; documentTold={tostring(packetData(dir, "document-1").told ~= nil)}`
		)

		-- Refusal on a run waiting on a person (review).
		local eventsBeforeRefusal = #logEvents
		local atPerson = limen(f, wf, "run", { "--resume", dir, "--launcher", "none", "--note", "this should be refused" })
		local atPersonOut = messageOf(atPerson)
		local _, eventsAfterRefusal = checkEventLog(dir, eventListSchema, loadedSchemas)
		report(
			atPerson.code == 2
				and contains(atPersonOut, "waits on a person at review")
				and contains(atPersonOut, "not on a client at an agent node")
				and waitsOn(dir) == "review#0"
				and #eventsAfterRefusal == eventsBeforeRefusal,
			"a note given on a run waiting on a person at review is refused, saying why, without mutating the run",
			`code={atPerson.code}; output={atPersonOut}`
		)

		-- Refusal on a finished run.
		workflow.resume({ dir = dir, answer = "accept", by = "Reviewer", implementations = impl })
		local atFinished = limen(f, wf, "run", { "--resume", dir, "--launcher", "none", "--note", "too late" })
		local atFinishedOut = messageOf(atFinished)
		report(
			atFinished.code == 2
				and contains(atFinishedOut, "the run is finished")
				and contains(atFinishedOut, "not waiting on a client at an agent node"),
			"a note given on a finished run is refused, saying why",
			`code={atFinished.code}; output={atFinishedOut}`
		)

		cleanup(f, dir)
	end

	-- 2. Trap: the note reaches only the next attempt of that node, not a
	--    subsequent retry attempt of the same node when attempt 2 fails a check,
	--    and untracked files in the worktree stay untouched across the resume.
	do
		local f = fixtures.new(nil)
		local wf = shared.implementOnlyWorkflow(f, {
			implement = { retries = 2, checks = { "ownership", "paths" } },
		}, nil, { "plan" })
		local dir = shared.start(f, "interactive", wf, impl).dir
		local wt = workflow.read(dir).checkpoint.state.worktree
		runtime.writeFile(`{wt.dir}/{WIP_FILE}`, WIP_CONTENT)

		local resumed, err = workflow.resume({
			dir = dir,
			note = NOTE,
			by = "Orchestrator",
			implementations = impl,
		})
		local wipKept = runtime.isFile(`{wt.dir}/{WIP_FILE}`) and runtime.readFile(`{wt.dir}/{WIP_FILE}`) == WIP_CONTENT
		report(
			err == nil and resumed ~= nil and waitsOn(dir) == "implement#2" and contains(packetText(dir, "implement-2"), NOTE) and wipKept,
			"workflow.resume with a note opens attempt 2 with the note while keeping untracked worktree changes",
			`err={tostring(err)}; waits={waitsOn(dir)}; wipKept={tostring(wipKept)}`
		)

		-- Attempt 2 edits outside owns -> fails ownership check -> opens attempt 3.
		runtime.writeFile(`{wt.dir}/docs/guide.md`, "# Guide\n\nUnauthorized edit.\n")
		workflow.resume({ dir = dir, closing = { by = "client" }, implementations = impl })
		local p3Text = packetText(dir, "implement-3")
		local p3Data = packetData(dir, "implement-3")
		report(
			waitsOn(dir) == "implement#3" and p3Data.told == nil and not contains(p3Text, NOTE),
			"when attempt 2 fails a check and opens attempt 3, attempt 3 does not carry the client note",
			`waits={waitsOn(dir)}; p3Told={tostring(p3Data.told ~= nil)}`
		)

		cleanup(f, dir)
	end

	-- 3. Trap: --resume --launcher without a note keeps behaving identically to
	--    today (stays on attempt 1, opens no attempt 2, emits no attempt.noted).
	if not runtime.lacks.spawn then
		local f = fixtures.new(nil)
		fixtures.fastScripted(f, "scripted-hang", "hang")
		fixtures.fastScripted(f, "scripted", "good")
		local wf = shared.implementOnlyWorkflow(f, {
			implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 2 } },
		}, nil, { "plan" })
		limen(f, wf, "run", { wf, "--input", `brief={f.brief}`, "--policy", "chained", "--launcher", "scripted-hang" })
		local dir = only(f)
		local resumed = limen(f, wf, "run", { "--resume", dir, "--launcher", "scripted" })
		local after = workflow.read(dir)
		local implRecord: workflow.NodeRecord? = nil
		for _, entry in after.records do
			if entry.id == "implement" and not entry.asCheck then
				implRecord = entry
			end
		end
		local logOk, logEvents = checkEventLog(dir, eventListSchema, loadedSchemas)
		local notedCount = 0
		for _, ev in logEvents do
			if ev.kind == "attempt.noted" then
				notedCount += 1
			end
		end
		report(
			resumed.ok
				and after.checkpoint.status == "finished"
				and implRecord ~= nil
				and implRecord.attempts == 1
				and not runtime.isFile(`{dir}/packets/implement-2.md`)
				and logOk
				and notedCount == 0,
			"--resume --launcher without a note keeps working attempt 1, opens no attempt 2, and emits no attempt.noted",
			`status={after.checkpoint.status}; attempts={tostring(implRecord and implRecord.attempts)}; noted={notedCount}`
		)
		cleanup(f, dir)
	end
end
