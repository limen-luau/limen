--!strict
-- Fixture runs of the sprint workflow worked by fixture launchers, for the
-- witnesses of what a run records of its attempts: a fixture target with a
-- launcher that replays a priced client's stream and leaves nothing, the
-- scripted client that does what its packet asks, and an implement node with
-- no retries and a bounded budget.

local fixtures = require("../sprint/fixture")
local runtime = require("@runtime")
local shared = require("../sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

local runs = {}

runs.REPLAY = `{fixtures.ROOT}/tests/fixtures/pull/replay.luau`
runs.PRICED = `{fixtures.ROOT}/tests/fixtures/pull/priced.jsonl`
runs.UNSTARTED = `{fixtures.ROOT}/tests/fixtures/pull/unstarted.jsonl`
runs.EXHAUSTED = `{fixtures.ROOT}/tests/fixtures/pull/exhausted.jsonl`
runs.READER = table.freeze({ runtime.executable, "run", `{fixtures.ROOT}/tests/fixtures/pull/reader.luau`, "passthrough" })

-- The run a fixture holds, by its directory.
function runs.only(f: fixtures.Fixture): string
	local id = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		if runtime.isFile(`{f.base}/runs/{name}/run.json`) then
			id = name
		end
	end
	return `{f.base}/runs/{id}`
end

-- A fixture, its workflow file, and a way to run `limen run` on it.
function runs.setup(): (fixtures.Fixture, string, (args: { string }) -> runtime.RunResult)
	local f = fixtures.new(nil)
	fixtures.launcher(f, {
		id = "priced",
		command = { runtime.executable, "run", runs.REPLAY, runs.PRICED, "0" },
		spend = true,
		reader = runs.READER,
	})
	fixtures.fastScripted(f, "scripted", "good")
	local file = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = 120 } } },
		{ usd = 10, visits = 6 }
	)
	local function child(args: { string }): runtime.RunResult
		local argv = { "run", `{fixtures.ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "", LIMEN_TEST_WORKFLOW = file } })
	end
	return f, file, child
end

-- Removes the fixture, the run's worktree and its folders in the temp tree.
function runs.cleanup(f: fixtures.Fixture, dir: string)
	local view = workflow.read(dir)
	local tree = view.checkpoint.state.worktree
	if tree then
		workspace.removeWorktree(runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/limen/{view.run.id}`
	if runtime.isDir(temp) then
		workspace.remove(runtime, temp)
	end
	workspace.remove(runtime, f.base)
end

-- The implement visits a run made, in order.
function runs.implements(dir: string): { workflow.NodeRecord }
	local out = {}
	for _, entry in workflow.read(dir).records do
		if entry.id == "implement" and not entry.asCheck then
			table.insert(out, entry)
		end
	end
	return out
end

return table.freeze(runs)
