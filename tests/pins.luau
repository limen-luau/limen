--!strict
-- Pins pack: manifest agreement, allow lists, installed peer dependency
-- checks from each manifest's own folder, Lute TOML refusal, and seated
-- sprint fixture integration.
--
-- Run from tests/run or tests/only pins.

local fixtures = require("./fixtures/sprint/fixture")
local pesde = require("../packs/pins/pesde")
local pinsCheck = require("../packs/pins/check")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local PACK_DIR = `{ROOT}/packs/pins`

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

local function commitAll(dir: string, message: string)
	git(dir, { "add", "." })
	git(dir, { "commit", "-q", "--allow-empty", "-m", message })
end

local function writeSnapshot(path: string, worktree: string): string
	write(path, {
		version = 1,
		run = "pins-test",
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
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { JIG_PERSON = "" } })
end

local function commandsWorkflow(base: string): string
	local file = `{base}/sprint-pins.json`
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

local function installPinsPack(rootDir: string)
	fixtures.copyTree(PACK_DIR, `{rootDir}/packs/pins`)
	write(`{rootDir}/.luaurc`, {
		aliases = {
			runtime = `{ROOT}/src/runtime`,
			scope = `{ROOT}/src/scope`,
			schema = `{ROOT}/src/schema`,
		},
	})
end

return function(report: Report)
	local base = scratch("pins")

	-- 1. packs/pins validates with no roles and declares pins-agree.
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
				and #ids == 1
				and ids[1] == "pins-agree",
			"packs/pins validates with no roles and declares pins-agree",
			if loaded then table.concat(ids, ", ") else table.concat(issues, "; ")
		)
	end

	-- 2. Repo normalization unifies GitHub URLs and shorthand.
	do
		report(
			pesde.normalizeRepo("acme/core") == "acme/core"
				and pesde.normalizeRepo("https://github.com/acme/core.git") == "acme/core"
				and pesde.normalizeRepo("https://github.com/acme/core/") == "acme/core"
				and pesde.normalizeRepo("https://git.example.invalid/acme/core.git") == "https://git.example.invalid/acme/core"
				and typeof(pinsCheck.evaluate) == "function",
			"pesde.normalizeRepo normalizes shorthand and GitHub URL forms to one key",
			pesde.normalizeRepo("https://github.com/acme/core.git")
		)
	end

	-- 3. Lute lacks TOML: pins-agree exits 2 saying TOML needs Lune, and
	--    tests/pins skips TOML-dependent fixtures on Lute.
	do
		local probeRepo = `{base}/lute-repo`
		write(`{probeRepo}/pesde.toml`, '[dependencies]\ncore = { repo = "acme/core", rev = "aaaa111" }\n')
		local probeSettings = `{base}/lute-settings.json`
		write(probeSettings, { manifests = { "pesde.toml" } })

		if runtime.lacks.toml then
			local res = runPackScript({ probeRepo, probeSettings })
			local out = res.stdout .. res.stderr
			report(
				res.code == 2 and contains(out, "Lune") and contains(out, "TOML"),
				"pins-agree exits 2 on Lute reporting that TOML requires Lune",
				trim(out)
			)
			workspace.remove(runtime, base)
			runtime.print(`skip  pins pack checks and seated sprint fixture: {runtime.name} has no TOML decoder, so these run on Lune`)
			return
		end

		local luteCheck = runtime.run("lute", { "run", `{PACK_DIR}/pins-agree.luau`, probeRepo, probeSettings }, { cwd = ROOT })
		local luteOut = luteCheck.stdout .. luteCheck.stderr
		report(
			luteCheck.code == 2 and contains(luteOut, "Lune") and contains(luteOut, "TOML"),
			"pins-agree exits 2 on Lute reporting that TOML requires Lune",
			trim(luteOut)
		)

		local luteSuite = runtime.run("lute", { "run", "tests/only", "pins" }, { cwd = ROOT })
		report(
			luteSuite.ok
				and contains(luteSuite.stdout, "skip  ")
				and contains(luteSuite.stdout, "run on Lune")
				and contains(luteSuite.stdout, "all checks passed"),
			"tests/pins passes on Lute and skips TOML-dependent checks saying they run on Lune",
			trim(luteSuite.stdout .. luteSuite.stderr)
		)
	end

	-- 4. Agreeing pins pass and uninstalled packages are reported as notes.
	do
		local repo = `{base}/agree-repo`
		write(
			`{repo}/apps/client/pesde.toml`,
			'name = "acme/client"\nversion = "0.1.0"\n\n[dependencies]\ncore = { repo = "acme/core", rev = "aaaa111" }\nutil = { name = "acme/util", version = "^0.2.0" }\n'
		)
		write(
			`{repo}/apps/server/pesde.toml`,
			'name = "acme/server"\nversion = "0.1.0"\n\n[dependencies]\ncore = { repo = "https://github.com/acme/core.git", rev = "aaaa111" }\n'
		)
		local settingsPath = `{base}/agree-settings.json`
		write(settingsPath, {
			manifests = { "apps/*/pesde.toml" },
		})
		local snapPath = writeSnapshot(`{base}/agree-snap.json`, repo)

		local agree = runPackScript({ snapPath, settingsPath })
		report(
			agree.code == 0
				and contains(agree.stdout, "2 manifest(s) agree across 1 pinned repo(s)")
				and contains(agree.stdout, "not installed")
				and contains(agree.stdout, "note: apps/client/pesde.toml: core (acme/core @ aaaa111) is not installed")
				and contains(agree.stdout, "note: apps/server/pesde.toml: core (acme/core @ aaaa111) is not installed"),
			"agreeing pins pass (exit 0) and uninstalled packages produce notes rather than failures",
			trim(agree.stdout .. agree.stderr)
		)

		-- 5. Two revs of one repo fail naming the repo, both revs, and both manifests.
		write(
			`{repo}/apps/server/pesde.toml`,
			'name = "acme/server"\nversion = "0.1.0"\n\n[dependencies]\ncore = { repo = "acme/core", rev = "bbbb222" }\n'
		)
		local disagree = runPackScript({ snapPath, settingsPath })
		report(
			disagree.code == 1
				and contains(disagree.stdout, "acme/core")
				and contains(disagree.stdout, "aaaa111")
				and contains(disagree.stdout, "bbbb222")
				and contains(disagree.stdout, "apps/client/pesde.toml")
				and contains(disagree.stdout, "apps/server/pesde.toml"),
			"two revs of one repo fail (exit 1) naming the repo, each rev, and which manifests pin it",
			trim(disagree.stdout .. disagree.stderr)
		)

		-- 6. An allow entry admits the listed revs, and rejects an unlisted third rev.
		local allowSettings = `{base}/allow-settings.json`
		write(allowSettings, {
			manifests = { "apps/*/pesde.toml" },
			allow = {
				{ repo = "acme/core", revs = { "aaaa111", "bbbb222" } },
			},
		})
		local allowed = runPackScript({ snapPath, allowSettings })
		report(
			allowed.code == 0 and contains(allowed.stdout, "1 allowed split(s)"),
			"an allow entry admits the configured revs for a split repo",
			trim(allowed.stdout .. allowed.stderr)
		)

		write(
			`{repo}/apps/tool/pesde.toml`,
			'name = "acme/tool"\nversion = "0.1.0"\n\n[dependencies]\ncore = { repo = "acme/core", rev = "cccc333" }\n'
		)
		local unallowed = runPackScript({ snapPath, allowSettings })
		report(
			unallowed.code == 1
				and contains(unallowed.stdout, "acme/core")
				and contains(unallowed.stdout, "cccc333")
				and contains(unallowed.stdout, "apps/tool/pesde.toml")
				and contains(unallowed.stdout, "unallowed"),
			"a rev outside the allow entry fails naming the unallowed rev and manifest",
			trim(unallowed.stdout .. unallowed.stderr)
		)
	end

	-- 7. Installed peer checks resolve from each manifest's own folder:
	--    mismatched peer fails, matching peer passes, another folder without
	--    its own install stays a note, and **/pesde.toml skips .pesde/.
	do
		local repo = `{base}/peers-repo`
		write(
			`{repo}/apps/client/pesde.toml`,
			'name = "acme/client"\nversion = "0.1.0"\n\n[target]\nenvironment = "roblox"\n\n[dependencies]\nwidget = { repo = "acme/widget", rev = "1111aaa" }\ncore = { repo = "acme/core", rev = "2222bbb" }\n'
		)
		write(
			`{repo}/apps/other/pesde.toml`,
			'name = "acme/other"\nversion = "0.1.0"\n\n[target]\nenvironment = "roblox"\n\n[dependencies]\nwidget = { repo = "acme/widget", rev = "1111aaa" }\ncore = { repo = "acme/core", rev = "2222bbb" }\n'
		)
		-- Install widget beside apps/client via roblox_packages linker + .pesde layout.
		write(
			`{repo}/apps/client/roblox_packages/widget.luau`,
			'local module = require(script.Parent[".pesde"]["git#widget"]["0.1.0"]["widget"])\nreturn module\n'
		)
		write(
			`{repo}/apps/client/roblox_packages/.pesde/git#widget/0.1.0/widget/pesde.toml`,
			'name = "acme/widget"\nversion = "0.1.0"\n\n[peer_dependencies]\ncore = { repo = "acme/core", rev = "3333ccc" }\n'
		)
		-- Install core beside apps/client via direct .pesde/<owner>+<repo>/<rev>/<name> layout.
		write(
			`{repo}/apps/client/roblox_packages/.pesde/acme+core/2222bbb/core/pesde.toml`,
			'name = "acme/core"\nversion = "0.1.0"\n'
		)

		local settingsPath = `{base}/peers-settings.json`
		write(settingsPath, {
			manifests = { "**/pesde.toml" },
		})
		local snapPath = writeSnapshot(`{base}/peers-snap.json`, repo)

		local mismatch = runPackScript({ snapPath, settingsPath })
		report(
			mismatch.code == 1
				and contains(mismatch.stdout, "2 manifest(s)")
				and contains(mismatch.stdout, "peer mismatch in apps/client/pesde.toml")
				and contains(mismatch.stdout, "acme/widget")
				and contains(mismatch.stdout, "acme/core")
				and contains(mismatch.stdout, "3333ccc")
				and contains(mismatch.stdout, "2222bbb")
				and contains(mismatch.stdout, "note: apps/other/pesde.toml: widget (acme/widget @ 1111aaa) is not installed"),
			"a consumer pinning a peer at a different commit than its installed package fails, while another manifest without its own install gets a note",
			trim(mismatch.stdout .. mismatch.stderr)
		)

		-- Align widget's declared peer commit with the consumer: passes, and string-require linker works too.
		write(
			`{repo}/apps/client/roblox_packages/widget.luau`,
			'local module = require("./.pesde/git#widget/0.1.0/widget/src")\nreturn module\n'
		)
		write(
			`{repo}/apps/client/roblox_packages/.pesde/git#widget/0.1.0/widget/pesde.toml`,
			'name = "acme/widget"\nversion = "0.1.0"\n\n[peer_dependencies]\ncore = { repo = "acme/core", rev = "2222bbb" }\n'
		)
		local aligned = runPackScript({ snapPath, settingsPath })
		report(
			aligned.code == 0
				and contains(aligned.stdout, "2 installed package(s) checked, 2 not installed")
				and contains(aligned.stdout, "note: apps/other/pesde.toml: widget (acme/widget @ 1111aaa) is not installed"),
			"installed packages whose declared peer matches the consumer pass (exit 0) while uninstalled peers stay notes",
			trim(aligned.stdout .. aligned.stderr)
		)
	end

	-- 8. Invalid settings exit 2 with error on stderr.
	do
		local repo = `{base}/bad-settings-repo`
		write(`{repo}/pesde.toml`, '[dependencies]\n')
		local badSettings = `{base}/bad-settings.json`
		write(badSettings, { manifests = runtime.jsonArray({}) })
		local badRes = runPackScript({ repo, badSettings })
		report(
			badRes.code == 2 and contains(badRes.stderr, "settings.manifests"),
			"invalid settings exit 2 with error on stderr",
			trim(badRes.stdout .. badRes.stderr)
		)
	end

	-- 9. Seated on a sprint fixture: planted pin disagreement fails the commands gate.
	do
		local impl = shared.registry()
		local sf = fixtures.new(nil)
		installPinsPack(sf.root)

		write(
			`{sf.repo}/packages/one/pesde.toml`,
			'name = "acme/one"\nversion = "0.1.0"\n\n[dependencies]\ncore = { repo = "acme/core", rev = "aaaa111" }\n'
		)
		write(
			`{sf.repo}/packages/two/pesde.toml`,
			'name = "acme/two"\nversion = "0.1.0"\n\n[dependencies]\ncore = { repo = "acme/core", rev = "bbbb222" }\n'
		)
		commitAll(sf.repo, "chore: add disagreeing pesde manifests")

		local targetPath = `{sf.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["jig/pins"] = {
				version = "0.1.0",
				settings = {
					manifests = { "packages/*/pesde.toml" },
				},
				notes = "Seat pins pack on sprint fixture.",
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
				and #seated == 1
				and seated[1].seat == "jig/pins"
				and seated[1].id == "pins-agree"
				and seated[1].ok == false
				and seated[1].code == 1
				and contains(seated[1].summary, "acme/core")
				and contains(cmdCheck.summary, "jig/pins:pins-agree"),
			"packs/pins seated on a sprint fixture fails the commands gate on a planted pin disagreement",
			if cmdCheck then cmdCheck.summary else "missing commands check"
		)
		cleanupView(driven)
		workspace.remove(runtime, sf.base)
	end

	workspace.remove(runtime, base)
end
