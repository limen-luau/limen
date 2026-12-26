--!strict
-- The dollar ceiling counts what was spent, not what an attempt might
-- spend: under a $1 ceiling, after $0.30, a second attempt through a
-- launcher that is given its dollar limit starts, limited to the $0.70 that
-- remains. Too little left (under a quarter of the node's budget) stops the
-- run, naming what is left; a launcher that is never given a dollar limit
-- cannot be held to the remainder, so it is still counted at its budget.
--
-- Run from tests/run, on Lune: a launcher's client must be stoppable.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- A fixture run paused at review after one priced attempt ($0.30) failed,
-- driven in-process so each case only spawns a client when it tests one.
local function paused(budget: { [string]: number }, spent: number, launchers: { { [string]: any } }?): (fixtures.Fixture, string, (args: { string }) -> runtime.RunResult)
	local f = fixtures.new(nil)
	for _, launcher in launchers or {} do
		fixtures.launcher(f, launcher)
	end
	local file = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = budget } },
		{ usd = 1, visits = 6 },
		{ "plan" }
	)
	local impl = shared.registry()
	local started = shared.start(f, "interactive", file, impl)
	local dir = started.dir
	local wt = started.checkpoint.state.worktree
	-- Plant a forbidden edit so ownership fails in-process and routes to review.
	local guidePath = `{wt.dir}/docs/guide.md`
	local original = runtime.readFile(guidePath)
	runtime.writeFile(guidePath, original .. "touched\n")
	workflow.client(dir, {
		launcher = "priced",
		attempt = 1,
		workspace = wt.dir,
		transcript = "sessions/implement-1-1.txt",
		cost = spent,
		turns = 1,
		seconds = 0,
		ok = true,
	})
	workflow.resume({ dir = dir, closing = { by = "runner" }, spend = true, implementations = impl })
	-- Restore the guide so a subsequent revise attempt starts clean.
	runtime.writeFile(guidePath, original)
	local function child(args: { string }): runtime.RunResult
		local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "", LIMEN_TEST_WORKFLOW = file } })
	end
	return f, dir, child
end

local function cleanup(f: fixtures.Fixture, dir: string)
	local tree = workflow.read(dir).checkpoint.state.worktree
	if tree then
		workspace.removeWorktree(runtime :: any, tree, true)
	end
	workspace.remove(runtime, f.base)
end

-- The implement visits a run made, in order.
local function implements(dir: string): { workflow.NodeRecord }
	local out = {}
	for _, entry in workflow.read(dir).records do
		if entry.id == "implement" and not entry.asCheck then
			table.insert(out, entry)
		end
	end
	return out
end


-- The fast scripted client, which prints the budget it is given, through a
-- launcher that reports its spend; with `capped`, the launcher passes the
-- dollar limit to it.
local function launcher(id: string, capped: boolean): { [string]: any }
	local command: { any } = { runtime.executable, "run", `{ROOT}/tests/fixtures/pull/fast-client.luau`, "good", "{run}" }
	if capped then
		table.insert(command, { "--usd", "{usd}" })
	end
	table.insert(command, { "--turns", "{turns}" })
	return { id = id, command = command, spend = true }
end

local function transcript(dir: string, name: string): string
	local path = `{dir}/sessions/{name}`
	return if runtime.isFile(path) then runtime.readFile(path) else ""
end

return function(report: Report)
	if runtime.lacks.spawn then
		runtime.print(`skip  the ceiling counts what was spent: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end
	local bounded = { usd = 1, turns = 20, seconds = 120 }

	-- $0.30 of $1 spent: the next attempt starts, given what remains.
	do
		local f, dir, child = paused(bounded, 0.3, { launcher("capped", true) })
		local out = child({ "--resume", dir, "--answer", "revise", "--launcher", "capped" })
		local visits = implements(dir)
		local text = transcript(dir, "implement-2-1.txt")
		report(
			#visits == 2 and string.find(text, "budget usd 0.7", 1, true) ~= nil,
			"after $0.30 of a $1 ceiling, a second attempt starts, and its client is given the $0.70 that remains",
			`{#visits} visit(s); transcript: {string.sub(text, 1, 200)}; out: {trim(string.sub(out.stdout .. out.stderr, -300))}`
		)
		local stopped = workflow.read(dir).checkpoint.stopped
		report(
			stopped == nil or string.find(tostring(stopped.reason), "ceiling", 1, true) == nil,
			"that run is not stopped by the ceiling",
			if stopped then `{stopped.at}: {stopped.reason}` else "not stopped"
		)
		cleanup(f, dir)
	end

	-- $0.90 of $1 spent: $0.10 is under a quarter of the $1 budget.
	do
		local f, dir, child = paused(bounded, 0.9, { launcher("capped", true) })
		child({ "--resume", dir, "--answer", "revise", "--launcher", "capped" })
		local stopped = workflow.read(dir).checkpoint.stopped
		report(
			#implements(dir) == 1 and stopped ~= nil and string.find(tostring(stopped.reason), "0.1000", 1, true) ~= nil
				and string.find(tostring(stopped.reason), "left", 1, true) ~= nil,
			"with $0.10 left, under a quarter of the node's budget, the run stops before another attempt, naming what is left",
			if stopped then `{stopped.at}: {stopped.reason}` else workflow.read(dir).checkpoint.status
		)
		cleanup(f, dir)
	end

	-- A launcher never given a dollar limit is still counted at its budget.
	do
		local f, dir, child = paused(bounded, 0.3, { launcher("uncapped", false) })
		child({ "--resume", dir, "--answer", "revise", "--launcher", "uncapped" })
		local stopped = workflow.read(dir).checkpoint.stopped
		report(
			#implements(dir) == 1 and stopped ~= nil and string.find(tostring(stopped.reason), "would pass the ceiling", 1, true) ~= nil,
			"through a launcher that is never given a dollar limit, the attempt is still counted at its budget and refused",
			if stopped then `{stopped.at}: {stopped.reason}` else workflow.read(dir).checkpoint.status
		)
		cleanup(f, dir)
	end
end
