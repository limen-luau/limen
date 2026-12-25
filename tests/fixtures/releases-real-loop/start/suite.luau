--!strict
-- Stand-in for a real project's test suite until it migrates: reads its
-- verdict from a sibling "suite-result" file so a release process can be
-- exercised against a passing suite and a failing one without a real one.
--
--   lune run suite.luau

local fs = require("@lune/fs")
local process = require("@lune/process")

local CONTROL = "suite-result"

if not fs.isFile(CONTROL) then
	print(`fail: {CONTROL} does not exist (expected "pass" or "fail")`)
	process.exit(1)
end

local verdict = (string.gsub(fs.readFile(CONTROL), "%s+$", ""))
if verdict == "pass" then
	print("pass")
	process.exit(0)
elseif verdict == "fail" then
	print("fail: the suite was told to fail")
	process.exit(1)
end

print(`fail: {CONTROL} must say "pass" or "fail", got "{verdict}"`)
process.exit(1)
