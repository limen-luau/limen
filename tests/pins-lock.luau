--!strict
-- Pins pack lock agreement: agreeing manifest and lockfile, changed rev or repo
-- after locking, added manifest alias missing from lock, stale lock alias gone
-- from manifest, missing lockfile note, lockfile formats, and coexistence with
-- cross-manifest and installed peer checks.
--
-- Run from tests/run or tests/only pins-lock.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local PACK_DIR = `{ROOT}/packs/pins`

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

local function writeSnapshot(path: string, worktree: string): string
	write(path, {
		version = 1,
		run = "pins-lock-test",
		node = "commands",
		attempt = 1,
		worktree = worktree,
		changed = runtime.jsonArray({}),
		paths = runtime.jsonArray({}),
		policies = {},
	})
	return path
end

local function runPackScript(args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{PACK_DIR}/pins-agree.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { LIMEN_PERSON = "" } })
end

return function(report: Report)
	if runtime.lacks.toml then
		runtime.print(`skip  pins lockfile checks: {runtime.name} has no TOML decoder, so these run on Lune`)
		return
	end

	local base = scratch("pins-lock")

	local revOld = "7dca1bb7bad3201d2b4c308fcd82b7d97306cd79"
	local revNew = "9f2a4c6e8b1d3f5a7c9e0b2d4f6a8c0e1b3d5f7a"
	local treeId = "df9f00944e9e98297d21fafb64a76a16b0643fd5"

	local baseLock = table.concat({
		'name = "acme/app"',
		'version = "0.1.0"',
		'target = "roblox"',
		"overrides = {}",
		"",
		`[graph."acme/lib@0.0.0-{treeId} roblox"]`,
		`direct = ["lib", \{ repo = "https://github.com/acme/lib", rev = "{revOld}" }, "peer"]`,
		"",
		`[graph."acme/lib@0.0.0-{treeId} roblox".pkg_ref]`,
		'ref_ty = "git"',
		'repo = "https://github.com/acme/lib"',
		`tree_id = "{treeId}"`,
		"new_structure = true",
		"",
		'[graph."acme/util@1.2.0 roblox"]',
		'direct = ["util", { name = "acme/util", version = "^1.2.0" }, "standard"]',
		"",
		'[graph."acme/util@1.2.0 roblox".pkg_ref]',
		'ref_ty = "pesde"',
		"",
		'[graph."acme/transitive@0.0.0-1111111111111111111111111111111111111111 roblox".pkg_ref]',
		'ref_ty = "git"',
		'repo = "https://github.com/acme/transitive"',
		'tree_id = "1111111111111111111111111111111111111111"',
		"",
	}, "\n")

	-- 1. Agreeing manifest and lockfile pass (normalising repo forms and ignoring
	--    registry and transitive entries without resolving tree_id).
	do
		local repo = `{base}/agree`
		write(
			`{repo}/pesde.toml`,
			table.concat({
				'name = "acme/app"',
				'version = "0.1.0"',
				"",
				"[target]",
				'environment = "roblox"',
				"",
				"[dependencies]",
				'util = { name = "acme/util", version = "^1.2.0" }',
				"",
				"[peer_dependencies]",
				`lib = \{ repo = "acme/lib", rev = "{revOld}" }`,
				"",
			}, "\n")
		)
		write(`{repo}/pesde.lock`, baseLock)
		write(
			`{repo}/roblox_packages/lib.luau`,
			`return require("./.pesde/acme+lib/0.0.0-{treeId}/lib")\n`
		)
		write(
			`{repo}/roblox_packages/.pesde/acme+lib/0.0.0-{treeId}/lib/pesde.toml`,
			'name = "acme/lib"\nversion = "0.1.0"\n'
		)

		local settingsPath = `{base}/agree-settings.json`
		write(settingsPath, { manifests = { "pesde.toml" } })
		local snapPath = writeSnapshot(`{base}/agree-snap.json`, repo)

		local res = runPackScript({ snapPath, settingsPath })
		report(
			res.code == 0
				and contains(res.stdout, "1 manifest(s) agree across 1 pinned repo(s)")
				and contains(res.stdout, "1 lockfile(s) checked")
				and not contains(res.stdout, "no pesde.lock"),
			"agreeing manifest and pesde.lock pass (exit 0) across shorthand and full URL repos",
			trim(res.stdout .. res.stderr)
		)

		-- 2. Manifest rev changed after locking fails naming manifest, alias, and both revs.
		write(
			`{repo}/pesde.toml`,
			table.concat({
				'name = "acme/app"',
				'version = "0.1.0"',
				"",
				"[target]",
				'environment = "roblox"',
				"",
				"[peer_dependencies]",
				`lib = \{ repo = "acme/lib", rev = "{revNew}" }`,
				"",
			}, "\n")
		)
		local revChanged = runPackScript({ snapPath, settingsPath })
		report(
			revChanged.code == 1
				and contains(revChanged.stdout, "pesde.toml")
				and contains(revChanged.stdout, "lib")
				and contains(revChanged.stdout, revNew)
				and contains(revChanged.stdout, revOld),
			"manifest rev changed after locking fails (exit 1) naming manifest, alias, and both revs",
			trim(revChanged.stdout .. revChanged.stderr)
		)

		-- 3. Manifest repo changed for the same alias fails naming both repos.
		write(
			`{repo}/pesde.toml`,
			table.concat({
				'name = "acme/app"',
				'version = "0.1.0"',
				"",
				"[peer_dependencies]",
				`lib = \{ repo = "acme/other-lib", rev = "{revOld}" }`,
				"",
			}, "\n")
		)
		local repoChanged = runPackScript({ snapPath, settingsPath })
		report(
			repoChanged.code == 1
				and contains(repoChanged.stdout, "pesde.toml")
				and contains(repoChanged.stdout, "lib")
				and contains(repoChanged.stdout, "acme/other-lib")
				and contains(repoChanged.stdout, "acme/lib"),
			"manifest repo changed for same alias fails (exit 1) naming manifest, alias, and both repos",
			trim(repoChanged.stdout .. repoChanged.stderr)
		)

		-- 4. Alias added to the manifest and missing from the lock fails.
		write(
			`{repo}/pesde.toml`,
			table.concat({
				'name = "acme/app"',
				'version = "0.1.0"',
				"",
				"[dependencies]",
				'extra = { repo = "acme/extra", rev = "bbbb222" }',
				"",
				"[peer_dependencies]",
				`lib = \{ repo = "acme/lib", rev = "{revOld}" }`,
				"",
			}, "\n")
		)
		local added = runPackScript({ snapPath, settingsPath })
		report(
			added.code == 1
				and contains(added.stdout, "pesde.toml")
				and contains(added.stdout, "extra")
				and contains(added.stdout, "bbbb222")
				and contains(added.stdout, "pesde.lock"),
			"alias added to manifest and missing from pesde.lock fails (exit 1)",
			trim(added.stdout .. added.stderr)
		)

		-- 5. Alias left in the lock and gone from the manifest fails.
		write(
			`{repo}/pesde.toml`,
			'name = "acme/app"\nversion = "0.1.0"\n\n[dependencies]\nutil = { name = "acme/util", version = "^1.2.0" }\n'
		)
		local stale = runPackScript({ snapPath, settingsPath })
		report(
			stale.code == 1
				and contains(stale.stdout, "pesde.toml")
				and contains(stale.stdout, "lib")
				and contains(stale.stdout, revOld)
				and contains(stale.stdout, "pesde.lock"),
			"alias left in pesde.lock and removed from manifest fails (exit 1)",
			trim(stale.stdout .. stale.stderr)
		)
	end

	-- 6. No pesde.lock beside a manifest gives a note rather than a failure.
	do
		local repo = `{base}/no-lock`
		write(
			`{repo}/pesde.toml`,
			`name = "acme/app"\nversion = "0.1.0"\n\n[dependencies]\nlib = \{ repo = "acme/lib", rev = "{revOld}" }\n`
		)
		local settingsPath = `{base}/no-lock-settings.json`
		write(settingsPath, { manifests = { "pesde.toml" } })

		local res = runPackScript({ repo, settingsPath })
		report(
			res.code == 0
				and contains(res.stdout, "note: pesde.toml: no pesde.lock beside manifest; lock check skipped")
				and contains(res.stdout, "1 manifest(s) without pesde.lock"),
			"missing pesde.lock produces a note and passes (exit 0)",
			trim(res.stdout .. res.stderr)
		)
	end

	-- 7. Lockfile forms: two-level nested graph passes; unsupported/corrupt forms fail cleanly.
	do
		local repo = `{base}/lock-forms`
		write(
			`{repo}/pesde.toml`,
			`name = "acme/app"\nversion = "0.1.0"\n\n[dependencies]\nlib = \{ repo = "acme/lib", rev = "{revOld}" }\n`
		)
		write(
			`{repo}/pesde.lock`,
			table.concat({
				'name = "acme/app"',
				'version = "0.1.0"',
				"",
				`[graph."acme/lib"."0.0.0-{treeId} roblox"]`,
				`direct = ["lib", \{ repo = "https://github.com/acme/lib.git", rev = "{revOld}" }, "standard"]`,
				"",
				`[graph."acme/lib"."0.0.0-{treeId} roblox".pkg_ref]`,
				'ref_ty = "git"',
				'repo = "https://github.com/acme/lib.git"',
				`tree_id = "{treeId}"`,
				"",
			}, "\n")
		)
		local settingsPath = `{base}/lock-forms-settings.json`
		write(settingsPath, { manifests = { "pesde.toml" } })

		local nested = runPackScript({ repo, settingsPath })
		report(
			nested.code == 0 and contains(nested.stdout, "1 lockfile(s) checked"),
			"nested two-level [graph] lockfile agrees and passes (exit 0)",
			trim(nested.stdout .. nested.stderr)
		)

		-- Unsupported direct shape fails cleanly.
		write(
			`{repo}/pesde.lock`,
			table.concat({
				`[graph."acme/lib@0.0.0-{treeId} roblox"]`,
				'direct = { alias = "lib", repo = "https://github.com/acme/lib" }',
				"",
			}, "\n")
		)
		local badDirect = runPackScript({ repo, settingsPath })
		report(
			badDirect.code == 1
				and contains(badDirect.stdout, "pesde.lock")
				and contains(badDirect.stdout, "unsupported direct entry format"),
			"unsupported direct entry shape in pesde.lock fails (exit 1) naming the lockfile",
			trim(badDirect.stdout .. badDirect.stderr)
		)

		-- Unsupported top-level lock format without [graph] fails cleanly.
		write(
			`{repo}/pesde.lock`,
			'format = 2\n[importers."."]\ndependencies = {}\n'
		)
		local noGraph = runPackScript({ repo, settingsPath })
		report(
			noGraph.code == 1
				and contains(noGraph.stdout, "pesde.lock")
				and contains(noGraph.stdout, "unsupported lockfile format"),
			"lockfile without [graph] (importers format) fails (exit 1) naming the lockfile",
			trim(noGraph.stdout .. noGraph.stderr)
		)

		-- Direct git entry missing rev fails cleanly.
		write(
			`{repo}/pesde.lock`,
			table.concat({
				`[graph."acme/lib@0.0.0-{treeId} roblox"]`,
				'direct = ["lib", { repo = "https://github.com/acme/lib" }, "standard"]',
				"",
				`[graph."acme/lib@0.0.0-{treeId} roblox".pkg_ref]`,
				'ref_ty = "git"',
				"",
			}, "\n")
		)
		local noRev = runPackScript({ repo, settingsPath })
		report(
			noRev.code == 1
				and contains(noRev.stdout, "pesde.lock")
				and contains(noRev.stdout, "lib")
				and contains(noRev.stdout, "missing string repo or rev"),
			"direct git lock entry missing rev fails (exit 1) naming lockfile and alias",
			trim(noRev.stdout .. noRev.stderr)
		)

		-- Malformed TOML fails cleanly.
		write(`{repo}/pesde.lock`, "[graph.\nnot valid toml = = =\n")
		local badToml = runPackScript({ repo, settingsPath })
		report(
			badToml.code == 1
				and contains(badToml.stdout, "pesde.lock")
				and contains(badToml.stdout, "invalid TOML"),
			"malformed TOML in pesde.lock fails (exit 1) naming the lockfile",
			trim(badToml.stdout .. badToml.stderr)
		)
	end

	-- 8. Existing checks behave as before alongside lockfiles: allow admits
	--    cross-manifest splits, lock mismatch still fails under allow, and
	--    installed peer mismatch still fails when locks agree.
	do
		local repo = `{base}/coexist`
		write(
			`{repo}/apps/a/pesde.toml`,
			'name = "acme/a"\nversion = "0.1.0"\n\n[target]\nenvironment = "roblox"\n\n[dependencies]\nwidget = { repo = "acme/widget", rev = "1111aaa" }\ncore = { repo = "acme/core", rev = "2222bbb" }\n'
		)
		write(
			`{repo}/apps/a/pesde.lock`,
			table.concat({
				'[graph."acme/widget@0.0.0-aaaa roblox"]',
				'direct = ["widget", { repo = "https://github.com/acme/widget", rev = "1111aaa" }, "standard"]',
				'[graph."acme/core@0.0.0-bbbb roblox"]',
				'direct = ["core", { repo = "https://github.com/acme/core", rev = "2222bbb" }, "standard"]',
				"",
			}, "\n")
		)
		write(
			`{repo}/apps/b/pesde.toml`,
			'name = "acme/b"\nversion = "0.1.0"\n\n[dependencies]\ncore = { repo = "acme/core", rev = "3333ccc" }\n'
		)
		write(
			`{repo}/apps/b/pesde.lock`,
			table.concat({
				'[graph."acme/core@0.0.0-cccc roblox"]',
				'direct = ["core", { repo = "https://github.com/acme/core", rev = "3333ccc" }, "standard"]',
				"",
			}, "\n")
		)
		write(
			`{repo}/apps/a/roblox_packages/widget.luau`,
			'return require("./.pesde/acme+widget/0.0.0-aaaa/widget")\n'
		)
		write(
			`{repo}/apps/a/roblox_packages/.pesde/acme+widget/0.0.0-aaaa/widget/pesde.toml`,
			'name = "acme/widget"\nversion = "0.1.0"\n\n[peer_dependencies]\ncore = { repo = "acme/core", rev = "4444ddd" }\n'
		)

		local settingsPath = `{base}/coexist-settings.json`
		write(settingsPath, {
			manifests = { "apps/*/pesde.toml" },
			allow = {
				{ repo = "acme/core", revs = { "2222bbb", "3333ccc" } },
			},
		})

		local peerFail = runPackScript({ repo, settingsPath })
		report(
			peerFail.code == 1
				and contains(peerFail.stdout, "peer mismatch in apps/a/pesde.toml")
				and contains(peerFail.stdout, "4444ddd")
				and contains(peerFail.stdout, "2222bbb"),
			"installed peer mismatch still fails even when adjacent lockfiles agree",
			trim(peerFail.stdout .. peerFail.stderr)
		)

		-- Fix peer mismatch -> allowed split + agreeing lockfiles pass.
		write(
			`{repo}/apps/a/roblox_packages/.pesde/acme+widget/0.0.0-aaaa/widget/pesde.toml`,
			'name = "acme/widget"\nversion = "0.1.0"\n\n[peer_dependencies]\ncore = { repo = "acme/core", rev = "2222bbb" }\n'
		)
		local allowPass = runPackScript({ repo, settingsPath })
		report(
			allowPass.code == 0
				and contains(allowPass.stdout, "1 allowed split(s)")
				and contains(allowPass.stdout, "2 lockfile(s) checked"),
			"allowed cross-manifest split passes when each manifest agrees with its own lockfile and installed peers",
			trim(allowPass.stdout .. allowPass.stderr)
		)

		-- Stale lockfile on apps/b still fails even though both revs are in allow.
		write(
			`{repo}/apps/b/pesde.lock`,
			table.concat({
				'[graph."acme/core@0.0.0-bbbb roblox"]',
				'direct = ["core", { repo = "https://github.com/acme/core", rev = "2222bbb" }, "standard"]',
				"",
			}, "\n")
		)
		local lockUnderAllow = runPackScript({ repo, settingsPath })
		report(
			lockUnderAllow.code == 1
				and contains(lockUnderAllow.stdout, "apps/b/pesde.toml")
				and contains(lockUnderAllow.stdout, "3333ccc")
				and contains(lockUnderAllow.stdout, "2222bbb"),
			"allow exemptions do not mask a lockfile mismatch on an individual manifest",
			trim(lockUnderAllow.stdout .. lockUnderAllow.stderr)
		)
	end

	workspace.remove(runtime, base)
end
