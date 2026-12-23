--!strict
-- Cross-pack document kind specialization: a local pack specializing a seated
-- pack's kind, a seated pack specializing another seated pack's kind
-- regardless of load order, inherited key/references/status plug (keeping
-- `{pack}` bound to the declaring pack), seat `off` leaving kinds active,
-- polymorphic `--kind` filtering and base-kind references, `limen docs` and
-- `limen catalog` showing a differing base pack, and failures naming both sides
-- for widened fields, inactive packs, missing versions, and cross-pack cycles.
--
-- Run from tests/run or tests/only cross-pack-kinds.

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

-- Status plug living in the seated base pack (`fixture-lib`), reading a sibling
-- marker file from its own pack folder so `{pack}` binding is proven when
-- inherited by a specializing kind in another pack.
local LIB_STATUS_PLUG = table.concat({
	"--!strict",
	'local runtime = require("@limen/runtime")',
	"local packDir = runtime.args[1]",
	"local docPath = runtime.args[2]",
	'local marker = string.gsub(runtime.readFile(`{packDir}/marker.txt`), "%s+$", "")',
	'runtime.print(runtime.jsonEncode({ status = marker, detail = `from {docPath}` }))',
}, "\n") .. "\n"

local function installSourcedPacks(
	targetDir: string,
	base: string,
	entries: { { id: string, version: string, dir: string } }
): ({ [string]: string }, { [string]: any })
	local sources: { [string]: string } = {}
	local lockPacks: { [string]: any } = {}
	for _, entry in entries do
		local src = schema.install.normalizeSource(`{base}/src-{entry.id}`)
		sources[entry.id] = src
		lockPacks[entry.id] = {
			id = entry.id,
			version = entry.version,
			source = src,
			commit = "0123456789abcdef0123456789abcdef01234567",
			sha256 = schema.install.hashTree(entry.dir),
		}
	end
	write(`{targetDir}/.limen/limen.lock`, {
		version = 1,
		packs = lockPacks,
	})
	return sources, lockPacks
end

local function baseReportKind(version: string?): { [string]: any }
	return {
		version = version or "0.1.0",
		description = "A neutral report kind from the seated library.",
		key = "number",
		references = {
			parent = { kind = "fixture-lib/report" },
		},
		status = { runtime.executable, "run", "{pack}/status.luau", "{pack}", "{document}", "{index}" },
		schema = {
			type = "object",
			required = { "number", "title", "priority" },
			additionalProperties = false,
			properties = {
				number = { type = "integer", minimum = 1 },
				title = { type = "string", minLength = 1 },
				priority = { type = "integer", minimum = 1, maximum = 5 },
				parent = { type = "integer", minimum = 1 },
			},
		},
		sections = {
			{ heading = "Summary", required = true },
			{ heading = "Follow-up", required = true },
		},
	}
end

local function localIncidentKind(extendsRef: string?): { [string]: any }
	return {
		version = "0.1.0",
		extends = extendsRef or "fixture-lib/report@0.1.0",
		description = "A local incident report specializing the seated report.",
		schema = {
			type = "object",
			required = { "number", "title", "priority", "severity" },
			additionalProperties = false,
			properties = {
				number = { type = "integer", minimum = 1 },
				title = { type = "string", minLength = 1 },
				priority = { type = "integer", minimum = 1, maximum = 3 },
				parent = { type = "integer", minimum = 1 },
				severity = { type = "string", enum = { "low", "medium", "high" } },
			},
		},
		sections = {
			{ heading = "Summary", required = true },
			{ heading = "Impact", required = true },
			{ heading = "Follow-up", required = true },
		},
	}
end

return function(report: Report)
	local base = scratch("cross-pack-kinds")
	local emptyLimenHome = `{base}/limen-home`
	workspace.makeDirs(runtime :: any, emptyLimenHome)
	local glossary = schema.load.glossary(`{ROOT}/schemas`) :: { [string]: any }
	local schemasLoaded = schema.load.schemas(`{ROOT}/schemas`) :: { [string]: { [string]: any } }

	local okRun, errRun = pcall(function()
		-- 1. Main target with seated `fixture-lib` (off: style), seated `alpha-ext`
		--    (sorted before `fixture-lib`, extending `fixture-lib/report`), and
		--    local `local-pack` (extending and referencing `fixture-lib/report`).
		local targetDir = `{base}/main-target`
		local libDir = `{targetDir}/.limen/local/packs/fixture-lib`
		write(`{libDir}/pack.json`, {
			id = "fixture-lib",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			guides = {
				{ id = "style", path = "guides/style.md", claim = "Style guide." },
			},
			kinds = {
				report = "kinds/report.json",
			},
		})
		write(`{libDir}/guides/style.md`, "# Style\n")
		write(`{libDir}/marker.txt`, "libbound\n")
		write(`{libDir}/status.luau`, LIB_STATUS_PLUG)
		write(`{libDir}/kinds/report.json`, baseReportKind("0.1.0"))

		local alphaDir = `{targetDir}/.limen/local/packs/alpha-ext`
		write(`{alphaDir}/pack.json`, {
			id = "alpha-ext",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				["audit-report"] = "kinds/audit-report.json",
			},
		})
		write(`{alphaDir}/kinds/audit-report.json`, {
			version = "0.1.0",
			extends = "fixture-lib/report@0.1.0",
			schema = {
				type = "object",
				required = { "number", "title", "priority", "auditor" },
				additionalProperties = false,
				properties = {
					number = { type = "integer", minimum = 1 },
					title = { type = "string", minLength = 1 },
					priority = { type = "integer", minimum = 1, maximum = 4 },
					parent = { type = "integer", minimum = 1 },
					auditor = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
				{ heading = "Findings", required = true },
				{ heading = "Follow-up", required = true },
			},
		})

		local localPackDir = `{targetDir}/.limen/packs/local-pack`
		write(`{localPackDir}/pack.json`, {
			id = "local-pack",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				["incident-report"] = "kinds/incident-report.json",
				tracker = "kinds/tracker.json",
			},
		})
		write(`{localPackDir}/kinds/incident-report.json`, localIncidentKind("fixture-lib/report@0.1.0"))
		write(`{localPackDir}/kinds/tracker.json`, {
			version = "0.1.0",
			key = "code",
			references = {
				primary = { kind = "fixture-lib/report" },
				items = { kind = "fixture-lib/report", many = true },
			},
			schema = {
				type = "object",
				required = { "code", "primary" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					primary = { type = "integer", minimum = 1 },
					items = { type = "array", items = { type = "integer", minimum = 1 } },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})

		local sources = installSourcedPacks(targetDir, base, {
			{ id = "alpha-ext", version = "0.1.0", dir = alphaDir },
			{ id = "fixture-lib", version = "0.1.0", dir = libDir },
		})
		write(`{targetDir}/.limen/limen.json`, {
			id = "main-target",
			pack = "./packs/local-pack",
			sources = sources,
			seats = {
				["alpha-ext"] = { version = "0.1.0", settings = {} },
				["fixture-lib"] = { version = "0.1.0", settings = {}, off = { "style" } },
			},
			planning = { root = "docs-root" },
		})

		write(
			`{targetDir}/docs-root/reports/r1.md`,
			"---\nkind: fixture-lib/report\nversion: 0.1.0\nnumber: 1\ntitle: Base Report\npriority: 2\n---\n\n## Summary\n\nBase.\n\n## Follow-up\n\nNone.\n"
		)
		write(
			`{targetDir}/docs-root/incidents/inc1.md`,
			"---\nkind: local-pack/incident-report\nversion: 0.1.0\nnumber: 2\ntitle: Cache Outage\npriority: 1\nparent: 1\nseverity: high\n---\n\n## Summary\n\nOutage.\n\n## Impact\n\nShort pause.\n\n## Follow-up\n\nResize cache.\n"
		)
		write(
			`{targetDir}/docs-root/audits/a1.md`,
			"---\nkind: alpha-ext/audit-report\nversion: 0.1.0\nnumber: 3\ntitle: Quarterly Audit\npriority: 2\nparent: 2\nauditor: team-a\n---\n\n## Summary\n\nAudit.\n\n## Findings\n\nClean.\n\n## Follow-up\n\nArchive.\n"
		)
		write(
			`{targetDir}/docs-root/trackers/t1.md`,
			"---\nkind: local-pack/tracker\nversion: 0.1.0\ncode: trk-1\ntitle: Incident Tracker\nprimary: 2\nitems: [1, 2, 3]\n---\n\n## Summary\n\nTracks base and specialized reports.\n"
		)
		local filesList = `{base}/main-files.txt`
		write(filesList, "docs-root/reports/r1.md\n")

		-- Validate target: local pack specializing seated pack + seated pack specializing another seated pack + seat `off`.
		local valTarget = runLimen({ "validate", targetDir, "--files", filesList })
		report(
			valTarget.ok,
			"target with local->seated and seated->seated kind specializations (and seat off) validates",
			valTarget.stdout .. valTarget.stderr
		)

		-- `limen docs check` passes: inherited key, inherited reference (`parent`),
		-- and references to base kind accepting both local and seated specializations.
		local checkDocs = runLimen({ "docs", "check", targetDir }, { LIMEN_HOME = emptyLimenHome })
		report(
			checkDocs.ok and contains(checkDocs.stdout, "4 document(s) checked"),
			"limen docs check passes with cross-pack specializations and base-kind references",
			checkDocs.stdout .. checkDocs.stderr
		)

		-- `limen docs list --kind` on base kind includes base + local specialized + seated specialized documents,
		-- inherited status plug keeps `{pack}` bound to `fixture-lib` ("libbound"),
		-- and differing base pack is shown in list, show, and JSON output.
		local listBase = runLimen({ "docs", "list", targetDir, "--kind", "fixture-lib/report" }, { LIMEN_HOME = emptyLimenHome })
		local listLines = linesOf(listBase.stdout)
		local showInc = runLimen({ "docs", "show", targetDir, "incidents/inc1.md" }, { LIMEN_HOME = emptyLimenHome })
		local showBase = runLimen({ "docs", "show", targetDir, "reports/r1.md" }, { LIMEN_HOME = emptyLimenHome })
		local listJsonRes = runLimen({ "docs", "list", targetDir, "--format", "json" }, { LIMEN_HOME = emptyLimenHome })
		local okListDec, listJson = pcall(runtime.jsonDecode, listJsonRes.stdout)
		local docsSchemaIssues = if okListDec and typeof(listJson) == "table"
			then schema.checker.check(schemasLoaded["documents.json"], listJson, {
				root = "documents",
				glossary = glossary,
				schemas = schemasLoaded,
			})
			else { "decode failed" }
		local incRecord: schema.DocumentRecord? = nil
		local auditRecord: schema.DocumentRecord? = nil
		local baseRecord: schema.DocumentRecord? = nil
		local trackerRecord: schema.DocumentRecord? = nil
		if okListDec and typeof(listJson) == "table" then
			for _, rec in (listJson :: schema.DocumentsOutput).documents do
				if rec.path == "incidents/inc1.md" then
					incRecord = rec
				elseif rec.path == "audits/a1.md" then
					auditRecord = rec
				elseif rec.path == "reports/r1.md" then
					baseRecord = rec
				elseif rec.path == "trackers/t1.md" then
					trackerRecord = rec
				end
			end
		end
		report(
			listBase.ok
				and #listLines == 3
				and contains(listBase.stdout, "reports/r1.md\tfixture-lib/report\t0.1.0\tlibbound\tBase Report")
				and contains(listBase.stdout, "incidents/inc1.md\tlocal-pack/incident-report (extends fixture-lib/report)\t0.1.0\tlibbound\tCache Outage")
				and contains(listBase.stdout, "audits/a1.md\talpha-ext/audit-report (extends fixture-lib/report)\t0.1.0\tlibbound\tQuarterly Audit")
				and showInc.ok
				and contains(showInc.stdout, "kind: local-pack/incident-report")
				and contains(showInc.stdout, "base: fixture-lib/report")
				and contains(showInc.stdout, "key: 2")
				and contains(showInc.stdout, "status: libbound")
				and contains(showInc.stdout, "parent: reports/r1.md")
				and showBase.ok
				and not contains(showBase.stdout, "\nbase:")
				and listJsonRes.ok
				and docsSchemaIssues ~= nil
				and #docsSchemaIssues == 0
				and incRecord ~= nil
				and incRecord.baseKind == "fixture-lib/report"
				and incRecord.key == 2
				and incRecord.references.parent == "reports/r1.md"
				and incRecord.status ~= nil
				and incRecord.status.status == "libbound"
				and auditRecord ~= nil
				and auditRecord.baseKind == "fixture-lib/report"
				and auditRecord.references.parent == "incidents/inc1.md"
				and baseRecord ~= nil
				and baseRecord.baseKind == nil
				and trackerRecord ~= nil
				and trackerRecord.references.primary == "incidents/inc1.md",
			"limen docs list --kind includes cross-pack descendants, keeps {pack} bound to base pack, resolves references, and shows base pack when differing",
			`list={listBase.stdout}; show={showInc.stdout}; schema={joined(docsSchemaIssues)}`
		)

		-- Key uniqueness spans cross-pack specialization family (duplicate key across packs fails check).
		write(
			`{targetDir}/docs-root/incidents/dup-key.md`,
			"---\nkind: local-pack/incident-report\nversion: 0.1.0\nnumber: 1\ntitle: Colliding Key\npriority: 2\nseverity: low\n---\n\n## Summary\n\nDup.\n\n## Impact\n\nNone.\n\n## Follow-up\n\nNone.\n"
		)
		local dupCheck = runLimen({ "docs", "check", targetDir }, { LIMEN_HOME = emptyLimenHome })
		report(
			dupCheck.code == 1
				and contains(dupCheck.stdout, "incidents/dup-key.md")
				and contains(dupCheck.stdout, "duplicate key 1")
				and contains(dupCheck.stdout, "fixture-lib/report"),
			"key uniqueness is enforced across a base kind and its cross-pack specializations",
			dupCheck.stdout .. dupCheck.stderr
		)
		runtime.removeFile(`{targetDir}/docs-root/incidents/dup-key.md`)

		-- `limen catalog --target` shows each cross-pack kind's base pack in Markdown and valid JSON.
		local catMd = runLimen({ "catalog", "--target", targetDir, "--format", "markdown" })
		local catJsonRes = runLimen({ "catalog", "--target", targetDir, "--format", "json" })
		local okCatDec, catDoc = pcall(runtime.jsonDecode, catJsonRes.stdout)
		local catSchemaIssues = if okCatDec and typeof(catDoc) == "table"
			then schema.checker.check(schemasLoaded["catalog.json"], catDoc, {
				root = "catalog",
				glossary = glossary,
				schemas = schemasLoaded,
			})
			else { "decode failed" }
		local localCatPack: schema.CatalogPack? = nil
		local alphaCatPack: schema.CatalogPack? = nil
		local libCatPack: schema.CatalogPack? = nil
		if okCatDec and typeof(catDoc) == "table" then
			for _, p in (catDoc :: schema.Catalog).packs do
				if p.id == "local-pack" then
					localCatPack = p
				elseif p.id == "alpha-ext" then
					alphaCatPack = p
				elseif p.id == "fixture-lib" then
					libCatPack = p
				end
			end
		end
		report(
			catMd.ok
				and catJsonRes.ok
				and contains(catMd.stdout, "- Kinds: `incident-report` (extends `fixture-lib/report`), `tracker`")
				and contains(catMd.stdout, "- Kinds: `audit-report` (extends `fixture-lib/report`)")
				and catSchemaIssues ~= nil
				and #catSchemaIssues == 0
				and localCatPack ~= nil
				and localCatPack.kindBases ~= nil
				and localCatPack.kindBases["incident-report"] == "fixture-lib/report"
				and localCatPack.kindBases["tracker"] == nil
				and alphaCatPack ~= nil
				and alphaCatPack.kindBases ~= nil
				and alphaCatPack.kindBases["audit-report"] == "fixture-lib/report"
				and libCatPack ~= nil
				and libCatPack.kindBases == nil,
			"limen catalog shows a kind's base pack in Markdown and JSON when it differs from its own",
			`mdOk={tostring(catMd.ok)}; jsonOk={tostring(catJsonRes.ok)}; schema={joined(catSchemaIssues)}`
		)

		-- 2. Widened field across packs fails naming both kinds.
		do
			local widenedDir = `{base}/widened-target`
			local wLib = `{widenedDir}/.limen/local/packs/fixture-lib`
			write(`{wLib}/pack.json`, {
				id = "fixture-lib",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = { report = "kinds/report.json" },
			})
			write(`{wLib}/kinds/report.json`, baseReportKind("0.1.0"))
			local wLocal = `{widenedDir}/.limen/packs/local-pack`
			write(`{wLocal}/pack.json`, {
				id = "local-pack",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = { ["incident-report"] = "kinds/incident-report.json" },
			})
			local widenedKind = localIncidentKind("fixture-lib/report@0.1.0")
			widenedKind.schema.properties.priority = { type = "integer", minimum = 1, maximum = 10 }
			write(`{wLocal}/kinds/incident-report.json`, widenedKind)
			local wSources = installSourcedPacks(widenedDir, base, {
				{ id = "fixture-lib", version = "0.1.0", dir = wLib },
			})
			write(`{widenedDir}/.limen/limen.json`, {
				id = "widened-target",
				pack = "./packs/local-pack",
				sources = wSources,
				seats = { ["fixture-lib"] = { version = "0.1.0", settings = {} } },
			})
			local res = runLimen({ "validate", widenedDir, "--files", filesList })
			local out = res.stdout .. res.stderr
			report(
				res.code == 1
					and contains(out, "local-pack/incident-report")
					and contains(out, "fixture-lib/report@0.1.0")
					and contains(out, "widens"),
				"widening a field across packs fails naming both kinds",
				`code={res.code}; out={out}`
			)
		end

		-- 3. Extending an inactive pack fails naming both packs.
		do
			local inactiveDir = `{base}/inactive-target`
			local iLocal = `{inactiveDir}/.limen/packs/local-pack`
			write(`{iLocal}/pack.json`, {
				id = "local-pack",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = { ["incident-report"] = "kinds/incident-report.json" },
			})
			write(`{iLocal}/kinds/incident-report.json`, localIncidentKind("absent-lib/report@0.1.0"))
			write(`{inactiveDir}/.limen/limen.json`, {
				id = "inactive-target",
				pack = "./packs/local-pack",
			})
			local res = runLimen({ "docs", "check", inactiveDir }, { LIMEN_HOME = emptyLimenHome })
			local out = res.stdout .. res.stderr
			report(
				res.code == 1
					and contains(out, "local-pack")
					and contains(out, "absent-lib")
					and contains(out, "not active"),
				"extending a kind in an inactive pack fails naming both packs",
				`code={res.code}; out={out}`
			)
		end

		-- 4. Extending a kind at a version the active pack does not have fails naming both packs.
		do
			local verDir = `{base}/missing-version-target`
			local vLib = `{verDir}/.limen/local/packs/fixture-lib`
			write(`{vLib}/pack.json`, {
				id = "fixture-lib",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = { report = "kinds/report.json" },
			})
			write(`{vLib}/kinds/report.json`, baseReportKind("0.2.0"))
			local vLocal = `{verDir}/.limen/packs/local-pack`
			write(`{vLocal}/pack.json`, {
				id = "local-pack",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = { ["incident-report"] = "kinds/incident-report.json" },
			})
			write(`{vLocal}/kinds/incident-report.json`, localIncidentKind("fixture-lib/report@0.1.0"))
			local vSources = installSourcedPacks(verDir, base, {
				{ id = "fixture-lib", version = "0.1.0", dir = vLib },
			})
			write(`{verDir}/.limen/limen.json`, {
				id = "missing-version-target",
				pack = "./packs/local-pack",
				sources = vSources,
				seats = { ["fixture-lib"] = { version = "0.1.0", settings = {} } },
			})
			local res = runLimen({ "docs", "check", verDir }, { LIMEN_HOME = emptyLimenHome })
			local out = res.stdout .. res.stderr
			report(
				res.code == 1
					and contains(out, "local-pack")
					and contains(out, "fixture-lib")
					and contains(out, "0.1.0")
					and contains(out, "0.2.0"),
				"extending a kind at a version the active pack does not have fails naming both packs and versions",
				`code={res.code}; out={out}`
			)
		end

		-- 5. An inheritance cycle running through two packs fails naming both packs.
		do
			local cycleDir = `{base}/cycle-target`
			local cLib = `{cycleDir}/.limen/local/packs/pack-beta`
			write(`{cLib}/pack.json`, {
				id = "pack-beta",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = { beta = "kinds/beta.json" },
			})
			write(`{cLib}/kinds/beta.json`, {
				version = "0.1.0",
				extends = "pack-alpha/alpha@0.1.0",
				schema = { type = "object", properties = { title = { type = "string" } } },
				sections = runtime.jsonArray({}),
			})
			local cLocal = `{cycleDir}/.limen/packs/pack-alpha`
			write(`{cLocal}/pack.json`, {
				id = "pack-alpha",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				kinds = { alpha = "kinds/alpha.json" },
			})
			write(`{cLocal}/kinds/alpha.json`, {
				version = "0.1.0",
				extends = "pack-beta/beta@0.1.0",
				schema = { type = "object", properties = { title = { type = "string" } } },
				sections = runtime.jsonArray({}),
			})
			local cSources = installSourcedPacks(cycleDir, base, {
				{ id = "pack-beta", version = "0.1.0", dir = cLib },
			})
			write(`{cycleDir}/.limen/limen.json`, {
				id = "cycle-target",
				pack = "./packs/pack-alpha",
				sources = cSources,
				seats = { ["pack-beta"] = { version = "0.1.0", settings = {} } },
			})
			local res = runLimen({ "validate", cycleDir, "--files", filesList })
			local out = res.stdout .. res.stderr
			report(
				res.code == 1
					and contains(out, "pack-alpha")
					and contains(out, "pack-beta")
					and contains(out, "cyclic"),
				"a cross-pack inheritance cycle fails naming both packs",
				`code={res.code}; out={out}`
			)
		end
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "cross-pack-kinds suite completed without error", tostring(errRun))
	end
end
