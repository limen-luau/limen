--!strict
-- Run event logs (`runs/<id>/events.jsonl`) and the active runs index
-- (`runs/active.json`):
--
-- - a scripted sprint's events appear in order with `seq` strictly increasing;
-- - a run paused and resumed continues `seq` without reuse;
-- - `active.json` lists a waiting run (working, waiting-for-client,
--   awaiting-answer) and drops it when it finishes or stops;
-- - two processes updating `active.json` concurrently both keep their entries
--   and a reader never sees invalid JSON mid-update;
-- - every event and every index snapshot validates against its published
--   JSON Schema (`schemas/run-event.json`, `schemas/active-runs.json`);
-- - an event log write failure is reported in output and never blocks a run.
--
-- Run from tests/run or tests/only run-events.

local events = require("@workflow/events")
local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local nodes = require("./fixtures/workflows/nodes")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

-- Checks every event line in `dir/events.jsonl` against schemas/run-event.json
-- and verifies `seq` counts strictly from 1 with no gaps or duplicates.
local function checkEventLog(
	dir: string,
	eventListSchema: { [string]: any },
	loadedSchemas: { [string]: { [string]: any } }
): (boolean, { schema.RunEvent }, string)
	local path = `{dir}/{events.LOG}`
	if not runtime.isFile(path) then
		return false, {}, `{path} does not exist`
	end
	local raw = runtime.readFile(path)
	local decoded: { schema.RunEvent } = {}
	local lineNo = 0
	for line in string.gmatch(raw, "[^\r\n]+") do
		lineNo += 1
		local ok, value = pcall(runtime.jsonDecode, line)
		if not ok or typeof(value) ~= "table" then
			return false, decoded, `line {lineNo}: invalid JSON`
		end
		local event = value :: schema.RunEvent
		if event.seq ~= lineNo then
			return false, decoded, `line {lineNo}: expected seq {lineNo}, got {tostring(event.seq)}`
		end
		table.insert(decoded, event)
	end
	if #decoded == 0 then
		return false, decoded, "events.jsonl is empty"
	end
	local issues, errs = schema.checker.check(eventListSchema, decoded, {
		root = "events",
		schemas = loadedSchemas,
	})
	if #errs > 0 or issues == nil or #issues > 0 then
		return false, decoded, `schema={joined(errs)}; value={joined(issues)}`
	end
	return true, decoded, `{#decoded} event(s), seq 1..{#decoded}`
end

-- Checks `runsDir/active.json` against schemas/active-runs.json.
local function checkActiveIndex(
	runsDir: string,
	indexSchema: { [string]: any },
	loadedSchemas: { [string]: { [string]: any } }
): (boolean, schema.ActiveRuns?, string)
	local path = `{runsDir}/{events.INDEX}`
	if not runtime.isFile(path) then
		return false, nil, `{path} does not exist`
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(path))
	if not ok or typeof(decoded) ~= "table" then
		return false, nil, "active.json is not valid JSON"
	end
	local issues, errs = schema.checker.check(indexSchema, decoded, {
		root = "activeRuns",
		schemas = loadedSchemas,
	})
	if #errs > 0 or issues == nil or #issues > 0 then
		return false, nil, `schema={joined(errs)}; value={joined(issues)}`
	end
	return true, decoded :: schema.ActiveRuns, `{#((decoded :: schema.ActiveRuns).runs)} active run(s)`
end

local function findActive(index: schema.ActiveRuns?, id: string): schema.ActiveRun?
	if not index then
		return nil
	end
	for _, entry in index.runs do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

local function findKind(list: { schema.RunEvent }, kind: string, predicate: ((schema.RunEvent) -> boolean)?): (number?, schema.RunEvent?)
	for index, event in list do
		if event.kind == kind and (predicate == nil or predicate(event)) then
			return index, event
		end
	end
	return nil, nil
end

return function(report: Report)
	local loadedSchemas, schemaIssues = schema.load.schemas("schemas")
	if not loadedSchemas then
		report(false, "published schemas load cleanly", joined(schemaIssues))
		return
	end
	local eventSchema = loadedSchemas["run-event.json"]
	local indexSchema = loadedSchemas["active-runs.json"]
	report(
		eventSchema ~= nil and indexSchema ~= nil,
		"schemas/run-event.json and schemas/active-runs.json load and validate against the glossary",
		if eventSchema and indexSchema then `{eventSchema["$id"]}, {indexSchema["$id"]}` else "missing schema"
	)
	if not eventSchema or not indexSchema then
		return
	end
	local eventListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/run-event.json" },
	}

	-- 1. Scripted sprint: events in order, strict seq, pause/resume continuation,
	-- and active.json tracking waiting-for-client -> awaiting-answer -> dropped.
	do
		local f = fixtures.new(nil)
		local runsDir = `{f.base}/runs`
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 120 } } },
			{ usd = 10, visits = 6 },
			{ "plan" }
		)
		local started = shared.start(f, "interactive", wfFile, impl)
		local dir = started.dir
		local runId = started.run.id

		local waitClientLogOk, waitClientEvents, waitClientLogDetail = checkEventLog(dir, eventListSchema, loadedSchemas)
		local waitClientIdxOk, waitClientIdx, waitClientIdxDetail = checkActiveIndex(runsDir, indexSchema, loadedSchemas)
		local waitClientEntry = findActive(waitClientIdx, runId)
		local lastWaitClient = waitClientEvents[#waitClientEvents]
		report(
			waitClientLogOk
				and waitClientIdxOk
				and waitClientEntry ~= nil
				and waitClientEntry.workflow == "sprint"
				and waitClientEntry.target == "example"
				and waitClientEntry.brief == "say-hello"
				and waitClientEntry.node == "implement"
				and waitClientEntry.state == "waiting-for-client"
				and lastWaitClient ~= nil
				and waitClientEntry.seq == lastWaitClient.seq
				and waitClientEntry.at == lastWaitClient.at,
			"active.json lists a sprint run waiting for a client with target, brief, node, state, seq, and at",
			`log={waitClientLogDetail}; index={waitClientIdxDetail}; entry={if waitClientEntry then runtime.jsonEncode(waitClientEntry) else "nil"}`
		)

		-- Drive implement via a launcher (on Lune) or via workflow.launch/client (on Lute).
		if not runtime.lacks.spawn then
			fixtures.fastScripted(f, "scripted", "good")
			local loadedPack = schema.load.pack(`{f.root}/packs/example`, { person = false }) :: schema.LoadedPack
			local outcome, driveErr = launch.drive({
				dir = dir,
				launcher = loadedPack.launchers.scripted,
				implementations = impl,
				log = function(_line: string) end,
			})
			report(
				driveErr == nil and outcome ~= nil and outcome.view.checkpoint.status == "awaiting",
				"scripted launcher completes implement and pauses the sprint at review",
				if driveErr then driveErr else `status={outcome and outcome.view.checkpoint.status}`
			)
		else
			workflow.launch(dir, { launcher = "scripted", attempt = 1 })
			workflow.client(dir, { launcher = "scripted", attempt = 1, seconds = 0.1, ok = true })
			shared.driveNode(dir, "good", impl)
		end

		local reviewLogOk, reviewEvents, reviewLogDetail = checkEventLog(dir, eventListSchema, loadedSchemas)
		local reviewIdxOk, reviewIdx, reviewIdxDetail = checkActiveIndex(runsDir, indexSchema, loadedSchemas)
		local reviewEntry = findActive(reviewIdx, runId)
		local lastReview = reviewEvents[#reviewEvents]
		local seqBeforeResume = if lastReview then lastReview.seq else 0
		report(
			reviewLogOk
				and reviewIdxOk
				and reviewEntry ~= nil
				and reviewEntry.node == "review"
				and reviewEntry.state == "awaiting-answer"
				and lastReview ~= nil
				and lastReview.kind == "answer.awaited"
				and lastReview.question ~= nil
				and lastReview.options ~= nil
				and #lastReview.options == 3
				and reviewEntry.seq == seqBeforeResume,
			"at review, answer.awaited carries question and options and active.json shows awaiting-answer",
			`log={reviewLogDetail}; index={reviewIdxDetail}; last={if lastReview then lastReview.kind else "none"}`
		)

		-- Resume with an answer and run to completion.
		local finished, resumeErr = workflow.resume({
			dir = dir,
			answer = "accept",
			by = "Reviewer",
			implementations = impl,
			log = function(_line: string) end,
		})
		local finalLogOk, allEvents, finalLogDetail = checkEventLog(dir, eventListSchema, loadedSchemas)
		local finalIdxOk, finalIdx, finalIdxDetail = checkActiveIndex(runsDir, indexSchema, loadedSchemas)

		local iStarted = findKind(allEvents, "run.started")
		local iBriefOpen = findKind(allEvents, "node.opened", function(e)
			return e.node == "brief" and e.nodeKind == "deterministic"
		end)
		local iBriefClose = findKind(allEvents, "node.closed", function(e)
			return e.node == "brief" and e.status == "passed"
		end)
		local iImplOpen = findKind(allEvents, "node.opened", function(e)
			return e.node == "implement" and e.nodeKind == "agent" and e.role == "engineer"
		end)
		local iAttempt = findKind(allEvents, "attempt.started", function(e)
			return e.node == "implement" and e.attempt == 1
		end)
		local iSessStart, sessStartEvent = findKind(allEvents, "session.started", function(e)
			return e.node == "implement" and e.launcher == "scripted"
		end)
		local iSessEnd = findKind(allEvents, "session.ended", function(e)
			return e.node == "implement" and e.outcome == "finished"
		end)
		local iChecksStart = findKind(allEvents, "checks.started", function(e)
			return e.node == "implement" and e.attempt == 1
		end)
		local iCheckPass = findKind(allEvents, "check.passed", function(e)
			return e.node == "implement" and e.check == "ownership" and typeof(e.summary) == "string"
		end)
		local iImplClose = findKind(allEvents, "node.closed", function(e)
			return e.node == "implement" and e.status == "passed"
		end)
		local iAwaited = findKind(allEvents, "answer.awaited", function(e)
			return e.node == "review"
		end)
		local iResumedAfterPause = findKind(allEvents, "run.resumed", function(e)
			return e.seq == seqBeforeResume + 1
		end)
		local iAnswered = findKind(allEvents, "answer.given", function(e)
			return e.node == "review" and e.option == "accept" and e.by == "person"
		end)
		local iFinished = findKind(allEvents, "run.finished")

		local transcriptOk = runtime.lacks.spawn ~= nil or (sessStartEvent ~= nil and sessStartEvent.transcript == "sessions/implement-1-1.txt")
		local ordered = iStarted ~= nil
			and iBriefOpen ~= nil
			and iBriefClose ~= nil
			and iImplOpen ~= nil
			and iAttempt ~= nil
			and iSessStart ~= nil
			and transcriptOk
			and iSessEnd ~= nil
			and iChecksStart ~= nil
			and iCheckPass ~= nil
			and iImplClose ~= nil
			and iAwaited ~= nil
			and iResumedAfterPause ~= nil
			and iAnswered ~= nil
			and iFinished ~= nil
			and iStarted < iBriefOpen
			and iBriefOpen < iBriefClose
			and iBriefClose < iImplOpen
			and iImplOpen < iAttempt
			and iAttempt < iSessStart
			and iSessStart < iSessEnd
			and iSessEnd < iChecksStart
			and iChecksStart < iCheckPass
			and iCheckPass < iImplClose
			and iImplClose < iAwaited
			and iAwaited < iResumedAfterPause
			and iResumedAfterPause < iAnswered
			and iAnswered < iFinished

		report(
			resumeErr == nil and finished ~= nil and finished.checkpoint.status == "finished" and finalLogOk and ordered,
			"scripted sprint emits every lifecycle event in order, continues seq across pause/resume, and validates every event against schemas/run-event.json",
			`{finalLogDetail}; resumedSeq={tostring(iResumedAfterPause)} after pauseSeq={seqBeforeResume}`
		)
		report(
			finalIdxOk and findActive(finalIdx, runId) == nil and finalIdx ~= nil and #finalIdx.runs == 0,
			"active.json drops the sprint run when it finishes and validates against schemas/active-runs.json",
			finalIdxDetail
		)

		local tree = if finished then finished.checkpoint.state.worktree else nil
		if tree then
			pcall(workspace.removeWorktree, runtime :: any, tree, true)
		end
		pcall(workspace.remove, runtime, `{runtime.tempDir()}/limen/{runId}`)
		pcall(workspace.remove, runtime, f.base)
	end

	-- 2. Failed check with retry, all 7 session outcomes, and stopped run leaving active.json.
	do
		local runsDir = scratch("outcomes")
		local wfFile = `{runsDir}/check-retry.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "retry-test",
				version = "0.1.0",
				start = "work",
				nodes = {
					{ id = "work", kind = "agent", run = "work", retries = 1, checks = { "judge" }, next = "judge" },
					{ id = "judge", kind = "gate", run = "judge" },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "agent", "work", nodes.pulled(function(ctx: workflow.AgentContext): workflow.Result
			ctx.state.attempt = ctx.attempt
			return { ok = true, summary = `worked attempt {ctx.attempt}` }
		end))
		workflow.register(registry, "gate", "judge", function(ctx: workflow.DeterministicContext): workflow.Result
			if ctx.state.attempt == 1 then
				return { ok = false, summary = "first attempt rejected", feedback = { "Try again." } }
			end
			return { ok = true, summary = "second attempt accepted" }
		end)

		local created = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		workflow.resume({ dir = created.dir, implementations = registry })

		-- Record all 7 session outcomes on the open attempt to verify each validates.
		local sessionCases: { { session: workflow.ClientSession, want: schema.SessionOutcome } } = {
			{ session = { launcher = "sim", attempt = 1, seconds = 0.1, ok = true }, want = "finished" },
			{ session = { launcher = "sim", attempt = 1, seconds = 0.1, ok = false, reason = "exited with 1" }, want = "failed" },
			{ session = { launcher = "sim", attempt = 1, seconds = 0.1, ok = false, timedOut = true, reason = "timed out after 4 seconds" }, want = "timed-out" },
			{ session = { launcher = "sim", attempt = 1, seconds = 0.1, ok = false, unstarted = true, reason = "unknown model" }, want = "unstarted" },
			{ session = { launcher = "sim", attempt = 1, seconds = 0.1, ok = false, exhausted = true, reason = "max turns" }, want = "exhausted" },
			{ session = { launcher = "sim", attempt = 1, seconds = 0.1, ok = false, interrupted = true, reason = "connection dropped" }, want = "interrupted" },
			{ session = { launcher = "sim", attempt = 1, seconds = 0.1, ok = false, refused = true, reason = "refused a command" }, want = "refused" },
		}
		for _, item in sessionCases do
			workflow.launch(created.dir, { launcher = "sim", attempt = 1 })
			workflow.client(created.dir, item.session)
		end

		-- Close attempt 1 -> check.failed -> attempt 2 opens -> stop the run.
		workflow.resume({ dir = created.dir, closing = { by = "client" }, implementations = registry })
		local midIdxOk, midIdx = checkActiveIndex(runsDir, indexSchema, loadedSchemas)
		local midEntry = findActive(midIdx, created.run.id)
		local stopped = workflow.resume({ dir = created.dir, stop = true, reason = "operator stopped", implementations = registry }) :: workflow.View

		local logOk, logEvents, logDetail = checkEventLog(created.dir, eventListSchema, loadedSchemas)
		local endIdxOk, endIdx = checkActiveIndex(runsDir, indexSchema, loadedSchemas)
		local seenOutcomes: { [string]: boolean } = {}
		for _, event in logEvents do
			if event.kind == "session.ended" and event.outcome then
				seenOutcomes[event.outcome] = true
			end
		end
		local allOutcomes = true
		for _, item in sessionCases do
			allOutcomes = allOutcomes and seenOutcomes[item.want] == true
		end
		local _, failedCheck = findKind(logEvents, "check.failed", function(e)
			return e.check == "judge" and e.summary == "first attempt rejected"
		end)
		local _, attempt2 = findKind(logEvents, "attempt.started", function(e)
			return e.node == "work" and e.attempt == 2
		end)
		local _, runStopped = findKind(logEvents, "run.stopped", function(e)
			return e.reason == "operator stopped"
		end)
		report(
			logOk and allOutcomes and failedCheck ~= nil and attempt2 ~= nil and runStopped ~= nil and stopped.checkpoint.status == "stopped",
			"check.failed, retry attempt 2, all seven session outcomes, and run.stopped validate against schemas/run-event.json",
			`{logDetail}; outcomes={allOutcomes}; stopped={stopped.checkpoint.status}`
		)
		report(
			midIdxOk and midEntry ~= nil and midEntry.state == "waiting-for-client" and endIdxOk and findActive(endIdx, created.run.id) == nil,
			"active.json keeps a retrying run and drops it when stopped",
			`mid={if midEntry then midEntry.state else "nil"}; afterStop={if endIdx then #endIdx.runs else -1}`
		)
		workspace.remove(runtime, runsDir)
	end

	-- 3. Two processes updating active.json concurrently: both appear, and a
	-- reader polling mid-update never sees malformed JSON.
	do
		local runsDir = scratch("concurrent")
		if not runtime.lacks.spawn then
			-- 3a. Rapid concurrent index updates from two separate OS processes while polling.
			local childScript = `{ROOT}/tests/run-events-child.luau`
			local procA = runtime.spawn(runtime.executable, { "run", childScript, runsDir, "run-alpha", "15" })
			local procB = runtime.spawn(runtime.executable, { "run", childScript, runsDir, "run-beta", "15" })
			procA:closeStdin()
			procB:closeStdin()

			local doneA, doneB = false, false
			local codeA, codeB = -1, -1
			runtime.defer(function()
				while procA:readLine() ~= nil do end
				codeA = procA:wait().code
				doneA = true
			end)
			runtime.defer(function()
				while procB:readLine() ~= nil do end
				codeB = procB:wait().code
				doneB = true
			end)

			local badReads, goodReads = 0, 0
			local activePath = `{runsDir}/{events.INDEX}`
			local deadline = runtime.now() + 60
			while (not doneA or not doneB) and runtime.now() < deadline do
				if runtime.isFile(activePath) then
					local readOk, raw = pcall(runtime.readFile, activePath)
					if readOk and typeof(raw) == "string" and raw ~= "" then
						local decOk, decoded = pcall(runtime.jsonDecode, raw)
						if decOk and typeof(decoded) == "table" then
							goodReads += 1
						else
							badReads += 1
						end
					end
				end
				runtime.sleep(0.005)
			end

			local idxOk, idx, idxDetail = checkActiveIndex(runsDir, indexSchema, loadedSchemas)
			local alpha = findActive(idx, "run-alpha")
			local beta = findActive(idx, "run-beta")
			report(
				doneA
					and doneB
					and codeA == 0
					and codeB == 0
					and idxOk
					and badReads == 0
					and alpha ~= nil
					and alpha.seq == 15
					and alpha.state == "waiting-for-client"
					and beta ~= nil
					and beta.seq == 15
					and beta.state == "waiting-for-client",
				"two processes hammering active.json concurrently both keep their final entries and readers see only whole valid JSON",
				`codes=({codeA},{codeB}); {idxDetail}; goodReads={goodReads}; badReads={badReads}; alpha={tostring(alpha and alpha.seq)}; beta={tostring(beta and beta.seq)}`
			)

			-- 3b. Two real workflow processes running concurrently into one runs/ folder.
			local wfRuns = scratch("concurrent-wf")
			local wfChild = `{ROOT}/tests/workflow-child.luau`
			local reviewWf = `{ROOT}/tests/fixtures/workflows/review.json`
			local wfA = runtime.spawn(runtime.executable, { "run", wfChild, wfRuns, reviewWf, "--launcher", "fixture" }, { env = { LIMEN_PERSON = "" } })
			local wfB = runtime.spawn(runtime.executable, { "run", wfChild, wfRuns, reviewWf, "--launcher", "fixture" }, { env = { LIMEN_PERSON = "" } })
			wfA:closeStdin()
			wfB:closeStdin()
			local wfDoneA, wfDoneB = false, false
			local wfCodeA, wfCodeB = -1, -1
			runtime.defer(function()
				while wfA:readLine() ~= nil do end
				wfCodeA = wfA:wait().code
				wfDoneA = true
			end)
			runtime.defer(function()
				while wfB:readLine() ~= nil do end
				wfCodeB = wfB:wait().code
				wfDoneB = true
			end)
			local wfDeadline = runtime.now() + 60
			while (not wfDoneA or not wfDoneB) and runtime.now() < wfDeadline do
				runtime.sleep(0.02)
			end
			local wfIdxOk, wfIdx, wfIdxDetail = checkActiveIndex(wfRuns, indexSchema, loadedSchemas)
			local bothAwaiting = wfIdx ~= nil
				and #wfIdx.runs == 2
				and wfIdx.runs[1].state == "awaiting-answer"
				and wfIdx.runs[2].state == "awaiting-answer"
				and wfIdx.runs[1].id ~= wfIdx.runs[2].id
			local bothLogsOk = true
			for _, entry in if wfIdx then wfIdx.runs else {} do
				local okLog = checkEventLog(entry.dir, eventListSchema, loadedSchemas)
				bothLogsOk = bothLogsOk and okLog
			end
			report(
				wfDoneA and wfDoneB and wfCodeA == 0 and wfCodeB == 0 and wfIdxOk and bothAwaiting and bothLogsOk,
				"two limen run processes running simultaneously both appear in active.json with valid event logs",
				`codes=({wfCodeA},{wfCodeB}); {wfIdxDetail}`
			)
			workspace.remove(runtime, wfRuns)
		else
			-- On runtimes lacking spawn, verify multi-run updates in-process.
			events.updateIndex(runsDir, {
				kind = "upsert",
				entry = { id = "run-alpha", workflow = "sprint", state = "waiting-for-client", seq = 3, at = events.timestamp(), dir = `{runsDir}/run-alpha` },
			})
			events.updateIndex(runsDir, {
				kind = "upsert",
				entry = { id = "run-beta", workflow = "sprint", state = "awaiting-answer", seq = 5, at = events.timestamp(), dir = `{runsDir}/run-beta` },
			})
			local idxOk, idx, idxDetail = checkActiveIndex(runsDir, indexSchema, loadedSchemas)
			report(
				idxOk and findActive(idx, "run-alpha") ~= nil and findActive(idx, "run-beta") ~= nil,
				"two runs updating active.json both appear and validate against schemas/active-runs.json",
				idxDetail
			)
		end
		workspace.remove(runtime, runsDir)
	end

	-- 4. Trap: an unwritable event log never blocks a run, and reports the failure in output.
	do
		local runsDir = scratch("unwritable-log")
		local wfFile = `{runsDir}/simple.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "simple",
				version = "0.1.0",
				start = "step",
				nodes = {
					{ id = "step", kind = "deterministic", run = "step" },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "deterministic", "step", function(): workflow.Result
			return { ok = true, summary = "step done" }
		end)
		local created = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		-- Replace events.jsonl with a directory so appending fails.
		runtime.removeFile(`{created.dir}/{events.LOG}`)
		runtime.makeDir(`{created.dir}/{events.LOG}`)
		local output: { string } = {}
		local final, err = workflow.resume({
			dir = created.dir,
			implementations = registry,
			log = function(line: string)
				table.insert(output, line)
			end,
		})
		local combined = table.concat(output, "\n")
		report(
			err == nil
				and final ~= nil
				and final.checkpoint.status == "finished"
				and string.find(combined, "warning: could not write event", 1, true) ~= nil,
			"a failure to write an event is reported in the run's output and never blocks the run",
			`status={tostring(final and final.checkpoint.status)}; warnings={string.match(combined, "warning:[^\n]*") or "none"}`
		)
		workspace.remove(runtime, runsDir)
	end
end
