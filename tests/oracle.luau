--!strict
-- Standalone tests for src/oracle:
--
--   * oracle.clone checks out a pinned commit in a fresh directory and refuses
--     to overwrite an existing directory;
--   * oracle.run runs setup and gates in order, passes when all exit 0, and
--     stops at the first failing gate, marking later gates "not run";
--   * setupDone skips setup steps;
--   * paths filters skip steps whose globs do not match changed files;
--   * env is forwarded to setup and gate commands;
--   * a failing setup step stops all gates.
--
-- Run standalone: lune run tests/oracle

local oracle = require("@oracle")
local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

local failures = 0
local function report(ok: boolean, label: string, detail: string)
	if not ok then
		failures += 1
	end
	runtime.print(string.format("%s  %s\n      %s", if ok then "pass" else "FAIL", label, detail))
end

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

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function gateStatus(outcome: oracle.Outcome, id: string): string
	for _, g in outcome.gates do
		if g.id == id then
			return g.status
		end
	end
	return "missing"
end

local base = scratch("oracle")
local repo = `{base}/repo`

write(`{repo}/pass.luau`, 'print("ok")\n')
write(`{repo}/fail.luau`, 'print("broken check on line 42")\nerror("gate failed")\n')
write(`{repo}/src/app.luau`, "return 1\n")
git(repo, { "init", "-q", "-b", "main" })
git(repo, { "add", "." })
git(repo, { "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "feat: first commit" })
local firstCommit = string.gsub(git(repo, { "rev-parse", "HEAD" }).stdout, "%s+$", "")

write(`{repo}/src/app.luau`, "return 2\n")
git(repo, { "add", "." })
git(repo, { "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "feat: second commit" })

-- 1. oracle.clone checks out the pinned commit and refuses an existing directory.
local cloneDir = `{base}/clone`
local cloned, cloneErr = oracle.clone(runtime :: any, repo, firstCommit, cloneDir)
local appAtClone = if cloned then runtime.readFile(`{cloneDir}/src/app.luau`) else ""
report(cloned and appAtClone == "return 1\n", "oracle.clone checks out the pinned commit", cloneErr or appAtClone)
local again, againErr = oracle.clone(runtime :: any, repo, firstCommit, cloneDir)
report(not again and string.find(againErr or "", "already exists", 1, true) ~= nil, "oracle.clone refuses an existing directory", tostring(againErr))

-- 2. oracle.run passes setup and gates and forwards env.
local passing: schema.Oracles = {
	setup = { { cwd = ".", run = { "git", "config", "--local", "oracle.setup", "yes" } } },
	gates = {
		{ id = "pass", cwd = ".", run = { runtime.executable, "run", "pass.luau" } },
		{ id = "env", cwd = ".", run = { "git", "var", "GIT_AUTHOR_IDENT" } },
	},
}
local passOut = oracle.run(runtime :: any, cloneDir, passing, false, { env = { GIT_AUTHOR_NAME = "OracleTag", GIT_AUTHOR_EMAIL = "oracle@example.invalid" } })
local setupRecorded = string.gsub(git(cloneDir, { "config", "--local", "--get", "oracle.setup" }).stdout, "%s+$", "")
report(
	passOut.ok
		and #passOut.setup == 1
		and passOut.setup[1].status == "passed"
		and gateStatus(passOut, "pass") == "passed"
		and gateStatus(passOut, "env") == "passed"
		and setupRecorded == "yes",
	"oracle.run passes setup and gates and forwards env",
	`ok={tostring(passOut.ok)}, setup={passOut.setup[1].status}, recorded={setupRecorded}`
)

-- 3. setupDone skips setup.
git(cloneDir, { "config", "--local", "--unset", "oracle.setup" })
local skipSetupOut = oracle.run(runtime :: any, cloneDir, passing, true, { env = { GIT_AUTHOR_NAME = "OracleTag", GIT_AUTHOR_EMAIL = "oracle@example.invalid" } })
local setupAfterSkip = git(cloneDir, { "config", "--local", "--get", "oracle.setup" })
report(
	skipSetupOut.ok and #skipSetupOut.setup == 0 and not setupAfterSkip.ok,
	"oracle.run with setupDone = true skips setup",
	`setup count={#skipSetupOut.setup}`
)

-- 4. Failing gate stops later gates and captures tail output.
local failing: schema.Oracles = {
	gates = {
		{ id = "first", cwd = ".", run = { runtime.executable, "run", "fail.luau" } },
		{ id = "second", cwd = ".", run = { runtime.executable, "run", "pass.luau" } },
	},
}
local failOut = oracle.run(runtime :: any, cloneDir, failing, true)
report(
	not failOut.ok
		and failOut.failed == "first"
		and gateStatus(failOut, "first") == "failed"
		and gateStatus(failOut, "second") == "not run"
		and string.find(failOut.gates[1].output or "", "broken check on line 42", 1, true) ~= nil,
	"a failing gate stops subsequent gates and captures output",
	`failed={tostring(failOut.failed)}, second={gateStatus(failOut, "second")}`
)

-- 5. Path filters skip steps that do not match changed files.
local filtered: schema.Oracles = {
	setup = { { cwd = ".", run = { runtime.executable, "run", "fail.luau" }, paths = { "docs/**" } } },
	gates = {
		{ id = "docs-gate", cwd = ".", run = { runtime.executable, "run", "fail.luau" }, paths = { "docs/**" } },
		{ id = "src-gate", cwd = ".", run = { runtime.executable, "run", "pass.luau" }, paths = { "src/**" } },
	},
}
local filteredOut = oracle.run(runtime :: any, cloneDir, filtered, false, { changed = { "src/app.luau" } })
report(
	filteredOut.ok
		and filteredOut.setup[1].status == "skipped"
		and gateStatus(filteredOut, "docs-gate") == "skipped"
		and gateStatus(filteredOut, "src-gate") == "passed",
	"paths filters skip unmatched setup steps and gates and run matched ones",
	`setup={filteredOut.setup[1].status}, docs={gateStatus(filteredOut, "docs-gate")}, src={gateStatus(filteredOut, "src-gate")}`
)

-- 6. Failing setup prevents all gates from running.
local badSetup: schema.Oracles = {
	setup = { { cwd = ".", run = { runtime.executable, "run", "fail.luau" } } },
	gates = { { id = "pass", cwd = ".", run = { runtime.executable, "run", "pass.luau" } } },
}
local badSetupOut = oracle.run(runtime :: any, cloneDir, badSetup, false)
report(
	not badSetupOut.ok
		and badSetupOut.setup[1].status == "failed"
		and gateStatus(badSetupOut, "pass") == "not run",
	"a failing setup step marks all gates not run",
	`failed={tostring(badSetupOut.failed)}, gate={gateStatus(badSetupOut, "pass")}`
)

workspace.remove(runtime, base)
runtime.exit(if failures > 0 then 1 else 0)
