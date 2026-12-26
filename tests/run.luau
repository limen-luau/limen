--!strict
-- Runs every registered test module in serial (default, or --jobs 1) or across
-- parallel child processes (--jobs N on Lune).
--
--   lune run tests/run           everything that needs no harness session
--   lune run tests/run --jobs 4  sharded across up to 4 children
--   lune run tests/run --live    and the confinement canary, which does

local modules = require("./modules")
local runner = require("./runner")
local runtime = require("@runtime")
local shard = require("./shard")
local shared = require("./fixtures/sprint/shared")
local workspace = require("@workspace")

type Timing = runner.Timing

local jobsArg, jobsErr = shard.parseJobs(runtime.args)
if jobsErr then
	runtime.eprint(jobsErr)
	runtime.exit(2)
end
local jobs = jobsArg or 1
local live = table.find(runtime.args, "--live") ~= nil

if jobs > 1 and runtime.lacks.spawn then
	runtime.eprint(`--jobs {jobs} is not supported on {runtime.name}; use lune run scripts/lute-suite --jobs {jobs}`)
	runtime.exit(2)
end

local timingsFile = `scratch/test-timings-{runtime.name}.json`

local moduleList: { string }
local subset = runtime.env("LIMEN_TEST_MODULES")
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

if live then
	table.insert(moduleList, "confinement")
end

local function printTimings(timings: { Timing }, totalSeconds: number)
	local sorted = table.clone(timings)
	table.sort(sorted, function(a: Timing, b: Timing): boolean
		if a.seconds == b.seconds then
			return a.name < b.name
		end
		return a.seconds > b.seconds
	end)
	runtime.print("timings (slowest first):")
	for _, entry in sorted do
		runtime.print(string.format("  %6.2fs  %s", entry.seconds, entry.name))
	end
	runtime.print(string.format("  %6.2fs  total", totalSeconds))
end

local suiteStart = runtime.clock()

if jobs > 1 then
	local result = shard.run({
		modules = moduleList,
		jobs = jobs,
		timingsFile = timingsFile,
		writeTimings = subset == nil or subset == "",
		maxSeconds = 1800,
		commandFor = function(name: string): shard.CommandSpec
			return {
				program = runtime.executable,
				args = { "run", "tests/only", name },
			}
		end,
	})

	if not live then
		runtime.print("skip  the confinement canary needs a harness session; run with --live, or lune run tests/canary")
	end

	if not result.anyGuardFailed and not result.anyHomeFailed then
		runtime.print(
			"pass  no test suite wrote worktrees under the temporary home's .limen/worktrees\n      every shard child's temporary home .limen/worktrees was clean"
		)
	end

	printTimings(result.timings, runtime.clock() - suiteStart)

	if result.failures > 0 then
		for _, entry in result.failedChecks do
			runtime.print(`  failed: {entry}`)
		end
		runtime.print(`{result.failures} check(s) failed`)
		runtime.exit(1)
	end
	runtime.print("all checks passed")
	runtime.exit(0)
end

-- Serial run: one temporary home for the process, asserted before any module runs.
local tempHome = workspace.normalize(`{runtime.tempDir()}/limen-tests-home-{runner.uniqueId("serial")}`)
workspace.makeDirs(runtime :: any, tempHome)
runner.redirectHome(tempHome)

local suite = runner.new({ initialModule = "suite" })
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

for _, name in moduleList do
	local ok, fn, loadErr = modules.load(name)
	if not ok or fn == nil then
		suite.run(name, function()
			error(loadErr or `failed to load {name}`, 0)
		end)
	else
		suite.run(name, fn)
	end
end

if not live then
	runtime.print("skip  the confinement canary needs a harness session; run with --live, or lune run tests/canary")
end

pcall(shared.cleanup)

runner.checkHomeWorktrees(suite, tempHome)
pcall(workspace.remove, runtime, tempHome)

local timings = suite.timings()
if not subset or subset == "" then
	shard.writeTimings(timingsFile, timings)
end
printTimings(timings, runtime.clock() - suiteStart)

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
