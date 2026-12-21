--!strict
-- Runs one test module from tests/ with the same report function and exit
-- code as tests/run.
--
--   lune run tests/only <name>

local runner = require("./runner")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")

local raw = runtime.args[1]
local name = if raw then (string.gsub(raw, "%.luau$", "")) else ""
if #runtime.args ~= 1 or not string.match(name, "^[%w_%-]+$") then
	runtime.eprint("usage: lune run tests/only <name>")
	runtime.exit(2)
end

local load: (string) -> any = require :: any
local target = if runtime.isFile(`tests/{name}.luau`)
	then `./{name}`
	elseif runtime.isFile(`packs/{name}/test.luau`) then `../packs/{name}/test`
	else `./{name}`
local suite = runner.new({ initialModule = name })
local loadedOk, fn = pcall(load, target)
if not loadedOk then
	suite.report(false, `{name} raised: {runner.firstLine(fn)}`, `uncaught error loading {target}.luau`)
	pcall(shared.cleanup)
	for _, entry in suite.failedChecks() do
		runtime.print(`  failed: {entry}`)
	end
	runtime.print(`{suite.failures()} check(s) failed`)
	runtime.exit(1)
end
if typeof(fn) ~= "function" then
	runtime.eprint(`{target}.luau does not return a test function`)
	runtime.exit(2)
end
suite.run(name, fn)
pcall(shared.cleanup)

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
