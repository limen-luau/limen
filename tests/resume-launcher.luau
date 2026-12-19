--!strict
-- A resume with no launcher named drives the run on the launcher it last
-- ran, as the run recorded it. On one fixture run of the sprint without its
-- writer, under the chained policy:
--
-- - started with no launcher, it waits on implement; resumed with none, it
--   waits again, and says nothing of a launcher: it never had one;
-- - resumed with a launcher whose client never starts, it waits on the same
--   attempt, and the session names that launcher;
-- - resumed with --launcher none, it waits as before, and no client starts;
-- - resumed with no flag while a queue's child that still lives works it,
--   it is refused, naming that process, and no client starts;
-- - resumed with no flag once that launcher's client works, it says it
--   resumes on that launcher, its client works the attempt, and the run
--   finishes.
--
-- Run from tests/run, on Lune: a launcher's client must be stoppable.

local fixtures = require("./fixtures/sprint/fixture")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local REPLAY = `{fixtures.ROOT}/tests/fixtures/pull/replay.luau`
local UNSTARTED = `{fixtures.ROOT}/tests/fixtures/pull/antigravity-unstarted.jsonl`

-- The sprint without its writer: brief, worktree, setup, preflight,
-- implement, commit, review, integrate, record.
local WITHOUT = { "condense", "clearance", "document", "document-paths", "document-plan", "commit-docs", "commits-exist", "commit-rules", "tree-clean" }

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- Every session the open implement node and its records hold, by launcher.
local function sessions(dir: string): { string }
	local view = workflow.read(dir)
	local out = {}
	for _, entry in view.records do
		local details: any = entry.details
		for _, session in if typeof(details) == "table" then details.sessions or {} else {} do
			table.insert(out, `{entry.id}#{session.attempt}:{session.launcher or "none"}`)
		end
	end
	local working = view.checkpoint.working
	if working then
		for _, session in working.sessions do
			table.insert(out, `{working.node}#{session.attempt}:{session.launcher or "none"}`)
		end
	end
	return out
end

local function waitsOn(dir: string): string
	local view = workflow.read(dir)
	return if view.awaiting then `{view.awaiting.node}#{view.awaiting.attempt or 0}` else view.checkpoint.status
end

return function(report: Report)
	if runtime.lacks.spawn then
		runtime.print(`skip  a resume keeps its launcher: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	local f = fixtures.new(nil)
	fixtures.launcher(f, {
		id = "fixture",
		command = { runtime.executable, "run", REPLAY, UNSTARTED, "1" },
		spend = false,
		reports = "antigravity",
	})
	local file = `{f.base}/sprint.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = WITHOUT,
			patch = { implement = { retries = 0, budget = { usd = 1, turns = 20, seconds = 120 } }, commit = { next = "review" } },
			limits = { usd = 10, visits = 6 },
		})
	)
	local function child(args: { string }): runtime.RunResult
		local argv = { "run", `{fixtures.ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "", JIG_TEST_WORKFLOW = file } })
	end

	child({ file, "--input", `brief={f.brief}`, "--policy", "chained" })
	local dir = runs.only(f)
	local bare = child({ "--resume", dir })
	report(
		bare.ok and waitsOn(dir) == "implement#1" and #sessions(dir) == 0 and not string.find(bare.stdout, "resuming on launcher", 1, true),
		"a run no launcher ever worked, resumed with none named, waits for a client",
		`waits on {waitsOn(dir)}; {trim(string.sub(bare.stdout, -140))}`
	)

	local unstarted = child({ "--resume", dir, "--launcher", "fixture" })
	report(
		waitsOn(dir) == "implement#1" and table.concat(sessions(dir), ",") == "implement#1:fixture",
		"resumed with a launcher whose client never starts, it waits on the same attempt, the session naming the launcher",
		`exit {unstarted.code}; waits on {waitsOn(dir)}; sessions {table.concat(sessions(dir), ",")}`
	)

	local none = child({ "--resume", dir, "--launcher", "none" })
	report(
		none.ok and waitsOn(dir) == "implement#1" and #sessions(dir) == 1 and string.find(none.stdout, "waits for a client", 1, true) ~= nil,
		"resumed with --launcher none, it waits for a client and starts none",
		`waits on {waitsOn(dir)}; sessions {table.concat(sessions(dir), ",")}`
	)

	-- A queue's child that still lives works the run: this test's own process.
	local id = workflow.read(dir).run.id
	local pidFile = `{f.base}/runs/queues/pids/held.pid`
	workspace.makeDirs(runtime :: any, `{f.base}/runs/queues/pids`)
	runtime.writeFile(pidFile, `{runtime.pid()}\n`)
	runtime.writeFile(`{f.base}/runs/queue.lock`, runtime.jsonEncode({ pid = runtime.pid(), queue = "soak", started = "", children = { held = { brief = f.brief, target = "example", run = id, pidFile = pidFile } } }))
	local held = child({ "--resume", dir })
	report(
		held.code == 2 and string.find(held.stderr, `process {runtime.pid()}, which queue soak started, still works run {id}`, 1, true) ~= nil and #sessions(dir) == 1,
		"a resume that would take the launcher it last ran is refused while a queue's child still works the run",
		trim(held.stderr)
	)
	runtime.removeFile(`{f.base}/runs/queue.lock`)

	-- The same launcher, its client now one that works.
	fixtures.scripted(f, "fixture", "good")
	local resumed = child({ "--resume", dir })
	local view = workflow.read(dir)
	report(
		resumed.ok
			and string.find(resumed.stdout, `resuming on launcher fixture, the one run {id} last ran; --launcher none waits for a client instead`, 1, true) ~= nil
			and table.concat(sessions(dir), ",") == "implement#1:fixture,implement#1:fixture"
			and view.checkpoint.status == "finished",
		"resumed with no flag, it says it resumes on the launcher it last ran, whose client works the attempt, and the run finishes",
		`{view.checkpoint.status}; sessions {table.concat(sessions(dir), ",")}; {trim(string.sub(resumed.stdout, 1, 200))}`
	)

	local worktree = view.checkpoint.state.worktree
	if worktree then
		pcall(workspace.removeWorktree, runtime :: any, worktree, true)
	end
	pcall(workspace.remove, runtime, f.base)
end
