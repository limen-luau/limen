--!strict
-- `limen queue summary` on fixture runs a queue file names, written by hand:
--
-- - one run accepted, one stopped, one waiting at review, one waiting on a
--   client: the counts are 1, 1, 1 and 1 otherwise, and the total is the sum
--   of the costs the runs' checkpoints hold;
-- - the stopped run's client reported no cost, so it is named as having none
--   recorded; the waiting run's client is one whose launcher says it spends
--   nothing, so it is not; nor is the attempt still waiting on its client;
-- - the stopped run answered one of its brief's two flags, so the other is
--   listed as unanswered;
-- - with no queue named, the one started last is summarized;
-- - changing one run's record changes the summary.
--
-- Run from tests/run. The printed summary is read through a process of its
-- own, as limen prints it.

local runtime = require("@runtime")
local summary = require("@queue/summary")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local CHILD = `{ROOT}/tests/queue-child.luau`

local function write(path: string, value: any)
	workspace.makeDirs(runtime :: any, string.match(path, "^(.*)/[^/]+$") :: string)
	runtime.writeFile(path, runtime.jsonEncode(value) .. "\n")
end

local FLAGS = "- Every caller of the old name.\n- Anything in `docs/` that would need to change."

-- A run directory: its checkpoint, the implement visit it recorded, and
-- what it waits on.
local function run(runs: string, id: string, fields: { [string]: any })
	local dir = `{runs}/{id}`
	write(`{dir}/run.json`, {
		id = id,
		workflow = { id = "sprint", nodes = runtime.jsonArray({}) },
		name = "sprint@0.5.0",
		file = "workflows/sprint.json",
		root = ROOT,
		inputs = { brief = `{runs}/briefs/{id}.md` },
		policy = "chained",
		runtime = "lune",
		started = "2026-12-15T00:00:00Z",
		pins = fields.pins or {},
	})
	write(`{dir}/state.json`, {
		status = fields.status,
		sequence = 1,
		visits = { implement = 1 },
		cost = fields.cost,
		state = { brief = { id = id, sections = { Flag = fields.flag or "" } } },
		handoffs = {},
		checked = {},
		stopped = fields.stopped,
		working = fields.working,
	})
	write(`{dir}/nodes/1-implement.json`, {
		n = 1,
		id = "implement",
		kind = "agent",
		status = "passed",
		summary = "worked",
		seconds = 1,
		checks = fields.checks or runtime.jsonArray({}),
		details = { packets = { { attempt = 1, sha256 = "0" } }, sessions = fields.sessions, unpriced = fields.unpriced },
	})
	if fields.awaiting then
		write(`{dir}/awaiting.json`, fields.awaiting)
	end
end

local function answered(numbers: { number }): { any }
	local flags = {}
	for _, number in numbers do
		table.insert(flags, { flag = number, text = "", found = "found it", evidence = "src/a.luau:1" })
	end
	return { { attempt = 1, node = "plan", ok = #numbers == 2, summary = "", details = { flags = flags } } }
end

local function child(root: string, runs: string, args: { string }): runtime.RunResult
	local argv = { "run", CHILD, root, runs }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv)
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

return function(report: Report)
	local base = `{runtime.tempDir()}/limen-summary-{os.time()}-{math.random(1, 1e6)}`
	local runs = `{base}/runs`
	run(runs, "r-accepted", {
		status = "finished",
		cost = 0.25,
		pins = { integrated = { strategy = "fast-forward" } },
		flag = FLAGS,
		sessions = { { launcher = "priced", attempt = 1, cost = 0.25 } },
		checks = answered({ 1, 2 }),
	})
	run(runs, "r-stopped", {
		status = "stopped",
		cost = 0.5,
		stopped = { at = "review", reason = "the chained policy stopped it" },
		flag = FLAGS,
		sessions = { { launcher = "quiet", attempt = 1 } },
		checks = answered({ 1 }),
	})
	run(runs, "r-waiting", {
		status = "awaiting",
		cost = 0,
		awaiting = { node = "review", question = "Accept the change?", options = { "accept", "stop" } },
		sessions = { { launcher = "free", attempt = 1, free = true } },
	})
	run(runs, "r-client", {
		status = "awaiting",
		cost = 0,
		awaiting = { node = "implement", kind = "agent", attempt = 2, workspace = base },
		sessions = { { launcher = "free", attempt = 1, free = true } },
		working = {
			node = "implement",
			attempt = 2,
			opened = true,
			packets = { { attempt = 2, sha256 = "1" } },
			feedback = runtime.jsonArray({}),
			checks = runtime.jsonArray({}),
			last = {},
			cost = 0,
			sessions = runtime.jsonArray({}),
			began = 0,
		},
	})
	local function entry(id: string): any
		return { target = "example", id = id, brief = `{runs}/briefs/{id}.md`, runs = { `r-{id}` }, tries = 0 }
	end
	write(`{runs}/queues/older.json`, { name = "older", started = "2026-12-14T00:00:00Z", launcher = "x", targets = { "example" }, briefs = { entry("accepted") } })
	write(`{runs}/queues/soak.json`, {
		name = "soak",
		started = "2026-12-15T00:00:00Z",
		launcher = "x",
		targets = { "example" },
		briefs = { entry("accepted"), entry("stopped"), entry("waiting"), entry("client") },
	})

	local book = runtime.jsonDecode(runtime.readFile(`{runs}/queues/soak.json`)) :: any
	local data = summary.of(book, runs)
	local sum = 0
	for _, id in { "r-accepted", "r-stopped", "r-waiting", "r-client" } do
		sum += (runtime.jsonDecode(runtime.readFile(`{runs}/{id}/state.json`)) :: any).cost
	end
	local c = data.counts
	report(
		c.accepted == 1 and c.stopped == 1 and c.waiting == 1 and c.otherwise == 1 and math.abs(data.cost - sum) < 1e-9,
		"the counts and the total equal what the run records say",
		string.format("%d accepted, %d stopped, %d waiting, %d otherwise; $%.4f against $%.4f", c.accepted, c.stopped, c.waiting, c.otherwise, data.cost, sum)
	)

	local unpriced, unanswered = {}, {}
	for _, brief in data.briefs do
		for _, run_ in brief.unpriced do
			table.insert(unpriced, `{run_.run}: {table.concat(run_.attempts, ", ")}`)
		end
		for _, flag in brief.unanswered do
			table.insert(unanswered, `{brief.id} {flag.number}`)
		end
	end
	report(
		table.concat(unpriced, "; ") == "r-stopped: implement attempt 1",
		"a client that reported no cost is named; one whose launcher spends nothing, and an attempt still waiting, are not",
		table.concat(unpriced, "; ")
	)
	report(table.concat(unanswered, "; ") == "stopped 2", "the flag a run left unanswered is listed by its brief", table.concat(unanswered, "; "))

	local printed = child(base, runs, { "summary" })
	local out = printed.stdout
	report(
		printed.ok
			and string.find(out, "queue soak:", 1, true) ~= nil
			and string.find(out, "\naccepted: 1\n  example accepted: accepted", 1, true) ~= nil
			and string.find(out, "cost: $0.7500 over 4 brief(s)", 1, true) ~= nil
			and string.find(out, "  run r-stopped (example stopped): implement attempt 1", 1, true) ~= nil
			and string.find(out, "  example stopped, flag 2: Anything in `docs/` that would need to change.", 1, true) ~= nil
			and string.find(out, "1 accepted, 1 stopped, 1 waiting, 1 otherwise", 1, true) ~= nil,
		"limen queue summary, given no queue, prints the latest queue's counts, cost, the run with no cost recorded, and the unanswered flag",
		trim(out .. printed.stderr)
	)

	-- One record changed: the waiting run is stopped and cost a dollar.
	local state = runtime.jsonDecode(runtime.readFile(`{runs}/r-waiting/state.json`)) :: any
	state.status, state.cost, state.stopped = "stopped", 1, { at = "review", reason = "stopped by hand" }
	write(`{runs}/r-waiting/state.json`, state)
	runtime.removeFile(`{runs}/r-waiting/awaiting.json`)
	local again = child(base, runs, { "summary", "soak" })
	report(
		again.ok and string.find(again.stdout, "cost: $1.7500", 1, true) ~= nil and string.find(again.stdout, "1 accepted, 2 stopped, 0 waiting, 1 otherwise", 1, true) ~= nil,
		"changing one run's record changes the summary",
		trim(string.match(again.stdout, "cost: [^\n]*") or again.stdout .. again.stderr)
	)

	local older = child(base, runs, { "summary", "older" })
	local missing = child(base, runs, { "summary", "nope" })
	report(
		older.ok and string.find(older.stdout, "1 accepted, 0 stopped, 0 waiting, 0 otherwise", 1, true) ~= nil and missing.code == 2,
		"a queue named is summarized, and one that never ran is refused",
		trim(missing.stderr)
	)
	pcall(workspace.remove, runtime, base)
end
