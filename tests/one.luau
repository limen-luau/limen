--!strict
-- Runs one suite module by name, outside the full suite, and exits nonzero
-- when it reports a failure or reports nothing at all.
--
--   lune run tests/one.luau <module>

local runtime = require("@runtime")

local name = runtime.args[1]
if type(name) ~= "string" or name == "" or string.find(name, "[/\\]") then
	runtime.print("usage: lune run tests/one.luau <module>")
	runtime.exit(2)
end

local fn = (require :: any)(`./{name}`)
if type(fn) ~= "function" then
	runtime.print(`{name} is not a suite module (it returned {typeof(fn)}, not a function)`)
	runtime.exit(2)
end

local passed, failed = 0, 0
local ok, err = pcall(fn, function(pass: boolean, label: string, detail: string)
	if pass then
		passed += 1
		runtime.print(`pass  {label}`)
	else
		failed += 1
		runtime.print(`FAIL  {label} -- {detail}`)
	end
end)
if not ok then
	failed += 1
	runtime.print(`FAIL  {name} raised: {tostring(err)}`)
end
runtime.print(`{name}: {passed} passed, {failed} failed`)
if failed > 0 or passed == 0 then
	runtime.exit(1)
end
runtime.exit(0)
