--!strict
-- Neutral session event logs (`sessions/<node>-<attempt>-<n>.events.jsonl`),
-- model selection (run input, target `models`, or client default), and
-- `run.pinned` / `session.started` recording:
--
-- - a fixture session with a reader writes an events file whose lines validate
--   against `schemas/session-event.json` and appear while the session runs;
-- - consecutive `text` events within one transcript line merge into one line;
-- - a session without a reader writes no events file;
-- - the model comes from the run input, else the target's `models`, else is
--   absent, in `session.started`, `run.pinned`, and the run record ("client
--   default" when none was passed);
-- - an interrupted session's events file stays intact while the resumed
--   session writes the next numbered events file.
--
-- Run from tests/run or tests/only session-readout.

local command = require("@workflow/command")
local events = require("@workflow/events")
local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local nodes = require("./fixtures/workflows/nodes")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local LIVE_CLIENT = `{ROOT}/tests/fixtures/pull/live-client.luau`
local INTERRUPTED_CLIENT = `{ROOT}/tests/fixtures/pull/interrupted-client.luau`

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/jig-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function checkSessionEvents(
	path: string,
	listSchema: { [string]: any },
	loadedSchemas: { [string]: { [string]: any } }
): (boolean, { schema.SessionEvent }, string)
	if not runtime.isFile(path) then
		return false, {}, `{path} does not exist`
	end
	local decoded: { schema.SessionEvent } = {}
	local lineNo = 0
	for line in string.gmatch(runtime.readFile(path), "[^\r\n]+") do
		lineNo += 1
		local ok, value = pcall(runtime.jsonDecode, line)
		if not ok or typeof(value) ~= "table" then
			return false, decoded, `line {lineNo}: invalid JSON`
		end
		local item = value :: schema.SessionEvent
		if item.seq ~= lineNo then
			return false, decoded, `line {lineNo}: expected seq {lineNo}, got {tostring(item.seq)}`
		end
		local val, valIssues = schema.validate.sessionEvent(item)
		if not val or #valIssues > 0 then
			return false, decoded, `line {lineNo}: validator={joined(valIssues)}`
		end
		table.insert(decoded, item)
	end
	if #decoded == 0 then
		return false, decoded, `{path} is empty`
	end
	local issues, errs = schema.checker.check(listSchema, decoded, {
		root = "sessionEvents",
		schemas = loadedSchemas,
	})
	if #errs > 0 or issues == nil or #issues > 0 then
		return false, decoded, `schema={joined(errs)}; value={joined(issues)}`
	end
	return true, decoded, `{#decoded} event(s), seq 1..{#decoded}`
end

local function checkRunEvents(
	dir: string,
	listSchema: { [string]: any },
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
		local item = value :: schema.RunEvent
		if item.seq ~= lineNo then
			return false, decoded, `line {lineNo}: expected seq {lineNo}, got {tostring(item.seq)}`
		end
		local val, valIssues = schema.validate.runEvent(item)
		if not val or #valIssues > 0 then
			return false, decoded, `line {lineNo}: validator={joined(valIssues)}`
		end
		table.insert(decoded, item)
	end
	if #decoded == 0 then
		return false, decoded, `{path} is empty`
	end
	local issues, errs = schema.checker.check(listSchema, decoded, {
		root = "runEvents",
		schemas = loadedSchemas,
	})
	if #errs > 0 or issues == nil or #issues > 0 then
		return false, decoded, `schema={joined(errs)}; value={joined(issues)}`
	end
	return true, decoded, `{#decoded} event(s), seq 1..{#decoded}`
end

local function findKind(list: { schema.RunEvent }, kind: string, predicate: ((schema.RunEvent) -> boolean)?): (number?, schema.RunEvent?)
	for index, event in list do
		if event.kind == kind and (predicate == nil or predicate(event)) then
			return index, event
		end
	end
	return nil, nil
end

local function allOfKind(list: { schema.RunEvent }, kind: string, predicate: ((schema.RunEvent) -> boolean)?): { schema.RunEvent }
	local out: { schema.RunEvent } = {}
	for _, event in list do
		if event.kind == kind and (predicate == nil or predicate(event)) then
			table.insert(out, event)
		end
	end
	return out
end

local function waitFor(condition: () -> boolean, seconds: number): boolean
	local deadline = runtime.now() + seconds
	while not condition() do
		if runtime.now() > deadline then
			return false
		end
		runtime.sleep(0.01)
	end
	return true
end

return function(report: Report)
	local loadedSchemas, schemaIssues = schema.load.schemas("schemas")
	if not loadedSchemas then
		report(false, "schemas load for session-readout tests", joined(schemaIssues))
		return
	end
	local sessionSchema = loadedSchemas["session-event.json"]
	local runEventSchema = loadedSchemas["run-event.json"]
	local targetSchema = loadedSchemas["target.json"]
	local function versionAtLeast(actual: unknown, minMajor: number, minMinor: number): boolean
		local major, minor = string.match(tostring(actual), "^(%d+)%.(%d+)%.%d+$")
		if not major or not minor then
			return false
		end
		local mj, mn = tonumber(major) :: number, tonumber(minor) :: number
		return mj > minMajor or (mj == minMajor and mn >= minMinor)
	end
	report(
		sessionSchema ~= nil
			and versionAtLeast(sessionSchema.version, 0, 1)
			and sessionSchema.layer == "socket"
			and runEventSchema ~= nil
			and versionAtLeast(runEventSchema.version, 0, 6)
			and targetSchema ~= nil
			and versionAtLeast(targetSchema.version, 0, 7),
		"schemas/session-event.json (>=0.1.0), run-event.json (>=0.6.0), and target.json (>=0.7.0) load cleanly",
		`session={tostring(sessionSchema and sessionSchema.version)}, run={tostring(runEventSchema and runEventSchema.version)}, target={tostring(targetSchema and targetSchema.version)}`
	)
	if not sessionSchema or not runEventSchema then
		return
	end
	local sessionListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/session-event.json" },
	}
	local runEventListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/run-event.json" },
	}

	-- 1. Both runtimes: launch.model resolution order and workflow.launch pinning.
	do
		local launcherA: schema.Launcher = { id = "alpha", command = { "alpha" }, spend = false }
		local launcherB: schema.Launcher = { id = "beta", command = { "beta" }, spend = false }
		local target: schema.Target = {
			id = "demo",
			path = ".",
			pack = "base@0.2.0",
			models = { alpha = "target-alpha", beta = "target-beta" },
		}
		local runWithInput: any = { inputs = { model = "input-alpha" }, harness = { id = "alpha" } }
		local runWithoutInput: any = { inputs = {}, harness = { id = "alpha" } }

		local mResume = launch.model(runWithInput, launcherA, "resume-override", target)
		local mInput = launch.model(runWithInput, launcherA, nil, target)
		local mTarget = launch.model(runWithoutInput, launcherA, nil, target)
		local mOtherTarget = launch.model(runWithInput, launcherB, nil, target)
		local mNone = launch.model(runWithoutInput, launcherA, nil, nil)
		report(
			mResume == "resume-override"
				and mInput == "input-alpha"
				and mTarget == "target-alpha"
				and mOtherTarget == "target-beta"
				and mNone == nil,
			"launch.model resolves resume input, run model input, target models entry, then client default (nil)",
			`resume={tostring(mResume)}, input={tostring(mInput)}, target={tostring(mTarget)}, other={tostring(mOtherTarget)}, none={tostring(mNone)}`
		)

		-- workflow.launch pins launcher and model once at the first agent node,
		-- and omits model when none was passed.
		local runsDir = scratch("readout-pin")
		local wfFile = `{runsDir}/two-agents.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "two-agents",
				version = "0.1.0",
				start = "first",
				nodes = {
					{ id = "first", kind = "agent", run = "work", retries = 0, next = "second" },
					{ id = "second", kind = "agent", run = "work", retries = 0 },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "agent", "work", nodes.pulled(function(): workflow.Result
			return { ok = true, summary = "done" }
		end))

		local withModel = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		workflow.resume({ dir = withModel.dir, implementations = registry })
		workflow.launch(withModel.dir, { launcher = "alpha", attempt = 1, transcript = "sessions/first-1-1.txt", model = "m-1" })
		workflow.client(withModel.dir, { launcher = "alpha", attempt = 1, transcript = "sessions/first-1-1.txt", model = "m-1", seconds = 0.01, ok = true })
		workflow.resume({ dir = withModel.dir, closing = { by = "client" }, implementations = registry })
		workflow.launch(withModel.dir, { launcher = "alpha", attempt = 1, transcript = "sessions/second-1-1.txt", model = "m-2" })
		workflow.client(withModel.dir, { launcher = "alpha", attempt = 1, transcript = "sessions/second-1-1.txt", model = "m-2", seconds = 0.01, ok = true })
		workflow.resume({ dir = withModel.dir, closing = { by = "client" }, implementations = registry })

		local okLog, logEvents, logDetail = checkRunEvents(withModel.dir, runEventListSchema, loadedSchemas)
		local pinned = allOfKind(logEvents, "run.pinned")
		local _, firstStart = findKind(logEvents, "session.started", function(e)
			return e.node == "first"
		end)
		local _, secondStart = findKind(logEvents, "session.started", function(e)
			return e.node == "second"
		end)
		local savedRun = runtime.jsonDecode(runtime.readFile(`{withModel.dir}/run.json`)) :: any
		local firstPins = if pinned[1] then pinned[1].pins else nil
		report(
			okLog
				and #pinned == 1
				and pinned[1].node == "first"
				and firstPins ~= nil
				and firstPins.launcher == "alpha"
				and firstPins.model == "m-1"
				and firstStart ~= nil
				and firstStart.model == "m-1"
				and secondStart ~= nil
				and secondStart.model == "m-2"
				and savedRun.pins.launcher == "alpha"
				and savedRun.pins.model == "m-1",
			"workflow.launch pins launcher and model once at the first agent node and records model on each session.started",
			`{logDetail}; pinnedCount={#pinned}`
		)

		local noModel = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		workflow.resume({ dir = noModel.dir, implementations = registry })
		workflow.launch(noModel.dir, { launcher = "alpha", attempt = 1, transcript = "sessions/first-1-1.txt" })
		local okNoModel, noModelEvents, noModelDetail = checkRunEvents(noModel.dir, runEventListSchema, loadedSchemas)
		local _, pinNoModel = findKind(noModelEvents, "run.pinned", function(e)
			return e.node == "first"
		end)
		local _, startNoModel = findKind(noModelEvents, "session.started", function(e)
			return e.node == "first"
		end)
		report(
			okNoModel
				and pinNoModel ~= nil
				and pinNoModel.pins ~= nil
				and pinNoModel.pins.launcher == "alpha"
				and pinNoModel.pins.model == nil
				and startNoModel ~= nil
				and startNoModel.model == nil,
			"when no model is passed, both session.started and run.pinned omit model",
			noModelDetail
		)
		workspace.remove(runtime, runsDir)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  live session event streaming: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	-- 2. Fixture session with a reader writes events live while running,
	--    validating against schemas/session-event.json.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		local releaseFile = `{f.base}/release.go`
		local launcher: schema.Launcher = {
			id = "live",
			command = { runtime.executable, "run", LIVE_CLIENT, "wait", "{run}", releaseFile },
			spend = false,
			reader = runs.READER,
		}

		local driveDone = false
		local outcome: launch.Outcome? = nil
		local driveErr: string? = nil
		runtime.defer(function()
			outcome, driveErr = launch.drive({
				dir = dir,
				launcher = launcher,
				implementations = impl,
				log = function(_line: string) end,
			})
			driveDone = true
		end)

		local eventsPath = `{dir}/sessions/implement-1-1.events.jsonl`
		local midOk, midEvents: { schema.SessionEvent }, midDetail = false, {}, "not observed"
		local observedWhileRunning = waitFor(function(): boolean
			if not runtime.isFile(eventsPath) then
				return false
			end
			local raw = runtime.readFile(eventsPath)
			if string.find(raw, "second live line", 1, true) == nil then
				return false
			end
			midOk, midEvents, midDetail = checkSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
			return true
		end, 15)

		local stillRunning = not driveDone
		report(
			observedWhileRunning
				and stillRunning
				and midOk
				and #midEvents == 3
				and midEvents[1].kind == "init"
				and midEvents[2].kind == "text"
				and midEvents[2].text == "first live line"
				and midEvents[3].kind == "text"
				and midEvents[3].text == "second live line",
			"while the session is still running, sessions/implement-1-1.events.jsonl already holds validated live events",
			`running={stillRunning}; {midDetail}`
		)

		runtime.writeFile(releaseFile, "go\n")
		local finishedWait = waitFor(function(): boolean
			return driveDone
		end, 15)

		local finalOk, finalEvents, finalDetail = checkSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
		local rawFinal = if runtime.isFile(eventsPath) then runtime.readFile(eventsPath) else ""
		report(
			finishedWait
				and driveErr == nil
				and outcome ~= nil
				and finalOk
				and #finalEvents == 5
				and finalEvents[4].kind == "text"
				and finalEvents[4].text == "final line after release"
				and finalEvents[5].kind == "done"
				and finalEvents[5].ok == true
				and string.find(rawFinal, '"tools":[]', 1, true) ~= nil,
			"once finished, the session events file validates against session-event with empty arrays encoded as []",
			`{finalDetail}; err={tostring(driveErr)}`
		)
		runs.cleanup(f, dir)
	end

	-- 3. Consecutive text events emitted from one transcript line merge into one
	--    line while non-consecutive events stay untouched.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 },
			{ "plan" }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		local streamFile = `{f.base}/burst.jsonl`
		runtime.writeFile(
			streamFile,
			table.concat({
				runtime.jsonEncode({
					{ kind = "text", text = "hello " },
					{ kind = "text", text = "world" },
					{ kind = "call", id = "c1", tool = "read_file", input = { path = "src/hello.txt" }, paths = { "src/hello.txt" } },
					{ kind = "result", id = "c1", text = "hello\n", isError = false },
					{ kind = "text", text = "after " },
					{ kind = "text", text = "call" },
				}),
				runtime.jsonEncode({ kind = "done", ok = true, output = "hello world", cost = 0, turns = 1 }),
			}, "\n") .. "\n"
		)
		local launcher: schema.Launcher = {
			id = "burst",
			command = { runtime.executable, "run", runs.REPLAY, streamFile, "0" },
			spend = false,
			reader = runs.READER,
		}
		local outcome, driveErr = launch.drive({
			dir = dir,
			launcher = launcher,
			implementations = impl,
			log = function(_line: string) end,
		})
		local eventsPath = `{dir}/sessions/implement-1-1.events.jsonl`
		local okEvents, list, detail = checkSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
		report(
			driveErr == nil
				and outcome ~= nil
				and okEvents
				and #list == 5
				and list[1].kind == "text"
				and list[1].text == "hello world"
				and list[2].kind == "call"
				and list[3].kind == "result"
				and list[4].kind == "text"
				and list[4].text == "after call"
				and list[5].kind == "done",
			"consecutive text events within one transcript line merge into one line while other events are not reshaped",
			`{detail}; err={tostring(driveErr)}`
		)
		runs.cleanup(f, dir)
	end

	-- 4. A session without a reader writes no events file.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 },
			{ "plan" }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		local launcher: schema.Launcher = {
			id = "plain",
			command = { runtime.executable, "run", LIVE_CLIENT, "silent" },
			spend = false,
		}
		local outcome, driveErr = launch.drive({
			dir = dir,
			launcher = launcher,
			implementations = impl,
			log = function(_line: string) end,
		})
		report(
			driveErr == nil
				and outcome ~= nil
				and runtime.isFile(`{dir}/sessions/implement-1-1.txt`)
				and not runtime.isFile(`{dir}/sessions/implement-1-1.events.jsonl`),
			"a session whose launcher has no reader writes its transcript and no events file",
			`txt={tostring(runtime.isFile(`{dir}/sessions/implement-1-1.txt`))}, events={tostring(runtime.isFile(`{dir}/sessions/implement-1-1.events.jsonl`))}`
		)
		runs.cleanup(f, dir)
	end

	-- 5. Model resolution in session.started, run.pinned, and the record:
	--    run model input -> target models entry -> absent ("client default").
	do
		local function runCase(targetModels: { [string]: string }?, inputModel: string?): (boolean, string)
			local f = fixtures.new(nil, if targetModels then { models = targetModels } else nil)
			fixtures.fastScripted(f, "scripted", "good")
			local wfFile = shared.implementOnlyWorkflow(
				f,
				{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
				{ usd = 10, visits = 6 },
				{ "plan" }
			)
			local impl = shared.registry()
			local loadedPack = schema.load.pack(`{f.root}/packs/example`, { person = false }) :: schema.LoadedPack
			local args = { wfFile, "--input", `brief={f.brief}`, "--policy", "chained", "--launcher", "scripted" }
			if inputModel then
				table.insert(args, "--input")
				table.insert(args, `model={inputModel}`)
			end
			local code = command.run(args, f.root, impl, {
				runs = `{f.base}/runs`,
				launcher = function(id: string): (schema.Launcher?, string?, schema.FileOrigin?)
					return loadedPack.launchers[id], nil, nil
				end,
			})
			local dir = runs.only(f)
			local logOk, logEvents, logDetail = checkRunEvents(dir, runEventListSchema, loadedSchemas)
			local _, sessStart = findKind(logEvents, "session.started", function(e)
				return e.node == "implement" and e.attempt == 1
			end)
			local _, implPinned = findKind(logEvents, "run.pinned", function(e)
				return e.node == "implement"
			end)
			local recordFile = `{f.repo}/{f.layout.root}/{f.layout.records}/3_greetings/say-hello.md`
			local recordText = if runtime.isFile(recordFile) then runtime.readFile(recordFile) else ""
			local wantModel = inputModel or (targetModels and targetModels.scripted)
			local wantRecordCell = wantModel or "client default"
			local ok = code == 0
				and logOk
				and sessStart ~= nil
				and sessStart.launcher == "scripted"
				and sessStart.model == wantModel
				and implPinned ~= nil
				and implPinned.pins ~= nil
				and implPinned.pins.launcher == "scripted"
				and implPinned.pins.model == wantModel
				and string.find(recordText, `| scripted | {wantRecordCell} |`, 1, true) ~= nil
			local detail = `code={code}; {logDetail}; startModel={tostring(sessStart and sessStart.model)}; pinModel={tostring(implPinned and implPinned.pins and implPinned.pins.model)}; recordHasCell={tostring(string.find(recordText, `| scripted | {wantRecordCell} |`, 1, true) ~= nil)}`
			runs.cleanup(f, dir)
			return ok, detail
		end

		local okInput, detailInput = runCase({ scripted = "from-target" }, "from-input")
		local okTarget, detailTarget = runCase({ scripted = "from-target" }, nil)
		local okDefault, detailDefault = runCase({ other = "unused" }, nil)
		report(
			okInput,
			"when a run gives a model input, it wins over target models in session.started, run.pinned, and the record",
			detailInput
		)
		report(
			okTarget,
			"when a run gives no model input, target models supplies the model in session.started, run.pinned, and the record",
			detailTarget
		)
		report(
			okDefault,
			"when neither run input nor target models names a model, model is absent in session.started and run.pinned and the record says client default",
			detailDefault
		)
	end

	-- 6. Interrupted session leaves its events file intact while the resumed
	--    session writes the next numbered events file; existing events files are
	--    never overwritten.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		local stateFile = `{f.base}/interrupt.count`
		local interruptedLauncher: schema.Launcher = {
			id = "retry-live",
			command = { runtime.executable, "run", INTERRUPTED_CLIENT, stateFile, "{run}", "interrupted:connection dropped", "good" },
			spend = false,
			reader = runs.READER,
		}
		local outcome, driveErr = launch.drive({
			dir = dir,
			launcher = interruptedLauncher,
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local firstPath = `{dir}/sessions/implement-1-1.events.jsonl`
		local secondPath = `{dir}/sessions/implement-1-2.events.jsonl`
		local ok1, ev1, d1 = checkSessionEvents(firstPath, sessionListSchema, loadedSchemas)
		local ok2, ev2, d2 = checkSessionEvents(secondPath, sessionListSchema, loadedSchemas)
		local logOk, logEvents, logDetail = checkRunEvents(dir, runEventListSchema, loadedSchemas)
		local implPinned = allOfKind(logEvents, "run.pinned", function(e)
			return e.node == "implement"
		end)
		report(
			driveErr == nil
				and outcome ~= nil
				and outcome.view.checkpoint.status == "finished"
				and ok1
				and ok2
				and logOk
				and #implPinned == 1
				and #ev1 == 2
				and ev1[1].kind == "text"
				and ev1[1].text == "try 1: interrupted:connection dropped"
				and ev1[2].kind == "done"
				and ev1[2].interrupted == true
				and #ev2 == 2
				and ev2[1].kind == "text"
				and ev2[1].text == "try 2: good"
				and ev2[2].kind == "done"
				and ev2[2].ok == true,
			"an interrupted session leaves its events file intact while the resumed session writes the next numbered events file",
			`first=({d1}); second=({d2}); {logDetail}; pins={#implPinned}`
		)
		runs.cleanup(f, dir)
	end

	-- 7. Existing events file slot is refused before overwriting.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 },
			{ "plan" }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		workspace.makeDirs(runtime :: any, `{dir}/sessions`)
		local planted = `{dir}/sessions/implement-1-1.events.jsonl`
		runtime.writeFile(planted, '{"planted":true}\n')
		local launcher: schema.Launcher = {
			id = "live",
			command = { runtime.executable, "run", LIVE_CLIENT, "silent" },
			spend = false,
			reader = runs.READER,
		}
		local outcome, err = launch.drive({
			dir = dir,
			launcher = launcher,
			implementations = impl,
			log = function(_line: string) end,
		})
		report(
			outcome == nil
				and err ~= nil
				and string.find(err, "already exists", 1, true) ~= nil
				and runtime.readFile(planted) == '{"planted":true}\n',
			"an existing events file slot is refused before writing or overwriting",
			`err={tostring(err)}`
		)
		runs.cleanup(f, dir)
	end
end
