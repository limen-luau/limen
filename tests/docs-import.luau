--!strict
-- Importing legacy Markdown files via `limen docs import`: fixture import plug
-- with `{pack}`, `{source}`, `{output}` and `@limen` provisioning into a seat
-- folder passing `limen docs check`, rejected and invalid outputs not written
-- with non-zero exit and reasons reported, no-plug envelope injection keeping
-- front matter and body, `--dry-run` writing nothing with the same report,
-- existing destinations skipped without overwrite, untouched source files,
-- missing-reference-only reporting and cross-kind import ordering, `--to`
-- destination override, and kind schema agreement with its runtime validator.
--
-- Run from tests/run or tests/only docs-import.

local docs = require("@docs")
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

local function runDocsCmd(
	args: { string },
	limenRoot: string,
	runsDir: string
): (number, { string }, string)
	local lines: { string } = {}
	local code = docs.command(args, limenRoot, {
		cliRoot = limenRoot,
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

local function snapshotFiles(dir: string): { [string]: string }
	local out: { [string]: string } = {}
	local function walk(at: string, prefix: string)
		local entries = runtime.listDir(at)
		table.sort(entries)
		for _, name in entries do
			local full = `{at}/{name}`
			local rel = if prefix == "" then name else `{prefix}/{name}`
			if runtime.isDir(full) then
				walk(full, rel)
			elseif runtime.isFile(full) then
				out[rel] = runtime.readFile(full)
			end
		end
	end
	if runtime.isDir(dir) then
		walk(dir, "")
	end
	return out
end

local function snapshotsEqual(a: { [string]: string }, b: { [string]: string }): boolean
	local countA, countB = 0, 0
	for k, v in a do
		countA += 1
		if b[k] ~= v then
			return false
		end
	end
	for _ in b do
		countB += 1
	end
	return countA == countB
end

-- Fixture import plug using `@limen` and `{pack}`/`{source}`/`{output}`.
-- Converts simple `Key: value` header lines into `shelf/entry` front matter,
-- rejects files containing `REJECT:` on stderr, and passes `BAD_RESULT:`
-- through with a missing required section so validation catches it.
local ENTRY_IMPORT_PLUG = table.concat({
	"--!strict",
	'local limen = require("@limen")',
	'local runtime = require("@limen/runtime")',
	"",
	"local packDir = runtime.args[1]",
	"local sourceFile = runtime.args[2]",
	"local outputFile = runtime.args[3]",
	'local marker = string.gsub(runtime.readFile(`{packDir}/marker.txt`), "%s+$", "")',
	'local raw = string.gsub(runtime.readFile(sourceFile), "\\r\\n", "\\n")',
	'local rejectReason = string.match(raw, "REJECT:%s*([^\\n]+)")',
	"if rejectReason then",
	'\truntime.eprint(`cannot convert legacy entry: {rejectReason}`)',
	"\truntime.exit(1)",
	"end",
	'local code = string.match(raw, "Code:%s*([^\\n]+)")',
	'local title = string.match(raw, "#%s+([^\\n]+)") or "Untitled"',
	'local parent = string.match(raw, "Parent:%s*([^\\n]+)")',
	'local summary = string.match(raw, "Body:%s*([^\\n]+)")',
	"local lines: { string } = {",
	'\t"---",',
	'\t"kind: shelf/entry",',
	'\t"version: 1.0.0",',
	'\t`title: {title}`,',
	'\t`importer: {marker}-{limen.version}`,',
	"}",
	"if code then",
	'\ttable.insert(lines, `code: {code}`)',
	"end",
	"if parent then",
	'\ttable.insert(lines, `parent: {parent}`)',
	"end",
	'table.insert(lines, "---")',
	'table.insert(lines, "")',
	'table.insert(lines, `# {title}`)',
	'if not string.find(raw, "BAD_RESULT:", 1, true) then',
	'\ttable.insert(lines, "")',
	'\ttable.insert(lines, "## Summary")',
	'\ttable.insert(lines, "")',
	'\ttable.insert(lines, summary or "Converted body.")',
	"end",
	'runtime.writeFile(outputFile, table.concat(lines, "\\n") .. "\\n")',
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
	write(`{targetDir}/.limen/limen.lock`, {
		version = 1,
		packs = lockPacks,
	})
	return sources
end

return function(report: Report)
	local base = scratch("docs-import")
	local emptyRuns = `{base}/empty-runs`
	workspace.makeDirs(runtime :: any, emptyRuns)

	local okRun, errRun = pcall(function()
		-- 1. Kind schema publishes `import` at 0.4.0 and agrees with its validator.
		local glossary = schema.load.glossary(`{ROOT}/schemas`) :: { [string]: any }
		local schemasLoaded = schema.load.schemas(`{ROOT}/schemas`) :: { [string]: { [string]: any } }
		local kindSchema = schemasLoaded["kind.json"]
		local sampleWithImport = {
			version = "1.0.0",
			import = { "lune", "run", "{pack}/import.luau", "{source}", "{output}" },
			schema = { type = "object" },
			sections = {},
		}
		local sampleEmptyImport = {
			version = "1.0.0",
			import = {},
			schema = { type = "object" },
			sections = {},
		}
		local sampleEmptyArg = {
			version = "1.0.0",
			import = { "lune", "" },
			schema = { type = "object" },
			sections = {},
		}
		local okSchemaIssues, okSchemaErrs = schema.checker.check(kindSchema, sampleWithImport, {
			root = "kind",
			glossary = glossary,
			schemas = schemasLoaded,
		})
		local okVal, okValIssues = schema.validate.kind(sampleWithImport)
		local badEmptySchema = schema.checker.check(kindSchema, sampleEmptyImport, {
			root = "kind",
			glossary = glossary,
			schemas = schemasLoaded,
		})
		local badEmptyVal = schema.validate.kind(sampleEmptyImport)
		local badArgSchema = schema.checker.check(kindSchema, sampleEmptyArg, {
			root = "kind",
			glossary = glossary,
			schemas = schemasLoaded,
		})
		local badArgVal = schema.validate.kind(sampleEmptyArg)
		report(
			kindSchema ~= nil
				and kindSchema.version == "0.4.0"
				and #okSchemaErrs == 0
				and okSchemaIssues ~= nil
				and #okSchemaIssues == 0
				and okVal ~= nil
				and #okValIssues == 0
				and badEmptySchema ~= nil
				and #badEmptySchema > 0
				and badEmptyVal == nil
				and badArgSchema ~= nil
				and #badArgSchema > 0
				and badArgVal == nil,
			"schemas/kind.json publishes import (v0.4.0) and agrees with schema.validate.kind",
			`version={if kindSchema then tostring(kindSchema.version) else "nil"}; ok={joined(okSchemaIssues)}`
		)

		-- Set up a temporary project with:
		--   - sourced seat `shelf` declaring `shelf/entry` (with import plug, key `code`,
		--     self-reference `parent`) and `shelf/memo` (no import plug)
		--   - sourced seat `binder` declaring `binder/card` (no import plug, referencing `shelf/entry`)
		--   - local pack `workshop` declaring `workshop/special-entry` extending `shelf/entry@1.0.0`
		local projectDir = `{base}/sample-project`
		local localPack = `{projectDir}/.limen/packs/workshop`
		write(`{localPack}/pack.json`, {
			id = "workshop",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				["special-entry"] = "kinds/special-entry.json",
			},
		})
		write(`{localPack}/kinds/special-entry.json`, {
			version = "1.0.0",
			extends = "shelf/entry@1.0.0",
			schema = {
				type = "object",
				required = { "code", "title", "importer", "tier" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					importer = { type = "string", minLength = 1 },
					parent = { type = "string", minLength = 1 },
					tier = { type = "string", enum = { "gold", "silver" } },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})

		local shelfPack = `{projectDir}/.limen/local/packs/shelf`
		write(`{shelfPack}/pack.json`, {
			id = "shelf",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				entry = "kinds/entry.json",
				memo = "kinds/memo.json",
			},
		})
		write(`{shelfPack}/marker.txt`, "shelfplug\n")
		write(`{shelfPack}/import.luau`, ENTRY_IMPORT_PLUG)
		write(`{shelfPack}/kinds/entry.json`, {
			version = "1.0.0",
			key = "code",
			references = {
				parent = { kind = "shelf/entry" },
			},
			import = { runtime.executable, "run", "{pack}/import.luau", "{pack}", "{source}", "{output}" },
			schema = {
				type = "object",
				required = { "code", "title", "importer" },
				additionalProperties = false,
				properties = {
					code = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
					importer = { type = "string", minLength = 1 },
					parent = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})
		write(`{shelfPack}/kinds/memo.json`, {
			version = "1.0.0",
			schema = {
				type = "object",
				required = { "tag" },
				additionalProperties = false,
				properties = {
					tag = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Overview", required = true },
			},
		})

		local binderPack = `{projectDir}/.limen/local/packs/binder`
		write(`{binderPack}/pack.json`, {
			id = "binder",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = {
				card = "kinds/card.json",
			},
		})
		write(`{binderPack}/kinds/card.json`, {
			version = "1.0.0",
			key = "id",
			references = {
				entry = { kind = "shelf/entry" },
			},
			schema = {
				type = "object",
				required = { "id", "entry" },
				additionalProperties = false,
				properties = {
					id = { type = "string", minLength = 1 },
					entry = { type = "string", minLength = 1 },
					title = { type = "string", minLength = 1 },
				},
			},
			sections = {
				{ heading = "Summary", required = true },
			},
		})

		local sources = installSourcedPacks(projectDir, base, {
			{ id = "shelf", version = "0.1.0", dir = shelfPack },
			{ id = "binder", version = "0.1.0", dir = binderPack },
		})
		write(`{projectDir}/.limen/limen.json`, {
			id = "sample-project",
			pack = "./packs/workshop",
			sources = sources,
			seats = {
				shelf = { version = "0.1.0", settings = {} },
				binder = { version = "0.1.0", settings = {} },
			},
		})

		-- Legacy entries directory:
		--   root.md            valid entry (code e-1)
		--   nested/child.md    valid entry (code e-2) referencing e-1 from same batch + relative body link
		--   reject.md          rejected by import plug on stderr
		--   bad-schema.md      plug runs but produces output missing required section `Summary`
		local legacyEntries = `{base}/legacy-entries`
		write(
			`{legacyEntries}/root.md`,
			"# Root Entry\n\nCode: e-1\nBody: Root item with sibling link [child](nested/child.md).\n"
		)
		write(
			`{legacyEntries}/nested/child.md`,
			"# Child Entry\n\nCode: e-2\nParent: e-1\nBody: Points back to [root](../root.md).\n"
		)
		write(
			`{legacyEntries}/reject.md`,
			"# Unreadable Legacy\n\nREJECT: unsupported legacy table layout\n"
		)
		write(
			`{legacyEntries}/bad-schema.md`,
			"# Missing Section Entry\n\nCode: e-bad\nBAD_RESULT: drop summary\n"
		)
		local beforeEntries = snapshotFiles(legacyEntries)

		-- 2. `--dry-run` writes nothing (not even seat folder) and prints the report.
		local dryRes = runLimen(
			{ "docs", "import", projectDir, legacyEntries, "--as", "shelf/entry", "--dry-run" },
			{ LIMEN_HOME = emptyRuns }
		)
		report(
			dryRes.code == 1
				and not runtime.isDir(`{projectDir}/.limen/seats/shelf`)
				and contains(dryRes.stdout, "written: root.md -> shelf/root.md")
				and contains(dryRes.stdout, "written: nested/child.md -> shelf/nested/child.md")
				and contains(dryRes.stdout, "failed: reject.md")
				and contains(dryRes.stdout, "unsupported legacy table layout")
				and contains(dryRes.stdout, "failed: bad-schema.md")
				and contains(dryRes.stdout, 'missing required section "Summary"')
				and contains(dryRes.stdout, "import shelf/entry into shelf: 2 written, 2 failed, 0 skipped"),
			"--dry-run writes nothing and reports written and failed files with plug and check reasons",
			`code={dryRes.code}; out={dryRes.stdout}`
		)

		-- 3. Real import writes only valid files, matches dry-run report verbatim,
		--    provisions `@limen` for installed pack, keeps sources unchanged, and
		--    resulting seat folder passes `limen docs check`.
		local realRes = runLimen(
			{ "docs", "import", projectDir, legacyEntries, "--as", "shelf/entry" },
			{ LIMEN_HOME = emptyRuns }
		)
		local afterEntries = snapshotFiles(legacyEntries)
		local checkAfterEntries = runLimen({ "docs", "check", projectDir }, { LIMEN_HOME = emptyRuns })
		local rootWritten = runtime.isFile(`{projectDir}/.limen/seats/shelf/root.md`)
		local childWritten = runtime.isFile(`{projectDir}/.limen/seats/shelf/nested/child.md`)
		local rejectWritten = runtime.isFile(`{projectDir}/.limen/seats/shelf/reject.md`)
		local badWritten = runtime.isFile(`{projectDir}/.limen/seats/shelf/bad-schema.md`)
		local rootText = if rootWritten then runtime.readFile(`{projectDir}/.limen/seats/shelf/root.md`) else ""
		report(
			realRes.code == 1
				and realRes.stdout == dryRes.stdout
				and rootWritten
				and childWritten
				and not rejectWritten
				and not badWritten
				and contains(rootText, "importer: shelfplug-")
				and runtime.isFile(`{projectDir}/.limen/local/api/init.luau`)
				and snapshotsEqual(beforeEntries, afterEntries)
				and checkAfterEntries.ok
				and contains(checkAfterEntries.stdout, "2 document(s) checked"),
			"import writes valid plug results keeping relative paths, skips writing failures, matches dry-run report, keeps sources untouched, and passes limen docs check",
			`code={realRes.code}; check=({checkAfterEntries.code}) {checkAfterEntries.stdout}; out={realRes.stdout}`
		)

		-- 4. Existing destinations are not overwritten and are reported as skipped.
		local sentinel = "---\nkind: shelf/entry\nversion: 1.0.0\ncode: e-1\ntitle: Edited Root\nimporter: manual\n---\n\n## Summary\n\nKeep this manual edit.\n"
		write(`{projectDir}/.limen/seats/shelf/root.md`, sentinel)
		local cleanOnlyDir = `{base}/legacy-existing-check`
		write(`{cleanOnlyDir}/root.md`, "# Replacement Attempt\n\nCode: e-1\nBody: Must not overwrite.\n")
		write(`{cleanOnlyDir}/fresh.md`, "# Fresh Entry\n\nCode: e-3\nParent: e-1\nBody: New entry.\n")
		local skipCode, _, skipOut = runDocsCmd(
			{ "import", projectDir, cleanOnlyDir, "--as", "shelf/entry" },
			ROOT,
			emptyRuns
		)
		local rootStillSentinel = runtime.readFile(`{projectDir}/.limen/seats/shelf/root.md`) == sentinel
		local freshWritten = runtime.isFile(`{projectDir}/.limen/seats/shelf/fresh.md`)
		report(
			skipCode == 0
				and rootStillSentinel
				and freshWritten
				and contains(skipOut, "skipped: root.md -> shelf/root.md (destination already exists)")
				and contains(skipOut, "written: fresh.md -> shelf/fresh.md")
				and contains(skipOut, "import shelf/entry into shelf: 1 written, 0 failed, 1 skipped"),
			"an existing destination is not overwritten, is reported as skipped, and exits 0 when nothing failed",
			`code={skipCode}; preserved={tostring(rootStillSentinel)}; out={skipOut}`
		)

		-- 5. Kind without an import plug adds `kind` and `version`, keeps existing
		--    front matter and body intact, leaves sources untouched, and passes check.
		local legacyMemos = `{base}/legacy-memos`
		local memoBody = "# Architecture Memo\n\n## Overview\n\nOriginal paragraph line one.\nOriginal paragraph line two.\n"
		write(
			`{legacyMemos}/with-fm.md`,
			`---\ntag: ops\ntitle: Ops Memo\n---\n\n{memoBody}`
		)
		write(
			`{legacyMemos}/no-fm-missing-tag.md`,
			"# Plain Note\n\n## Overview\n\nMissing required tag field.\n"
		)
		local beforeMemos = snapshotFiles(legacyMemos)
		local memoCode, _, memoOut = runDocsCmd(
			{ "import", projectDir, legacyMemos, "--as", "shelf/memo" },
			ROOT,
			emptyRuns
		)
		local afterMemos = snapshotFiles(legacyMemos)
		local memoDest = `{projectDir}/.limen/seats/shelf/with-fm.md`
		local memoContent = if runtime.isFile(memoDest) then runtime.readFile(memoDest) else ""
		local checkAfterMemos = runLimen({ "docs", "check", projectDir }, { LIMEN_HOME = emptyRuns })
		report(
			memoCode == 1
				and runtime.isFile(memoDest)
				and not runtime.isFile(`{projectDir}/.limen/seats/shelf/no-fm-missing-tag.md`)
				and contains(memoContent, "kind: shelf/memo")
				and contains(memoContent, "version: 1.0.0")
				and contains(memoContent, "tag: ops")
				and contains(memoContent, memoBody)
				and contains(memoOut, "written: with-fm.md -> shelf/with-fm.md")
				and contains(memoOut, "failed: no-fm-missing-tag.md")
				and contains(memoOut, "frontmatter.tag: is required")
				and snapshotsEqual(beforeMemos, afterMemos)
				and checkAfterMemos.ok,
			"kind without an import plug adds kind and version, keeps front matter and body, rejects invalid files, and passes limen docs check",
			`code={memoCode}; check=({checkAfterMemos.code}) {checkAfterMemos.stdout}; out={memoOut}`
		)

		-- 6. Cross-kind references & missing-reference-only reporting:
		--    importing `binder/card` referencing a not-yet-imported `shelf/entry`
		--    flags the failure as `(only missing reference)`; a file with both a
		--    missing reference and a missing section is NOT labeled missing-ref-only;
		--    after importing the missing `shelf/entry`, re-running `binder/card`
		--    succeeds and passes `limen docs check`.
		local legacyCards = `{base}/legacy-cards`
		write(
			`{legacyCards}/c-ready.md`,
			"---\nid: card-1\nentry: e-1\ntitle: Ready Card\n---\n\n## Summary\n\nReferences already-imported e-1.\n"
		)
		write(
			`{legacyCards}/c-waiting.md`,
			"---\nid: card-2\nentry: e-4\ntitle: Waiting Card\n---\n\n## Summary\n\nReferences e-4 before e-4 is imported.\n"
		)
		write(
			`{legacyCards}/c-broken.md`,
			"---\nid: card-3\nentry: e-4\ntitle: Broken Card\n---\n\nMissing Summary heading too.\n"
		)
		local cardFirstCode, _, cardFirstOut = runDocsCmd(
			{ "import", projectDir, legacyCards, "--as", "binder/card" },
			ROOT,
			emptyRuns
		)
		report(
			cardFirstCode == 1
				and runtime.isFile(`{projectDir}/.limen/seats/binder/c-ready.md`)
				and not runtime.isFile(`{projectDir}/.limen/seats/binder/c-waiting.md`)
				and not runtime.isFile(`{projectDir}/.limen/seats/binder/c-broken.md`)
				and contains(cardFirstOut, "failed: c-waiting.md (only missing reference)")
				and contains(cardFirstOut, 'unresolved reference "e-4"')
				and contains(cardFirstOut, "failed: c-broken.md\n")
				and not contains(cardFirstOut, "failed: c-broken.md (only missing reference)")
				and contains(cardFirstOut, "2 failed (1 only missing reference)"),
			"report flags missing-reference-only failures apart from structural failures",
			`code={cardFirstCode}; out={cardFirstOut}`
		)

		-- Now import `e-4` into `shelf` first, then re-import `binder/card` (without c-broken).
		local lateEntryDir = `{base}/legacy-late-entry`
		write(`{lateEntryDir}/e4.md`, "# Late Entry\n\nCode: e-4\nBody: Arrives before second card pass.\n")
		local lateCode, _, lateOut = runDocsCmd(
			{ "import", projectDir, lateEntryDir, "--as", "shelf/entry" },
			ROOT,
			emptyRuns
		)
		runtime.removeFile(`{legacyCards}/c-broken.md`)
		local cardSecondCode, _, cardSecondOut = runDocsCmd(
			{ "import", projectDir, legacyCards, "--as", "binder/card" },
			ROOT,
			emptyRuns
		)
		local finalCheck = runLimen({ "docs", "check", projectDir }, { LIMEN_HOME = emptyRuns })
		report(
			lateCode == 0
				and cardSecondCode == 0
				and runtime.isFile(`{projectDir}/.limen/seats/binder/c-waiting.md`)
				and contains(cardSecondOut, "skipped: c-ready.md -> binder/c-ready.md (destination already exists)")
				and contains(cardSecondOut, "written: c-waiting.md -> binder/c-waiting.md")
				and finalCheck.ok,
			"importing referenced kind first lets dependent kind succeed on re-run while skipping existing files",
			`late=({lateCode}) {lateOut}; card2=({cardSecondCode}) {cardSecondOut}; check=({finalCheck.code}) {finalCheck.stdout}`
		)

		-- 7. Explicit `--to <seat key>` overrides destination (and unknown seat fails cleanly),
		--    and no-plug import of a plain Markdown file with no front matter works when schema allows it.
		local noFmPack = `{projectDir}/.limen/local/packs/plain`
		write(`{noFmPack}/pack.json`, {
			id = "plain",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { note = "kinds/note.json" },
		})
		write(`{noFmPack}/kinds/note.json`, {
			version = "1.0.0",
			schema = {
				type = "object",
				additionalProperties = false,
				properties = {},
			},
			sections = {
				{ heading = "Notes", required = true },
			},
		})
		local updatedSources = installSourcedPacks(projectDir, base, {
			{ id = "shelf", version = "0.1.0", dir = shelfPack },
			{ id = "binder", version = "0.1.0", dir = binderPack },
			{ id = "plain", version = "0.1.0", dir = noFmPack },
		})
		write(`{projectDir}/.limen/limen.json`, {
			id = "sample-project",
			pack = "./packs/workshop",
			sources = updatedSources,
			seats = {
				shelf = { version = "0.1.0", settings = {} },
				binder = { version = "0.1.0", settings = {} },
				plain = { version = "0.1.0", settings = {} },
			},
		})
		local plainDir = `{base}/legacy-plain`
		local plainBody = "# Loose Notes\n\n## Notes\n\nBody without any front matter.\n"
		write(`{plainDir}/loose.md`, plainBody)
		local plainCode, _, plainOut = runDocsCmd(
			{ "import", projectDir, plainDir, "--as", "plain/note", "--to", "plain" },
			ROOT,
			emptyRuns
		)
		local badSeatCode, _, badSeatOut = runDocsCmd(
			{ "import", projectDir, plainDir, "--as", "plain/note", "--to", "no-such-seat" },
			ROOT,
			emptyRuns
		)
		local plainDest = `{projectDir}/.limen/seats/plain/loose.md`
		local plainText = if runtime.isFile(plainDest) then runtime.readFile(plainDest) else ""
		local plainCheck = runLimen({ "docs", "check", projectDir }, { LIMEN_HOME = emptyRuns })
		report(
			plainCode == 0
				and runtime.isFile(plainDest)
				and contains(plainText, "kind: plain/note")
				and contains(plainText, "version: 1.0.0")
				and contains(plainText, plainBody)
				and badSeatCode == 1
				and contains(badSeatOut, 'unknown seat "no-such-seat"')
				and plainCheck.ok,
			"no-plug import adds front matter to plain Markdown keeping body, and --to validates seat key",
			`plain=({plainCode}) {plainOut}; badSeat=({badSeatCode}) {badSeatOut}; check=({plainCheck.code}) {plainCheck.stdout}`
		)
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "docs-import suite completed without error", tostring(errRun))
	end
end
