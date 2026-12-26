--!strict
-- Runs the whole suite under Lute from Lune and exits with its result.
--
--   lune run scripts/lute-suite           serial: one `lute run tests/run`
--   lune run scripts/lute-suite --jobs 4  sharded: `lute run tests/only <name>`
--
-- Lute's output is always captured through a pipe, never redirected to a file:
-- on a file, its print never returns. The run passes only when every child
-- exits 0, records zero failures, and prints its final line.

local modules = require("../tests/modules")
local runtime = require("@runtime")
local shard = require("../tests/shard")

local jobsArg, jobsErr = shard.parseJobs(runtime.args)
if jobsErr then
	runtime.eprint(jobsErr)
	runtime.exit(2)
end
local jobs = jobsArg or 1
local started = runtime.clock()

local subset = runtime.env("LIMEN_TEST_MODULES")
local moduleList: { string }
if subset and subset ~= "" then
	moduleList = {}
	for part in string.gmatch(subset, "[^,]+") do
		local trimmed = string.gsub(part, "^%s*(.-)%s*$", "%1")
		if trimmed ~= "" then
			table.insert(moduleList, trimmed)
		end
	end
else
	moduleList = modules.list()
end

if jobs > 1 then
	local result = shard.run({
		modules = moduleList,
		jobs = jobs,
		timingsFile = "scratch/test-timings-lute.json",
		writeTimings = subset == nil or subset == "",
		maxSeconds = 1800,
		quietPasses = true,
		commandFor = function(name: string): shard.CommandSpec
			return {
				program = "lute",
				args = { "run", "tests/only", name },
			}
		end,
	})
	local elapsed = runtime.clock() - started
	if not result.ok then
		for _, entry in result.failedChecks do
			runtime.print(`  failed: {entry}`)
		end
		runtime.print(`lute suite failed: {result.passed} passed, {result.failures} failed ({string.format("%.2fs", elapsed)})`)
		runtime.exit(1)
	end
	runtime.print(`lute suite: {result.passed} passed, all checks passed ({string.format("%.2fs", elapsed)})`)
	runtime.exit(0)
end

local result = runtime.run("lute", { "run", "tests/run" })
local elapsed = runtime.clock() - started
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
	runtime.print(`lute suite failed: exit {result.code}, {passed} passed, {failed} failed{if finished then "" else ", never finished"} ({string.format("%.2fs", elapsed)})`)
	runtime.print((string.sub(output, -1500)))
	runtime.exit(1)
end
runtime.print(`lute suite: {passed} passed, all checks passed ({string.format("%.2fs", elapsed)})`)
