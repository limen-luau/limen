--!strict
-- Versions pack multi-unit checks: folder-glob units, per-unit agreement,
-- path-filtered commit history, slash-prefixed tag isolation, cargo-build
-- per-unit counters, combined root+units settings, and repo-wide compatibility.
--
-- Run from tests/run or tests/only versions-units.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local PACK_DIR = `{ROOT}/packs/versions`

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

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function git(dir: string, args: { string }): runtime.RunResult
	return fixtures.git(dir, args)
end

local function initRepo(dir: string)
	workspace.makeDirs(runtime :: any, dir)
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })
end

local function commitAll(dir: string, message: string)
	git(dir, { "add", "." })
	git(dir, { "commit", "-q", "--allow-empty", "-m", message })
end

local function writeSnapshot(path: string, worktree: string): string
	write(path, {
		version = 1,
		run = "versions-units-test",
		node = "commands",
		attempt = 1,
		worktree = worktree,
		changed = runtime.jsonArray({}),
		paths = runtime.jsonArray({}),
		policies = {},
	})
	return path
end

local function runPackScript(scriptName: string, args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{PACK_DIR}/{scriptName}` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { LIMEN_PERSON = "" } })
end

return function(report: Report)
	local base = scratch("versions-units")

	if runtime.lacks.toml then
		workspace.remove(runtime, base)
		runtime.print(`skip  versions-units checks: {runtime.name} has no TOML decoder, so these run on Lune`)
		return
	end

	-- 1. Settings require at least one of top-level declared or units.
	do
		local repo = `{base}/empty-settings-repo`
		write(`{repo}/manifest.toml`, 'version = "0.1.0"\n')
		local snapPath = writeSnapshot(`{base}/empty-snap.json`, repo)
		local badSettings = `{base}/neither-settings.json`
		write(badSettings, { scheme = "semver" })

		local res = runPackScript("versions-agree.luau", { snapPath, badSettings })
		report(
			res.code == 2 and contains(res.stderr, "declared") and contains(res.stderr, "units"),
			"settings omitting both declared and units exit 2 with a clear error",
			trim(res.stdout .. res.stderr)
		)
	end

	-- 2. Two units in one repository: per-unit agreement, feat touching one unit
	--    fails naming only that unit, commits outside units raise nothing, and
	--    one unit's tags never count for another.
	do
		local repo = `{base}/two-units`
		initRepo(repo)
		write(`{repo}/packages/alpha/manifest.toml`, 'version = "1.0.0"\n')
		write(`{repo}/packages/alpha/manifest.json`, { version = "1.0.0" })
		write(`{repo}/packages/beta/manifest.toml`, 'version = "2.0.0"\n')
		write(`{repo}/packages/beta/manifest.json`, { version = "2.0.0" })
		commitAll(repo, "chore: initialize alpha and beta")

		local settingsPath = `{base}/two-units-settings.json`
		write(settingsPath, {
			scheme = "semver",
			units = {
				{
					glob = "packages/*",
					declared = {
						{ file = "manifest.toml", key = "version" },
						{ file = "manifest.json", key = "version" },
					},
					tag = "{name}/v",
				},
			},
		})
		local snapPath = writeSnapshot(`{base}/two-units-snap.json`, repo)

		-- Each unit may hold a different version while its own files agree.
		local agreeOk = runPackScript("versions-agree.luau", { snapPath, settingsPath })
		report(
			agreeOk.code == 0
				and contains(agreeOk.stdout, "alpha")
				and contains(agreeOk.stdout, "1.0.0")
				and contains(agreeOk.stdout, "beta")
				and contains(agreeOk.stdout, "2.0.0"),
			"versions-agree passes when each unit's own declared files agree independently",
			trim(agreeOk.stdout .. agreeOk.stderr)
		)

		-- Disagreement in alpha fails naming alpha and only alpha.
		write(`{repo}/packages/alpha/manifest.json`, { version = "1.0.1" })
		local agreeFail = runPackScript("versions-agree.luau", { snapPath, settingsPath })
		report(
			agreeFail.code == 1
				and contains(agreeFail.stdout, "alpha")
				and not contains(agreeFail.stdout, "beta")
				and contains(agreeFail.stdout, "disagree"),
			"versions-agree fails naming only the disagreeing unit",
			trim(agreeFail.stdout .. agreeFail.stderr)
		)
		write(`{repo}/packages/alpha/manifest.json`, { version = "1.0.0" })

		-- Tag only beta: alpha still has no tag and passes with an explanation,
		-- proving beta's tag never counts for alpha.
		git(repo, { "tag", "beta/v2.0.0" })
		write(`{repo}/packages/alpha/feature.txt`, "untagged alpha feature\n")
		commitAll(repo, "feat: add alpha work before first tag")
		local onlyBetaTagged = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			onlyBetaTagged.code == 0
				and contains(onlyBetaTagged.stdout, "unit alpha: no tag matching alpha/v reached from HEAD")
				and contains(onlyBetaTagged.stdout, "unit beta: declared version 2.0.0 satisfies 0 commit(s) since beta/v2.0.0"),
			"one unit's tag never counts for another, and an untagged unit passes with an explanation",
			trim(onlyBetaTagged.stdout .. onlyBetaTagged.stderr)
		)

		-- Now tag alpha at alpha/v1.0.0.
		git(repo, { "tag", "alpha/v1.0.0" })

		-- A breaking feat outside every unit raises nothing for either unit.
		write(`{repo}/README.md`, "root documentation\n")
		commitAll(repo, "feat!: breaking change outside all units")
		local outsideCommit = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			outsideCommit.code == 0
				and contains(outsideCommit.stdout, "unit alpha: declared version 1.0.0 satisfies 0 commit(s) since alpha/v1.0.0")
				and contains(outsideCommit.stdout, "unit beta: declared version 2.0.0 satisfies 0 commit(s) since beta/v2.0.0"),
			"a commit outside every unit raises nothing for any unit",
			trim(outsideCommit.stdout .. outsideCommit.stderr)
		)

		-- A feat touching alpha after alpha/v1.0.0 with version unchanged fails
		-- naming alpha and only alpha.
		write(`{repo}/packages/alpha/next.txt`, "new feature\n")
		commitAll(repo, "feat: add alpha capability")
		local alphaStale = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			alphaStale.code == 1
				and contains(alphaStale.stdout, "alpha")
				and contains(alphaStale.stdout, "alpha/v1.0.0")
				and contains(alphaStale.stdout, "1.1.0")
				and not contains(alphaStale.stdout, "beta"),
			"a feat touching one unit after its tag fails naming that unit and only that unit",
			trim(alphaStale.stdout .. alphaStale.stderr)
		)

		-- Raising alpha to 1.1.0 passes while beta stays at 2.0.0.
		write(`{repo}/packages/alpha/manifest.toml`, 'version = "1.1.0"\n')
		write(`{repo}/packages/alpha/manifest.json`, { version = "1.1.0" })
		local alphaRaised = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			alphaRaised.code == 0
				and contains(alphaRaised.stdout, "unit alpha: declared version 1.1.0 satisfies 1 commit(s) since alpha/v1.0.0")
				and contains(alphaRaised.stdout, "unit beta: declared version 2.0.0 satisfies 0 commit(s) since beta/v2.0.0"),
			"raising the touched unit's version satisfies bump-follows-commits without touching other units",
			trim(alphaRaised.stdout .. alphaRaised.stderr)
		)
	end

	-- 3. Prefix-collision trap: unit `core` vs unit `core-utils`, and unmerged tags.
	do
		local repo = `{base}/prefix-trap`
		initRepo(repo)
		write(`{repo}/packages/core/manifest.toml`, 'version = "0.1.0"\n')
		write(`{repo}/packages/core-utils/manifest.toml`, 'version = "1.0.0"\n')
		commitAll(repo, "chore: initialize core and core-utils")

		-- Tag core-utils/v1.0.0 only; core has no tag yet.
		git(repo, { "tag", "core-utils/v1.0.0" })
		-- Put a tag for core on an unmerged branch to confirm --merged filtering.
		git(repo, { "checkout", "-q", "-b", "side" })
		write(`{repo}/packages/core/side.txt`, "side\n")
		commitAll(repo, "feat!: side branch change")
		git(repo, { "tag", "core/v0.9.0" })
		git(repo, { "checkout", "-q", "main" })

		write(`{repo}/packages/core/work.txt`, "main change\n")
		commitAll(repo, "feat: add core feature")

		local settingsPath = `{base}/prefix-settings.json`
		write(settingsPath, {
			scheme = "semver",
			units = {
				{
					glob = "packages/*",
					declared = { { file = "manifest.toml", key = "version" } },
					tag = "{name}/v",
				},
			},
		})
		local snapPath = writeSnapshot(`{base}/prefix-snap.json`, repo)

		local noCoreTag = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			noCoreTag.code == 0
				and contains(noCoreTag.stdout, "unit core: no tag matching core/v reached from HEAD")
				and not contains(noCoreTag.stdout, "core/v0.9.0")
				and contains(noCoreTag.stdout, "unit core-utils: declared version 1.0.0 satisfies 0 commit(s) since core-utils/v1.0.0"),
			"tag matching does not treat core-utils/v1.0.0 as a tag of core and ignores unmerged core tags",
			trim(noCoreTag.stdout .. noCoreTag.stderr)
		)

		-- Tag core/v0.1.0, then touch core-utils with a feat: fails naming core-utils, not core.
		git(repo, { "tag", "core/v0.1.0" })
		write(`{repo}/packages/core-utils/extra.txt`, "extra\n")
		commitAll(repo, "feat: add helper in core-utils")
		local utilsStale = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			utilsStale.code == 1
				and contains(utilsStale.stdout, "unit core-utils:")
				and contains(utilsStale.stdout, "core-utils/v1.0.0")
				and contains(utilsStale.stdout, "1.1.0")
				and not contains(utilsStale.stdout, "unit core:"),
			"a feat touching core-utils fails naming core-utils and not core",
			trim(utilsStale.stdout .. utilsStale.stderr)
		)
	end

	-- 4. cargo-build per-unit build counters: commits counts only folder commits,
	--    release-count counts only that unit's reachable tags.
	do
		local repo = `{base}/cargo-units`
		initRepo(repo)
		write(`{repo}/packages/alpha/manifest.toml`, 'version = "0.1.0"\n')
		write(`{repo}/packages/beta/manifest.toml`, 'version = "0.1.0"\n')
		commitAll(repo, "chore: init units")
		git(repo, { "tag", "alpha/v0.1.0.1" })
		git(repo, { "tag", "beta/v0.1.0.1" })

		-- 2 commits touching beta (with a second beta tag) and 1 root commit.
		write(`{repo}/packages/beta/b1.txt`, "b1\n")
		commitAll(repo, "fix: beta fix one")
		write(`{repo}/packages/beta/manifest.toml`, 'version = "0.1.1"\n')
		commitAll(repo, "chore: bump beta to 0.1.1")
		git(repo, { "tag", "beta/v0.1.1.3" })

		write(`{repo}/README.md`, "root\n")
		commitAll(repo, "docs: root change")

		-- 1 fix touching alpha (total commits touching packages/alpha = 2;
		-- total commits touching packages/beta = 3; alpha tags = 1, beta tags = 2).
		write(`{repo}/packages/alpha/a1.txt`, "a1\n")
		commitAll(repo, "fix: alpha fix")
		write(`{repo}/packages/alpha/manifest.toml`, 'version = "0.1.1"\n')

		local snapPath = writeSnapshot(`{base}/cargo-units-snap.json`, repo)
		local commitsSettings = `{base}/cargo-units-commits.json`
		write(commitsSettings, {
			scheme = "cargo-build",
			build = "commits",
			units = {
				{
					glob = "packages/*",
					declared = { { file = "manifest.toml", key = "version" } },
					tag = "{name}/v",
				},
			},
		})
		local relSettings = `{base}/cargo-units-releases.json`
		write(relSettings, {
			scheme = "cargo-build",
			build = "release-count",
			units = {
				{
					glob = "packages/*",
					declared = { { file = "manifest.toml", key = "version" } },
					tag = "{name}/v",
				},
			},
		})

		local commitsRes = runPackScript("bump-follows-commits.luau", { snapPath, commitsSettings })
		local relRes = runPackScript("bump-follows-commits.luau", { snapPath, relSettings })
		report(
			commitsRes.code == 0
				and contains(commitsRes.stdout, "unit alpha:")
				and contains(commitsRes.stdout, "0.1.1.2")
				and contains(commitsRes.stdout, "build=commits (2)")
				and contains(commitsRes.stdout, "unit beta:")
				and contains(commitsRes.stdout, "0.1.1.3")
				and contains(commitsRes.stdout, "build=commits (3)")
				and relRes.code == 0
				and contains(relRes.stdout, "0.1.1.1")
				and contains(relRes.stdout, "build=release-count (1)")
				and contains(relRes.stdout, "0.1.1.2")
				and contains(relRes.stdout, "build=release-count (2)"),
			"cargo-build counts per-unit folder commits for build=commits and per-unit tags for build=release-count",
			`commits={trim(commitsRes.stdout)}; releases={trim(relRes.stdout)}`
		)
	end

	-- 5. Both top-level declared and units together, plus repository-wide mode
	--    behaving identically when units is omitted.
	do
		local repo = `{base}/combined-and-root`
		initRepo(repo)
		write(`{repo}/manifest.toml`, 'version = "1.0.0"\n')
		write(`{repo}/packages/alpha/manifest.toml`, 'version = "0.1.0"\n')
		commitAll(repo, "chore: init root and alpha")
		git(repo, { "tag", "v1.0.0" })
		git(repo, { "tag", "alpha/v0.1.0" })

		write(`{repo}/root.txt`, "root feature\n")
		commitAll(repo, "feat: add root feature")

		local snapPath = writeSnapshot(`{base}/combined-snap.json`, repo)
		local rootOnlySettings = `{base}/root-only.json`
		write(rootOnlySettings, {
			scheme = "semver",
			declared = { { file = "manifest.toml", key = "version" } },
		})
		local bothSettings = `{base}/both.json`
		write(bothSettings, {
			scheme = "semver",
			declared = { { file = "manifest.toml", key = "version" } },
			units = {
				{
					glob = "packages/*",
					declared = { { file = "manifest.toml", key = "version" } },
					tag = "{name}/v",
				},
			},
		})

		-- Repository-wide mode still fails on root feat and emits exact format.
		local rootStale = runPackScript("bump-follows-commits.luau", { snapPath, rootOnlySettings })
		-- Combined mode fails on root (not alpha).
		local bothRootStale = runPackScript("bump-follows-commits.luau", { snapPath, bothSettings })
		write(`{repo}/manifest.toml`, 'version = "1.1.0"\n')
		local rootRaised = runPackScript("bump-follows-commits.luau", { snapPath, rootOnlySettings })
		local bothRaised = runPackScript("bump-follows-commits.luau", { snapPath, bothSettings })

		report(
			rootStale.code == 1
				and contains(rootStale.stdout, "declared version 1.0.0 is below 1.1.0 implied by 1 commit(s) since v1.0.0")
				and bothRootStale.code == 1
				and contains(bothRootStale.stdout, "v1.0.0")
				and not contains(bothRootStale.stdout, "unit alpha:")
				and rootRaised.code == 0
				and contains(rootRaised.stdout, "declared version 1.1.0 satisfies 1 commit(s) since v1.0.0")
				and bothRaised.code == 0
				and contains(bothRaised.stdout, "1 unit(s) and repository satisfy bump-follows-commits"),
			"repository-wide mode behaves as before and combines cleanly with units when both are configured",
			`rootStale={trim(rootStale.stdout)}; bothStale={trim(bothRootStale.stdout)}; bothRaised={trim(bothRaised.stdout)}`
		)
	end

	workspace.remove(runtime, base)
end
