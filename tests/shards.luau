--!strict
-- Sharded test runner:
--
--   * runs every module in a temporary fixture set once;
--   * a failing module fails the run and is named in the summary;
--   * a module that raises, one that exits without finishing, one that times
--     out, and one in the list that never ran each fail the run naming it;
--   * output from two concurrent modules is never interleaved;
--   * scheduling follows a fixture timings file (longest first) and falls back
--     to registration order when missing or unreadable;
--   * with the home redirect removed, both serial and sharded runs fail naming
--     the real home before any module runs.
--
-- Run from tests/run or tests/only shards.

local runner = require("./runner")
local runtime = require("@runtime")
local shard = require("./shard")
local workspace = require("@workspace")

type Report = runner.Report

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function scratch(label: string): string
	local dir = workspace.normalize(`{runtime.tempDir()}/limen-tests-{runner.uniqueId(label)}`)
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function hasMatch(list: { string }, needle: string): boolean
	for _, entry in list do
		if string.find(entry, needle, 1, true) ~= nil then
			return true
		end
	end
	return false
end

local function listEqual(a: { string }, b: { string }): boolean
	if #a ~= #b then
		return false
	end
	for i = 1, #a do
		if a[i] ~= b[i] then
			return false
		end
	end
	return true
end

local function countLines(text: string): number
	local n = 0
	for _ in string.gmatch(text, "[^\r\n]+") do
		n += 1
	end
	return n
end

-- Minimal standalone harness for fixture modules under a temp directory.
-- Keeps the exact output and exit-code contract of tests/only.
local FIXTURE_HARNESS = [[
local runtime = require("@runtime")

local mode = runtime.args[1]
local base = runtime.args[2]

local function say(text)
	runtime.print(text)
end

local function append(file, line)
	local existing = if runtime.isFile(file) then runtime.readFile(file) else ""
	runtime.writeFile(file, existing .. line .. "\n")
end

if mode == "alpha" or mode == "beta" or mode == "gamma" or mode == "delta" then
	append(base .. "/ran/" .. mode .. ".log", mode)
	say("pass  " .. mode .. " ok")
	say("      ran once")
	say("all checks passed")
	runtime.exit(0)
elseif mode == "mod-a" or mode == "mod-b" or mode == "mod-c" or mode == "mod-d" then
	append(base .. "/order.log", mode)
	say("pass  " .. mode .. " ordered")
	say("      recorded")
	say("all checks passed")
	runtime.exit(0)
elseif mode == "broken-check" then
	say("FAIL  broken assertion")
	say("      expected 1, got 2")
	say("  failed: broken-check: broken assertion -- expected 1, got 2")
	say("1 check(s) failed")
	runtime.exit(1)
elseif mode == "raises-err" then
	local ok, err = pcall(function()
		error("kaboom from raises-err")
	end)
	if not ok then
		local first = string.match(tostring(err), "([^\r\n]+)") or "error"
		say("FAIL  raises-err raised: " .. first)
		say("      uncaught error in raises-err")
		say("  failed: raises-err: raises-err raised: " .. first .. " -- uncaught error in raises-err")
		say("1 check(s) failed")
		runtime.exit(1)
	end
elseif mode == "early-exit" then
	say("pass  partial before sudden exit")
	say("      never prints final line")
	runtime.exit(0)
elseif mode == "hangs" then
	say("pass  started hanging")
	say("      sleeping past timeout")
	runtime.sleep(10)
	say("all checks passed")
	runtime.exit(0)
elseif mode == "chatter-a" or mode == "chatter-b" then
	for i = 1, 8 do
		say("pass  " .. mode .. " line " .. tostring(i))
		say("      detail " .. tostring(i))
		runtime.sleep(0.015)
	end
	say("all checks passed")
	runtime.exit(0)
end

runtime.eprint("unknown fixture mode: " .. tostring(mode))
runtime.exit(2)
]]

return function(report: Report)
	local base = scratch("shards")

	-- 1. Pure ordering and argument parsing (works on both Lune and Lute).
	do
		local names = { "mod-a", "mod-b", "mod-c", "mod-d" }
		local ordered = shard.order(names, { ["mod-a"] = 1.2, ["mod-b"] = 5.4, ["mod-c"] = 2.8 })
		local fallback = shard.order(names, {})
		local badFile = `{base}/corrupt-timings.json`
		runtime.writeFile(badFile, "{ not valid json")
		local fromMissing = shard.readTimings(`{base}/no-such-timings.json`)
		local fromCorrupt = shard.readTimings(badFile)
		local parsedFour, errFour = shard.parseJobs({ "--jobs", "4" })
		local parsedEq, errEq = shard.parseJobs({ "--jobs=3" })
		local parsedBad, errBad = shard.parseJobs({ "--jobs", "0" })
		report(
			listEqual(ordered, { "mod-b", "mod-c", "mod-a", "mod-d" })
				and listEqual(fallback, names)
				and next(fromMissing) == nil
				and next(fromCorrupt) == nil
				and parsedFour == 4 and errFour == nil
				and parsedEq == 3 and errEq == nil
				and parsedBad == nil and errBad ~= nil,
			"shard.order schedules longest first, falls back to registration order when timings are missing or unreadable, and parses --jobs",
			`ordered={table.concat(ordered, ",")}; fallback={table.concat(fallback, ",")}; badErr={tostring(errBad)}`
		)
	end

	-- 2. Home redirect removed: serial run fails naming the real home before running any module.
	local fakeRealHome = workspace.normalize(`{base}/fake-real-home`)
	workspace.makeDirs(runtime :: any, fakeRealHome)
	do
		local serialRes = runtime.run(runtime.executable, { "run", "tests/run" }, {
			cwd = ROOT,
			env = {
				USERPROFILE = fakeRealHome,
				HOME = fakeRealHome,
				LIMEN_TEST_SKIP_HOME_REDIRECT = "1",
				LIMEN_TEST_MODULES = "glob",
			},
		})
		local out = serialRes.stdout .. serialRes.stderr
		local sawPass = string.find(out, "pass  ", 1, true) ~= nil
		report(
			not serialRes.ok
				and string.find(string.lower(out), string.lower(fakeRealHome), 1, true) ~= nil
				and not sawPass,
			"with the home redirect removed, serial tests/run fails naming the real home before any module runs",
			`exit={serialRes.code}; sawPass={tostring(sawPass)}; tail={(string.gsub(string.sub(out, 1, 200), "[\r\n]+", " "))}`
		)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  sharded child execution tests: {runtime.name} cannot spawn child processes; sharding runs on Lune`)
		workspace.remove(runtime, base)
		return
	end

	-- 3. Home redirect removed: sharded run fails naming the real home before any module runs.
	do
		local shardedRes = runtime.run(runtime.executable, { "run", "tests/run", "--jobs", "2" }, {
			cwd = ROOT,
			env = {
				USERPROFILE = fakeRealHome,
				HOME = fakeRealHome,
				LIMEN_TEST_SKIP_HOME_REDIRECT = "1",
				LIMEN_TEST_MODULES = "glob",
			},
		})
		local out = shardedRes.stdout .. shardedRes.stderr
		local sawPass = string.find(out, "pass  ", 1, true) ~= nil
		report(
			not shardedRes.ok
				and string.find(string.lower(out), string.lower(fakeRealHome), 1, true) ~= nil
				and not sawPass,
			"with the home redirect removed, sharded tests/run --jobs 2 fails naming the real home before any module runs",
			`exit={shardedRes.code}; sawPass={tostring(sawPass)}; tail={(string.gsub(string.sub(out, 1, 200), "[\r\n]+", " "))}`
		)
	end

	runtime.writeFile(`{base}/.luaurc`, runtime.jsonEncode({ aliases = { runtime = `{ROOT}/src/runtime` } }) .. "\n")
	local harness = `{base}/fixture-only.luau`
	runtime.writeFile(harness, FIXTURE_HARNESS)
	workspace.makeDirs(runtime :: any, `{base}/ran`)

	local function fixtureSpec(name: string): shard.CommandSpec
		return {
			program = runtime.executable,
			args = { "run", harness, name, base },
		}
	end

	-- 4. Every module runs once in a passing sharded run.
	do
		local lines: { string } = {}
		local mods = { "alpha", "beta", "gamma", "delta" }
		local res = shard.run({
			modules = mods,
			jobs = 2,
			commandFor = fixtureSpec,
			onOutput = function(text: string)
				table.insert(lines, text)
			end,
		})
		local allOnce = true
		local counts: { string } = {}
		for _, m in mods do
			local file = `{base}/ran/{m}.log`
			local n = if runtime.isFile(file) then countLines(runtime.readFile(file)) else 0
			table.insert(counts, `{m}={n}`)
			if n ~= 1 then
				allOnce = false
			end
		end
		report(
			res.ok and res.passed == 4 and res.failures == 0 and allOnce,
			"sharded runner executes every module in the fixture set once",
			`ok={tostring(res.ok)}; passed={res.passed}; counts={table.concat(counts, ",")}`
		)
	end

	-- 5. Failing module, raising module, early exit without final line, timeout,
	--    and a module in the list that never ran each fail naming the module.
	do
		local lines: { string } = {}
		local res = shard.run({
			modules = { "alpha", "broken-check", "raises-err", "early-exit", "hangs", "ghost-mod" },
			jobs = 3,
			timeout = 0.6,
			commandFor = function(name: string): shard.CommandSpec?
				if name == "ghost-mod" then
					return nil
				end
				return fixtureSpec(name)
			end,
			onOutput = function(text: string)
				table.insert(lines, text)
			end,
		})
		local hasBroken = hasMatch(res.failedChecks, "broken-check")
		local hasRaises = hasMatch(res.failedChecks, "raises-err")
		local hasEarly = hasMatch(res.failedChecks, "early-exit")
		local hasHangs = hasMatch(res.failedChecks, "hangs")
		local hasGhost = hasMatch(res.failedChecks, "ghost-mod")
		report(
			not res.ok
				and res.failures == 5
				and hasBroken
				and hasRaises
				and hasEarly
				and hasHangs
				and hasGhost,
			"failing, raising, early-exiting, hanging, and never-run modules each fail the run naming the module",
			`failures={res.failures}; broken={hasBroken}; raises={hasRaises}; early={hasEarly}; hangs={hasHangs}; ghost={hasGhost}`
		)
	end

	-- 6. Output from two concurrent modules is never interleaved.
	do
		local lines: { string } = {}
		local res = shard.run({
			modules = { "chatter-a", "chatter-b" },
			jobs = 2,
			commandFor = fixtureSpec,
			onOutput = function(text: string)
				table.insert(lines, text)
			end,
		})
		local owners: { string } = {}
		for _, line in lines do
			local who = string.match(line, "^pass  (chatter%-[ab]) line %d+$")
			if who then
				table.insert(owners, who)
			end
		end
		-- Count transitions between modules: contiguous blocks have exactly 1 transition.
		local transitions = 0
		for i = 2, #owners do
			if owners[i] ~= owners[i - 1] then
				transitions += 1
			end
		end
		report(
			res.ok and #owners == 16 and transitions == 1,
			"output from two concurrent modules is printed whole and never interleaved",
			`ok={tostring(res.ok)}; lines={#owners}; transitions={transitions}`
		)
	end

	-- 7. Execution order follows a fixture timings file (longest first) and
	--    falls back to registration order when the timings file is missing.
	do
		local timingsPath = `{base}/fixture-timings.json`
		runtime.writeFile(timingsPath, runtime.jsonEncode({ ["mod-a"] = 1.0, ["mod-b"] = 6.0, ["mod-c"] = 3.0 }) .. "\n")
		local orderLog = `{base}/order.log`
		local mods = { "mod-a", "mod-b", "mod-c", "mod-d" }

		local timedRes = shard.run({
			modules = mods,
			jobs = 1,
			timingsFile = timingsPath,
			writeTimings = false,
			commandFor = fixtureSpec,
			onOutput = function() end,
		})
		local timedOrder: { string } = {}
		for line in string.gmatch(runtime.readFile(orderLog), "[^\r\n]+") do
			table.insert(timedOrder, line)
		end

		runtime.removeFile(orderLog)
		local missingRes = shard.run({
			modules = mods,
			jobs = 1,
			timingsFile = `{base}/does-not-exist.json`,
			writeTimings = false,
			commandFor = fixtureSpec,
			onOutput = function() end,
		})
		local fallbackOrder: { string } = {}
		for line in string.gmatch(runtime.readFile(orderLog), "[^\r\n]+") do
			table.insert(fallbackOrder, line)
		end

		report(
			timedRes.ok
				and missingRes.ok
				and listEqual(timedOrder, { "mod-b", "mod-c", "mod-a", "mod-d" })
				and listEqual(fallbackOrder, { "mod-a", "mod-b", "mod-c", "mod-d" }),
			"sharded execution order follows a fixture timings file and falls back to registration order when missing",
			`timed={table.concat(timedOrder, ",")}; fallback={table.concat(fallbackOrder, ",")}`
		)
	end

	-- 8. scripts/lute-suite --jobs 2 runs Lute children through pipes and passes.
	do
		local luteRes = runtime.run(runtime.executable, { "run", "scripts/lute-suite", "--jobs", "2" }, {
			cwd = ROOT,
			env = { LIMEN_TEST_MODULES = "glob,json" },
		})
		local out = luteRes.stdout .. luteRes.stderr
		report(
			luteRes.ok and string.find(out, "all checks passed", 1, true) ~= nil,
			"scripts/lute-suite --jobs 2 shards Lute modules through pipes and reports all checks passed",
			`exit={luteRes.code}; out={(string.gsub(string.sub(out, 1, 200), "[\r\n]+", " "))}`
		)
	end

	workspace.remove(runtime, base)
end
