--!strict
-- Published pack helper API (`@jig`), runtime `.luaurc` provisioning under
-- Lune and Lute, private-module isolation, `requires.jig` version-range
-- compatibility, and standalone import hygiene for `packs/versions` and
-- `packs/pins`.
--
-- Run from tests/run or tests/only pack-api.

local fixtures = require("./fixtures/sprint/fixture")
local imports = require("@imports")
local jigApi = require("@jig")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local git = fixtures.git

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/jig-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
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

local function findRuntimeExe(base: string, targetName: "lune" | "lute"): string
	if runtime.name == targetName then
		return runtime.executable
	end
	local probeDir = `{base}/find-{targetName}`
	schema.locate.provisionApi(probeDir)
	local probeFile = `{probeDir}/probe.luau`
	write(probeFile, 'local r = require("@jig/runtime")\nr.print(r.executable)\n')
	local res = runtime.run(targetName, { "run", probeFile }, { cwd = ROOT })
	if res.ok then
		local path = (string.gsub(trim(res.stdout), "\\", "/"))
		if path ~= "" and runtime.isFile(path) then
			return path
		end
	end
	return targetName
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function jig(args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{ROOT}/jig.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { JIG_PERSON = "" } })
end

local function initRepo(dir: string)
	workspace.makeDirs(runtime :: any, dir)
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })
end

local function commitAll(dir: string, message: string)
	git(dir, { "add", "." })
	git(dir, { "commit", "-q", "-m", message })
end

local function sprintWorkflow(base: string): string
	local file = `{base}/sprint-pack-api.json`
	write(file, {
		extends = fixtures.SPRINT,
		remove = { "setup", "preflight", "comments", "plan", "condense", "clearance", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
		patch = {
			worktree = { next = "implement" },
			implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
			commit = { next = "review" },
		},
	})
	return file
end

local function commandsCheckOf(view: workflow.View): workflow.CheckRecord?
	for _, entry in view.records do
		if entry.id == "implement" then
			for _, check in entry.checks or {} do
				if check.node == "commands" then
					return check
				end
			end
		end
	end
	return nil
end

local function cleanupView(view: workflow.View)
	local tree = view.checkpoint.state.worktree
	if tree then
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/jig/{view.run.id}`
	if runtime.isDir(temp) then
		pcall(workspace.remove, runtime, temp)
	end
end

local function collectLuauFiles(dir: string): { string }
	local out: { string } = {}
	local function walk(at: string, prefix: string)
		local entries = runtime.listDir(at)
		table.sort(entries)
		for _, name in entries do
			local full = `{at}/{name}`
			local rel = if prefix == "" then name else `{prefix}/{name}`
			if runtime.isDir(full) then
				walk(full, rel)
			elseif string.sub(name, -5) == ".luau" or string.sub(name, -4) == ".lua" then
				table.insert(out, rel)
			end
		end
	end
	walk(dir, "")
	return out
end

local CHECK_SCRIPT = table.concat({
	"--!strict",
	'local changes = require("@jig/changes")',
	'local comments = require("@jig/comments")',
	'local commits = require("@jig/commits")',
	'local findings = require("@jig/findings")',
	'local glob = require("@jig/glob")',
	'local jig = require("@jig")',
	'local runtime = require("@jig/runtime")',
	"",
	"local snapshotPath = runtime.args[1]",
	"local settingsPath = runtime.args[2]",
	'if typeof(snapshotPath) ~= "string" or not runtime.isFile(snapshotPath) then',
	'\truntime.eprint("missing snapshot")',
	"\truntime.exit(2)",
	"end",
	'if typeof(settingsPath) ~= "string" or not runtime.isFile(settingsPath) then',
	'\truntime.eprint("missing settings")',
	"\truntime.exit(2)",
	"end",
	"local snapshot = runtime.jsonDecode(runtime.readFile(snapshotPath)) :: { [string]: any }",
	"local settings = runtime.jsonDecode(runtime.readFile(settingsPath)) :: { [string]: any }",
	'local pattern = glob.compile(tostring(settings.glob or "src/**/*.txt"))',
	'local matched = glob.matches(pattern, "src/hello.txt") and not glob.matches(pattern, "docs/guide.md")',
	'local parsed = commits.parse("feat(api)!: expose helpers")',
	'local logArgs = commits.logArgs("HEAD~1..HEAD")',
	'local entries = commits.entries("01234567\\31fix: repair bug\\30")',
	"local doc = findings.document(\"ext-api-pack/api-check\")",
	"local encodedDoc = findings.encode(doc)",
	'local rustText = "//! Module doc.\\n\\n/// Item doc.\\npub fn f() {}\\n// Impl note.\\n"',
	'local luauText = "--!strict\\n-- Module doc.\\n\\n--- Item doc.\\nlocal function f() end\\n-- Impl note.\\n"',
	'local rustLines = comments.lines("src/lib.rs", rustText)',
	'local luauLines = comments.lines("src/lib.luau", luauText)',
	'local txtLines = comments.lines("notes.txt", "-- not code\\n// not code\\n")',
	"local commentsOk = rustLines ~= nil",
	"\tand #rustLines == 3",
	'\tand rustLines[1].kind == "module"',
	'\tand rustLines[2].kind == "doc"',
	'\tand rustLines[3].kind == "implementation"',
	"\tand luauLines ~= nil",
	"\tand #luauLines == 4",
	'\tand luauLines[1].kind == "module"',
	'\tand luauLines[2].kind == "module"',
	'\tand luauLines[3].kind == "doc"',
	'\tand luauLines[4].kind == "implementation"',
	"\tand txtLines == nil",
	'\tand comments.language("notes.txt") == nil',
	"\tand (comments :: any).references == nil",
	"\tand (comments :: any).findings == nil",
	"local changesOk = true",
	'if typeof(settings.changesRepo) == "string" and typeof(settings.changesBase) == "string" then',
	"\tlocal cs, csErr = changes.read(settings.changesRepo, settings.changesBase)",
	"\tif not cs then",
	'\t\truntime.eprint("changes.read failed: " .. tostring(csErr))',
	"\t\truntime.exit(1)",
	"\tend",
	"\tlocal byPath: { [string]: any } = {}",
	"\tfor _, f in cs.files do",
	"\t\tbyPath[f.path] = f",
	"\tend",
	'\tlocal addedFile = byPath["src/added.luau"]',
	'\tlocal editedFile = byPath["src/edited.txt"]',
	'\tlocal renamedFile = byPath["src/renamed.txt"]',
	'\tlocal deletedFile = byPath["src/deleted.txt"]',
	'\tlocal untrackedFile = byPath["src/untracked.txt"]',
	'\tlocal binaryFile = byPath["src/blob.bin"]',
	'\tlocal untrackedBin = byPath["src/untracked.bin"]',
	'\tlocal filtered, filterErr = changes.files(settings.changesRepo, settings.changesBase, { "src/*.luau" })',
	"\tlocal subjects: { string } = {}",
	"\tfor _, c in cs.commits do",
	"\t\ttable.insert(subjects, c.subject)",
	"\tend",
	"\tlocal sawAddCommit = false",
	"\tlocal sawRenameCommit = false",
	"\tfor _, c in cs.commits do",
	'\t\tif c.subject == "feat: add sample luau module" and c.body == "Explain why the module was added." then',
	"\t\t\tsawAddCommit = true",
	'\t\telseif c.subject == "refactor: rename sample file" and c.body == "" then',
	"\t\t\tsawRenameCommit = true",
	"\t\tend",
	"\tend",
	"\tchangesOk = filterErr == nil",
	"\t\tand filtered ~= nil",
	"\t\tand #filtered == 1",
	'\t\tand filtered[1].path == "src/added.luau"',
	"\t\tand addedFile ~= nil",
	'\t\tand addedFile.status == "added"',
	"\t\tand #addedFile.added == 2",
	'\t\tand addedFile.added[1].line == 1 and addedFile.added[1].text == "-- added header"',
	'\t\tand addedFile.added[2].line == 2 and addedFile.added[2].text == "return 1"',
	"\t\tand editedFile ~= nil",
	'\t\tand editedFile.status == "modified"',
	"\t\tand #editedFile.added == 2",
	'\t\tand editedFile.added[1].line == 2 and editedFile.added[1].text == "inserted line"',
	'\t\tand editedFile.added[2].line == 4 and editedFile.added[2].text == "appended line"',
	"\t\tand renamedFile ~= nil",
	'\t\tand renamedFile.status == "renamed"',
	'\t\tand renamedFile.oldPath == "src/original.txt"',
	"\t\tand #renamedFile.added == 1",
	'\t\tand renamedFile.added[1].line == 5 and renamedFile.added[1].text == "added after rename"',
	"\t\tand deletedFile ~= nil",
	'\t\tand deletedFile.status == "deleted"',
	"\t\tand #deletedFile.added == 0",
	"\t\tand untrackedFile ~= nil",
	'\t\tand untrackedFile.status == "untracked"',
	"\t\tand #untrackedFile.added == 2",
	'\t\tand untrackedFile.added[1].line == 1 and untrackedFile.added[1].text == "untracked one"',
	'\t\tand untrackedFile.added[2].line == 2 and untrackedFile.added[2].text == "untracked two"',
	"\t\tand binaryFile == nil",
	"\t\tand untrackedBin == nil",
	"\t\tand #cs.commits == 2",
	"\t\tand sawAddCommit",
	"\t\tand sawRenameCommit",
	"end",
	"local ok = matched",
	"\tand commentsOk",
	"\tand changesOk",
	'\tand string.find(encodedDoc, \'"findings":[]\', 1, true) ~= nil',
	'\tand parsed.kind == "feat"',
	'\tand parsed.scope == "api"',
	"\tand parsed.breaking == true",
	'\tand parsed.summary == "expose helpers"',
	"\tand #logArgs >= 4",
	"\tand #entries == 1",
	'\tand entries[1].message.kind == "fix"',
	"\tand (commits :: any).policyIn == nil",
	"\tand (commits :: any).CHECKS == nil",
	'\tand typeof(snapshot.worktree) == "string"',
	'\tand typeof(jig.version) == "string"',
	'\tand jig.version ~= ""',
	"if not ok then",
	'\truntime.print(`helper check failed: matched={matched} comments={commentsOk} changes={changesOk}`)',
	"\truntime.exit(1)",
	"end",
	'runtime.print(`helper check passed on {runtime.name} with api {jig.version}`)',
	"runtime.exit(0)",
}, "\n") .. "\n"

local function privateProbeScript(targetSpec: string): string
	return table.concat({
		"--!strict",
		`local _mod = require({string.format("%q", targetSpec)})`,
		'print("UNEXPECTED-LOAD")',
	}, "\n") .. "\n"
end

return function(report: Report)
	local impl = shared.registry()
	local base = scratch("pack-api")
	local LUNE_EXE = findRuntimeExe(base, "lune")
	local LUTE_EXE = findRuntimeExe(base, "lute")

	local okRun, errRun = pcall(function()
		-- 1. Published API version and compat range evaluation.
		do
			local apiVer = jigApi.version
			local okMatches = schema.compat.API_VERSION == apiVer
				and apiVer == "0.2.0"
				and schema.compat.parseVersion(apiVer) ~= nil
				and schema.compat.satisfies("0.2.0", "^0.2.0")
				and schema.compat.satisfies("0.2.0", "^0.1.0 || ^0.2.0")
				and schema.compat.satisfies("0.1.0", "0.1.0")
				and schema.compat.satisfies("0.1.0", "=0.1.0")
				and schema.compat.satisfies("0.1.0", "^0.1.0")
				and schema.compat.satisfies("0.1.5", "^0.1.0")
				and not schema.compat.satisfies("0.2.0", "^0.1.0")
				and not schema.compat.satisfies("0.0.9", "^0.1.0")
				and schema.compat.satisfies("1.9.0", "^1.2.0")
				and not schema.compat.satisfies("2.0.0", "^1.2.0")
				and schema.compat.satisfies("0.1.3", "~0.1.0")
				and not schema.compat.satisfies("0.2.0", "~0.1.0")
				and schema.compat.satisfies("0.1.0", ">=0.1.0 <0.2.0")
				and not schema.compat.satisfies("0.2.0", ">=0.1.0 <0.2.0")
				and schema.compat.satisfies("0.1.0", "^0.2.0 || ^0.1.0")
				and not schema.compat.satisfies("0.1.0", "^0.2.0 || >=1.0.0")

			report(
				okMatches
					and typeof(jigApi.runtime) == "table"
					and typeof(jigApi.glob) == "table"
					and typeof(jigApi.commits) == "table"
					and typeof(jigApi.changes) == "table"
					and typeof(jigApi.comments) == "table"
					and typeof(jigApi.findings) == "table",
				"published @jig API (0.2.0) exposes version, runtime, glob, commits, changes, comments, findings and SemVer range matching works",
				`version={apiVer}`
			)
		end

		-- 2. Fixture pack installed outside jig's tree whose check requires
		--    @jig/runtime, @jig/glob, and @jig/commits runs and passes under
		--    both Lune and Lute, without modifying the pack or authored files.
		do
			local packRepo = `{base}/ext-api-pack-repo`
			initRepo(packRepo)
			write(`{packRepo}/pack.json`, {
				id = "ext-api-pack",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				requires = {
					jig = "^0.2.0",
				},
				roles = runtime.jsonArray({}),
				checks = {
					{
						id = "api-lune",
						claim = "External pack check using @jig helpers passes on Lune",
						run = { LUNE_EXE, "run", "{pack}/check.luau", "{snapshot}", "{settings}" },
					},
					{
						id = "api-lute",
						claim = "External pack check using @jig helpers passes on Lute",
						run = { LUTE_EXE, "run", "{pack}/check.luau", "{snapshot}", "{settings}" },
					},
				},
			})
			write(`{packRepo}/check.luau`, CHECK_SCRIPT)
			commitAll(packRepo, "feat: release ext-api-pack 0.1.0")
			git(packRepo, { "tag", "v0.1.0" })

			-- Fixture repository exercising @jig/changes across committed and
			-- uncommitted added, edited, renamed-and-edited, deleted, untracked,
			-- and binary files, plus commits since base with subjects and bodies.
			local changesRepo = `{base}/changes-fixture-repo`
			initRepo(changesRepo)
			write(`{changesRepo}/src/edited.txt`, "line one\nline two\n")
			write(`{changesRepo}/src/original.txt`, "keep one\nkeep two\nkeep three\nkeep four\n")
			write(`{changesRepo}/src/deleted.txt`, "to be deleted\n")
			commitAll(changesRepo, "chore: base commit")
			local changesBase = trim(git(changesRepo, { "rev-parse", "HEAD" }).stdout)

			-- Committed added file + committed binary file, with subject and body.
			write(`{changesRepo}/src/added.luau`, "-- added header\nreturn 1\n")
			write(`{changesRepo}/src/blob.bin`, "\0\1\2\3binary\0payload")
			git(changesRepo, { "add", "." })
			git(changesRepo, { "commit", "-q", "-m", "feat: add sample luau module", "-m", "Explain why the module was added." })

			-- Committed rename with edit, subject only.
			git(changesRepo, { "mv", "src/original.txt", "src/renamed.txt" })
			write(`{changesRepo}/src/renamed.txt`, "keep one\nkeep two\nkeep three\nkeep four\nadded after rename\n")
			git(changesRepo, { "add", "." })
			git(changesRepo, { "commit", "-q", "-m", "refactor: rename sample file" })

			-- Uncommitted edit, uncommitted delete, untracked text, untracked binary.
			write(`{changesRepo}/src/edited.txt`, "line one\ninserted line\nline two\nappended line\n")
			runtime.removeFile(`{changesRepo}/src/deleted.txt`)
			write(`{changesRepo}/src/untracked.txt`, "untracked one\nuntracked two\n")
			write(`{changesRepo}/src/untracked.bin`, "\0\255untracked\0bin")

			local jigRoot = `{base}/jig-root`
			workspace.makeDirs(runtime :: any, `{jigRoot}/targets`)
			fixtures.copyTree(`{ROOT}/packs/base`, `{jigRoot}/packs/base`)
			fixtures.copyTree(`{ROOT}/schemas`, `{jigRoot}/schemas`)

			local project = `{base}/sample-project`
			initRepo(project)
			write(`{project}/src/hello.txt`, "hello\n")
			write(`{project}/docs/guide.md`, "# Guide\n")
			write(`{project}/build.luau`, 'print("BUILD-OK")\n')
			write(`{project}/README.md`, "# Sample\n")
			commitAll(project, "feat: add sample project")
			write(`{project}/.git/info/exclude`, ".jig/\n.artifacts/\n")

			local localPackDir = `{project}/.jig/packs/sample`
			write(`{localPackDir}/pack.json`, {
				id = "sample",
				version = "0.1.0",
				extends = { "base@0.2.0" },
				roles = { "roles/engineer.json", "roles/technical-writer.json" },
			})
			write(`{localPackDir}/roles/engineer.json`, {
				id = "engineer",
				owns = { sample = { "src/**", "build.luau" } },
				reads = { targets = { sample = { "src/**", "build.luau", "docs/**", "README.md" } } },
				exposes = { sample = { "build.luau" } },
			})
			write(`{localPackDir}/roles/technical-writer.json`, {
				id = "technical-writer",
				owns = { sample = { "docs/**", "README.md" } },
				reads = { targets = { sample = { "docs/**", "README.md" } } },
				forbids = { paths = { sample = { "src/**" } }, vocabulary = { "internal" } },
				exposes = { sample = { "docs/**", "README.md" } },
			})
			write(`{project}/.jig/jig.json`, {
				id = "sample",
				pack = "./packs/sample",
				worktrees = "../{id}-runs",
				sources = {
					["ext-api-pack"] = "../../ext-api-pack-repo",
				},
				seats = {
					["ext-api-pack"] = {
						version = "0.1.0",
						settings = {
							glob = "src/**/*.txt",
							changesRepo = changesRepo,
							changesBase = changesBase,
						},
					},
				},
			})

			local inst = jig({ "install", project })
			local installedPack = `{project}/.jig/local/packs/ext-api-pack`
			local localRc = `{project}/.jig/local/.luaurc`
			local lockData = if runtime.isFile(`{project}/.jig/jig.lock`)
				then runtime.jsonDecode(runtime.readFile(`{project}/.jig/jig.lock`)) :: any
				else nil
			local lockedSha = if lockData and lockData.packs and lockData.packs["ext-api-pack"]
				then lockData.packs["ext-api-pack"].sha256
				else ""
			local hashBefore = schema.install.hashTree(installedPack)

			local briefText = (string.gsub(runtime.readFile(`{fixtures.DIR}/brief.md`), "\ntarget: example", "\ntarget: sample", 1))
			local briefFile = `{project}/.artifacts/briefs/queued/say-hello.md`
			write(briefFile, briefText)
			local wfFile = sprintWorkflow(base)
			local created = workflow.create({
				file = wfFile,
				root = jigRoot,
				runs = `{base}/runs`,
				inputs = { brief = briefFile },
				policy = "interactive",
				implementations = impl,
			})
			workflow.resume({ dir = created.dir, implementations = impl })
			local driven = shared.drive(created.dir, "good", impl)
			local cmdCheck = commandsCheckOf(driven)
			local details: any = if cmdCheck then cmdCheck.details else nil
			local seated: { any } = if details and typeof(details.seated) == "table" then details.seated else {}

			local luneEntry: any = nil
			local luteEntry: any = nil
			for _, item in seated do
				if item.id == "api-lune" then
					luneEntry = item
				elseif item.id == "api-lute" then
					luteEntry = item
				end
			end

			local projectStatus = trim(git(project, { "status", "--porcelain" }).stdout)
			local hashAfter = schema.install.hashTree(installedPack)
			local localRcData = if runtime.isFile(localRc)
				then runtime.jsonDecode(runtime.readFile(localRc)) :: any
				else nil
			local localApiAlias = if localRcData and typeof(localRcData.aliases) == "table"
				then localRcData.aliases.jig
				else ""
			local localApiDir = `{project}/.jig/local/api`
			local localApiIsolated = localApiAlias == "./api"
				and runtime.isFile(`{localApiDir}/init.luau`)
				and runtime.isFile(`{localApiDir}/version.luau`)
				and runtime.isFile(`{localApiDir}/runtime/init.luau`)
				and runtime.isFile(`{localApiDir}/glob.luau`)
				and runtime.isFile(`{localApiDir}/commits.luau`)
				and runtime.isFile(`{localApiDir}/changes.luau`)
				and runtime.isFile(`{localApiDir}/comments.luau`)
				and runtime.isFile(`{localApiDir}/findings.luau`)
				and not schema.locate.isInside(localApiDir, ROOT)
			local noAuthoredRc = not runtime.isFile(`{project}/.luaurc`)
				and not runtime.isFile(`{project}/.jig/.luaurc`)
				and not runtime.isFile(`{installedPack}/.luaurc`)

			local luteLogText = if luteEntry and luteEntry.log and runtime.isFile(`{driven.dir}/{luteEntry.log}`)
				then runtime.readFile(`{driven.dir}/{luteEntry.log}`)
				else ""
			report(
				inst.ok
					and runtime.isFile(localRc)
					and localApiIsolated
					and noAuthoredRc
					and hashBefore == lockedSha
					and hashAfter == lockedSha
					and projectStatus == ""
					and cmdCheck ~= nil
					and cmdCheck.ok
					and luneEntry ~= nil
					and luneEntry.ok == true
					and contains(luneEntry.summary, `helper check passed on lune with api {jigApi.version}`)
					and luteEntry ~= nil
					and luteEntry.ok == true
					and contains(luteEntry.summary, `helper check passed on lute with api {jigApi.version}`),
				"external pack installed outside jig runs @jig/runtime, @jig/glob, and @jig/commits under both Lune and Lute via isolated .jig/local/api/ without editing pack or authored files",
				`inst={tostring(inst.ok)}; alias={tostring(localApiAlias)}; cmd={if cmdCheck then cmdCheck.summary else "missing"}; lune={tostring(luneEntry and luneEntry.summary)}; lute={tostring(luteEntry and luteEntry.summary)}; luteLog={trim(luteLogText)}`
			)

			-- Verify `.luaurc` under `.jig/local/` never lets an installed pack
			-- reach private jig modules via `@jig/..` traversal, `@jig/<private>`,
			-- or internal aliases under either Lune or Lute.
			local probeDir = `{project}/.jig/local/packs/private-probe`
			local blockedSpecs = {
				"@jig/../gates",
				"@jig/../schema",
				"@jig/../../src/gates",
				"@jig/../../../src/gates",
				"@jig/harness",
				"@jig/workflow",
				"@jig/schema",
				"@jig/gates",
				"@jig/scope",
				"@jig/work",
				"@runtime",
				"@schema",
				"@harness",
				"@gates",
			}
			local luneLeaks: { string } = {}
			local luteLeaks: { string } = {}
			for index, spec in blockedSpecs do
				local script = `{probeDir}/probe-{index}.luau`
				write(script, privateProbeScript(spec))
				local luneRes = runtime.run(LUNE_EXE, { "run", script }, { cwd = project })
				if luneRes.ok or contains(luneRes.stdout, "UNEXPECTED-LOAD") then
					table.insert(luneLeaks, spec)
				end
				local luteRes = runtime.run(LUTE_EXE, { "run", script }, { cwd = project })
				if luteRes.ok or contains(luteRes.stdout, "UNEXPECTED-LOAD") then
					table.insert(luteLeaks, spec)
				end
			end
			workspace.remove(runtime, probeDir)

			report(
				#luneLeaks == 0 and #luteLeaks == 0,
				"requiring private jig modules (including @jig/../gates, @jig/../schema, @jig/../../src/gates) from an installed pack fails under both Lune and Lute",
				`blocked={#blockedSpecs}; luneLeaks={table.concat(luneLeaks, ",")}; luteLeaks={table.concat(luteLeaks, ",")}`
			)

			-- Verify a bundled pack inside jig's own tree (packs/versions) runs
			-- isolated outside jig's tree so `@jig/..` traversal and private
			-- aliases fail under both Lune and Lute.
			local bundledProject = `{base}/bundled-project`
			initRepo(bundledProject)
			write(`{bundledProject}/src/hello.txt`, "hello\n")
			write(`{bundledProject}/docs/guide.md`, "# Guide\n")
			write(`{bundledProject}/build.luau`, 'print("BUILD-OK")\n')
			write(`{bundledProject}/README.md`, "# Bundled\n")
			write(`{bundledProject}/package.json`, { name = "bundled-sample", version = "0.1.0" })
			commitAll(bundledProject, "feat: add bundled sample project")
			write(`{bundledProject}/.git/info/exclude`, ".jig/\n.artifacts/\n")
			local bundledLocalPack = `{bundledProject}/.jig/packs/bundled-sample`
			write(`{bundledLocalPack}/pack.json`, {
				id = "bundled-sample",
				version = "0.1.0",
				extends = { "base@0.2.0" },
				roles = { "roles/engineer.json", "roles/technical-writer.json" },
			})
			write(`{bundledLocalPack}/roles/engineer.json`, {
				id = "engineer",
				owns = { ["bundled-sample"] = { "src/**", "build.luau", "package.json" } },
				reads = { targets = { ["bundled-sample"] = { "src/**", "build.luau", "package.json", "docs/**", "README.md" } } },
				exposes = { ["bundled-sample"] = { "build.luau" } },
			})
			write(`{bundledLocalPack}/roles/technical-writer.json`, {
				id = "technical-writer",
				owns = { ["bundled-sample"] = { "docs/**", "README.md" } },
				reads = { targets = { ["bundled-sample"] = { "docs/**", "README.md" } } },
				forbids = { paths = { ["bundled-sample"] = { "src/**" } }, vocabulary = { "internal" } },
				exposes = { ["bundled-sample"] = { "docs/**", "README.md" } },
			})
			write(`{bundledProject}/.jig/jig.json`, {
				id = "bundled-sample",
				pack = "./packs/bundled-sample",
				worktrees = "../{id}-runs",
				seats = {
					["jig/versions"] = {
						version = "0.1.0",
						settings = {
							scheme = "semver",
							declared = {
								{ file = "package.json", key = "version" },
							},
						},
					},
				},
			})
			local bundledBriefText = (string.gsub(runtime.readFile(`{fixtures.DIR}/brief.md`), "\ntarget: example", "\ntarget: bundled-sample", 1))
			local bundledBriefFile = `{bundledProject}/.artifacts/briefs/queued/say-hello.md`
			write(bundledBriefFile, bundledBriefText)
			local bundledCreated = workflow.create({
				file = wfFile,
				root = ROOT,
				runs = `{base}/bundled-runs`,
				inputs = { brief = bundledBriefFile },
				policy = "interactive",
				implementations = impl,
			})
			workflow.resume({ dir = bundledCreated.dir, implementations = impl })
			local bundledDriven = shared.drive(bundledCreated.dir, "good", impl)
			local bundledCmd = commandsCheckOf(bundledDriven)
			local bundledDetails: any = if bundledCmd then bundledCmd.details else nil
			local bundledSeated: { any } = if bundledDetails and typeof(bundledDetails.seated) == "table"
				then bundledDetails.seated
				else {}
			local bundledStageDir = `{bundledDriven.dir}/packs/jig-versions-versions`
			local bundledRcPath = `{bundledDriven.dir}/packs/.luaurc`
			local bundledRcData = if runtime.isFile(bundledRcPath)
				then runtime.jsonDecode(runtime.readFile(bundledRcPath)) :: any
				else nil
			local bundledCommand = if #bundledSeated > 0 and typeof(bundledSeated[1].command) == "string"
				then bundledSeated[1].command
				else ""
			local bundledLuneLeaks: { string } = {}
			local bundledLuteLeaks: { string } = {}
			local bundledPosScript = `{bundledStageDir}/_api-ok-probe.luau`
			write(
				bundledPosScript,
				'local r = require("@jig/runtime")\nlocal g = require("@jig/glob")\nlocal c = require("@jig/commits")\nif typeof(g.compile) ~= "function" or typeof(c.parse) ~= "function" then r.exit(1) end\nr.print("OK-" .. r.name)\n'
			)
			local bundledPosLune = runtime.run(LUNE_EXE, { "run", bundledPosScript }, { cwd = bundledProject })
			local bundledPosLute = runtime.run(LUTE_EXE, { "run", bundledPosScript }, { cwd = bundledProject })
			for index, spec in blockedSpecs do
				local script = `{bundledStageDir}/_escape-probe-{index}.luau`
				write(script, privateProbeScript(spec))
				local luneRes = runtime.run(LUNE_EXE, { "run", script }, { cwd = bundledProject })
				if luneRes.ok or contains(luneRes.stdout, "UNEXPECTED-LOAD") then
					table.insert(bundledLuneLeaks, spec)
				end
				local luteRes = runtime.run(LUTE_EXE, { "run", script }, { cwd = bundledProject })
				if luteRes.ok or contains(luteRes.stdout, "UNEXPECTED-LOAD") then
					table.insert(bundledLuteLeaks, spec)
				end
			end
			report(
				bundledCmd ~= nil
					and bundledCmd.ok
					and contains(bundledCommand, bundledStageDir)
					and not contains(bundledCommand, `{ROOT}/packs/versions`)
					and not runtime.isFile(`{ROOT}/packs/versions/.luaurc`)
					and bundledRcData ~= nil
					and typeof(bundledRcData.aliases) == "table"
					and bundledRcData.aliases.jig == "./api"
					and runtime.isFile(`{bundledDriven.dir}/packs/api/version.luau`)
					and bundledPosLune.ok
					and contains(bundledPosLune.stdout, "OK-lune")
					and bundledPosLute.ok
					and contains(bundledPosLute.stdout, "OK-lute")
					and #bundledLuneLeaks == 0
					and #bundledLuteLeaks == 0,
				"bundled pack inside jig's tree runs isolated outside jig so @jig/../gates, @jig/../schema, and @jig/../../src/gates fail under both Lune and Lute",
				`cmd={if bundledCmd then bundledCmd.summary else "missing"}; luneLeaks={table.concat(bundledLuneLeaks, ",")}; luteLeaks={table.concat(bundledLuteLeaks, ",")}`
			)
			cleanupView(bundledDriven)

			-- Verify staging outside `.jig/local/`: a pack under a separate
			-- root outside jig's tree with no `.luaurc` runs under both Lune
			-- and Lute via the run folder without writing into the pack.
			local externalRoot = `{base}/external-root`
			fixtures.copyTree(`{ROOT}/packs/base`, `{externalRoot}/packs/base`)
			fixtures.copyTree(`{ROOT}/schemas`, `{externalRoot}/schemas`)
			local unconfiguredPack = `{externalRoot}/packs/ext-staged`
			write(`{unconfiguredPack}/pack.json`, {
				id = "ext-staged",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				requires = { jig = `^{jigApi.version}` },
				roles = runtime.jsonArray({}),
				checks = {
					{
						id = "staged-lune",
						claim = "Staged pack check passes on Lune",
						run = { LUNE_EXE, "run", "{pack}/check.luau", "{snapshot}", "{settings}" },
					},
					{
						id = "staged-lute",
						claim = "Staged pack check passes on Lute",
						run = { LUTE_EXE, "run", "{pack}/check.luau", "{snapshot}", "{settings}" },
					},
				},
			})
			write(`{unconfiguredPack}/check.luau`, CHECK_SCRIPT)
			local sf = fixtures.new(nil)
			fixtures.copyTree(unconfiguredPack, `{sf.root}/packs/ext-staged`)
			local sfTargetPath = `{sf.root}/targets/example.json`
			local sfTarget = runtime.jsonDecode(runtime.readFile(sfTargetPath)) :: { [string]: any }
			sfTarget.seats = {
				["jig/ext-staged"] = {
					version = "0.1.0",
					settings = { glob = "src/**/*.txt" },
				},
			}
			write(sfTargetPath, sfTarget)
			local stagedStarted = shared.start(sf, "interactive", wfFile, impl)
			local stagedDriven = shared.drive(stagedStarted.dir, "good", impl)
			local stagedCmd = commandsCheckOf(stagedDriven)
			local stagedRc = `{stagedDriven.dir}/packs/.luaurc`
			local stagedRcData = if runtime.isFile(stagedRc)
				then runtime.jsonDecode(runtime.readFile(stagedRc)) :: any
				else nil
			local stagedNoWrite = not runtime.isFile(`{sf.root}/.luaurc`)
				and not runtime.isFile(`{sf.root}/packs/.luaurc`)
				and not runtime.isFile(`{sf.root}/packs/ext-staged/.luaurc`)
				and stagedRcData ~= nil
				and typeof(stagedRcData.aliases) == "table"
				and stagedRcData.aliases.jig == "./api"
				and runtime.isFile(`{stagedDriven.dir}/packs/api/version.luau`)
			report(
				stagedCmd ~= nil and stagedCmd.ok and stagedNoWrite,
				"a pack outside jig and outside .jig/local/ resolves @jig through the run folder's isolated api copy without writing into the pack",
				if stagedCmd then stagedCmd.summary else "missing commands check"
			)
			cleanupView(stagedDriven)
			workspace.remove(runtime, sf.base)

			-- Deleting .jig/local/.luaurc or leaving a stale API version under
			-- .jig/local/api/ is restored and refreshed by gates.commands.
			runtime.removeFile(localRc)
			write(`{localApiDir}/.api-version`, "0.0.1\nstale\n")
			write(`{localApiDir}/version.luau`, 'return "0.0.1"\n')
			write(`{localApiDir}/obsolete.luau`, "return true\n")
			local briefFile2 = `{project}/.artifacts/briefs/queued/say-hello-2.md`
			write(briefFile2, (string.gsub(briefText, "id: say%-hello", "id: say-hello-2", 1)))
			local created2 = workflow.create({
				file = wfFile,
				root = jigRoot,
				runs = `{base}/runs2`,
				inputs = { brief = briefFile2 },
				policy = "interactive",
				implementations = impl,
			})
			workflow.resume({ dir = created2.dir, implementations = impl })
			local driven2 = shared.drive(created2.dir, "good", impl)
			local cmdCheck2 = commandsCheckOf(driven2)
			local refreshedVersion = if runtime.isFile(`{localApiDir}/version.luau`)
				then runtime.readFile(`{localApiDir}/version.luau`)
				else ""
			report(
				cmdCheck2 ~= nil
					and cmdCheck2.ok
					and runtime.isFile(localRc)
					and contains(refreshedVersion, jigApi.version)
					and not runtime.isFile(`{localApiDir}/obsolete.luau`),
				"gates.commands restores .jig/local/.luaurc and refreshes .jig/local/api/ when the API version changes",
				if cmdCheck2 then cmdCheck2.summary else "missing commands check"
			)

			cleanupView(driven)
			cleanupView(driven2)
		end

		-- 3. A pack whose requires.jig excludes the running API version fails
		--    to load (directly, via extends, via seats, and via jig validate)
		--    with a message naming both the required range and the running API version.
		do
			local incompatRange = ">=9.0.0"
			local incompatDir = `{base}/incompat-pack`
			write(`{incompatDir}/pack.json`, {
				id = "future-pack",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				requires = {
					jig = incompatRange,
				},
				roles = runtime.jsonArray({}),
			})

			local loaded, loadIssues = schema.load.pack(incompatDir, { person = false })
			local loadJoined = table.concat(loadIssues, "; ")
			report(
				loaded == nil
					and contains(loadJoined, incompatRange)
					and contains(loadJoined, jigApi.version),
				"schema.load.pack refuses a pack whose requires.jig excludes the API version, naming both versions",
				loadJoined
			)

			-- A child pack extending an incompatible lower layer also fails naming both versions.
			local childDir = `{base}/child-of-future`
			write(`{childDir}/pack.json`, {
				id = "child-pack",
				version = "0.1.0",
				extends = { "future-pack@0.1.0" },
				roles = runtime.jsonArray({}),
			})
			-- Place future-pack beside child-of-future under packs/<id> for fallback lookup.
			local packsTree = `{base}/incompat-tree/packs`
			fixtures.copyTree(incompatDir, `{packsTree}/future-pack`)
			fixtures.copyTree(childDir, `{packsTree}/child-pack`)
			local childLoaded, childIssues = schema.load.pack(`{packsTree}/child-pack`, { person = false, packs = packsTree })
			local childJoined = table.concat(childIssues, "; ")
			report(
				childLoaded == nil
					and contains(childJoined, incompatRange)
					and contains(childJoined, jigApi.version),
				"extending a pack whose requires.jig excludes the API version fails to load, naming both versions",
				childJoined
			)

			-- A seated pack whose requires.jig excludes the API version fails schema.load.seats and jig validate.
			local target: schema.Target = {
				id = "example",
				path = ".",
				pack = "base@0.2.0",
				seats = {
					["jig/future-pack"] = {
						version = "0.1.0",
						settings = {},
					},
				},
			}
			local seats, seatIssues = schema.load.seats(target, { root = `{base}/incompat-tree` })
			local seatJoined = table.concat(seatIssues, "; ")
			local valRes = jig({ "validate", incompatDir })
			local valOut = trim(valRes.stdout .. valRes.stderr)
			report(
				seats == nil
					and contains(seatJoined, incompatRange)
					and contains(seatJoined, jigApi.version)
					and not valRes.ok
					and contains(valOut, incompatRange)
					and contains(valOut, jigApi.version),
				"schema.load.seats and jig validate refuse an incompatible requires.jig, naming both versions",
				`seats={seatJoined}; validate={valOut}`
			)

			-- A compatible range (^0.2.0) loads cleanly.
			local compatDir = `{base}/compat-pack`
			write(`{compatDir}/pack.json`, {
				id = "compat-pack",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				requires = {
					jig = "^0.2.0",
				},
				roles = runtime.jsonArray({}),
			})
			local compatLoaded, compatIssues = schema.load.pack(compatDir, { person = false })
			report(
				compatLoaded ~= nil and #compatIssues == 0,
				"a pack whose requires.jig is ^0.2.0 loads cleanly",
				table.concat(compatIssues, "; ")
			)
		end

		-- 4. packs/versions and packs/pins contain no import outside @jig/ and their own files.
		do
			local badImports: { string } = {}
			local checkedFiles = 0
			for _, packName in { "versions", "pins" } do
				local packDir = `{ROOT}/packs/{packName}`
				local manifest = runtime.jsonDecode(runtime.readFile(`{packDir}/pack.json`)) :: { [string]: any }
				if typeof(manifest.requires) ~= "table" or typeof((manifest.requires :: any).jig) ~= "string" then
					table.insert(badImports, `packs/{packName}/pack.json: missing requires.jig`)
				end
				for _, rel in collectLuauFiles(packDir) do
					checkedFiles += 1
					local source = runtime.readFile(`{packDir}/{rel}`)
					for _, spec in imports.specs(source) do
						local isJigApi = spec == "@jig" or string.sub(spec, 1, 5) == "@jig/"
						local isOwn = string.sub(spec, 1, 2) == "./" or string.sub(spec, 1, 6) == "@self/"
						if isJigApi then
							if string.find(spec, "..", 1, true) ~= nil then
								table.insert(badImports, `packs/{packName}/{rel}: {spec} (traversal)`)
							end
						elseif not isOwn then
							table.insert(badImports, `packs/{packName}/{rel}: {spec}`)
						end
					end
				end
			end
			report(
				checkedFiles > 0 and #badImports == 0,
				"packs/versions and packs/pins contain no import outside @jig/ and their own files, and declare requires.jig",
				if #badImports == 0 then `checked {checkedFiles} file(s)` else table.concat(badImports, "; ")
			)
		end
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "pack-api test completed without error", tostring(errRun))
	end
end
