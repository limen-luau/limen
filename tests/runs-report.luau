--!strict
-- `limen runs report`: builds a fixture folder of record.json files spanning
-- two roles, three launcher/model pairs (plus a client-default model with
-- reportedModels that must stay "default"), an older layout missing fields, and
-- an unreadable record.json, then checks every column, --target, --since,
-- --json schema agreement, missing-field counts, and parseSpent.
--
-- Runs from tests/run, or alone with `lune run tests/only runs-report`.

local runner = require("./runner")
local runs = require("@runs")
local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/+$", ""))

local function writeJson(path: string, value: unknown)
	local dir = string.match(path, "^(.*)/[^/]+$")
	if dir then
		workspace.makeDirs(runtime :: any, dir)
	end
	runtime.writeFile(path, runtime.jsonEncode(value) .. "\n")
end

local function close(a: number?, b: number, eps: number?): boolean
	if a == nil then
		return false
	end
	return math.abs(a - b) <= (eps or 1e-6)
end

local function findRow(
	rows: { schema.RunsReportRow },
	role: string,
	launcher: string,
	model: string
): schema.RunsReportRow?
	for _, row in rows do
		if row.role == role and row.launcher == launcher and row.model == model then
			return row
		end
	end
	return nil
end

local function findMissing(
	missing: { schema.RunsReportMissingField },
	field: string
): schema.RunsReportMissingField?
	for _, item in missing do
		if item.field == field then
			return item
		end
	end
	return nil
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function test(report: Report)
	-- 1. Spent parsing in one place.
	local p1 = runs.report.parseSpent("$0.1092")
	local p2 = runs.report.parseSpent("$1,234.50")
	local p3 = runs.report.parseSpent("0.25")
	local p4 = runs.report.parseSpent(0.5)
	local p5 = runs.report.parseSpent("not reported")
	local p6 = runs.report.parseSpent("unknown")
	local p7 = runs.report.parseSpent("")
	local p8 = runs.report.parseSpent("-$1.00")
	report(
		close(p1, 0.1092)
			and close(p2, 1234.5)
			and close(p3, 0.25)
			and close(p4, 0.5)
			and p5 == nil
			and p6 == nil
			and p7 == nil
			and p8 == nil,
		"parseSpent parses formatted dollar strings and numbers and returns nil for unreported or invalid values",
		`p1={tostring(p1)} p2={tostring(p2)} p3={tostring(p3)} p4={tostring(p4)} p5={tostring(p5)} p6={tostring(p6)} p7={tostring(p7)} p8={tostring(p8)}`
	)

	-- 2. Build fixture runs directory under tempDir.
	local base = workspace.normalize(`{runtime.tempDir()}/limen-tests-{runner.uniqueId("runs-report")}`)
	local runsDir = `{base}/runs`
	workspace.makeDirs(runtime :: any, runsDir)

	-- Run 1: engineer, client-a, model-alpha, target alpha, 2026-12-10
	-- Passed implement on 1st attempt (120s), accepted at review, cost $0.1000, turns 10.
	writeJson(`{runsDir}/20261210T100000Z-r1/record.json`, {
		record = 2,
		brief = { id = "b1", role = "engineer", target = "alpha" },
		run = {
			id = "20261210T100000Z-r1",
			harness = "client-a@1.0.0",
			started = "2026-12-10T10:00:00Z",
			closed = "2026-12-10",
		},
		outcome = { status = "finished", cost = 0.15, costText = "$0.1500" },
		clients = {
			{
				node = "implement",
				attempt = 1,
				launcher = "client-a",
				model = "model-alpha",
				spent = "$0.1000",
				turns = "10",
				ended = "exited",
			},
			{
				node = "document",
				attempt = 1,
				launcher = "client-z",
				model = "doc-model",
				spent = "$0.0500",
				turns = "4",
				ended = "exited",
			},
		},
		nodes = {
			{ n = 1, id = "implement", kind = "agent", status = "passed", attempts = 1, seconds = 120 },
			{ n = 2, id = "commands", kind = "gate", status = "passed" },
		},
		gates = {
			{ id = "commands", gate = "commands", ok = true },
		},
		answers = {
			{ node = "review", option = "accept" },
		},
	})

	-- Run 2: engineer, client-a, model-alpha, target alpha, 2026-12-15
	-- Implement took 2 attempts (240s total via two client entries), failed commands gate, revised then stopped at review.
	writeJson(`{runsDir}/20261215T100000Z-r2/record.json`, {
		record = 2,
		brief = { id = "b2", role = "engineer", target = "alpha" },
		run = {
			id = "20261215T100000Z-r2",
			harness = "client-a@1.0.0",
			started = "2026-12-15T10:00:00Z",
			closed = "2026-12-15",
		},
		outcome = { status = "stopped", cost = 0.3, costText = "$0.3000" },
		clients = {
			{
				node = "implement",
				attempt = 1,
				launcher = "client-a",
				model = "model-alpha",
				spent = "$0.1200",
				turns = "12",
				seconds = 90,
				ended = "exited",
			},
			{
				node = "implement",
				attempt = 2,
				launcher = "client-a",
				model = "model-alpha",
				spent = "$0.1800",
				turns = "18",
				seconds = 150,
				ended = "exited",
			},
		},
		nodes = {
			{ n = 1, id = "implement", kind = "agent", status = "passed", attempts = 2 },
			{ n = 2, id = "commands", kind = "gate", status = "failed" },
		},
		gates = {
			{ id = "commands", gate = "commands", ok = false },
			{ id = "plan", gate = "plan", ok = false },
		},
		answers = {
			{ node = "review", option = "revise to implement" },
			{ node = "review", option = "stop" },
		},
	})

	-- Run 3: engineer, client-b, "client default" (must stay "default" even with reportedModels!), target beta, 2026-12-05
	-- Cost and turns are "not reported", implement duration missing.
	writeJson(`{runsDir}/20261205T100000Z-r3/record.json`, {
		record = 2,
		brief = { id = "b3", role = "engineer", target = "beta" },
		run = {
			id = "20261205T100000Z-r3",
			harness = "client-b@2.0.0",
			started = "2026-12-05T10:00:00Z",
			closed = "2026-12-05",
		},
		outcome = { status = "finished", cost = 0, costText = "$0.0000" },
		clients = {
			{
				node = "implement",
				attempt = 1,
				launcher = "client-b",
				model = "client default",
				reportedModels = { "must-not-guess-model" },
				spent = "not reported",
				turns = "not reported",
				ended = "exited",
			},
		},
		nodes = {
			{ n = 1, id = "implement", kind = "agent", status = "passed" },
		},
		gates = {
			{ id = "commands", gate = "commands", ok = true },
		},
		answers = {
			{ node = "review", option = "accept" },
		},
	})

	-- Run 4: writer, client-c, model-beta, target alpha, 2026-12-20
	-- Passed on 1st attempt (60s), accepted, cost $0.2092, turns 8.
	writeJson(`{runsDir}/20261220T100000Z-r4/record.json`, {
		record = 2,
		brief = { id = "b4", role = "writer", target = "alpha" },
		run = {
			id = "20261220T100000Z-r4",
			harness = "client-c@0.5.0",
			started = "2026-12-20T10:00:00Z",
			closed = "2026-12-20",
		},
		outcome = { status = "finished", cost = 0.2092, costText = "$0.2092" },
		clients = {
			{
				node = "implement",
				attempt = 1,
				launcher = "client-c",
				model = "model-beta",
				spent = "$0.2092",
				turns = "8",
				ended = "exited",
			},
		},
		nodes = {
			{ n = 1, id = "implement", kind = "agent", status = "passed", attempts = 1, seconds = 60 },
		},
		gates = {
			{ id = "ownership", gate = "ownership", ok = false },
		},
		answers = {
			{ node = "review", option = "accept" },
		},
	})

	-- Run 5: older layout record (record v1 style) missing harness, closed,
	-- clients, gates, answers, and implement.seconds.
	writeJson(`{runsDir}/20261201T080000Z-old/record.json`, {
		record = 1,
		brief = { id = "b-old", role = "writer", target = "alpha" },
		run = {
			id = "20261201T080000Z-old",
			started = "2026-12-01T08:00:00Z",
		},
		nodes = {
			{ n = 1, id = "implement", kind = "agent", status = "failed", attempts = 2 },
			{ n = 2, id = "layers", kind = "gate", status = "failed" },
		},
	})

	-- Run 6: malformed JSON file — must be counted as unreadable, never fail.
	workspace.makeDirs(runtime :: any, `{runsDir}/20261221T000000Z-bad`)
	runtime.writeFile(`{runsDir}/20261221T000000Z-bad/record.json`, "{ not valid json")

	-- 3. Collect unfiltered report and verify every column.
	local data = runs.report.collect({ runsDir })
	local engA = findRow(data.rows, "engineer", "client-a", "model-alpha")
	local engB = findRow(data.rows, "engineer", "client-b", "default")
	local writerC = findRow(data.rows, "writer", "client-c", "model-beta")
	local writerOld = findRow(data.rows, "writer", "unknown", "default")

	report(
		data.records == 5 and data.unreadable == 1 and #data.rows == 4,
		"collect reads all valid records across roles and launcher/model pairs and counts unreadable files",
		`records={data.records} unreadable={data.unreadable} rows={#data.rows}`
	)
	report(
		engA ~= nil
			and engA.runs == 2
			and engA.accepted == 1
			and engA.firstAttemptPasses == 1
			and engA.passedCount == 2
			and close(engA.meanAttemptsToPass, 1.5)
			and engA.gateFailures.commands == 1
			and engA.gateFailures.plan == 1
			and close(engA.totalCost, 0.4)
			and close(engA.meanCost, 0.2)
			and engA.costCount == 2
			and close(engA.meanTurns, 20)
			and engA.turnsCount == 2
			and close(engA.meanImplementMinutes, 3)
			and engA.implementMinutesCount == 2,
		"engineer/client-a/model-alpha aggregates runs, accepted, first-attempt passes, mean attempts, gate failures, cost, turns, and implement minutes",
		if engA then runtime.jsonEncode(engA) else "missing"
	)
	report(
		engB ~= nil
			and engB.runs == 1
			and engB.accepted == 1
			and engB.firstAttemptPasses == 1
			and close(engB.meanAttemptsToPass, 1)
			and engB.totalCost == nil
			and engB.meanCost == nil
			and engB.costCount == 0
			and engB.meanTurns == nil
			and engB.turnsCount == 0
			and engB.meanImplementMinutes == nil
			and engB.implementMinutesCount == 0,
		"client default model is reported as default (never guessed from reportedModels) with unknown cost, turns, and duration",
		if engB then runtime.jsonEncode(engB) else "missing"
	)
	report(
		writerC ~= nil
			and writerC.runs == 1
			and writerC.accepted == 1
			and writerC.firstAttemptPasses == 1
			and close(writerC.meanAttemptsToPass, 1)
			and writerC.gateFailures.ownership == 1
			and close(writerC.totalCost, 0.2092)
			and close(writerC.meanCost, 0.2092)
			and close(writerC.meanTurns, 8)
			and close(writerC.meanImplementMinutes, 1),
		"writer/client-c/model-beta matches every column for the second role",
		if writerC then runtime.jsonEncode(writerC) else "missing"
	)
	report(
		writerOld ~= nil
			and writerOld.runs == 1
			and writerOld.accepted == 0
			and writerOld.firstAttemptPasses == 0
			and writerOld.passedCount == 0
			and writerOld.meanAttemptsToPass == nil
			and writerOld.gateFailures.layers == 1
			and writerOld.totalCost == nil
			and writerOld.costCount == 0,
		"older record layout does not fail and falls back to unknown launcher, default model, and gate node failures",
		if writerOld then runtime.jsonEncode(writerOld) else "missing"
	)

	-- 4. Missing-field counts name records and distinct rows affected.
	local missClients = findMissing(data.missingFields, "clients")
	local missSpent = findMissing(data.missingFields, "clients.spent")
	local missTurns = findMissing(data.missingFields, "clients.turns")
	local missSeconds = findMissing(data.missingFields, "implement.seconds")
	local missHarness = findMissing(data.missingFields, "run.harness")
	local missClosed = findMissing(data.missingFields, "run.closed")
	local missAnswers = findMissing(data.missingFields, "answers")
	local missGates = findMissing(data.missingFields, "gates")
	local missOutcome = findMissing(data.missingFields, "outcome")
	report(
		missClients ~= nil and missClients.records == 1 and missClients.rows == 1
			and missSpent ~= nil and missSpent.records == 1 and missSpent.rows == 1
			and missTurns ~= nil and missTurns.records == 1 and missTurns.rows == 1
			and missSeconds ~= nil and missSeconds.records == 2 and missSeconds.rows == 2
			and missHarness ~= nil and missHarness.records == 1 and missHarness.rows == 1
			and missClosed ~= nil and missClosed.records == 1 and missClosed.rows == 1
			and missAnswers ~= nil and missAnswers.records == 1 and missAnswers.rows == 1
			and missGates ~= nil and missGates.records == 1 and missGates.rows == 1
			and missOutcome ~= nil and missOutcome.records == 1 and missOutcome.rows == 1,
		"missing fields count both records and distinct rows affected",
		runtime.jsonEncode(data.missingFields)
	)

	-- 5. Text output contains headers, rows, unknown markers, missing fields, and unreadable count.
	local rendered = runs.report.render(data)
	report(
		contains(rendered, "ROLE")
			and contains(rendered, "LAUNCHER")
			and contains(rendered, "MODEL")
			and contains(rendered, "GATE-FAILS")
			and contains(rendered, "TOTAL-COST")
			and contains(rendered, "MEAN-COST")
			and contains(rendered, "MEAN-TURNS")
			and contains(rendered, "MEAN-MIN")
			and contains(rendered, "commands=1, plan=1")
			and contains(rendered, "$0.4000")
			and contains(rendered, "unknown")
			and contains(rendered, "missing fields:")
			and contains(rendered, "implement.seconds: 2 record(s), 2 row(s)")
			and contains(rendered, "unreadable record.json file(s): 1"),
		"rendered report includes every column, gate failure breakdown, unknown values, missing fields, and unreadable count",
		rendered
	)

	-- 6. Filters: --target and --since.
	local byTarget = runs.report.collect({ runsDir }, { target = "alpha" })
	local bySince = runs.report.collect({ runsDir }, { since = "2026-12-10" })
	local byBoth = runs.report.collect({ runsDir }, { target = "alpha", since = "2026-12-15" })
	report(
		byTarget.records == 4
			and byTarget.filters ~= nil
			and byTarget.filters.target == "alpha"
			and findRow(byTarget.rows, "engineer", "client-b", "default") == nil
			and bySince.records == 3
			and bySince.filters ~= nil
			and bySince.filters.since == "2026-12-10"
			and findRow(bySince.rows, "writer", "unknown", "default") == nil
			and findRow(bySince.rows, "engineer", "client-b", "default") == nil
			and byBoth.records == 2
			and findRow(byBoth.rows, "engineer", "client-a", "model-alpha") ~= nil
			and findRow(byBoth.rows, "writer", "client-c", "model-beta") ~= nil,
		"target and since filters narrow rows and record applied filters",
		`target={byTarget.records} since={bySince.records} both={byBoth.records}`
	)

	-- 7. Schema validation (Luau validator + published JSON Schema).
	local glossary, glossaryIssues = schema.load.glossary(`{ROOT}/schemas`)
	local loadedSchemas, schemaIssues = schema.load.schemas(`{ROOT}/schemas`)
	local reportSchema = if loadedSchemas then loadedSchemas["runs-report.json"] else nil
	local decoded = runtime.jsonDecode(runtime.jsonEncode(data))
	local luauVal, luauIssues = schema.validate.runsReport(decoded)
	local jsonIssues: { string }? = nil
	local jsonSchemaErrs: { string } = { "schema not loaded" }
	if reportSchema and glossary then
		jsonIssues, jsonSchemaErrs = schema.checker.check(reportSchema, decoded, {
			root = "runsReport",
			glossary = glossary,
			schemas = loadedSchemas,
		})
	end
	report(
		glossary ~= nil
			and reportSchema ~= nil
			and luauVal ~= nil
			and #luauIssues == 0
			and #jsonSchemaErrs == 0
			and jsonIssues ~= nil
			and #jsonIssues == 0,
		"report JSON validates against both schema.validate.runsReport and schemas/runs-report.json",
		`glossary={table.concat(glossaryIssues, "; ")} schemas={table.concat(schemaIssues, "; ")} luau={table.concat(luauIssues, "; ")} json={table.concat(jsonIssues or jsonSchemaErrs, "; ")}`
	)

	-- 8. End-to-end CLI invocation with LIMEN_HOME pointing at the temp base.
	local cliJson = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/limen.luau`, "runs", "report", "--target", "alpha", "--since", "2026-12-10", "--json" },
		{ env = { LIMEN_HOME = base, LIMEN_PERSON = "" } }
	)
	local cliBadSince = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/limen.luau`, "runs", "report", "--since", "not-a-date" },
		{ env = { LIMEN_HOME = base, LIMEN_PERSON = "" } }
	)
	local cliOkDecode, cliParsed = pcall(runtime.jsonDecode, cliJson.stdout)
	local cliValid = if cliOkDecode then schema.validate.runsReport(cliParsed) else nil
	report(
		cliJson.ok
			and cliOkDecode
			and cliValid ~= nil
			and cliValid.records == 3
			and cliBadSince.code == 2,
		"limen runs report --target --since --json works end-to-end and refuses invalid --since",
		`json=({cliJson.code}) {string.sub(cliJson.stdout .. cliJson.stderr, 1, 200)}; badSince=({cliBadSince.code}) {cliBadSince.stderr}`
	)

	workspace.remove(runtime, base)
end

return test
