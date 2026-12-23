--!strict
-- Post-session launcher report plugs, `session.ended` `reported` recording,
-- mismatch warnings in the run record, and the bundled client pack's report
-- plug under a fake home:
--
-- - a launcher with `report` records its models on `session.ended` and shows
--   requested and reported in the run record;
-- - a launcher without `report` records nothing on `session.ended`;
-- - a `report` that fails or prints bad JSON leaves the session passed with
--   the failure noted;
-- - a requested model differing from the reported list produces a warning in
--   the record beside the review and in `report.md`;
-- - the bundled reporting client pack reads models from a fixture conversation
--   under a fake home (never the real home) and returns `{}` when missing.
--
-- Run from tests/run or tests/only reported-model.

local events = require("@workflow/events")
local fixtures = require("./fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local LIVE_CLIENT = `{ROOT}/tests/fixtures/pull/live-client.luau`
local FIXTURE_REPORT = `{ROOT}/tests/fixtures/pull/report.luau`

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function makeEnv(home: string?): (name: string) -> string?
	return function(name: string): string?
		local upper = string.upper(name)
		if upper == "USERPROFILE" or upper == "HOME" then
			return home
		end
		return runtime.env(name)
	end
end

local function checkRunEvents(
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
	local issues, errs = schema.checker.check(eventListSchema, decoded, {
		root = "runEvents",
		schemas = loadedSchemas,
	})
	if #errs > 0 or issues == nil or #issues > 0 then
		return false, decoded, `schema={joined(errs)}; value={joined(issues)}`
	end
	return true, decoded, `{#decoded} event(s), seq 1..{#decoded}`
end

local function findKind(list: { schema.RunEvent }, kind: string, predicate: ((schema.RunEvent) -> boolean)?): schema.RunEvent?
	for _, event in list do
		if event.kind == kind and (predicate == nil or predicate(event)) then
			return event
		end
	end
	return nil
end

local function findReportingClient(): schema.Launcher?
	for _, launcher in schema.load.clientLaunchers(schema.locate.limenPacks()) do
		if launcher.report ~= nil and launcher.reader ~= nil then
			return launcher
		end
	end
	return nil
end

-- Runs an implement-only chained sprint with the given launcher, optional
-- requested model, and optional fake home env, returning the record text,
-- report text, session.ended event, and drive outcome.
local function runSprintCase(
	loadedSchemas: { [string]: { [string]: any } },
	eventListSchema: { [string]: any },
	options: {
		requestedModel: string?,
		reportArgs: { string }?,
		fakeHome: string?,
	}
): (boolean, string, {
	outcome: launch.Outcome?,
	driveErr: string?,
	logOk: boolean,
	sessionEnded: schema.RunEvent?,
	recordText: string,
	reportText: string,
})
	local f = fixtures.new(nil)
	local impl = shared.registry()
	local wfFile = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
		{ usd = 10, visits = 6 },
		{ "plan" }
	)
	local created = workflow.create({
		file = wfFile,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = if options.requestedModel then { brief = f.brief, model = options.requestedModel } else { brief = f.brief },
		policy = "chained",
		client = { id = "fixture-client", upward = {}, fileTools = {} },
		implementations = impl,
	})
	workflow.resume({ dir = created.dir, implementations = impl, log = function() end })
	local dir = created.dir

	local streamFile = `{f.base}/stream.jsonl`
	runtime.writeFile(
		streamFile,
		table.concat({
			runtime.jsonEncode({
				kind = "init",
				init = {
					tools = runtime.jsonArray({}),
					skills = runtime.jsonArray({}),
					commands = runtime.jsonArray({}),
					plugins = runtime.jsonArray({}),
					builtins = runtime.jsonArray({}),
					agents = runtime.jsonArray({}),
					session = "sess-123",
					cwd = ".",
				},
			}),
			runtime.jsonEncode({ kind = "done", ok = true, output = "done", cost = 0, turns = 1 }),
		}, "\n") .. "\n"
	)
	local launcher: schema.Launcher = {
		id = "fixture-client",
		command = { runtime.executable, "run", runs.REPLAY, streamFile, "0" },
		spend = false,
		reader = runs.READER,
		report = options.reportArgs,
	}
	local outcome, driveErr = launch.drive({
		dir = dir,
		launcher = launcher,
		env = if options.fakeHome then makeEnv(options.fakeHome) else nil,
		implementations = impl,
		log = function() end,
	})
	local logOk, logEvents, logDetail = checkRunEvents(dir, eventListSchema, loadedSchemas)
	local ended = findKind(logEvents, "session.ended", function(e)
		return e.node == "implement" and e.attempt == 1
	end)
	local recordPin = if outcome and outcome.view.run.pins then outcome.view.run.pins.record else nil
	local recordFile = if typeof(recordPin) == "string" then recordPin else `{dir}/record.md`
	local recordText = if runtime.isFile(recordFile) then runtime.readFile(recordFile) else ""
	local reportFile = `{dir}/report.md`
	local reportText = if runtime.isFile(reportFile) then runtime.readFile(reportFile) else ""
	runs.cleanup(f, dir)
	return driveErr == nil and outcome ~= nil and logOk,
		`err={tostring(driveErr)}; {logDetail}`,
		{
			outcome = outcome,
			driveErr = driveErr,
			logOk = logOk,
			sessionEnded = ended,
			recordText = recordText,
			reportText = reportText,
		}
end

return function(report: Report)
	local loadedSchemas, schemaIssues = schema.load.schemas("schemas")
	if not loadedSchemas then
		report(false, "published schemas load for reported-model tests", joined(schemaIssues))
		return
	end
	local runEventSchema = loadedSchemas["run-event.json"]
	local launcherSchema = loadedSchemas["launcher.json"]
	local sessionEventSchema = loadedSchemas["session-event.json"]
	local function versionAtLeast(actual: unknown, minMajor: number, minMinor: number): boolean
		local major, minor = string.match(tostring(actual), "^(%d+)%.(%d+)%.%d+$")
		if not major or not minor then
			return false
		end
		local mj, mn = tonumber(major) :: number, tonumber(minor) :: number
		return mj > minMajor or (mj == minMajor and mn >= minMinor)
	end
	report(
		runEventSchema ~= nil
			and versionAtLeast(runEventSchema.version, 0, 7)
			and launcherSchema ~= nil
			and versionAtLeast(launcherSchema.version, 0, 2)
			and sessionEventSchema ~= nil
			and versionAtLeast(sessionEventSchema.version, 0, 2),
		"run-event.json (>=0.7.0), launcher.json (>=0.2.0), and session-event.json (>=0.2.0) bump versions cleanly",
		`run-event={tostring(runEventSchema and runEventSchema.version)}, launcher={tostring(launcherSchema and launcherSchema.version)}, session-event={tostring(sessionEventSchema and sessionEventSchema.version)}`
	)
	if not runEventSchema then
		return
	end
	local eventListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/run-event.json" },
	}

	-- 1. Backward compatibility: legacy session.ended without reported still validates.
	do
		local legacyEnded: schema.RunEvent = {
			at = "2026-12-21T07:28:10Z",
			run = "20261221T072700Z-legacy",
			seq = 1,
			kind = "session.ended",
			node = "implement",
			attempt = 1,
			launcher = "scripted",
			outcome = "finished",
		}
		local val, valIssues = schema.validate.runEvent(legacyEnded)
		local issues, errs = schema.checker.check(runEventSchema, legacyEnded, {
			root = "event",
			schemas = loadedSchemas,
		})
		report(
			val ~= nil and #valIssues == 0 and #errs == 0 and issues ~= nil and #issues == 0,
			"an older session.ended event without reported or reportError still validates against run-event 0.7.0",
			`val={joined(valIssues)}; schema={joined(errs)}; issues={joined(issues)}`
		)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  report subprocess tests: {runtime.name} cannot spawn processes, so these run on Lune`)
		return
	end

	local scratch = `{runtime.tempDir()}/limen-tests-reported-model-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, scratch)
	local reportScript = FIXTURE_REPORT

	-- 2. Launcher with `report` records its models on session.ended, expands {home},
	--    shows requested and reported in the record, and emits no warning when they match.
	do
		local fakeHome = `{scratch}/home-match`
		workspace.makeDirs(runtime :: any, fakeHome)
		runtime.writeFile(`{fakeHome}/model.txt`, "model-alpha\n")

		local ok, detail, res = runSprintCase(loadedSchemas, eventListSchema, {
			requestedModel = "model-alpha",
			reportArgs = { "lune", "run", reportScript, "echo-home", "{home}" },
			fakeHome = fakeHome,
		})
		local ended = res.sessionEnded
		local models = if ended and ended.reported then ended.reported.models else nil
		report(
			ok
				and ended ~= nil
				and ended.outcome == "finished"
				and ended.reportError == nil
				and models ~= nil
				and #models == 1
				and models[1] == "model-alpha"
				and contains(res.recordText, "| Requested | Reported |")
				and contains(res.recordText, "| fixture-client | model-alpha | model-alpha |")
				and not contains(res.recordText, "## Warnings")
				and not contains(res.reportText, "## Warnings"),
			"a launcher with report expands {home}, records reported models on session.ended, shows requested and reported in the record, and warns nothing when they match",
			`{detail}; models={if models then table.concat(models, ",") else "nil"}`
		)
	end

	-- 3. Launcher without `report` records nothing on session.ended.
	do
		local ok, detail, res = runSprintCase(loadedSchemas, eventListSchema, {
			requestedModel = "model-alpha",
			reportArgs = nil,
		})
		local ended = res.sessionEnded
		report(
			ok
				and ended ~= nil
				and ended.outcome == "finished"
				and ended.reported == nil
				and ended.reportError == nil
				and contains(res.recordText, "| fixture-client | model-alpha | not reported |")
				and not contains(res.recordText, "## Warnings"),
			"a launcher without report records neither reported nor reportError on session.ended",
			`{detail}; reported={tostring(ended and ended.reported)}; reportError={tostring(ended and ended.reportError)}`
		)
	end

	-- 4. A report that fails (exit 2) or prints bad JSON (or invalid models shape)
	--    leaves the session passed with the failure noted.
	for _, case in
		{
			{ mode = "fail", expect = "exited with 2", label = "exits with 2" },
			{ mode = "bad-json", expect = "not a JSON object", label = "prints invalid JSON" },
			{ mode = "bad-models", expect = "invalid models", label = "prints malformed models" },
		}
	do
		local ok, detail, res = runSprintCase(loadedSchemas, eventListSchema, {
			requestedModel = "model-alpha",
			reportArgs = { "lune", "run", reportScript, case.mode },
		})
		local ended = res.sessionEnded
		local status = if res.outcome then res.outcome.view.checkpoint.status else "nil"
		report(
			ok
				and status == "finished"
				and ended ~= nil
				and ended.outcome == "finished"
				and ended.reported == nil
				and typeof(ended.reportError) == "string"
				and contains(ended.reportError :: string, case.expect)
				and contains(res.recordText, "report failed:"),
			`a report that {case.label} leaves the session passed with the failure noted`,
			`{detail}; status={status}; reportError={tostring(ended and ended.reportError)}`
		)
	end

	-- 5. A requested model differing from the reported list produces the warning
	--    in the run record beside the review and in report.md (both single mismatch
	--    and fallback adding a second model).
	for _, case in
		{
			{
				label = "different single model",
				requested = "model-requested",
				reported = { "model-actual" },
				expectCell = "model-actual",
			},
			{
				label = "requested plus fallback model",
				requested = "model-requested",
				reported = { "model-requested", "model-fallback" },
				expectCell = "model-requested, model-fallback",
			},
		}
	do
		local args: { string } = { "lune", "run", reportScript, "models" }
		for _, name in case.reported do
			table.insert(args, name)
		end
		local ok, detail, res = runSprintCase(loadedSchemas, eventListSchema, {
			requestedModel = case.requested,
			reportArgs = args,
		})
		local ended = res.sessionEnded
		local models = if ended and ended.reported then ended.reported.models else nil
		local warnAt = string.find(res.recordText, "## Warnings", 1, true)
		local decisionsAt = string.find(res.recordText, "## Decisions", 1, true)
		local expectedWarning = `requested model \`{case.requested}\`, but \`{table.concat(case.reported, "`, `")}\` answered.`
		report(
			ok
				and ended ~= nil
				and models ~= nil
				and #models == #case.reported
				and contains(res.recordText, `| fixture-client | {case.requested} | {case.expectCell} |`)
				and warnAt ~= nil
				and decisionsAt ~= nil
				and warnAt < decisionsAt
				and contains(res.recordText, expectedWarning)
				and contains(res.reportText, "## Warnings")
				and contains(res.reportText, expectedWarning),
			`when a requested model differs from reported ({case.label}), the record warns beside the review`,
			`{detail}; warnAt={tostring(warnAt)}; decisionsAt={tostring(decisionsAt)}`
		)
	end

	-- 6. Bundled client pack report plug: reads models from a fixture conversation
	--    under a fake home via injected env and returns {} when missing.
	do
		local client = findReportingClient()
		report(
			client ~= nil,
			"a bundled client pack declares both reader and report",
			if client then client.id else "none found"
		)
		if client and client.reader and client.report then
			local streamPath = `{ROOT}/packs/{client.id}/fixtures/stream.jsonl`
			local transcriptFixture = `{ROOT}/packs/{client.id}/fixtures/transcript.jsonl`
			local reader, openErr = harness.openReader(client.reader)
			if not reader then
				report(false, "bundled client pack reader opens on stream fixture", tostring(openErr))
			else
				local parsed: { harness.Event } = {}
				local scratchPath: string? = nil
				for line in string.gmatch(runtime.readFile(streamPath), "[^\r\n]+") do
					local produced, readErr = reader:read(line)
					if readErr then
						reader:close()
						error(readErr)
					end
					for _, event in produced :: { harness.Event } do
						table.insert(parsed, event)
						if event.kind == "scratch" then
							scratchPath = event.path
						end
					end
				end
				reader:close()

				local relScratch = if scratchPath and string.sub(scratchPath, 1, 2) == "~/" then string.sub(scratchPath, 3) else nil
				local fakeHome = `{scratch}/client-fake-home`
				local emptyHome = `{scratch}/client-empty-home`
				workspace.makeDirs(runtime :: any, emptyHome)
				if relScratch then
					local logsDir = `{fakeHome}/{relScratch}/.system_generated/logs`
					workspace.makeDirs(runtime :: any, logsDir)
					runtime.writeFile(`{logsDir}/transcript.jsonl`, runtime.readFile(transcriptFixture))
				end

				local expectedModels: { string } = {}
				local seen: { [string]: boolean } = {}
				for line in string.gmatch(runtime.readFile(transcriptFixture), "[^\r\n]+") do
					local decOk, entry = pcall(runtime.jsonDecode, line)
					if decOk and typeof(entry) == "table" then
						local m = (entry :: any).model
						if typeof(m) == "string" and m ~= "" and not seen[m] then
							seen[m] = true
							table.insert(expectedModels, m)
						end
					end
				end

				local got, gotErr = harness.runReport(client.report, parsed, { name = client.id, env = makeEnv(fakeHome) })
				local gotModels: { string } = if got and got.models then got.models else {}
				local same = #gotModels == #expectedModels and #expectedModels > 0
				for i = 1, #expectedModels do
					if gotModels[i] ~= expectedModels[i] then
						same = false
					end
				end
				local absent, absentErr = harness.runReport(client.report, parsed, { name = client.id, env = makeEnv(emptyHome) })
				report(
					relScratch ~= nil
						and gotErr == nil
						and same
						and absentErr == nil
						and absent ~= nil
						and absent.models == nil,
					"the bundled client report reads distinct models from a fixture conversation under a fake home and returns {} when missing",
					`got={table.concat(gotModels, ",")} (err={tostring(gotErr)}); absent={runtime.jsonEncode(absent or {})} (err={tostring(absentErr)})`
				)
			end
		end
	end

	-- 7. A launcher without a reader still tolerates a report plug (empty stdin).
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
		local launcher: schema.Launcher = {
			id = "plain-with-report",
			command = { runtime.executable, "run", LIVE_CLIENT, "silent" },
			spend = false,
			report = { "lune", "run", reportScript, "empty" },
		}
		local outcome, driveErr = launch.drive({
			dir = started.dir,
			launcher = launcher,
			implementations = impl,
			log = function() end,
		})
		local logOk, logEvents, logDetail = checkRunEvents(started.dir, eventListSchema, loadedSchemas)
		local ended = findKind(logEvents, "session.ended", function(e)
			return e.node == "implement" and e.attempt == 1
		end)
		report(
			driveErr == nil
				and outcome ~= nil
				and logOk
				and ended ~= nil
				and ended.outcome == "finished"
				and ended.reported == nil
				and ended.reportError == nil,
			"a launcher with report returning {} leaves reported and reportError omitted on session.ended",
			`{logDetail}; err={tostring(driveErr)}`
		)
		runs.cleanup(f, started.dir)
	end

	workspace.remove(runtime, scratch)
end
