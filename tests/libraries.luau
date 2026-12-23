--!strict
-- Pack libraries: `@<library>` sources holding one pack per top-level folder
-- (`<pack>/pack.json`), released by subfolder tags `<pack>/vX.Y.Z`, installed
-- under `.limen/local/packs/@<library>/<pack>/` with commit and tag in
-- `.limen/limen.lock`, seated under `.limen/seats/@<library>/<pack>/`, cross-pack
-- kind specialization (`@<library>/<pack>/<kind>`), bare pack name resolution
-- and ambiguity errors across CLI commands, refusal of flat ids in libraries
-- and of the reserved `@limen` library name, and byte-for-byte preservation of
-- existing flat-source installs.
--
-- Run from tests/run or tests/only libraries.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local git = fixtures.git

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

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function limen(args: { string }, cwd: string?, extraEnv: { [string]: string }?): runtime.RunResult
	local argv = { "run", `{ROOT}/limen.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	local env: { [string]: string } = { LIMEN_PERSON = "" }
	if extraEnv then
		for k, v in extraEnv do
			env[k] = v
		end
	end
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = env })
end

local function initRepo(dir: string)
	workspace.makeDirs(runtime :: any, dir)
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })
end

local function commitAll(repo: string, message: string): string
	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", message })
	return trim(git(repo, { "rev-parse", "HEAD" }).stdout)
end

local function noteKindDef(version: string, desc: string): { [string]: any }
	return {
		version = version,
		description = desc,
		key = "id",
		schema = {
			type = "object",
			required = { "id", "title" },
			additionalProperties = false,
			properties = {
				id = { type = "string", minLength = 1 },
				title = { type = "string", minLength = 1 },
			},
		},
		sections = {
			{ heading = "Summary", required = true },
		},
	}
end

-- Fixture git library holding packs `a` and `b` tagged `a/v1.0.0`, `a/v1.1.0`,
-- `b/v2.0.0`, plus a plain `v1.0.0` tag, a `v3.0.0` tag, a same-commit pair
-- (`a/v1.1.0` + `b/v2.1.0`), and a bad tag `a/v1.2.0` whose manifest declares
-- the flat id `a` instead of `@lib/a`.
local function buildLibraryRepo(dir: string, libName: string): { a100: string, a110: string, b200: string }
	initRepo(dir)

	-- Commit 1: pack a at 1.0.0 (tagged a/v1.0.0 and also plain v1.0.0 / v3.0.0).
	write(`{dir}/a/pack.json`, {
		id = `@{libName}/a`,
		version = "1.0.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		kinds = { note = "kinds/note.json" },
		guides = {
			{ id = "a-guide", path = "guides/a.md", claim = "Follow pack a 1.0.0." },
		},
	})
	write(`{dir}/a/guides/a.md`, "# Pack A\n\nVersion 1.0.0.\n")
	write(`{dir}/a/kinds/note.json`, noteKindDef("1.0.0", `Note kind from @{libName}/a 1.0.0.`))
	local a100 = commitAll(dir, `feat: release @{libName}/a 1.0.0`)
	git(dir, { "tag", "a/v1.0.0" })
	-- Plain v1.0.0 and v3.0.0 tags must never satisfy a library pack.
	git(dir, { "tag", "v1.0.0" })
	git(dir, { "tag", "v3.0.0" })

	-- Commit 2: pack b at 2.0.0 (tagged b/v2.0.0), extending @<lib>/a@1.0.0.
	write(`{dir}/b/pack.json`, {
		id = `@{libName}/b`,
		version = "2.0.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		kinds = { card = "kinds/card.json" },
	})
	write(`{dir}/b/kinds/card.json`, {
		version = "2.0.0",
		description = `Card kind from @{libName}/b 2.0.0.`,
		key = "code",
		references = {
			note = { kind = `@{libName}/a/note` },
		},
		schema = {
			type = "object",
			required = { "code", "title" },
			additionalProperties = false,
			properties = {
				code = { type = "string", minLength = 1 },
				title = { type = "string", minLength = 1 },
				note = { type = "string", minLength = 1 },
			},
		},
		sections = {
			{ heading = "Summary", required = true },
		},
	})
	local b200 = commitAll(dir, `feat: release @{libName}/b 2.0.0`)
	git(dir, { "tag", "b/v2.0.0" })

	-- Commit 3: pack a at 1.1.0 (tagged a/v1.1.0) and pack b at 2.1.0 (tagged b/v2.1.0 on same commit).
	write(`{dir}/a/pack.json`, {
		id = `@{libName}/a`,
		version = "1.1.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		kinds = { note = "kinds/note.json" },
		guides = {
			{ id = "a-guide", path = "guides/a.md", claim = "Follow pack a 1.1.0." },
		},
	})
	write(`{dir}/a/guides/a.md`, "# Pack A\n\nVersion 1.1.0.\n")
	write(`{dir}/a/kinds/note.json`, noteKindDef("1.0.0", `Note kind from @{libName}/a 1.1.0.`))
	write(`{dir}/b/pack.json`, {
		id = `@{libName}/b`,
		version = "2.1.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		kinds = { card = "kinds/card.json" },
	})
	local a110 = commitAll(dir, `feat: release @{libName}/a 1.1.0 and @{libName}/b 2.1.0`)
	git(dir, { "tag", "a/v1.1.0" })
	git(dir, { "tag", "b/v2.1.0" })

	-- Commit 4: tag a/v1.2.0 declares flat id `a` instead of `@<lib>/a` (must be refused).
	write(`{dir}/a/pack.json`, {
		id = "a",
		version = "1.2.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
	})
	commitAll(dir, "chore: flat id in library folder")
	git(dir, { "tag", "a/v1.2.0" })

	-- Commit 5: tag v3.0.0-only version 3.0.0 with no a/v3.0.0 tag.
	write(`{dir}/a/pack.json`, {
		id = `@{libName}/a`,
		version = "3.0.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
	})
	commitAll(dir, "chore: plain v3.0.0 only")
	git(dir, { "tag", "-f", "v3.0.0" })

	return { a100 = a100, a110 = a110, b200 = b200 }
end

local function writeProjectRepo(repo: string)
	write(`{repo}/src/app.txt`, "hello\n")
	write(`{repo}/docs/guide.md`, "# Guide\n")
	initRepo(repo)
	commitAll(repo, "feat: add sample project")
	write(`{repo}/.git/info/exclude`, ".limen/\n.artifacts/\nlegacy/\n")
end

local function writeLocalPack(repo: string, extendsNote: boolean)
	local packDir = `{repo}/.limen/packs/sample`
	local manifest: { [string]: any } = {
		id = "sample",
		version = "0.1.0",
		extends = { "base@0.2.0" },
		roles = { "roles/engineer.json", "roles/technical-writer.json" },
	}
	if extendsNote then
		manifest.kinds = { ["local-note"] = "kinds/local-note.json" }
	end
	write(`{packDir}/pack.json`, manifest)
	write(`{packDir}/roles/engineer.json`, {
		id = "engineer",
		owns = { sample = { "src/**" } },
		reads = { targets = { sample = { "src/**", "docs/**" } }, pack = { "roles/engineer.json" } },
	})
	write(`{packDir}/roles/technical-writer.json`, {
		id = "technical-writer",
		owns = { sample = { "docs/**" } },
		reads = { targets = { sample = { "docs/**" } }, pack = { "roles/technical-writer.json" } },
		forbids = { paths = { sample = { "src/**" } }, vocabulary = runtime.jsonArray({}) },
		exposes = { sample = { "docs/**" } },
	})
	if extendsNote then
		write(`{packDir}/kinds/local-note.json`, {
			version = "0.1.0",
			extends = "@lib/a/note@1.0.0",
			description = "Local specialization of @lib/a/note.",
			schema = {
				type = "object",
				required = { "id", "title", "tag" },
				additionalProperties = false,
				properties = {
					id = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					tag = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
				{ heading = "Context", required = false },
			},
		})
	end
end

return function(report: Report)
	local base = scratch("libraries")
	local emptyLimenHome = `{base}/limen-home`
	workspace.makeDirs(runtime :: any, emptyLimenHome)
	local glossary = schema.load.glossary(`{ROOT}/schemas`) :: { [string]: any }
	local schemasLoaded = schema.load.schemas(`{ROOT}/schemas`) :: { [string]: { [string]: any } }

	local okRun, errRun = pcall(function()
		local libRepo = `{base}/repos/lib`
		local otherLibRepo = `{base}/repos/other`
		local commits = buildLibraryRepo(libRepo, "lib")
		local otherCommits = buildLibraryRepo(otherLibRepo, "other")

		-- 1. Seat @lib/a@1.0.0 and @lib/b@2.0.0: install both from one library
		--    at different commits, locked by commit with their subfolder tags,
		--    landed under .limen/local/packs/@lib/a and .limen/local/packs/@lib/b.
		local repo = `{base}/project-one`
		writeProjectRepo(repo)
		writeLocalPack(repo, true)
		local libRelSource = "../../repos/lib"
		write(`{repo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["@lib"] = libRelSource,
			},
			seats = {
				["@lib/b"] = { version = "2.0.0", settings = {} },
				["@lib/a"] = { version = "1.0.0", settings = {} },
			},
		})

		local inst1 = limen({ "install", repo })
		local lockFile = `{repo}/.limen/limen.lock`
		local lockRaw1 = if runtime.isFile(lockFile) then runtime.readFile(lockFile) else ""
		local lockData1 = if lockRaw1 ~= "" then runtime.jsonDecode(lockRaw1) :: any else nil
		local entryA = if lockData1 and typeof(lockData1.packs) == "table" then lockData1.packs["@lib/a"] else nil
		local entryB = if lockData1 and typeof(lockData1.packs) == "table" then lockData1.packs["@lib/b"] else nil
		local dirA = `{repo}/.limen/local/packs/@lib/a`
		local dirB = `{repo}/.limen/local/packs/@lib/b`

		report(
			inst1.ok
				and runtime.isFile(`{dirA}/pack.json`)
				and runtime.isFile(`{dirB}/pack.json`)
				and not runtime.isDir(`{dirA}/.git`)
				and not runtime.isDir(`{dirB}/.git`)
				and not runtime.isDir(`{dirA}/b`)
				and not runtime.isDir(`{dirB}/a`)
				and entryA ~= nil
				and entryA.id == "@lib/a"
				and entryA.version == "1.0.0"
				and entryA.source == libRelSource
				and entryA.tag == "a/v1.0.0"
				and entryA.commit == commits.a100
				and entryA.sha256 == schema.install.hashTree(dirA)
				and entryB ~= nil
				and entryB.id == "@lib/b"
				and entryB.version == "2.0.0"
				and entryB.source == libRelSource
				and entryB.tag == "b/v2.0.0"
				and entryB.commit == commits.b200
				and entryB.sha256 == schema.install.hashTree(dirB)
				and contains(runtime.readFile(`{dirA}/guides/a.md`), "Version 1.0.0."),
			"seating @lib/a@1.0.0 and @lib/b@2.0.0 installs both under .limen/local/packs/@lib/<pack> locked by commit and tag",
			`ok={tostring(inst1.ok)}; a={tostring(entryA and entryA.commit)}:{tostring(entryA and entryA.tag)}; b={tostring(entryB and entryB.commit)}:{tostring(entryB and entryB.tag)}; out={trim(inst1.stdout .. inst1.stderr)}`
		)

		-- Determinism: reverse seat order produces identical limen.lock bytes.
		local repoRev = `{base}/project-rev`
		writeProjectRepo(repoRev)
		writeLocalPack(repoRev, true)
		write(`{repoRev}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["@lib"] = libRelSource,
			},
			seats = {
				["@lib/a"] = { version = "1.0.0", settings = {} },
				["@lib/b"] = { version = "2.0.0", settings = {} },
			},
		})
		local instRev = limen({ "install", repoRev })
		local lockRawRev = if runtime.isFile(`{repoRev}/.limen/limen.lock`) then runtime.readFile(`{repoRev}/.limen/limen.lock`) else ""
		report(
			instRev.ok and lockRaw1 ~= "" and lockRaw1 == lockRawRev,
			"limen.lock bytes stay deterministic regardless of seat order",
			`instRev={tostring(instRev.ok)}; same={tostring(lockRaw1 == lockRawRev)}`
		)

		-- 2. Kind @lib/a/note extended by local kind validates, and seat folder
		--    .limen/seats/@lib/a/ holds documents validated by `limen docs check`.
		local valTarget = limen({ "validate", repo })
		write(
			`{repo}/.limen/seats/@lib/a/notes/n1.md`,
			"---\nkind: @lib/a/note\nversion: 1.0.0\nid: note-1\ntitle: First Note\n---\n\n## Summary\n\nBody.\n"
		)
		write(
			`{repo}/.limen/seats/@lib/a/notes/n2.md`,
			"---\nkind: sample/local-note\nversion: 0.1.0\nid: note-2\ntitle: Specialized Note\ntag: extra\n---\n\n## Summary\n\nSpecialized.\n"
		)
		write(
			`{repo}/.limen/seats/@lib/b/cards/c1.md`,
			"---\nkind: @lib/b/card\nversion: 2.0.0\ncode: card-1\ntitle: Card referencing note\nnote: note-2\n---\n\n## Summary\n\nReferences specialized descendant.\n"
		)
		local checkDocs = limen({ "docs", "check", repo }, ROOT, { LIMEN_HOME = emptyLimenHome })
		local listBareKind = limen({ "docs", "list", repo, "--kind", "a/note" }, ROOT, { LIMEN_HOME = emptyLimenHome })
		local listQualKind = limen({ "docs", "list", repo, "--kind", "@lib/a/note" }, ROOT, { LIMEN_HOME = emptyLimenHome })
		local listJsonRes = limen({ "docs", "list", repo, "--format", "json" }, ROOT, { LIMEN_HOME = emptyLimenHome })
		local okListDec, listJson = pcall(runtime.jsonDecode, listJsonRes.stdout)
		local docsSchemaIssues = if okListDec and typeof(listJson) == "table"
			then schema.checker.check(schemasLoaded["documents.json"], listJson, {
				root = "documents",
				glossary = glossary,
				schemas = schemasLoaded,
			})
			else { "decode failed" }
		report(
			valTarget.ok
				and checkDocs.ok
				and contains(checkDocs.stdout, "3 document(s) checked")
				and listBareKind.ok
				and listQualKind.ok
				and listBareKind.stdout == listQualKind.stdout
				and contains(listBareKind.stdout, "@lib/a/notes/n1.md")
				and contains(listBareKind.stdout, "@lib/a/notes/n2.md")
				and contains(listBareKind.stdout, "extends @lib/a/note")
				and listJsonRes.ok
				and docsSchemaIssues ~= nil
				and #docsSchemaIssues == 0,
			"local kind extending @lib/a/note validates and seat folder .limen/seats/@lib/a/ passes limen docs check and list",
			`val={tostring(valTarget.ok)}; check={trim(checkDocs.stdout .. checkDocs.stderr)}; list={trim(listBareKind.stdout)}`
		)

		-- Catalog with --target and --pack (bare name `a` and qualified `@lib/a`) validates against bumped catalog schema.
		local catBare = limen({ "catalog", "--target", repo, "--pack", "a", "--format", "json" })
		local catQual = limen({ "catalog", "--target", repo, "--pack", "@lib/a", "--format", "json" })
		local okCatDec, catDoc = pcall(runtime.jsonDecode, catBare.stdout)
		local catSchemaIssues = if okCatDec and typeof(catDoc) == "table"
			then schema.checker.check(schemasLoaded["catalog.json"], catDoc, {
				root = "catalog",
				glossary = glossary,
				schemas = schemasLoaded,
			})
			else { "decode failed" }
		local catLuau: schema.Catalog? = nil
		local catLuauIssues: { string } = { "decode failed" }
		if okCatDec and typeof(catDoc) == "table" then
			catLuau, catLuauIssues = schema.validate.catalog(catDoc)
		end
		report(
			catBare.ok
				and catQual.ok
				and catBare.stdout == catQual.stdout
				and catSchemaIssues ~= nil
				and #catSchemaIssues == 0
				and catLuau ~= nil
				and #catLuauIssues == 0
				and #catLuau.packs == 1
				and catLuau.packs[1].id == "@lib/a"
				and #catLuau.kinds == 1
				and catLuau.kinds[1].id == "@lib/a/note",
			"catalog --pack resolves bare pack name `a` to `@lib/a` and validates against catalog schema",
			`bareOk={tostring(catBare.ok)}; schema={table.concat(catSchemaIssues or {}, "; ")}; luau={table.concat(catLuauIssues, "; ")}`
		)

		-- 3. `docs import --as a/note` resolves the bare pack name when one `a` pack is active.
		write(
			`{repo}/legacy/imported-one.md`,
			"---\nid: imp-1\ntitle: Legacy Note\n---\n\n## Summary\n\nImported from legacy.\n"
		)
		local impOne = limen({ "docs", "import", repo, "legacy", "--as", "a/note" }, ROOT, { LIMEN_HOME = emptyLimenHome })
		local impDest = `{repo}/.limen/seats/@lib/a/imported-one.md`
		local impContent = if runtime.isFile(impDest) then runtime.readFile(impDest) else ""
		local checkAfterImp = limen({ "docs", "check", repo }, ROOT, { LIMEN_HOME = emptyLimenHome })
		report(
			impOne.ok
				and runtime.isFile(impDest)
				and contains(impContent, "kind: @lib/a/note")
				and contains(impOne.stdout, "import @lib/a/note into @lib/a: 1 written, 0 failed, 0 skipped")
				and checkAfterImp.ok,
			"docs import --as a/note resolves bare pack name to @lib/a/note and writes into .limen/seats/@lib/a/",
			`ok={tostring(impOne.ok)}; out={trim(impOne.stdout .. impOne.stderr)}`
		)

		-- 4. With two `a` packs active (@lib/a and @other/a), `docs import --as a/note`,
		--    `docs list --kind a/note`, and `catalog --pack a` fail listing both qualified candidates.
		local repoTwo = `{base}/project-two`
		writeProjectRepo(repoTwo)
		writeLocalPack(repoTwo, false)
		write(`{repoTwo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["@lib"] = "../../repos/lib",
				["@other"] = "../../repos/other",
			},
			seats = {
				["@lib/a"] = { version = "1.0.0", settings = {} },
				["@other/a"] = { version = "1.0.0", settings = {} },
			},
		})
		write(
			`{repoTwo}/legacy/ambig.md`,
			"---\nid: amb-1\ntitle: Ambiguous\n---\n\n## Summary\n\nBody.\n"
		)
		local instTwo = limen({ "install", repoTwo })
		local impAmbig = limen({ "docs", "import", repoTwo, "legacy", "--as", "a/note" }, ROOT, { LIMEN_HOME = emptyLimenHome })
		local impAmbigOut = trim(impAmbig.stdout .. impAmbig.stderr)
		local listAmbig = limen({ "docs", "list", repoTwo, "--kind", "a/note" }, ROOT, { LIMEN_HOME = emptyLimenHome })
		local listAmbigOut = trim(listAmbig.stdout .. listAmbig.stderr)
		local catAmbig = limen({ "catalog", "--target", repoTwo, "--pack", "a" })
		local catAmbigOut = trim(catAmbig.stdout .. catAmbig.stderr)
		-- Qualified form still succeeds when two `a` packs are active.
		local impDisambig = limen({ "docs", "import", repoTwo, "legacy", "--as", "@other/a/note" }, ROOT, { LIMEN_HOME = emptyLimenHome })
		report(
			instTwo.ok
				and not impAmbig.ok
				and contains(impAmbigOut, "@lib/a/note")
				and contains(impAmbigOut, "@other/a/note")
				and not listAmbig.ok
				and contains(listAmbigOut, "@lib/a/note")
				and contains(listAmbigOut, "@other/a/note")
				and not catAmbig.ok
				and contains(catAmbigOut, "@lib/a")
				and contains(catAmbigOut, "@other/a")
				and impDisambig.ok
				and runtime.isFile(`{repoTwo}/.limen/seats/@other/a/ambig.md`),
			"with two `a` packs active, bare `a/note` and `--pack a` fail listing both qualified candidates while qualified id succeeds",
			`imp={impAmbigOut}; list={listAmbigOut}; cat={catAmbigOut}; disambig={tostring(impDisambig.ok)}`
		)

		-- 5. Pinning @lib/a@1.1.0 installs the other commit (and works with @lib/b@2.1.0 sharing that commit).
		write(`{repo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["@lib"] = libRelSource,
			},
			seats = {
				["@lib/a"] = { version = "1.1.0", settings = {} },
				["@lib/b"] = { version = "2.0.0", settings = {} },
			},
		})
		local staleVal = limen({ "validate", repo })
		local inst110 = limen({ "install", repo })
		local val110 = limen({ "validate", repo })
		local lock110 = runtime.jsonDecode(runtime.readFile(lockFile)) :: any
		report(
			not staleVal.ok
				and contains(staleVal.stdout .. staleVal.stderr, "limen install")
				and inst110.ok
				and val110.ok
				and lock110.packs["@lib/a"].commit == commits.a110
				and lock110.packs["@lib/a"].tag == "a/v1.1.0"
				and lock110.packs["@lib/b"].commit == commits.b200
				and lock110.packs["@lib/b"].tag == "b/v2.0.0"
				and contains(runtime.readFile(`{dirA}/guides/a.md`), "Version 1.1.0."),
			"pinning @lib/a@1.1.0 refuses until reinstalled, then installs commit a110 while keeping @lib/b at b200",
			`inst={tostring(inst110.ok)}; val={tostring(val110.ok)}; commitA={tostring(lock110.packs["@lib/a"].commit)}`
		)

		-- Same-commit pair (@lib/a@1.1.0 and @lib/b@2.1.0) also installs cleanly sharing one clone.
		write(`{repo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["@lib"] = libRelSource,
			},
			seats = {
				["@lib/a"] = { version = "1.1.0", settings = {} },
				["@lib/b"] = { version = "2.1.0", settings = {} },
			},
		})
		local instShared = limen({ "install", repo })
		local lockShared = runtime.jsonDecode(runtime.readFile(lockFile)) :: any
		report(
			instShared.ok
				and lockShared.packs["@lib/a"].commit == commits.a110
				and lockShared.packs["@lib/b"].commit == commits.a110
				and lockShared.packs["@lib/b"].tag == "b/v2.1.0",
			"two packs from one library tagged on the same commit install cleanly sharing one clone",
			`ok={tostring(instShared.ok)}; bCommit={tostring(lockShared.packs["@lib/b"] and lockShared.packs["@lib/b"].commit)}`
		)

		-- 6. Plain `v3.0.0` tag and another folder's `b/v2.0.0` tag never satisfy `@lib/a`.
		local lockBeforeNeg = runtime.readFile(lockFile)
		write(`{repo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = { ["@lib"] = libRelSource },
			seats = { ["@lib/a"] = { version = "3.0.0", settings = {} } },
		})
		local plainTagRes = limen({ "install", repo })
		local plainTagOut = trim(plainTagRes.stdout .. plainTagRes.stderr)

		write(`{repo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = { ["@lib"] = libRelSource },
			seats = { ["@lib/a"] = { version = "2.0.0", settings = {} } },
		})
		local otherFolderTagRes = limen({ "install", repo })
		local otherFolderTagOut = trim(otherFolderTagRes.stdout .. otherFolderTagRes.stderr)
		report(
			not plainTagRes.ok
				and contains(plainTagOut, "a/v3.0.0")
				and not otherFolderTagRes.ok
				and contains(otherFolderTagOut, "a/v2.0.0")
				and runtime.readFile(lockFile) == lockBeforeNeg,
			"plain v3.0.0 tag and sibling b/v2.0.0 tag never satisfy @lib/a and leave existing lock untouched",
			`plain={plainTagOut}; sibling={otherFolderTagOut}`
		)

		-- 7. A manifest declaring flat id `a` inside a library folder is refused.
		write(`{repo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = { ["@lib"] = libRelSource },
			seats = { ["@lib/a"] = { version = "1.2.0", settings = {} } },
		})
		local flatIdRes = limen({ "install", repo })
		local flatIdOut = trim(flatIdRes.stdout .. flatIdRes.stderr)
		report(
			not flatIdRes.ok
				and contains(flatIdOut, "a/v1.2.0")
				and contains(flatIdOut, "a@1.2.0")
				and runtime.readFile(lockFile) == lockBeforeNeg,
			"a library manifest declaring the flat id `a` instead of `@lib/a` is refused",
			flatIdOut
		)

		-- 8. A library named `limen` is refused in target sources, target pack, seats, pack manifest, and kind refs.
		local limenLibTarget = {
			id = "bad",
			pack = "base@0.2.0",
			sources = { ["@limen"] = libRelSource },
		}
		local _, targetSrcIssues = schema.validate.target(limenLibTarget)
		local targetSrcSchemaIssues = schema.checker.check(schemasLoaded["target.json"], limenLibTarget, {
			root = "target",
			glossary = glossary,
			schemas = schemasLoaded,
		})
		local _, targetSeatIssues = schema.validate.target({
			id = "bad",
			pack = "base@0.2.0",
			seats = { ["@limen/a"] = { version = "1.0.0", settings = {} } },
		})
		local _, packIdIssues = schema.validate.pack({
			id = "@limen/a",
			version = "1.0.0",
			extends = {},
			roles = {},
		})
		local _, kindExtIssues = schema.validate.kind({
			version = "1.0.0",
			extends = "@limen/a/note@1.0.0",
			schema = {},
			sections = {},
		})
		report(
			#targetSrcIssues > 0
				and targetSrcSchemaIssues ~= nil
				and #targetSrcSchemaIssues > 0
				and #targetSeatIssues > 0
				and #packIdIssues > 0
				and #kindExtIssues > 0,
			"a library named `limen` is refused across sources, seats, pack manifests, kinds, and target schema",
			`src={table.concat(targetSrcIssues, "; ")}; pack={table.concat(packIdIssues, "; ")}`
		)

		-- 9. An existing flat-source target installs byte for byte as before (no `tag` field, version 1).
		local flatPackRepo = `{base}/repos/flat-pack`
		initRepo(flatPackRepo)
		write(`{flatPackRepo}/pack.json`, {
			id = "flat-pack",
			version = "0.1.0",
			extends = { "base@0.2.0" },
			roles = runtime.jsonArray({}),
		})
		write(`{flatPackRepo}/guides/flat.md`, "# Flat\n")
		local flatCommit = commitAll(flatPackRepo, "feat: release flat-pack 0.1.0")
		git(flatPackRepo, { "tag", "v0.1.0" })

		local flatRepo = `{base}/flat-project`
		writeProjectRepo(flatRepo)
		writeLocalPack(flatRepo, false)
		write(`{flatRepo}/.limen/packs/sample/pack.json`, {
			id = "sample",
			version = "0.1.0",
			extends = { "flat-pack@0.1.0" },
			roles = { "roles/engineer.json", "roles/technical-writer.json" },
		})
		write(`{flatRepo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["flat-pack"] = "../../repos/flat-pack",
			},
		})
		local flatInst = limen({ "install", flatRepo })
		local flatVal = limen({ "validate", flatRepo })
		local flatLockBytes = runtime.readFile(`{flatRepo}/.limen/limen.lock`)
		local flatDir = `{flatRepo}/.limen/local/packs/flat-pack`
		local flatSha = schema.install.hashTree(flatDir)
		local expectedFlatLock = table.concat({
			"{",
			'\t"packs": {',
			'\t\t"flat-pack": {',
			`\t\t\t"commit": "{flatCommit}",`,
			'\t\t\t"id": "flat-pack",',
			`\t\t\t"sha256": "{flatSha}",`,
			'\t\t\t"source": "../../repos/flat-pack",',
			'\t\t\t"version": "0.1.0"',
			"\t\t}",
			"\t},",
			'\t"version": 1',
			"}",
		}, "\n") .. "\n"
		report(
			flatInst.ok
				and flatVal.ok
				and flatLockBytes == expectedFlatLock
				and not contains(flatLockBytes, '"tag"'),
			"an existing flat-source target installs byte for byte as before",
			`inst={tostring(flatInst.ok)}; val={tostring(flatVal.ok)}; exactMatch={tostring(flatLockBytes == expectedFlatLock)}`
		)

		-- Verify otherCommits was used cleanly.
		report(otherCommits.a100 ~= "", "second library fixture built cleanly", otherCommits.a100)
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "libraries test completed without error", tostring(errRun))
	end
end
