--!strict
-- Target setup steps and standing checks:
--
--   * steps.setup runs setup commands in order, forwards env, skips steps
--     whose paths miss changed files, and stops on the first failure;
--   * steps.checks runs target checks with relative cwd and env forwarding,
--     skips unmatched paths, and captures tail output on failure;
--   * gates.commands runs a target's checks after Done when in the worktree
--     with the target's environment, counts them apart in the summary,
--     lists each check in details, fails naming a failing check's id, skips
--     checks whose paths the attempt did not touch, and still fails when the
--     brief names no Done when command;
--   * limen checks runs setup then checks in a worktree and refuses the
--     target's own checkout;
--   * a sprint fixture whose target declares a failing check reaches review
--     with that failure.
--
-- Run from tests/run or tests/only target-checks.

local brief = require("@brief")
local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local runner = require("./runner")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local steps = require("@workspace/steps")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function scratch(name: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{name}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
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

local function gateCtx(f: fixtures.Fixture, state: { [string]: any }, role: string?): workflow.DeterministicContext
	local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any
	local runId = runner.uniqueId("target-checks")
	local nodeRole: string? = if role == "" then nil else (role or "engineer")
	return {
		state = state,
		inputs = {},
		run = { id = runId, root = f.root, dir = `{f.base}/runs/{runId}`, workflow = wf, pins = {} } :: any,
		node = { id = "commands", kind = "gate", role = nodeRole },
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
		{ cwd = ".", run = { runtime.executable, "run", "fail.luau" }, roles = { "technical-writer" } },
		{ cwd = "sub", run = { "sh", "-c", 'test -f marker.txt && test "$CHECK_MARK" = forwarded' } },
	}
	local setupResults, setupFailed = steps.setup(runtime :: any, repo, setupList, {
		env = { CHECK_MARK = "forwarded" },
		role = "engineer",
	})
	local recorded = string.gsub(fixtures.git(repo, { "config", "--local", "--get", "target.setup" }).stdout, "%s+$", "")
	report(
		setupFailed == nil
			and #setupResults == 3
			and setupResults[1].status == "passed"
			and setupResults[2].status == "skipped"
			and setupResults[3].status == "passed"
			and recorded == "yes",
		"steps.setup runs setup steps in order, forwards env and relative cwd, and skips steps excluded by roles",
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
		branch = "limen/commands-gate",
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

	-- 3. limen checks CLI: runs setup then checks in a worktree and refuses the target's own checkout.
	local ownRefused = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/limen.luau`, "checks", `{f.root}/targets/example.json`, "--checkout", f.repo },
		{ env = { LIMEN_PERSON = "" } }
	)
	report(
		not ownRefused.ok and string.find(ownRefused.stdout .. ownRefused.stderr, "own checkout", 1, true) ~= nil,
		"limen checks refuses to run in the target's own checkout",
		(string.gsub(ownRefused.stdout .. ownRefused.stderr, "%s+$", ""))
	)

	-- Write a clean target without the always-failing docs-only check to test limen checks passing and failing.
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, world\n")
	local cleanTarget = runtime.jsonDecode(runtime.readFile(`{f.root}/targets/example.json`)) :: any
	cleanTarget.checks = {
		{ id = "check-env", cwd = ".", run = { "sh", "-c", 'test -n "$EXAMPLE_MARK"' } },
		{ id = "check-setup", cwd = ".", run = { "sh", "-c", 'test "$(cat src/.setup-ok)" = ready' } },
	}
	runtime.writeFile(`{f.root}/targets/example.json`, runtime.jsonEncode(cleanTarget))
	local cliPass = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/limen.luau`, "checks", `{f.root}/targets/example.json`, "--checkout", wt.dir },
		{ env = { LIMEN_PERSON = "" } }
	)
	report(
		cliPass.ok
			and string.find(cliPass.stdout, "setup passed:", 1, true) ~= nil
			and string.find(cliPass.stdout, "check-setup passed:", 1, true) ~= nil
			and string.find(cliPass.stdout, "every check that ran passed", 1, true) ~= nil,
		"limen checks runs setup then checks in a worktree with the target's environment",
		(string.gsub(cliPass.stdout .. cliPass.stderr, "%s+$", ""))
	)

	cleanTarget.checks = {
		{ id = "must-fail", cwd = ".", run = { "sh", "-c", "echo broken; exit 1" } },
	}
	runtime.writeFile(`{f.root}/targets/example.json`, runtime.jsonEncode(cleanTarget))
	local cliFail = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/limen.luau`, "checks", `{f.root}/targets/example.json`, "--checkout", wt.dir },
		{ env = { LIMEN_PERSON = "" } }
	)
	report(
		not cliFail.ok and string.find(cliFail.stdout, "must-fail failed", 1, true) ~= nil,
		"limen checks fails when a check exits non-zero, naming its id",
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
			remove = { "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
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

	-- 5. Concurrent target checks: non-concurrent runs first, concurrent checks
	--    overlap in time with separate logs and are reported by id, and a
	--    failing concurrent check fails the gate naming its id.
	do
		local barrierScript = [[
my_flag="$1"
peer_flag="$2"
if [ ! -f serial-done.flag ]; then
	echo "serial check had not finished" >&2
	exit 1
fi
printf started > "$my_flag"
if [ "$peer_flag" != "none" ]; then
	i=0
	while [ ! -f "$peer_flag" ] && [ "$i" -lt 80 ]; do
		sleep 0.05
		i=$((i + 1))
	done
	if [ ! -f "$peer_flag" ]; then
		echo "peer did not overlap: $peer_flag" >&2
		exit 1
	fi
fi
echo "overlap ok: $my_flag"
]]
		local peerA = if runtime.lacks.spawn then "none" else "b.started"
		local peerB = if runtime.lacks.spawn then "none" else "a.started"
		local cf = fixtures.new(nil, {
			checks = {
				{ id = "serial-first", cwd = ".", run = { "sh", "-c", "printf done > serial-done.flag && echo serial ok" } },
				{ id = "conc-a", cwd = ".", run = { "sh", "barrier.sh", "a.started", peerA }, concurrent = true },
				{ id = "conc-b", cwd = ".", run = { "sh", "barrier.sh", "b.started", peerB }, concurrent = true },
			},
		})
		runtime.writeFile(`{cf.repo}/barrier.sh`, barrierScript)
		runtime.writeFile(`{cf.repo}/.gitignore`, "serial-done.flag\na.started\nb.started\n")
		fixtures.git(cf.repo, { "add", "barrier.sh", ".gitignore" })
		fixtures.git(cf.repo, { "commit", "-q", "-m", "chore: add concurrent check barrier" })
		local cwt = workspace.addWorktree(runtime :: any, {
			checkout = cf.repo,
			base = "main",
			dir = `{cf.base}/example-runs/concurrent-gate`,
			branch = "limen/concurrent-gate",
			env = { EXAMPLE_MARK = "{worktree}/mark" },
		}) :: any
		runtime.writeFile(`{cwt.dir}/src/hello.txt`, "hello, world\n")
		local cBrief = brief.parse(runtime.readFile(cf.brief)) :: any

		local ctx = gateCtx(cf, { worktree = cwt, brief = cBrief })
		local res = gates.commands(ctx)
		local details: any = res.details or {}
		local sEntry = checkById(details.checks, "serial-first")
		local aEntry = checkById(details.checks, "conc-a")
		local bEntry = checkById(details.checks, "conc-b")
		local logsDistinct = aEntry ~= nil
			and bEntry ~= nil
			and typeof(aEntry.log) == "string"
			and typeof(bEntry.log) == "string"
			and aEntry.log ~= bEntry.log
			and runtime.isFile(`{ctx.run.dir}/{aEntry.log}`)
			and runtime.isFile(`{ctx.run.dir}/{bEntry.log}`)
		report(
			res.ok
				and sEntry ~= nil and sEntry.status == "passed"
				and aEntry ~= nil and aEntry.status == "passed"
				and bEntry ~= nil and bEntry.status == "passed"
				and logsDistinct,
			"non-concurrent checks finish first, concurrent checks overlap in time with distinct logs, and each is reported by id",
			`ok={tostring(res.ok)}; summary={res.summary}; logs={tostring(aEntry and aEntry.log)},{tostring(bEntry and bEntry.log)}`
		)

		-- A failing concurrent check fails the gate naming its id while siblings still report.
		local targetFile = `{cf.root}/targets/example.json`
		local tData = runtime.jsonDecode(runtime.readFile(targetFile)) :: any
		tData.checks = {
			{ id = "conc-ok", cwd = ".", run = { "sh", "-c", "echo sibling ok" }, concurrent = true },
			{ id = "conc-broken", cwd = ".", run = { "sh", "-c", "echo concurrent failure; exit 1" }, concurrent = true },
		}
		runtime.writeFile(targetFile, runtime.jsonEncode(tData))
		local failCtx = gateCtx(cf, { worktree = cwt, brief = cBrief })
		local failRes = gates.commands(failCtx)
		local fDetails: any = failRes.details or {}
		local okSib = checkById(fDetails.checks, "conc-ok")
		local badSib = checkById(fDetails.checks, "conc-broken")
		local fBack = table.concat(failRes.feedback or {}, "\n")
		report(
			not failRes.ok
				and okSib ~= nil and okSib.status == "passed"
				and badSib ~= nil and badSib.status == "failed"
				and string.find(failRes.summary, "conc-broken", 1, true) ~= nil
				and string.find(fBack, "target check conc-broken failed", 1, true) ~= nil,
			"a failing concurrent check fails the gate naming its id while passing siblings still report",
			failRes.summary
		)

		workspace.removeWorktree(runtime :: any, cwt, true)
		workspace.remove(runtime, cf.base)
	end

	-- 6. No command twice: a Done when command matching a target check on
	--    program, arguments, and folder runs once and is reported under both;
	--    differing folder, arguments, or program runs both.
	do
		local tickScript = [[
printf x >> "$1"
if [ "$2" = "fail" ]; then
	echo "tick failed: $1"
	exit 1
fi
echo "tick ok: $1"
]]
		local df = fixtures.new(nil, {
			checks = {
				{ id = "same-pass", cwd = ".", run = { "sh", "tick.sh", "same-pass.cnt" } },
				{ id = "diff-cwd", cwd = "sub", run = { "sh", "tick.sh", "diff-cwd.cnt" } },
				{ id = "diff-arg", cwd = ".", run = { "sh", "tick.sh", "diff-arg.cnt", "b" } },
				{ id = "diff-prog", cwd = ".", run = { "env", "sh", "tick.sh", "diff-prog.cnt" } },
			},
		})
		runtime.writeFile(`{df.repo}/tick.sh`, tickScript)
		workspace.makeDirs(runtime :: any, `{df.repo}/sub`)
		runtime.writeFile(`{df.repo}/sub/tick.sh`, tickScript)
		runtime.writeFile(`{df.repo}/.gitignore`, "*.cnt\nsub/*.cnt\n")
		fixtures.git(df.repo, { "add", "tick.sh", "sub/tick.sh", ".gitignore" })
		fixtures.git(df.repo, { "commit", "-q", "-m", "chore: add deduplication counter script" })
		local dwt = workspace.addWorktree(runtime :: any, {
			checkout = df.repo,
			base = "main",
			dir = `{df.base}/example-runs/dedup-gate`,
			branch = "limen/dedup-gate",
			env = { EXAMPLE_MARK = "{worktree}/mark" },
		}) :: any
		runtime.writeFile(`{dwt.dir}/src/hello.txt`, "hello, world\n")

		local dBrief = {
			target = "example",
			commands = {
				"sh tick.sh same-pass.cnt",
				"sh tick.sh diff-cwd.cnt",
				"sh tick.sh diff-arg.cnt a",
				"sh tick.sh diff-prog.cnt",
			},
		}
		-- Pass role = "" so Done when runs in the worktree (same folder as target checks).
		local dCtx = gateCtx(df, { worktree = dwt, brief = dBrief }, "")
		local dRes = gates.commands(dCtx)
		local dDetails: any = dRes.details or {}
		local sameCheck = checkById(dDetails.checks, "same-pass")
		local diffCwdCheck = checkById(dDetails.checks, "diff-cwd")
		local diffArgCheck = checkById(dDetails.checks, "diff-arg")
		local diffProgCheck = checkById(dDetails.checks, "diff-prog")
		local sameCount = if runtime.isFile(`{dwt.dir}/same-pass.cnt`) then #runtime.readFile(`{dwt.dir}/same-pass.cnt`) else 0
		local rootCwdCount = if runtime.isFile(`{dwt.dir}/diff-cwd.cnt`) then #runtime.readFile(`{dwt.dir}/diff-cwd.cnt`) else 0
		local subCwdCount = if runtime.isFile(`{dwt.dir}/sub/diff-cwd.cnt`) then #runtime.readFile(`{dwt.dir}/sub/diff-cwd.cnt`) else 0
		local diffArgCount = if runtime.isFile(`{dwt.dir}/diff-arg.cnt`) then #runtime.readFile(`{dwt.dir}/diff-arg.cnt`) else 0
		local diffProgCount = if runtime.isFile(`{dwt.dir}/diff-prog.cnt`) then #runtime.readFile(`{dwt.dir}/diff-prog.cnt`) else 0
		local doneOk = dDetails.commands[1] ~= nil and dDetails.commands[1].ok == true
		report(
			dRes.ok
				and sameCount == 1
				and sameCheck ~= nil and sameCheck.status == "passed"
				and doneOk
				and sameCheck.log == dDetails.commands[1].log
				and rootCwdCount == 1 and subCwdCount == 1
				and diffCwdCheck ~= nil and diffCwdCheck.status == "passed"
				and diffArgCount == 2
				and diffArgCheck ~= nil and diffArgCheck.status == "passed"
				and diffProgCount == 2
				and diffProgCheck ~= nil and diffProgCheck.status == "passed",
			"Done when command equal to a target check runs once and is reported under both, while different folder, arguments, or program run both",
			`same={sameCount}; rootCwd={rootCwdCount}; subCwd={subCwdCount}; diffArg={diffArgCount}; diffProg={diffProgCount}`
		)

		-- A failing matching command also runs once and fails both Done when and the target check.
		local targetFile = `{df.root}/targets/example.json`
		local tData = runtime.jsonDecode(runtime.readFile(targetFile)) :: any
		tData.checks = {
			{ id = "same-fail", cwd = ".", run = { "sh", "tick.sh", "same-fail.cnt", "fail" } },
		}
		runtime.writeFile(targetFile, runtime.jsonEncode(tData))
		local failBrief = {
			target = "example",
			commands = { "sh tick.sh same-fail.cnt fail" },
		}
		local fCtx = gateCtx(df, { worktree = dwt, brief = failBrief }, "")
		local fRes = gates.commands(fCtx)
		local fDetails: any = fRes.details or {}
		local sameFailCheck = checkById(fDetails.checks, "same-fail")
		local failCount = if runtime.isFile(`{dwt.dir}/same-fail.cnt`) then #runtime.readFile(`{dwt.dir}/same-fail.cnt`) else 0
		local doneFailed = fDetails.commands[1] ~= nil and fDetails.commands[1].ok == false
		report(
			not fRes.ok
				and failCount == 1
				and doneFailed
				and sameFailCheck ~= nil and sameFailCheck.status == "failed"
				and sameFailCheck.log == fDetails.commands[1].log,
			"a failing Done when command equal to a target check runs once and reports failure under both",
			`failCount={failCount}; summary={fRes.summary}`
		)

		workspace.removeWorktree(runtime :: any, dwt, true)
		workspace.remove(runtime, df.base)
	end
end
