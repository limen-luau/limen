--!strict
-- Scalar pin events (`run.pinned`) in `runs/<id>/events.jsonl`:
--
-- - a node pinning a string, a number, a boolean, and a nested object logs one
--   `run.pinned` carrying only the three scalars, between `node.opened` and
--   `node.closed`, while `run.json` holds all four pins;
-- - a node returning no pins or only nested pins logs no `run.pinned`;
-- - a check node returning scalar pins logs `run.pinned` under its own node id;
-- - a sprint-shaped fixture's log names the brief and target it pinned;
-- - every log (including an older log with no `run.pinned`) validates against
--   `schemas/run-event.json` (version 0.3.0) and `schema.validate.runEvent`.
--
-- Run from tests/run or tests/only pinned-events.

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

local function keyCount(tbl: { [string]: any }?): number
	if not tbl then
		return 0
	end
	local count = 0
	for _ in tbl do
		count += 1
	end
	return count
end

-- Validates every line of `dir/events.jsonl` against both schemas/run-event.json
-- and schema.validate.runEvent, checking strict seq numbering from 1.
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

return function(report: Report)
	local loadedSchemas, schemaIssues = schema.load.schemas("schemas")
	if not loadedSchemas then
		report(false, "schemas/run-event.json loads for pinned-events tests", joined(schemaIssues))
		return
	end
	local eventSchema: { [string]: any }? = loadedSchemas["run-event.json"]
	if not eventSchema then
		report(false, "schemas/run-event.json loads for pinned-events tests", "missing run-event.json")
		return
	end
	local major, minor = string.match(tostring(eventSchema.version), "^(%d+)%.(%d+)%.%d+$")
	local atLeast030 = major ~= nil and minor ~= nil and ((tonumber(major) :: number) > 0 or (tonumber(minor) :: number) >= 3)
	report(
		atLeast030,
		"schemas/run-event.json declares version 0.3.0 or newer",
		`version={tostring(eventSchema.version)}`
	)
	local eventListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/run-event.json" },
	}

	-- 1. First node pins string, number, boolean, and nested object; second returns
	-- no pins; third returns only nested pins.
	do
		local runsDir = scratch("pinned-scalars")
		local wfFile = `{runsDir}/pins.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "pins-test",
				version = "0.1.0",
				start = "first",
				nodes = {
					{ id = "first", kind = "deterministic", run = "first", next = "plain" },
					{ id = "plain", kind = "deterministic", run = "plain", next = "nested-only" },
					{ id = "nested-only", kind = "deterministic", run = "nested-only" },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "deterministic", "first", function(): workflow.Result
			return {
				ok = true,
				summary = "pinned mixed values",
				pins = {
					label = "alpha",
					count = 42,
					ready = true,
					nested = { inner = "omitted", list = { 1, 2 } },
				},
			}
		end)
		workflow.register(registry, "deterministic", "plain", function(ctx: workflow.DeterministicContext): workflow.Result
			-- By the time the next node runs, run.json already holds all four pins.
			local onDisk = runtime.jsonDecode(runtime.readFile(`{ctx.run.dir}/run.json`)) :: any
			ctx.state.sawNestedInRunJson = typeof(onDisk.pins) == "table" and typeof(onDisk.pins.nested) == "table"
			return { ok = true, summary = "no pins returned" }
		end)
		workflow.register(registry, "deterministic", "nested-only", function(): workflow.Result
			return {
				ok = true,
				summary = "nested pins only",
				pins = {
					setup = { outputs = { "out/" } },
					commits = { { sha = "abc1234", subject = "feat: sample" } },
				},
			}
		end)

		local created = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		local final, err = workflow.resume({ dir = created.dir, implementations = registry })
		local logOk, logEvents, logDetail = checkEventLog(created.dir, eventListSchema, loadedSchemas)

		local pinnedEvents = allOfKind(logEvents, "run.pinned")
		local iFirstOpen = findKind(logEvents, "node.opened", function(e)
			return e.node == "first"
		end)
		local iFirstPinned, firstPinned = findKind(logEvents, "run.pinned", function(e)
			return e.node == "first"
		end)
		local iFirstClose = findKind(logEvents, "node.closed", function(e)
			return e.node == "first"
		end)
		local pins = if firstPinned then firstPinned.pins else nil
		local scalarsExact = pins ~= nil
			and keyCount(pins) == 3
			and pins.label == "alpha"
			and pins.count == 42
			and pins.ready == true
			and (pins :: any).nested == nil

		local runOnDisk = runtime.jsonDecode(runtime.readFile(`{created.dir}/run.json`)) :: any
		local runHasAll = typeof(runOnDisk.pins) == "table"
			and runOnDisk.pins.label == "alpha"
			and runOnDisk.pins.count == 42
			and runOnDisk.pins.ready == true
			and typeof(runOnDisk.pins.nested) == "table"
			and typeof(runOnDisk.pins.setup) == "table"

		report(
			err == nil
				and final ~= nil
				and final.checkpoint.status == "finished"
				and final.checkpoint.state.sawNestedInRunJson == true
				and logOk
				and #pinnedEvents == 1
				and scalarsExact
				and iFirstOpen ~= nil
				and iFirstPinned ~= nil
				and iFirstClose ~= nil
				and iFirstOpen < iFirstPinned
				and iFirstPinned < iFirstClose
				and runHasAll,
			"first node logs one run.pinned with only the three scalars between node.opened and node.closed; nodes with no or nested-only pins log none",
			`{logDetail}; pinnedCount={#pinnedEvents}; order={tostring(iFirstOpen)}<{tostring(iFirstPinned)}<{tostring(iFirstClose)}; pins={if pins then runtime.jsonEncode(pins) else "nil"}`
		)
		workspace.remove(runtime, runsDir)
	end

	-- 2. A check node returning scalar pins logs run.pinned under its own node id,
	-- while a check returning only nested pins logs none.
	do
		local runsDir = scratch("pinned-check")
		local wfFile = `{runsDir}/check-pins.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "check-pins",
				version = "0.1.0",
				start = "work",
				nodes = {
					{ id = "work", kind = "agent", run = "work", retries = 0, checks = { "judge", "nested-check" }, next = "judge" },
					{ id = "judge", kind = "gate", run = "judge", next = "nested-check" },
					{ id = "nested-check", kind = "gate", run = "nested-check" },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "agent", "work", nodes.pulled(function(): workflow.Result
			return { ok = true, summary = "done" }
		end))
		workflow.register(registry, "gate", "judge", function(): workflow.Result
			return { ok = true, summary = "judged", pins = { verified = true, score = 10, detail = { ok = true } } }
		end)
		workflow.register(registry, "gate", "nested-check", function(): workflow.Result
			return { ok = true, summary = "nested ok", pins = { setup = { outputs = { "a" } } } }
		end)

		local created = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		workflow.resume({ dir = created.dir, implementations = registry })
		local final, err = workflow.resume({ dir = created.dir, closing = { by = "client" }, implementations = registry })
		local logOk, logEvents, logDetail = checkEventLog(created.dir, eventListSchema, loadedSchemas)
		local pinnedEvents = allOfKind(logEvents, "run.pinned")
		local iChecksStart = findKind(logEvents, "checks.started")
		local iCheckPinned, checkPinned = findKind(logEvents, "run.pinned", function(e)
			return e.node == "judge"
		end)
		local iCheckPass = findKind(logEvents, "check.passed", function(e)
			return e.check == "judge"
		end)
		local iWorkClose = findKind(logEvents, "node.closed", function(e)
			return e.node == "work"
		end)
		local checkPins = if checkPinned then checkPinned.pins else nil
		report(
			err == nil
				and final ~= nil
				and final.checkpoint.status == "finished"
				and logOk
				and #pinnedEvents == 1
				and checkPins ~= nil
				and keyCount(checkPins) == 2
				and checkPins.verified == true
				and checkPins.score == 10
				and iChecksStart ~= nil
				and iCheckPinned ~= nil
				and iCheckPass ~= nil
				and iWorkClose ~= nil
				and iChecksStart < iCheckPinned
				and iCheckPinned < iCheckPass
				and iCheckPass < iWorkClose,
			"a check returning scalar pins logs run.pinned under its own node id before check.passed and node.closed",
			`{logDetail}; pinnedCount={#pinnedEvents}; order={tostring(iChecksStart)}<{tostring(iCheckPinned)}<{tostring(iCheckPass)}<{tostring(iWorkClose)}`
		)
		workspace.remove(runtime, runsDir)
	end

	-- 3. Sprint-shaped fixture: the event log names the brief and target pinned by
	-- the brief node, omits nested-only pins, and validates every event.
	do
		local f = fixtures.new(nil)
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

		if not runtime.lacks.spawn then
			fixtures.fastScripted(f, "scripted", "good")
			local loadedPack = schema.load.pack(`{f.root}/packs/example`, { person = false }) :: schema.LoadedPack
			launch.drive({
				dir = dir,
				launcher = loadedPack.launchers.scripted,
				implementations = impl,
				log = function(_line: string) end,
			})
		else
			workflow.launch(dir, { launcher = "scripted", attempt = 1 })
			workflow.client(dir, { launcher = "scripted", attempt = 1, seconds = 0.1, ok = true })
			shared.driveNode(dir, "good", impl)
		end

		local finished, resumeErr = workflow.resume({
			dir = dir,
			answer = "accept",
			by = "Reviewer",
			implementations = impl,
			log = function(_line: string) end,
		})
		local logOk, logEvents, logDetail = checkEventLog(dir, eventListSchema, loadedSchemas)

		local iBriefOpen = findKind(logEvents, "node.opened", function(e)
			return e.node == "brief"
		end)
		local iBriefPinned, briefPinned = findKind(logEvents, "run.pinned", function(e)
			return e.node == "brief"
		end)
		local iBriefClose = findKind(logEvents, "node.closed", function(e)
			return e.node == "brief"
		end)
		local briefPins = if briefPinned then briefPinned.pins else nil
		local nestedOnlyPinned = allOfKind(logEvents, "run.pinned", function(e)
			return e.node == "setup" or e.node == "commit" or e.node == "integrate"
		end)

		report(
			resumeErr == nil
				and finished ~= nil
				and finished.checkpoint.status == "finished"
				and logOk
				and iBriefOpen ~= nil
				and iBriefPinned ~= nil
				and iBriefClose ~= nil
				and iBriefOpen < iBriefPinned
				and iBriefPinned < iBriefClose
				and briefPins ~= nil
				and briefPins.brief == "say-hello"
				and briefPins.target == "example"
				and #nestedOnlyPinned == 0,
			"sprint-shaped fixture logs brief and target in run.pinned between brief node.opened and node.closed, skips nested-only nodes, and validates",
			`{logDetail}; briefPins={if briefPins then runtime.jsonEncode(briefPins) else "nil"}; nestedPinned={#nestedOnlyPinned}`
		)

		local tree = if finished then finished.checkpoint.state.worktree else nil
		if tree then
			pcall(workspace.removeWorktree, runtime :: any, tree, true)
		end
		pcall(workspace.remove, runtime, `{runtime.tempDir()}/limen/{runId}`)
		pcall(workspace.remove, runtime, f.base)
	end

	-- 4. Older logs with no run.pinned events still validate against version 0.3.0.
	do
		local olderLog: { schema.RunEvent } = {
			{
				at = "2026-12-21T07:27:00Z",
				run = "20261221T072700Z-older1",
				seq = 1,
				kind = "run.started",
				workflow = "sprint",
				version = "0.6.0",
				policy = "interactive",
			},
			{
				at = "2026-12-21T07:27:01Z",
				run = "20261221T072700Z-older1",
				seq = 2,
				kind = "node.opened",
				node = "brief",
				nodeKind = "deterministic",
			},
			{
				at = "2026-12-21T07:27:02Z",
				run = "20261221T072700Z-older1",
				seq = 3,
				kind = "node.closed",
				node = "brief",
				nodeKind = "deterministic",
				status = "passed",
				summary = "ok",
			},
			{
				at = "2026-12-21T07:27:03Z",
				run = "20261221T072700Z-older1",
				seq = 4,
				kind = "run.finished",
			},
		}
		local allValidated = true
		for _, event in olderLog do
			local ok, issues = schema.validate.runEvent(event)
			if not ok or #issues > 0 then
				allValidated = false
				break
			end
		end
		local issues, errs = schema.checker.check(eventListSchema, olderLog, {
			root = "events",
			schemas = loadedSchemas,
		})
		report(
			allValidated and #errs == 0 and issues ~= nil and #issues == 0,
			"an older event log with no run.pinned events validates against schemas/run-event.json 0.3.0 and runEvent",
			`schema={joined(errs)}; value={joined(issues)}`
		)
	end
end
