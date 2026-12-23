--!strict
-- `limen queue run` on fixture targets, worked by a scripted launcher, each
-- runner a process of its own so a test can kill it:
--
-- - three queued briefs, two at a time: never three children at once, every
--   brief reaches its end, and each has one run id;
-- - a runner killed with two runs open, and their processes gone: started
--   again, it resumes both, starts the third, and gives no brief a second run;
-- - a run whose process an earlier runner started and which still lives is
--   left to it;
-- - a second runner is refused while the first holds the lock, and a lock
--   whose runner is gone is taken over;
-- - a client that never starts is resumed on a doubling backoff as many times
--   as --retries allows, then its run is stopped with the reason, and the
--   next brief still runs;
-- - a run that fails a gate is not retried, and its brief, back in queued/,
--   is not started again by the same queue;
-- - nor after the runner is killed and started again with the same queue;
-- - under the free-space floor nothing starts, and one line says why;
-- - under the interactive policy a run waiting at review is left waiting and
--   counted;
-- - of two runs claiming one brief, one rename wins.
--
-- Run from tests/run. The runner needs Lune: it starts processes and watches them.

local fixtures = require("./fixtures/sprint/fixture")
local planning = require("@planning")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local CHILD = `{fixtures.ROOT}/tests/queue-child.luau`
local CLIENT = `{fixtures.ROOT}/tests/fixtures/queue/client.luau`
local SCRIPTED = `{fixtures.ROOT}/tests/fixtures/pull/client.luau`
local UNSTARTED = `{fixtures.ROOT}/tests/fixtures/pull/unstarted.jsonl`
local READER = { runtime.executable, "run", `{fixtures.ROOT}/tests/fixtures/pull/reader.luau`, "passthrough" }

type Setup = { f: fixtures.Fixture, runs: string, plan: string, workflow: string, queued: string, active: string }

-- A fixture whose target has these briefs queued, oldest first, and a
-- launcher whose client does what `plan` says for each.
local function setup(ids: { string }, plan: { [string]: any }): Setup
	local f = fixtures.new(nil)
	local text = runtime.readFile(f.brief)
	runtime.removeFile(f.brief)
	local dirs = planning.briefs(f.repo, f.layout)
	for _, id in ids do
		runtime.writeFile(`{dirs.queued}/{id}.md`, (string.gsub(text, "(\nid: )say%-hello", "%1" .. id)))
		-- Each a little older than the next, by its time as well as its name.
		runtime.sleep(0.01)
	end
	local file = `{f.base}/plan.json`
	plan.client, plan.unstarted = SCRIPTED, UNSTARTED
	runtime.writeFile(file, runtime.jsonEncode(plan))
	workspace.makeDirs(runtime :: any, `{file}.starts`)
	fixtures.launcher(f, {
		id = "fixture",
		command = { runtime.executable, "run", CLIENT, file, "{run}", "{prompt}" },
		spend = false,
		reader = READER,
	})
	local wf = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 120 } } },
		{ usd = 10, visits = 6 },
		{ "plan" }
	)
	return { f = f, runs = `{f.base}/runs`, plan = file, workflow = wf, queued = dirs.queued, active = dirs.active }
end

local function cleanup(s: Setup)
	for _, id in if runtime.isDir(s.runs) then runtime.listDir(s.runs) else {} do
		local dir = `{s.runs}/{id}`
		if runtime.isFile(`{dir}/run.json`) then
			local tree = workflow.read(dir).checkpoint.state.worktree
			if tree then
				pcall(workspace.removeWorktree, runtime :: any, tree, true)
			end
			local temp = `{runtime.tempDir()}/limen/{id}`
			if runtime.isDir(temp) then
				pcall(workspace.remove, runtime, temp)
			end
		end
	end
	pcall(workspace.remove, runtime, s.f.base)
end

local function argsOf(s: Setup, extra: { string }): { string }
	local argv = { "run", CHILD, s.f.root, s.runs, "run", "--target", "example", "--launcher", "fixture", "--backoff", "1" }
	table.move(extra, 1, #extra, #argv + 1, argv)
	return argv
end

local ENV = function(s: Setup): { [string]: string }
	return { LIMEN_PERSON = "", LIMEN_TEST_WORKFLOW = s.workflow }
end

-- A runner, its output gathered as it comes.
type Watch = { lines: { string }, done: boolean, code: number?, child: runtime.Child }

local function start(s: Setup, extra: { string }): Watch
	local child = runtime.spawn(runtime.executable, argsOf(s, extra), { env = ENV(s) })
	child:closeStdin()
	local watch: Watch = { lines = {}, done = false, child = child }
	runtime.defer(function()
		while true do
			local line = child:readLine()
			if line == nil then
				break
			end
			table.insert(watch.lines, line)
		end
		watch.code = child:wait().code
		watch.done = true
	end)
	return watch
end

-- Waits for `condition`, polling every 0.05s, up to `seconds`.
local function waitFor(condition: () -> boolean, seconds: number): boolean
	local deadline = runtime.now() + seconds
	while not condition() do
		if runtime.now() > deadline then
			return false
		end
		runtime.sleep(0.05)
	end
	return true
end

local function text(watch: Watch): string
	return table.concat(watch.lines, "\n")
end

local function count(haystack: string, needle: string): number
	local found, at = 0, 1
	while true do
		local hit = string.find(haystack, needle, at, true)
		if not hit then
			return found
		end
		found += 1
		at = hit + #needle
	end
end

-- The runs in the runs folder, by id.
local function runIds(s: Setup): { string }
	local out = {}
	for _, id in if runtime.isDir(s.runs) then runtime.listDir(s.runs) else {} do
		if runtime.isFile(`{s.runs}/{id}/run.json`) then
			table.insert(out, id)
		end
	end
	return out
end

-- The queue's file: the only one under runs/queues.
local function book(s: Setup): any
	for _, name in if runtime.isDir(`{s.runs}/queues`) then runtime.listDir(`{s.runs}/queues`) else {} do
		if string.match(name, "%.json$") then
			return runtime.jsonDecode(runtime.readFile(`{s.runs}/queues/{name}`))
		end
	end
	return nil
end

local function books(s: Setup): number
	local found = 0
	for _, name in if runtime.isDir(`{s.runs}/queues`) then runtime.listDir(`{s.runs}/queues`) else {} do
		if string.match(name, "%.json$") then
			found += 1
		end
	end
	return found
end

-- Each brief's run ids, from the queue's file, as `id=a,b` in order.
local function given(s: Setup): string
	local b = book(s)
	local out = {}
	for _, entry in if b then b.briefs else {} do
		table.insert(out, `{entry.id}={table.concat(entry.runs, ",")}`)
	end
	return table.concat(out, " ")
end

-- Whether every brief has exactly one run id, and they are all different.
local function oneEach(s: Setup, briefs: number): boolean
	local b = book(s)
	if not b or #b.briefs ~= briefs then
		return false
	end
	local seen = {}
	for _, entry in b.briefs do
		if #entry.runs ~= 1 or seen[entry.runs[1]] then
			return false
		end
		seen[entry.runs[1]] = true
	end
	return true
end

-- Each client start, by brief, as times.
local function starts(s: Setup): { [string]: { number } }
	local out: { [string]: { number } } = {}
	for _, name in runtime.listDir(`{s.plan}.starts`) do
		local id, at = string.match(name, "^(.-)%-(%d+%.%d+)$")
		if id then
			out[id] = out[id] or {}
			table.insert(out[id], tonumber(at) :: number)
		end
	end
	for _, times in out do
		table.sort(times)
	end
	return out
end

local function startCount(s: Setup): number
	local found = 0
	for _, times in starts(s) do
		found += #times
	end
	return found
end

-- How each run ended, as `status` and whether it integrated.
local function ends(s: Setup): { string }
	local out = {}
	for _, id in runIds(s) do
		local view = workflow.read(`{s.runs}/{id}`)
		local pins = view.run.pins :: any
		table.insert(out, `{view.checkpoint.status}{if pins.integrated then "+integrated" else ""}`)
	end
	return out
end

local function readLock(s: Setup): any
	local file = `{s.runs}/queue.lock`
	if not runtime.isFile(file) then
		return nil
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(file))
	return if ok then decoded else nil
end

-- Kills a process and everything it started, as a person would.
local function killTree(pid: number)
	if runtime.env("OS") == "Windows_NT" then
		runtime.run("taskkill", { "/PID", tostring(pid), "/T", "/F" })
	else
		runtime.run("pkill", { "-9", "-P", tostring(pid) })
		runtime.run("kill", { "-9", tostring(pid) })
	end
end

-- The pids of the children a lock holds.
local function childPids(lock: any): { number }
	local out = {}
	for _, held in if lock then lock.children else {} do
		local pid = if runtime.isFile(held.pidFile) then tonumber(string.match(runtime.readFile(held.pidFile), "%d+") or "") else nil
		if pid then
			table.insert(out, pid)
		end
	end
	return out
end

local function parallel(report: Report)
	local s = setup({ "a-first", "b-second", "c-third" }, { ["a-first"] = { wait = 0.5 }, ["b-second"] = { wait = 0.5 }, ["c-third"] = { wait = 0.5 } })
	local watch = start(s, { "--parallel", "2", "--policy", "chained", "--min-free", "0" })
	local most = 0
	waitFor(function()
		local lock = readLock(s)
		local held = 0
		for _ in if lock then lock.children else {} do
			held += 1
		end
		most = math.max(most, held)
		return watch.done
	end, 300)
	local ended = ends(s)
	report(
		watch.code == 0 and most == 2,
		"three briefs, --parallel 2: two children at once, never three",
		`exit {tostring(watch.code)}; at most {most} child(ren) in the lock`
	)
	report(
		#ended == 3 and table.concat(ended, " ") == "finished+integrated finished+integrated finished+integrated" and oneEach(s, 3),
		"all three reach their end, accepted, and each brief has exactly one run id",
		`{table.concat(ended, " ")}; {given(s)}`
	)
	report(
		string.find(text(watch), "3 accepted, 0 stopped, 0 waiting", 1, true) ~= nil and not runtime.isFile(`{s.runs}/queue.lock`),
		"the runner prints a line per brief and the counts, and leaves no lock",
		string.sub(text(watch), -400)
	)
	cleanup(s)
end

local function killed(report: Report)
	local s = setup({ "a-first", "b-second", "c-third" }, { ["a-first"] = { wait = 10 }, ["b-second"] = { wait = 10 } })
	local args = { "--parallel", "2", "--policy", "chained", "--min-free", "0" }
	local first = start(s, args)
	local opened = waitFor(function()
		return startCount(s) >= 2 and #childPids(readLock(s)) >= 2
	end, 120)
	local lock = readLock(s)
	local runner = lock.pid
	first.child:kill()
	-- The runner's children outlive it; these die too, as a machine that
	-- restarts takes them.
	for _, pid in childPids(lock) do
		killTree(pid)
	end
	waitFor(function()
		return runtime.alive(runner) == false
	end, 30)
	-- Clear test sleeps before resuming so the second runner finishes immediately.
	runtime.writeFile(s.plan, runtime.jsonEncode({ client = SCRIPTED, unstarted = UNSTARTED }))
	local before = given(s)
	local second = start(s, args)
	waitFor(function()
		return second.done
	end, 300)
	local out = text(second)
	report(
		opened and string.find(out, "taking over", 1, true) ~= nil and count(out, "resuming run") == 2 and count(out, ": starting") == 1,
		"killed with two runs open: started again, the runner takes the lock over, resumes both and starts the third",
		`before the kill {before}; {count(out, "resuming run")} resumed, {count(out, ": starting")} started`
	)
	local ended = ends(s)
	report(
		oneEach(s, 3) and #runIds(s) == 3 and books(s) == 1 and table.concat(ended, " ") == "finished+integrated finished+integrated finished+integrated",
		"no brief gets a second run id across both starts, one queue file holds them, and all three end accepted",
		`{given(s)}; {#runIds(s)} run(s); {books(s)} queue file(s); {table.concat(ended, " ")}`
	)
	cleanup(s)
end

local function alive(report: Report)
	local s = setup({ "a-first" }, { ["a-first"] = { wait = 2 } })
	local args = { "--parallel", "1", "--policy", "chained", "--min-free", "0" }
	local first = start(s, args)
	waitFor(function()
		return startCount(s) >= 1 and #childPids(readLock(s)) >= 1
	end, 120)
	local runner = readLock(s).pid
	first.child:kill()
	-- Its output stays open while the child that inherited it lives, so the
	-- runner's end is its process's.
	waitFor(function()
		return runtime.alive(runner) == false
	end, 30)
	local second = start(s, args)
	waitFor(function()
		return second.done
	end, 120)
	local out = text(second)
	local ran = runIds(s)
	local finished = waitFor(function()
		local id = runIds(s)[1]
		local status = if id then workflow.read(`{s.runs}/{id}`).checkpoint.status else nil
		return status == "finished" or status == "stopped"
	end, 180)
	report(
		string.find(out, "still works it, so it is left to it", 1, true) ~= nil
			and count(out, "resuming run") == 0
			and count(out, ": starting") == 0
			and #ran == 1
			and readLock(s) ~= nil,
		"a run whose limen run process an earlier runner started, still alive, is left to it, and the lock keeps it for the next runner",
		`{#ran} run(s); left {count(out, "so it is left to it")}, resumed {count(out, "resuming run")}, started {count(out, ": starting")}; lock {if readLock(s) then "kept" else "gone"}`
	)
	report(
		finished and table.concat(ends(s), " ") == "finished+integrated" and startCount(s) == 1,
		"the process left alone goes on with its runner gone and ends the run itself",
		table.concat(ends(s), " ")
	)
	cleanup(s)
end

local function locked(report: Report)
	local s = setup({ "a-first" }, { ["a-first"] = { wait = 5 } })
	local first = start(s, { "--parallel", "1", "--min-free", "0" })
	waitFor(function()
		return readLock(s) ~= nil
	end, 60)
	local holder = readLock(s)
	local refused = runtime.run(runtime.executable, argsOf(s, { "--parallel", "1", "--min-free", "0" }), { env = ENV(s) })
	report(
		refused.code == 2 and holder ~= nil and string.find(refused.stderr, `process {holder.pid}`, 1, true) ~= nil,
		"a second runner while the first holds the lock is refused, naming the first",
		(string.gsub(refused.stderr, "%s+$", ""))
	)
	local afterLock = readLock(s)
	first.child:kill()
	for _, pid in childPids(afterLock) do
		killTree(pid)
	end
	if holder then
		waitFor(function()
			return runtime.alive(holder.pid) == false
		end, 30)
	end

	-- A lock whose runner is gone.
	local t = setup({}, {})
	workspace.makeDirs(runtime :: any, t.runs)
	runtime.writeFile(`{t.runs}/queue.lock`, runtime.jsonEncode({ pid = 999999, queue = "earlier", started = "2026-01-01T00:00:00Z", children = {} }))
	local taken = runtime.run(runtime.executable, argsOf(t, { "--parallel", "1", "--min-free", "0" }), { env = ENV(t) })
	report(
		taken.code == 0
			and string.find(taken.stdout, "taking over", 1, true) ~= nil
			and runtime.isFile(`{t.runs}/queues/earlier.json`)
			and not runtime.isFile(`{t.runs}/queue.lock`),
		"a lock whose runner's process is gone is taken over, its queue's name kept",
		(string.gsub(taken.stdout .. taken.stderr, "%s+$", ""))
	)
	cleanup(s)
	cleanup(t)
end

local function retried(report: Report)
	local s = setup({ "a-first", "b-second" }, { ["a-first"] = { behaviour = "unstarted" } })
	local watch = start(s, { "--parallel", "1", "--policy", "chained", "--retries", "2", "--min-free", "0" })
	waitFor(function()
		return watch.done
	end, 300)
	local times: { number } = starts(s)["a-first"] or {}
	local gaps = {}
	for index = 2, #times do
		table.insert(gaps, string.format("%.1f", times[index] - times[index - 1]))
	end
	local out = text(watch)
	report(
		#times == 3
			and times[2] - times[1] >= 1
			and times[3] - times[2] >= 2
			and string.find(out, "after 1s, retry 1 of 2", 1, true) ~= nil
			and string.find(out, "after 2s, retry 2 of 2", 1, true) ~= nil,
		"a client that never starts is resumed --retries times, after a backoff of 1 then 2 seconds",
		`{#times} start(s); gaps {table.concat(gaps, ", ")}`
	)
	local b = book(s)
	local entry = if b then b.briefs[1] else nil
	local view = if entry and entry.runs[1] then workflow.read(`{s.runs}/{entry.runs[1]}`) else nil
	local stopped = view and view.checkpoint.stopped
	report(
		view ~= nil
			and view.checkpoint.status == "stopped"
			and stopped ~= nil
			and string.find(stopped.reason, "its client did not start, 3 time(s)", 1, true) ~= nil
			and #entry.runs == 1
			and runtime.isFile(`{s.queued}/a-first.md`),
		"then its run is stopped with the reason in its record, on one run id, and its brief is back in queued/",
		if stopped then `{stopped.at}: {stopped.reason}` else "not stopped"
	)
	local ended = ends(s)
	table.sort(ended)
	report(
		oneEach(s, 2) and table.concat(ended, " ") == "finished+integrated stopped",
		"the next brief still runs, and is accepted",
		`{given(s)}; {table.concat(ended, " ")}`
	)
	cleanup(s)
end

local function gated(report: Report)
	local s = setup({ "a-first" }, { ["a-first"] = { behaviour = "outside-owns" } })
	local watch = start(s, { "--parallel", "1", "--policy", "chained", "--min-free", "0" })
	waitFor(function()
		return watch.done
	end, 300)
	local out = text(watch)
	local ended = ends(s)
	report(
		startCount(s) == 1
			and count(out, "resuming run") == 0
			and oneEach(s, 1)
			and table.concat(ended, " ") == "finished"
			and runtime.isFile(`{s.queued}/a-first.md`)
			and string.find(out, "a-first: stopped", 1, true) ~= nil,
		"a run that fails a gate is not retried, and its brief, back in queued/, is not started again by the queue",
		`{startCount(s)} client start(s); {table.concat(ended, " ")}; {given(s)}`
	)
	cleanup(s)
end

local function restarted(report: Report)
	local s = setup({ "a-first", "b-second" }, { ["a-first"] = { behaviour = "outside-owns" }, ["b-second"] = { wait = 10 } })
	local args = { "--parallel", "2", "--policy", "chained", "--min-free", "0", "--queue", "again" }
	local first = start(s, args)
	-- The first brief's run fails a gate and its brief returns to queued/,
	-- while the second's client still works.
	local returned = waitFor(function()
		local b = book(s)
		local entry = if b then b.briefs[1] else nil
		if not (entry and entry.id == "a-first" and #entry.runs == 1 and runtime.isFile(`{s.queued}/a-first.md`)) then
			return false
		end
		local status = workflow.read(`{s.runs}/{entry.runs[1]}`).checkpoint.status
		return status ~= "running" and #childPids(readLock(s)) >= 1
	end, 180)
	local lock = readLock(s)
	local runner = lock.pid
	first.child:kill()
	for _, pid in childPids(lock) do
		killTree(pid)
	end
	waitFor(function()
		return runtime.alive(runner) == false
	end, 30)
	runtime.writeFile(s.plan, runtime.jsonEncode({ ["a-first"] = { behaviour = "outside-owns" }, client = SCRIPTED, unstarted = UNSTARTED }))
	local before = given(s)
	local second = start(s, args)
	waitFor(function()
		return second.done
	end, 300)
	local out = text(second)
	local times = starts(s)
	report(
		returned
			and #(times["a-first"] or {}) == 1
			and oneEach(s, 2)
			and #runIds(s) == 2
			and string.find(out, "a-first: starting", 1, true) == nil
			and runtime.isFile(`{s.queued}/a-first.md`),
		"a brief whose run stopped and came back to queued/ is not run again when the runner is killed and started with the same queue",
		`before the kill {before}; after {given(s)}; a-first's client started {#(times["a-first"] or {})} time(s); {#runIds(s)} run(s)`
	)
	cleanup(s)
end

local function floor(report: Report)
	local s = setup({ "a-first" }, {})
	local watch = start(s, { "--parallel", "1", "--min-free", "100000" })
	waitFor(function()
		local out = text(watch)
		return count(out, "under the floor of 100000 GB") + count(out, "cannot be measured") >= 1
	end, 30)
	-- Wait across several runner ticks to verify the message is not repeated.
	runtime.sleep(0.8)
	watch.child:kill()
	waitFor(function()
		return watch.done
	end, 30)
	local out = text(watch)
	local said = count(out, "under the floor of 100000 GB") + count(out, "cannot be measured")
	report(
		said == 1 and #runIds(s) == 0 and runtime.isFile(`{s.queued}/a-first.md`),
		"under the free-space floor nothing starts, and one line says why while it waits",
		`{said} line(s) saying why; {#runIds(s)} run(s); {out}`
	)
	cleanup(s)
end

local function waiting(report: Report)
	local s = setup({ "a-first" }, {})
	local watch = start(s, { "--parallel", "1", "--policy", "interactive", "--min-free", "0" })
	waitFor(function()
		return watch.done
	end, 300)
	local out = text(watch)
	local id = runIds(s)[1]
	local view = if id then workflow.read(`{s.runs}/{id}`) else nil
	report(
		watch.code == 0
			and view ~= nil
			and view.checkpoint.status == "awaiting"
			and view.awaiting ~= nil
			and view.awaiting.node == "review"
			and string.find(out, "a-first: waiting at review", 1, true) ~= nil
			and string.find(out, "0 accepted, 0 stopped, 1 waiting", 1, true) ~= nil,
		"under the interactive policy a run waiting at review is left waiting, and counted, and the runner ends",
		string.sub(out, -300)
	)
	cleanup(s)
end

local function claimed(report: Report)
	local f = fixtures.new(nil)
	local tools: any = runtime
	local won, why = planning.claim(tools, f.repo, f.layout, "say-hello")
	local lost, refused = planning.claim(tools, f.repo, f.layout, "say-hello")
	report(
		won ~= nil and lost == nil and string.find(refused or "", "another run has it", 1, true) ~= nil,
		"of two runs claiming one queued brief, the first rename wins and the second is refused",
		`{tostring(won or why)}; {tostring(refused)}`
	)
	workspace.remove(runtime, f.base)
end

return function(report: Report)
	claimed(report)
	if runtime.lacks.spawn then
		runtime.print(`skip  limen queue run: {runtime.name} cannot start a process and watch it, so this runs on Lune`)
		return
	end
	parallel(report)
	killed(report)
	alive(report)
	locked(report)
	retried(report)
	gated(report)
	restarted(report)
	floor(report)
	waiting(report)
end
