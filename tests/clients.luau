--!strict
-- What a run asks of the clients its launchers start, and what it makes of
-- one that never starts. On fixture runs worked by fixture launchers:
--
-- - a reader says whether a session ended in an error before taking a turn,
--   and never says so of one that worked;
-- - a client whose stream ends so is not judged: the node waits on the same
--   attempt, with the client's message, until a person resumes it with a
--   client, while an error after turns is judged as before;
-- - a run's model input goes to the launcher the run was started with alone,
--   another's client gets none, or the one given with the resume, and the
--   record says which each attempt asked for and why.
--
-- Run from tests/run. The launched runs need Lune: a launcher's client must
-- be stoppable.

local fixtures = require("./fixtures/sprint/fixture")
local harness = require("@harness")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- The arguments a launched client was given, from its transcript's first line.
local function argsOf(dir: string, transcript: string): { string }
	local path = `{dir}/{transcript}`
	if not runtime.isFile(path) then
		return {}
	end
	local first = string.match(runtime.readFile(path), "^[^\n]*") :: string
	local ok, decoded = pcall(runtime.jsonDecode, first)
	return if ok and typeof(decoded) == "table" and typeof((decoded :: any).args) == "table" then (decoded :: any).args else {}
end

local function asks(args: { string }): string?
	local at = table.find(args, "--model")
	return if at then args[at + 1] else nil
end

-- The done event a fixture reader process gives for these lines.
local function doneOf(lines: { string }): any
	local reader, openErr = harness.openReader(runs.READER)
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

local function readers(report: Report)
	local unstarted = doneOf({ trim(runtime.readFile(runs.UNSTARTED)) })
	local later = doneOf({ '{"kind":"done","ok":false,"output":"stopped","cost":0.1,"turns":3,"reason":"error_during_execution"}' })
	local exhausted = doneOf({ trim(runtime.readFile(runs.EXHAUSTED)) })
	report(
		unstarted ~= nil
			and unstarted.unstarted == true
			and string.find(unstarted.reason or "", "not recognized", 1, true) ~= nil
			and later ~= nil
			and later.unstarted == nil
			and exhausted ~= nil
			and exhausted.unstarted == nil,
		"the fixture reader distinguishes an unstarted error from an error after turns or an exhausted budget",
		`unstarted={tostring(unstarted and unstarted.unstarted)}; later={tostring(later and later.unstarted)}; exhausted={tostring(exhausted and exhausted.unstarted)}`
	)
end

-- A client that ends in an error before its first turn is not judged.
local function unstarted(report: Report)
	local f, file, child = runs.setup()
	fixtures.launcher(f, { id = "unstarted", command = { runtime.executable, "run", runs.REPLAY, runs.UNSTARTED, "1" }, spend = false, reader = runs.READER })
	local started = child({ file, "--input", `brief={f.brief}`, "--launcher", "unstarted" })
	local dir = runs.only(f)
	local view = workflow.read(dir)
	local working = view.checkpoint.working
	local session = if working then working.sessions[1] else nil
	report(
		not started.ok
			and view.checkpoint.status == "awaiting"
			and view.awaiting ~= nil
			and view.awaiting.kind == "agent"
			and view.awaiting.attempt == 1
			and working ~= nil
			and working.attempt == 1
			and #working.checks == 0
			and session ~= nil
			and session.unstarted == true
			and string.find(session.reason or "", "not recognized as a known model", 1, true) ~= nil
			and not runtime.isFile(`{dir}/packets/implement-2.md`)
			and #runs.implements(dir) == 0,
		"a client whose stream ends in an error before its first turn: its message recorded, no check run, no attempt 2 opened, and the run waits on attempt 1",
		`{view.checkpoint.status}; {if session then `{tostring(session.unstarted)}: {tostring(session.reason)}` else "no session"}; {if working then #working.checks else -1} check(s)`
	)
	report(
		string.find(started.stdout, "implement: its client ended before taking a turn", 1, true) ~= nil,
		"limen run says the client ended before taking a turn and the run waits on the same attempt",
		trim(string.sub(started.stdout, -300))
	)
	child({ "--resume", dir, "--launcher", "scripted" })
	local record = runs.implements(dir)[1]
	local details: any = if record then record.details else {}
	local sessions = details.sessions or {}
	report(
		record ~= nil
			and record.status == "passed"
			and record.attempts == 1
			and #sessions == 2
			and sessions[1].unstarted == true
			and sessions[1].transcript == "sessions/implement-1-1.txt"
			and sessions[2].transcript == "sessions/implement-1-2.txt",
		"resumed with a working client, the same attempt is worked and passes, its record keeping the session that never started",
		if record then `{record.status}: {record.summary}; {#sessions} session(s)` else "no record"
	)
	runs.cleanup(f, dir)

	-- An error after turns is judged on what the client left.
	local g, gFile, gChild = runs.setup()
	runtime.writeFile(
		`{g.base}/errored.jsonl`,
		'{"kind":"done","ok":false,"output":"stopped","cost":0.1,"turns":3,"reason":"error_during_execution"}\n'
	)
	fixtures.launcher(g, { id = "errored", command = { runtime.executable, "run", runs.REPLAY, `{g.base}/errored.jsonl`, "1" }, spend = true, reader = runs.READER })
	gChild({ gFile, "--input", `brief={g.brief}`, "--launcher", "errored" })
	local gDir = runs.only(g)
	local judged = runs.implements(gDir)[1]
	report(
		judged ~= nil and #(judged.checks or {}) > 0,
		"a client that errs after taking turns keeps today's path: its checks judge what it left",
		if judged then `{judged.status}: {judged.summary}` else workflow.read(gDir).checkpoint.status
	)
	runs.cleanup(g, gDir)
end

-- A model belongs to the launcher the run was started with.
local function models(report: Report)
	local f, file, child = runs.setup()
	for _, id in { "first", "second" } do
		fixtures.launcher(f, { id = id, command = { runtime.executable, "run", runs.REPLAY, runs.PRICED, "0", { "--model", "{model}" } }, spend = true, reader = runs.READER })
	end
	child({ file, "--input", `brief={f.brief}`, "--input", "model=x", "--launcher", "first" })
	local dir = runs.only(f)
	local refused = child({ "--resume", dir, "--answer", "revise", "--launcher", "none", "--input", "model=y" })
	child({ "--resume", dir, "--answer", "revise", "--launcher", "second" })
	child({ "--resume", dir, "--answer", "revise", "--launcher", "second", "--input", "model=y" })
	local given = {}
	for _, visit in runs.implements(dir) do
		local session = ((visit.details :: any).sessions or {})[1] or {}
		table.insert(given, tostring(asks(argsOf(dir, session.transcript or ""))))
	end
	report(
		#given == 3 and given[1] == "x" and given[2] == "nil" and given[3] == "y",
		"a run started with model=x on one launcher: that launcher's client asks for x, another's for no model, and with --input model=y on the resume, for y",
		`asked for {table.concat(given, ", ")}`
	)
	local said = {}
	for _, visit in runs.implements(dir) do
		local session = ((visit.details :: any).sessions or {})[1] or {}
		table.insert(said, `{tostring(session.model)} ({tostring(session.modelWhy)})`)
	end
	report(
		#said == 3
			and string.find(said[1], "x (the run's model input, for first", 1, true) == 1
			and string.find(said[2], "nil (the run's model input x is for first", 1, true) == 1
			and string.find(said[3], "y (given with the resume, for second", 1, true) == 1,
		"the record says which model each attempt asked for, and why",
		table.concat(said, " | ")
	)
	report(
		not refused.ok and string.find(refused.stderr, "goes with --launcher", 1, true) ~= nil,
		"a model given with a resume that waits for a client is refused",
		trim(refused.stderr)
	)
	runs.cleanup(f, dir)
end

return function(report: Report)
	if runtime.lacks.spawn then
		runtime.print(`skip  readers, clients that never start, and models per launcher: {runtime.name} cannot run a reader or stop a client it starts, so this runs on Lune`)
		return
	end
	readers(report)
	unstarted(report)
	models(report)
end
