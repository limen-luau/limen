--!strict
-- Installed packs live under `.limen/local/packs/<id>/`, keeping `.limen/packs/`
-- strictly for packs the project authors itself, while `.limen/limen.lock` stays at
-- `.limen/limen.lock`. Covers fresh install, rebuild after deleting `.limen/local/`,
-- moving an existing project from `.limen/packs/<id>/`, protecting the project's
-- own pack and non-matching folders, partial installs, `.limen/local/` target
-- pack rejection, and catalog `target-installed` origin reporting.
--
-- Run from tests/run or tests/only places.

local catalog = require("@catalog")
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

local function norm(path: string): string
	return string.lower((string.gsub(schema.locate.normalize(path), "/+$", "")))
end

local function limen(args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{ROOT}/limen.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { LIMEN_PERSON = "" } })
end

local function commitAll(repo: string, message: string): string
	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", message })
	return trim(git(repo, { "rev-parse", "HEAD" }).stdout)
end

local function initRepo(dir: string)
	workspace.makeDirs(runtime :: any, dir)
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })
end

local function buildPackRepo(dir: string, id: string, version: string): string
	initRepo(dir)
	write(`{dir}/README.md`, `# {id}\n\nReusable external pack for places tests.\n`)
	write(`{dir}/pack.json`, {
		id = id,
		version = version,
		extends = { "base@0.2.0" },
		roles = runtime.jsonArray({}),
		policies = { commits = "policies/commits.json" },
		checks = {
			{
				id = "place-check",
				claim = "The sourced pack check passes",
				run = { runtime.executable, "run", "{pack}/check.luau", "{snapshot}", "{settings}" },
			},
		},
	})
	write(`{dir}/policies/commits.json`, {
		id = "commits",
		version = version,
		source = `the {id} pack`,
		rules = {
			{ id = "header-length", max = 80 },
		},
	})
	write(`{dir}/guides/shared.md`, `# Shared Guide\n\nGuidance from {id} {version}.\n`)
	write(`{dir}/check.luau`, `print("{id} {version} passed")\n`)
	local sha = commitAll(dir, `feat: release {id} {version}`)
	git(dir, { "tag", `v{version}` })
	return sha
end

local function writeLocalPack(packDir: string, packId: string, targetId: string, extends: { string })
	write(`{packDir}/README.md`, `# {packId}\n\nProject-authored local pack.\n`)
	write(`{packDir}/pack.json`, {
		id = packId,
		version = "0.1.0",
		extends = runtime.jsonArray(extends),
		roles = { "roles/engineer.json", "roles/technical-writer.json" },
	})
	write(`{packDir}/roles/engineer.json`, {
		id = "engineer",
		owns = { [targetId] = { "src/**" } },
		reads = {
			targets = { [targetId] = { "src/**", "docs/**" } },
			pack = { "roles/engineer.json" },
		},
	})
	write(`{packDir}/roles/technical-writer.json`, {
		id = "technical-writer",
		owns = { [targetId] = { "docs/**" } },
		reads = {
			targets = { [targetId] = { "docs/**" } },
			pack = { "roles/technical-writer.json" },
		},
		forbids = { paths = { [targetId] = { "src/**" } }, vocabulary = runtime.jsonArray({}) },
		exposes = { [targetId] = { "docs/**" } },
	})
end

local function makeProjectRepo(repo: string)
	write(`{repo}/src/app.txt`, "hello\n")
	write(`{repo}/docs/guide.md`, "# Guide\n")
	initRepo(repo)
	commitAll(repo, "feat: add sample project")
	write(`{repo}/.git/info/exclude`, ".limen/\n")
end

local function sortedEntries(dir: string): { string }
	local out = if runtime.isDir(dir) then runtime.listDir(dir) else {}
	table.sort(out)
	return out
end

local function layerVersions(loaded: schema.LoadedPack?): string
	local out: { string } = {}
	for _, layer in if loaded then loaded.layers else {} do
		table.insert(out, `{layer.id}@{layer.version}`)
	end
	return table.concat(out, ",")
end

return function(report: Report)
	local base = scratch("places")
	local okRun, errRun = pcall(function()
		local sharedRepo = `{base}/repos/shared-pack`
		local sameIdRepo = `{base}/repos/sample`
		local sharedCommit = buildPackRepo(sharedRepo, "shared-pack", "0.1.0")
		buildPackRepo(sameIdRepo, "sample", "0.2.0")

		-- 1. Fresh install writes sourced pack to .limen/local/packs/<id>/,
		--    nothing new under .limen/packs/, and composition loads from there.
		local repo = `{base}/sample-project`
		makeProjectRepo(repo)
		writeLocalPack(`{repo}/.limen/packs/sample`, "sample", "sample", { "shared-pack@0.1.0" })
		write(`{repo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["shared-pack"] = "../../repos/shared-pack",
			},
		})

		local packsBefore = table.concat(sortedEntries(`{repo}/.limen/packs`), ",")
		local inst1 = limen({ "install", repo })
		local packsAfter = table.concat(sortedEntries(`{repo}/.limen/packs`), ",")
		local localPacksAfter = table.concat(sortedEntries(`{repo}/.limen/local/packs`), ",")
		local installedDir = `{repo}/.limen/local/packs/shared-pack`
		local lockFile = `{repo}/.limen/limen.lock`
		local lockText1 = if runtime.isFile(lockFile) then runtime.readFile(lockFile) else ""

		local targetFile = `{repo}/.limen/limen.json`
		local target = schema.load.target(targetFile) :: schema.Target
		local loaded1, loadIssues1 = schema.load.packFor(target, {
			root = ROOT,
			targetFile = targetFile,
			person = false,
		})
		local val1 = limen({ "validate", repo })

		local sharedLayerDir = ""
		local localLayerDir = ""
		for _, layer in if loaded1 then loaded1.layers else {} do
			if layer.id == "shared-pack" then
				sharedLayerDir = layer.dir
			elseif layer.id == "sample" then
				localLayerDir = layer.dir
			end
		end

		report(
			inst1.ok
				and packsBefore == "sample"
				and packsAfter == "sample"
				and localPacksAfter == "shared-pack"
				and runtime.isFile(`{installedDir}/pack.json`)
				and not runtime.isDir(`{repo}/.limen/packs/shared-pack`)
				and runtime.isFile(lockFile)
				and loaded1 ~= nil
				and norm(sharedLayerDir) == norm(installedDir)
				and norm(localLayerDir) == norm(`{repo}/.limen/packs/sample`)
				and val1.ok,
			"install writes sourced pack under .limen/local/packs/<id>/ and nothing new under .limen/packs/, and composition loads from there",
			`inst={tostring(inst1.ok)}; packs={packsAfter}; localPacks={localPacksAfter}; sharedDir={sharedLayerDir}; val={tostring(val1.ok)}; issues={table.concat(loadIssues1, "; ")}`
		)

		-- 2. Deleting .limen/local/ fails resolution, and installing again gives
		--    the same lock and the same composed pack ids and versions.
		local composed1 = layerVersions(loaded1)
		workspace.remove(runtime, `{repo}/.limen/local`)
		local _, missingIssues = schema.load.packFor(target, {
			root = ROOT,
			targetFile = targetFile,
			person = false,
		})
		local inst2 = limen({ "install", repo })
		local lockText2 = if runtime.isFile(lockFile) then runtime.readFile(lockFile) else ""
		local loaded2, loadIssues2 = schema.load.packFor(target, {
			root = ROOT,
			targetFile = targetFile,
			person = false,
		})
		local composed2 = layerVersions(loaded2)
		report(
			#missingIssues == 1
				and contains(missingIssues[1], "limen install")
				and inst2.ok
				and lockText2 == lockText1
				and composed2 == composed1
				and composed2 == "base@0.2.0,shared-pack@0.1.0,sample@0.1.0",
			"deleting .limen/local/ and installing again gives the same lock and the same composed pack ids and versions",
			`sameLock={tostring(lockText2 == lockText1)}; composed1={composed1}; composed2={composed2}; issues={table.concat(loadIssues2, "; ")}`
		)

		-- 3. Partly installed .limen/local/packs/<id>/ does not count as installed.
		local originalManifest = runtime.readFile(`{installedDir}/pack.json`)
		local originalGuide = runtime.readFile(`{installedDir}/guides/shared.md`)
		runtime.removeFile(`{installedDir}/guides/shared.md`)
		local resolvedMissingFile, errMissingFile = schema.install.resolve(target, targetFile, "shared-pack", "0.1.0")
		write(`{installedDir}/guides/shared.md`, originalGuide)

		runtime.removeFile(`{installedDir}/pack.json`)
		local resolvedMissingManifest, errMissingManifest = schema.install.resolve(target, targetFile, "shared-pack", "0.1.0")
		write(`{installedDir}/pack.json`, originalManifest)
		report(
			resolvedMissingFile == nil
				and contains(errMissingFile or "", "limen install")
				and resolvedMissingManifest == nil
				and contains(errMissingManifest or "", "limen install"),
			"a partly installed .limen/local/packs/<id>/ does not count as installed",
			`missingFile={tostring(errMissingFile)}; missingManifest={tostring(errMissingManifest)}`
		)

		-- 4. Catalog lists the installed pack with origin `target-installed` at
		--    `.limen/local/packs/shared-pack` and the local pack as `target-local`.
		--    A stray unlocked folder under `.limen/local/packs/` is not listed.
		write(`{repo}/.limen/local/packs/stray/pack.json`, {
			id = "stray",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
		})
		local catDoc, catIssues = catalog.build({
			root = ROOT,
			bundled = false,
			target = repo,
			person = false,
		})
		local foundInstalled: schema.CatalogPack? = nil
		local foundLocal: schema.CatalogPack? = nil
		local foundStray = false
		for _, entry in if catDoc then catDoc.packs else {} do
			if entry.id == "shared-pack" then
				foundInstalled = entry
			elseif entry.id == "sample" then
				foundLocal = entry
			elseif entry.id == "stray" then
				foundStray = true
			end
		end
		workspace.remove(runtime, `{repo}/.limen/local/packs/stray`)
		report(
			catDoc ~= nil
				and #catIssues == 0
				and foundInstalled ~= nil
				and foundInstalled.origin == "target-installed"
				and contains(foundInstalled.location, ".limen/local/packs/shared-pack")
				and foundLocal ~= nil
				and foundLocal.origin == "target-local"
				and contains(foundLocal.location, ".limen/packs/sample")
				and not foundStray,
			"catalog lists the installed pack with origin target-installed under .limen/local/packs/ and ignores stray local folders",
			`installed={tostring(foundInstalled and foundInstalled.origin)}:{tostring(foundInstalled and foundInstalled.location)}; local={tostring(foundLocal and foundLocal.origin)}; stray={tostring(foundStray)}`
		)

		-- 5. Old layout: lock names shared-pack, present in .limen/packs/shared-pack/
		--    and absent from .limen/local/packs/shared-pack/. Resolving fails with
		--    the `limen install` message; installing moves it and removes only the
		--    old installed folder, leaving the local pack and unrelated folders.
		local oldRepo = `{base}/old-layout-project`
		makeProjectRepo(oldRepo)
		writeLocalPack(`{oldRepo}/.limen/packs/sample`, "sample", "sample", { "shared-pack@0.1.0" })
		-- An extra project-authored pack not named by the lock must stay.
		writeLocalPack(`{oldRepo}/.limen/packs/authored-extra`, "authored-extra", "sample", { "base@0.2.0" })
		fixtures.copyTree(installedDir, `{oldRepo}/.limen/packs/shared-pack`)
		local oldSha = schema.install.hashTree(`{oldRepo}/.limen/packs/shared-pack`)
		write(`{oldRepo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["shared-pack"] = "../../repos/shared-pack",
			},
		})
		write(`{oldRepo}/.limen/limen.lock`, {
			version = 1,
			packs = {
				["shared-pack"] = {
					id = "shared-pack",
					version = "0.1.0",
					source = "../../repos/shared-pack",
					commit = sharedCommit,
					sha256 = oldSha,
				},
			},
		})

		local oldTargetFile = `{oldRepo}/.limen/limen.json`
		local oldTarget = schema.load.target(oldTargetFile) :: schema.Target
		local oldResolved, oldResolveErr = schema.install.resolve(oldTarget, oldTargetFile, "shared-pack", "0.1.0")
		local oldValBefore = limen({ "validate", oldRepo })
		local oldValBeforeOut = trim(oldValBefore.stdout .. oldValBefore.stderr)
		report(
			oldResolved == nil
				and contains(oldResolveErr or "", "limen install")
				and contains(oldResolveErr or "", "shared-pack@0.1.0")
				and not oldValBefore.ok
				and contains(oldValBeforeOut, "limen install"),
			"a project in the old layout fails to resolve with a message saying to run limen install",
			`resolveErr={tostring(oldResolveErr)}; val={oldValBeforeOut}`
		)

		local moved = limen({ "install", oldRepo })
		local oldValAfter = limen({ "validate", oldRepo })
		report(
			moved.ok
				and oldValAfter.ok
				and runtime.isFile(`{oldRepo}/.limen/local/packs/shared-pack/pack.json`)
				and not runtime.isDir(`{oldRepo}/.limen/packs/shared-pack`)
				and runtime.isFile(`{oldRepo}/.limen/packs/sample/pack.json`)
				and runtime.isFile(`{oldRepo}/.limen/packs/authored-extra/pack.json`),
			"installing a project in the old layout moves the installed pack and removes only the old installed folder",
			`moved={tostring(moved.ok)}; val={tostring(oldValAfter.ok)}; oldRemoved={tostring(not runtime.isDir(`{oldRepo}/.limen/packs/shared-pack`))}; localKept={tostring(runtime.isFile(`{oldRepo}/.limen/packs/sample/pack.json`))}`
		)

		-- 6. A project's own pack is never removed even if its id matches a locked
		--    sourced pack, and a folder whose pack.json has a different id is kept.
		local protectRepo = `{base}/protect-project`
		makeProjectRepo(protectRepo)
		writeLocalPack(`{protectRepo}/.limen/packs/sample`, "sample", "sample", { "shared-pack@0.1.0" })
		-- Folder at `.limen/packs/shared-pack` whose pack.json declares a different id must stay.
		write(`{protectRepo}/.limen/packs/shared-pack/pack.json`, {
			id = "not-shared-pack",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
		})
		write(`{protectRepo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			sources = {
				["shared-pack"] = "../../repos/shared-pack",
				sample = "../../repos/sample",
			},
			seats = {
				sample = {
					version = "0.2.0",
					settings = {},
				},
			},
		})
		local protInst = limen({ "install", protectRepo })
		local protVal = limen({ "validate", protectRepo })
		report(
			protInst.ok
				and protVal.ok
				and runtime.isFile(`{protectRepo}/.limen/packs/sample/pack.json`)
				and runtime.isFile(`{protectRepo}/.limen/packs/shared-pack/pack.json`)
				and runtime.isFile(`{protectRepo}/.limen/local/packs/sample/pack.json`)
				and runtime.isFile(`{protectRepo}/.limen/local/packs/shared-pack/pack.json`),
			"install never removes the project's own pack even if its id matches a locked pack, nor a folder with a different pack id",
			`inst={tostring(protInst.ok)}; val={tostring(protVal.ok)}; out={trim(protInst.stdout .. protInst.stderr)}`
		)

		-- 7. A `./` target pack inside `.limen/local/` is refused (case-insensitively)
		--    by both install and load.packFor.
		local badLocalRepo = `{base}/bad-local-project`
		makeProjectRepo(badLocalRepo)
		writeLocalPack(`{badLocalRepo}/.limen/local/packs/sample`, "sample", "sample", { "base@0.2.0" })
		write(`{badLocalRepo}/.limen/limen.json`, {
			id = "sample",
			pack = "./LOCAL/packs/sample",
		})
		local badTargetFile = `{badLocalRepo}/.limen/limen.json`
		local badTarget = schema.load.target(badTargetFile) :: schema.Target
		local badInstalled, badInstIssues = schema.install.run(badTarget, badTargetFile)
		local badLoaded, badLoadIssues = schema.load.packFor(badTarget, {
			root = ROOT,
			targetFile = badTargetFile,
			person = false,
		})
		report(
			badInstalled == nil
				and contains(table.concat(badInstIssues, "; "), ".limen/local/")
				and badLoaded == nil
				and contains(table.concat(badLoadIssues, "; "), ".limen/local/"),
			"a ./ target pack inside .limen/local/ is refused by install and load.packFor (case-insensitively)",
			`inst={table.concat(badInstIssues, "; ")}; load={table.concat(badLoadIssues, "; ")}`
		)
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "places test completed without error", tostring(errRun))
	end
end
