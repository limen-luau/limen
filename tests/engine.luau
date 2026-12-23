--!strict
-- The engine's routes and pins: a node's final failure goes to its `onFail`
-- node; a run that stops goes through the workflow's `finally` node, whether a
-- failure or a limit stopped it; pins a node returns are in run.json; no agent
-- attempt starts that could pass the run's ceiling; and a node's role is
-- filled from the run's state. Run from tests/run.

local runtime = require("@runtime")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function scratch(): string
	local dir = `{runtime.tempDir()}/limen-tests-engine-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	runtime.makeDir(dir)
	return dir
end

local function run(wf: { [string]: any }, fixture: { [string]: { [string]: any } }): workflow.View
	local registry = workflow.implementations()
	for kind, fns in fixture do
		for name, fn in fns do
			workflow.register(registry, kind :: any, name, fn)
		end
	end
	local runs = scratch()
	local file = `{runs}/workflow.json`
	runtime.writeFile(file, runtime.jsonEncode(wf))
	local created = workflow.create({ file = file, root = ROOT, runs = runs, inputs = {}, implementations = registry })
	local view = workflow.resume({ dir = created.dir, implementations = registry }) :: workflow.View
	for _ = 1, 20 do
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		view = workflow.resume({ dir = created.dir, closing = { by = "runner" }, implementations = registry }) :: workflow.View
	end
	-- Read again from disk, as a later process would.
	return workflow.read(created.dir)
end

local function sequence(view: workflow.View): string
	local ids = {}
	for _, record in view.records do
		table.insert(ids, `{record.id}:{record.status}`)
	end
	return table.concat(ids, " ")
end

local function pass(): workflow.Result
	return { ok = true, summary = "passed" }
end

local function fail(): workflow.Result
	return { ok = false, summary = "failed" }
end

return function(report: Report)
	-- onFail: the failure is recorded, and the run goes on to the named node.
	local routed = run({
		id = "test",
		version = "0.1.0",
		start = "work",
		nodes = {
			{ id = "work", kind = "deterministic", run = "fail", next = "after", onFail = "review" },
			{ id = "after", kind = "deterministic", run = "pass" },
			{ id = "review", kind = "deterministic", run = "pass" },
		},
	}, { deterministic = { fail = fail, pass = pass } })
	report(
		sequence(routed) == "work:failed review:passed" and routed.checkpoint.status == "finished",
		"a node that fails goes on to its onFail node, and the failure stays in the record",
		`{sequence(routed)}; {routed.checkpoint.status}`
	)

	-- finally: a failure with no onFail stops the run through the finally node.
	local closing = {
		id = "test",
		version = "0.1.0",
		start = "work",
		finally = "record",
		nodes = {
			{ id = "work", kind = "deterministic", run = "fail", next = "after" },
			{ id = "after", kind = "deterministic", run = "pass", next = "record" },
			{ id = "record", kind = "deterministic", run = "pass" },
		},
	}
	local closed = run(closing, { deterministic = { fail = fail, pass = pass } })
	report(
		sequence(closed) == "work:failed record:passed" and closed.checkpoint.status == "stopped" and (closed.checkpoint.stopped :: any).at == "work",
		"a failure with no onFail stops the run, through its finally node",
		`{sequence(closed)}; {closed.checkpoint.status} at {tostring((closed.checkpoint.stopped or {} :: any).at)}`
	)
	-- A limit stops it the same way, and the finally visit is not itself refused.
	local looped = run({
		id = "test",
		version = "0.1.0",
		start = "again",
		finally = "record",
		limits = { visits = 2 },
		nodes = {
			{ id = "again", kind = "deterministic", run = "pass", next = "record" },
			{ id = "record", kind = "deterministic", run = "repeat" },
		},
	}, {
		deterministic = {
			pass = pass,
			["repeat"] = function(ctx: workflow.DeterministicContext): workflow.Result
				return { ok = true, summary = "recorded" }
			end,
		},
	})
	report(
		sequence(looped) == "again:passed record:passed" and looped.checkpoint.status == "finished",
		"a run that reaches its finally node on its way ends there as finished",
		`{sequence(looped)}; {looped.checkpoint.status}`
	)
	local limited = run({
		id = "test",
		version = "0.1.0",
		start = "again",
		finally = "record",
		limits = { visits = 2 },
		nodes = {
			{ id = "again", kind = "deterministic", run = "pass", next = "again" },
			{ id = "record", kind = "deterministic", run = "pass" },
		},
	}, { deterministic = { pass = pass } })
	report(
		sequence(limited) == "again:passed again:passed record:passed" and limited.checkpoint.status == "stopped",
		"a run stopped by its visit limit goes through its finally node too",
		`{sequence(limited)}; {limited.checkpoint.status}: {tostring((limited.checkpoint.stopped or {} :: any).reason)}`
	)

	-- Pins: what a node returns as pins is in run.json, read from disk.
	local pinned = run({
		id = "test",
		version = "0.1.0",
		start = "hash",
		nodes = { { id = "hash", kind = "deterministic", run = "hash" } },
	}, {
		deterministic = {
			hash = function(): workflow.Result
				return { ok = true, summary = "hashed", pins = { hash = "abc123" } }
			end,
		},
	})
	local stored = runtime.jsonDecode(runtime.readFile(`{pinned.dir}/run.json`)) :: any
	report(
		stored.pins ~= nil and stored.pins.hash == "abc123" and not runtime.isFile(`{pinned.dir}/run.json.tmp`),
		"pins a node returns are merged into run.json",
		runtime.jsonEncode(stored.pins or {})
	)

	-- The ceiling, before every attempt: two attempts of $0.40 fit under $1,
	-- and the third would not start.
	local attempts = 0
	local spent = run({
		id = "test",
		version = "0.1.0",
		start = "spend",
		limits = { usd = 1 },
		nodes = { { id = "spend", kind = "agent", run = "spend", retries = 2, budget = { usd = 0.4, turns = 1 } } },
	}, {
		agent = {
			spend = {
				open = function(ctx: workflow.AgentContext): workflow.Opened
					attempts = ctx.attempt
					return { ok = true, packet = { attempt = ctx.attempt }, workspace = ctx.run.dir }
				end,
				render = function(packet: { [string]: any }): string
					return `attempt {packet.attempt}\n`
				end,
				close = function(_ctx: workflow.AgentContext): workflow.Result
					return { ok = false, summary = "spent and failed", cost = 0.4 }
				end,
			} :: workflow.Pulled,
		},
	})
	local record = spent.records[1]
	report(
		attempts == 2 and record ~= nil and record.attempts == 2 and string.find(record.summary, "stopped before attempt 3", 1, true) ~= nil,
		"no agent attempt starts that could take the run past limits.usd",
		if record then `{attempts} attempt(s); {record.summary}` else "no record"
	)

	-- A role of "{brief.role}" is filled from the run's state.
	local seenRole: string? = nil
	local filled = run({
		id = "test",
		version = "0.1.0",
		start = "brief",
		nodes = {
			{ id = "brief", kind = "deterministic", run = "brief", next = "work" },
			{ id = "work", kind = "deterministic", run = "work", role = "{brief.role}" },
		},
	}, {
		deterministic = {
			brief = function(ctx: workflow.DeterministicContext): workflow.Result
				ctx.state.brief = { role = "engine-engineer" }
				return { ok = true, summary = "briefed" }
			end,
			work = function(ctx: workflow.DeterministicContext): workflow.Result
				seenRole = ctx.node.role
				return { ok = true, summary = "worked" }
			end,
		},
	})
	report(filled.checkpoint.status == "finished" and seenRole == "engine-engineer", "a node's role of {brief.role} is filled from the run's state", tostring(seenRole))
end
