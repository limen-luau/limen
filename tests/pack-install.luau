--!strict
-- Sourced packs: packs living in their own git repositories, released by tags
-- `vX.Y.Z`, declared under `sources` in `.limen/limen.json`, installed by
-- `limen install <target dir>` into `.limen/local/packs/<id>/` with `.limen/limen.lock`,
-- resolved offline against that lock, and carried in packet provenance.
--
-- Run from tests/run or tests/only pack-install.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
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

-- Creates a fixture pack git repository with tags v0.1.0, v0.2.0, a
-- disagreeing tag v0.3.0 (whose pack.json still says 0.2.0), and a branch
-- v0.4.0 with no matching tag.
local function buildPackRepo(dir: string): { commit010: string, commit020: string }
	workspace.makeDirs(runtime :: any, dir)
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })

	write(`{dir}/pack.json`, {
		id = "shared-pack",
		version = "0.1.0",
		extends = { "base@0.2.0" },
		roles = runtime.jsonArray({}),
		policies = { commits = "policies/commits.json" },
		checks = {
			{
				id = "shared-check",
				claim = "The installed shared check passes",
				run = { runtime.executable, "run", "{pack}/check.luau", "{snapshot}", "{settings}" },
			},
		},
	})
	write(`{dir}/policies/commits.json`, {
		id = "commits",
		version = "0.1.0",
		source = "the shared pack",
		rules = {
			{ id = "header-length", max = 80 },
		},
	})
	write(`{dir}/guides/shared.md`, "# Shared Guide\n\nVersion 0.1.0 guidance.\n")
	write(`{dir}/check.luau`, 'print("shared-check 0.1.0 passed")\n')
	local commit010 = commitAll(dir, "feat: release shared-pack 0.1.0")
	git(dir, { "tag", "v0.1.0" })

	write(`{dir}/pack.json`, {
		id = "shared-pack",
		version = "0.2.0",
		extends = { "base@0.2.0" },
		roles = runtime.jsonArray({}),
		policies = { commits = "policies/commits.json" },
		checks = {
			{
				id = "shared-check",
				claim = "The installed shared check passes",
				run = { runtime.executable, "run", "{pack}/check.luau", "{snapshot}", "{settings}" },
			},
		},
	})
	write(`{dir}/guides/shared.md`, "# Shared Guide\n\nVersion 0.2.0 guidance.\n")
	write(`{dir}/check.luau`, 'print("shared-check 0.2.0 passed")\n')
	local commit020 = commitAll(dir, "feat: release shared-pack 0.2.0")
	git(dir, { "tag", "v0.2.0" })
	-- Tag v0.3.0 points to commit020 whose pack.json still declares 0.2.0.
	git(dir, { "tag", "v0.3.0" })

	-- A branch named v0.4.0 (not a tag) so fetch-by-tag rejects it.
	git(dir, { "checkout", "-q", "-b", "v0.4.0" })
	write(`{dir}/pack.json`, {
		id = "shared-pack",
		version = "0.4.0",
		extends = { "base@0.2.0" },
		roles = runtime.jsonArray({}),
	})
	commitAll(dir, "feat: unreleased branch v0.4.0")
	git(dir, { "checkout", "-q", "main" })

	return { commit010 = commit010, commit020 = commit020 }
end

local function writeLocalPack(repo: string, sharedVersion: string)
	local packDir = `{repo}/.limen/packs/sample`
	write(`{packDir}/pack.json`, {
		id = "sample",
		version = "0.1.0",
		extends = { `shared-pack@{sharedVersion}` },
		roles = { "roles/engineer.json", "roles/technical-writer.json" },
	})
	write(`{packDir}/roles/engineer.json`, {
		id = "engineer",
		owns = { sample = { "src/**", "build.luau" } },
		reads = {
			targets = { sample = { "src/**", "build.luau", "docs/**", "README.md" } },
			pack = { "roles/engineer.json", "guides/shared.md" },
		},
		exposes = { sample = { "build.luau" } },
	})
	write(`{packDir}/roles/technical-writer.json`, {
		id = "technical-writer",
		owns = { sample = { "docs/**", "README.md" } },
		reads = {
			targets = { sample = { "docs/**", "README.md" } },
			pack = { "roles/technical-writer.json" },
		},
		forbids = { paths = { sample = { "src/**" } }, vocabulary = { "internal" } },
		exposes = { sample = { "docs/**", "README.md" } },
	})
end

local function writeTarget(repo: string, sourceRef: string, seatVersion: string)
	write(`{repo}/.limen/limen.json`, {
		id = "sample",
		pack = "./packs/sample",
		worktrees = "../{id}-runs",
		sources = {
			["shared-pack"] = sourceRef,
		},
		seats = {
			["shared-pack"] = {
				version = seatVersion,
				settings = { strict = true },
			},
		},
	})
end

local function sprintWorkflow(base: string): string
	local file = `{base}/sprint-install.json`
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
	local temp = `{runtime.tempDir()}/limen/{view.run.id}`
	if runtime.isDir(temp) then
		pcall(workspace.remove, runtime, temp)
	end
end

return function(report: Report)
	local impl = shared.registry()
	local base = scratch("pack-install")
	local limenRoot = `{base}/limen-root`
	local packRepo = `{base}/shared-pack-repo`
	local repo = `{base}/sample-project`
	local relativeSource = "../../shared-pack-repo"

	local okRun, errRun = pcall(function()
		workspace.makeDirs(runtime :: any, `{limenRoot}/targets`)
		fixtures.copyTree(`{ROOT}/packs/base`, `{limenRoot}/packs/base`)
		fixtures.copyTree(`{ROOT}/schemas`, `{limenRoot}/schemas`)

		local commits = buildPackRepo(packRepo)

		-- Build the target repository; exclude `.limen/` and `.artifacts/` locally
		-- in `.git/info/exclude`, never in tracked `.gitignore`.
		write(`{repo}/src/hello.txt`, "hello\n")
		write(`{repo}/docs/guide.md`, "# Guide\n")
		write(`{repo}/build.luau`, 'print("BUILD-OK")\n')
		write(`{repo}/README.md`, "# Sample\n")
		git(repo, { "init", "-q", "-b", "main" })
		git(repo, { "config", "user.name", "Fixture" })
		git(repo, { "config", "user.email", "fixture@example.invalid" })
		commitAll(repo, "feat: add sample project")
		write(`{repo}/.git/info/exclude`, ".limen/\n.artifacts/\n")

		writeLocalPack(repo, "0.1.0")
		writeTarget(repo, relativeSource, "0.1.0")

		-- 1. Before install: limen validate refuses naming the pack and saying to run limen install.
		local beforeVal = limen({ "validate", repo })
		local beforeOut = trim(beforeVal.stdout .. beforeVal.stderr)
		report(
			not beforeVal.ok
				and contains(beforeOut, "shared-pack@0.1.0")
				and contains(beforeOut, "limen install"),
			"before install, limen validate refuses naming the sourced pack and saying to run limen install",
			beforeOut
		)

		-- 2. limen install fetches v0.1.0 into .limen/local/packs/shared-pack/ (no .git),
		--    writes .limen/limen.lock, keeps git status clean, and prints what it installed.
		local inst010 = limen({ "install", repo })
		local inst010Out = trim(inst010.stdout .. inst010.stderr)
		local installedDir = `{repo}/.limen/local/packs/shared-pack`
		local lockFile = `{repo}/.limen/limen.lock`
		local lockData = if runtime.isFile(lockFile) then runtime.jsonDecode(runtime.readFile(lockFile)) :: any else nil
		local lockEntry = if lockData and typeof(lockData.packs) == "table" then lockData.packs["shared-pack"] else nil
		local expectedSha010 = schema.install.hashTree(installedDir)
		local repoStatus = trim(git(repo, { "status", "--porcelain" }).stdout)

		report(
			inst010.ok
				and contains(inst010Out, "shared-pack@0.1.0")
				and runtime.isFile(`{installedDir}/pack.json`)
				and runtime.isFile(`{installedDir}/guides/shared.md`)
				and not runtime.isDir(`{installedDir}/.git`)
				and not runtime.isFile(`{installedDir}/.git`)
				and lockEntry ~= nil
				and lockEntry.id == "shared-pack"
				and lockEntry.version == "0.1.0"
				and lockEntry.source == relativeSource
				and lockEntry.commit == commits.commit010
				and lockEntry.sha256 == expectedSha010
				and repoStatus == ""
				and not runtime.isFile(`{repo}/.gitignore`),
			"limen install writes installed pack files (no .git) and .limen/limen.lock with commit and hash without dirtying git",
			`ok={tostring(inst010.ok)}; commit={tostring(lockEntry and lockEntry.commit)}; status={string.format("%q", repoStatus)}; out={inst010Out}`
		)

		local afterVal = limen({ "validate", repo })
		report(
			afterVal.ok and contains(afterVal.stdout, "target sample is valid"),
			"after install, limen validate passes for the target with sourced extends and seat",
			trim(afterVal.stdout .. afterVal.stderr)
		)

		-- 3. A run's packet carries the installed layer, its guide, its seat check,
		--    and source + commit provenance beside file and sha256.
		local briefText = (string.gsub(runtime.readFile(`{fixtures.DIR}/brief.md`), "\ntarget: example", "\ntarget: sample", 1))
		local briefFile = `{repo}/.artifacts/briefs/queued/say-hello.md`
		write(briefFile, briefText)
		local wfFile = sprintWorkflow(base)
		local created = workflow.create({
			file = wfFile,
			root = limenRoot,
			runs = `{base}/runs`,
			inputs = { brief = briefFile },
			policy = "interactive",
			implementations = impl,
		})
		workflow.resume({ dir = created.dir, implementations = impl })
		local driven = shared.drive(created.dir, "good", impl)
		local implPacket = runtime.jsonDecode(runtime.readFile(`{driven.dir}/packets/implement-1.json`)) :: any
		local implMd = runtime.readFile(`{driven.dir}/packets/implement-1.md`)
		local cmdCheck = commandsCheckOf(driven)
		local cmdDetails: any = if cmdCheck then cmdCheck.details else nil
		local seatedRes = if cmdDetails and typeof(cmdDetails.seated) == "table" then cmdDetails.seated[1] else nil

		local sharedLayer: any = nil
		for _, layer in (implPacket.sources and implPacket.sources.layers) or {} do
			if layer.id == "shared-pack" then
				sharedLayer = layer
			end
		end
		local sharedGuide = implPacket.sources and implPacket.sources.guides and implPacket.sources.guides[1]
		local sharedPolicy: any = nil
		for _, entry in (implPacket.sources and implPacket.sources.policies and implPacket.sources.policies.commits) or {} do
			if entry.pack == "shared-pack" then
				sharedPolicy = entry
			end
		end
		local sharedSeat = implPacket.sources and implPacket.sources.seats and implPacket.sources.seats[1]
		local sharedCheckSrc: any = nil
		for _, entry in (implPacket.sources and implPacket.sources.checks) or {} do
			if entry.id == "shared-check" then
				sharedCheckSrc = entry
			end
		end

		report(
			driven.checkpoint.status == "awaiting"
				and driven.awaiting ~= nil
				and driven.awaiting.node == "review"
				and contains(implMd, "Version 0.1.0 guidance.")
				and cmdCheck ~= nil
				and cmdCheck.ok
				and seatedRes ~= nil
				and seatedRes.seat == "shared-pack"
				and seatedRes.summary == "shared-check 0.1.0 passed"
				and sharedLayer ~= nil
				and sharedLayer.source == relativeSource
				and sharedLayer.commit == commits.commit010
				and sharedGuide ~= nil
				and sharedGuide.pack == "shared-pack"
				and sharedGuide.source == relativeSource
				and sharedGuide.commit == commits.commit010
				and sharedPolicy ~= nil
				and sharedPolicy.source == relativeSource
				and sharedPolicy.commit == commits.commit010
				and sharedSeat ~= nil
				and sharedSeat.source == relativeSource
				and sharedSeat.commit == commits.commit010
				and sharedCheckSrc ~= nil
				and sharedCheckSrc.source == relativeSource
				and sharedCheckSrc.commit == commits.commit010,
			"a run's packet carries the installed layer and guide, runs its seated check, and records source and commit in provenance",
			`status={driven.checkpoint.status}; seated={tostring(seatedRes and seatedRes.summary)}; layer={tostring(sharedLayer and sharedLayer.commit)}`
		)
		cleanupView(driven)

		-- 4. Changing the pin to 0.2.0 without installing refuses, and installing fixes it.
		writeLocalPack(repo, "0.2.0")
		writeTarget(repo, relativeSource, "0.2.0")

		local staleVal = limen({ "validate", repo })
		local staleOut = trim(staleVal.stdout .. staleVal.stderr)
		local targetObj = schema.load.target(`{repo}/.limen/limen.json`) :: schema.Target
		local _, stalePackIssues = schema.load.packFor(targetObj, { root = limenRoot, targetFile = `{repo}/.limen/limen.json` })
		local _, staleSeatIssues = schema.load.seats(targetObj, { root = limenRoot, targetFile = `{repo}/.limen/limen.json` })
		report(
			not staleVal.ok
				and contains(staleOut, "shared-pack@0.2.0")
				and contains(staleOut, "limen install")
				and #stalePackIssues == 1
				and contains(stalePackIssues[1], "shared-pack@0.2.0")
				and contains(stalePackIssues[1], "limen install")
				and #staleSeatIssues == 1
				and contains(staleSeatIssues[1], "shared-pack@0.2.0")
				and contains(staleSeatIssues[1], "limen install"),
			"changing the pin to 0.2.0 without installing refuses in validate, packFor and seats with one line naming the pack",
			staleOut
		)

		local inst020 = limen({ "install", repo })
		local val020 = limen({ "validate", repo })
		local lock020 = runtime.jsonDecode(runtime.readFile(lockFile)) :: any
		local entry020 = lock020.packs["shared-pack"]
		report(
			inst020.ok
				and val020.ok
				and entry020.version == "0.2.0"
				and entry020.commit == commits.commit020
				and contains(runtime.readFile(`{installedDir}/guides/shared.md`), "Version 0.2.0 guidance.")
				and not runtime.isDir(`{installedDir}/.git`),
			"limen install updates the installed pack to 0.2.0 and its lock, and limen validate passes again",
			`inst={tostring(inst020.ok)}; val={tostring(val020.ok)}; commit={tostring(entry020.commit)}`
		)

		-- 5. Editing an installed file refuses until reinstalled.
		write(`{installedDir}/guides/shared.md`, "# Shared Guide\n\nTampered locally.\n")
		local tamperVal = limen({ "validate", repo })
		local tamperOut = trim(tamperVal.stdout .. tamperVal.stderr)
		local _, tamperPackIssues = schema.load.packFor(targetObj, { root = limenRoot, targetFile = `{repo}/.limen/limen.json` })
		local _, tamperSeatIssues = schema.load.seats(targetObj, { root = limenRoot, targetFile = `{repo}/.limen/limen.json` })
		local reinstall = limen({ "install", repo })
		local afterReinstallVal = limen({ "validate", repo })
		report(
			not tamperVal.ok
				and contains(tamperOut, "shared-pack@0.2.0")
				and contains(tamperOut, "limen install")
				and #tamperPackIssues == 1
				and #tamperSeatIssues == 1
				and reinstall.ok
				and afterReinstallVal.ok,
			"editing an installed file refuses in validate, packFor and seats, and reinstalling restores it",
			tamperOut
		)

		-- 6. A missing tag, a tag whose pack.json disagrees, and a branch-only ref
		--    all fail naming source, tag and what was found, leaving old install and lock untouched.
		local lockBefore = runtime.readFile(lockFile)
		local guideBefore = runtime.readFile(`{installedDir}/guides/shared.md`)

		writeLocalPack(repo, "0.9.9")
		writeTarget(repo, relativeSource, "0.9.9")
		local missingTag = limen({ "install", repo })
		local missingOut = trim(missingTag.stdout .. missingTag.stderr)
		report(
			not missingTag.ok
				and contains(missingOut, relativeSource)
				and contains(missingOut, "v0.9.9")
				and runtime.readFile(lockFile) == lockBefore
				and runtime.readFile(`{installedDir}/guides/shared.md`) == guideBefore,
			"a missing tag fails naming source and tag and leaves the earlier install and lock untouched",
			missingOut
		)

		writeLocalPack(repo, "0.3.0")
		writeTarget(repo, relativeSource, "0.3.0")
		local wrongManifest = limen({ "install", repo })
		local wrongOut = trim(wrongManifest.stdout .. wrongManifest.stderr)
		report(
			not wrongManifest.ok
				and contains(wrongOut, relativeSource)
				and contains(wrongOut, "v0.3.0")
				and contains(wrongOut, "0.2.0")
				and runtime.readFile(lockFile) == lockBefore
				and runtime.readFile(`{installedDir}/guides/shared.md`) == guideBefore,
			"a tag whose pack.json disagrees fails naming source, tag and what pack.json says, leaving old install and lock untouched",
			wrongOut
		)

		writeLocalPack(repo, "0.4.0")
		writeTarget(repo, relativeSource, "0.4.0")
		local branchOnly = limen({ "install", repo })
		local branchOut = trim(branchOnly.stdout .. branchOnly.stderr)
		report(
			not branchOnly.ok
				and contains(branchOut, relativeSource)
				and contains(branchOut, "v0.4.0")
				and runtime.readFile(lockFile) == lockBefore
				and runtime.readFile(`{installedDir}/guides/shared.md`) == guideBefore,
			"a branch without a matching tag fails and leaves the earlier install and lock untouched",
			branchOut
		)

		-- 7. Direct target.pack with Windows backslash source path installs cleanly
		--    and resolves offline even after the source repository is removed.
		local directRepo = `{base}/direct-project`
		local windowsSource = (string.gsub(packRepo, "/", "\\"))
		write(`{directRepo}/src/hello.txt`, "hello\n")
		git(directRepo, { "init", "-q", "-b", "main" })
		git(directRepo, { "config", "user.name", "Fixture" })
		git(directRepo, { "config", "user.email", "fixture@example.invalid" })
		commitAll(directRepo, "feat: add direct project")
		write(`{directRepo}/.git/info/exclude`, ".limen/\n")
		write(`{directRepo}/.limen/limen.json`, {
			id = "direct",
			pack = "shared-pack@0.1.0",
			sources = {
				["shared-pack"] = windowsSource,
			},
		})
		local directInst = limen({ "install", directRepo })
		local directLock = if runtime.isFile(`{directRepo}/.limen/limen.lock`)
			then runtime.jsonDecode(runtime.readFile(`{directRepo}/.limen/limen.lock`)) :: any
			else nil
		-- Remove the source repository to prove resolution is strictly offline.
		pcall(workspace.remove, runtime, packRepo)
		local directTarget = schema.load.target(`{directRepo}/.limen/limen.json`) :: schema.Target
		local directLoaded, directIssues = schema.load.packFor(directTarget, {
			root = limenRoot,
			targetFile = `{directRepo}/.limen/limen.json`,
		})
		report(
			directInst.ok
				and directLock ~= nil
				and directLock.packs["shared-pack"].source == packRepo
				and directLoaded ~= nil
				and directLoaded.pack.id == "shared-pack"
				and directLoaded.pack.version == "0.1.0"
				and directLoaded.layers[#directLoaded.layers].commit == commits.commit010,
			"direct target.pack with a backslash path normalizes slashes and resolves offline after install",
			if directLoaded then `source={directLock.packs["shared-pack"].source}` else table.concat(directIssues, "; ")
		)

		-- 8. A target with no sources behaves exactly as before.
		local plainRepo = `{base}/plain-project`
		write(`{plainRepo}/src/hello.txt`, "hello\n")
		write(`{plainRepo}/docs/guide.md`, "# Guide\n")
		git(plainRepo, { "init", "-q", "-b", "main" })
		git(plainRepo, { "config", "user.name", "Fixture" })
		git(plainRepo, { "config", "user.email", "fixture@example.invalid" })
		commitAll(plainRepo, "feat: add plain project")
		write(`{plainRepo}/.git/info/exclude`, ".limen/\n")
		write(`{plainRepo}/.limen/packs/plain/pack.json`, {
			id = "plain",
			version = "0.1.0",
			extends = { "base@0.2.0" },
			roles = { "roles/engineer.json", "roles/technical-writer.json" },
		})
		write(`{plainRepo}/.limen/packs/plain/roles/engineer.json`, {
			id = "engineer",
			owns = { plain = { "src/**" } },
			reads = { targets = { plain = { "src/**", "docs/**" } } },
		})
		write(`{plainRepo}/.limen/packs/plain/roles/technical-writer.json`, {
			id = "technical-writer",
			owns = { plain = { "docs/**" } },
			reads = { targets = { plain = { "docs/**" } } },
			forbids = { paths = { plain = { "src/**" } }, vocabulary = runtime.jsonArray({}) },
			exposes = { plain = { "docs/**" } },
		})
		write(`{plainRepo}/.limen/limen.json`, {
			id = "plain",
			pack = "./packs/plain",
		})
		local plainVal = limen({ "validate", plainRepo })
		local plainInst = limen({ "install", plainRepo })
		local plainTarget = schema.load.target(`{plainRepo}/.limen/limen.json`) :: schema.Target
		local plainLoaded = schema.load.packFor(plainTarget, {
			root = limenRoot,
			targetFile = `{plainRepo}/.limen/limen.json`,
		})
		local anySourceField = false
		for _, layer in if plainLoaded then plainLoaded.layers else {} do
			if layer.source ~= nil or layer.commit ~= nil then
				anySourceField = true
			end
		end
		report(
			plainVal.ok
				and plainInst.ok
				and not runtime.isFile(`{plainRepo}/.limen/limen.lock`)
				and plainLoaded ~= nil
				and not anySourceField,
			"a target with no sources behaves as before with no lock file and no source metadata",
			`val={tostring(plainVal.ok)}; inst={trim(plainInst.stdout)}`
		)
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "pack-install test completed without error", tostring(errRun))
	end
end
