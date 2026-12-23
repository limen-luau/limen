--!strict
-- A test module that raises an error becomes one FAIL line naming the module
-- and the error's first line, is recorded in the failed-checks summary, and
-- lets the runner continue and exit cleanly on both Lune and Lute.
--
-- Run from tests/run or tests/only module-throws.

local launch = require("@workflow/launch")
local nodes = require("./fixtures/workflows/nodes")
local runner = require("./runner")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = runner.Report

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local LIVE_CLIENT = `{ROOT}/tests/fixtures/pull/live-client.luau`

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function splitLines(chunks: { string }): { string }
	local out: { string } = {}
	for _, chunk in chunks do
		local normalized = string.gsub(chunk, "\r\n", "\n")
		for line in string.gmatch(normalized, "[^\n]+") do
			table.insert(out, line)
		end
	end
	return out
end

local function matchingLines(lines: { string }, pattern: string): { string }
	local out: { string } = {}
	for _, line in lines do
		if string.match(line, pattern) then
			table.insert(out, line)
		end
	end
	return out
end

return function(report: Report)
	-- 1. Direct raise: reports one FAIL line naming the module and first error
	-- line, records it in failedChecks, returns, and lets the next module run.
	do
		local output: { string } = {}
		local suite = runner.new({
			print = function(text: string)
				table.insert(output, text)
			end,
		})
		local firstOk = suite.run("direct-throw", function(_r: Report)
			error("direct boom\nsecond line hidden from header")
		end)
		local nextRan = false
		local secondOk = suite.run("after-throw", function(r: Report)
			nextRan = true
			r(true, "following module runs", "still reached")
		end)

		local lines = splitLines(output)
		local failLines = matchingLines(lines, "^FAIL  ")
		local passLines = matchingLines(lines, "^pass  ")
		local failed = suite.failedChecks()
		local failLine = failLines[1] or ""

		report(
			not firstOk
				and secondOk
				and nextRan
				and suite.failures() == 1
				and #failLines == 1
				and #passLines == 1
				and string.find(failLine, "direct-throw", 1, true) ~= nil
				and string.find(failLine, "direct boom", 1, true) ~= nil
				and string.find(failLine, "second line hidden", 1, true) == nil
				and #failed == 1
				and string.find(failed[1], "direct-throw", 1, true) ~= nil
				and string.find(failed[1], "direct boom", 1, true) ~= nil
				and #suite.timings() == 2,
			"a module raising directly becomes one FAIL line naming the module and error's first line, and the suite goes on",
			`failLine={failLine}; failures={suite.failures()}; nextRan={nextRan}`
		)
	end

	-- 2. Normal passes and real FAILs keep their exact line prefixes and detail.
	do
		local output: { string } = {}
		local suite = runner.new({
			print = function(text: string)
				table.insert(output, text)
			end,
		})
		local ok = suite.run("normal-checks", function(r: Report)
			r(true, "passing assertion", "all clear")
			r(false, "failing assertion", "expected 2, got 3")
		end)

		local lines = splitLines(output)
		local passLines = matchingLines(lines, "^pass  ")
		local failLines = matchingLines(lines, "^FAIL  ")
		local joined = table.concat(output, "\n")
		local failed = suite.failedChecks()

		report(
			ok
				and suite.failures() == 1
				and #passLines == 1
				and passLines[1] == "pass  passing assertion"
				and #failLines == 1
				and failLines[1] == "FAIL  failing assertion"
				and string.find(joined, "      expected 2, got 3", 1, true) ~= nil
				and #failed == 1
				and failed[1] == "normal-checks: failing assertion -- expected 2, got 3",
			"wrapping modules preserves exact pass and FAIL line formats and real failure details",
			`pass={passLines[1] or "none"}; fail={failLines[1] or "none"}; summary={failed[1] or "none"}`
		)
	end

	-- 3. Yielding workflow drive reading a missing file: returns promptly with
	-- one FAIL line naming the module and the OS error's first line.
	do
		local runsDir = scratch("throw-workflow")
		local wfFile = `{runsDir}/missing.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "missing-read",
				version = "0.1.0",
				start = "step",
				nodes = {
					{ id = "step", kind = "deterministic", run = "step" },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "deterministic", "step", function(ctx: workflow.DeterministicContext): workflow.Result
			-- Remove run.json during node execution so workflow.resume fails on
			-- a missing file read right after driving the node.
			ctx.tools.removeFile(`{ctx.run.dir}/run.json`)
			return { ok = true, summary = "removed run.json" }
		end)

		local output: { string } = {}
		local suite = runner.new({
			print = function(text: string)
				table.insert(output, text)
			end,
		})
		local startedAt = runtime.clock()
		local returned = false
		local ok = suite.run("workflow-missing-file", function(_r: Report)
			local created = workflow.create({
				file = wfFile,
				root = ROOT,
				runs = runsDir,
				inputs = {},
				implementations = registry,
			})
			workflow.resume({ dir = created.dir, implementations = registry })
		end)
		returned = true
		local elapsed = runtime.clock() - startedAt
		local nextRan = false
		suite.run("after-workflow-throw", function(r: Report)
			nextRan = true
			r(true, "continues after workflow throw", "ok")
		end)

		local lines = splitLines(output)
		local failLines = matchingLines(lines, "^FAIL  ")
		local failed = suite.failedChecks()
		local failLine = failLines[1] or ""

		report(
			returned
				and not ok
				and nextRan
				and suite.failures() == 1
				and #failLines == 1
				and string.find(failLine, "workflow-missing-file", 1, true) ~= nil
				and string.find(failLine, "workflow-missing-file raised: ", 1, true) ~= nil
				and #failed == 1
				and string.find(failed[1], "workflow-missing-file", 1, true) ~= nil,
			"a workflow drive that yields and reads a missing file produces one FAIL naming the module and returns",
			`failLine={failLine}; elapsed={string.format("%.2fs", elapsed)}; nextRan={nextRan}`
		)
		workspace.remove(runtime, runsDir)
	end

	-- 4. On runtimes with spawn, launch.drive arms a long runtime.after timer
	-- before yielding on the client; a missing-file error inside the drive still
	-- returns promptly through the runner wrapper without hanging on the timer.
	if runtime.lacks.spawn then
		runtime.print(`skip  launch.drive missing-file throw: {runtime.name} cannot spawn a client, so this runs on Lune`)
		return
	end

	do
		local runsDir = scratch("throw-launch")
		local wfFile = `{runsDir}/launch-missing.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "launch-missing",
				version = "0.1.0",
				start = "work",
				nodes = {
					{ id = "work", kind = "agent", run = "work", retries = 0, budget = { usd = 1, turns = 20 } },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "agent", "work", nodes.pulled(function(ctx: workflow.AgentContext): workflow.Result
			ctx.tools.removeFile(`{ctx.run.dir}/run.json`)
			return { ok = true, summary = "closed after removing run.json" }
		end))
		local launcher: schema.Launcher = {
			id = "silent",
			command = { runtime.executable, "run", LIVE_CLIENT, "silent" },
			spend = false,
		}

		local output: { string } = {}
		local suite = runner.new({
			print = function(text: string)
				table.insert(output, text)
			end,
		})
		local startedAt = runtime.clock()
		local ok = suite.run("launch-drive-throw", function(_r: Report)
			local created = workflow.create({
				file = wfFile,
				root = ROOT,
				runs = runsDir,
				inputs = {},
				implementations = registry,
			})
			workflow.resume({ dir = created.dir, implementations = registry })
			launch.drive({
				dir = created.dir,
				launcher = launcher,
				implementations = registry,
				log = function(_line: string) end,
			})
		end)
		local elapsed = runtime.clock() - startedAt

		local lines = splitLines(output)
		local failLines = matchingLines(lines, "^FAIL  ")
		local failed = suite.failedChecks()
		local failLine = failLines[1] or ""

		report(
			not ok
				and elapsed < 15
				and suite.failures() == 1
				and #failLines == 1
				and string.find(failLine, "launch-drive-throw", 1, true) ~= nil
				and #failed == 1
				and string.find(failed[1], "launch-drive-throw", 1, true) ~= nil,
			"a launch.drive run whose workflow drive reads a missing file fails naming the module and returns without waiting on its timer",
			`failLine={failLine}; elapsed={string.format("%.2fs", elapsed)}`
		)
		workspace.remove(runtime, runsDir)
	end
end
