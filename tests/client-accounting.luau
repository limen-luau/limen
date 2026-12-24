--!strict
-- Sessions keep their cost, and a client out of quota waits instead of
-- failing:
--
--   grace long enough           a Claude session's result, which arrives
--                               after `limen work done`, keeps its cost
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
local CLAUDE_READER = table.freeze({ runtime.executable, "run", `{ROOT}/packs/claude-code/reader.luau` })
local CLAUDE_CLIENT = `{ROOT}/tests/fixtures/pull/claude-done-then-result.luau`
local AGY_READER = table.freeze({ runtime.executable, "run", `{ROOT}/packs/antigravity/reader.luau` })
local QUOTA_CLIENT = `{ROOT}/tests/fixtures/pull/antigravity-quota.luau`

local function claudeLauncher(id: string, sleepSeconds: number, cost: number, doneGrace: number): schema.Launcher
	return {
		id = id,
		command = { runtime.executable, "run", CLAUDE_CLIENT, "{run}", tostring(sleepSeconds), tostring(cost) },
		spend = true,
		reader = CLAUDE_READER,
		doneGrace = doneGrace,
	}
end

local function quotaLauncher(id: string, stateFile: string, resetSeconds: number): schema.Launcher
	return {
		id = id,
		command = { runtime.executable, "run", QUOTA_CLIENT, stateFile, "{run}", tostring(resetSeconds) },
		spend = false,
		reader = AGY_READER,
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
			launcher = claudeLauncher("claude-slow", 0.2, 0.25, 2),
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
			launcher = claudeLauncher("claude-stopped", 1, 0.25, 0.2),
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
			launcher = quotaLauncher("antigravity-quota", stateFile, 1),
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
			launcher = quotaLauncher("antigravity-quota-over", stateFile, 18000),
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
	-- Claude's own usage limit: a rejected rate-limit event names the epoch
	-- second it resets; a warning below the limit is not a refusal.
	do
		local dir = `{runtime.tempDir()}/limen-claude-limit-{os.time()}`
		runtime.makeDir(dir)
		local function readThrough(lines: { string }): any
			local file = `{dir}/stream.jsonl`
			runtime.writeFile(file, table.concat(lines, "\n") .. "\n")
			local result = runtime.run("sh", { "-c", `"{runtime.executable}" run "{ROOT}/packs/claude-code/reader.luau" < "{file}"` })
			local last = nil
			for line in string.gmatch(result.stdout, "[^\r\n]+") do
				last = line
			end
			local decoded = if last then runtime.jsonDecode(last) :: any else {}
			return decoded[1]
		end
		local resets = os.time() + 600
		local warned = readThrough({
			`\{"type":"rate_limit_event","rate_limit_info":\{"status":"allowed_warning","resetsAt":{resets}\}\}`,
			'{"type":"result","subtype":"success","is_error":false,"num_turns":3,"total_cost_usd":0.5,"result":"done"}',
		})
		local refused = readThrough({
			`\{"type":"rate_limit_event","rate_limit_info":\{"status":"rejected","resetsAt":{resets}\}\}`,
			'{"type":"result","subtype":"success","is_error":true,"num_turns":0,"total_cost_usd":0,"result":"You have hit your session limit"}',
		})
		report(
			warned ~= nil and warned.ok == true and warned.quota == nil
				and refused ~= nil and refused.ok == false and refused.interrupted == true
				and typeof(refused.quota) == "number" and refused.quota > 500 and refused.quota <= 600,
			"Claude's usage limit is read as quota with its reset, and a warning below it is not",
			`warned={runtime.jsonEncode(warned or {})}; refused={runtime.jsonEncode(refused or {})}`
		)
		runtime.removeFile(`{dir}/stream.jsonl`)
		runtime.removeDir(dir)
	end
end
