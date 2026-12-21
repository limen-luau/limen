--!strict
-- Interrupted sessions: a client cut off by its connection or exiting without
-- reporting a done event is retried on the same attempt after fixed waits,
-- judged by nothing, and recorded in the node's details and the run's report.
--
--   interrupted once then finishing   passes on the same attempt
--   interrupted three times           leaves the node open, no attempt spent
--   exits with no done event          counts as interrupted and is retried
--   finishes with a refusal           is not retried; checks judge what it left
--
-- Run from tests/run or tests/only interrupted-sessions. Needs Lune.

local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local CLIENT = `{fixtures.ROOT}/tests/fixtures/pull/interrupted-client.luau`

local function launcherFor(id: string, stateFile: string, actions: { string }): schema.Launcher
	local command: { schema.LauncherArg } = { runtime.executable, "run", CLIENT, stateFile, "{run}" }
	for _, action in actions do
		table.insert(command, action)
	end
	return {
		id = id,
		command = command,
		spend = false,
		reader = runs.READER,
	}
end

local function startsOf(stateFile: string): number
	if not runtime.isFile(stateFile) then
		return 0
	end
	return tonumber((string.gsub(runtime.readFile(stateFile), "%s+", ""))) or 0
end

local function setupRun(): (fixtures.Fixture, workflow.View, workflow.Implementations)
	local f = fixtures.new(nil)
	local impl = shared.registry()
	local wfFile = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = 120 } } },
		{ usd = 10, visits = 6 }
	)
	local started = shared.start(f, "chained", wfFile, impl)
	return f, started, impl
end

return function(report: Report)
	report(
		#launch.RETRY_WAITS == 2 and launch.RETRY_WAITS[1] > 0 and launch.RETRY_WAITS[2] > launch.RETRY_WAITS[1],
		"default retry waits allow at most two retries, with the second wait longer than the first",
		`waits: {launch.RETRY_WAITS[1]}s, {launch.RETRY_WAITS[2]}s`
	)

	if runtime.lacks.spawn then
		runtime.print(`skip  interrupted sessions: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	-- 1. Interrupted once, then finishing passes on the same attempt.
	do
		local f, started, impl = setupRun()
		local stateFile = `{f.base}/once.count`
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = launcherFor("once", stateFile, { "interrupted:the connection dropped", "good" }),
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		local sessions = details.sessions or {}
		local interruptions = details.interruptions or {}
		local reportText = if runtime.isFile(`{started.dir}/report.md`) then runtime.readFile(`{started.dir}/report.md`) else ""
		local sprintRecordFile = `{f.repo}/{f.layout.root}/{f.layout.records}/3_greetings/say-hello.md`
		local sprintRecord = if runtime.isFile(sprintRecordFile) then runtime.readFile(sprintRecordFile) else ""
		report(
			err == nil
				and outcome ~= nil
				and outcome.interrupted == nil
				and view.checkpoint.status == "finished"
				and startsOf(stateFile) == 2
				and record ~= nil
				and record.status == "passed"
				and record.attempts == 1
				and not runtime.isFile(`{started.dir}/packets/implement-2.md`)
				and #sessions == 2
				and sessions[1].interrupted == true
				and sessions[1].wait == 0
				and sessions[2].ok == true
				and #interruptions == 1
				and interruptions[1].reason == "the connection dropped"
				and interruptions[1].wait == 0,
			"interrupted once then finishing passes on the same attempt, with no second attempt opened and the interruption in the node's details",
			`status={view.checkpoint.status}; starts={startsOf(stateFile)}; attempts={tostring(record and record.attempts)}; interruptions={#interruptions}`
		)
		report(
			string.find(reportText, "## Interruptions", 1, true) ~= nil
				and string.find(reportText, "the connection dropped", 1, true) ~= nil
				and string.find(reportText, "waited 0s before the next try", 1, true) ~= nil
				and string.find(sprintRecord, "## Interruptions", 1, true) ~= nil
				and string.find(sprintRecord, "the connection dropped", 1, true) ~= nil
				and string.find(sprintRecord, "waited 0s before the next try", 1, true) ~= nil,
			"the run's report and record name the interruption, the reader's reason, and the wait before the next try",
			`report={string.find(reportText, "the connection dropped", 1, true) ~= nil}, record={string.find(sprintRecord, "the connection dropped", 1, true) ~= nil}`
		)
		runs.cleanup(f, started.dir)
	end

	-- 2. Interrupted three times leaves the node open with no attempt spent.
	do
		local f, started, impl = setupRun()
		local stateFile = `{f.base}/thrice.count`
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = launcherFor("thrice", stateFile, {
				"interrupted:connection dropped",
				"interrupted:service unavailable",
				"interrupted:connection reset",
			}),
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		local working = view.checkpoint.working
		local sessions = if working then working.sessions else {}
		local reportText = if runtime.isFile(`{started.dir}/report.md`) then runtime.readFile(`{started.dir}/report.md`) else ""
		report(
			err == nil
				and outcome ~= nil
				and outcome.interrupted == "implement"
				and startsOf(stateFile) == 3
				and view.checkpoint.status == "awaiting"
				and view.awaiting ~= nil
				and view.awaiting.kind == "agent"
				and view.awaiting.node == "implement"
				and view.awaiting.attempt == 1
				and working ~= nil
				and working.attempt == 1
				and #working.checks == 0
				and #runs.implements(started.dir) == 0
				and not runtime.isFile(`{started.dir}/packets/implement-2.md`)
				and #sessions == 3
				and sessions[1].interrupted == true
				and sessions[1].reason == "connection dropped"
				and sessions[1].wait == 0
				and sessions[2].interrupted == true
				and sessions[2].reason == "service unavailable"
				and sessions[2].wait == 0
				and sessions[3].interrupted == true
				and sessions[3].reason == "connection reset"
				and sessions[3].wait == nil,
			"interrupted three times leaves the node open on attempt 1 with no checks run and no attempt spent",
			`interrupted={tostring(outcome and outcome.interrupted)}; starts={startsOf(stateFile)}; status={view.checkpoint.status}; sessions={#sessions}`
		)
		report(
			string.find(reportText, "connection dropped; waited 0s before the next try", 1, true) ~= nil
				and string.find(reportText, "service unavailable; waited 0s before the next try", 1, true) ~= nil
				and string.find(reportText, "connection reset; no further try, left open", 1, true) ~= nil,
			"the open run's report lists all three interruptions with their reasons and waits",
			`report len={#reportText}`
		)
		-- Resuming with a working client finishes on the same attempt.
		local resumeState = `{f.base}/resume.count`
		local resumed, resumeErr = launch.drive({
			dir = started.dir,
			launcher = launcherFor("resumed", resumeState, { "good" }),
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		report(
			resumeErr == nil
				and resumed ~= nil
				and resumed.view.checkpoint.status == "finished"
				and record ~= nil
				and record.attempts == 1
				and #(details.interruptions or {}) == 3,
			"resuming after three interruptions finishes on attempt 1 and keeps all three interruptions in the node's details",
			`status={tostring(resumed and resumed.view.checkpoint.status)}; attempts={tostring(record and record.attempts)}; interruptions={#(details.interruptions or {})}`
		)
		runs.cleanup(f, started.dir)
	end

	-- 3. A client that exits with no done event counts as interrupted.
	do
		local f, started, impl = setupRun()
		local stateFile = `{f.base}/nodone.count`
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = launcherFor("nodone", stateFile, { "no-done", "good" }),
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		local interruptions = details.interruptions or {}
		local reportText = if runtime.isFile(`{started.dir}/report.md`) then runtime.readFile(`{started.dir}/report.md`) else ""
		report(
			err == nil
				and outcome ~= nil
				and view.checkpoint.status == "finished"
				and startsOf(stateFile) == 2
				and record ~= nil
				and record.status == "passed"
				and record.attempts == 1
				and #interruptions == 1
				and string.find(interruptions[1].reason or "", "without reporting a result", 1, true) ~= nil
				and interruptions[1].wait == 0
				and string.find(reportText, "without reporting a result", 1, true) ~= nil,
			"a client that exits with no done event counts as interrupted, is retried on the same attempt, and is named in details and report",
			`starts={startsOf(stateFile)}; reason={tostring(interruptions[1] and interruptions[1].reason)}`
		)
		runs.cleanup(f, started.dir)
	end

	-- 4. A client that finishes with a refusal is not retried.
	do
		local f, started, impl = setupRun()
		local stateFile = `{f.base}/refused.count`
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = launcherFor("refused", stateFile, { "refused", "good" }),
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		local sessions = details.sessions or {}
		report(
			err == nil
				and outcome ~= nil
				and outcome.interrupted == nil
				and startsOf(stateFile) == 1
				and record ~= nil
				and record.status == "failed"
				and #(record.checks or {}) > 0
				and details.interruptions == nil
				and #sessions == 1
				and sessions[1].interrupted == nil,
			"a client that finishes with a refusal is not retried, and its checks judge what it left",
			`starts={startsOf(stateFile)}; status={tostring(record and record.status)}; checks={if record and record.checks then #record.checks else 0}`
		)
		runs.cleanup(f, started.dir)
	end
end
