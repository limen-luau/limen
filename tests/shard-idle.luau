--!strict
-- The sharded test runner's timeout measures silence, not total time: a
-- module that keeps printing is alive however long it runs, one that goes
-- quiet for the timeout is stopped, and a separate total limit still stops
-- one that never ends. A loaded machine slows modules down without making
-- them fail.
--
-- Run from tests/run or tests/only shard-idle.

local runtime = require("@runtime")
local shard = require("./shard")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local FIXTURE = [[
local runtime = require("@runtime")

local mode = runtime.args[1]

if mode == "steady" then
	for i = 1, 8 do
		runtime.print("pass  steady line " .. tostring(i))
		runtime.sleep(0.3)
	end
	runtime.print("all checks passed")
	runtime.exit(0)
elseif mode == "quiet" then
	runtime.print("pass  said one thing")
	runtime.sleep(3)
	runtime.print("all checks passed")
	runtime.exit(0)
end
runtime.eprint("unknown fixture mode: " .. tostring(mode))
runtime.exit(2)
]]

local function has(list: { string }, needle: string): boolean
	for _, item in list do
		if string.find(item, needle, 1, true) then
			return true
		end
	end
	return false
end

return function(report: Report)
	if runtime.lacks.spawn then
		runtime.print(`skip  idle timeout tests: {runtime.name} cannot spawn child processes; sharding runs on Lune`)
		return
	end
	local base = scratch("shard-idle")
	runtime.writeFile(`{base}/.luaurc`, runtime.jsonEncode({ aliases = { runtime = `{ROOT}/src/runtime` } }) .. "\n")
	local fixture = `{base}/fixture.luau`
	runtime.writeFile(fixture, FIXTURE)
	local function spec(name: string): shard.CommandSpec
		return { program = runtime.executable, args = { "run", fixture, name } }
	end

	-- About 2.4 s of steady output, never silent for 0.8 s.
	do
		local started = runtime.now()
		local res = shard.run({ modules = { "steady" }, jobs = 1, timeout = 0.8, commandFor = spec, onOutput = function() end })
		local took = runtime.now() - started
		report(
			res.ok and res.passed == 8 and res.failures == 0 and took >= 2,
			"a module that keeps printing passes even when it runs well past the timeout",
			`ok={tostring(res.ok)}; passed={res.passed}; failures={res.failures}; took={string.format("%.1f", took)}s; failed={table.concat(res.failedChecks, " | ")}`
		)
	end

	-- One line, then 3 s of silence.
	do
		local res = shard.run({ modules = { "quiet" }, jobs = 1, timeout = 0.8, commandFor = spec, onOutput = function() end })
		report(
			not res.ok and res.failures == 1 and has(res.failedChecks, "quiet") and has(res.failedChecks, "no output"),
			"a module silent for the timeout is stopped, the failure saying it gave no output for that long",
			table.concat(res.failedChecks, " | ")
		)
	end

	-- Steady output, but a total limit shorter than the module.
	do
		local maxKey = "maxSeconds"
		local options: { [string]: any } = { modules = { "steady" }, jobs = 1, timeout = 0.8, commandFor = spec, onOutput = function() end }
		options[maxKey] = 1.2
		local res = shard.run(options :: any)
		report(
			not res.ok and res.failures == 1 and has(res.failedChecks, "steady") and has(res.failedChecks, "1.2"),
			"a total limit, maxSeconds, still stops a module that never goes quiet, naming the limit",
			table.concat(res.failedChecks, " | ")
		)
	end
end
