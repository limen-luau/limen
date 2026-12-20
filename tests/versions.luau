--!strict
-- Versions pack, runtime TOML decoding, scheme CLI, versions-agree and
-- bump-follows-commits checks, and seated sprint fixture integration.
--
-- Run from tests/run or tests/only versions.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local schemes = require("../packs/versions/schemes")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local PACK_DIR = `{ROOT}/packs/versions`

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
		run = "versions-test",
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
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { JIG_PERSON = "" } })
end

local function commandsWorkflow(base: string): string
	local file = `{base}/sprint-versions.json`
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

local function visit(view: workflow.View, id: string): workflow.NodeRecord?
	local found = nil
	for _, entry in view.records do
		if entry.id == id then
			found = entry
		end
	end
	return found
end

local function commandsCheckOf(view: workflow.View): workflow.CheckRecord?
	local implRec = visit(view, "implement")
	for _, check in (implRec and implRec.checks) or {} do
		if check.node == "commands" then
			return check
		end
	end
	return nil
end

local function cleanupView(view: workflow.View)
	local tree = view.checkpoint.state.worktree
	if tree then
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
end

local function installVersionsPack(rootDir: string)
	fixtures.copyTree(PACK_DIR, `{rootDir}/packs/versions`)
	write(`{rootDir}/.luaurc`, {
		aliases = {
			runtime = `{ROOT}/src/runtime`,
			conventions = `{ROOT}/src/conventions`,
			schema = `{ROOT}/src/schema`,
		},
	})
end

return function(report: Report)
	local base = scratch("versions")

	-- 1. Runtime TOML decoder on Lune and missing-capability reporting on Lute.
	do
		if runtime.lacks.toml then
			local ok, err = pcall(runtime.tomlDecode, 'version = "0.1.0"')
			report(
				typeof(runtime.lacks.toml) == "string"
					and runtime.lacks.toml ~= ""
					and ok == false
					and contains(tostring(err), "unsupported"),
				"Lute reports toml in runtime.lacks and raises unsupported from runtime.tomlDecode",
				tostring(err)
			)
			runtime.print(`skip  runtime.tomlDecode: {runtime.name} has no TOML decoder, so TOML decoding runs on Lune`)
		else
			local decoded = runtime.tomlDecode('[workspace.package]\nversion = "0.1.0"\n') :: any
			report(
				runtime.lacks.toml == nil
					and typeof(decoded) == "table"
					and typeof(decoded.workspace) == "table"
					and typeof(decoded.workspace.package) == "table"
					and decoded.workspace.package.version == "0.1.0",
				"runtime.tomlDecode decodes nested TOML tables on Lune and does not list toml in lacks",
				runtime.jsonEncode(decoded)
			)

			local luteDir = `{base}/lute-probe`
			write(`{luteDir}/.luaurc`, { aliases = { runtime = `{ROOT}/src/runtime` } })
			local probeFile = `{luteDir}/check-toml.luau`
			write(
				probeFile,
				table.concat({
					'local runtime = require("@runtime")',
					'local ok, err = pcall(runtime.tomlDecode, "version = \\"0.1.0\\"")',
					'runtime.print(runtime.jsonEncode({ lacks = runtime.lacks.toml, ok = ok, err = tostring(err) }))',
				}, "\n") .. "\n"
			)
			local luteRes = runtime.run("lute", { "run", probeFile }, { cwd = ROOT })
			local luteOk, lutePayload = pcall(runtime.jsonDecode, trim(luteRes.stdout))
			local payload: any = if luteOk and typeof(lutePayload) == "table" then lutePayload else {}
			report(
				luteRes.ok
					and typeof(payload.lacks) == "string"
					and payload.lacks ~= ""
					and payload.ok == false
					and contains(tostring(payload.err), "unsupported"),
				"Lute reports toml in runtime.lacks and raises unsupported from runtime.tomlDecode",
				trim(luteRes.stdout .. luteRes.stderr)
			)

			local luteSuite = runtime.run("lute", { "run", "tests/only", "versions" }, { cwd = ROOT })
			report(
				luteSuite.ok
					and contains(luteSuite.stdout, "skip  ")
					and contains(luteSuite.stdout, "runs on Lune")
					and contains(luteSuite.stdout, "all checks passed"),
				"tests/versions passes on Lute and skips TOML-dependent checks saying they run on Lune",
				trim(luteSuite.stdout .. luteSuite.stderr)
			)
		end
	end

	-- 2. packs/versions validates with no roles and declares both checks.
	do
		local loaded, issues = schema.load.pack(PACK_DIR, { person = false })
		local ids: { string } = {}
		if loaded then
			for _, check in loaded.checks do
				table.insert(ids, check.id)
			end
		end
		report(
			loaded ~= nil
				and #loaded.roles == 0
				and #ids == 2
				and ids[1] == "versions-agree"
				and ids[2] == "bump-follows-commits",
			"packs/versions validates with no roles and declares versions-agree and bump-follows-commits",
			if loaded then table.concat(ids, ", ") else table.concat(issues, "; ")
		)
	end

	-- 3. Table of `next` cases for each scheme, prerelease and four-part included.
	do
		type NextCase = {
			scheme: schemes.Scheme,
			current: string,
			impact: schemes.Impact,
			build: number?,
			expected: string,
		}
		local cases: { NextCase } = {
			-- semver stable >= 1.0.0
			{ scheme = "semver", current = "1.2.3", impact = "none", expected = "1.2.3" },
			{ scheme = "semver", current = "1.2.3", impact = "patch", expected = "1.2.4" },
			{ scheme = "semver", current = "1.2.3", impact = "minor", expected = "1.3.0" },
			{ scheme = "semver", current = "1.2.3", impact = "major", expected = "2.0.0" },
			-- semver stable < 1.0.0 (breaking -> minor, feat -> patch, fix -> patch)
			{ scheme = "semver", current = "0.1.0", impact = "none", expected = "0.1.0" },
			{ scheme = "semver", current = "0.1.0", impact = "patch", expected = "0.1.1" },
			{ scheme = "semver", current = "0.1.0", impact = "minor", expected = "0.1.1" },
			{ scheme = "semver", current = "0.1.0", impact = "major", expected = "0.2.0" },
			{ scheme = "semver", current = "0.0.1", impact = "minor", expected = "0.0.2" },
			{ scheme = "semver", current = "0.0.1", impact = "major", expected = "0.1.0" },
			-- semver prerelease
			{ scheme = "semver", current = "0.1.0-alpha.1", impact = "none", expected = "0.1.0-alpha.1" },
			{ scheme = "semver", current = "0.1.0-alpha.1", impact = "patch", expected = "0.1.0-alpha.2" },
			{ scheme = "semver", current = "0.1.0-alpha.1", impact = "minor", expected = "0.1.0-alpha.2" },
			{ scheme = "semver", current = "0.1.0-alpha.1", impact = "major", expected = "0.1.0-alpha.2" },
			{ scheme = "semver", current = "0.1.1-alpha.1", impact = "major", expected = "0.2.0-alpha.1" },
			{ scheme = "semver", current = "0.1.0-alpha", impact = "patch", expected = "0.1.0-alpha.1" },
			{ scheme = "semver", current = "1.0.0-rc.1", impact = "patch", expected = "1.0.0-rc.2" },
			{ scheme = "semver", current = "1.2.0-beta.2", impact = "minor", expected = "1.2.0-beta.3" },
			{ scheme = "semver", current = "1.2.0-beta.2", impact = "major", expected = "2.0.0-beta.1" },
			{ scheme = "semver", current = "1.2.3-alpha.1", impact = "minor", expected = "1.3.0-alpha.1" },
			{ scheme = "semver", current = "1.2.3-alpha.1", impact = "major", expected = "2.0.0-alpha.1" },
			-- cargo-build four-part dotted (< 1.0.0, >= 1.0.0, prerelease, and 3-part manifest)
			{ scheme = "cargo-build", current = "0.1.0.12", impact = "none", build = 12, expected = "0.1.0.12" },
			{ scheme = "cargo-build", current = "0.1.0.12", impact = "patch", build = 15, expected = "0.1.1.15" },
			{ scheme = "cargo-build", current = "0.1.0.12", impact = "minor", build = 15, expected = "0.1.1.15" },
			{ scheme = "cargo-build", current = "0.1.0.12", impact = "major", build = 15, expected = "0.2.0.15" },
			{ scheme = "cargo-build", current = "1.2.3.12", impact = "patch", build = 20, expected = "1.2.4.20" },
			{ scheme = "cargo-build", current = "1.2.3.12", impact = "minor", build = 20, expected = "1.3.0.20" },
			{ scheme = "cargo-build", current = "1.2.3.12", impact = "major", build = 20, expected = "2.0.0.20" },
			{ scheme = "cargo-build", current = "0.1.0.4-alpha.1", impact = "patch", build = 7, expected = "0.1.0.7-alpha.2" },
			{ scheme = "cargo-build", current = "1.2.3.4-rc.1", impact = "minor", build = 9, expected = "1.3.0.9-rc.1" },
			{ scheme = "cargo-build", current = "0.1.0", impact = "none", build = 5, expected = "0.1.0.5" },
			{ scheme = "cargo-build", current = "0.1.0", impact = "major", build = 5, expected = "0.2.0.5" },
			{ scheme = "cargo-build", current = "0.651.0.6510833", impact = "patch", build = 6510834, expected = "0.651.1.6510834" },
		}

		local mismatches: { string } = {}
		for _, tc in cases do
			local parsed, parseErr = schemes.parse(tc.scheme, tc.current)
			if not parsed then
				table.insert(mismatches, `{tc.scheme} {tc.current}: parse failed ({tostring(parseErr)})`)
				continue
			end
			local got, nextErr = schemes.next(tc.scheme, parsed, tc.impact, tc.build)
			if not got then
				table.insert(mismatches, `{tc.scheme} {tc.current} +{tc.impact}: next failed ({tostring(nextErr)})`)
				continue
			end
			local formatted = schemes.format(got)
			if formatted ~= tc.expected then
				table.insert(mismatches, `{tc.scheme} {tc.current} +{tc.impact} (build={tostring(tc.build)}): expected {tc.expected}, got {formatted}`)
			end
		end
		local rejectedPlus, rejectedPlusErr = schemes.parse("cargo-build", "0.1.0+5")
		report(
			#mismatches == 0 and rejectedPlus == nil and rejectedPlusErr ~= nil,
			`table of {#cases} next cases passes for semver (stable and prerelease) and cargo-build (dotted four-part), and cargo-build rejects "+" metadata`,
			if #mismatches == 0 then `{#cases} cases matched; 0.1.0+5 rejected ({tostring(rejectedPlusErr)})` else table.concat(mismatches, "; ")
		)

		-- Scheme script JSON output for parse, compare, and next.
		local parseRes = runPackScript("scheme.luau", { "cargo-build", "parse", "0.1.0.42" })
		local parseJson: any = if parseRes.ok then runtime.jsonDecode(trim(parseRes.stdout)) else {}
		local cmpSemverRes = runPackScript("scheme.luau", { "semver", "compare", "0.1.0-alpha.1", "0.1.0-alpha.2" })
		local cmpSemverJson: any = if cmpSemverRes.ok then runtime.jsonDecode(trim(cmpSemverRes.stdout)) else {}
		local cmpCoreRes = runPackScript("scheme.luau", { "cargo-build", "compare", "0.1.0.12", "0.1.0.99" })
		local cmpCoreJson: any = if cmpCoreRes.ok then runtime.jsonDecode(trim(cmpCoreRes.stdout)) else {}
		local cmpThreeFourRes = runPackScript("scheme.luau", { "cargo-build", "compare", "0.1.0", "0.1.0.12" })
		local cmpThreeFourJson: any = if cmpThreeFourRes.ok then runtime.jsonDecode(trim(cmpThreeFourRes.stdout)) else {}
		local nextRes = runPackScript("scheme.luau", { "cargo-build", "next", "0.1.0.12", "major", "--build", "15" })
		local nextJson: any = if nextRes.ok then runtime.jsonDecode(trim(nextRes.stdout)) else {}
		local appendRes = runPackScript("scheme.luau", { "cargo-build", "next", "0.1.0", "none", "--build", "5" })
		local appendJson: any = if appendRes.ok then runtime.jsonDecode(trim(appendRes.stdout)) else {}

		report(
			parseRes.ok
				and parseJson.scheme == "cargo-build"
				and parseJson.version == "0.1.0.42"
				and parseJson.major == 0
				and parseJson.minor == 1
				and parseJson.patch == 0
				and parseJson.build == 42
				and parseJson.core == "0.1.0"
				and cmpSemverRes.ok
				and cmpSemverJson.order == -1
				and cmpSemverJson.relation == "lt"
				and cmpCoreRes.ok
				and cmpCoreJson.order == 0
				and cmpCoreJson.relation == "eq"
				and cmpThreeFourRes.ok
				and cmpThreeFourJson.order == 0
				and cmpThreeFourJson.relation == "eq"
				and nextRes.ok
				and nextJson.next == "0.2.0.15"
				and nextJson.core == "0.2.0"
				and nextJson.build == 15
				and appendRes.ok
				and appendJson.next == "0.1.0.5"
				and appendJson.core == "0.1.0"
				and appendJson.build == 5,
			"scheme.luau prints JSON for parse, compare (including core-only cargo-build), and next",
			`parse={trim(parseRes.stdout)}; cmpCore={trim(cmpCoreRes.stdout)}; next={trim(nextRes.stdout)}; append={trim(appendRes.stdout)}`
		)
	end

	if runtime.lacks.toml then
		workspace.remove(runtime, base)
		runtime.print(`skip  versions pack checks and seated sprint fixture: {runtime.name} has no TOML decoder, so these run on Lune`)
		return
	end

	-- 4. versions-agree: fails when two files disagree, passes when they agree,
	--    and refuses a dotted key traversing a TOML array of tables.
	do
		local repo = `{base}/agree-repo`
		write(`{repo}/Cargo.toml`, '[workspace.package]\nversion = "0.1.0"\n')
		write(`{repo}/manifest.json`, { version = "0.2.0" })
		local settingsPath = `{base}/agree-settings.json`
		write(settingsPath, {
			scheme = "semver",
			declared = {
				{ file = "Cargo.toml", key = "workspace.package.version" },
				{ file = "manifest.json", key = "version" },
			},
		})
		local snapPath = writeSnapshot(`{base}/agree-snap.json`, repo)

		local disagree = runPackScript("versions-agree.luau", { snapPath, settingsPath })
		report(
			disagree.code == 1
				and contains(disagree.stdout, "disagree")
				and contains(disagree.stdout, "Cargo.toml")
				and contains(disagree.stdout, "0.1.0")
				and contains(disagree.stdout, "manifest.json")
				and contains(disagree.stdout, "0.2.0"),
			"versions-agree fails (exit 1) when two declared files disagree",
			trim(disagree.stdout .. disagree.stderr)
		)

		write(`{repo}/manifest.json`, { version = "0.1.0" })
		local agree = runPackScript("versions-agree.luau", { snapPath, settingsPath })
		report(
			agree.code == 0 and contains(agree.stdout, "agree on 0.1.0"),
			"versions-agree passes (exit 0) when declared TOML and JSON files agree",
			trim(agree.stdout .. agree.stderr)
		)

		-- Under cargo-build, a three-part Cargo.toml agrees with a four-part manifest sharing the same core.
		write(`{repo}/manifest.json`, { version = "0.1.0.5" })
		local cargoAgreeSettings = `{base}/cargo-agree-settings.json`
		write(cargoAgreeSettings, {
			scheme = "cargo-build",
			build = "commits",
			declared = {
				{ file = "Cargo.toml", key = "workspace.package.version" },
				{ file = "manifest.json", key = "version" },
			},
		})
		local cargoAgree = runPackScript("versions-agree.luau", { snapPath, cargoAgreeSettings })
		report(
			cargoAgree.code == 0 and contains(cargoAgree.stdout, "agree on 0.1.0"),
			"versions-agree passes under cargo-build when a three-part Cargo.toml and a four-part manifest share the same core",
			trim(cargoAgree.stdout .. cargoAgree.stderr)
		)

		-- Dotted key into a TOML array of tables is refused with a clear finding.
		write(`{repo}/array.toml`, '[[package]]\nname = "a"\nversion = "0.1.0"\n')
		local arraySettings = `{base}/array-settings.json`
		write(arraySettings, {
			scheme = "semver",
			declared = {
				{ file = "array.toml", key = "package.version" },
			},
		})
		local arrayRes = runPackScript("versions-agree.luau", { snapPath, arraySettings })
		report(
			arrayRes.code == 1 and contains(arrayRes.stdout, "array of tables"),
			"versions-agree refuses a dotted key traversing a TOML array of tables with an explicit finding",
			trim(arrayRes.stdout .. arrayRes.stderr)
		)
	end

	-- 5. bump-follows-commits: no tag passes; feat fails when unchanged and
	--    passes once raised; ignores tags on unmerged branches; cargo-build
	--    reports commits vs release-count and compares on core only.
	do
		local repo = `{base}/bump-repo`
		initRepo(repo)
		write(`{repo}/manifest.toml`, 'version = "0.1.0"\n')
		commitAll(repo, "chore: initial manifest")
		local settingsPath = `{base}/bump-settings.json`
		write(settingsPath, {
			scheme = "semver",
			declared = {
				{ file = "manifest.toml", key = "version" },
			},
		})
		local snapPath = writeSnapshot(`{base}/bump-snap.json`, repo)

		local noTag = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			noTag.code == 0 and contains(noTag.stdout, "no tag reached from HEAD"),
			"bump-follows-commits passes and says so when no tag is reached from HEAD",
			trim(noTag.stdout .. noTag.stderr)
		)

		-- Tag v0.1.0, add a side branch with a newer/higher tag v0.9.0 not merged into main,
		-- then add a feat on main without raising the version.
		git(repo, { "tag", "v0.1.0" })
		git(repo, { "checkout", "-q", "-b", "side" })
		write(`{repo}/side.txt`, "side\n")
		commitAll(repo, "feat!: unrelated branch change")
		git(repo, { "tag", "v0.9.0" })
		git(repo, { "checkout", "-q", "main" })

		write(`{repo}/feature.txt`, "feature\n")
		commitAll(repo, "feat: add new feature")

		local stale = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			stale.code == 1
				and contains(stale.stdout, "v0.1.0")
				and contains(stale.stdout, "0.1.1")
				and not contains(stale.stdout, "v0.9.0"),
			"bump-follows-commits fails (exit 1) when a feat since the last tag reached from HEAD left the version unchanged",
			trim(stale.stdout .. stale.stderr)
		)

		-- Raise version to 0.1.1 (below 1.0.0, feat raises patch): passes and ignores v0.9.0 on side branch.
		write(`{repo}/manifest.toml`, 'version = "0.1.1"\n')
		local raised = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			raised.code == 0 and contains(raised.stdout, "v0.1.0") and not contains(raised.stdout, "v0.9.0"),
			"bump-follows-commits passes once raised and ignores tags not reached from HEAD",
			trim(raised.stdout .. raised.stderr)
		)

		-- Breaking change below 1.0.0 raises minor (0.1.0 -> 0.2.0).
		commitAll(repo, "refactor!: breaking change below 1.0.0")
		local breakingStale = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		write(`{repo}/manifest.toml`, 'version = "0.2.0"\n')
		local breakingRaised = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			breakingStale.code == 1
				and contains(breakingStale.stdout, "0.2.0")
				and breakingRaised.code == 0,
			"bump-follows-commits requires a minor bump for a breaking change below 1.0.0",
			`stale=({breakingStale.code}) {trim(breakingStale.stdout)}; raised=({breakingRaised.code}) {trim(breakingRaised.stdout)}`
		)

		-- Above 1.0.0: feat raises minor (1.0.0 -> 1.1.0), docs/chore/revert alone do not.
		write(`{repo}/manifest.toml`, 'version = "1.0.0"\n')
		commitAll(repo, "chore: release 1.0.0")
		git(repo, { "tag", "v1.0.0" })
		commitAll(repo, "docs: update guide")
		commitAll(repo, "revert: undo formatting")
		local noBump = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		commitAll(repo, "feat: add 1.1 feature")
		local featStale = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		write(`{repo}/manifest.toml`, 'version = "1.0.1"\n')
		local featOnlyPatch = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		write(`{repo}/manifest.toml`, 'version = "1.1.0"\n')
		local featMinor = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			noBump.code == 0
				and featStale.code == 1
				and featOnlyPatch.code == 1
				and contains(featOnlyPatch.stdout, "1.1.0")
				and featMinor.code == 0,
			"bump-follows-commits requires minor for feat at or above 1.0.0 and no bump for docs/revert",
			`noBump={noBump.code}; onlyPatch={featOnlyPatch.code}; minor={featMinor.code}`
		)

		-- Breaking change footer at or above 1.0.0 raises major (1.0.0 -> 2.0.0).
		write(`{repo}/manifest.toml`, 'version = "1.1.0"\n')
		commitAll(repo, "chore: release 1.1.0")
		git(repo, { "tag", "v1.1.0" })
		commitAll(repo, "feat: change api\n\nBREAKING CHANGE: drop old format")
		local footerStale = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		write(`{repo}/manifest.toml`, 'version = "2.0.0"\n')
		local footerRaised = runPackScript("bump-follows-commits.luau", { snapPath, settingsPath })
		report(
			footerStale.code == 1
				and contains(footerStale.stdout, "2.0.0")
				and footerRaised.code == 0,
			"bump-follows-commits detects BREAKING CHANGE footer and requires major at or above 1.0.0",
			`stale=({footerStale.code}) {trim(footerStale.stdout)}; raised=({footerRaised.code}) {trim(footerRaised.stdout)}`
		)

		-- cargo-build with build="commits" and build="release-count": Cargo.toml
		-- holds three parts, tags hold the four-part dotted form, reports which
		-- build source it used, and compares on core only.
		local cargoRepo = `{base}/cargo-build-repo`
		initRepo(cargoRepo)
		write(`{cargoRepo}/Cargo.toml`, '[workspace.package]\nversion = "0.1.0"\n')
		commitAll(cargoRepo, "chore: init")
		git(cargoRepo, { "tag", "v0.1.0.1" })
		git(cargoRepo, { "checkout", "-q", "-b", "other" })
		commitAll(cargoRepo, "chore: other branch")
		git(cargoRepo, { "tag", "v0.8.0.2" })
		git(cargoRepo, { "checkout", "-q", "main" })
		commitAll(cargoRepo, "fix: patch bug")

		local cargoSnap = writeSnapshot(`{base}/cargo-snap.json`, cargoRepo)
		local commitsSettings = `{base}/cargo-commits.json`
		write(commitsSettings, {
			scheme = "cargo-build",
			build = "commits",
			declared = { { file = "Cargo.toml", key = "workspace.package.version" } },
		})
		local relSettings = `{base}/cargo-release-count.json`
		write(relSettings, {
			scheme = "cargo-build",
			build = "release-count",
			declared = { { file = "Cargo.toml", key = "workspace.package.version" } },
		})
		local cargoStale = runPackScript("bump-follows-commits.luau", { cargoSnap, commitsSettings })
		write(`{cargoRepo}/Cargo.toml`, '[workspace.package]\nversion = "0.1.1"\n')
		local commitsRes = runPackScript("bump-follows-commits.luau", { cargoSnap, commitsSettings })
		local relRes = runPackScript("bump-follows-commits.luau", { cargoSnap, relSettings })
		report(
			cargoStale.code == 1
				and contains(cargoStale.stdout, "0.1.1.2")
				and contains(cargoStale.stdout, "build=commits (2)")
				and commitsRes.code == 0
				and contains(commitsRes.stdout, "0.1.1.2")
				and contains(commitsRes.stdout, "build=commits (2)")
				and relRes.code == 0
				and contains(relRes.stdout, "0.1.1.1")
				and contains(relRes.stdout, "build=release-count (1)"),
			"cargo-build reads build from commits or release-count (tags reached from HEAD), appends the dotted fourth part, and compares three-part Cargo.toml on core only",
			`stale=({cargoStale.code}) {trim(cargoStale.stdout)}; commits={trim(commitsRes.stdout)}; releaseCount={trim(relRes.stdout)}`
		)
	end

	-- 6. Seated on a sprint fixture: planted disagreement fails the commands gate.
	do
		local impl = shared.registry()
		local sf = fixtures.new(nil)
		installVersionsPack(sf.root)

		write(`{sf.repo}/src/manifest.toml`, '[workspace.package]\nversion = "0.1.0"\n')
		write(`{sf.repo}/src/manifest.json`, { version = "0.2.0" })
		commitAll(sf.repo, "chore: add disagreeing version manifests")

		local targetPath = `{sf.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["jig/versions"] = {
				version = "0.1.0",
				settings = {
					scheme = "semver",
					declared = {
						{ file = "src/manifest.toml", key = "workspace.package.version" },
						{ file = "src/manifest.json", key = "version" },
					},
				},
				notes = "Seat versions pack on sprint fixture.",
			},
		}
		write(targetPath, targetData)

		local wfFile = commandsWorkflow(sf.base)
		local started = shared.start(sf, "interactive", wfFile, impl)
		local driven = shared.drive(started.dir, "good", impl)
		local cmdCheck = commandsCheckOf(driven)
		local details: any = if cmdCheck then cmdCheck.details else nil
		local seated: { any } = if details and typeof(details.seated) == "table" then details.seated else {}

		report(
			driven.checkpoint.status == "awaiting"
				and driven.awaiting ~= nil
				and driven.awaiting.node == "review"
				and visit(driven, "commit") == nil
				and cmdCheck ~= nil
				and not cmdCheck.ok
				and #seated == 2
				and seated[1].seat == "jig/versions"
				and seated[1].id == "versions-agree"
				and seated[1].ok == false
				and seated[1].code == 1
				and contains(seated[1].summary, "disagree")
				and contains(cmdCheck.summary, "jig/versions:versions-agree"),
			"packs/versions seated on a sprint fixture fails the commands gate on a planted disagreement",
			if cmdCheck then cmdCheck.summary else "missing commands check"
		)
		cleanupView(driven)
		workspace.remove(runtime, sf.base)
	end

	workspace.remove(runtime, base)
end
