--!strict
-- Runs the releases-real-loop witness on its own, outside the suite, and
-- exits nonzero when it reports a failure.
--
--   lune run tests/releases-real-loop-check.luau

local runtime = require("@runtime")
local witness = require("./releases-real-loop-witness")

local failed = false
witness(function(ok: boolean, label: string, detail: string)
	print(`{if ok then "PASS" else "FAIL"} {label}: {detail}`)
	if not ok then
		failed = true
	end
end)
if failed then
	runtime.exit(1)
end
