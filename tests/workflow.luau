--!strict
-- The workflow engine: a node is deterministic, an agent, a gate or a human
-- question; a deterministic or gate node cannot reach a harness; an agent node
-- retries at most twice; a failing node stops the run; a run is checkpointed
-- in its directory after every node, resumes from it in a fresh process, waits
-- on a person or answers by policy, stays within its limits, and hands a
-- receiver only what it declares. Run from tests/run.

local harness = require("@harness")
local imports = require("@imports")
local nodes = require("./fixtures/workflows/nodes")
local runtime = require("@runtime")
local work = require("@work")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local FIXTURES = "tests/fixtures/steps/deterministic"
local WORKFLOWS = "tests/fixtures/workflows"

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function node(id: string, kind: string, extra: { [string]: any }?): { [string]: any }
	local n: { [string]: any } = { id = id, kind = kind }
	if kind ~= "human" then
		n.run = id
	end
	for key, value in extra or {} do
		n[key] = value
	end
	return n
end

-- A workflow of `list`, each node leading to the next unless it says otherwise.
local function shape(list: { any }, extra: { [string]: any }?): { [string]: any }
	for index, n in list do
		if n.kind ~= "human" and n.next == nil and list[index + 1] then
			n.next = list[index + 1].id
		end
	end
	local wf: { [string]: any } = { id = "test", version = "0.1.0", start = list[1].id, nodes = list }
	for key, value in extra or {} do
		wf[key] = value
	end
	return wf
end

local function names(issues: { string }, field: string): boolean
	for _, issue in issues do
		if string.find(issue, field, 1, true) then
			return true
		end
	end
	return false
end

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	runtime.makeDir(dir)
	return dir
end

local function implementations(fixture: { [string]: { [string]: any } }?): workflow.Implementations
	local registry = workflow.implementations()
	for kind, fns in fixture or {} do
		for name, fn in fns do
			workflow.register(registry, kind :: any, name, fn)
		end
	end
	return registry
end

-- Runs a workflow in this process, from a file, into its own runs directory,
-- driving any pulled agent attempts to completion.
local function run(wf: { [string]: any } | string, registry: workflow.Implementations, options: { [string]: any }?): workflow.View
	local runs = scratch("runs")
	local file = if typeof(wf) == "string" then wf else `{runs}/workflow.json`
	if typeof(wf) ~= "string" then
		runtime.writeFile(file, runtime.jsonEncode(wf))
	end
	local o: { [string]: any } = options or {}
	local created = workflow.create({
		file = file,
		root = ROOT,
		runs = runs,
		inputs = o.inputs or {},
		policy = o.policy,
		implementations = registry,
	})
	local view = workflow.resume({ dir = created.dir, implementations = registry }) :: workflow.View
	for _ = 1, 20 do
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		view = workflow.resume({ dir = created.dir, closing = { by = "runner" }, implementations = registry }) :: workflow.View
	end
	return view
end

-- `limen run` in a process of its own.
local function child(runs: string, args: { string }): runtime.RunResult
	local argv = { "run", "tests/workflow-child.luau", runs }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "" } })
end

local function onlyRun(runs: string): string
	for _, name in runtime.listDir(runs) do
		if runtime.isFile(`{runs}/{name}/run.json`) then
			return name
		end
	end
	return "none"
end

local function recordOf(view: workflow.View, id: string): workflow.NodeRecord?
	for _, record in view.records do
		if record.id == id then
			return record
		end
	end
	return nil
end

return function(report: Report)
	-- The real workflow validates against the real implementations.
	local workRegistry = workflow.implementations()
	work.register(workRegistry)
	do
		local wf, issues = workflow.load("workflows/sprint.json", workRegistry, ROOT)
		report(wf ~= nil, "workflows/sprint.json validates, naming only implementations that exist", table.concat(issues, "; "))
	end
	local fixtureRegistry = workflow.implementations()
	nodes.register(fixtureRegistry)
	for _, name in { "resume", "review", "handoff", "budget" } do
		local wf, issues = workflow.load(`{WORKFLOWS}/{name}.json`, fixtureRegistry, ROOT)
		report(wf ~= nil, `{WORKFLOWS}/{name}.json validates`, table.concat(issues, "; "))
	end

	-- Every rule of the declaration fails on a workflow breaking it.
	local human = function(on: { [string]: string }, extra: { [string]: any }?): { [string]: any }
		local n = node("ask", "human", { question = "Go on?", options = { "yes", "no" }, on = on, policy = { chained = { when = "always", choose = "yes", ["else"] = "no" } } })
		for key, value in extra or {} do
			n[key] = value
		end
		return n
	end
	local cases: { { any } } = {
		{ "a cycle without limits.visits", shape({ node("a", "deterministic"), node("b", "deterministic", { next = "a" }) }), "workflow.limits.visits" },
		{ "an on naming a node that does not exist", shape({ node("a", "deterministic"), human({ yes = "a", no = "nowhere" }) }), "workflow.nodes[2].on.no" },
		{ "an answer with no on entry", shape({ node("a", "deterministic"), human({ yes = "a" }) }, { limits = { visits = 2 } }), "workflow.nodes[2].on.no" },
		{ "a human node with no chained policy", shape({ node("a", "deterministic"), human({ yes = "a", no = "a" }, { policy = {} }) }, { limits = { visits = 2 } }), "workflow.nodes[2].policy.chained" },
		{ "a policy choosing an answer the node lacks", shape({ node("a", "deterministic"), human({ yes = "a", no = "a" }, { policy = { chained = { when = "always", choose = "maybe", ["else"] = "no" } } }) }, { limits = { visits = 2 } }), "workflow.nodes[2].policy.chained.choose" },
		{ "a policy on a condition that does not exist", shape({ node("a", "deterministic"), human({ yes = "a", no = "a" }, { policy = { chained = { when = "sometimes", choose = "yes", ["else"] = "no" } } }) }, { limits = { visits = 2 } }), "workflow.nodes[2].policy.chained.when" },
		{ "an agent node retrying three times", shape({ node("a", "agent", { retries = 3 }) }), "workflow.nodes[1].retries" },
		{ "a deterministic node that retries", shape({ node("d", "deterministic", { retries = 1 }) }), "workflow.nodes[1].retries" },
		{ "a deterministic node with allowNoChange", shape({ node("d", "deterministic", { allowNoChange = true }) }), "workflow.nodes[1].allowNoChange" },
		{ "an agent node with non-boolean allowNoChange", shape({ node("a", "agent", { allowNoChange = "yes" }) }), "workflow.nodes[1].allowNoChange" },
		{ "a node of no kind", shape({ node("h", "hybrid") }), "workflow.nodes[1].kind" },
		{ "an agent node checked by an agent", shape({ node("a", "agent", { checks = { "b" } }), node("b", "agent") }), "workflow.nodes[1].checks[1]" },
		{ "two nodes with one id", shape({ node("d", "deterministic", { next = "e" }), node("e", "deterministic"), node("d", "deterministic") }), "workflow.nodes[3].id" },
		{ "a start that does not exist", shape({ node("a", "deterministic") }, { start = "nowhere" }), "workflow.start" },
		{ "a next that does not exist", shape({ node("a", "deterministic", { next = "nowhere" }) }), "workflow.nodes[1].next" },
		{ "a node nothing reaches", { id = "test", version = "0.1.0", start = "a", nodes = { node("a", "deterministic"), node("b", "deterministic") } }, "workflow.nodes[2].id" },
		{ "a handoff to a node that does not list it", shape({ node("a", "deterministic", { handoff = { to = "b", schema = "change-facts" } }), node("b", "agent") }), "workflow.nodes[1].handoff.to" },
		{ "a handoff to an earlier node", shape({ node("b", "agent", { receives = { "a" } }), node("a", "deterministic", { handoff = { to = "b", schema = "change-facts" } }) }), "workflow.nodes[2].handoff.to" },
		{ "a handoff whose schema does not exist", shape({ node("a", "deterministic", { handoff = { to = "b", schema = "no-such-facts" } }), node("b", "agent", { receives = { "a" } }) }), "workflow.nodes[1].handoff.schema" },
		{ "receives naming a node that hands it nothing", shape({ node("a", "deterministic"), node("b", "agent", { receives = { "a" } }) }), "workflow.nodes[2].receives[1]" },
	}
	for _, case in cases do
		local _, issues = workflow.validate(case[2], nil, ROOT)
		report(names(issues, case[3]), `{case[1]} fails, naming {case[3]}`, table.concat(issues, "; "))
	end
	local _, missing = workflow.validate(shape({ node("nowhere", "deterministic") }), workRegistry, ROOT)
	report(names(missing, "workflow.nodes[1].run"), "a node naming no implementation fails, naming workflow.nodes[1].run", table.concat(missing, "; "))

	-- A deterministic node's context has no harness, cannot be given one, and
	-- its tools refuse to start a harness's program.
	local seen: { [string]: any } = {}
	local look = implementations({
		deterministic = {
			look = function(ctx: workflow.DeterministicContext): workflow.Result
				seen.harness = (ctx :: any).harness
				seen.assign = pcall(function()
					(ctx :: any).harness = {}
				end)
				local name = next(harness.programs())
				seen.program = name
				local ok, problem = pcall(ctx.tools.run, name :: string, { "--version" }, nil)
				seen.ran, seen.problem = ok, problem
				return { ok = true, summary = "looked" }
			end,
		},
	})
	run(shape({ node("look", "deterministic") }), look)
	report(seen.harness == nil, "a deterministic node's context has no harness, though the run was given one", tostring(seen.harness))
	report(seen.assign == false, "a deterministic node cannot put a harness into its context", if seen.assign then "it could" else "frozen")
	report(
		seen.program ~= nil and seen.ran == false and string.find(tostring(seen.problem), "may not start", 1, true) ~= nil,
		`a deterministic node's tools refuse to start {seen.program}, which a harness drives`,
		tostring(seen.problem)
	)

	-- Statically: a deterministic node module whose requires reach a harness,
	-- or that requires the runtime, is refused; one naming only types is not.
	local aliases = imports.aliases(".")
	local reaches = imports.deterministic(".", `{FIXTURES}/reaches-harness.luau`, aliases)
	report(
		#reaches > 0 and string.find(reaches[1], "src/harness/", 1, true) ~= nil and string.find(reaches[1], "src/workflow/init.luau", 1, true) ~= nil,
		"a deterministic node reaching a harness through the runner is refused, with the chain",
		table.concat(reaches, "; ")
	)
	local requires = imports.deterministic(".", `{FIXTURES}/requires-runtime.luau`, aliases)
	report(#requires > 0 and string.find(requires[1], "requires @runtime", 1, true) ~= nil, "a deterministic node requiring the runtime is refused", table.concat(requires, "; "))
	local typesOnly = imports.deterministic(".", `{FIXTURES}/types-only.luau`, aliases)
	report(#typesOnly == 0, "a deterministic node naming only the workflow's types is accepted", table.concat(typesOnly, "; "))
	for _, modulePath in { "src/work/deterministic/init.luau", "src/planning/deterministic/init.luau" } do
		local real = imports.deterministic(".", modulePath, aliases)
		report(#real == 0, `{modulePath} reaches no harness`, table.concat(real, "; "))
	end

	-- A gate module that requires a harness fails check-imports.
	local gate = runtime.run(runtime.executable, { "run", "scripts/check-imports.luau", "tests/fixtures/imports/gate-reaches-harness" })
	report(
		not gate.ok and string.find(gate.stdout, "src/gates/leaky.luau: requires @harness", 1, true) ~= nil and string.find(gate.stdout, "reaches src/harness/init.luau", 1, true) ~= nil,
		"a gate module requiring the harness fails check-imports, naming the module and the chain",
		(string.gsub(gate.stdout .. gate.stderr, "%s+$", ""))
	)

	-- An agent node retries at most its cap, and a failure stops the run.
	local attempts, after = 0, false
	local failing = implementations({
		deterministic = {
			later = function(): workflow.Result
				after = true
				return { ok = true, summary = "ran" }
			end,
		},
		agent = {
			flaky = nodes.pulled(function(_ctx: workflow.AgentContext): workflow.Result
				return { ok = false, summary = "no answer" }
			end, function(ctx: workflow.AgentContext)
				attempts = ctx.attempt
			end),
		},
	})
	local failed = run(shape({ node("flaky", "agent", { retries = workflow.MAX_RETRIES }), node("later", "deterministic") }), failing)
	local outline = workflow.outline(failed)
	report(attempts == 1 + workflow.MAX_RETRIES, `an agent node that always fails is attempted {1 + workflow.MAX_RETRIES} times and no more`, `{attempts} attempt(s)`)
	report(
		failed.checkpoint.status == "stopped" and (failed.checkpoint.stopped :: any).at == "flaky" and not after and outline[2].status == "not run",
		"its failure stops the run, and the next node is reported as not run",
		`{failed.checkpoint.status} at {(failed.checkpoint.stopped or {} :: any).at}; next {outline[2].status}`
	)

	-- A check's feedback reaches the next attempt, and a passing check is not run twice.
	local feedbackSeen: { string } = {}
	local checks = 0
	local checked = implementations({
		deterministic = {
			judge = function(ctx: workflow.DeterministicContext): workflow.Result
				checks += 1
				if ctx.state.answer ~= "good" then
					return { ok = false, summary = "not good", feedback = { "Answer good." } }
				end
				return { ok = true, summary = "good" }
			end,
		},
		agent = {
			answer = nodes.pulled(function(ctx: workflow.AgentContext): workflow.Result
				ctx.state.answer = if ctx.attempt == 1 then "bad" else "good"
				return { ok = true, summary = "answered" }
			end, function(ctx: workflow.AgentContext)
				feedbackSeen = table.clone(ctx.feedback)
			end),
		},
	})
	local checkedShape = shape({ node("answer", "agent", { retries = 1, checks = { "judge" } }), node("judge", "deterministic") })
	local checkedRun = run(checkedShape, checked)
	report(
		checkedRun.checkpoint.status == "finished" and checkedRun.records[1].attempts == 2 and feedbackSeen[1] == "Answer good.",
		"a failed check sends its feedback to the agent's next attempt",
		`{checkedRun.records[1].attempts} attempt(s); feedback {table.concat(feedbackSeen, " ")}`
	)
	report(
		checks == 2 and checkedRun.records[2].status == "passed" and checkedRun.records[2].asCheck == true,
		"the check that passed is recorded once in its own place, and not run again",
		`{checks} check run(s)`
	)

	-- Checks run in order; the first to fail feeds back, and a check still
	-- failing when the retries run out stops the run at that check.
	local ran: { string } = {}
	local gated = implementations({
		deterministic = {
			shape = function(): workflow.Result
				table.insert(ran, "shape")
				return { ok = true, summary = "a page" }
			end,
			after = function(): workflow.Result
				table.insert(ran, "after")
				return { ok = true, summary = "ran" }
			end,
		},
		gate = {
			gate = function(ctx: workflow.DeterministicContext): workflow.Result
				table.insert(ran, "gate")
				if ctx.state.fixed then
					return { ok = true, summary = "gate passed" }
				end
				return { ok = false, summary = "gate failed", feedback = { "line 3: broken link" } }
			end,
		},
		agent = {
			draft = nodes.pulled(function(ctx: workflow.AgentContext): workflow.Result
				ctx.state.fixed = ctx.inputs.fixes == "yes" and ctx.feedback[1] == "line 3: broken link"
				return { ok = true, summary = "drafted" }
			end),
		},
	})
	local gatedShape = shape({
		node("draft", "agent", { retries = workflow.MAX_RETRIES, checks = { "shape", "gate" } }),
		node("shape", "deterministic"),
		node("gate", "gate"),
		node("after", "deterministic"),
	}, { inputs = { fixes = "string" } })
	local persists = run(gatedShape, gated, { inputs = { fixes = "no" } })
	local persistsOutline = workflow.outline(persists)
	report(
		persists.checkpoint.status == "stopped"
			and (persists.checkpoint.stopped :: any).at == "gate"
			and persists.records[1].attempts == 1 + workflow.MAX_RETRIES
			and persists.records[2].status == "passed"
			and persists.records[3].status == "failed"
			and persistsOutline[4].status == "not run"
			and #(persists.records[1].checks or {}) == 2 * (1 + workflow.MAX_RETRIES),
		"a check that fails on every attempt stops the run at that check, with every attempt's checks recorded",
		`stopped at {(persists.checkpoint.stopped or {} :: any).at}; {persists.records[1].attempts} attempt(s); {#(persists.records[1].checks or {})} check record(s); after {persistsOutline[4].status}`
	)
	table.clear(ran)
	local fixed = run(gatedShape, gated, { inputs = { fixes = "yes" } })
	report(
		fixed.checkpoint.status == "finished" and fixed.records[1].attempts == 2 and fixed.records[3].status == "passed" and table.concat(ran, " ") == "shape gate shape gate after",
		"a check the agent fixes from its feedback passes on attempt 2, and the checks run in order",
		`{fixed.records[1].attempts} attempt(s); ran {table.concat(ran, " ")}`
	)
	local twice = workflow.validate(shape({ node("a", "agent", { checks = { "c" } }), node("b", "agent", { checks = { "c" } }), node("c", "deterministic") }))
	report(twice == nil, "a check cannot check two agent nodes", if twice then "accepted" else "refused")

	-- A check off the path still stops the run when it fails for good.
	local offPath = run({
		id = "test",
		version = "0.1.0",
		start = "draft",
		nodes = { node("draft", "agent", { retries = 1, checks = { "gate" }, next = "after" }), node("gate", "gate"), node("after", "deterministic") },
	}, gated, { inputs = {} })
	report(
		offPath.checkpoint.status == "stopped" and (offPath.checkpoint.stopped :: any).at == "gate" and recordOf(offPath, "after") == nil,
		"a check that is no node's next still stops the run at it when it fails on the last attempt",
		`{offPath.checkpoint.status} at {(offPath.checkpoint.stopped or {} :: any).at}`
	)

	-- The run directory holds the run: a node file per visit, the checkpoint,
	-- and a report that renders again from the directory alone.
	local dir = checkedRun.dir
	local names_ = runtime.listDir(`{dir}/nodes`)
	report(
		table.concat(names_, " ") == "001-answer.json 002-judge.json" and runtime.isFile(`{dir}/state.json`) and not runtime.isFile(`{dir}/state.json.tmp`),
		"each visit is a node file, numbered in order, and the checkpoint is whole",
		table.concat(names_, " ")
	)
	report(
		runtime.readFile(`{dir}/report.md`) == workflow.render(workflow.read(dir)),
		"report.md renders again, byte for byte, from the run directory",
		`{dir}/report.md`
	)

	-- Resume, across processes: a run whose process ends mid-run continues at
	-- the first node it did not finish, reruns none it did, and keeps its hash.
	local runs = scratch("resume")
	local first = child(runs, { `{WORKFLOWS}/resume.json` })
	local id = onlyRun(runs)
	local mid = workflow.read(`{runs}/{id}`)
	local hash = mid.checkpoint.state.hash
	report(
		first.code == 3 and mid.checkpoint.next == "crash" and mid.checkpoint.sequence == 2,
		"a process that ends mid-run leaves a checkpoint at the node it was running",
		`exit {first.code}; next {tostring(mid.checkpoint.next)}; {mid.checkpoint.sequence} visit(s) checkpointed`
	)
	local second = child(runs, { "--resume", id })
	local done = workflow.read(`{runs}/{id}`)
	local ranText = runtime.readFile(`{runs}/{id}/ran.txt`)
	report(
		second.code == 0 and done.checkpoint.status == "finished" and ranText == "hash\nmiddle\ncrash\nlast\n" and done.checkpoint.visits.hash == 1,
		"resumed in a fresh process, the run finishes without rerunning the nodes it finished",
		`exit {second.code}; {done.checkpoint.status}; ran {(string.gsub(ranText, "\n", " "))}`
	)
	report(
		hash ~= nil and done.checkpoint.state.hash == hash,
		"the resumed run keeps the hash its first process made",
		`{tostring(hash)} then {tostring(done.checkpoint.state.hash)}`
	)

	-- Interrupts: an interactive run writes its question and exits 0; an
	-- answer the node lacks is refused; an answer it has continues the run.
	local reviews = scratch("review")
	local launchArgs: { string } = if runtime.lacks.spawn then {} else { "--launcher", "fixture" }
	local startReview = { `{WORKFLOWS}/review.json` }
	table.move(launchArgs, 1, #launchArgs, 2, startReview)
	local asked = child(reviews, startReview)
	local interactive = onlyRun(reviews)
	if runtime.lacks.spawn then
		asked = child(reviews, { "work", "done", interactive })
	end
	local waiting = `{reviews}/{interactive}/awaiting.json`
	report(
		asked.code == 0 and runtime.isFile(waiting) and string.find(asked.stdout, "Publish the draft?", 1, true) ~= nil,
		"a human node writes awaiting.json, prints its question and exits 0",
		`exit {asked.code}; awaiting.json {runtime.isFile(waiting)}; {(string.match(asked.stdout, "awaiting[^\n]*") or string.match(asked.stdout, "Publish[^\n]*") or "no question printed")}`
	)
	local wrong = child(reviews, { "--resume", interactive, "--answer", "maybe" })
	report(
		wrong.code == 2 and runtime.isFile(waiting) and workflow.read(`{reviews}/{interactive}`).checkpoint.status == "awaiting",
		"--answer with an option the node lacks is refused, and the run still waits",
		`exit {wrong.code}; {(string.gsub(wrong.stderr .. wrong.stdout, "%s+$", ""))}`
	)
	local answered = child(reviews, { "--resume", interactive, "--answer", "accept" })
	local afterAnswer = workflow.read(`{reviews}/{interactive}`)
	local reviewRecord = recordOf(afterAnswer, "review")
	report(
		answered.code == 0 and afterAnswer.checkpoint.status == "finished" and not runtime.isFile(waiting) and reviewRecord ~= nil and (reviewRecord :: any).answer.by == "person",
		"an answer the node takes continues the run to its end, recorded as a person's",
		`exit {answered.code}; {afterAnswer.checkpoint.status}`
	)

	-- Chained: the policy answers, and the record says which rule chose.
	local startChained = { `{WORKFLOWS}/review.json`, "--policy", "chained" }
	table.move(launchArgs, 1, #launchArgs, 4, startChained)
	local chained = child(reviews, startChained)
	local chainedId = "none"
	for _, name in runtime.listDir(reviews) do
		if name ~= interactive and runtime.isFile(`{reviews}/{name}/run.json`) then
			chainedId = name
		end
	end
	if runtime.lacks.spawn then
		chained = child(reviews, { "work", "done", chainedId })
	end
	local chainedView = workflow.read(`{reviews}/{chainedId}`)
	local chose = (recordOf(chainedView, "review") or {} :: any).answer or {}
	report(
		chained.code == 0
			and chainedView.checkpoint.status == "finished"
			and chose.by == "policy"
			and chose.option == "accept"
			and chose.rule ~= nil
			and chose.rule.mode == "chained"
			and chose.rule.when == "all-gates-passed"
			and chose.rule.held == true,
		"--policy chained answers the human node by its policy and records the rule that chose",
		runtime.jsonEncode(chose)
	)

	-- The two runs differ only at the human node.
	local diff = child(reviews, { "diff", interactive, chainedId })
	local _, differ = workflow.diff(workflow.read(`{reviews}/{interactive}`), chainedView)
	report(
		diff.code == 0 and table.concat(differ, " ") == "review" and string.find(diff.stdout, "1 visit(s) differ: review", 1, true) ~= nil,
		"limen run diff shows an interactive and a chained run differing only at the human node",
		(string.gsub(diff.stdout, "%s+$", ""))
	)

	-- Limits: a run stops before the node whose budget would cross its ceiling.
	local budget = run(`{WORKFLOWS}/budget.json`, fixtureRegistry)
	local stopped = budget.checkpoint.stopped or {} :: any
	report(
		budget.checkpoint.status == "stopped" and stopped.at == "third" and recordOf(budget, "third") == nil and math.abs(budget.checkpoint.cost - 0.8) < 1e-9,
		"a run stops before the node that would take it past limits.usd, and that node never starts",
		`{budget.checkpoint.status} at {tostring(stopped.at)}: {tostring(stopped.reason)}`
	)
	-- And a loop stops once a node has had its visits.
	local loop = run(shape({ node("again", "deterministic", { next = "again" }) }, { limits = { visits = 3 } }), implementations({
		deterministic = {
			again = function(): workflow.Result
				return { ok = true, summary = "again" }
			end,
		},
	}))
	report(
		loop.checkpoint.status == "stopped" and #loop.records == 3 and loop.checkpoint.visits.again == 3,
		"a node on a cycle is visited limits.visits times, then the run stops, the count kept in state.json",
		`{#loop.records} visit(s); {tostring((loop.checkpoint.stopped or {} :: any).reason)}`
	)

	-- Handoffs: a receiver sees exactly what it declares and nothing else.
	local handed = run(`{WORKFLOWS}/handoff.json`, fixtureRegistry)
	local saw = handed.checkpoint.state.seen or {}
	report(
		handed.checkpoint.status == "finished"
			and table.concat(saw.handoffs or {}, " ") == "condense"
			and #(saw.state or { "missing" }) == 0
			and saw.history == 0
			and runtime.jsonEncode(saw.given) == runtime.jsonEncode(nodes.FACTS),
		"a receiver gets exactly the handoff it lists, no shared state, and no history",
		runtime.jsonEncode(saw)
	)
	report(
		runtime.isFile(`{handed.dir}/handoffs/condense.json`) and runtime.jsonEncode(handed.checkpoint.handoffs.condense) == runtime.jsonEncode(nodes.FACTS),
		"a handoff is written to handoffs/<node>.json and to the checkpoint",
		table.concat(runtime.listDir(`{handed.dir}/handoffs`), ", ")
	)
	local malformed = run(`{WORKFLOWS}/handoff.json`, fixtureRegistry, { inputs = { malformed = "yes" } })
	local condensed = recordOf(malformed, "condense")
	report(
		malformed.checkpoint.status == "stopped" and condensed ~= nil and string.find((condensed :: any).summary, "handoff.behavior: is required", 1, true) ~= nil,
		"a handoff missing a field its schema requires fails its node, naming the field",
		if condensed then condensed.summary else "condense did not run"
	)
end
