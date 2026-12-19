--!strict
-- Node implementations for the engine's fixture workflows. None starts a
-- session: the agent nodes are stand-ins that record what they were given.

local harness = require("@harness")
local runtime = require("@runtime")
local workflow = require("@workflow")

type D = workflow.DeterministicContext
type A = workflow.AgentContext
type Result = workflow.Result

local nodes = {}

-- A harness that is never started: the stand-in agents do not call it.
nodes.STUB = {
	id = "stub",
	identity = function()
		return { harness = "stub", version = "0.0.0" }
	end,
	upward = {},
	userConfig = function()
		return nil
	end,
	fileTools = {},
	programs = {},
	confinement = {},
	start = function(): harness.Session
		error("the stub harness is never started")
	end,
} :: harness.Harness

-- Adds a line to the run's ran.txt, which a test reads to see what ran.
local function ran(ctx: D, id: string)
	local file = `{ctx.run.dir}/ran.txt`
	local before = if ctx.tools.isFile(file) then ctx.tools.readFile(file) else ""
	ctx.tools.writeFile(file, before .. id .. "\n")
end

local FACTS = {
	behavior = "Storage keeps each applet's values in one file and writes it whole on every set.",
	interfaces = { { name = "Storage:Set", signature = "(key: string, value: string) -> ()" } },
	constraints = { "About 5 MB per applet." },
	decisions = { { decision = "One file per applet", reason = "A crash leaves the last whole file." } },
	open = {},
}

local DETERMINISTIC: { [string]: (ctx: D) -> Result } = {
	-- A hash no rerun could repeat, so a resumed run that kept it did not rerun it.
	hash = function(ctx: D): Result
		ran(ctx, ctx.node.id)
		ctx.state.hash = ctx.tools.sha256(tostring(os.clock()) .. tostring(math.random()))
		return { ok = true, summary = `hashed {ctx.state.hash}` }
	end,
	count = function(ctx: D): Result
		ran(ctx, ctx.node.id)
		return { ok = true, summary = "counted" }
	end,
	-- Ends the process the first time it runs in a run, as a crash would.
	crash = function(ctx: D): Result
		local marker = `{ctx.run.dir}/crashed`
		if not ctx.tools.isFile(marker) then
			ctx.tools.writeFile(marker, "")
			runtime.exit(3)
		end
		ran(ctx, ctx.node.id)
		return { ok = true, summary = "did not crash this time" }
	end,
	condense = function(ctx: D): Result
		local facts = table.clone(FACTS)
		if ctx.inputs.malformed then
			facts.behavior = nil :: any
		end
		return { ok = true, summary = "condensed", handoff = facts }
	end,
	aside = function(_ctx: D): Result
		return { ok = true, summary = "set aside", handoff = { behavior = "not for document", interfaces = {}, constraints = {}, decisions = {}, open = {} } }
	end,
	noise = function(ctx: D): Result
		ctx.state.secret = "only in the shared state"
		return { ok = true, summary = "made noise" }
	end,
}

local GATE: { [string]: (ctx: D) -> Result } = {
	judge = function(ctx: D): Result
		if ctx.state.drafted then
			return { ok = true, summary = "the draft is there" }
		end
		return { ok = false, summary = "no draft", feedback = { "Write the draft." } }
	end,
}

local AGENT: { [string]: (ctx: A) -> Result } = {
	draft = function(ctx: A): Result
		ctx.state.drafted = true
		return { ok = true, summary = "drafted" }
	end,
	-- Spends exactly its budget.
	spend = function(ctx: A): Result
		local usd = if ctx.node.budget then ctx.node.budget.usd else 0
		return { ok = true, summary = string.format("spent $%.2f", usd), cost = usd }
	end,
	-- Records what it was given: the names of its handoffs and state, and how
	-- much history.
	document = function(ctx: A): Result
		local handoffs, state = {}, {}
		for name in ctx.handoffs do
			table.insert(handoffs, name)
		end
		for name in ctx.state do
			table.insert(state, name)
		end
		table.sort(handoffs)
		table.sort(state)
		ctx.state.seen = { handoffs = handoffs, state = state, history = #ctx.history, given = ctx.handoffs.condense }
		return { ok = true, summary = "documented" }
	end,
}

function nodes.register(implementations: workflow.Implementations)
	for name, fn in DETERMINISTIC do
		workflow.register(implementations, "deterministic", name, fn)
	end
	for name, fn in GATE do
		workflow.register(implementations, "gate", name, fn)
	end
	for name, fn in AGENT do
		workflow.register(implementations, "agent", name, fn)
	end
end

nodes.FACTS = FACTS

return table.freeze(nodes)
