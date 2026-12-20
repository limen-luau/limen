--!strict
-- Target setup steps and standing checks:
--
--   * steps.setup runs setup commands in order, forwards env, skips steps
--     whose paths miss changed files, and stops on the first failure;
--   * steps.checks runs target checks with relative cwd and env forwarding,
--     skips unmatched paths, and captures tail output on failure;
--   * gates.commands runs a target's checks after Done when in the same
--     place with the target's environment, counts them apart in the summary,
--     lists each check in details, fails naming a failing check's id, skips
--     checks whose paths the attempt did not touch, and still fails when the
--     brief names no Done when command;
--   * jig checks runs setup then checks in a worktree and refuses the
--     target's own checkout;
--   * a sprint fixture whose target declares a failing check reaches review
--     with that failure.
--
-- Run from tests/run or tests/only target-checks.

local brief = require("@brief")
local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local steps = require("@workspace/steps")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function scratch(name: string): string
	local dir = `{runtime.tempDir()}/jig-tests-{name}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function write(path: string, contents: string)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(runtime :: any, parent)
	end
	runtime.writeFile(path, contents)
end

local function checkById(results: { any }?, id: string): any
	for _, entry in results or {} do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

local function gateCtx(f: fixtures.Fixture, state: { [string]: any }): workflow.DeterministicContext
	local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any
	return {
		state = state,
		inputs = {},
		run = { id = "target-checks-test", root = f.root, dir = `{f.base}/runs/target-checks-test`, workflow = wf, pins = {} } :: any,
		node = { id = "commands", kind = "gate", role = "engineer" },
		tools = workflow.tools(function() end),
		handoffs = {},
	} :: any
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

return function(report: Report)
	-- 1. steps.setup and steps.checks: setup, env forwarding, cwd, paths filter, and failure tail.
	local base = scratch("target-checks")
	local repo = `{base}/repo`
	write(`{repo}/pass.luau`, 'print("ok")\n')
	write(`{repo}/fail.luau`, 'print("broken check on line 42")\nerror("check failed")\n')
	write(`{repo}/sub/marker.txt`, "sub\n")
	fixtures.git(repo, { "init", "-q", "-b", "main" })
	fixtures.git(repo, { "add", "." })
	fixtures.git(repo, { "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "feat: first commit" })

	local setupList: { schema.Command } = {
		{ cwd = ".", run = { "git", "config", "--local", "target.setup", "yes" } },
		{ cwd = ".", run = { runtime.executable, "run", "fail.luau" }, paths = { "docs/**" } },
		{ cwd = "sub", run = { "sh", "-c", 'test -f marker.txt && test "$CHECK_MARK" = forwarded' } },
	}
	local setupResults, setupFailed = steps.setup(runtime :: any, repo, setupList, {
		env = { CHECK_MARK = "forwarded" },
		changed = { "src/app.luau" },
	})
	local recorded = string.gsub(fixtures.git(repo, { "config", "--local", "--get", "target.setup" }).stdout, "%s+$", "")
	report(
		setupFailed == nil
			and #setupResults == 3
			and setupResults[1].status == "passed"
			and setupResults[2].status == "skipped"
			and setupResults[3].status == "passed"
			and recorded == "yes",
		"steps.setup runs setup steps in order, forwards env and relative cwd, and skips unmatched paths",
		`failed={tostring(setupFailed)}, statuses={setupResults[1].status},{setupResults[2].status},{setupResults[3].status}, recorded={recorded}`
	)

	local badSetup, badSetupFailed = steps.setup(runtime :: any, repo, {
		{ cwd = ".", run = { runtime.executable, "run", "fail.luau" } },
		{ cwd = ".", run = { runtime.executable, "run", "pass.luau" } },
	})
	report(
		badSetupFailed ~= nil
			and #badSetup == 1
			and badSetup[1].status == "failed"
			and string.find(badSetup[1].output or "", "broken check on line 42", 1, true) ~= nil,
		"steps.setup stops on the first failing step and captures its output tail",
		`failed={tostring(badSetupFailed)}, ran={#badSetup}`
	)

	local checkList: { schema.Check } = {
		{ id = "docs-check", cwd = ".", run = { runtime.executable, "run", "fail.luau" }, paths = { "docs/**" } },
		{ id = "env-check", cwd = "sub", run = { "sh", "-c", 'test -f marker.txt && test "$CHECK_MARK" = forwarded' }, paths = { "src/**" } },
		{ id = "broken-check", cwd = ".", run = { runtime.executable, "run", "fail.luau" } },
	}
	local checkResults = steps.checks(runtime :: any, repo, checkList, {
		env = { CHECK_MARK = "forwarded" },
		changed = { "src/app.luau" },
	})
	local docsRes = checkById(checkResults, "docs-check")
	local envRes = checkById(checkResults, "env-check")
	local brokenRes = checkById(checkResults, "broken-check")
	report(
		docsRes ~= nil and docsRes.status == "skipped"
			and envRes ~= nil and envRes.status == "passed"
			and brokenRes ~= nil and brokenRes.status == "failed"
			and string.find(brokenRes.output or "", "broken check on line 42", 1, true) ~= nil,
		"steps.checks skips unmatched paths, forwards env, and reports failing checks with output",
		`docs={docsRes and docsRes.status}, env={envRes and envRes.status}, broken={brokenRes and brokenRes.status}`
	)
	workspace.remove(runtime, base)

	-- 2. gates.commands with target checks: pass, env forwarding, paths skip, fail naming id, and empty Done when.
	local f = fixtures.new(nil, {
		setup = { { cwd = ".", run = { "sh", "-c", "printf ready > src/.setup-ok" } } },
		checks = {
			{ id = "check-env", cwd = ".", run = { "sh", "-c", 'test -n "$EXAMPLE_MARK"' } },
			{ id = "docs-only", cwd = ".", run = { "sh", "-c", "echo docs check failed; exit 1" }, paths = { "docs/**" } },
			{ id = "src-check", cwd = ".", run = { "sh", "-c", "test ! -f src/bad.txt" }, paths = { "src/**" } },
		},
	})
	runtime.writeFile(`{f.repo}/.gitignore`, "src/.setup-ok\n")
	fixtures.git(f.repo, { "add", ".gitignore" })
	fixtures.git(f.repo, { "commit", "-q", "-m", "chore: ignore setup marker" })
	local wtDir = `{f.base}/example-runs/commands-gate`
	local wt = workspace.addWorktree(runtime :: any, {
		checkout = f.repo,
		base = "main",
		dir = wtDir,
		branch = "jig/commands-gate",
		env = { EXAMPLE_MARK = "{worktree}/mark" },
	}) :: any
	local parsed = brief.parse(runtime.readFile(f.brief)) :: any
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, world\n")

	local passGate = gates.commands(gateCtx(f, { worktree = wt, brief = parsed }))
	local passDetails: any = passGate.details or {}
	local docsEntry = checkById(passDetails.checks, "docs-only")
	local envEntry = checkById(passDetails.checks, "check-env")
	local srcEntry = checkById(passDetails.checks, "src-check")
	report(
		passGate.ok
			and string.find(passGate.summary, "2 Done when command(s)", 1, true) ~= nil
			and string.find(passGate.summary, "2 of 3 target check(s) passed, 1 skipped", 1, true) ~= nil
			and envEntry ~= nil and envEntry.status == "passed"
			and srcEntry ~= nil and srcEntry.status == "passed"
			and docsEntry ~= nil and docsEntry.status == "skipped",
		"gates.commands runs target checks with target env, skips unmatched paths, counts Done when and checks apart, and lists each check in details",
		passGate.summary
	)

	-- Failing target check while Done when passes fails the commands gate and names the check id.
	runtime.writeFile(`{wt.dir}/src/bad.txt`, "breaks standing check\n")
	local failGate = gates.commands(gateCtx(f, { worktree = wt, brief = parsed }))
	runtime.removeFile(`{wt.dir}/src/bad.txt`)
	local failDetails: any = failGate.details or {}
	local failedSrc = checkById(failDetails.checks, "src-check")
	local failFeedback = table.concat(failGate.feedback or {}, "\n")
	report(
		not failGate.ok
			and string.find(failGate.summary, "2 Done when command(s) passed", 1, true) ~= nil
			and string.find(failGate.summary, "1 of 3 target check(s) failed (src-check), 1 skipped", 1, true) ~= nil
			and string.find(failFeedback, "target check src-check failed", 1, true) ~= nil
			and failedSrc ~= nil and failedSrc.status == "failed",
		"a failing target check fails the commands gate with its id named in summary, feedback, and details",
		failGate.summary
	)

	-- A brief naming no Done when still fails even when the target declares checks.
	local emptyBrief = table.clone(parsed)
	emptyBrief.commands = {}
	local noDone = gates.commands(gateCtx(f, { worktree = wt, brief = emptyBrief }))
	report(
		not noDone.ok and string.find(noDone.summary, "names no Done when command", 1, true) ~= nil,
		"a brief with no Done when command still fails; target checks never stand in for Done when",
		noDone.summary
	)

	-- 3. jig checks CLI: runs setup then checks in a worktree and refuses the target's own checkout.
	local ownRefused = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/jig.luau`, "checks", `{f.root}/targets/example.json`, "--checkout", f.repo },
		{ env = { JIG_PERSON = "" } }
	)
	report(
		not ownRefused.ok and string.find(ownRefused.stdout .. ownRefused.stderr, "own checkout", 1, true) ~= nil,
		"jig checks refuses to run in the target's own checkout",
		(string.gsub(ownRefused.stdout .. ownRefused.stderr, "%s+$", ""))
	)

	-- Write a clean target without the always-failing docs-only check to test jig checks passing and failing.
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, world\n")
	local cleanTarget = runtime.jsonDecode(runtime.readFile(`{f.root}/targets/example.json`)) :: any
	cleanTarget.checks = {
		{ id = "check-env", cwd = ".", run = { "sh", "-c", 'test -n "$EXAMPLE_MARK"' } },
		{ id = "check-setup", cwd = ".", run = { "sh", "-c", 'test "$(cat src/.setup-ok)" = ready' } },
	}
	runtime.writeFile(`{f.root}/targets/example.json`, runtime.jsonEncode(cleanTarget))
	local cliPass = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/jig.luau`, "checks", `{f.root}/targets/example.json`, "--checkout", wt.dir },
		{ env = { JIG_PERSON = "" } }
	)
	report(
		cliPass.ok
			and string.find(cliPass.stdout, "setup passed:", 1, true) ~= nil
			and string.find(cliPass.stdout, "check-setup passed:", 1, true) ~= nil
			and string.find(cliPass.stdout, "every check that ran passed", 1, true) ~= nil,
		"jig checks runs setup then checks in a worktree with the target's environment",
		(string.gsub(cliPass.stdout .. cliPass.stderr, "%s+$", ""))
	)

	cleanTarget.checks = {
		{ id = "must-fail", cwd = ".", run = { "sh", "-c", "echo broken; exit 1" } },
	}
	runtime.writeFile(`{f.root}/targets/example.json`, runtime.jsonEncode(cleanTarget))
	local cliFail = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/jig.luau`, "checks", `{f.root}/targets/example.json`, "--checkout", wt.dir },
		{ env = { JIG_PERSON = "" } }
	)
	report(
		not cliFail.ok and string.find(cliFail.stdout, "must-fail failed", 1, true) ~= nil,
		"jig checks fails when a check exits non-zero, naming its id",
		(string.gsub(cliFail.stdout .. cliFail.stderr, "%s+$", ""))
	)

	workspace.removeWorktree(runtime :: any, wt, true)
	workspace.remove(runtime, f.base)

	-- 4. Sprint fixture whose target declares a failing check reaches review with that failure.
	local sf = fixtures.new(nil, {
		checks = {
			{ id = "standing-lint", cwd = ".", run = { "sh", "-c", "echo standing lint error; exit 1" } },
		},
	})
	local sprintWf = `{sf.base}/sprint-checks.json`
	runtime.writeFile(
		sprintWf,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = { "comments", "plan", "condense", "clearance", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
			patch = {
				implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
				commit = { next = "review" },
			},
		})
	)
	local impl = shared.registry()
	local started = shared.start(sf, "interactive", sprintWf, impl)
	local driven = shared.drive(started.dir, "good", impl)
	local implementRecord = visit(driven, "implement")
	local commandsCheck = nil
	for _, check in (implementRecord and implementRecord.checks) or {} do
		if check.node == "commands" then
			commandsCheck = check
		end
	end
	report(
		driven.checkpoint.status == "awaiting"
			and driven.awaiting ~= nil
			and driven.awaiting.node == "review"
			and visit(driven, "commit") == nil
			and commandsCheck ~= nil
			and not commandsCheck.ok
			and string.find(commandsCheck.summary, "standing-lint", 1, true) ~= nil,
		"a sprint fixture whose target declares a failing check fails commands and reaches review with that failure",
		`status={driven.checkpoint.status}, awaiting={if driven.awaiting then driven.awaiting.node else "none"}, check={if commandsCheck then commandsCheck.summary else "missing"}`
	)
	local sprintTree = driven.checkpoint.state.worktree
	if sprintTree then
		workspace.removeWorktree(runtime :: any, sprintTree, true)
	end
	workspace.remove(runtime, sf.base)
end
