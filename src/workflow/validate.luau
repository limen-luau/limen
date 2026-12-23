--!strict
-- A workflow checked against its shape and its rules, before any node runs.

local check = require("@schema/check")
local plugs = require("@schema/plugs")
local runtime = require("@runtime")

local types = require("./types")

type Node = types.Node
type Workflow = types.Workflow
type NodeRecord = types.NodeRecord

local MAX_RETRIES = 2

local validate = {}

validate.MAX_RETRIES = MAX_RETRIES

-- The modes a run is driven in. Every mode but interactive resolves a
-- `human` node by the node's policy, so each needs one.
validate.MODES = { interactive = true, chained = true }

-- The conditions a policy may test, over the records of the run so far.
validate.CONDITIONS = {
	always = function(_records: { NodeRecord }): boolean
		return true
	end,
	-- Every node and every check passed as the record last says of it: a
	-- node by its latest visit, and a check by whichever came later, its own
	-- entry or the last attempt of a later visit of the node it judges. A node
	-- that failed and was then tried again counts as its latest visit went.
	["all-gates-passed"] = function(records: { NodeRecord }): boolean
		local passed: { [string]: boolean } = {}
		for _, record in records do
			passed[record.id] = record.status ~= "failed"
			for _, c in record.checks or {} do
				if c.attempt == record.attempts then
					passed[c.node] = c.ok
				end
			end
		end
		for _, ok in passed do
			if not ok then
				return false
			end
		end
		return true
	end,
} :: { [string]: (records: { NodeRecord }) -> boolean }

local Id = check.stringWhere(function(value: string): string?
	if not string.match(value, "^[a-z][a-z0-9%-]*$") then
		return "is not an id: use lowercase words joined by hyphens"
	end
	return nil
end)

local BudgetRecord = check.record({
	usd = { check = check.number(0) },
	turns = { check = check.number(1), optional = true },
	seconds = { check = check.number(1), optional = true },
})

-- A budget, or a whole `{a.b}` placeholder naming one in the run's state.
local function Budget(value: unknown, path: string, issues: { string })
	if typeof(value) == "string" then
		check.string("^{[%w_%.]+}$", "is not a budget: write { \"usd\": 1 }, with \"turns\" to cap its turns, or a placeholder such as {brief.budget}")(value, path, issues)
	else
		BudgetRecord(value, path, issues)
	end
end

-- What an agent node's sessions are given: the brief, the diff, earlier
-- sessions' transcripts, or a glob of the target's files.
local INPUT_NAMES = { brief = true, diff = true, transcripts = true }
local NodeInput = check.stringWhere(function(value: string): string?
	if INPUT_NAMES[value] then
		return nil
	end
	if string.find(value, "\\", 1, true) or string.match(value, "^/") or string.match(value, "^%a:") or string.find(value, "..", 1, true) then
		return "is not an input: name brief, diff or transcripts, or a relative glob of the target's files"
	end
	return nil
end)

local CommandRun = check.array(check.string(), true)

local function RunField(value: unknown, path: string, issues: { string })
	if typeof(value) == "table" then
		CommandRun(value, path, issues)
	else
		Id(value, path, issues)
	end
end

local NodeShape = check.record({
	id = { check = Id },
	kind = { check = check.string("^[a-z]+$") },
	run = { check = RunField, optional = true },
	claim = { check = check.string(), optional = true },
	next = { check = Id, optional = true },
	onFail = { check = Id, optional = true },
	retries = { check = check.number(0), optional = true },
	allowNoChange = { check = check.boolean(), optional = true },
	checks = { check = check.array(Id, true), optional = true },
	budget = { check = Budget, optional = true },
	role = { check = check.string(), optional = true },
	profile = { check = Id, optional = true },
	inputs = { check = check.array(NodeInput, true), optional = true },
	handoff = { check = check.record({ to = { check = Id }, schema = { check = Id } }), optional = true },
	receives = { check = check.array(Id, true), optional = true },
	history = { check = check.string("^none$", "is not a history: the one there is to give is none"), optional = true },
	question = { check = check.string(), optional = true },
	options = { check = check.array(Id, true), optional = true },
	on = { check = check.map(Id, Id, true), optional = true },
	policy = {
		check = check.map(
			Id,
			check.record({
				when = { check = check.string() },
				choose = { check = Id },
				["else"] = { check = Id },
			}),
			false
		),
		optional = true,
	},
})

local Shape = check.record({
	id = { check = Id },
	version = { check = check.string("^%d+%.%d+%.%d+$", "is not a version: use major.minor.patch") },
	description = { check = check.string(), optional = true },
	inputs = { check = check.map(check.string("^[%w_]+$"), check.string("^[a-z]+%??$")), optional = true },
	start = { check = Id },
	nodes = { check = check.array(NodeShape, true) },
	limits = {
		check = check.record({
			usd = { check = check.number(0), optional = true },
			visits = { check = check.number(1), optional = true },
		}),
		optional = true,
	},
	report = { check = Id, optional = true },
	finally = { check = Id, optional = true },
})

local INPUT_TYPES = { string = true, path = true, list = true }

-- Fields only some kinds may have.
local ONLY: { [string]: { [string]: boolean } } = {
	run = { deterministic = true, gate = true, agent = true },
	claim = { gate = true },
	next = { deterministic = true, gate = true, agent = true },
	onFail = { deterministic = true, gate = true, agent = true },
	retries = { agent = true },
	allowNoChange = { agent = true },
	checks = { agent = true },
	budget = { agent = true },
	inputs = { agent = true },
	question = { human = true },
	options = { human = true },
	on = { human = true },
	policy = { human = true },
}

-- The nodes `id` leads to: through `next`, `onFail`, each `on` answer and each check.
local function edges(node: Node, withChecks: boolean): { string }
	local out = {}
	if node.next then
		table.insert(out, node.next)
	end
	if node.onFail then
		table.insert(out, node.onFail)
	end
	for _, target in node.on or {} do
		table.insert(out, target)
	end
	if withChecks then
		for _, name in node.checks or {} do
			table.insert(out, name)
		end
	end
	return out
end

local function reach(byId: { [string]: Node }, from: string, withChecks: boolean): { [string]: boolean }
	local seen: { [string]: boolean } = {}
	local queue = { from }
	while #queue > 0 do
		local id = table.remove(queue, 1) :: string
		local node = byId[id]
		if node and not seen[id] then
			seen[id] = true
			for _, target in edges(node, withChecks) do
				table.insert(queue, target)
			end
		end
	end
	return seen
end

-- Whether `from` leads to `to` through `next`, `onFail` and `on` edges.
function validate.reaches(byId: { [string]: Node }, from: string, to: string): boolean
	return reach(byId, from, false)[to] == true
end

-- A node on a cycle of `next` and `on` edges, or nil.
local function cycle(byId: { [string]: Node }): string?
	for id in byId do
		for _, target in edges(byId[id], false) do
			if reach(byId, target, false)[id] then
				return id
			end
		end
	end
	return nil
end

-- A workflow, checked against its shape and its rules. Given implementations,
-- every node must name one of its kind; given a root, every handoff's schema
-- must exist under it.
function validate.workflow(value: unknown, implementations: types.Implementations?, root: string?): (Workflow?, { string })
	local issues: { string } = {}
	Shape(value, "workflow", issues)
	if #issues > 0 then
		return nil, issues
	end
	local wf = value :: Workflow
	local function issue(path: string, message: string)
		table.insert(issues, `{path}: {message}`)
	end
	for name, kind in wf.inputs or {} do
		if not INPUT_TYPES[(string.gsub(kind, "%?$", ""))] then
			issue(`workflow.inputs.{name}`, `is "{kind}"; an input is a string, path or list, with ? when it may be left out`)
		end
	end

	local byId: { [string]: Node } = {}
	local at: { [string]: string } = {}
	for index, node in wf.nodes do
		local path = `workflow.nodes[{index}]`
		if byId[node.id] then
			issue(`{path}.id`, `two nodes are called {node.id}`)
		end
		byId[node.id], at[node.id] = node, path
	end
	if not byId[wf.start] then
		issue("workflow.start", `no node is called {wf.start}`)
	end

	local checkedBy: { [string]: string } = {}
	for _, node in wf.nodes do
		local path = at[node.id]
		local kind = node.kind
		if kind ~= "deterministic" and kind ~= "agent" and kind ~= "gate" and kind ~= "human" then
			issue(`{path}.kind`, `is "{kind}"; a node is deterministic, agent, gate or human`)
			continue
		end
		for field, kinds in ONLY do
			if (node :: any)[field] ~= nil and not kinds[kind] then
				issue(`{path}.{field}`, `a {kind} node has no {field}`)
			end
		end
		if kind ~= "human" and node.run == nil then
			issue(`{path}.run`, `a {kind} node names the implementation it runs`)
		end
		if typeof(node.run) == "table" and kind ~= "gate" then
			issue(`{path}.run`, `a {kind} node names a registered implementation; only a gate node may run a command list`)
		elseif typeof(node.run) == "table" and kind == "gate" then
			for _, problem in plugs.validate("workflow", node.run :: { string }, `{path}.run`) do
				table.insert(issues, problem)
			end
		end
		if node.next and not byId[node.next] then
			issue(`{path}.next`, `no node is called {node.next}`)
		end
		if node.onFail and not byId[node.onFail] then
			issue(`{path}.onFail`, `no node is called {node.onFail}`)
		end
		if kind == "agent" then
			local retries = node.retries or 0
			if retries ~= math.floor(retries) or retries > MAX_RETRIES then
				issue(`{path}.retries`, `is {retries}; an agent node retries at most {MAX_RETRIES} times`)
			end
		end
		if implementations and typeof(node.run) == "string" then
			local registered = (implementations :: any)[kind]
			if registered and registered[node.run] == nil then
				issue(`{path}.run`, `no {kind} implementation is called {node.run}`)
			end
		end
		for position, name in node.checks or {} do
			local target = byId[name]
			local where = `{path}.checks[{position}]`
			if not target then
				issue(where, `no node is called {name}`)
			elseif target.kind ~= "gate" and target.kind ~= "deterministic" then
				issue(where, `{name} is a {target.kind} node; a check is a gate or deterministic node`)
			elseif checkedBy[name] then
				issue(where, `{name} already checks {checkedBy[name]}`)
			end
			checkedBy[name] = checkedBy[name] or node.id
		end
		if kind == "human" then
			local options: { [string]: boolean } = {}
			for _, option in node.options or {} do
				options[option] = true
			end
			if node.question == nil then
				issue(`{path}.question`, "a human node asks a question")
			end
			if node.options == nil then
				issue(`{path}.options`, "a human node lists the answers it takes")
			end
			for _, option in node.options or {} do
				if not (node.on and node.on[option]) then
					issue(`{path}.on.{option}`, `the answer {option} leads nowhere: name the node it goes to`)
				end
			end
			for option, target in node.on or {} do
				if not options[option] then
					issue(`{path}.on.{option}`, `{option} is not one of the node's options`)
				elseif not byId[target] then
					issue(`{path}.on.{option}`, `no node is called {target}`)
				end
			end
			for mode in validate.MODES do
				if mode ~= "interactive" and not (node.policy and node.policy[mode]) then
					issue(`{path}.policy.{mode}`, `a human node says how a {mode} run answers it`)
				end
			end
			for mode, rule in node.policy or {} do
				local where = `{path}.policy.{mode}`
				if not validate.MODES[mode] or mode == "interactive" then
					issue(where, `{mode} is not a mode a policy answers in`)
				end
				if not validate.CONDITIONS[rule.when] then
					issue(`{where}.when`, `no condition is called {rule.when}`)
				end
				for _, field in { "choose", "else" } do
					if not options[rule[field]] then
						issue(`{where}.{field}`, `{rule[field]} is not one of the node's options`)
					end
				end
			end
		end
		if node.handoff then
			local receiver = byId[node.handoff.to]
			if not receiver then
				issue(`{path}.handoff.to`, `no node is called {node.handoff.to}`)
			else
				if not table.find(receiver.receives or {}, node.id) then
					issue(`{path}.handoff.to`, `{receiver.id} does not list {node.id} in its receives`)
				end
				local later = false
				for _, target in edges(node, false) do
					later = later or reach(byId, target, false)[receiver.id] == true
				end
				if not later then
					issue(`{path}.handoff.to`, `{receiver.id} does not come after {node.id}`)
				end
			end
			if root and not runtime.isFile(`{root}/schemas/handoffs/{node.handoff.schema}.json`) then
				issue(`{path}.handoff.schema`, `schemas/handoffs/{node.handoff.schema}.json does not exist`)
			end
		end
		for position, sender in node.receives or {} do
			local from = byId[sender]
			if not (from and from.handoff and from.handoff.to == node.id) then
				issue(`{path}.receives[{position}]`, `{sender} hands nothing to {node.id}`)
			end
		end
	end

	if wf.finally and not byId[wf.finally] then
		issue("workflow.finally", `no node is called {wf.finally}`)
	end
	if byId[wf.start] then
		-- A stopped run reaches the `finally` node from wherever it stopped.
		local reached = reach(byId, wf.start, true)
		if wf.finally and byId[wf.finally] then
			for id in reach(byId, wf.finally, true) do
				reached[id] = true
			end
		end
		for _, node in wf.nodes do
			if not reached[node.id] then
				issue(`{at[node.id]}.id`, `{node.id} cannot be reached from {wf.start}`)
			end
		end
	end
	local looped = cycle(byId)
	if looped and not (wf.limits and wf.limits.visits) then
		issue("workflow.limits.visits", `{looped} is on a cycle, so the workflow must cap how often a node is visited`)
	end
	if wf.report and implementations and implementations.report[wf.report] == nil then
		issue("workflow.report", `no report renderer is called {wf.report}`)
	end
	if #issues > 0 then
		return nil, issues
	end
	return wf, issues
end

return table.freeze(validate)
