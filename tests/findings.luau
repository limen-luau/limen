--!strict
-- Structured check findings (`schemas/finding.json`, `@limen/findings`, and the
-- `{findings}` seated-check placeholder): valid documents are kept beside the
-- check's log as `logs/<node>-<attempt>-<check>.findings.json`, invalid
-- documents fail the check naming the problem, checks writing nothing are
-- unaffected, and the published schema agrees with the Luau validator.
--
-- Run from tests/run or tests/only findings.

local fixtures = require("./fixtures/sprint/fixture")
local findingsApi = require("@limen/findings")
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

local function write(path: string, contents: unknown)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(runtime :: any, parent)
	end
	local text = if typeof(contents) == "string" then contents else runtime.jsonEncode(contents) .. "\n"
	runtime.writeFile(path, text)
end

local function norm(path: string): string
	return string.lower(schema.locate.normalize(path))
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function commandsWorkflow(base: string): string
	local file = `{base}/sprint-findings.json`
	write(file, {
		extends = fixtures.SPRINT,
		remove = { "setup", "preflight", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
		patch = {
			worktree = { next = "implement" },
			implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
			commit = { next = "review" },
		},
	})
	return file
end

local function visit(view: workflow.View, id: string): workflow.NodeRecord?
	local found = nil
	for _, entry in view.records do
		if entry.id == id then
			found = entry
		end
	end
	return found
end

local function commandsCheckOf(view: workflow.View): workflow.CheckRecord?
	local implRec = visit(view, "implement")
	for _, check in (implRec and implRec.checks) or {} do
		if check.node == "commands" then
			return check
		end
	end
	return nil
end

local function cleanupView(view: workflow.View)
	local tree = view.checkpoint.state.worktree
	if tree then
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/limen/{view.run.id}`
	if runtime.isDir(temp) then
		pcall(workspace.remove, runtime, temp)
	end
end

local FIXTURE_CHECK = table.concat({
	"--!strict",
	'local findings = require("@limen/findings")',
	'local runtime = require("@limen/runtime")',
	"",
	"local snapshotPath = runtime.args[1]",
	"local settingsPath = runtime.args[2]",
	"local findingsPath = runtime.args[3]",
	'if typeof(snapshotPath) ~= "string" or not runtime.isFile(snapshotPath) then',
	'\truntime.eprint("missing snapshot")',
	"\truntime.exit(2)",
	"end",
	'if typeof(settingsPath) ~= "string" or not runtime.isFile(settingsPath) then',
	'\truntime.eprint("missing settings")',
	"\truntime.exit(2)",
	"end",
	"local settings = runtime.jsonDecode(runtime.readFile(settingsPath)) :: { [string]: any }",
	'if typeof(settings.recordPath) == "string" and settings.recordPath ~= "" then',
	"\truntime.writeFile(settings.recordPath, tostring(findingsPath))",
	"end",
	'if settings.mode == "valid" then',
	'\tlocal doc = findings.document("findings-fixture/findings-check")',
	"\tfindings.add(doc, {",
	'\t\tpath = "src/hello.txt",',
	"\t\tline = 1,",
	'\t\trule = "sample-rule",',
	'\t\tmessage = "Sample finding on an added line.",',
	'\t\tseverity = "warning",',
	"\t\tadded = true,",
	"\t})",
	"\tfindings.write(findingsPath, doc)",
	'elseif settings.mode == "valid-empty" then',
	'\tlocal doc = findings.document("findings-fixture/findings-check")',
	"\tfindings.write(findingsPath, doc)",
	'elseif settings.mode == "invalid-schema" then',
	"\truntime.writeFile(findingsPath, runtime.jsonEncode({",
	"\t\tversion = 1,",
	'\t\tcheck = "findings-fixture/findings-check",',
	"\t\tfindings = {",
	"\t\t\t{",
	'\t\t\t\tpath = "src/hello.txt",',
	"\t\t\t\tline = 0,",
	'\t\t\t\trule = "sample-rule",',
	'\t\t\t\tmessage = "Bad severity and line.",',
	'\t\t\t\tseverity = "fatal",',
	"\t\t\t\tadded = true,",
	"\t\t\t},",
	"\t\t},",
	"\t}) .. \"\\n\")",
	'elseif settings.mode == "invalid-json" then',
	'\truntime.writeFile(findingsPath, "{ not valid json")',
	"end",
	'if settings.exitCode == 1 then',
	'\truntime.print("fixture check reported failure")',
	'\truntime.print("src/hello.txt:1: sample failure line")',
	"\truntime.exit(1)",
	"end",
	'runtime.print("fixture check passed")',
	"runtime.exit(0)",
}, "\n") .. "\n"

local function installFindingsPack(rootDir: string)
	local dest = `{rootDir}/packs/findings-fixture`
	write(`{dest}/pack.json`, {
		id = "findings-fixture",
		version = "0.1.0",
		extends = runtime.jsonArray({}),
		requires = { limen = "^0.2.0" },
		roles = runtime.jsonArray({}),
		checks = {
			{
				id = "findings-check",
				claim = "Findings fixture check runs",
				run = {
					runtime.executable,
					"run",
					"{pack}/check.luau",
					"{snapshot}",
					"{settings}",
					"{findings}",
				},
			},
		},
	})
	write(`{dest}/check.luau`, FIXTURE_CHECK)
end

return function(report: Report)
	local impl = shared.registry()
	local base = scratch("findings")

	local okRun, errRun = pcall(function()
		-- 1. Published schema validates against glossary and agrees with the Luau validator,
		--    and @limen/findings builds/encodes/writes valid documents (including empty lists).
		do
			local glossary, glossaryIssues = schema.load.glossary(`{ROOT}/schemas`)
			local loaded, loadIssues = schema.load.schemas(`{ROOT}/schemas`)
			local findingSchema = if loaded then loaded["finding.json"] else nil

			local emptyDoc = findingsApi.document("demo-pack/demo-check")
			local emptyEncoded = findingsApi.encode(emptyDoc)
			local emptyDecoded = runtime.jsonDecode(emptyEncoded)

			local fullDoc = findingsApi.document("demo-pack/demo-check")
			findingsApi.add(fullDoc, {
				path = "src/example.luau",
				line = 7,
				rule = "line-rule",
				message = "Added line triggered rule.",
				severity = "error",
				added = true,
			})
			findingsApi.add(fullDoc, {
				path = "README.md",
				rule = "file-rule",
				message = "Existing file notice.",
				severity = "info",
				added = false,
			})
			local outFile = `{base}/unit/out.findings.json`
			findingsApi.write(outFile, fullDoc)
			local diskDecoded = runtime.jsonDecode(runtime.readFile(outFile))

			local emptySchemaIssues: { string }?, emptySchemaErrs: { string } = nil, { "missing schema" }
			local fullSchemaIssues: { string }?, fullSchemaErrs: { string } = nil, { "missing schema" }
			if findingSchema and loaded and glossary then
				emptySchemaIssues, emptySchemaErrs = schema.checker.check(findingSchema, emptyDecoded, { root = "finding", glossary = glossary, schemas = loaded })
				fullSchemaIssues, fullSchemaErrs = schema.checker.check(findingSchema, diskDecoded, { root = "finding", glossary = glossary, schemas = loaded })
			end
			local emptyLuau, emptyLuauIssues = schema.validate.finding(emptyDecoded, "finding")
			local fullLuau, fullLuauIssues = schema.validate.finding(diskDecoded, "finding")

			local badDoc = {
				version = 1,
				check = "unqualified",
				findings = {
					{
						path = "src/a.luau",
						line = 0,
						rule = "BadRule",
						message = "",
						severity = "urgent",
						added = "true",
					},
				},
			}
			local badSchemaIssues: { string }?, badSchemaErrs: { string } = nil, { "missing schema" }
			if findingSchema and loaded and glossary then
				badSchemaIssues, badSchemaErrs = schema.checker.check(findingSchema, badDoc, { root = "finding", glossary = glossary, schemas = loaded })
			end
			local badLuau, badLuauIssues = schema.validate.finding(badDoc, "finding")

			report(
				glossary ~= nil
					and findingSchema ~= nil
					and findingSchema.version == "0.2.0"
					and findingSchema.layer == "socket"
					and contains(emptyEncoded, '"findings":[]')
					and #emptySchemaErrs == 0
					and emptySchemaIssues ~= nil
					and #emptySchemaIssues == 0
					and emptyLuau ~= nil
					and #emptyLuauIssues == 0
					and #fullSchemaErrs == 0
					and fullSchemaIssues ~= nil
					and #fullSchemaIssues == 0
					and fullLuau ~= nil
					and #fullLuauIssues == 0
					and #badSchemaErrs == 0
					and badSchemaIssues ~= nil
					and #badSchemaIssues > 0
					and badLuau == nil
					and #badLuauIssues > 0,
				"schemas/finding.json (v0.2.0) validates against glossary, agrees with schema.validate.finding, and @limen/findings writes valid JSON",
				`glossary={#glossaryIssues}; load={#loadIssues}; emptyLuau={#emptyLuauIssues}; fullLuau={#fullLuauIssues}; badLuau={#badLuauIssues}`
			)
		end

		-- 2. Seated fixture check writing a valid findings document (exit 0 and exit 1):
		--    {findings} sits in the run folder outside the worktree, and the document is
		--    kept beside the check's log as logs/<node>-<attempt>-<check>.findings.json.
		for _, case in { { label = "exit 0", exitCode = 0, expectOk = true }, { label = "exit 1", exitCode = 1, expectOk = false } } do
			local sf = fixtures.new(nil)
			installFindingsPack(sf.root)
			local recordPath = `{sf.base}/recorded-findings-path.txt`
			local targetPath = `{sf.root}/targets/example.json`
			local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
			targetData.seats = {
				["limen/findings-fixture"] = {
					version = "0.1.0",
					settings = {
						mode = "valid",
						exitCode = case.exitCode,
						recordPath = recordPath,
					},
				},
			}
			write(targetPath, targetData)

			local wfFile = commandsWorkflow(sf.base)
			local started = shared.start(sf, "interactive", wfFile, impl)
			local driven = shared.drive(started.dir, "good", impl)
			local cmdCheck = commandsCheckOf(driven)
			local details: any = if cmdCheck then cmdCheck.details else nil
			local seatedEntry = if details and typeof(details.seated) == "table" then details.seated[1] else nil
			local wt = driven.checkpoint.state.worktree
			local passedPath = if runtime.isFile(recordPath) then runtime.readFile(recordPath) else ""
			local expectedRel = "logs/commands-1-findings-check.findings.json"
			local keptFull = `{driven.dir}/{expectedRel}`
			local keptDoc = if runtime.isFile(keptFull) then runtime.jsonDecode(runtime.readFile(keptFull)) :: any else nil
			local keptValid: schema.FindingsDocument?, keptIssues: { string } = nil, { "missing file" }
			if keptDoc then
				keptValid, keptIssues = schema.validate.finding(keptDoc, "findings")
			end
			local inRunFolder = passedPath ~= "" and string.find(norm(passedPath), norm(driven.dir), 1, true) == 1
			local inWorktree = wt ~= nil and passedPath ~= "" and string.find(norm(passedPath), norm(wt.dir), 1, true) == 1
			local logBeside = seatedEntry ~= nil
				and typeof(seatedEntry.log) == "string"
				and schema.locate.parentDir(`{driven.dir}/{seatedEntry.log}`) == schema.locate.parentDir(keptFull)

			report(
				cmdCheck ~= nil
					and cmdCheck.ok == case.expectOk
					and seatedEntry ~= nil
					and seatedEntry.ok == case.expectOk
					and seatedEntry.findingsFile == expectedRel
					and inRunFolder
					and not inWorktree
					and logBeside
					and runtime.isFile(keptFull)
					and keptValid ~= nil
					and #keptIssues == 0
					and keptDoc.check == "findings-fixture/findings-check"
					and #keptDoc.findings == 1
					and keptDoc.findings[1].rule == "sample-rule"
					and keptDoc.findings[1].added == true,
				`seated fixture check ({case.label}) writing a valid findings document via {"{findings}"} keeps it beside its log as {expectedRel} outside the worktree`,
				`ok={tostring(cmdCheck and cmdCheck.ok)}; findingsFile={tostring(seatedEntry and seatedEntry.findingsFile)}; inRun={tostring(inRunFolder)}; inWt={tostring(inWorktree)}; issues={table.concat(keptIssues, "; ")}`
			)
			cleanupView(driven)
			workspace.remove(runtime, sf.base)
		end

		-- 3. Seated fixture check writing an invalid findings document (schema error
		--    or malformed JSON) fails the check with a line naming the problem and does
		--    not keep the invalid file beside the log.
		for _, case in {
			{ mode = "invalid-schema", expect1 = "findings.findings[1].line", expect2 = "findings.findings[1].severity" },
			{ mode = "invalid-json", expect1 = "invalid findings document", expect2 = "not valid JSON" },
		} do
			local sf = fixtures.new(nil)
			installFindingsPack(sf.root)
			local targetPath = `{sf.root}/targets/example.json`
			local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
			targetData.seats = {
				["limen/findings-fixture"] = {
					version = "0.1.0",
					settings = {
						mode = case.mode,
						exitCode = 0,
					},
				},
			}
			write(targetPath, targetData)

			local wfFile = commandsWorkflow(sf.base)
			local started = shared.start(sf, "interactive", wfFile, impl)
			local driven = shared.drive(started.dir, "good", impl)
			local implRec = visit(driven, "implement")
			local cmdCheck = commandsCheckOf(driven)
			local details: any = if cmdCheck then cmdCheck.details else nil
			local seatedEntry = if details and typeof(details.seated) == "table" then details.seated[1] else nil
			local implDetails: any = if implRec then implRec.details else nil
			local feedbackText = if implDetails and typeof(implDetails.feedback) == "table"
				then table.concat(implDetails.feedback, "\n")
				else ""
			local keptFull = `{driven.dir}/logs/commands-1-findings-check.findings.json`
			local seatedFindingsText = if seatedEntry and typeof(seatedEntry.findings) == "table"
				then table.concat(seatedEntry.findings, "\n")
				else ""

			report(
				visit(driven, "commit") == nil
					and cmdCheck ~= nil
					and not cmdCheck.ok
					and seatedEntry ~= nil
					and seatedEntry.ok == false
					and seatedEntry.findingsFile == nil
					and not runtime.isFile(keptFull)
					and contains(seatedFindingsText, case.expect1)
					and contains(seatedFindingsText, case.expect2)
					and contains(feedbackText, case.expect1),
				`seated fixture check writing an invalid findings document ({case.mode}) fails the check with a line naming the problem`,
				`summary={tostring(seatedEntry and seatedEntry.summary)}; findings={seatedFindingsText}`
			)
			cleanupView(driven)
			workspace.remove(runtime, sf.base)
		end

		-- 4. Seated fixture check naming {findings} that writes nothing is unaffected.
		do
			local sf = fixtures.new(nil)
			installFindingsPack(sf.root)
			local targetPath = `{sf.root}/targets/example.json`
			local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
			targetData.seats = {
				["limen/findings-fixture"] = {
					version = "0.1.0",
					settings = {
						mode = "none",
						exitCode = 0,
					},
				},
			}
			write(targetPath, targetData)

			local wfFile = commandsWorkflow(sf.base)
			local started = shared.start(sf, "interactive", wfFile, impl)
			local driven = shared.drive(started.dir, "good", impl)
			local cmdCheck = commandsCheckOf(driven)
			local details: any = if cmdCheck then cmdCheck.details else nil
			local seatedEntry = if details and typeof(details.seated) == "table" then details.seated[1] else nil
			local keptFull = `{driven.dir}/logs/commands-1-findings-check.findings.json`

			report(
				visit(driven, "commit") ~= nil
					and cmdCheck ~= nil
					and cmdCheck.ok
					and seatedEntry ~= nil
					and seatedEntry.ok == true
					and seatedEntry.summary == "fixture check passed"
					and seatedEntry.findingsFile == nil
					and not runtime.isFile(keptFull),
				"a seated fixture check naming {findings} that writes nothing passes unaffected with no findings file",
				if cmdCheck then cmdCheck.summary else "missing commands check"
			)
			cleanupView(driven)
			workspace.remove(runtime, sf.base)
		end
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "findings test completed without error", tostring(errRun))
	end
end
