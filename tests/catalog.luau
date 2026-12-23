--!strict
-- Catalog generator and `limen catalog` CLI: sockets derived from pack schema
-- (including dynamically added properties) plus guides, README first-sentence
-- summaries, pack-by-socket matrix accuracy, duplicate pack ids listed twice
-- with distinct locations and versions, target layer composition order matching
-- `limen validate` (with person layer labelled) and seats, read-only behavior,
-- and JSON output validating against schemas/catalog.json.
--
-- Run from tests/run or tests/only catalog.

local catalog = require("@catalog")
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

local function treeSnapshot(dir: string): string
	local out: { string } = {}
	local function walk(at: string, prefix: string)
		for _, name in runtime.listDir(at) do
			local full = `{at}/{name}`
			local rel = if prefix == "" then name else `{prefix}/{name}`
			if runtime.isDir(full) then
				table.insert(out, `d:{rel}`)
				walk(full, rel)
			elseif runtime.isFile(full) then
				table.insert(out, `f:{rel}:{runtime.sha256(runtime.readFile(full))}`)
			end
		end
	end
	walk(dir, "")
	table.sort(out)
	return table.concat(out, "\n")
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

local function findSocket(sockets: { schema.CatalogSocket }, id: string): schema.CatalogSocket?
	for _, s in sockets do
		if s.id == id then
			return s
		end
	end
	return nil
end

local function findPacks(packs: { schema.CatalogPack }, id: string): { schema.CatalogPack }
	local out: { schema.CatalogPack } = {}
	for _, p in packs do
		if p.id == id then
			table.insert(out, p)
		end
	end
	return out
end

local function findMatrixRow(matrix: { schema.CatalogMatrixRow }, id: string, version: string?): schema.CatalogMatrixRow?
	for _, row in matrix do
		if row.id == id and (version == nil or row.version == version) then
			return row
		end
	end
	return nil
end

local function findKind(kinds: { schema.CatalogKind }, id: string): schema.CatalogKind?
	for _, entry in kinds do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

return function(report: Report)
	local base = scratch("catalog")
	local schemasLoaded, schemaIssues = schema.load.schemas(`{ROOT}/schemas`)
	local catalogSchema = if schemasLoaded then schemasLoaded["catalog.json"] else nil
	local glossary = if schemasLoaded then schemasLoaded["glossary.json"] else nil
	report(
		schemasLoaded ~= nil and catalogSchema ~= nil and glossary ~= nil,
		"schemas/catalog.json loads cleanly with all published schemas",
		joined(schemaIssues)
	)
	if not schemasLoaded or not catalogSchema or not glossary then
		workspace.remove(runtime, base)
		return
	end

	-- 1. Sockets table matches a fixture pack schema, and adding a property adds a row.
	do
		local fixtureSchemaPath = `{base}/schemas/pack.json`
		local fixtureSchema = {
			["$schema"] = schema.checker.DRAFT,
			["$id"] = "schema:/pack.json",
			version = "0.2.0",
			layer = "socket",
			type = "object",
			properties = {
				id = { type = "string", description = "Unique identifier." },
				version = { type = "string", description = "Semantic version." },
				extends = { type = "array", description = "Lower pack layers." },
				roles = { type = "array", description = "Role JSON paths." },
				policies = { type = "object", description = "Policy JSON paths." },
				checks = { type = "array", description = "Seated checks." },
				remove = { type = "object", description = "Removed lower entries." },
				review = { type = "array", description = "Review notes." },
			},
		}
		write(fixtureSchemaPath, fixtureSchema)
		local before, beforeErrs = catalog.sockets(fixtureSchemaPath)
		local beforeIds: { string } = {}
		for _, s in before or {} do
			table.insert(beforeIds, s.id)
		end
		local rolesSocket = if before then findSocket(before, "roles") else nil
		local guidesSocket = if before then findSocket(before, "guides") else nil
		report(
			#beforeErrs == 0
				and table.concat(beforeIds, ",") == "checks,guides,policies,roles"
				and rolesSocket ~= nil
				and rolesSocket.description == "Role JSON paths."
				and guidesSocket ~= nil
				and guidesSocket.description ~= "",
			"sockets table derives one row per fillable property of a fixture pack schema plus guides",
			`ids={table.concat(beforeIds, ",")}; errs={joined(beforeErrs)}`
		)

		-- Add a new property to the fixture pack schema and confirm a row appears with no code change.
		fixtureSchema.properties.hooks = {
			type = "object",
			description = "Lifecycle hook scripts keyed by event id.",
		} :: any
		write(fixtureSchemaPath, fixtureSchema)
		local fixturePackDir = `{base}/schema-packs/hooked`
		write(`{fixturePackDir}/pack.json`, {
			id = "hooked",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			hooks = { ["pre-run"] = "hooks/pre-run.luau" },
		})
		local afterDoc, afterErrs = catalog.build({
			root = ROOT,
			bundled = false,
			packs = { `{base}/schema-packs` },
			packSchema = fixtureSchemaPath,
		})
		local hooksSocket = if afterDoc then findSocket(afterDoc.sockets, "hooks") else nil
		local hookedRow = if afterDoc then findMatrixRow(afterDoc.matrix, "hooked") else nil
		local hookedPack = if afterDoc then findPacks(afterDoc.packs, "hooked")[1] else nil
		local afterJsonIssues: { string }? = nil
		local afterJsonErrs: { string } = { "no doc" }
		if afterDoc then
			afterJsonIssues, afterJsonErrs = schema.checker.check(catalogSchema, runtime.jsonDecode(catalog.renderJson(afterDoc)), {
				root = "catalog",
				glossary = glossary,
				schemas = schemasLoaded,
			})
		end
		local hookedExtra = if hookedPack then (hookedPack.contributions :: { [string]: any }).hooks else nil
		report(
			afterDoc ~= nil
				and #afterErrs == 0
				and hooksSocket ~= nil
				and hooksSocket.description == "Lifecycle hook scripts keyed by event id."
				and hookedRow ~= nil
				and hookedRow.sockets.hooks == true
				and hookedRow.sockets.roles == false
				and hookedPack ~= nil
				and typeof(hookedExtra) == "table"
				and (hookedExtra :: { string })[1] == "pre-run"
				and #afterJsonErrs == 0
				and afterJsonIssues ~= nil
				and #afterJsonIssues == 0,
			"adding a property to the fixture pack schema adds a socket row, matrix column, and valid JSON output",
			`errs={joined(afterErrs)}; json={joined(afterJsonIssues)}; schemaErrs={joined(afterJsonErrs)}`
		)
	end

	-- 2. Fixture packs: README first sentence, no README, all sockets, and exact matrix marks.
	local fixturePacks = `{base}/fixture-packs`
	do
		-- Pack A: README with heading + multi-sentence first paragraph, roles + guides (literal + glob) + policies + templates.
		local packA = `{fixturePacks}/alpha`
		write(
			`{packA}/README.md`,
			"# Alpha Pack\n\nProvides core roles and policies for v1.2.0 fixtures. Second sentence should not appear.\n\n## Details\n\nMore text.\n"
		)
		write(`{packA}/pack.json`, {
			id = "alpha",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = { "roles/builder.json" },
			policies = { commits = "policies/commits.json" },
			templates = { record = "templates/record.md" },
		})
		write(`{packA}/roles/builder.json`, {
			id = "builder",
			label = "System Builder",
			audience = "Engineers",
			owns = {},
			reads = { targets = {}, pack = { "roles/builder.json", "guides/style.md", "guides/extra/*.md" } },
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = {},
		})
		write(`{packA}/guides/style.md`, "# Style\n\nWrite clearly.\n")
		write(`{packA}/guides/extra/notes.md`, "# Notes\n\nExtra guide.\n")
		write(`{packA}/policies/commits.json`, {
			id = "commits",
			version = "0.1.0",
			source = "fixture",
			rules = runtime.jsonArray({}),
		})
		write(`{packA}/templates/record.md`, "# Record\n")

		-- Pack B: No README; fills checks, launchers, workflows only.
		local packB = `{fixturePacks}/nested/deep/beta`
		write(`{packB}/pack.json`, {
			id = "beta",
			version = "0.2.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			launchers = { ["sample-client"] = "launchers/sample-client.json" },
			workflows = { sprint = "workflows/sprint.json" },
			checks = {
				{ id = "lint-ok", claim = "All fixture files pass lint.", run = { "echo", "ok" } },
			},
		})
		write(`{packB}/launchers/sample-client.json`, {
			id = "sample-client",
			command = { "client", "{prompt}" },
			spend = false,
		})
		write(`{packB}/workflows/sprint.json`, { extends = "sprint" })

		local doc, errs = catalog.build({
			root = ROOT,
			bundled = false,
			packs = { fixturePacks },
		})
		local alpha = if doc then findPacks(doc.packs, "alpha")[1] else nil
		local beta = if doc then findPacks(doc.packs, "beta")[1] else nil
		local alphaRow = if doc then findMatrixRow(doc.matrix, "alpha") else nil
		local betaRow = if doc then findMatrixRow(doc.matrix, "beta") else nil

		report(
			doc ~= nil
				and #errs == 0
				and alpha ~= nil
				and alpha.summary == "Provides core roles and policies for v1.2.0 fixtures."
				and beta ~= nil
				and beta.summary == nil,
			"a fixture README's first sentence is the summary, and a pack without README has no summary",
			`alpha={tostring(alpha and alpha.summary)}; beta={tostring(beta and beta.summary)}; errs={joined(errs)}`
		)

		local alphaMarksOk = alphaRow ~= nil
			and alphaRow.sockets.roles == true
			and alphaRow.sockets.guides == true
			and alphaRow.sockets.policies == true
			and alphaRow.sockets.templates == true
			and alphaRow.sockets.checks == false
			and alphaRow.sockets.launchers == false
			and alphaRow.sockets.workflows == false

		local betaMarksOk = betaRow ~= nil
			and betaRow.sockets.checks == true
			and betaRow.sockets.launchers == true
			and betaRow.sockets.workflows == true
			and betaRow.sockets.roles == false
			and betaRow.sockets.guides == false
			and betaRow.sockets.policies == false
			and betaRow.sockets.templates == false

		local contributionsOk = alpha ~= nil
			and beta ~= nil
			and #alpha.contributions.roles == 1
			and alpha.contributions.roles[1].label == "System Builder"
			and table.concat(alpha.contributions.guides, ",") == "guides/extra/notes.md,guides/style.md"
			and table.concat(alpha.contributions.policies, ",") == "commits"
			and table.concat(alpha.contributions.templates, ",") == "record"
			and #beta.contributions.checks == 1
			and beta.contributions.checks[1].id == "lint-ok"
			and beta.contributions.checks[1].claim == "All fixture files pass lint."
			and table.concat(beta.contributions.launchers, ",") == "sample-client"
			and table.concat(beta.contributions.workflows, ",") == "sprint"

		report(
			alphaMarksOk and betaMarksOk and contributionsOk,
			"matrix marks exactly the sockets each fixture pack fills and packs list role labels, checks with claims, guides, and ids",
			`alphaMarks={tostring(alphaMarksOk)}; betaMarks={tostring(betaMarksOk)}; contrib={tostring(contributionsOk)}`
		)
	end

	-- 3. Duplicate pack id across source repo (--packs) and installed copy in --target,
	--    plus target layer order matching `limen validate` (including person layer) and seats.
	do
		local repoShared = `{base}/repos/shared-pack`
		write(`{repoShared}/README.md`, "# Shared Pack\n\nReusable team defaults from source repo.\n")
		write(`{repoShared}/pack.json`, {
			id = "shared-pack",
			version = "0.2.0",
			extends = { "base@0.2.0" },
			roles = runtime.jsonArray({}),
			policies = { commits = "policies/commits.json" },
		})
		write(`{repoShared}/policies/commits.json`, {
			id = "commits",
			version = "0.2.0",
			source = "shared source repo",
			rules = runtime.jsonArray({}),
		})

		local personDir = `{base}/person-layer`
		write(`{personDir}/pack.json`, {
			id = "maintainer",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			policies = { commits = "policies/commits.json" },
		})
		write(`{personDir}/policies/commits.json`, {
			id = "commits",
			version = "0.1.0",
			source = "personal rules",
			rules = runtime.jsonArray({}),
		})

		local targetDir = `{base}/sample-project`
		local installedShared = `{targetDir}/.limen/local/packs/shared-pack`
		write(`{installedShared}/README.md`, "# Shared Pack\n\nInstalled copy pinned to 0.1.0.\n")
		write(`{installedShared}/pack.json`, {
			id = "shared-pack",
			version = "0.1.0",
			extends = { "base@0.2.0" },
			roles = runtime.jsonArray({}),
			policies = { commits = "policies/commits.json" },
		})
		write(`{installedShared}/policies/commits.json`, {
			id = "commits",
			version = "0.1.0",
			source = "installed shared pack",
			rules = runtime.jsonArray({}),
		})
		local installedSha = schema.install.hashTree(installedShared)
		local sharedSource = schema.install.normalizeSource(repoShared)
		write(`{targetDir}/.limen/limen.lock`, {
			version = 1,
			packs = {
				["shared-pack"] = {
					id = "shared-pack",
					version = "0.1.0",
					source = sharedSource,
					commit = "0123456789abcdef0123456789abcdef01234567",
					sha256 = installedSha,
				},
			},
		})

		local localApp = `{targetDir}/.limen/packs/sample-app`
		write(`{localApp}/README.md`, "# Sample App\n\nLocal overlay for the sample project.\n")
		write(`{localApp}/pack.json`, {
			id = "sample-app",
			version = "0.1.0",
			extends = { "shared-pack@0.1.0" },
			roles = { "roles/engineer.json", "roles/technical-writer.json" },
		})
		write(`{localApp}/roles/engineer.json`, {
			id = "engineer",
			owns = { ["sample-app"] = { "src/**" } },
			reads = { targets = { ["sample-app"] = { "src/**" } }, pack = runtime.jsonArray({}) },
		})
		write(`{localApp}/roles/technical-writer.json`, {
			id = "technical-writer",
			owns = { ["sample-app"] = { "docs/**" } },
			reads = { targets = { ["sample-app"] = { "docs/**" } }, pack = runtime.jsonArray({}) },
		})
		write(`{targetDir}/src/app.luau`, "return 1\n")
		write(`{targetDir}/docs/index.md`, "# App\n")
		local filesList = `{base}/sample-files.txt`
		write(filesList, "src/app.luau\ndocs/index.md\n")

		local targetFile = `{targetDir}/.limen/limen.json`
		write(targetFile, {
			id = "sample-app",
			pack = "./packs/sample-app",
			sources = {
				["shared-pack"] = sharedSource,
			},
			seats = {
				["limen/versions"] = {
					version = "0.1.0",
					settings = {
						scheme = "semver",
						declared = { { file = "package.json", key = "version" } },
					},
				},
				["limen/pins"] = {
					version = "0.1.0",
					settings = {
						manifests = { "manifest.toml" },
					},
				},
			},
		})

		local beforeTargetTree = treeSnapshot(targetDir)
		local beforeRepoTree = treeSnapshot(`{base}/repos`)

		-- Validate the target via `limen validate` with LIMEN_PERSON set, and compare layer order.
		local valRes = runLimen({ "validate", targetDir, "--files", filesList }, { LIMEN_PERSON = personDir })
		local loadedTarget = schema.load.target(targetFile)
		local composedPack = if loadedTarget
			then schema.load.packFor(loadedTarget, {
				root = ROOT,
				targetFile = targetFile,
				packs = `{ROOT}/packs`,
				person = personDir,
			})
			else nil

		local cliJson = runLimen(
			{ "catalog", "--packs", `{base}/repos`, "--target", targetDir, "--format", "json" },
			{ LIMEN_PERSON = personDir }
		)
		local cliMd = runLimen(
			{ "catalog", "--packs", `{base}/repos`, "--target", targetDir, "--format", "markdown" },
			{ LIMEN_PERSON = personDir }
		)

		local afterTargetTree = treeSnapshot(targetDir)
		local afterRepoTree = treeSnapshot(`{base}/repos`)
		report(
			beforeTargetTree == afterTargetTree and beforeRepoTree == afterRepoTree,
			"limen catalog only reads and writes nothing inside the target or pack directories",
			`targetSame={tostring(beforeTargetTree == afterTargetTree)}; repoSame={tostring(beforeRepoTree == afterRepoTree)}`
		)

		local okDecode, decoded = pcall(runtime.jsonDecode, cliJson.stdout)
		local catDoc = if okDecode and typeof(decoded) == "table" then decoded :: schema.Catalog else nil

		-- JSON output validates against schemas/catalog.json and Luau validator.
		local jsonSchemaIssues: { string }? = nil
		local jsonSchemaErrs: { string } = { "decode failed" }
		local luauVal: schema.Catalog? = nil
		local luauIssues: { string } = { "decode failed" }
		if catDoc then
			jsonSchemaIssues, jsonSchemaErrs = schema.checker.check(catalogSchema, catDoc, {
				root = "catalog",
				glossary = glossary,
				schemas = schemasLoaded,
			})
			luauVal, luauIssues = schema.validate.catalog(catDoc)
		end
		report(
			cliJson.ok
				and okDecode
				and #jsonSchemaErrs == 0
				and jsonSchemaIssues ~= nil
				and #jsonSchemaIssues == 0
				and luauVal ~= nil
				and #luauIssues == 0,
			"CLI --format json output validates against schemas/catalog.json and schema.validate.catalog",
			`exit={cliJson.code}; schema={joined(jsonSchemaIssues)}; schemaErrs={joined(jsonSchemaErrs)}; luau={joined(luauIssues)}`
		)

		-- Duplicate pack id listed twice with distinct locations and versions (never merged).
		local sharedCopies = if catDoc then findPacks(catDoc.packs, "shared-pack") else {}
		local sharedMatrix = {}
		for _, row in if catDoc then catDoc.matrix else {} do
			if row.id == "shared-pack" then
				table.insert(sharedMatrix, row)
			end
		end
		local hasInstalledCopy = false
		local hasSourceCopy = false
		for _, copy in sharedCopies do
			if copy.version == "0.1.0" and copy.origin == "target-installed" and string.find(copy.location, ".limen/local/packs/shared-pack", 1, true) then
				hasInstalledCopy = true
			elseif copy.version == "0.2.0" and copy.origin == "packs" and string.find(copy.location, "repos/shared-pack", 1, true) then
				hasSourceCopy = true
			end
		end
		report(
			#sharedCopies == 2 and #sharedMatrix == 2 and hasInstalledCopy and hasSourceCopy,
			"a pack found in both --packs and a target's installed packs is listed twice with both locations and versions",
			`packs={#sharedCopies}; matrix={#sharedMatrix}; installed={tostring(hasInstalledCopy)}; source={tostring(hasSourceCopy)}`
		)

		-- Local pack's inherited role labels resolve through its extends chain.
		local appPack = if catDoc then findPacks(catDoc.packs, "sample-app")[1] else nil
		local appLabels: { string } = {}
		for _, role in if appPack then appPack.contributions.roles else {} do
			table.insert(appLabels, role.label)
		end
		report(
			appPack ~= nil and table.concat(appLabels, ", ") == "Engineer, Technical writer",
			"partial role overlays resolve inherited role labels through extends",
			`labels={table.concat(appLabels, ", ")}`
		)

		-- Target layer order matches exact `limen validate` composition order, with person layer labelled.
		local expectedLayers: { string } = {}
		for _, layer in if composedPack then composedPack.layers else {} do
			table.insert(expectedLayers, `{layer.id}@{layer.version}:{tostring(layer.person == true)}`)
		end
		local actualLayers: { string } = {}
		for _, layer in if catDoc and catDoc.target then catDoc.target.layers else {} do
			table.insert(actualLayers, `{layer.id}@{layer.version}:{tostring(layer.person)}`)
		end
		local expectedJoined = table.concat(expectedLayers, " -> ")
		local actualJoined = table.concat(actualLayers, " -> ")
		report(
			valRes.ok
				and composedPack ~= nil
				and expectedJoined == "base@0.2.0:false -> maintainer@0.1.0:true -> shared-pack@0.1.0:false -> sample-app@0.1.0:false"
				and actualJoined == expectedJoined,
			"target view layer order matches limen validate composition order with person layer labelled",
			`validateOk={tostring(valRes.ok)}; expected={expectedJoined}; actual={actualJoined}`
		)

		-- Seats include versions and sorted setting names.
		local seats = if catDoc and catDoc.target then catDoc.target.seats else {}
		local seatsOk = #seats == 2
			and seats[1].key == "limen/pins"
			and seats[1].version == "0.1.0"
			and table.concat(seats[1].settings, ",") == "manifests"
			and seats[2].key == "limen/versions"
			and seats[2].version == "0.1.0"
			and table.concat(seats[2].settings, ",") == "declared,scheme"
		report(
			seatsOk,
			"target view lists seated packs with pinned versions and sorted setting names",
			`seats={runtime.jsonEncode(seats)}`
		)

		-- Markdown output includes sockets, packs, kinds, matrix, target layers with person layer label, and seats.
		local md = cliMd.stdout
		local mdOk = cliMd.ok
			and string.find(md, "## Sockets", 1, true) ~= nil
			and string.find(md, "## Packs", 1, true) ~= nil
			and string.find(md, "## Kinds", 1, true) ~= nil
			and string.find(md, "## Matrix", 1, true) ~= nil
			and string.find(md, "## Target: `sample-app`", 1, true) ~= nil
			and string.find(md, "| 2 | `maintainer` | 0.1.0 | person layer |", 1, true) ~= nil
			and string.find(md, "| `limen/versions` | 0.1.0 | `declared`, `scheme` |", 1, true) ~= nil
		report(
			mdOk,
			"CLI --format markdown renders sockets, packs, kinds, matrix, labelled person layer, and seats",
			`exit={cliMd.code}`
		)
	end

	-- 4. Kinds section and JSON array: cross-pack inheritance resolves inherited key and plugs,
	--    seated and target-installed packs appear with --target, and packs with no kinds add no rows.
	do
		local kindsTargetDir = `{base}/kinds-target`
		local installedLib = `{kindsTargetDir}/.limen/local/packs/kind-lib`
		write(`{installedLib}/pack.json`, {
			id = "kind-lib",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				["base-doc"] = "kinds/base-doc.json",
			},
		})
		write(`{installedLib}/kinds/base-doc.json`, {
			version = "0.1.0",
			description = "Base document kind from seated library.",
			key = "code",
			status = { "lune", "run", "{pack}/status.luau", "{document}", "{index}" },
			import = { "lune", "run", "{pack}/import.luau", "{source}", "{output}" },
			schema = {
				type = "object",
				required = { "code", "title" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})
		local libSha = schema.install.hashTree(installedLib)
		local libSource = schema.install.normalizeSource(`{base}/src-kind-lib`)
		write(`{kindsTargetDir}/.limen/limen.lock`, {
			version = 1,
			packs = {
				["kind-lib"] = {
					id = "kind-lib",
					version = "0.1.0",
					source = libSource,
					commit = "0123456789abcdef0123456789abcdef01234567",
					sha256 = libSha,
				},
			},
		})

		local localKindsPack = `{kindsTargetDir}/.limen/packs/kind-app`
		write(`{localKindsPack}/pack.json`, {
			id = "kind-app",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				["child-doc"] = "kinds/child-doc.json",
				["local-note"] = "kinds/local-note.json",
			},
		})
		write(`{localKindsPack}/kinds/child-doc.json`, {
			version = "0.2.0",
			extends = "kind-lib/base-doc@0.1.0",
			description = "Specialized child kind extending seated base.",
			schema = {
				type = "object",
				required = { "code", "title", "tag" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					tag = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
				{ heading = "Details", required = false },
			},
		})
		write(`{localKindsPack}/kinds/local-note.json`, {
			version = "0.3.0",
			description = "Standalone note with its own key and status plug.",
			key = "slug",
			status = { "lune", "run", "{pack}/note-status.luau", "{document}", "{index}" },
			schema = {
				type = "object",
				required = { "slug" },
				additionalProperties = false,
				properties = {
					slug = { type = "string", minLength = 1 },
				},
			},
			sections = runtime.jsonArray({}),
		})

		local kindlessDir = `{base}/kindless-packs/empty-pack`
		write(`{kindlessDir}/pack.json`, {
			id = "empty-pack",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
		})

		write(`{kindsTargetDir}/.limen/limen.json`, {
			id = "kinds-target",
			pack = "./packs/kind-app",
			sources = {
				["kind-lib"] = libSource,
			},
			seats = {
				["kind-lib"] = {
					version = "0.1.0",
					settings = {},
				},
			},
		})

		local cliKindsJson = runLimen({
			"catalog",
			"--packs",
			`{base}/kindless-packs`,
			"--target",
			kindsTargetDir,
			"--format",
			"json",
		})
		local cliKindsMd = runLimen({
			"catalog",
			"--packs",
			`{base}/kindless-packs`,
			"--target",
			kindsTargetDir,
			"--format",
			"markdown",
		})

		local okDec, decodedKinds = pcall(runtime.jsonDecode, cliKindsJson.stdout)
		local kindsDoc = if okDec and typeof(decodedKinds) == "table" then decodedKinds :: schema.Catalog else nil
		local kindsSchemaIssues: { string }? = nil
		local kindsSchemaErrs: { string } = { "decode failed" }
		local kindsLuauVal: schema.Catalog? = nil
		local kindsLuauIssues: { string } = { "decode failed" }
		if kindsDoc then
			kindsSchemaIssues, kindsSchemaErrs = schema.checker.check(catalogSchema, kindsDoc, {
				root = "catalog",
				glossary = glossary,
				schemas = schemasLoaded,
			})
			kindsLuauVal, kindsLuauIssues = schema.validate.catalog(kindsDoc)
		end

		local kindIds: { string } = {}
		for _, entry in if kindsDoc then kindsDoc.kinds else {} do
			table.insert(kindIds, entry.id)
		end
		local childKind = if kindsDoc then findKind(kindsDoc.kinds, "kind-app/child-doc") else nil
		local noteKind = if kindsDoc then findKind(kindsDoc.kinds, "kind-app/local-note") else nil
		local baseKind = if kindsDoc then findKind(kindsDoc.kinds, "kind-lib/base-doc") else nil
		local emptyPackInCatalog = if kindsDoc then findPacks(kindsDoc.packs, "empty-pack")[1] else nil

		local jsonKindsOk = cliKindsJson.ok
			and okDec
			and #kindsSchemaErrs == 0
			and kindsSchemaIssues ~= nil
			and #kindsSchemaIssues == 0
			and kindsLuauVal ~= nil
			and #kindsLuauIssues == 0
			and emptyPackInCatalog ~= nil
			and table.concat(kindIds, ",") == "kind-app/child-doc,kind-app/local-note,kind-lib/base-doc"
			and childKind ~= nil
			and childKind.version == "0.2.0"
			and childKind.extends == "kind-lib/base-doc@0.1.0"
			and childKind.key ~= nil
			and childKind.key.field == "code"
			and childKind.key.inherited == true
			and childKind.plugs.status == "inherited"
			and childKind.plugs.import == "inherited"
			and childKind.description == "Specialized child kind extending seated base."
			and noteKind ~= nil
			and noteKind.version == "0.3.0"
			and noteKind.extends == nil
			and noteKind.key ~= nil
			and noteKind.key.field == "slug"
			and noteKind.key.inherited == false
			and noteKind.plugs.status == "declared"
			and noteKind.plugs.import == nil
			and noteKind.description == "Standalone note with its own key and status plug."
			and baseKind ~= nil
			and baseKind.version == "0.1.0"
			and baseKind.extends == nil
			and baseKind.key ~= nil
			and baseKind.key.field == "code"
			and baseKind.key.inherited == false
			and baseKind.plugs.status == "declared"
			and baseKind.plugs.import == "declared"
			and baseKind.description == "Base document kind from seated library."

		report(
			jsonKindsOk,
			"JSON kinds array lists sorted cross-pack kinds with resolved inherited key and plugs, validates against bumped schema, and adds no rows for kindless packs",
			`ids={table.concat(kindIds, ",")}; schema={joined(kindsSchemaIssues)}; luau={joined(kindsLuauIssues)}`
		)

		local md = cliKindsMd.stdout
		local packsPos = string.find(md, "## Packs", 1, true)
		local kindsPos = string.find(md, "## Kinds", 1, true)
		local matrixPos = string.find(md, "## Matrix", 1, true)
		local kindsSection = if kindsPos and matrixPos then string.sub(md, kindsPos, matrixPos - 1) else ""
		local rowChild = "| `kind-app/child-doc` | 0.2.0 | `code` (inherited) | `kind-lib/base-doc@0.1.0` | `status` (inherited), `import` (inherited) | Specialized child kind extending seated base. |"
		local rowNote = "| `kind-app/local-note` | 0.3.0 | `slug` |  | `status` | Standalone note with its own key and status plug. |"
		local rowBase = "| `kind-lib/base-doc` | 0.1.0 | `code` |  | `status`, `import` | Base document kind from seated library. |"
		local childPos = string.find(kindsSection, rowChild, 1, true)
		local notePos = string.find(kindsSection, rowNote, 1, true)
		local basePos = string.find(kindsSection, rowBase, 1, true)

		report(
			cliKindsMd.ok
				and packsPos ~= nil
				and kindsPos ~= nil
				and matrixPos ~= nil
				and packsPos < kindsPos
				and kindsPos < matrixPos
				and childPos ~= nil
				and notePos ~= nil
				and basePos ~= nil
				and childPos < notePos
				and notePos < basePos
				and string.find(kindsSection, "empty-pack", 1, true) == nil,
			"Markdown Kinds section appears after Packs with sorted rows, inherited key and plugs marked inherited, descriptions, and no rows for kindless packs",
			`exit={cliKindsMd.code}; section={kindsSection}`
		)

		-- Also verify cross-pack inheritance without --target (via --packs) and direct plug override.
		local packsOnlyDir = `{base}/packs-only-kinds`
		write(`{packsOnlyDir}/parent-pack/pack.json`, {
			id = "parent-pack",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { item = "kinds/item.json" },
		})
		write(`{packsOnlyDir}/parent-pack/kinds/item.json`, {
			version = "0.1.0",
			description = "Parent item.",
			key = "id",
			status = { "echo", "status" },
			import = { "echo", "import" },
			schema = { type = "object", properties = { id = { type = "string" } } },
			sections = runtime.jsonArray({}),
		})
		write(`{packsOnlyDir}/child-pack/pack.json`, {
			id = "child-pack",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { ["special-item"] = "kinds/special-item.json" },
		})
		write(`{packsOnlyDir}/child-pack/kinds/special-item.json`, {
			version = "0.1.0",
			extends = "parent-pack/item@0.1.0",
			description = "Overrides import while inheriting key and status.",
			import = { "echo", "custom-import" },
			schema = { type = "object", properties = { id = { type = "string" } } },
			sections = runtime.jsonArray({}),
		})
		write(`{packsOnlyDir}/no-kinds/pack.json`, {
			id = "no-kinds",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
		})

		local packsOnlyDoc, packsOnlyErrs = catalog.build({
			root = ROOT,
			bundled = false,
			packs = { packsOnlyDir },
		})
		local special = if packsOnlyDoc then findKind(packsOnlyDoc.kinds, "child-pack/special-item") else nil
		local parent = if packsOnlyDoc then findKind(packsOnlyDoc.kinds, "parent-pack/item") else nil
		local packsOnlyMd = if packsOnlyDoc then catalog.renderMarkdown(packsOnlyDoc) else ""
		report(
			packsOnlyDoc ~= nil
				and #packsOnlyErrs == 0
				and #packsOnlyDoc.kinds == 2
				and special ~= nil
				and special.key ~= nil
				and special.key.field == "id"
				and special.key.inherited == true
				and special.plugs.status == "inherited"
				and special.plugs.import == "declared"
				and parent ~= nil
				and parent.key ~= nil
				and parent.key.inherited == false
				and string.find(packsOnlyMd, "| `child-pack/special-item` | 0.1.0 | `id` (inherited) | `parent-pack/item@0.1.0` | `status` (inherited), `import` | Overrides import while inheriting key and status. |", 1, true) ~= nil
				and string.find(packsOnlyMd, "no-kinds/", 1, true) == nil,
			"non-target --packs catalog resolves cross-pack inherited key/plugs and marks direct plug overrides as declared",
			`errs={joined(packsOnlyErrs)}; count={if packsOnlyDoc then #packsOnlyDoc.kinds else -1}`
		)
	end

	-- 5. CLI argument validation: invalid --format or unknown flag exits 2.
	do
		local badFmt = runLimen({ "catalog", "--format", "yaml" })
		local badFlag = runLimen({ "catalog", "--unknown" })
		report(
			badFmt.code == 2 and badFlag.code == 2,
			"limen catalog refuses unknown formats and flags with exit code 2",
			`badFmt={badFmt.code}; badFlag={badFlag.code}`
		)
	end

	workspace.remove(runtime, base)
end
