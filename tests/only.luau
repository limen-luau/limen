--!strict
-- Runs one test module from tests/ with the same report function and exit
-- code as tests/run.
--
--   lune run tests/only <name>

local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")

local raw = runtime.args[1]
local name = if raw then (string.gsub(raw, "%.luau$", "")) else ""
if #runtime.args ~= 1 or not string.match(name, "^[%w_%-]+$") then
	runtime.eprint("usage: lune run tests/only <name>")
	runtime.exit(2)
end

local failures = 0
local function report(ok: boolean, label: string, detail: string)
	if not ok then
		failures += 1
	end
	runtime.print(string.format("%s  %s\n      %s", if ok then "pass" else "FAIL", label, detail))
end

local load: (string) -> any = require :: any
local target = if runtime.isFile(`tests/{name}.luau`)
	then `./{name}`
	elseif runtime.isFile(`packs/{name}/test.luau`) then `../packs/{name}/test`
	else `./{name}`
local suite = load(target)
if typeof(suite) ~= "function" then
	runtime.eprint(`{target}.luau does not return a test function`)
	runtime.exit(2)
end
suite(report)
shared.cleanup()

if failures > 0 then
	runtime.print(`{failures} check(s) failed`)
	runtime.exit(1)
end
runtime.print("all checks passed")
runtime.exit(0)
