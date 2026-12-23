--!strict
-- Cross-document keys, references (single and list, across specialization and
-- seated packs), relative Markdown body links (skipping fenced code blocks),
-- status plugs with `{pack}`, `{document}`, and `{index}` (including `@limen`
-- provisioning and target run history from a temporary limen home), written
-- `status` refusal under a status plug, failing-plug `unknown` fallback, and
-- `--format json` validation against `schemas/documents.json`.
--
-- Run from tests/run or tests/only documents.

local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/+$", ""))

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function write(path: string, value: unknown)
	local dir = string.match(path, "^(.*)/[^/]+$")
	if dir then
		workspace.makeDirs(runtime :: any, dir)
	end
	runtime.writeFile(path, if typeof(value) == "string" then value else runtime.jsonEncode(value) .. "\n")
end

local function runLimen(args: { string }, env: { [string]: string }?): runtime.RunResult
	local argv = { "run", `{ROOT}/limen.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	local mergedEnv: { [string]: string } = { LIMEN_PERSON = "" }
	if env then
		for k, v in env do
			mergedEnv[k] = v
		end
	end
	return runtime.run(runtime.executable, argv, { cwd = ROOT, env = mergedEnv })
end

local function linesOf(text: string): { string }
	local out: { string } = {}
	local normalized = string.gsub(text, "\r\n", "\n")
	for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
		if string.match(line, "%S") ~= nil then
			table.insert(out, line)
		end
	end
	return out
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local STATUS_PLUG_SCRIPT = table.concat({
	"--!strict",
	'local limen = require("@limen")',
	'local runtime = require("@limen/runtime")',
	"",
	"local docPath = runtime.args[1]",
	"local indexPath = runtime.args[2]",
	'local logFile = runtime.env("FIXTURE_PLUG_LOG")',
	"if logFile and logFile ~= '' then",
	"\truntime.appendFile(logFile, `{docPath}|{indexPath}\\n`)",
	"end",
	"local index = runtime.jsonDecode(runtime.readFile(indexPath)) :: { [string]: any }",
	"local current: { [string]: any }? = nil",
	"for _, entry in index.documents :: { any } do",
	"\tif entry.path == docPath then",
	"\t\tcurrent = entry",
	"\t\tbreak",
	"\tend",
	"end",
	"if not current then",
	'\truntime.print(runtime.jsonEncode({ status = "unknown", detail = "missing from index" }))',
	"\truntime.exit(0)",
	"end",
	"local key = current.key",
	"local runs = index.runs :: { any }",
	"for _, run in runs do",
	"\tlocal fm = run.brief",
	'\tif typeof(fm) == "table" and fm.report == key then',
	'\t\tif run.outcome == "accepted" then',
	'\t\t\truntime.print(runtime.jsonEncode({ status = "done", detail = `run {run.id} accepted ({run.integration.strategy}, closed {run.closed}) via api {limen.version}` }))',
	"\t\t\truntime.exit(0)",
	'\t\telseif run.outcome == "waiting" then',
	'\t\t\truntime.print(runtime.jsonEncode({ status = "waiting", detail = `run {run.id} waiting` }))',
	"\t\t\truntime.exit(0)",
	"\t\tend",
	"\tend",
	"end",
	"local refCount = 0",
	"for _, other in index.documents :: { any } do",
	'\tif typeof(other.references) == "table" then',
	"\t\tfor _, target in other.references do",
	"\t\t\tif target == docPath then",
	"\t\t\t\trefCount += 1",
	'\t\t\telseif typeof(target) == "table" then',
	"\t\t\t\tfor _, item in target do",
	"\t\t\t\t\tif item == docPath then",
	"\t\t\t\t\t\trefCount += 1",
	"\t\t\t\t\tend",
	"\t\t\t\tend",
	"\t\t\tend",
	"\t\tend",
	"\tend",
	"end",
	'local word = if refCount > 0 then "referenced" else "open"',
	'runtime.print(runtime.jsonEncode({ status = word, detail = `runs={#runs}, refs={refCount}` }))',
}, "\n") .. "\n"

local FAILING_PLUG_SCRIPT = table.concat({
	"--!strict",
	'local runtime = require("@limen/runtime")',
	'runtime.eprint("boom from failing plug")',
	"runtime.exit(2)",
}, "\n") .. "\n"

local GARBAGE_PLUG_SCRIPT = table.concat({
	"--!strict",
	'local runtime = require("@limen/runtime")',
	'runtime.print("not valid json at all")',
}, "\n") .. "\n"

local function validateDocumentsJson(
	raw: string,
	schemasLoaded: { [string]: { [string]: any } },
	glossary: { [string]: any }
): (schema.DocumentsOutput?, { string })
	local okDec, decoded = pcall(runtime.jsonDecode, raw)
	if not okDec then
		return nil, { `not valid JSON: {tostring(decoded)}` }
	end
	local docsSchema = schemasLoaded["documents.json"]
	if not docsSchema then
		return nil, { "schemas/documents.json not loaded" }
	end
	local schemaIssues, schemaErrs = schema.checker.check(docsSchema, decoded, {
		root = "documents",
		glossary = glossary,
		schemas = schemasLoaded,
	})
	if #schemaErrs > 0 then
		return nil, schemaErrs
	end
	if schemaIssues and #schemaIssues > 0 then
		return nil, schemaIssues
	end
	local validated, valIssues = schema.validate.documents(decoded)
	if not validated or #valIssues > 0 then
		return nil, valIssues
	end
	return validated, {}
end

local function writeFixtureRun(
	runsDir: string,
	runId: string,
	targetId: string,
	targetFile: string,
	checkout: string,
	briefId: string,
	briefPath: string,
	briefText: string,
	accepted: boolean
)
	local runDir = `{runsDir}/{runId}`
	write(`{runDir}/run.json`, {
		id = runId,
		workflow = {
			id = "sprint",
			version = "0.6.0",
			start = "brief",
			nodes = {
				{ id = "brief", kind = "deterministic", run = "brief" },
			},
		},
		name = "sprint@0.6.0",
		file = `{ROOT}/workflows/sprint.json`,
		root = ROOT,
		inputs = { brief = briefPath },
		policy = "chained",
		runtime = runtime.name,
		started = "2026-12-22T10:00:00Z",
		pins = {
			brief = briefId,
			target = targetId,
			targetFile = targetFile,
			closed = "2026-12-22",
			integrated = if accepted
				then {
					strategy = "fast-forward",
					branch = "main",
					from = "0000000000000000000000000000000000000001",
					to = "0000000000000000000000000000000000000002",
				}
				else nil,
		},
	})
	write(`{runDir}/state.json`, {
		status = if accepted then "finished" else "awaiting",
		next = if accepted then nil else "review",
		sequence = 1,
		visits = { brief = 1 },
		cost = 0,
		state = {
			worktree = {
				checkout = checkout,
				branch = `limen/{runId}`,
				base = "main",
				commit = "0000000000000000000000000000000000000001",
				dir = `{runsDir}/wt-{runId}`,
			},
			brief = {
				id = briefId,
				target = targetId,
				path = briefPath,
				text = briefText,
			},
		},
		handoffs = {},
		checked = {},
	})
	if accepted then
		write(
			`{runDir}/events.jsonl`,
			runtime.jsonEncode({
				at = "2026-12-22T10:15:30Z",
				run = runId,
				seq = 1,
				kind = "run.finished",
			}) .. "\n"
		)
	else
		write(`{runDir}/awaiting.json`, {
			node = "review",
			question = "Accept?",
			options = { "accept", "stop" },
		})
	end
end

return function(report: Report)
	local base = scratch("documents")
	local glossary = schema.load.glossary(`{ROOT}/schemas`) :: { [string]: any }
	local schemasLoaded = schema.load.schemas(`{ROOT}/schemas`) :: { [string]: { [string]: any } }

	local okRun, errRun = pcall(function()
		local targetDir = `{base}/sample-target`
		local packDir = `{targetDir}/.limen/packs/fixture`
		local emptyLimenHome = `{base}/limen-home-empty`
		workspace.makeDirs(runtime :: any, emptyLimenHome)

		-- Primary local pack defining report, specialized incident-report,
		-- incident (referencing report), and failing/invalid status plug kinds.
		write(`{packDir}/pack.json`, {
			id = "fixture",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				report = "kinds/report.json",
				["incident-report"] = "kinds/incident-report.json",
				incident = "kinds/incident.json",
				["broken-plug"] = "kinds/broken-plug.json",
				["garbage-plug"] = "kinds/garbage-plug.json",
			},
		})
		write(`{packDir}/status.luau`, STATUS_PLUG_SCRIPT)
		write(`{packDir}/fail-status.luau`, FAILING_PLUG_SCRIPT)
		write(`{packDir}/garbage-status.luau`, GARBAGE_PLUG_SCRIPT)
		write(`{packDir}/kinds/report.json`, {
			version = "1.0.0",
			key = "number",
			status = { runtime.executable, "run", "{pack}/status.luau", "{document}", "{index}" },
			schema = {
				type = "object",
				required = { "number", "title" },
				additionalProperties = false,
				properties = {
					number = { type = "integer", minimum = 1 },
					title = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})
		write(`{packDir}/kinds/incident-report.json`, {
			version = "1.0.0",
			extends = "fixture/report@1.0.0",
			schema = {
				type = "object",
				required = { "number", "title", "severity" },
				additionalProperties = false,
				properties = {
					number = { type = "integer", minimum = 1 },
					title = { type = "string", minLength = 1 },
					severity = { type = "string", enum = { "low", "high" } },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
				{ heading = "Impact", required = true },
			},
		})
		write(`{packDir}/kinds/incident.json`, {
			version = "1.0.0",
			key = "code",
			references = {
				report = { kind = "fixture/report" },
				related = { kind = "fixture/report", many = true },
			},
			schema = {
				type = "object",
				required = { "code", "report" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					report = { type = "integer", minimum = 1 },
					related = { type = "array", items = { type = "integer", minimum = 1 } },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})
		write(`{packDir}/kinds/broken-plug.json`, {
			version = "1.0.0",
			status = { runtime.executable, "run", "{pack}/fail-status.luau", "{document}", "{index}" },
			schema = {
				type = "object",
				required = { "title" },
				additionalProperties = false,
				properties = {
					title = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})
		write(`{packDir}/kinds/garbage-plug.json`, {
			version = "1.0.0",
			status = { runtime.executable, "run", "{pack}/garbage-status.luau", "{document}", "{index}" },
			schema = {
				type = "object",
				required = { "title" },
				additionalProperties = false,
				properties = {
					title = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})

		-- Installed seated pack under `.limen/local/packs/ext-seat` referencing
		-- `fixture/report` across packs and using `@limen/runtime` in its own
		-- status plug to verify `.limen/local/api/` provisioning.
		local seatInstalled = `{targetDir}/.limen/local/packs/ext-seat`
		write(`{seatInstalled}/pack.json`, {
			id = "ext-seat",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				review = "kinds/review.json",
			},
		})
		write(`{seatInstalled}/status.luau`, STATUS_PLUG_SCRIPT)
		write(`{seatInstalled}/kinds/review.json`, {
			version = "1.0.0",
			key = "id",
			references = {
				targetReport = { kind = "fixture/report" },
			},
			status = { runtime.executable, "run", "{pack}/status.luau", "{document}", "{index}" },
			schema = {
				type = "object",
				required = { "id", "targetReport" },
				additionalProperties = false,
				properties = {
					id = { type = "string", minLength = 1 },
					targetReport = { type = "integer", minimum = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})
		local seatSource = schema.install.normalizeSource(`{base}/ext-seat-src`)
		write(`{targetDir}/.limen/limen.lock`, {
			version = 1,
			packs = {
				["ext-seat"] = {
					id = "ext-seat",
					version = "0.1.0",
					source = seatSource,
					commit = "0123456789abcdef0123456789abcdef01234567",
					sha256 = schema.install.hashTree(seatInstalled),
				},
			},
		})
		local targetFile = `{targetDir}/.limen/limen.json`
		write(targetFile, {
			id = "sample-target",
			pack = "./packs/fixture",
			sources = { ["ext-seat"] = seatSource },
			seats = { ["ext-seat"] = { version = "0.1.0", settings = {} } },
			planning = { root = "docs-root" },
		})

		-- Valid document set:
		--   reports/r1.md            (fixture/report, number=1)
		--   reports/r2-incident.md   (fixture/incident-report specializing fixture/report, number=2)
		--   incidents/i1.md          (fixture/incident referencing r2-incident via base kind + body link + fenced non-link)
		--   reviews/rev1.md          (ext-seat/review referencing fixture/report #2 across packs)
		write(
			`{targetDir}/docs-root/reports/r1.md`,
			"---\nkind: fixture/report\nversion: 1.0.0\nnumber: 1\ntitle: First Report\n---\n\n## Summary\n\nBaseline report.\n"
		)
		write(
			`{targetDir}/docs-root/reports/r2-incident.md`,
			"---\nkind: fixture/incident-report\nversion: 1.0.0\nnumber: 2\ntitle: Specialized Report\nseverity: high\n---\n\n## Summary\n\nSpecialized report.\n\n## Impact\n\nMinor.\n"
		)
		write(
			`{targetDir}/docs-root/incidents/i1.md`,
			table.concat({
				"---",
				"kind: fixture/incident",
				"version: 1.0.0",
				"code: inc-1",
				"title: Incident One",
				"report: 2",
				"related: [1, 2]",
				"---",
				"",
				"## Summary",
				"",
				"See [the report](../reports/r1.md#summary) and [external](https://example.invalid/doc).",
				"Inline code `[not a link](../reports/does-not-exist.md)` is ignored.",
				"",
				"```markdown",
				"[fenced backtick](../reports/missing-in-fence.md)",
				"```",
				"",
				"~~~markdown",
				"[fenced tilde](../reports/missing-in-tilde.md)",
				"~~~",
			}, "\n") .. "\n"
		)
		write(
			`{targetDir}/docs-root/reviews/rev1.md`,
			"---\nkind: ext-seat/review\nversion: 1.0.0\nid: rev-1\ntargetReport: 2\n---\n\n## Summary\n\nCross-pack reference to specialized report.\n"
		)

		-- 1. Clean set passes check: reference to base kind accepts specialized
		--    document (both within the same pack and across seated packs), and
		--    links inside fenced code blocks / inline code are ignored.
		local cleanCheck = runLimen({ "docs", "check", targetDir }, { LIMEN_HOME = emptyLimenHome })
		report(
			cleanCheck.ok and contains(cleanCheck.stdout, "4 document(s) checked"),
			"reference to base kind accepts specialized document across packs and fenced links are ignored",
			cleanCheck.stdout .. cleanCheck.stderr
		)

		-- 2. Status plug runs once per document per command with a single shared
		--    index, provisions `.limen/local/api/` for installed packs, and shows
		--    derived status in list, show, and JSON (validating against schemas/documents.json).
		local plugLog = `{base}/plug-calls.log`
		local listNoRuns = runLimen(
			{ "docs", "list", targetDir },
			{ LIMEN_HOME = emptyLimenHome, FIXTURE_PLUG_LOG = plugLog }
		)
		local plugCalls = if runtime.isFile(plugLog) then linesOf(runtime.readFile(plugLog)) else {}
		local indexPathsSeen: { [string]: boolean } = {}
		local uniqueIndexCount = 0
		for _, line in plugCalls do
			local idxFile = string.match(line, "|(.+)$")
			if idxFile and not indexPathsSeen[idxFile] then
				indexPathsSeen[idxFile] = true
				uniqueIndexCount += 1
			end
		end
		report(
			listNoRuns.ok
				and #plugCalls == 3
				and uniqueIndexCount == 1
				and contains(listNoRuns.stdout, "reports/r1.md\tfixture/report\t1.0.0\treferenced\tFirst Report")
				and contains(listNoRuns.stdout, "reports/r2-incident.md\tfixture/incident-report\t1.0.0\treferenced\tSpecialized Report")
				and contains(listNoRuns.stdout, "reviews/rev1.md\text-seat/review\t1.0.0\topen")
				and runtime.isFile(`{targetDir}/.limen/local/api/init.luau`)
				and runtime.isFile(`{targetDir}/.limen/local/.luaurc`),
			"status plug runs once per document with one shared index, provisions .limen/local/api/, and list shows derived status",
			`calls={#plugCalls}; uniqueIndex={uniqueIndexCount}; out={listNoRuns.stdout}`
		)

		-- 3. Fixture run in a temporary limen home feeds `{index}` so status plug
		--    derives status from run data (accepted & waiting) across list, show, and JSON.
		local limenHomeWithRuns = `{base}/limen-home-runs`
		local runsDir = `{limenHomeWithRuns}/runs`
		writeFixtureRun(
			runsDir,
			"20261222T100000Z-aaaa11",
			"sample-target",
			targetFile,
			targetDir,
			"close-report-1",
			`{targetDir}/docs-root/briefs/active/close-report-1.md`,
			"---\nid: close-report-1\ntarget: sample-target\nreport: 1\n---\n\n# Close report 1\n",
			true
		)
		writeFixtureRun(
			runsDir,
			"20261222T110000Z-bbbb22",
			"sample-target",
			targetFile,
			targetDir,
			"work-report-2",
			`{targetDir}/docs-root/briefs/active/work-report-2.md`,
			"---\nid: work-report-2\ntarget: sample-target\nreport: 2\n---\n\n# Work report 2\n",
			false
		)

		local listRuns = runLimen({ "docs", "list", targetDir }, { LIMEN_HOME = limenHomeWithRuns })
		local showRun = runLimen({ "docs", "show", targetDir, "reports/r1.md" }, { LIMEN_HOME = limenHomeWithRuns })
		local listJson = runLimen({ "docs", "list", targetDir, "--format", "json" }, { LIMEN_HOME = limenHomeWithRuns })
		local showJson = runLimen({ "docs", "show", targetDir, "incidents/i1.md", "--format", "json" }, { LIMEN_HOME = limenHomeWithRuns })
		local checkJson = runLimen({ "docs", "check", targetDir, "--format", "json" }, { LIMEN_HOME = limenHomeWithRuns })

		local listDoc, listErrs = validateDocumentsJson(listJson.stdout, schemasLoaded, glossary)
		local showDoc, showErrs = validateDocumentsJson(showJson.stdout, schemasLoaded, glossary)
		local checkDoc, checkErrs = validateDocumentsJson(checkJson.stdout, schemasLoaded, glossary)

		local r1Json: schema.DocumentRecord? = nil
		local r2Json: schema.DocumentRecord? = nil
		local i1Json: schema.DocumentRecord? = nil
		for _, d in if listDoc then listDoc.documents else {} do
			if d.path == "reports/r1.md" then
				r1Json = d
			elseif d.path == "reports/r2-incident.md" then
				r2Json = d
			elseif d.path == "incidents/i1.md" then
				i1Json = d
			end
		end
		report(
			listRuns.ok
				and contains(listRuns.stdout, "reports/r1.md\tfixture/report\t1.0.0\tdone\tFirst Report")
				and contains(listRuns.stdout, "reports/r2-incident.md\tfixture/incident-report\t1.0.0\twaiting\tSpecialized Report")
				and showRun.ok
				and contains(showRun.stdout, "key: 1")
				and contains(showRun.stdout, "status: done (run 20261222T100000Z-aaaa11 accepted (fast-forward, closed 2026-12-22T10:15:30Z)")
				and listJson.ok
				and listDoc ~= nil
				and #listErrs == 0
				and showJson.ok
				and showDoc ~= nil
				and #showErrs == 0
				and #showDoc.documents == 1
				and checkJson.ok
				and checkDoc ~= nil
				and #checkErrs == 0
				and checkDoc.problems ~= nil
				and #checkDoc.problems == 0
				and r1Json ~= nil
				and r1Json.key == 1
				and r1Json.status ~= nil
				and r1Json.status.status == "done"
				and r2Json ~= nil
				and r2Json.key == 2
				and r2Json.status ~= nil
				and r2Json.status.status == "waiting"
				and i1Json ~= nil
				and i1Json.key == "inc-1"
				and i1Json.references.report == "reports/r2-incident.md"
				and typeof(i1Json.references.related) == "table"
				and #(i1Json.references.related :: { string }) == 2,
			"fixture runs in temporary limen home feed status plug in list, show, and JSON validated against schemas/documents.json",
			`listErrs={joined(listErrs)}; showErrs={joined(showErrs)}; checkErrs={joined(checkErrs)}; show={showRun.stdout}`
		)

		-- 4. Renaming and renumbering a referenced document breaks its references,
		--    and fixing them passes `limen docs check` again.
		local r1Original = runtime.readFile(`{targetDir}/docs-root/reports/r1.md`)
		runtime.removeFile(`{targetDir}/docs-root/reports/r1.md`)
		write(
			`{targetDir}/docs-root/reports/r10.md`,
			"---\nkind: fixture/report\nversion: 1.0.0\nnumber: 10\ntitle: Renumbered Report\n---\n\n## Summary\n\nMoved and renumbered.\n"
		)
		local brokenAfterRename = runLimen({ "docs", "check", targetDir }, { LIMEN_HOME = emptyLimenHome })
		local renameLines = linesOf(brokenAfterRename.stdout)
		local sawBrokenRef, sawBrokenLink = false, false
		for _, line in renameLines do
			if contains(line, "incidents/i1.md") and contains(line, "unresolved reference 1") then
				sawBrokenRef = true
			end
			if contains(line, "incidents/i1.md") and contains(line, "broken link") and contains(line, "../reports/r1.md") then
				sawBrokenLink = true
			end
		end
		report(
			brokenAfterRename.code == 1 and sawBrokenRef and sawBrokenLink,
			"renaming and renumbering a referenced document breaks both key references and body links naming the referencing doc",
			`code={brokenAfterRename.code}; out={table.concat(renameLines, " | ")}`
		)

		-- Fix both the reference and body link -> passes again.
		local i1Original = runtime.readFile(`{targetDir}/docs-root/incidents/i1.md`)
		local i1Fixed = string.gsub(i1Original, "related: %[1, 2%]", "related: [10, 2]", 1)
		i1Fixed = string.gsub(i1Fixed, "%.%./reports/r1%.md", "../reports/r10.md", 1) :: string
		write(`{targetDir}/docs-root/incidents/i1.md`, i1Fixed)
		local fixedCheck = runLimen({ "docs", "check", targetDir }, { LIMEN_HOME = emptyLimenHome })
		report(
			fixedCheck.ok,
			"fixing the reference and body link after renaming and renumbering passes limen docs check",
			fixedCheck.stdout .. fixedCheck.stderr
		)

		-- Restore r1.md and i1.md for subsequent isolated failure tests.
		runtime.removeFile(`{targetDir}/docs-root/reports/r10.md`)
		write(`{targetDir}/docs-root/reports/r1.md`, r1Original)
		write(`{targetDir}/docs-root/incidents/i1.md`, i1Original)

		-- 5. Missing key reference, duplicate key (across base & specialized kind),
		--    broken body link, and written `status` under a status plug each fail
		--    `limen docs check` naming the document (and naming the plug for status).
		write(
			`{targetDir}/docs-root/incidents/missing-ref.md`,
			"---\nkind: fixture/incident\nversion: 1.0.0\ncode: inc-missing\nreport: 999\n---\n\n## Summary\n\nPoints to missing key.\n"
		)
		write(
			`{targetDir}/docs-root/reports/dup-key.md`,
			"---\nkind: fixture/report\nversion: 1.0.0\nnumber: 2\ntitle: Duplicate Key With Specialized\n---\n\n## Summary\n\nCollides with r2-incident.\n"
		)
		write(
			`{targetDir}/docs-root/incidents/bad-link.md`,
			"---\nkind: fixture/incident\nversion: 1.0.0\ncode: inc-bad-link\nreport: 1\n---\n\n## Summary\n\nBroken [target](../reports/ghost.md).\n"
		)
		write(
			`{targetDir}/docs-root/reports/written-status.md`,
			"---\nkind: fixture/report\nversion: 1.0.0\nnumber: 50\ntitle: Hand Written Status\nstatus: done\n---\n\n## Summary\n\nMust be refused.\n"
		)

		local failCheck = runLimen({ "docs", "check", targetDir }, { LIMEN_HOME = emptyLimenHome })
		local failCheckJson = runLimen({ "docs", "check", targetDir, "--format", "json" }, { LIMEN_HOME = emptyLimenHome })
		local failDoc, failJsonErrs = validateDocumentsJson(failCheckJson.stdout, schemasLoaded, glossary)
		local failLines = linesOf(failCheck.stdout)
		local hasMissingRef, hasDupKey, hasBadLink, hasWrittenStatus = false, false, false, false
		for _, line in failLines do
			if contains(line, "incidents/missing-ref.md") and contains(line, "unresolved reference 999") then
				hasMissingRef = true
			end
			if contains(line, "reports/dup-key.md") and contains(line, "duplicate key 2") and contains(line, "reports/r2-incident.md") then
				hasDupKey = true
			end
			if contains(line, "incidents/bad-link.md") and contains(line, "broken link") and contains(line, "reports/ghost.md") then
				hasBadLink = true
			end
			if contains(line, "reports/written-status.md") and contains(line, "frontmatter.status") and contains(line, "status.luau") then
				hasWrittenStatus = true
			end
		end
		report(
			failCheck.code == 1
				and hasMissingRef
				and hasDupKey
				and hasBadLink
				and hasWrittenStatus
				and failCheckJson.code == 1
				and failDoc ~= nil
				and #failJsonErrs == 0
				and failDoc.problems ~= nil
				and #failDoc.problems >= 4,
			"missing reference, duplicate key across specialization, broken link, and written status under plug each fail check and emit valid JSON",
			`code={failCheck.code}; jsonErrs={joined(failJsonErrs)}; lines={table.concat(failLines, " | ")}`
		)

		runtime.removeFile(`{targetDir}/docs-root/incidents/missing-ref.md`)
		runtime.removeFile(`{targetDir}/docs-root/reports/dup-key.md`)
		runtime.removeFile(`{targetDir}/docs-root/incidents/bad-link.md`)
		runtime.removeFile(`{targetDir}/docs-root/reports/written-status.md`)

		-- 6. Failing status plug and invalid-output status plug give `unknown`
		--    with the reason and never fail list, show, or check.
		write(
			`{targetDir}/docs-root/plugs/fail-doc.md`,
			"---\nkind: fixture/broken-plug\nversion: 1.0.0\ntitle: Failing Plug Doc\n---\n\n## Summary\n\nText.\n"
		)
		write(
			`{targetDir}/docs-root/plugs/garbage-doc.md`,
			"---\nkind: fixture/garbage-plug\nversion: 1.0.0\ntitle: Garbage Plug Doc\n---\n\n## Summary\n\nText.\n"
		)
		local listFailPlug = runLimen({ "docs", "list", targetDir }, { LIMEN_HOME = emptyLimenHome })
		local showFailPlug = runLimen({ "docs", "show", targetDir, "plugs/fail-doc.md" }, { LIMEN_HOME = emptyLimenHome })
		local listFailJson = runLimen({ "docs", "list", targetDir, "--format", "json" }, { LIMEN_HOME = emptyLimenHome })
		local checkWithFailPlug = runLimen({ "docs", "check", targetDir, "--format", "json" }, { LIMEN_HOME = emptyLimenHome })
		local failPlugDoc, failPlugErrs = validateDocumentsJson(listFailJson.stdout, schemasLoaded, glossary)
		local failEntry: schema.DocumentRecord? = nil
		local garbageEntry: schema.DocumentRecord? = nil
		for _, d in if failPlugDoc then failPlugDoc.documents else {} do
			if d.path == "plugs/fail-doc.md" then
				failEntry = d
			elseif d.path == "plugs/garbage-doc.md" then
				garbageEntry = d
			end
		end
		report(
			listFailPlug.ok
				and contains(listFailPlug.stdout, "plugs/fail-doc.md\tfixture/broken-plug\t1.0.0\tunknown\tFailing Plug Doc")
				and contains(listFailPlug.stdout, "plugs/garbage-doc.md\tfixture/garbage-plug\t1.0.0\tunknown\tGarbage Plug Doc")
				and showFailPlug.ok
				and contains(showFailPlug.stdout, "status: unknown (status plug exited 2")
				and listFailJson.ok
				and checkWithFailPlug.ok
				and failPlugDoc ~= nil
				and #failPlugErrs == 0
				and failEntry ~= nil
				and failEntry.status ~= nil
				and failEntry.status.status == "unknown"
				and contains(failEntry.status.detail or "", "exited 2")
				and garbageEntry ~= nil
				and garbageEntry.status ~= nil
				and garbageEntry.status.status == "unknown"
				and contains(garbageEntry.status.detail or "", "not valid JSON"),
			"a failing or non-JSON status plug gives status unknown with the reason and never fails list, show, or check",
			`list={listFailPlug.code}; show={showFailPlug.stdout}; jsonErrs={joined(failPlugErrs)}`
		)

		-- 7. Specialization refuses changing a base kind's key or reference cardinality.
		do
			local badKeyPack = `{base}/bad-key-spec`
			write(`{badKeyPack}/pack.json`, {
				id = "fixture",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = { base = "kinds/base.json", child = "kinds/child.json" },
			})
			write(`{badKeyPack}/kinds/base.json`, {
				version = "1.0.0",
				key = "number",
				references = { parent = { kind = "fixture/base", many = false } },
				schema = { type = "object", properties = { number = { type = "integer" }, parent = { type = "integer" } } },
				sections = runtime.jsonArray({}),
			})
			write(`{badKeyPack}/kinds/child.json`, {
				version = "1.0.0",
				extends = "fixture/base@1.0.0",
				key = "other",
				references = { parent = { kind = "fixture/base", many = true } },
				schema = { type = "object", properties = { number = { type = "integer" }, parent = { type = "integer" } } },
				sections = runtime.jsonArray({}),
			})
			local loadedBad, badIssues = schema.load.pack(badKeyPack, { person = false })
			local badText = joined(badIssues)
			report(
				loadedBad == nil
					and contains(badText, 'kind.key: changes key field "number" to "other"')
					and contains(badText, "kind.references.parent.many: changes reference cardinality"),
				"specialization refuses changing a base kind's key field or reference cardinality",
				badText
			)
		end
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "documents suite completed without error", tostring(errRun))
	end
end
