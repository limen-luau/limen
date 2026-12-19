--!strict
-- A dollar ceiling and a client that reports no spend. A fixture run whose
-- ceiling is $1 and whose implement node's budget is $1 has a first attempt
-- by a client that reports $0.30 and fails its checks, so it waits at review
-- with $0.30 spent: any second attempt counted at its budget would pass the
-- ceiling. Answered revise, a second attempt through a launcher that reports
-- no spend starts, priced at nothing, and the record says its dollars were
-- not reported; through one that reports spend it is refused, as with no
-- launcher at all, since that client is unknown. A no-spend attempt whose
-- node names neither turns nor wall time is refused, naming the missing bound.
--
-- Run from tests/run, on Lune: a launcher's client must be stoppable.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function only(f: fixtures.Fixture): string
	local id = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		id = name
	end
	return `{f.base}/runs/{id}`
end

-- A fixture run paused at review after one priced attempt failed, its
-- implement budget as given.
local function paused(budget: { [string]: number }): (fixtures.Fixture, string, (args: { string }) -> runtime.RunResult)
	local f = fixtures.new(nil)
	fixtures.launcher(f, {
		id = "priced",
		command = { runtime.executable, "run", `{ROOT}/tests/fixtures/pull/replay.luau`, `{ROOT}/tests/fixtures/pull/claude-priced.jsonl`, "0" },
		spend = true,
		reports = "claude-code",
	})
	fixtures.scripted(f, "scripted", "good")
	local file = `{f.base}/sprint.json`
	runtime.writeFile(file, runtime.jsonEncode({ extends = fixtures.SPRINT, patch = { implement = { retries = 0, budget = budget } }, limits = { usd = 1, visits = 6 } }))
	local function child(args: { string }): runtime.RunResult
		local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "", JIG_TEST_WORKFLOW = file } })
	end
	child({ file, "--input", `brief={f.brief}`, "--launcher", "priced" })
	return f, only(f), child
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

return function(report: Report)
	if runtime.lacks.spawn then
		runtime.print(`skip  the dollar ceiling and a client that reports no spend: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end
	local bounded = { usd = 1, turns = 20, seconds = 120 }

	-- Through a launcher that reports no spend: the second attempt starts.
	local free, freeDir, freeChild = paused(bounded)
	local before = workflow.read(freeDir)
	report(
		before.awaiting ~= nil and before.awaiting.node == "review" and math.abs(before.checkpoint.cost - 0.3) < 1e-9,
		"a fixture run whose priced first attempt failed waits at review with $0.30 of its $1 ceiling spent",
		string.format("waits on %s, $%.4f spent", if before.awaiting then before.awaiting.node else before.checkpoint.status, before.checkpoint.cost)
	)
	local revised = freeChild({ "--resume", freeDir, "--answer", "revise", "--launcher", "scripted" })
	local visits = implements(freeDir)
	local second = visits[2]
	local details: any = if second then second.details else {}
	local session = if details and details.sessions then details.sessions[1] else nil
	report(
		second ~= nil
			and second.status == "passed"
			and typeof(details.unpriced) == "table"
			-- The second visit's attempt is numbered after the first's.
			and details.unpriced[1] == 2
			and session ~= nil
			and session.cost == nil,
		"answered revise, a second attempt through a launcher that reports no spend starts, priced at nothing, its dollars recorded as not reported",
		if second then `{second.status}: {second.summary}; unpriced {runtime.jsonEncode(details.unpriced)}` else trim(revised.stdout .. revised.stderr)
	)
	cleanup(free, freeDir)

	-- Through a launcher that reports spend: refused, as today.
	local priced, pricedDir, pricedChild = paused(bounded)
	pricedChild({ "--resume", pricedDir, "--answer", "revise", "--launcher", "priced" })
	local pricedView = workflow.read(pricedDir)
	local stopped = pricedView.checkpoint.stopped
	report(
		#implements(pricedDir) == 1 and stopped ~= nil and stopped.at == "implement" and string.find(stopped.reason, "would pass the ceiling of $1.0000", 1, true) ~= nil,
		"the same through a launcher that reports spend is refused by the ceiling",
		if stopped then `{stopped.at}: {stopped.reason}` else pricedView.checkpoint.status
	)
	cleanup(priced, pricedDir)

	-- With no launcher: the client is unknown, so refused as today.
	local unknown, unknownDir, unknownChild = paused(bounded)
	unknownChild({ "--resume", unknownDir, "--answer", "revise" })
	local unknownStopped = workflow.read(unknownDir).checkpoint.stopped
	report(
		#implements(unknownDir) == 1 and unknownStopped ~= nil and string.find(unknownStopped.reason, "would pass the ceiling", 1, true) ~= nil,
		"and with no launcher, whose client is unknown, refused as well",
		if unknownStopped then `{unknownStopped.at}: {unknownStopped.reason}` else "not stopped"
	)
	cleanup(unknown, unknownDir)

	-- No turns and no wall time: $0 is not unbounded.
	local open, openDir, openChild = paused({ usd = 1 })
	openChild({ "--resume", openDir, "--answer", "revise", "--launcher", "scripted" })
	local openStopped = workflow.read(openDir).checkpoint.stopped
	report(
		#implements(openDir) == 1 and openStopped ~= nil and string.find(openStopped.reason, "its budget names neither", 1, true) ~= nil,
		"a no-spend attempt whose node names neither turns nor wall time is refused, naming the missing bound",
		if openStopped then `{openStopped.at}: {openStopped.reason}` else "not stopped"
	)
	cleanup(open, openDir)
end
