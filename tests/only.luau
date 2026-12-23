--!strict
-- Runs one test module from tests/ or packs/<name>/test.luau with its own
-- isolated temporary home, home-redirect assertion, leaked-worktree guard,
-- and the same report format and exit code as tests/run.
--
--   lune run tests/only <name>

local modules = require("./modules")
local runner = require("./runner")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workspace = require("@workspace")

local raw = runtime.args[1]
local name = if raw then (string.gsub(raw, "%.luau$", "")) else ""
if #runtime.args ~= 1 or not string.match(name, "^[%w_%-:]+$") then
	runtime.eprint("usage: lune run tests/only <name>")
	runtime.exit(2)
end

local safeName = string.gsub(name, "[^%w_%-]", "-")
local tempHome = workspace.normalize(`{runtime.tempDir()}/limen-tests-home-{runner.uniqueId(safeName)}`)
workspace.makeDirs(runtime :: any, tempHome)
runner.redirectHome(tempHome)

local suite = runner.new({ initialModule = name })
local homeOk, homeDetail = runner.assertHomeRedirected(tempHome)
if not homeOk then
	suite.report(false, "test home redirected to temporary folder", homeDetail)
	pcall(workspace.remove, runtime, tempHome)
	for _, entry in suite.failedChecks() do
		runtime.print(`  failed: {entry}`)
	end
	runtime.print(`{suite.failures()} check(s) failed`)
	runtime.exit(1)
end

local loadedOk, fn, loadErr = modules.load(name)
if not loadedOk or fn == nil then
	suite.report(false, `{name} raised: {loadErr or "failed to load"}`, `uncaught error loading {modules.resolve(name)}.luau`)
	pcall(shared.cleanup)
	pcall(workspace.remove, runtime, tempHome)
	for _, entry in suite.failedChecks() do
		runtime.print(`  failed: {entry}`)
	end
	runtime.print(`{suite.failures()} check(s) failed`)
	runtime.exit(1)
end

suite.run(name, fn :: runner.ModuleFn)
pcall(shared.cleanup)

local leaked = runner.leakedWorktrees(tempHome)
if #leaked > 0 then
	suite.report(
		false,
		"no test suite wrote worktrees under the temporary home's .limen/worktrees",
		`leaked: {table.concat(leaked, ", ")}`
	)
end
pcall(workspace.remove, runtime, tempHome)

local failures = suite.failures()
if failures > 0 then
	for _, entry in suite.failedChecks() do
		runtime.print(`  failed: {entry}`)
	end
	runtime.print(`{failures} check(s) failed`)
	runtime.exit(1)
end
runtime.print("all checks passed")
runtime.exit(0)
