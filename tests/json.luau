--!strict
-- JSON encoding is the same bytes on Lune and on Lute: each case is checked
-- against its expected text here, and then encoded by the other runtime.
-- Run from tests/run.

local runtime = require("@runtime")
local cases = require("./json-cases")

type Report = (ok: boolean, label: string, detail: string) -> ()

return function(report: Report)
	for _, case in cases do
		local ok, encoded = pcall(runtime.jsonEncode, case.value())
		report(ok and encoded == case.expected, `{runtime.name} encodes {case.label} as {case.expected}`, tostring(encoded))
	end

	local ok, problem = pcall(runtime.jsonEncode, { text = "\255" })
	report(not ok and string.find(tostring(problem), "value.text", 1, true) ~= nil, "text that is not UTF-8 is refused, naming where", tostring(problem))

	-- The other runtime, run as a child, prints the same cases.
	local other, program, script = "lute", "lute", "tests/encode.luau"
	if runtime.name == "lute" then
		other, program, script = "lune", "lune", "tests/encode"
	end
	local result = runtime.run(program, { "run", script })
	local lines = {}
	for line in string.gmatch(result.stdout, "[^\r\n]+") do
		table.insert(lines, line)
	end
	local mismatches = {}
	for index, case in cases do
		if lines[index] ~= case.expected then
			table.insert(mismatches, `{case.label}: {lines[index] or "nothing"}`)
		end
	end
	report(
		result.ok and #lines == #cases and #mismatches == 0,
		`{other} encodes every case to the same bytes as {runtime.name}`,
		if result.ok then (if #mismatches == 0 then `{#lines} cases identical` else table.concat(mismatches, "; ")) else result.stderr
	)
end
