--!strict
-- Runs the whole suite under Lute and exits with its result.
--
--   lune run scripts/lute-suite
--
-- Lute's output is captured through a pipe here, never written straight to a
-- file: on a file, its print never returns. The suite passes only when Lute
-- exits 0 and prints "all checks passed", so a crash part way through fails.

local runtime = require("@runtime")

local result = runtime.run("lute", { "run", "tests/run" })
local output = result.stdout .. result.stderr
local passed, failed = 0, 0
for line in string.gmatch(output, "[^\r\n]+") do
	if string.match(line, "^pass  ") then
		passed += 1
	elseif string.match(line, "^FAIL  ") then
		failed += 1
		runtime.print(line)
	end
end
local finished = string.find(output, "\nall checks passed", 1, true) ~= nil
if not result.ok or failed > 0 or not finished then
	runtime.print(`lute suite failed: exit {result.code}, {passed} passed, {failed} failed{if finished then "" else ", never finished"}`)
	runtime.print((string.sub(output, -1500)))
	runtime.exit(1)
end
runtime.print(`lute suite: {passed} passed, all checks passed`)
