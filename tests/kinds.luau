--!strict
-- Document kinds declared by packs, specialization, layer merging, `limen docs`
-- commands (`list`, `show`, `check`), bare-id disambiguation, fenced code
-- block headings, and `limen catalog` listing of kinds.
--
-- Run from tests/run or tests/only kinds.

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

local function reportKindDef(): { [string]: any }
	return {
		version = "1.0.0",
		description = "A neutral report document.",
		schema = {
			type = "object",
			required = { "title", "status", "priority" },
			additionalProperties = false,
			properties = {
				title = { type = "string", minLength = 1 },
				status = { type = "string", enum = { "draft", "open", "closed" } },
				priority = { type = "integer", minimum = 1, maximum = 5 },
				tags = { type = "array", items = { type = "string" } },
			},
		},
		sections = {
			{ heading = "Summary", required = true },
			{ heading = "Details", required = false },
			{ heading = "Follow-up", required = true },
		},
		template = "templates/report.md",
		guide = "guides/report.md",
	}
end

local function incidentKindDef(): { [string]: any }
	return {
		version = "1.0.0",
		extends = "fixture/report@1.0.0",
		description = "A specialized report for incidents.",
		schema = {
			type = "object",
			required = { "title", "status", "priority", "severity" },
			additionalProperties = false,
			properties = {
				title = { type = "string", minLength = 1 },
				status = { type = "string", enum = { "open", "closed" } },
				priority = { type = "integer", minimum = 1, maximum = 3 },
				tags = { type = "array", items = { type = "string" } },
				severity = { type = "string", enum = { "low", "medium", "high" } },
			},
		},
		sections = {
			{ heading = "Summary", required = true },
			{ heading = "Impact", required = true },
			{ heading = "Details", required = false },
			{ heading = "Follow-up", required = true },
		},
	}
end

return function(report: Report)
	local base = scratch("kinds")

	-- 1. Fixture pack with base kind (`fixture/report`) and specialized kind
	--    (`fixture/incident-report`) plus a temporary target with planning docs.
	local targetDir = `{base}/sample-project`
	local packDir = `{targetDir}/.limen/packs/fixture`
	write(`{packDir}/pack.json`, {
		id = "fixture",
		version = "0.1.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		kinds = {
			report = "kinds/report.json",
			["incident-report"] = "kinds/incident-report.json",
		},
	})
	write(`{packDir}/kinds/report.json`, reportKindDef())
	write(`{packDir}/kinds/incident-report.json`, incidentKindDef())
	write(`{packDir}/templates/report.md`, "---\nkind: fixture/report\nversion: 1.0.0\n---\n\n## Summary\n\n## Follow-up\n")
	write(`{packDir}/guides/report.md`, "# Writing reports\n")

	local targetFile = `{targetDir}/.limen/limen.json`
	write(targetFile, {
		id = "sample-project",
		pack = "./packs/fixture",
		planning = { root = "planning" },
	})

	-- Valid documents + a plain planning file with no `kind` (must be ignored).
	write(
		`{targetDir}/planning/reports/weekly.md`,
		table.concat({
			"---",
			"kind: fixture/report",
			"version: 1.0.0",
			"title: Weekly Status",
			"status: open",
			"priority: 2",
			"tags:",
			"  - ops",
			"  - weekly",
			"---",
			"",
			"# Weekly Status",
			"",
			"## Summary",
			"",
			"All systems normal.",
			"",
			"```markdown",
			"## Follow-up",
			"```",
			"",
			"## Details",
			"",
			"Metrics stayed flat.",
			"",
			"## Follow-up",
			"",
			"None.",
		}, "\n") .. "\n"
	)
	write(
		`{targetDir}/planning/incidents/outage.md`,
		table.concat({
			"---",
			"kind: fixture/incident-report",
			"version: 1.0.0",
			"title: Cache Timeout",
			"status: closed",
			"priority: 1",
			"severity: high",
			"---",
			"",
			"## Summary",
			"",
			"Brief timeout in cache tier.",
			"",
			"## Impact",
			"",
			"Two minutes of elevated latency.",
			"",
			"## Follow-up",
			"",
			"Tune pool size.",
		}, "\n") .. "\n"
	)
	write(
		`{targetDir}/planning/notes/untyped.md`,
		"---\nanchors:\n  - src/app.luau\n---\n\nThis legacy planning file has no kind and must be ignored.\n"
	)
	write(
		`{targetDir}/planning/readme.md`,
		"# Scratchpad\n\nNo front matter at all.\n"
	)

	-- Pack validates cleanly via `limen validate`.
	local valPack = runLimen({ "validate", packDir })
	report(valPack.ok, "fixture pack with base and specialized kinds passes limen validate", valPack.stdout .. valPack.stderr)

	-- `limen docs list` lists both documents with kind, version, and title, ignoring files without `kind`.
	local listAll = runLimen({ "docs", "list", targetDir })
	local listLines = linesOf(listAll.stdout)
	report(
		listAll.ok
			and #listLines == 2
			and contains(listAll.stdout, "reports/weekly.md")
			and contains(listAll.stdout, "fixture/report")
			and contains(listAll.stdout, "1.0.0")
			and contains(listAll.stdout, "Weekly Status")
			and contains(listAll.stdout, "incidents/outage.md")
			and contains(listAll.stdout, "fixture/incident-report")
			and contains(listAll.stdout, "Cache Timeout")
			and not contains(listAll.stdout, "untyped.md")
			and not contains(listAll.stdout, "readme.md"),
		"limen docs list shows documents with kind, version, and title and ignores files without kind",
		listAll.stdout .. listAll.stderr
	)

	-- Specialized document is also a document of the base kind; bare kind id resolves when unique.
	local listBaseQualified = runLimen({ "docs", "list", targetDir, "--kind", "fixture/report" })
	local listBaseBare = runLimen({ "docs", "list", targetDir, "--kind", "report" })
	local listSubBare = runLimen({ "docs", "list", targetDir, "--kind", "incident-report" })
	report(
		listBaseQualified.ok
			and #linesOf(listBaseQualified.stdout) == 2
			and listBaseBare.ok
			and listBaseBare.stdout == listBaseQualified.stdout
			and listSubBare.ok
			and #linesOf(listSubBare.stdout) == 1
			and contains(listSubBare.stdout, "incidents/outage.md"),
		"filtering by base kind includes specialized documents and bare kind ids resolve when unique",
		`base={listBaseBare.stdout}; sub={listSubBare.stdout}`
	)

	-- `limen docs show` prints kind, fields, and sections.
	local showRes = runLimen({ "docs", "show", targetDir, "reports/weekly.md" })
	report(
		showRes.ok
			and contains(showRes.stdout, "kind: fixture/report")
			and contains(showRes.stdout, "version: 1.0.0")
			and contains(showRes.stdout, "title: Weekly Status")
			and contains(showRes.stdout, "priority: 2")
			and contains(showRes.stdout, "Summary")
			and contains(showRes.stdout, "Details")
			and contains(showRes.stdout, "Follow-up"),
		"limen docs show prints a document's kind, fields, and sections",
		showRes.stdout .. showRes.stderr
	)

	-- `limen docs check` passes on valid documents (and ignores files without `kind`).
	local checkOk = runLimen({ "docs", "check", targetDir })
	report(checkOk.ok, "limen docs check passes on valid documents while ignoring files without kind", checkOk.stdout .. checkOk.stderr)

	-- 2. Invalid documents: missing required field, wrong field type, missing
	--    required section (including heading only inside a fenced code block),
	--    and out-of-order section fail with one line per problem naming doc & issue.
	write(
		`{targetDir}/planning/reports/missing-field.md`,
		"---\nkind: fixture/report\nversion: 1.0.0\ntitle: Missing Priority\nstatus: open\n---\n\n## Summary\n\nText.\n\n## Follow-up\n\nText.\n"
	)
	write(
		`{targetDir}/planning/reports/wrong-type.md`,
		"---\nkind: fixture/report\nversion: 1.0.0\ntitle: Bad Type\nstatus: open\npriority: high\n---\n\n## Summary\n\nText.\n\n## Follow-up\n\nText.\n"
	)
	write(
		`{targetDir}/planning/reports/missing-section.md`,
		"---\nkind: fixture/report\nversion: 1.0.0\ntitle: Fenced Only\nstatus: open\npriority: 2\n---\n\n## Summary\n\nText.\n\n```md\n## Follow-up\n```\n\n~~~md\n## Follow-up\n~~~\n"
	)
	write(
		`{targetDir}/planning/reports/bad-order.md`,
		"---\nkind: fixture/report\nversion: 1.0.0\ntitle: Out Of Order\nstatus: open\npriority: 2\n---\n\n## Follow-up\n\nFirst.\n\n## Summary\n\nSecond.\n"
	)

	local checkFail = runLimen({ "docs", "check", targetDir })
	local failLines = linesOf(checkFail.stdout)
	local hasMissingField, hasWrongType, hasMissingSec, hasBadOrder = false, false, false, false
	for _, line in failLines do
		if contains(line, "reports/missing-field.md") and contains(line, "priority") and contains(line, "required") then
			hasMissingField = true
		end
		if contains(line, "reports/wrong-type.md") and contains(line, "priority") and contains(line, "integer") then
			hasWrongType = true
		end
		if contains(line, "reports/missing-section.md") and contains(line, "Follow-up") then
			hasMissingSec = true
		end
		if contains(line, "reports/bad-order.md") and contains(line, "out of order") then
			hasBadOrder = true
		end
	end
	report(
		checkFail.code == 1
			and #failLines == 4
			and hasMissingField
			and hasWrongType
			and hasMissingSec
			and hasBadOrder,
		"limen docs check exits 1 with one line per problem for missing field, wrong type, fenced-only missing section, and section order",
		`code={checkFail.code}; lines={#failLines}; out={table.concat(failLines, " | ")}`
	)

	-- 3. Specialization errors are refused at pack load time (and fail `limen validate`).
	do
		local function testBadSpec(name: string, mutate: ({ [string]: any }) -> (), expectedNeedle: string)
			local pDir = `{base}/spec-{name}`
			write(`{pDir}/pack.json`, {
				id = "fixture",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = {
					report = "kinds/report.json",
					child = "kinds/child.json",
				},
			})
			write(`{pDir}/templates/report.md`, "# Report\n")
			write(`{pDir}/guides/report.md`, "# Guide\n")
			write(`{pDir}/kinds/report.json`, reportKindDef())
			local child = incidentKindDef()
			mutate(child)
			write(`{pDir}/kinds/child.json`, child)
			local loaded, issues = schema.load.pack(pDir, { person = false })
			local ok = loaded == nil and contains(joined(issues), expectedNeedle)
			report(ok, `specialization refused at load: {name}`, joined(issues))
		end

		testBadSpec("removes-field", function(child)
			child.schema.properties.tags = nil
		end, 'removes field "tags"')

		testBadSpec("removes-required-field", function(child)
			child.schema.required = { "title", "status" }
		end, 'removes required field "priority"')

		testBadSpec("widens-type-integer-to-number", function(child)
			child.schema.properties.priority = { type = "number", minimum = 1, maximum = 5 }
		end, "widens type")

		testBadSpec("widens-type-union", function(child)
			child.schema.properties.title = { type = { "string", "number" }, minLength = 1 }
		end, "widens type")

		testBadSpec("widens-enum", function(child)
			child.schema.properties.status = { type = "string", enum = { "draft", "open", "closed", "archived" } }
		end, "widens")

		testBadSpec("removes-section", function(child)
			child.sections = {
				{ heading = "Summary", required = true },
				{ heading = "Follow-up", required = true },
			}
		end, 'removes section "Details"')

		testBadSpec("relaxes-required-section", function(child)
			child.sections[1].required = false
		end, 'makes required section "Summary" optional')

		testBadSpec("reorders-sections", function(child)
			child.sections = {
				{ heading = "Follow-up", required = true },
				{ heading = "Summary", required = true },
				{ heading = "Details", required = false },
			}
		end, "reorders section")
	end

	-- Broken kind schema fails `limen validate` at load time, not lazily on check.
	do
		local brokenDir = `{base}/broken-kind-pack`
		write(`{brokenDir}/pack.json`, {
			id = "broken",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { bad = "kinds/bad.json" },
		})
		write(`{brokenDir}/kinds/bad.json`, {
			version = "1.0.0",
			schema = { type = "object", properties = { link = { type = "string", format = "uri" } } },
			sections = runtime.jsonArray({}),
		})
		local valBroken = runLimen({ "validate", brokenDir })
		report(
			valBroken.code == 1 and contains(valBroken.stdout, 'unsupported keyword "format"'),
			"a broken kind schema fails limen validate at pack load time",
			valBroken.stdout .. valBroken.stderr
		)
	end

	-- 4. Layer merge rule across pack extends:
	--    - replacing with a kind that extends the lower layer's kind passes
	--    - replacing with the same id and a strictly higher version passes
	--    - replacing with same or lower version without extending is refused
	do
		local layerRoot = `{base}/layers`
		write(`{layerRoot}/lower/pack.json`, {
			id = "lower",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { report = "kinds/report.json" },
		})
		write(`{layerRoot}/lower/templates/report.md`, "# Report\n")
		write(`{layerRoot}/lower/guides/report.md`, "# Guide\n")
		write(`{layerRoot}/lower/kinds/report.json`, reportKindDef())

		-- A. Later layer replaces by extending lower/report@1.0.0.
		local extChild = incidentKindDef()
		extChild.extends = "lower/report@1.0.0"
		write(`{layerRoot}/upper-extend/pack.json`, {
			id = "upper-extend",
			version = "0.1.0",
			extends = { "lower@0.1.0" },
			roles = runtime.jsonArray({}),
			kinds = { report = "kinds/report.json" },
		})
		write(`{layerRoot}/upper-extend/kinds/report.json`, extChild)
		local loadedExt, extIssues = schema.load.pack(`{layerRoot}/upper-extend`, { person = false })
		local extReport = if loadedExt then loadedExt.kinds.report else nil
		report(
			extReport ~= nil
				and extReport.qualified == "upper-extend/report"
				and extReport.ancestors[1] == "lower/report",
			"a later layer may replace a lower layer's kind with one that extends it",
			joined(extIssues)
		)

		-- B. Later layer replaces with the same id and a higher version.
		local v2 = reportKindDef()
		v2.version = "2.0.0"
		v2.template = nil
		v2.guide = nil
		write(`{layerRoot}/upper-bump/pack.json`, {
			id = "upper-bump",
			version = "0.1.0",
			extends = { "lower@0.1.0" },
			roles = runtime.jsonArray({}),
			kinds = { report = "kinds/report.json" },
		})
		write(`{layerRoot}/upper-bump/kinds/report.json`, v2)
		local loadedBump, bumpIssues = schema.load.pack(`{layerRoot}/upper-bump`, { person = false })
		local bumpReport = if loadedBump then loadedBump.kinds.report else nil
		report(
			bumpReport ~= nil
				and bumpReport.version == "2.0.0",
			"a later layer may replace a lower layer's kind with the same id and a higher version",
			joined(bumpIssues)
		)

		-- C. Later layer replaces at the same version without extending -> refused.
		local sameVer = reportKindDef()
		sameVer.template = nil
		sameVer.guide = nil
		write(`{layerRoot}/upper-clash/pack.json`, {
			id = "upper-clash",
			version = "0.1.0",
			extends = { "lower@0.1.0" },
			roles = runtime.jsonArray({}),
			kinds = { report = "kinds/report.json" },
		})
		write(`{layerRoot}/upper-clash/kinds/report.json`, sameVer)
		local loadedClash, clashIssues = schema.load.pack(`{layerRoot}/upper-clash`, { person = false })
		report(
			loadedClash == nil and contains(joined(clashIssues), "cannot replace lower/report@1.0.0"),
			"a later layer replacing a kind at the same or lower version without extending it is refused",
			joined(clashIssues)
		)
	end

	-- 5. Ambiguous bare kind id across two packs active on one target.
	do
		local ambigTarget = `{base}/ambig-project`
		local packA = `{ambigTarget}/.limen/packs/pack-a`
		write(`{packA}/pack.json`, {
			id = "pack-a",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { report = "kinds/report.json" },
		})
		local reportA = reportKindDef()
		reportA.template = nil
		reportA.guide = nil
		write(`{packA}/kinds/report.json`, reportA)

		-- Second pack installed as a sourced seat declaring its own `report` kind.
		local packBRepo = `{base}/pack-b-src`
		local packBInstalled = `{ambigTarget}/.limen/local/packs/pack-b`
		write(`{packBInstalled}/pack.json`, {
			id = "pack-b",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { report = "kinds/report.json" },
		})
		write(`{packBInstalled}/kinds/report.json`, reportA)
		local packBSource = schema.install.normalizeSource(packBRepo)
		write(`{ambigTarget}/.limen/limen.lock`, {
			version = 1,
			packs = {
				["pack-b"] = {
					id = "pack-b",
					version = "0.1.0",
					source = packBSource,
					commit = "0123456789abcdef0123456789abcdef01234567",
					sha256 = schema.install.hashTree(packBInstalled),
				},
			},
		})
		write(`{ambigTarget}/.limen/limen.json`, {
			id = "ambig-project",
			pack = "./packs/pack-a",
			sources = { ["pack-b"] = packBSource },
			seats = {
				["pack-b"] = { version = "0.1.0", settings = {} },
			},
			planning = { root = "planning" },
		})
		write(
			`{ambigTarget}/planning/a.md`,
			"---\nkind: pack-a/report\nversion: 1.0.0\ntitle: From A\nstatus: open\npriority: 1\n---\n\n## Summary\n\nA.\n\n## Follow-up\n\nA.\n"
		)
		write(
			`{ambigTarget}/planning/b.md`,
			"---\nkind: pack-b/report\nversion: 1.0.0\ntitle: From B\nstatus: open\npriority: 1\n---\n\n## Summary\n\nB.\n\n## Follow-up\n\nB.\n"
		)

		local bareErr = runLimen({ "docs", "list", ambigTarget, "--kind", "report" })
		local qualA = runLimen({ "docs", "list", ambigTarget, "--kind", "pack-a/report" })
		local qualB = runLimen({ "docs", "list", ambigTarget, "--kind", "pack-b/report" })
		report(
			bareErr.code == 1
				and contains(bareErr.stdout, "ambiguous")
				and contains(bareErr.stdout, "pack-a/report")
				and contains(bareErr.stdout, "pack-b/report")
				and qualA.ok
				and #linesOf(qualA.stdout) == 1
				and contains(qualA.stdout, "a.md")
				and qualB.ok
				and #linesOf(qualB.stdout) == 1
				and contains(qualB.stdout, "b.md"),
			"a bare kind id errors naming both candidates when two packs declare it, while qualified ids resolve cleanly",
			`bare=({bareErr.code}) {bareErr.stdout}; qualA={qualA.stdout}; qualB={qualB.stdout}`
		)
	end

	-- 6. `limen catalog` lists the kinds socket, each pack's kinds, and matrix mark.
	do
		local catJson = runLimen({ "catalog", "--packs", `{targetDir}/.limen/packs`, "--format", "json" })
		local catMd = runLimen({ "catalog", "--packs", `{targetDir}/.limen/packs`, "--format", "markdown" })
		local okDecode, decoded = pcall(runtime.jsonDecode, catJson.stdout)
		local doc = if okDecode and typeof(decoded) == "table" then decoded :: schema.Catalog else nil
		local hasKindsSocket = false
		for _, s in if doc then doc.sockets else {} do
			if s.id == "kinds" then
				hasKindsSocket = true
			end
		end
		local fixturePack: schema.CatalogPack? = nil
		for _, p in if doc then doc.packs else {} do
			if p.id == "fixture" then
				fixturePack = p
			end
		end
		local fixtureRow: schema.CatalogMatrixRow? = nil
		for _, row in if doc then doc.matrix else {} do
			if row.id == "fixture" then
				fixtureRow = row
			end
		end
		local schemasLoaded = schema.load.schemas(`{ROOT}/schemas`)
		local catalogSchema = if schemasLoaded then schemasLoaded["catalog.json"] else nil
		local glossary = if schemasLoaded then schemasLoaded["glossary.json"] else nil
		local schemaIssues: { string }? = nil
		if doc and catalogSchema and glossary then
			schemaIssues = schema.checker.check(catalogSchema, doc, {
				root = "catalog",
				glossary = glossary,
				schemas = schemasLoaded,
			})
		end
		local kindsList = if fixturePack then table.concat(fixturePack.contributions.kinds, ",") else ""
		report(
			catJson.ok
				and catMd.ok
				and hasKindsSocket
				and kindsList == "incident-report,report"
				and fixtureRow ~= nil
				and fixtureRow.sockets.kinds == true
				and contains(catMd.stdout, "- Kinds: `incident-report`, `report`")
				and schemaIssues ~= nil
				and #schemaIssues == 0,
			"limen catalog lists kinds in sockets, pack contributions, matrix, and Markdown output",
			`kinds={kindsList}; schemaIssues={joined(schemaIssues)}`
		)
	end

	workspace.remove(runtime, base)
end
