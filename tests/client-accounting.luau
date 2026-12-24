--!strict
-- Sessions keep their cost, and a client out of quota waits instead of
-- failing:
--
--   grace long enough           a client's result, which arrives after
--                               `limen work done`, keeps its cost
--   client stopped anyway       its tokens so far are recorded, never as
--                               zero or "not reported"
--   quota reached, bounded      the same attempt waits for it to reset and
--                               retries, spending no attempt
--   quota reset beyond the limit  the node is left open with the reset
--                               time, spending no attempt
--
-- Run from tests/run or tests/only client-accounting. Needs Lune.

local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local READER = table.freeze({ runtime.executable, "run", `{ROOT}/tests/fixtures/pull/reader.luau`, "passthrough" })
local RESULT_CLIENT = `{ROOT}/tests/fixtures/pull/done-then-result.luau`
local QUOTA_CLIENT = `{ROOT}/tests/fixtures/pull/quota.luau`

local function resultLauncher(id: string, sleepSeconds: number, cost: number, doneGrace: number): schema.Launcher
	return {
		id = id,
		command = { runtime.executable, "run", RESULT_CLIENT, "{run}", tostring(sleepSeconds), tostring(cost) },
		spend = true,
		reader = READER,
		doneGrace = doneGrace,
	}
end

local function quotaLauncher(id: string, stateFile: string, resetSeconds: number): schema.Launcher
	return {
		id = id,
		command = { runtime.executable, "run", QUOTA_CLIENT, stateFile, "{run}", tostring(resetSeconds) },
		spend = false,
		reader = READER,
	}
end

local function setupRun(seconds: number): (fixtures.Fixture, workflow.View, workflow.Implementations)
	local f = fixtures.new(nil)
	local impl = shared.registry()
	local wfFile = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = seconds } } },
		{ usd = 10, visits = 6 }
	)
	local started = shared.start(f, "chained", wfFile, impl)
	return f, started, impl
end

return function(report: Report)
	if runtime.lacks.spawn then
		runtime.print(`skip  client accounting: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	-- 1. A grace long enough for the turn to finish keeps the reported cost.
	do
		local f, started, impl = setupRun(120)
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = resultLauncher("result-slow", 0.2, 0.25, 2),
			implementations = impl,
			log = function(_line: string) end,
		})
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		local sessions = details.sessions or {}
		report(
			err == nil
				and outcome ~= nil
				and record ~= nil
				and #sessions == 1
				and sessions[1].cost == 0.25
				and sessions[1].tokens == nil
				and sessions[1].costEstimated == nil,
			"a grace long enough for the turn to finish keeps the result's reported cost",
			`cost={tostring(sessions[1] and sessions[1].cost)}; tokens={tostring(sessions[1] and sessions[1].tokens)}`
		)
		runs.cleanup(f, started.dir)
	end

	-- 2. A client stopped anyway records token-based spend, never as zero.
	do
		local f, started, impl = setupRun(120)
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = resultLauncher("result-stopped", 1, 0.25, 0.2),
			implementations = impl,
			log = function(_line: string) end,
		})
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		local sessions = details.sessions or {}
		report(
			err == nil
				and outcome ~= nil
				and record ~= nil
				and #sessions == 1
				and sessions[1].cost == nil
				and sessions[1].tokens == 1080
				and sessions[1].costEstimated == true,
			"a client stopped before its result still has its tokens recorded, never as zero",
			`cost={tostring(sessions[1] and sessions[1].cost)}; tokens={tostring(sessions[1] and sessions[1].tokens)}; estimated={tostring(sessions[1] and sessions[1].costEstimated)}`
		)
		runs.cleanup(f, started.dir)
	end

	-- 3. Quota reached, bounded by the node's remaining time: waits, retries
	-- the same attempt, and spends none.
	do
		local f, started, impl = setupRun(60)
		local stateFile = `{f.base}/quota.count`
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = quotaLauncher("quota-client", stateFile, 1),
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		local record = runs.implements(started.dir)[1]
		local eventsText = if runtime.isFile(`{started.dir}/events.jsonl`) then runtime.readFile(`{started.dir}/events.jsonl`) else ""
		report(
			err == nil
				and outcome ~= nil
				and outcome.quota == nil
				and view.checkpoint.status == "finished"
				and record ~= nil
				and record.attempts == 1
				and string.find(eventsText, "\"kind\":\"client.quota\"", 1, true) ~= nil,
			"a client out of quota waits for it to reset, retries the same attempt, and spends none",
			`status={view.checkpoint.status}; attempts={tostring(record and record.attempts)}`
		)
		runs.cleanup(f, started.dir)
	end

	-- 4. A reset beyond the node's remaining time leaves the node open.
	do
		local f, started, impl = setupRun(2)
		local stateFile = `{f.base}/quota-over.count`
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = quotaLauncher("quota-client-over", stateFile, 18000),
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		report(
			err == nil
				and outcome ~= nil
				and outcome.quota ~= nil
				and outcome.quota.node == "implement"
				and view.checkpoint.status == "awaiting"
				and view.checkpoint.working ~= nil,
			"a quota reset beyond the node's remaining time leaves the node open with the reset time",
			`quota={tostring(outcome and outcome.quota and outcome.quota.node)}; resets={tostring(outcome and outcome.quota and outcome.quota.resets)}`
		)
		runs.cleanup(f, started.dir)
	end
end
