--!strict
-- Default run worktrees live in `~/.limen/worktrees/<target id>/<run id>`:
--
--   * without `target.worktrees`, `workspace.worktreesOf` and the `worktree`
--     node place worktrees under `<home>/.limen/worktrees/<target>/<run id>`,
--     resolving `<home>` from `USERPROFILE`, then `HOME`, and creating folders
--     as needed;
--   * a target's `worktrees` setting still resolves relative to the checkout
--     and takes precedence over the home default;
--   * an existing run whose state recorded a worktree keeps using that
--     directory without moving anything;
--   * a fake home holding client configuration folders lets a worktree be
--     made, matching workspaces under home, while an instruction file in that
--     home is refused for both worktrees and workspaces;
--   * when neither `USERPROFILE` nor `HOME` is set, worktree resolution fails
--     with a message naming both variables instead of guessing.
--
-- Every test injects a fake `env` and never reads or writes the real home.
-- Run from tests/run or tests/only worktrees-home.

local agent = require("@work/agent")
local fixtures = require("./fixtures/sprint/fixture")
local runner = require("./runner")
local runtime = require("@runtime")
local schema = require("@schema")
local silo = require("@work/silo")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function norm(path: string): string
	return string.lower(workspace.normalize(path))
end

local function isWithinOrAncestor(path: string, anchor: string): boolean
	local p = norm(path)
	local a = norm(anchor)
	if p == a then
		return true
	end
	if string.sub(p, 1, #a + 1) == a .. "/" then
		return true
	end
	if string.sub(a, 1, #p + 1) == p .. "/" then
		return true
	end
	return false
end

-- Wraps workflow.tools with an injected `env` and isolates `isFile`/`isDir`
-- from unrelated entries in ancestors above `base` (such as a real home folder
-- above tempDir on Windows).
local function isolatedTools(base: string, envFn: (name: string) -> string?): workflow.Tools
	local real = workflow.tools(function() end)
	local function allowed(path: string): boolean
		return isWithinOrAncestor(path, base) or isWithinOrAncestor(path, ROOT)
	end
	return table.freeze({
		run = real.run,
		readFile = real.readFile,
		writeFile = real.writeFile,
		isFile = function(path: string): boolean
			return if allowed(path) then real.isFile(path) else false
		end,
		isDir = function(path: string): boolean
			return if allowed(path) then real.isDir(path) else false
		end,
		makeDir = real.makeDir,
		listDir = real.listDir,
		removeDir = real.removeDir,
		removeFile = real.removeFile,
		rename = real.rename,
		sha256 = real.sha256,
		jsonEncode = real.jsonEncode,
		jsonDecode = real.jsonDecode,
		jsonArray = real.jsonArray,
		tempDir = real.tempDir,
		env = envFn,
		os = real.os,
		log = real.log,
		executable = real.executable,
	})
end

local function makeEnv(overrides: { [string]: string? }): (name: string) -> string?
	return function(name: string): string?
		local upper = string.upper(name)
		if upper == "USERPROFILE" then
			return overrides.USERPROFILE
		elseif upper == "HOME" then
			return overrides.HOME
		end
		return runtime.env(name)
	end
end

local function makeTargetFixture(label: string, worktreesSetting: string?): (fixtures.Fixture, string)
	local f = fixtures.new(nil)
	local targetFile = `{f.root}/targets/example.json`
	local data = runtime.jsonDecode(runtime.readFile(targetFile)) :: { [string]: any }
	data.worktrees = worktreesSetting
	runtime.writeFile(targetFile, runtime.jsonEncode(data) .. "\n")
	return f, targetFile
end

local function worktreeCtx(
	f: fixtures.Fixture,
	targetFile: string,
	runId: string,
	tools: workflow.Tools,
	harnessPins: { [string]: any }?
): workflow.DeterministicContext
	local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any
	return {
		state = { brief = { target = "example", base = "main" } },
		inputs = { target = "example", base = "main" },
		run = {
			id = runId,
			root = f.root,
			dir = `{f.base}/runs/{runId}`,
			workflow = wf,
			pins = { target = "example", targetFile = targetFile },
			harness = harnessPins,
		} :: any,
		node = { id = "worktree", kind = "deterministic", run = "worktree" },
		tools = tools,
		handoffs = {},
	} :: any
end

-- Client config folder names relative to `~` declared by every bundled client pack.
local function bundledConfigNames(): { string }
	local launchers = schema.load.allClientLaunchers(ROOT)
	local names: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, launcher in launchers do
		if typeof(launcher.config) == "string" and string.sub(launcher.config, 1, 2) == "~/" then
			local rel = string.sub(launcher.config, 3)
			if rel ~= "" and not seen[rel] then
				seen[rel] = true
				table.insert(names, rel)
			end
		end
	end
	table.sort(names)
	return names
end

return function(report: Report)
	local base = scratch("worktrees-home")

	-- 1. workspace.worktreesOf resolution: USERPROFILE, HOME fallback, precedence,
	--    target.worktrees override, and missing home error.
	do
		local winHome = `{base}/win-home`
		local unixHome = `{base}/unix-home`
		local checkout = `{base}/repo`

		local fromProfile, profileErr = workspace.worktreesOf(
			checkout,
			{ id = "app" },
			makeEnv({ USERPROFILE = winHome, HOME = unixHome })
		)
		report(
			fromProfile == workspace.normalize(`{winHome}/.limen/worktrees/app`) and profileErr == nil,
			"workspace.worktreesOf defaults to <USERPROFILE>/.limen/worktrees/<target>, preferring USERPROFILE over HOME",
			tostring(fromProfile or profileErr)
		)

		local fromHome, homeErr = workspace.worktreesOf(
			checkout,
			{ id = "app" },
			makeEnv({ USERPROFILE = nil, HOME = unixHome })
		)
		local fromHomeEmpty, homeEmptyErr = workspace.worktreesOf(
			checkout,
			{ id = "app" },
			makeEnv({ USERPROFILE = "", HOME = unixHome })
		)
		report(
			fromHome == workspace.normalize(`{unixHome}/.limen/worktrees/app`)
				and homeErr == nil
				and fromHomeEmpty == workspace.normalize(`{unixHome}/.limen/worktrees/app`)
				and homeEmptyErr == nil,
			"workspace.worktreesOf falls back to HOME when USERPROFILE is absent or empty",
			`nil={tostring(fromHome or homeErr)}; empty={tostring(fromHomeEmpty or homeEmptyErr)}`
		)

		local overridden, overrideErr = workspace.worktreesOf(
			checkout,
			{ id = "app", worktrees = "../custom-{id}" },
			makeEnv({ USERPROFILE = nil, HOME = nil })
		)
		report(
			overridden == workspace.normalize(`{base}/custom-app`) and overrideErr == nil,
			"a target's worktrees setting still resolves relative to the checkout and wins even without a home folder",
			tostring(overridden or overrideErr)
		)

		local missing, missingErr = workspace.worktreesOf(
			checkout,
			{ id = "app" },
			makeEnv({ USERPROFILE = nil, HOME = nil })
		)
		report(
			missing == nil
				and typeof(missingErr) == "string"
				and string.find(missingErr :: string, "USERPROFILE", 1, true) ~= nil
				and string.find(missingErr :: string, "HOME", 1, true) ~= nil,
			"when neither USERPROFILE nor HOME is set, workspace.worktreesOf fails naming both variables",
			tostring(missingErr)
		)
	end

	-- 2. Default worktree node lands under injected home at .limen/worktrees/<target>/<run id>
	--    and creates missing parent directories.
	do
		local f, targetFile = makeTargetFixture("default-node", nil)
		local fakeHome = `{f.base}/fake-home`
		workspace.makeDirs(runtime :: any, fakeHome)
		local env = makeEnv({ USERPROFILE = fakeHome })
		local tools = isolatedTools(f.base, env)
		local ctx = worktreeCtx(f, targetFile, "run-default-1", tools)

		local result = workNodes.worktree(ctx)
		local expectedDir = workspace.normalize(`{fakeHome}/.limen/worktrees/example/run-default-1`)
		local wt = ctx.state.worktree
		report(
			result.ok
				and typeof(wt) == "table"
				and norm(wt.dir) == norm(expectedDir)
				and runtime.isDir(expectedDir)
				and runtime.isFile(`{expectedDir}/src/hello.txt`),
			"the worktree node places the default worktree under injected home at .limen/worktrees/<target>/<run id>",
			if result.ok then `dir={wt.dir}` else result.summary
		)
		if typeof(wt) == "table" then
			workspace.removeWorktree(runtime :: any, wt, true)
		end
		workspace.remove(runtime, f.base)
	end

	-- 3. Target's `worktrees` setting still wins in the worktree node.
	do
		local f, targetFile = makeTargetFixture("custom-node", "../chosen-{id}")
		local fakeHome = `{f.base}/fake-home`
		workspace.makeDirs(runtime :: any, fakeHome)
		local env = makeEnv({ USERPROFILE = fakeHome })
		local tools = isolatedTools(f.base, env)
		local ctx = worktreeCtx(f, targetFile, "run-custom-1", tools)

		local result = workNodes.worktree(ctx)
		local expectedDir = workspace.normalize(`{f.base}/chosen-example/run-custom-1`)
		local wt = ctx.state.worktree
		report(
			result.ok
				and typeof(wt) == "table"
				and norm(wt.dir) == norm(expectedDir)
				and runtime.isDir(expectedDir)
				and not runtime.isDir(`{fakeHome}/.limen`),
			"a target with a worktrees setting still creates its worktree relative to the checkout, leaving home untouched",
			if result.ok then `dir={wt.dir}` else result.summary
		)
		if typeof(wt) == "table" then
			workspace.removeWorktree(runtime :: any, wt, true)
		end
		workspace.remove(runtime, f.base)
	end

	-- 4. Fake home with client configuration folders allows worktree creation
	--    and matches workspace hazard checks; an instruction file in that fake
	--    home is refused for both worktrees and workspaces.
	do
		local f, targetFile = makeTargetFixture("home-configs", nil)
		local fakeHome = `{f.base}/fake-home`
		local configNames = bundledConfigNames()
		for _, folder in configNames do
			workspace.makeDirs(runtime :: any, `{fakeHome}/{folder}`)
		end
		workspace.makeDirs(runtime :: any, `{fakeHome}/.sample-client`)
		workspace.makeDirs(runtime :: any, `{fakeHome}/.editor-config`)
		fixtures.launcher(f, {
			id = "sample-client",
			command = { "sample-cli", "-p", "{prompt}" },
			spend = false,
			upward = {
				{ name = ".sample-client", what = "a sample client configuration folder" },
				{ name = "CLIENT.md", what = "a client instruction file read from every parent" },
			},
			config = "~/.sample-client",
		})
		local env = makeEnv({ USERPROFILE = fakeHome })
		local tools = isolatedTools(f.base, env)

		-- 4a. Worktree succeeds when fake home holds only client config folders.
		local okCtx = worktreeCtx(f, targetFile, "run-configs-ok", tools)
		local okResult = workNodes.worktree(okCtx)
		local okWt = okCtx.state.worktree

		-- 4b. Workspace (silo) under the same fake home passes hazards identically.
		local allLaunchers = schema.load.allClientLaunchers(f.root)
		local loadedPack = schema.load.pack(`{f.root}/packs/example`, { person = false, packs = `{f.root}/packs` }) :: schema.LoadedPack
		for id, launcher in loadedPack.launchers do
			allLaunchers[id] = launcher
		end
		local upward, configs = workspace.upwardOf(allLaunchers, env)
		local siloDir = `{fakeHome}/.limen/workspaces/silo-ok`
		local plan: silo.Plan = {
			tracked = { "src/hello.txt", "docs/guide.md" },
			readable = { "docs/guide.md" },
			environment = {},
			siloed = true,
		}
		local siloBuilt = silo.build(tools :: any, plan, f.repo, siloDir, {})
		local wtClean = if typeof(okWt) == "table" then workspace.instructions(tools, okWt.dir, upward, configs) else {}
		local wsClean = workspace.hazards(tools, siloDir, upward, configs, true)
		report(
			okResult.ok
				and typeof(okWt) == "table"
				and #configNames > 0
				and siloBuilt ~= nil
				and #wtClean == 0
				and #wsClean == 0,
			"a fake home holding client configuration folders lets both a worktree and a workspace under home pass",
			if okResult.ok
				then `configs={table.concat(configNames, ",")}; wtHazards={#wtClean}; wsHazards={#wsClean}`
				else okResult.summary
		)
		if typeof(okWt) == "table" then
			workspace.removeWorktree(runtime :: any, okWt, true)
		end

		-- 4c. Separately, a fake home holding an instruction file is refused for
		--     both a worktree and a workspace under home.
		local dirtyHome = `{f.base}/dirty-home`
		for _, folder in configNames do
			workspace.makeDirs(runtime :: any, `{dirtyHome}/{folder}`)
		end
		local instructionFile = `{dirtyHome}/CLIENT.md`
		runtime.writeFile(instructionFile, "Do not inherit this instruction.\n")
		local dirtyEnv = makeEnv({ USERPROFILE = dirtyHome })
		local dirtyTools = isolatedTools(f.base, dirtyEnv)
		local dirtyCtx = worktreeCtx(f, targetFile, "run-dirty-home", dirtyTools)
		local dirtyResult = workNodes.worktree(dirtyCtx)
		local refusedDir = workspace.normalize(`{dirtyHome}/.limen/worktrees/example/run-dirty-home`)

		local dirtyUpward, dirtyConfigs = workspace.upwardOf(allLaunchers, dirtyEnv)
		local dirtySiloDir = `{dirtyHome}/.limen/workspaces/silo-dirty`
		silo.build(dirtyTools :: any, plan, f.repo, dirtySiloDir, {})
		local wtDirty = workspace.instructions(dirtyTools, refusedDir, dirtyUpward, dirtyConfigs)
		local wsDirty = workspace.hazards(dirtyTools, dirtySiloDir, dirtyUpward, dirtyConfigs, true)
		report(
			not dirtyResult.ok
				and string.find(dirtyResult.summary, "not clean", 1, true) ~= nil
				and string.find(dirtyResult.summary, "CLIENT.md", 1, true) ~= nil
				and not runtime.isDir(refusedDir)
				and #wtDirty == 1
				and #wsDirty == 1
				and norm(wtDirty[1].path) == norm(instructionFile)
				and norm(wsDirty[1].path) == norm(instructionFile),
			"an instruction file in the fake home is refused for a worktree just as it is for a workspace, and the worktree is removed",
			`worktree={dirtyResult.summary}; wtDirty={#wtDirty}; wsDirty={#wsDirty}`
		)
		workspace.remove(runtime, f.base)
	end

	-- 5. Missing home folder fails with a clear message and creates nothing.
	do
		local f, targetFile = makeTargetFixture("missing-home", nil)
		local env = makeEnv({ USERPROFILE = nil, HOME = nil })
		local tools = isolatedTools(f.base, env)
		local ctx = worktreeCtx(f, targetFile, "run-no-home", tools)

		local result = workNodes.worktree(ctx)
		report(
			not result.ok
				and ctx.state.worktree == nil
				and string.find(result.summary, "USERPROFILE", 1, true) ~= nil
				and string.find(result.summary, "HOME", 1, true) ~= nil,
			"when neither USERPROFILE nor HOME is set, the worktree node fails with its message",
			result.summary
		)
		workspace.remove(runtime, f.base)
	end

	-- 6. An existing run that already has a recorded worktree keeps using it
	--    (both through shared state and for a receives node reading state.json).
	do
		local f, targetFile = makeTargetFixture("existing-run", nil)
		local recordedDir = workspace.normalize(`{f.base}/legacy-runs/run-existing-1`)
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = recordedDir,
			branch = "limen/run-existing-1",
			env = { EXAMPLE_MARK = "{worktree}/mark" },
		}) :: workspace.Worktree
		local runDir = `{f.base}/runs/run-existing-1`
		workspace.makeDirs(runtime :: any, runDir)
		runtime.writeFile(`{runDir}/state.json`, runtime.jsonEncode({ state = { worktree = wt } }) .. "\n")

		local fakeHome = `{f.base}/unused-home`
		workspace.makeDirs(runtime :: any, fakeHome)
		local env = makeEnv({ USERPROFILE = fakeHome })
		local tools = isolatedTools(f.base, env)
		local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any

		-- Session with empty ctx.state (like a receives node) still uses the recorded directory.
		local opened = agent.session.open({
			state = {},
			inputs = {},
			run = {
				id = "run-existing-1",
				root = f.root,
				dir = runDir,
				workflow = wf,
				pins = { target = "example", targetFile = targetFile, branch = wt.branch, base = wt.commit },
			} :: any,
			node = {
				id = "document",
				kind = "agent",
				run = "session",
				role = "engineer",
				profile = "write",
				budget = { usd = 1, turns = 5 },
				receives = { "condense" },
			} :: any,
			tools = tools,
			handoffs = { condense = { behavior = "Existing run stays put." } },
			history = {},
			attempt = 1,
			feedback = {},
		} :: any)
		report(
			opened.ok
				and opened.workspace ~= nil
				and norm(opened.workspace :: string) == norm(recordedDir)
				and not runtime.isDir(`{fakeHome}/.limen`),
			"a run that already has a worktree keeps using the directory its state recorded without moving",
			if opened.ok then `workspace={tostring(opened.workspace)}` else tostring(opened.summary)
		)
		workspace.removeWorktree(runtime :: any, wt, true)
		workspace.remove(runtime, f.base)
	end

	-- 7. runtime.setEnv updates in-process env and propagates to child processes
	--    (both without options.env and merged beneath per-call options.env).
	do
		local key = "LIMEN_SETENV_TEST"
		local value = `{base}/env-home`
		runtime.setEnv(key, value)
		local inProc = runtime.env(key)
		local childPlain = runtime.run("sh", { "-c", `printf "%s" "${key}"` })
		local childExtra = runtime.run("sh", { "-c", `printf "%s|%s" "${key}" "$LIMEN_EXTRA"` }, { env = { LIMEN_EXTRA = "extra-1" } })
		local childOverride = runtime.run("sh", { "-c", `printf "%s" "${key}"` }, { env = { [key] = "per-call-override" } })

		local spawnOk = true
		local spawnOut = ""
		if not runtime.lacks.spawn then
			local child = runtime.spawn("sh", { "-c", `printf "%s\\n" "${key}"` })
			spawnOut = child:readLine() or ""
			local status = child:wait()
			spawnOk = status.ok and spawnOut == value
		end

		report(
			inProc == value
				and childPlain.ok
				and childPlain.stdout == value
				and childExtra.ok
				and childExtra.stdout == `{value}|extra-1`
				and childOverride.ok
				and childOverride.stdout == "per-call-override"
				and spawnOk,
			"runtime.setEnv updates runtime.env and child processes inherit it while per-call options.env overrides it",
			`inProc={tostring(inProc)}; plain={childPlain.stdout}; extra={childExtra.stdout}; override={childOverride.stdout}; spawn={spawnOut}`
		)
	end

	-- 8. Home worktrees guard: passes when temp home's .limen/worktrees is absent
	--    or empty (even if another home folder gains a worktree), and fails when
	--    a worktree is written under the default temp home.
	do
		local tempHome = `{base}/isolated-home`
		local otherHome = `{base}/other-home`
		workspace.makeDirs(runtime :: any, tempHome)
		workspace.makeDirs(runtime :: any, `{otherHome}/.limen/worktrees/other-target/run-concurrent`)

		local quiet = function(_text: string) end
		local absentSuite = runner.new({ print = quiet })
		local absentOk = runner.checkHomeWorktrees(absentSuite, tempHome)

		workspace.makeDirs(runtime :: any, `{tempHome}/.limen/worktrees`)
		local emptySuite = runner.new({ print = quiet })
		local emptyOk = runner.checkHomeWorktrees(emptySuite, tempHome)

		report(
			absentOk
				and absentSuite.failures() == 0
				and emptyOk
				and emptySuite.failures() == 0,
			"home worktrees guard passes when temp home .limen/worktrees is absent or empty, regardless of folders elsewhere",
			`absent={tostring(absentOk)}; empty={tostring(emptyOk)}`
		)

		-- A test that writes a worktree under the default home trips the guard.
		local f, targetFile = makeTargetFixture("leaked-default", nil)
		local leakEnv = makeEnv({ USERPROFILE = tempHome, HOME = tempHome })
		local leakTools = isolatedTools(base, leakEnv)
		local leakCtx = worktreeCtx(f, targetFile, "run-leaked-1", leakTools)
		local leakRes = workNodes.worktree(leakCtx)
		local leakWt = leakCtx.state.worktree
		local leakSuite = runner.new({ print = quiet })
		local leakGuardOk = runner.checkHomeWorktrees(leakSuite, tempHome)
		local leakFailed = table.concat(leakSuite.failedChecks(), "; ")
		report(
			leakRes.ok
				and not leakGuardOk
				and leakSuite.failures() == 1
				and string.find(leakFailed, "example/run-leaked-1", 1, true) ~= nil,
			"a worktree written under the default home fails the home worktrees guard, naming the leaked path",
			leakFailed
		)
		if typeof(leakWt) == "table" then
			workspace.removeWorktree(runtime :: any, leakWt, true)
		end
		workspace.remove(runtime, f.base)
	end

	workspace.remove(runtime, base)
end
