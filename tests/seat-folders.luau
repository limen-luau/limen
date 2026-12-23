--!strict
-- Seat folders for seated packs: documents under `.jig/seats/<seat-key>/` for
-- bare sourced keys and `jig/` bundled keys, seat-prefixed paths keeping
-- identical relative paths distinct across seats, seat kind ownership checks
-- (allowing specializations from any active pack), unmatched seat folder
-- failures, missing seat folder notices (passing) for packs declaring kinds,
-- two-way references between seat folders and the document root, `off` leaving
-- seat folder documents active, standalone target seat folder resolution, and
-- git-excluded `.jig/seats/` staying out of worktrees.
--
-- Run from tests/run or tests/only seat-folders.

local docs = require("@docs")
local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/+$", ""))

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/jig-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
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

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function runJig(args: { string }, env: { [string]: string }?): runtime.RunResult
	local argv = { "run", `{ROOT}/jig.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	local mergedEnv: { [string]: string } = { JIG_PERSON = "" }
	if env then
		for k, v in env do
			mergedEnv[k] = v
		end
	end
	return runtime.run(runtime.executable, argv, { cwd = ROOT, env = mergedEnv })
end

local function runDocsCmd(
	args: { string },
	jigRoot: string,
	runsDir: string
): (number, { string }, string)
	local lines: { string } = {}
	local code = docs.command(args, jigRoot, {
		cliRoot = jigRoot,
		person = false,
		runs = runsDir,
		write = function(line: string)
			table.insert(lines, line)
		end,
	})
	return code, lines, table.concat(lines, "\n")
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

local STATUS_PLUG = table.concat({
	"--!strict",
	'local runtime = require("@jig/runtime")',
	"local docPath = runtime.args[1]",
	"local indexPath = runtime.args[2]",
	"local index = runtime.jsonDecode(runtime.readFile(indexPath)) :: { [string]: any }",
	"local found: { [string]: any }? = nil",
	"for _, entry in index.documents :: { any } do",
	"\tif entry.path == docPath then",
	"\t\tfound = entry",
	"\t\tbreak",
	"\tend",
	"end",
	"if not found then",
	'\truntime.print(runtime.jsonEncode({ status = "unknown", detail = "missing from index" }))',
	"\truntime.exit(0)",
	"end",
	'local refs = if typeof(found.references) == "table" and found.references.ledger then "linked" else "unlinked"',
	'runtime.print(runtime.jsonEncode({ status = refs, detail = `indexed {docPath}` }))',
}, "\n") .. "\n"

local function installSourcedPacks(
	targetDir: string,
	base: string,
	entries: { { id: string, version: string, dir: string } }
): { [string]: string }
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
	write(`{targetDir}/.jig/jig.lock`, {
		version = 1,
		packs = lockPacks,
	})
	return sources
end

return function(report: Report)
	local base = scratch("seat-folders")
	local glossary = schema.load.glossary(`{ROOT}/schemas`) :: { [string]: any }
	local schemasLoaded = schema.load.schemas(`{ROOT}/schemas`) :: { [string]: { [string]: any } }
	local emptyRuns = `{base}/empty-runs`
	workspace.makeDirs(runtime :: any, emptyRuns)

	local okRun, errRun = pcall(function()
		-- Temporary jig root holding bundled packs `beta` (with kinds) and
		-- `quiet` (checks-only, no kinds) so `jig/beta` and `jig/quiet` resolve.
		local fakeJigRoot = `{base}/jig-root`
		local betaPack = `{fakeJigRoot}/packs/beta`
		write(`{betaPack}/pack.json`, {
			id = "beta",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				card = "kinds/card.json",
			},
		})
		write(`{betaPack}/kinds/card.json`, {
			version = "1.0.0",
			key = "code",
			references = {
				ledger = { kind = "workshop/ledger" },
			},
			schema = {
				type = "object",
				required = { "code", "title" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					ledger = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})

		local quietPack = `{fakeJigRoot}/packs/quiet`
		write(`{quietPack}/pack.json`, {
			id = "quiet",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			checks = {
				{ id = "noop", claim = "Always clean", run = { "echo", "ok" } },
			},
		})

		-- Temporary git project with `.jig/` excluded in `.git/info/exclude`.
		local projectDir = `{base}/sample-project`
		write(`{projectDir}/src/app.txt`, "hello\n")
		git(projectDir, { "init", "-q", "-b", "main" })
		git(projectDir, { "config", "user.name", "Fixture" })
		git(projectDir, { "config", "user.email", "fixture@example.invalid" })
		git(projectDir, { "add", "." })
		git(projectDir, { "commit", "-q", "-m", "chore: initial project" })
		write(`{projectDir}/.git/info/exclude`, ".jig/\ndocs-root/\n")

		-- Local pack `workshop` declaring `workshop/ledger` (referencing `alpha/item`)
		-- and `workshop/custom-item` (specializing `alpha/item@1.0.0`).
		local localPack = `{projectDir}/.jig/packs/workshop`
		write(`{localPack}/pack.json`, {
			id = "workshop",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				ledger = "kinds/ledger.json",
				["custom-item"] = "kinds/custom-item.json",
			},
		})
		write(`{localPack}/kinds/ledger.json`, {
			version = "1.0.0",
			key = "id",
			references = {
				item = { kind = "alpha/item" },
				card = { kind = "beta/card" },
			},
			schema = {
				type = "object",
				required = { "id", "title" },
				additionalProperties = false,
				properties = {
					id = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					item = { type = "string", minLength = 1 },
					card = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})
		write(`{localPack}/kinds/custom-item.json`, {
			version = "1.0.0",
			extends = "alpha/item@1.0.0",
			schema = {
				type = "object",
				required = { "code", "title", "tier" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					ledger = { type = "string", minLength = 1 },
					tier = { type = "string", enum = { "standard", "priority" } },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
				{ heading = "Detail", required = true },
			},
		})

		-- Bare sourced seat `alpha` declaring `alpha/item` + a guide and check
		-- switched off via `off` (verifying `off` never switches off seat documents).
		local alphaPack = `{projectDir}/.jig/local/packs/alpha`
		write(`{alphaPack}/pack.json`, {
			id = "alpha",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			guides = {
				{ id = "alpha-guide", path = "guides/alpha.md", claim = "Alpha guide" },
			},
			checks = {
				{ id = "alpha-check", claim = "Alpha check", run = { "echo", "ok" } },
			},
			kinds = {
				item = "kinds/item.json",
			},
		})
		write(`{alphaPack}/guides/alpha.md`, "# Alpha Guide\n")
		write(`{alphaPack}/status.luau`, STATUS_PLUG)
		write(`{alphaPack}/kinds/item.json`, {
			version = "1.0.0",
			key = "code",
			references = {
				ledger = { kind = "workshop/ledger" },
			},
			status = { runtime.executable, "run", "{pack}/status.luau", "{document}", "{index}" },
			schema = {
				type = "object",
				required = { "code", "title" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					ledger = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})

		-- Bare sourced seat `gamma` declaring kinds, intentionally without a seat folder.
		local gammaPack = `{projectDir}/.jig/local/packs/gamma`
		write(`{gammaPack}/pack.json`, {
			id = "gamma",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				memo = "kinds/memo.json",
			},
		})
		write(`{gammaPack}/kinds/memo.json`, {
			version = "1.0.0",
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

		local sources = installSourcedPacks(projectDir, base, {
			{ id = "alpha", version = "0.1.0", dir = alphaPack },
			{ id = "gamma", version = "0.1.0", dir = gammaPack },
		})

		write(`{projectDir}/.jig/jig.json`, {
			id = "sample-project",
			pack = "./packs/workshop",
			sources = sources,
			seats = {
				alpha = { version = "0.1.0", settings = {}, off = { "alpha-guide", "alpha-check" } },
				gamma = { version = "0.1.0", settings = {} },
				["jig/beta"] = { version = "0.1.0", settings = {} },
				["jig/quiet"] = { version = "0.1.0", settings = {} },
			},
			planning = { root = "docs-root" },
		})

		-- Root document referencing both seat documents.
		write(
			`{projectDir}/docs-root/ledgers/l1.md`,
			"---\nkind: workshop/ledger\nversion: 1.0.0\nid: led-1\ntitle: Main Ledger\nitem: a-1\ncard: b-1\n---\n\n## Summary\n\nRoot ledger.\n"
		)

		-- Bare seat `alpha` documents: `items/one.md` (referencing root ledger +
		-- relative body link to sibling) and `items/custom.md` (local specialization
		-- of `alpha/item`, allowed inside `alpha`'s seat folder).
		write(
			`{projectDir}/.jig/seats/alpha/items/one.md`,
			"---\nkind: alpha/item\nversion: 1.0.0\ncode: a-1\ntitle: Alpha Item One\nledger: led-1\n---\n\n## Summary\n\nSee [custom](custom.md).\n"
		)
		write(
			`{projectDir}/.jig/seats/alpha/items/custom.md`,
			"---\nkind: workshop/custom-item\nversion: 1.0.0\ncode: a-2\ntitle: Custom Alpha Item\nledger: led-1\ntier: priority\n---\n\n## Summary\n\nSpecialized item.\n\n## Detail\n\nAllowed in alpha seat.\n"
		)

		-- Bundled seat `jig/beta` document using the SAME relative path `items/one.md`.
		write(
			`{projectDir}/.jig/seats/jig/beta/items/one.md`,
			"---\nkind: beta/card\nversion: 1.0.0\ncode: b-1\ntitle: Beta Card One\nledger: led-1\n---\n\n## Summary\n\nCard referencing root ledger.\n"
		)

		-- 1. List (text & JSON): bare seat, `jig/` seat, specialization in seat,
		--    root document, same relative path distinct across seats, and `off`
		--    leaving seat documents active.
		local listCode, listLines, listOut = runDocsCmd({ "list", projectDir }, fakeJigRoot, emptyRuns)
		local listJsonCode, _, listJsonOut = runDocsCmd({ "list", projectDir, "--format", "json" }, fakeJigRoot, emptyRuns)
		local listDoc, listErrs = validateDocumentsJson(listJsonOut, schemasLoaded, glossary)
		local byPath: { [string]: schema.DocumentRecord } = {}
		for _, rec in if listDoc then listDoc.documents else {} do
			byPath[rec.path] = rec
		end
		local alphaRec = byPath["alpha/items/one.md"]
		local betaRec = byPath["jig/beta/items/one.md"]
		local ledgerRec = byPath["ledgers/l1.md"]
		report(
			listCode == 0
				and #listLines == 4
				and contains(listOut, "alpha/items/one.md\talpha/item\t1.0.0\tlinked\tAlpha Item One")
				and contains(listOut, "alpha/items/custom.md\tworkshop/custom-item (extends alpha/item)\t1.0.0\tlinked\tCustom Alpha Item")
				and contains(listOut, "jig/beta/items/one.md\tbeta/card\t1.0.0\tBeta Card One")
				and contains(listOut, "ledgers/l1.md\tworkshop/ledger\t1.0.0\tMain Ledger")
				and listJsonCode == 0
				and listDoc ~= nil
				and #listErrs == 0
				and alphaRec ~= nil
				and betaRec ~= nil
				and ledgerRec ~= nil
				and alphaRec.kind == "alpha/item"
				and betaRec.kind == "beta/card"
				and alphaRec.references.ledger == "ledgers/l1.md"
				and betaRec.references.ledger == "ledgers/l1.md"
				and ledgerRec.references.item == "alpha/items/one.md"
				and ledgerRec.references.card == "jig/beta/items/one.md",
			"list discovers bare and jig/ seat folders alongside root docs, keeps same relative paths distinct, and resolves references both ways",
			`code={listCode}; errs={joined(listErrs)}; out={listOut}`
		)

		-- 2. Show (text & JSON): both seats with same relative path resolve distinctly
		--    by seat-prefixed path and by checkout-relative `.jig/seats/...` path.
		local showAlphaCode, _, showAlphaOut = runDocsCmd({ "show", projectDir, "alpha/items/one.md" }, fakeJigRoot, emptyRuns)
		local showBetaCode, _, showBetaOut = runDocsCmd({ "show", projectDir, "jig/beta/items/one.md" }, fakeJigRoot, emptyRuns)
		local showRelCode, _, showRelOut = runDocsCmd({ "show", projectDir, ".jig/seats/alpha/items/one.md" }, fakeJigRoot, emptyRuns)
		local showRootCode, _, showRootOut = runDocsCmd({ "show", projectDir, "ledgers/l1.md" }, fakeJigRoot, emptyRuns)
		report(
			showAlphaCode == 0
				and contains(showAlphaOut, "path: alpha/items/one.md")
				and contains(showAlphaOut, "kind: alpha/item")
				and contains(showAlphaOut, "ledger: ledgers/l1.md")
				and contains(showAlphaOut, "status: linked (indexed alpha/items/one.md)")
				and showBetaCode == 0
				and contains(showBetaOut, "path: jig/beta/items/one.md")
				and contains(showBetaOut, "kind: beta/card")
				and contains(showBetaOut, "ledger: ledgers/l1.md")
				and showRelCode == 0
				and contains(showRelOut, "path: alpha/items/one.md")
				and showRootCode == 0
				and contains(showRootOut, "item: alpha/items/one.md")
				and contains(showRootOut, "card: jig/beta/items/one.md"),
			"show resolves seat documents distinctly by seat-prefixed or checkout-relative path and shows cross-root references",
			`alpha={showAlphaOut}; beta={showBetaOut}`
		)

		-- 3. Check passes with a notice for `gamma` (declares kinds, no folder)
		--    and no notice for `jig/quiet` (declares no kinds).
		local checkCode, _, checkOut = runDocsCmd({ "check", projectDir }, fakeJigRoot, emptyRuns)
		local checkJsonCode, _, checkJsonOut = runDocsCmd({ "check", projectDir, "--format", "json" }, fakeJigRoot, emptyRuns)
		local checkDoc, checkErrs = validateDocumentsJson(checkJsonOut, schemasLoaded, glossary)
		local gammaNoticed = false
		for _, notice in if checkDoc and checkDoc.notices then checkDoc.notices else {} do
			if contains(notice, "gamma") then
				gammaNoticed = true
			end
		end
		report(
			checkCode == 0
				and contains(checkOut, "notice:")
				and contains(checkOut, "gamma")
				and not contains(checkOut, "quiet")
				and contains(checkOut, "4 document(s) checked")
				and checkJsonCode == 0
				and checkDoc ~= nil
				and #checkErrs == 0
				and checkDoc.problems ~= nil
				and #checkDoc.problems == 0
				and gammaNoticed,
			"check passes when a seated pack with kinds has no folder, emitting a notice for it and none for a pack without kinds",
			`code={checkCode}; errs={joined(checkErrs)}; out={checkOut}`
		)

		-- 4. A document in a seat folder whose kind is not declared by that seat's
		--    pack (nor a specialization of one) fails check naming document, kind, and seat.
		write(
			`{projectDir}/.jig/seats/alpha/items/wrong.md`,
			"---\nkind: beta/card\nversion: 1.0.0\ncode: b-wrong\ntitle: Misplaced Card\n---\n\n## Summary\n\nWrong seat.\n"
		)
		write(
			`{projectDir}/.jig/seats/jig/beta/items/wrong.md`,
			"---\nkind: workshop/ledger\nversion: 1.0.0\nid: led-wrong\ntitle: Misplaced Ledger\n---\n\n## Summary\n\nWrong seat.\n"
		)
		local wrongCode, wrongLines, wrongOut = runDocsCmd({ "check", projectDir }, fakeJigRoot, emptyRuns)
		local alphaWrongSeen, betaWrongSeen = false, false
		for _, line in wrongLines do
			if contains(line, "alpha/items/wrong.md") and contains(line, "beta/card") and contains(line, 'seat "alpha"') then
				alphaWrongSeen = true
			end
			if contains(line, "jig/beta/items/wrong.md") and contains(line, "workshop/ledger") and contains(line, 'seat "jig/beta"') then
				betaWrongSeen = true
			end
		end
		report(
			wrongCode == 1 and alphaWrongSeen and betaWrongSeen,
			"check fails when a seat folder holds a document of a kind not declared by that seat's pack, naming document, kind, and seat",
			`code={wrongCode}; out={wrongOut}`
		)
		runtime.removeFile(`{projectDir}/.jig/seats/alpha/items/wrong.md`)
		runtime.removeFile(`{projectDir}/.jig/seats/jig/beta/items/wrong.md`)

		-- 5. Unmatched seat folders (both bare and under `jig/`) fail check.
		write(`{projectDir}/.jig/seats/orphan/note.md`, "# Stray\n")
		write(`{projectDir}/.jig/seats/jig/ghost/note.md`, "# Stray\n")
		local orphanCode, _, orphanOut = runDocsCmd({ "check", projectDir }, fakeJigRoot, emptyRuns)
		report(
			orphanCode == 1
				and contains(orphanOut, "orphan")
				and contains(orphanOut, "jig/ghost")
				and contains(orphanOut, "matches no seat key"),
			"check fails when a seat folder path matches no active seat key",
			`code={orphanCode}; out={orphanOut}`
		)
		workspace.remove(runtime, `{projectDir}/.jig/seats/orphan`)
		workspace.remove(runtime, `{projectDir}/.jig/seats/jig/ghost`)

		-- 6. Broken relative body link inside a seat folder fails check.
		write(
			`{projectDir}/.jig/seats/alpha/items/broken-link.md`,
			"---\nkind: alpha/item\nversion: 1.0.0\ncode: a-broken\ntitle: Broken Link\n---\n\n## Summary\n\nSee [gone](nope.md).\n"
		)
		local linkCode, _, linkOut = runDocsCmd({ "check", projectDir }, fakeJigRoot, emptyRuns)
		report(
			linkCode == 1
				and contains(linkOut, "alpha/items/broken-link.md")
				and contains(linkOut, "broken link")
				and contains(linkOut, "alpha/items/nope.md"),
			"broken relative body link inside a seat folder fails check naming the seat document and missing target",
			`code={linkCode}; out={linkOut}`
		)
		runtime.removeFile(`{projectDir}/.jig/seats/alpha/items/broken-link.md`)

		-- 7. Standalone target file elsewhere resolves seat folders relative to
		--    the checkout's `.jig/` (verified through the real CLI subprocess).
		local standaloneCheckout = `{base}/standalone-checkout`
		write(`{standaloneCheckout}/src/main.txt`, "ok\n")
		write(
			`{standaloneCheckout}/.jig/seats/jig/beta/cards/c1.md`,
			"---\nkind: beta/card\nversion: 1.0.0\ncode: s-1\ntitle: Standalone Card\n---\n\n## Summary\n\nUnder checkout .jig/seats.\n"
		)
		local standaloneTarget = `{fakeJigRoot}/targets/standalone.json`
		write(standaloneTarget, {
			id = "standalone",
			path = "../standalone-checkout",
			pack = "base@0.2.0",
			seats = {
				["jig/beta"] = { version = "0.1.0", settings = {} },
			},
		})
		local cliList = runJig({ "docs", "list", standaloneTarget }, { JIG_HOME = emptyRuns })
		local cliShow = runJig({ "docs", "show", standaloneTarget, "jig/beta/cards/c1.md" }, { JIG_HOME = emptyRuns })
		local cliCheck = runJig({ "docs", "check", standaloneTarget }, { JIG_HOME = emptyRuns })
		report(
			cliList.ok
				and contains(cliList.stdout, "jig/beta/cards/c1.md\tbeta/card\t1.0.0\tStandalone Card")
				and cliShow.ok
				and contains(cliShow.stdout, "path: jig/beta/cards/c1.md")
				and cliCheck.ok
				and contains(cliCheck.stdout, "1 document(s) checked"),
			"a target file outside .jig/ resolves seat folders under the checkout's .jig/ via the CLI",
			`list=({cliList.code}) {cliList.stdout}; check=({cliCheck.code}) {cliCheck.stdout}`
		)

		-- 8. Real CLI discovers git-excluded `.jig/seats/` on a project target,
		--    and creating a git worktree never copies `.jig/seats/` into it.
		local cliProjDir = `{base}/git-excluded-project`
		write(`{cliProjDir}/src/index.txt`, "ok\n")
		git(cliProjDir, { "init", "-q", "-b", "main" })
		git(cliProjDir, { "config", "user.name", "Fixture" })
		git(cliProjDir, { "config", "user.email", "fixture@example.invalid" })
		git(cliProjDir, { "add", "." })
		git(cliProjDir, { "commit", "-q", "-m", "chore: initial repo" })
		write(`{cliProjDir}/.git/info/exclude`, ".jig/\n")

		local cliLocalPack = `{cliProjDir}/.jig/packs/local-only`
		write(`{cliLocalPack}/pack.json`, {
			id = "local-only",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
		})
		local cliAlphaPack = `{cliProjDir}/.jig/local/packs/alpha`
		write(`{cliAlphaPack}/pack.json`, {
			id = "alpha",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { item = "kinds/item.json" },
		})
		write(`{cliAlphaPack}/kinds/item.json`, {
			version = "1.0.0",
			key = "code",
			schema = {
				type = "object",
				required = { "code", "title" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
				},
			},
			sections = { { heading = "Summary", required = true } },
		})
		local cliSources = installSourcedPacks(cliProjDir, base, {
			{ id = "alpha", version = "0.1.0", dir = cliAlphaPack },
		})
		write(`{cliProjDir}/.jig/jig.json`, {
			id = "git-excluded-project",
			pack = "./packs/local-only",
			sources = cliSources,
			seats = {
				alpha = { version = "0.1.0", settings = {} },
			},
		})
		write(
			`{cliProjDir}/.jig/seats/alpha/notes/n1.md`,
			"---\nkind: alpha/item\nversion: 1.0.0\ncode: n-1\ntitle: Excluded Seat Doc\n---\n\n## Summary\n\nFound despite git exclude.\n"
		)
		local cliExcludedList = runJig({ "docs", "list", cliProjDir }, { JIG_HOME = emptyRuns })
		local cliExcludedCheck = runJig({ "docs", "check", cliProjDir }, { JIG_HOME = emptyRuns })
		local wtDir = `{base}/wt-check`
		local wt, wtErr = workspace.addWorktree(runtime :: any, {
			checkout = cliProjDir,
			base = "main",
			dir = wtDir,
			branch = "jig/test-seat-wt",
		})
		local wtHasSeats = wt ~= nil and runtime.isDir(`{wt.dir}/.jig/seats`)
		if wt then
			pcall(workspace.removeWorktree, runtime :: any, wt, true)
		end
		report(
			cliExcludedList.ok
				and contains(cliExcludedList.stdout, "alpha/notes/n1.md\talpha/item\t1.0.0\tExcluded Seat Doc")
				and cliExcludedCheck.ok
				and wt ~= nil
				and not wtHasSeats,
			"git-excluded .jig/seats/ documents are discovered by jig docs and never copied into run worktrees",
			`list=({cliExcludedList.code}) {cliExcludedList.stdout}; wtErr={tostring(wtErr)}; wtHasSeats={tostring(wtHasSeats)}`
		)
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "seat-folders suite completed without error", tostring(errRun))
	end
end
