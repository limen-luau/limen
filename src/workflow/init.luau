--!strict
-- Workflows: a run declared as a graph of typed nodes, driven from a run
-- directory that holds everything the run is. The engine keeps LangGraph's
-- semantics and names, so it could be swapped for it: nodes share a state, a
-- checkpoint is written after every node, a `human` node interrupts the run,
-- and a run resumes from its last checkpoint.
--
-- A deterministic or gate node is code. It gets the run's state and a set of
-- tools, and no harness: its context has no field for one, and its tools
-- refuse to start any program a harness drives. scripts/check-imports also
-- fails any deterministic or gate module whose requires reach src/harness/.
--
-- An agent node pauses the run for a client through a pulled implementation,
-- reached through a launcher or `limen work`. It may name gate or deterministic
-- nodes as its checks: after each attempt they run in order, and the first to
-- fail sends its findings back to the agent for another attempt, at most
-- `retries` more times. Each check's last outcome is recorded in its own place
-- when the run reaches it, so a check still failing when the retries run out
-- stops the run at that check.
--
-- A failed node stops the run. A `human` node writes awaiting.json and ends
-- the process in interactive mode, or is answered by its policy in any other.
--
-- The engine names no workflow and no implementation: each module that has
-- nodes registers them by name, and the caller hands the registry in.

local harness = require("@harness")
local runtime = require("@runtime")
local schema = require("@schema")
local schemaChecker = require("@schema/checker")

local events = require("@self/events")
local commandLogs = require("@self/logs")
local noteCommands = require("@self/note")
local override = require("@self/override")
local refusedHelp = require("@self/refused")
local report = require("@self/report")
local resolve = require("@self/resolve")
local snapshot = require("@self/snapshot")
local types = require("@self/types")
local validate = require("@self/validate")
local view = require("@self/view")

export type Kind = types.Kind
export type Mode = types.Mode
export type Node = types.Node
export type Workflow = types.Workflow
export type Result = types.Result
export type Tools = types.Tools
export type Run = types.Run
export type DeterministicContext = types.DeterministicContext
export type AgentContext = types.AgentContext
export type Status = types.Status
export type CheckRecord = types.CheckRecord
export type NodeRecord = types.NodeRecord
export type Checkpoint = types.Checkpoint
export type Awaiting = types.Awaiting
export type View = types.View
export type Implementations = types.Implementations
export type Pulled = types.Pulled
export type Opened = types.Opened
export type Closing = types.Closing
export type Working = types.Working
export type ClientSession = types.ClientSession
export type Fingerprint = types.Fingerprint
export type Recheck = types.Recheck
export type Retry = types.Retry
export type Told = types.Told

local workflow = {}

workflow.MAX_RETRIES = validate.MAX_RETRIES
workflow.MODES = validate.MODES
-- Where an agent node's rendered packet is written inside its workspace.
workflow.PACKET = ".limen/local/run/packet.md"
workflow.validate = validate.workflow
workflow.outline = report.outline
workflow.render = report.render
workflow.diff = report.diff

-- An empty registry. Each module with nodes adds its own with `register`.
function workflow.implementations(): Implementations
	return { deterministic = {}, gate = {}, agent = {}, report = {} }
end

function workflow.register(implementations: Implementations, kind: "deterministic" | "gate" | "agent" | "report", name: string, fn: any)
	local registered = (implementations :: any)[kind]
	if registered[name] ~= nil then
		error(`a {kind} implementation called {name} is registered already`, 2)
	end
	if kind == "agent" then
		if typeof(fn) ~= "table" then
			error(`an agent implementation ({name}) must be a pulled table with open, render and close, not a {typeof(fn)}`, 2)
		elseif typeof(fn.open) ~= "function" or typeof(fn.render) ~= "function" or typeof(fn.close) ~= "function" then
			error(`an agent implementation ({name}) must provide open, render and close functions`, 2)
		end
	end
	registered[name] = fn
end

-- The tools a deterministic or gate node gets: the runtime's, except that
-- `run` refuses every program a harness drives.
function workflow.tools(log: (string) -> ()): Tools
	local refused = harness.programs()
	local function run(program: string, args: { string }, options: types.RunOptions?): runtime.RunResult
		local name = string.lower((string.match(program, "([^/\\]+)$") or program))
		name = string.gsub(name, "%.exe$", "") :: string
		if refused[name] then
			error(`a deterministic node may not start {program}: a harness drives it, and only an agent node reaches a harness`, 2)
		end
		return runtime.run(program, args, { cwd = options and options.cwd, env = options and options.env })
	end
	local tools: Tools = {
		run = run,
		readFile = runtime.readFile,
		writeFile = runtime.writeFile,
		isFile = runtime.isFile,
		isDir = runtime.isDir,
		makeDir = runtime.makeDir,
		listDir = runtime.listDir,
		removeDir = runtime.removeDir,
		removeFile = runtime.removeFile,
		rename = runtime.rename,
		sha256 = runtime.sha256,
		jsonEncode = runtime.jsonEncode,
		jsonDecode = runtime.jsonDecode,
		jsonArray = runtime.jsonArray,
		tempDir = runtime.tempDir,
		env = runtime.env,
		os = runtime.os,
		log = log,
		executable = runtime.executable,
		defer = if runtime.lacks.spawn then nil else runtime.defer,
		sleep = if runtime.lacks.spawn then nil else runtime.sleep,
	}
	return table.freeze(tools)
end

local function save(path: string, value: unknown)
	runtime.writeFile(path, runtime.jsonEncode(value) .. "\n")
end

local function decode(path: string): any
	return runtime.jsonDecode(runtime.readFile(path))
end

-- Written beside the last checkpoint and renamed over it, so a crash mid-write
-- leaves the last one whole.
local function checkpoint(dir: string, cp: Checkpoint)
	save(`{dir}/state.json.tmp`, cp)
	runtime.rename(`{dir}/state.json.tmp`, `{dir}/state.json`)
end

-- run.json, rewritten the same way when a node pins something.
local function saveRun(dir: string, run: Run)
	save(`{dir}/run.json.tmp`, run)
	runtime.rename(`{dir}/run.json.tmp`, `{dir}/run.json`)
end

-- A workflow file, decoded, with any workflow it extends composed beneath it.
-- `seen` holds the files being read, so a file that extends itself is caught.
local function compose(file: string, root: string?, seen: { [string]: boolean }): (any, { string })
	if not runtime.isFile(file) then
		return nil, { `{file} does not exist` }
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(file))
	if not ok then
		return nil, { `{file} is not valid JSON: {decoded}` }
	end
	if not override.is(decoded) then
		return decoded, {}
	end
	seen[file] = true
	local composed, issues = override.compose(decoded :: any, function(name: string): (any, string?)
		local dir = string.match(string.gsub(file, "\\", "/"), "^(.*)/[^/]*$") or "."
		local base = if string.match(name, "^%a:") or string.match(name, "^/")
			then name
			elseif string.find(name, "/", 1, true) or string.match(name, "%.json$") then `{dir}/{name}`
			elseif root then `{root}/workflows/{name}.json`
			else nil
		if not base then
			return nil, `{name} names a workflow in workflows/, and no repository root was given`
		end
		if seen[base] then
			return nil, `{base} extends a workflow that extends it`
		end
		local found, problems = compose(base, root, seen)
		if found == nil then
			return nil, table.concat(problems, "; ")
		end
		return found, nil
	end)
	seen[file] = nil
	return composed, issues
end

-- A workflow file, read, composed with whatever it extends, and validated.
function workflow.load(file: string, implementations: Implementations?, root: string?): (Workflow?, { string })
	local decoded, composeIssues = compose(file, root, {})
	if decoded == nil then
		local prefixed = {}
		for _, issue in composeIssues do
			table.insert(prefixed, if string.find(issue, file, 1, true) == 1 then issue else `{file}: {issue}`)
		end
		return nil, prefixed
	end
	local wf, issues = validate.workflow(decoded, implementations, root)
	local prefixed = {}
	for _, issue in issues do
		table.insert(prefixed, `{file}: {issue}`)
	end
	return wf, prefixed
end

-- A run directory, read.
function workflow.read(dir: string): View
	return view.read(runtime, dir)
end

local function statusOf(ok: boolean): Status
	return if ok then "passed" else "failed"
end

local function attempt<C>(fn: (C) -> Result, ctx: C): Result
	local ok, result = pcall(fn, ctx)
	if not ok then
		return { ok = false, summary = `raised: {result}` }
	end
	return result :: Result
end

-- One run being driven: its directory read, and what drives it.
type Drive = {
	view: View,
	run: Run & { dir: string },
	byId: { [string]: Node },
	implementations: Implementations,
	tools: Tools,
	say: (string) -> (),
	-- Whether the client that works the attempts this drive opens reports what
	-- it spends: false for a launcher that does not, nil when no launcher does.
	spend: boolean?,
	-- Whether that launcher is capped: its command fills a `{usd}` placeholder,
	-- so its client is told a dollar limit and stops there.
	capped: boolean?,
	tracker: events.Tracker,
}

local function resolvedRole(d: Drive, declared: Node): string?
	local resolved = resolve.node(declared, d.view.checkpoint.state, d.run.inputs)
	if typeof(resolved.role) == "string" and resolved.role ~= "" then
		return resolved.role
	end
	return nil
end

local function emit(d: Drive, fields: { [string]: any }, activeNode: string?, overrideState: schema.ActiveRunState?)
	local seq, at = events.append(d.view.dir, d.run.id, fields, { tracker = d.tracker, say = d.say })
	if seq and at then
		local entry = events.activeEntry(d.view.dir, d.run, d.view.checkpoint, d.view.awaiting, seq, at, activeNode, overrideState)
		events.updateIndex(events.runsDirOf(d.view.dir), { kind = "upsert", entry = entry }, d.say)
	end
end

local function emitEnded(d: Drive, fields: { [string]: any })
	events.append(d.view.dir, d.run.id, fields, { tracker = d.tracker, say = d.say })
	events.updateIndex(events.runsDirOf(d.view.dir), { kind = "remove", id = d.run.id }, d.say)
end

-- A node's result, failed if it declares a handoff and its value breaks the schema.
local function checkHandoff(d: Drive, node: Node, result: Result): Result
	if not node.handoff or not result.ok then
		return result
	end
	local declared = node.handoff
	if result.handoff == nil then
		return { ok = false, summary = `it hands {declared.to} a {declared.schema} and returned none` }
	end
	local schemaPath = `{d.run.root}/schemas/handoffs/{declared.schema}.json`
	local glossaryPath = `{d.run.root}/schemas/glossary.json`
	local glossary = if runtime.isFile(glossaryPath) then decode(glossaryPath) :: { [string]: any } else nil
	local schema = decode(schemaPath)
	local issues, schemaErrors = schemaChecker.check(schema, result.handoff, {
		root = "handoff",
		glossary = glossary,
		schemaRoot = `schemas/handoffs/{declared.schema}.json`,
	})
	if #schemaErrors > 0 then
		return { ok = false, summary = `the {declared.schema} handoff schema is invalid: {schemaErrors[1]}`, details = { schemaErrors = schemaErrors }, feedback = schemaErrors }
	end
	if #(issues :: { string }) > 0 then
		return { ok = false, summary = `its {declared.schema} handoff is malformed: {(issues :: { string })[1]}`, details = { issues = issues }, feedback = issues }
	end
	return result
end

-- What a node may see of the run: the shared state, or, for a node that
-- receives handoffs, a table of its own and only those handoffs.
local function scope(d: Drive, node: Node): ({ [string]: any }, { [string]: unknown })
	if not node.receives then
		return d.view.checkpoint.state, {}
	end
	local given: { [string]: unknown } = {}
	for _, sender in node.receives do
		given[sender] = d.view.checkpoint.handoffs[sender]
	end
	return {}, given
end

-- This repository's root folder, normalized with `/` and absolute.
local LIMEN_ROOT: string = (function(): string
	local source = string.gsub(debug.info(1, "s"), "\\", "/")
	source = string.match(source, '^%[string "(.*)"%]$') or source
	local matched = string.match(source, "^(.*)/src/workflow")
	local here: string
	if not matched or matched == "" or matched == "." then
		here = (string.gsub(runtime.cwd(), "\\", "/"))
	elseif not string.match(matched, "^%a:") and not string.match(matched, "^/") then
		here = `{(string.gsub(runtime.cwd(), "\\", "/"))}/{matched}`
	else
		here = matched
	end
	here = string.gsub(here, "/%./", "/") :: string
	here = string.gsub(here, "/+$", "") :: string
	return here
end)()

local function limenRootFor(runRoot: string): string
	local normalized = string.gsub(string.gsub(runRoot, "\\", "/"), "/+$", "")
	if normalized ~= "" and runtime.isFile(`{normalized}/limen.luau`) then
		if not string.match(normalized, "^%a:") and not string.match(normalized, "^/") then
			normalized = `{(string.gsub(runtime.cwd(), "\\", "/"))}/{normalized}`
			normalized = string.gsub(normalized, "/%./", "/") :: string
			normalized = string.gsub(normalized, "/%.$", "") :: string
		end
		return normalized
	end
	return LIMEN_ROOT
end

local function nonEmptyLines(text: string): { string }
	local out: { string } = {}
	local normalized = string.gsub(text, "\r\n", "\n")
	for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
		if string.match(line, "%S") ~= nil then
			table.insert(out, line)
		end
	end
	return out
end

local function parseStdout(stdout: string): (string, { string })
	local normalized = string.gsub(stdout, "\r\n", "\n")
	local first = string.match(normalized, "^([^\n]*)") or ""
	local rest = string.match(normalized, "^[^\n]*\n(.*)$") or ""
	return first, nonEmptyLines(rest)
end

-- Runs a gate whose `run` is a command list, expanding `{limen}` and
-- `{snapshot}` in each argument, executing from the worktree, and judging by
-- exit code: 0 passes, 1 fails with stdout line 1 as summary and remaining
-- non-empty lines as findings, and any other exit fails as unable to run.
local function runGateCommand(d: Drive, node: Node, snapshotPath: string, state: { [string]: any }, attemptNumber: number): Result
	local command = node.run :: { string }
	local limenDir = limenRootFor(d.run.root)
	local argv = schema.plugs.expand(command, {
		limen = limenDir,
		snapshot = snapshotPath,
	}, "workflow")
	local program = argv[1]
	local args: { string } = {}
	table.move(argv, 2, #argv, 1, args)
	local commandLine = table.concat(argv, " ")
	local writeLog = commandLogs.writer(d.tools, d.run.dir, node.id, attemptNumber)
	local worktree = if typeof(state.worktree) == "table"
		then state.worktree
		elseif typeof(d.view.checkpoint.state.worktree) == "table" then d.view.checkpoint.state.worktree
		else nil
	local cwd: string = if worktree and typeof(worktree.dir) == "string" and worktree.dir ~= "" then worktree.dir else d.run.dir
	local env: { [string]: string }? = if worktree and typeof(worktree.env) == "table" then worktree.env :: { [string]: string } else nil
	local runOptions: types.RunOptions = { cwd = cwd, env = env }
	local ok, ran = pcall(d.tools.run, program, args, runOptions)
	if not ok then
		local why = tostring(ran)
		local logPath = writeLog(commandLine, nil, "", why)
		return { ok = false, summary = "the check could not run", details = { command = commandLine, log = logPath, findings = { why } }, feedback = { why } }
	end
	local outcome = ran :: runtime.RunResult
	local logPath = writeLog(commandLine, outcome.code, outcome.stdout, outcome.stderr)
	if outcome.code == 0 then
		local first, findings = parseStdout(outcome.stdout)
		local summary = if first ~= "" then first else `{node.id} passed`
		local details: { [string]: unknown } = { command = commandLine, code = 0, log = logPath }
		if #findings > 0 then
			details.findings = findings
		end
		return { ok = true, summary = summary, details = details }
	elseif outcome.code == 1 then
		local first, findings = parseStdout(outcome.stdout)
		local summary = if first ~= "" then first else `{node.id} failed`
		local details: { [string]: unknown } = { command = commandLine, code = 1, log = logPath }
		if #findings > 0 then
			details.findings = findings
		end
		return {
			ok = false,
			summary = summary,
			details = details,
			feedback = if #findings > 0 then findings else { summary },
		}
	end
	local stderrLines = nonEmptyLines(outcome.stderr)
	return {
		ok = false,
		summary = "the check could not run",
		details = { command = commandLine, code = outcome.code, log = logPath, findings = stderrLines },
		feedback = if #stderrLines > 0 then stderrLines else { `the check could not run (exit {outcome.code})` },
	}
end

local function visitCode(d: Drive, declared: Node): (NodeRecord, Result)
	local began = os.clock()
	local node: Node = resolve.node(declared, d.view.checkpoint.state, d.run.inputs)
	local state, given = scope(d, node)
	local attemptNumber = (d.view.checkpoint.visits[node.id] or 0) + 1
	local result: Result
	if node.kind == "gate" then
		local snapshotPath = snapshot.write({
			run = d.run,
			node = node,
			attempt = attemptNumber,
			state = state,
			sharedState = d.view.checkpoint.state,
			handoffs = given,
			checkpointHandoffs = d.view.checkpoint.handoffs,
		})
		if typeof(node.run) == "table" then
			result = checkHandoff(d, node, runGateCommand(d, node, snapshotPath, state, attemptNumber))
		else
			local ctx: DeterministicContext = table.freeze({
				state = state,
				inputs = d.run.inputs,
				run = d.run,
				node = node,
				tools = d.tools,
				handoffs = given,
				attempt = attemptNumber,
				snapshot = snapshotPath,
			})
			result = checkHandoff(d, node, attempt(d.implementations.gate[node.run :: string], ctx))
		end
	else
		local ctx: DeterministicContext = table.freeze({
			state = state,
			inputs = d.run.inputs,
			run = d.run,
			node = node,
			tools = d.tools,
			handoffs = given,
			attempt = attemptNumber,
		})
		local registered = (d.implementations :: any)[node.kind]
		result = checkHandoff(d, node, attempt(registered[node.run :: string], ctx))
	end
	for key, value in if node.receives then state else {} do
		d.view.checkpoint.state[key] = value
	end
	local entry: NodeRecord = {
		n = 0,
		id = node.id,
		kind = node.kind,
		status = statusOf(result.ok),
		summary = result.summary,
		seconds = os.clock() - began,
		details = result.details,
		cost = result.cost,
	}
	return entry, result
end

-- An agent node's checks, resolved against the run's state.
local function checksOf(d: Drive, node: Node): { Node }
	local checkNodes: { Node } = {}
	for _, name in node.checks or {} do
		table.insert(checkNodes, resolve.node(d.byId[name], d.view.checkpoint.state, d.run.inputs))
	end
	return checkNodes
end

-- Scalar pins (strings, finite numbers, booleans) kept for the run.pinned event.
local function scalarPins(returned: { [string]: unknown }): { [string]: schema.PinValue }?
	local scalars: { [string]: schema.PinValue } = {}
	local anyScalar = false
	for key, value in returned do
		if typeof(key) == "string" and key ~= "" then
			local kind = typeof(value)
			if
				kind == "string"
				or kind == "boolean"
				or (kind == "number" and value == value and value ~= math.huge and value ~= -math.huge)
			then
				scalars[key] = value :: schema.PinValue
				anyScalar = true
			end
		end
	end
	return if anyScalar then scalars else nil
end

-- Merges pins returned by a node or check into run.json so later nodes and
-- retries read them immediately, then appends run.pinned for any scalar keys.
local function applyPins(d: Drive, nodeId: string, returned: { [string]: unknown }?, activeNode: string?)
	if returned and next(returned) ~= nil then
		local pins = d.run.pins :: { [string]: any }
		for key, value in returned do
			pins[key] = value
		end
		local stored = table.clone(d.run) :: any
		stored.dir = nil
		saveRun(d.view.dir, stored)
		local scalars = scalarPins(returned)
		if scalars then
			emit(d, {
				kind = "run.pinned",
				node = nodeId,
				pins = scalars,
			}, activeNode or nodeId, "working")
		end
	end
end

-- An attempt's checks, in order, until one fails: that check and its
-- feedback, or nil when every one passed. Each check's result is kept in `last`.
local function runChecks(
	d: Drive,
	node: Node,
	checkNodes: { Node },
	state: { [string]: any },
	result: Result,
	attempts: number,
	checks: { CheckRecord },
	last: { [string]: { result: Result, seconds: number } }
): (Node?, { string }?)
	if #checkNodes > 0 then
		emit(d, {
			kind = "checks.started",
			node = node.id,
			attempt = attempts,
		}, node.id, "working")
	end
	-- A check judges the attempt's handoff, when there is one.
	local judged: { [string]: unknown } = {}
	judged[node.id] = result.handoff
	for _, checkNode in checkNodes do
		local checkBegan = os.clock()
		local checkResult: Result
		if checkNode.kind == "gate" then
			local snapshotPath = snapshot.write({
				run = d.run,
				node = checkNode,
				attempt = attempts,
				state = state,
				sharedState = d.view.checkpoint.state,
				handoffs = judged,
				checkpointHandoffs = d.view.checkpoint.handoffs,
				judging = { node = node.id, attempt = attempts },
				agentRole = node.role,
			})
			if typeof(checkNode.run) == "table" then
				checkResult = runGateCommand(d, checkNode, snapshotPath, state, attempts)
			else
				local checkCtx: DeterministicContext = table.freeze({
					state = state,
					inputs = d.run.inputs,
					run = d.run,
					node = checkNode,
					tools = d.tools,
					handoffs = judged,
					judging = { node = node.id, attempt = attempts },
					attempt = attempts,
					snapshot = snapshotPath,
				})
				checkResult = attempt(d.implementations.gate[checkNode.run :: string], checkCtx)
			end
		else
			local checkCtx: DeterministicContext = table.freeze({
				state = state,
				inputs = d.run.inputs,
				run = d.run,
				node = checkNode,
				tools = d.tools,
				handoffs = judged,
				judging = { node = node.id, attempt = attempts },
				attempt = attempts,
			})
			local registered = (d.implementations :: any)[checkNode.kind]
			checkResult = attempt(registered[checkNode.run :: string], checkCtx)
		end
		applyPins(d, checkNode.id, checkResult.pins, node.id)
		last[checkNode.id] = { result = checkResult, seconds = os.clock() - checkBegan }
		table.insert(checks, { attempt = attempts, node = checkNode.id, ok = checkResult.ok, summary = checkResult.summary, details = checkResult.details })
		emit(d, {
			kind = if checkResult.ok then "check.passed" else "check.failed",
			node = node.id,
			attempt = attempts,
			check = checkNode.id,
			summary = checkResult.summary,
		}, node.id, "working")
		if not checkResult.ok then
			d.say(`  {node.id}: attempt {attempts} failed its check {checkNode.id}: {checkResult.summary}`)
			return checkNode, checkResult.feedback or { checkResult.summary }
		end
	end
	return nil, nil
end

-- Each check's last outcome, kept for the run to record in its own place.
local function holdChecks(cp: Checkpoint, checkNodes: { Node }, last: { [string]: { result: Result, seconds: number } })
	for _, checkNode in checkNodes do
		local outcome = last[checkNode.id]
		if outcome then
			cp.checked[checkNode.id] = {
				n = 0,
				id = checkNode.id,
				kind = checkNode.kind,
				status = statusOf(outcome.result.ok),
				summary = outcome.result.summary,
				seconds = outcome.seconds,
				details = outcome.result.details,
				asCheck = true,
			}
		end
	end
end

-- The highest attempt any earlier visit of `id` recorded, in its attempts,
-- its checks, its packets or its sessions, so a later visit numbers its own
-- after it, however the earlier one numbered them. 0 when none did.
local function lastAttempt(records: { NodeRecord }, id: string): number
	local highest = 0
	local function see(n: unknown)
		if typeof(n) == "number" and n > highest then
			highest = n
		end
	end
	for _, entry in records do
		if entry.id == id and not entry.asCheck then
			see(entry.attempts)
			for _, check in entry.checks or {} do
				see(check.attempt)
			end
			local details: any = entry.details
			if typeof(details) == "table" then
				for _, list in { details.packets, details.sessions } do
					for _, item in if typeof(list) == "table" then list else {} do
						if typeof(item) == "table" then
							see(item.attempt)
						end
					end
				end
			end
		end
	end
	return highest
end

-- A node left with a check failing on its last attempt goes where that check
-- fails to, as it would have once recorded in its own place: its words for
-- where, for the node's summary.
local function whither(d: Drive, failedCheck: Node): string
	if failedCheck.onFail and not d.view.checkpoint.finalizing then
		return `on to {failedCheck.onFail}`
	end
	return "the run stops"
end

-- A node whose budget placeholder named nothing.
local function unresolvedBudget(node: Node): (NodeRecord, Result)
	local unresolved: NodeRecord = { n = 0, id = node.id, kind = node.kind, status = "failed", summary = `its budget {node.budget} names no budget in the run's state`, seconds = 0 }
	return unresolved, { ok = false, summary = unresolved.summary }
end

-- What an attempt of `node` may add to the run's spend, as the dollar ceiling
-- counts it: its budget's dollars, or nothing for a client its launcher says
-- reports no spend, whose dollars nobody can count. Such an attempt is bounded
-- by its turns or its wall time instead, and refused, naming why, when its
-- node names neither. A client nobody launched is unknown, so its node's
-- budget counts as it always has. True when the attempt is not priced.
local function projected(d: Drive, node: Node, budget: unknown): (number, string?, boolean)
	local usd: number = if typeof(budget) == "table" then (budget :: any).usd else 0
	if d.spend ~= false or node.kind ~= "agent" then
		return usd, nil, false
	end
	local given: any = budget
	if typeof(given) ~= "table" or (given.turns == nil and given.seconds == nil) then
		return usd, `{node.id}'s client reports no spend, so only turns or wall time can bound an attempt, and its budget names neither`, false
	end
	return 0, nil, true
end

-- For an agent node whose launcher is capped (its command fills `{usd}`) and
-- reports spend, whether the ceiling holds it to what remains rather than its
-- whole budget: true when it does, with the dollars to give its client
-- (`min(usd, left)`) when at least a quarter of `usd` remains under
-- `ceiling`, or nil and the dollars left when too little remains. False, with
-- both nil, for any other node or launcher, which the ceiling counts at the
-- node's whole budget as it always has.
local function capRemaining(d: Drive, node: Node, usd: number, ceiling: number, spent: number): (boolean, number?, number?)
	if node.kind ~= "agent" or d.spend ~= true or d.capped ~= true or usd <= 0 then
		return false, nil, nil
	end
	local left = ceiling - spent
	if left < usd / 4 then
		return true, nil, left
	end
	return true, math.min(usd, left), nil
end

-- What a pulled node records of a client session: everything but its events.
local function sessionSummary(session: types.ClientSession): { [string]: any }
	local servers = {}
	local reported = session.init and session.init.mcpServers
	for _, server in reported or {} do
		table.insert(servers, server.name)
	end
	-- A client that reports no tools at all is taken to report none.
	local tools = {}
	for _, tool in if session.init then session.init.tools else {} do
		table.insert(tools, if tool.server then `{tool.server}/{tool.name}` else tool.name)
	end
	return {
		launcher = session.launcher,
		attempt = session.attempt,
		transcript = session.transcript,
		cost = session.cost,
		tokens = session.tokens,
		costEstimated = session.costEstimated,
		free = session.free,
		turns = session.turns,
		seconds = session.seconds,
		ok = session.ok,
		reason = session.reason,
		timedOut = session.timedOut,
		exhausted = session.exhausted,
		unstarted = session.unstarted,
		interrupted = session.interrupted,
		refused = session.refused,
		refusedCommands = session.refusedCommands,
		refusedPaths = session.refusedPaths,
		quota = session.quota,
		wait = session.wait,
		model = session.model,
		modelWhy = session.modelWhy,
		reported = if session.reported and session.reported.models and #session.reported.models > 0
			then { models = runtime.jsonArray(session.reported.models) }
			else nil,
		reportError = if typeof(session.reportError) == "string" and session.reportError ~= "" then session.reportError else nil,
		mcpServers = if reported then runtime.jsonArray(servers) else nil,
		tools = if #tools > 0 then tools else nil,
	}
end

-- The commits made from the plans of `id`'s visits that passed, in order: each
-- visit's are what the first node after it to record commits made, before any
-- other agent or a question.
local function committedBy(records: { NodeRecord }, id: string): { { sha: string, subject: string } }
	local out = {}
	local open = false
	for _, entry in records do
		local details: any = entry.details
		if entry.id == id and not entry.asCheck then
			open = entry.status == "passed"
		elseif open and (entry.kind == "agent" or entry.kind == "human") then
			open = false
		elseif open and typeof(details) == "table" and typeof(details.commits) == "table" then
			for _, made in details.commits do
				table.insert(out, { sha = tostring(made.sha), subject = tostring(made.subject) })
			end
			open = false
		end
	end
	return out
end

-- An agent node: on arrival it opens its first attempt, preparing a workspace
-- and the packet's data, rendering the packet into packets/ and the
-- workspace's .limen/local/run/packet.md, and pausing for a client. Closed, the
-- attempt is judged by its checks; a failed one opens the next attempt with
-- the feedback while retries remain. Returns nothing while the run waits on a
-- client.
local function visitPulled(d: Drive, declared: Node, closing: types.Closing?, clientNote: { by: string, note: string }?): (NodeRecord?, Result?)
	local cp, dir = d.view.checkpoint, d.view.dir
	local node: Node = resolve.node(declared, cp.state, d.run.inputs)
	if typeof(node.budget) == "string" then
		if cp.working == nil or cp.working.node ~= node.id then
			emit(d, {
				kind = "node.opened",
				node = node.id,
				nodeKind = node.kind,
				role = if typeof(node.role) == "string" and node.role ~= "" then node.role else nil,
			}, node.id, "working")
		end
		return unresolvedBudget(node)
	end
	local implementation = d.implementations.agent[node.run :: string] :: types.Pulled
	local w = cp.working
	if w == nil or w.node ~= node.id then
		emit(d, {
			kind = "node.opened",
			node = node.id,
			nodeKind = node.kind,
			role = if typeof(node.role) == "string" and node.role ~= "" then node.role else nil,
		}, node.id, "working")
		-- Attempts are numbered after every earlier visit's, so none shares a number.
		local before = lastAttempt(d.view.records, node.id)
		-- A node a person asked to be tried again gives its first attempt the
		-- feedback its last one failed on.
		local retried = cp.retry
		cp.retry = nil
		-- What the person who sent the work back said: carried across a review
		-- send-back pass, or kept for the single target of a retry or legacy
		-- checkpoint.
		local told = cp.told
		local activeTold: { by: string, note: string, to: string?, from: string? }? = nil
		if told then
			if told.from then
				if not cp.finalizing and validate.reaches(d.byId, node.id, told.from) then
					activeTold = { by = told.by, note = told.note, to = told.to :: string?, from = told.from :: string? }
				end
			else
				cp.told = nil
				if told.to == node.id then
					activeTold = { by = told.by, note = told.note, to = nil :: string?, from = nil :: string? }
				end
			end
		end
		local fresh: types.Working = {
			node = node.id,
			attempt = before,
			first = before + 1,
			opened = false,
			packets = runtime.jsonArray({}) :: { { attempt: number, sha256: string } },
			feedback = if retried and retried.node == node.id then table.clone(retried.feedback) else {},
			checks = {},
			last = {},
			cost = 0,
			sessions = {},
			state = if node.receives then {} else nil,
			began = os.time(),
			told = activeTold,
		}
		w = fresh
		cp.working = fresh
		cp.checked = {}
	end
	local working = w :: types.Working
	-- How many attempts this visit has opened: a checkpoint from before visits
	-- numbered after each other started each at 1.
	local function made(): number
		return working.attempt - (working.first or 1) + 1
	end

	local function context(): AgentContext
		local state, given = scope(d, node)
		return table.freeze({
			state = if node.receives then working.state :: { [string]: any } else state,
			inputs = d.run.inputs,
			run = d.run,
			node = node,
			tools = d.tools,
			handoffs = given,
			history = if node.history == "none" then {} else table.clone(d.view.records),
			attempt = working.attempt,
			feedback = working.feedback,
			told = working.told,
			committed = committedBy(d.view.records, node.id),
		})
	end

	-- The next attempt opened, or why the node fails instead.
	local function openNext(noted: { by: string, note: string }?): Result?
		local limits = d.run.workflow.limits
		local ceiling = limits and limits.usd
		local budget, unbounded, unpriced = projected(d, node, node.budget)
		if ceiling and unbounded then
			return { ok = false, summary = `stopped before attempt {working.attempt + 1}: {unbounded}` }
		end
		local givenUsd: number? = nil
		if ceiling then
			local capApplies, capGiven, left = capRemaining(d, node, budget, ceiling, cp.cost + working.cost)
			if capApplies then
				if left then
					return {
						ok = false,
						summary = string.format("stopped before attempt %d: $%.4f left, under a quarter of the $%.4f budget", working.attempt + 1, left, budget),
					}
				end
				givenUsd = capGiven
			elseif cp.cost + working.cost + budget > ceiling then
				return {
					ok = false,
					summary = string.format("stopped before attempt %d: $%.4f spent, and up to $%.4f more would pass the ceiling of $%.4f", working.attempt + 1, cp.cost + working.cost, budget, ceiling),
				}
			end
		end
		-- An attempt never replaces another's packet.
		local base = string.format("packets/%s-%d", node.id, working.attempt + 1)
		for _, file in { `{base}.json`, `{base}.md` } do
			if runtime.isFile(`{dir}/{file}`) then
				return { ok = false, summary = `stopped before attempt {working.attempt + 1}: {dir}/{file} already exists, and an attempt never replaces another's files` }
			end
		end
		working.attempt += 1
		if unpriced then
			-- Its dollars go unreported, so the ceiling counted none for it.
			working.unpriced = working.unpriced or {}
			table.insert(working.unpriced :: { number }, working.attempt)
		end
		if givenUsd and givenUsd < budget then
			-- A capped launcher's client is held to what remained, less than
			-- its whole budget.
			working.given = working.given or {}
			table.insert(working.given :: { { attempt: number, usd: number } }, { attempt = working.attempt, usd = givenUsd })
		end
		-- A client note reaches only this attempt, never later attempts or nodes.
		local previousTold = working.told
		if noted then
			working.told = { by = noted.by, note = noted.note, to = node.id }
		end
		local ok, opened = pcall(implementation.open, context())
		if noted then
			working.told = previousTold
		end
		if not ok then
			return { ok = false, summary = `raised: {opened}` }
		end
		local given = opened :: types.Opened
		if not given.ok or given.packet == nil then
			return { ok = false, summary = given.summary or "it opened no packet" }
		end
		if not runtime.isDir(`{dir}/packets`) then
			runtime.makeDir(`{dir}/packets`)
		end
		save(`{dir}/{base}.json`, given.packet)
		local text = implementation.render(runtime.jsonDecode(runtime.readFile(`{dir}/{base}.json`)) :: any)
		runtime.writeFile(`{dir}/{base}.md`, text)
		if given.workspace and runtime.isDir(given.workspace) then
			for _, part in { ".limen", ".limen/local", ".limen/local/run" } do
				local folder = `{given.workspace}/{part}`
				if not runtime.isDir(folder) then
					runtime.makeDir(folder)
				end
			end
			if not runtime.isFile(`{given.workspace}/.limen/.gitignore`) then
				runtime.writeFile(`{given.workspace}/.limen/.gitignore`, "*\n")
			end
			runtime.writeFile(`{given.workspace}/{workflow.PACKET}`, text)
		end
		local sha = runtime.sha256(text)
		working.opened = true
		working.packet = { file = `{base}.md`, data = `{base}.json`, sha256 = sha }
		table.insert(working.packets, { attempt = working.attempt, sha256 = sha })
		local awaitingData: Awaiting = {
			node = node.id,
			kind = "agent",
			attempt = working.attempt,
			packet = `{base}.md`,
			sha256 = sha,
			workspace = given.workspace,
		}
		save(`{dir}/awaiting.json`, awaitingData)
		d.view.awaiting = awaitingData
		if noted then
			emit(d, {
				kind = "attempt.noted",
				node = node.id,
				attempt = working.attempt,
				by = "person",
				name = noted.by,
				note = noted.note,
			}, node.id, "working")
		end
		emit(d, {
			kind = "attempt.started",
			node = node.id,
			attempt = working.attempt,
		}, node.id, "waiting-for-client")
		d.say(`awaiting {node.id} (agent): attempt {working.attempt} waits for a client, its packet in {dir}/{base}.md`)
		return nil
	end

	local checkNodes = checksOf(d, node)
	local function refusedFor(attemptNumber: number): ({ string }, { string })
		local cmds: { string } = {}
		local paths: { string } = {}
		local seenCmd: { [string]: boolean } = {}
		local seenPath: { [string]: boolean } = {}
		for _, session in working.sessions do
			if session.attempt == attemptNumber then
				for _, cmd in session.refusedCommands or {} do
					if not seenCmd[cmd] then
						seenCmd[cmd] = true
						table.insert(cmds, cmd)
					end
				end
				for _, path in session.refusedPaths or {} do
					if not seenPath[path] then
						seenPath[path] = true
						table.insert(paths, path)
					end
				end
			end
		end
		return cmds, paths
	end
	-- The node's visit, once it is done with, whichever way.
	local function finish(result: Result, failedCheck: Node?): (NodeRecord, Result)
		local summary = result.summary
		local count = made()
		local lastCmds, lastPaths = refusedFor(working.attempt)
		local refusedSummary = refusedHelp.summarize(lastCmds, lastPaths)
		if failedCheck then
			local whyRefused = if refusedSummary then ` (refused {refusedSummary})` else ""
			summary = `{count} attempt(s); the last failed {failedCheck.id}{whyRefused}, so {whither(d, failedCheck)}`
		elseif not result.ok and refusedSummary then
			summary = `{summary} (refused {refusedSummary})`
		elseif result.ok and count > 1 then
			summary = `{summary}; attempt {working.attempt}, after {count - 1} failed`
		end
		holdChecks(cp, checkNodes, working.last)
		for key, value in working.state or {} do
			cp.state[key] = value
		end
		local details: { [string]: any } = table.clone(result.details or {})
		details.packets = working.packets
		if #working.sessions > 0 then
			local sessions = {}
			local interruptions = {}
			for _, session in working.sessions do
				table.insert(sessions, sessionSummary(session))
				if session.interrupted then
					table.insert(interruptions, {
						attempt = session.attempt,
						launcher = session.launcher,
						reason = session.reason,
						wait = session.wait,
						transcript = session.transcript,
					})
				end
			end
			details.sessions = sessions
			if #interruptions > 0 then
				details.interruptions = interruptions
			end
		end
		if closing then
			details.closed = { by = closing.by, note = closing.note }
		end
		if working.workspace then
			details.workspace = working.workspace
		end
		if working.unpriced then
			details.unpriced = working.unpriced
		end
		if working.given then
			details.given = working.given
		end
		if not (result.ok and not failedCheck) and #working.feedback > 0 then
			-- What its last attempt was told, for a person who tries it again.
			details.feedback = table.clone(working.feedback)
		end
		local cost = working.cost + (result.cost or 0)
		cp.working = nil
		d.view.awaiting = nil
		if runtime.isFile(`{dir}/awaiting.json`) then
			runtime.removeFile(`{dir}/awaiting.json`)
		end
		return {
			n = 0,
			id = node.id,
			kind = node.kind,
			-- A node its checks failed on its last attempt failed, however its client ended.
			status = statusOf(result.ok and not failedCheck),
			summary = summary,
			seconds = os.time() - working.began,
			attempts = if count > 0 then working.attempt else 0,
			first = if count > 0 and (working.first or 1) > 1 then working.first else nil,
			checks = if #working.checks > 0 then working.checks else nil,
			details = details,
			cost = if cost > 0 then cost else nil,
		},
			result
	end

	if not working.opened then
		local failure = openNext()
		if failure then
			return finish(failure, nil)
		end
		return nil, nil
	end
	if clientNote then
		local failure = openNext(clientNote)
		if failure then
			return finish(failure, nil)
		end
		return nil, nil
	end
	if not closing then
		return nil, nil
	end

	-- The attempt closed: what the client left, then the checks.
	local packet = runtime.jsonDecode(runtime.readFile(`{dir}/{(working.packet :: any).data}`)) :: { [string]: any }
	local ctx = context()
	local closed, value = pcall(implementation.close, ctx, closing, packet)
	local result: Result = if closed then value :: Result else { ok = false, summary = `raised: {value}` }
	result = checkHandoff(d, node, result)
	working.cost += result.cost or 0
	result.cost = nil
	working.opened = false
	-- What the attempt left, before any check runs, for a later recheck.
	if implementation.fingerprint then
		local taken, print_ = pcall(implementation.fingerprint, ctx)
		working.workspace = if taken then print_ else nil
	end
	table.clear(working.last)
	local failedCheck: Node? = nil
	if result.ok then
		local failing, feedback = runChecks(d, node, checkNodes, ctx.state, result, working.attempt, working.checks, working.last)
		if failing then
			failedCheck, working.feedback = failing, feedback :: { string }
		end
	else
		working.feedback = result.feedback or { result.summary }
		d.say(`  {node.id}: attempt {working.attempt} failed: {result.summary}`)
	end
	local refusedCmds, refusedPaths = refusedFor(working.attempt)
	if not (result.ok and not failedCheck) and (#refusedCmds > 0 or #refusedPaths > 0) then
		local extra = refusedHelp.feedback(refusedCmds, refusedPaths, packet)
		if #extra > 0 then
			local combined: { string } = {}
			table.move(extra, 1, #extra, 1, combined)
			table.move(working.feedback, 1, #working.feedback, #combined + 1, combined)
			working.feedback = combined
		end
	end
	if result.ok and not failedCheck then
		return finish(result, nil)
	end
	if made() >= 1 + (node.retries or 0) then
		return finish(result, failedCheck)
	end
	local failure = openNext()
	if failure then
		table.clear(working.last)
		return finish(failure, nil)
	end
	return nil, nil
end

-- Answers a human node by the run's policy, and says which rule chose.
local function decide(d: Drive, node: Node): types.Answer
	local mode = d.run.policy
	local rule = (node.policy :: { [string]: { [string]: string } })[mode]
	local held = validate.CONDITIONS[rule.when](d.view.records)
	return { option = if held then rule.choose else rule["else"], by = "policy", rule = { mode = mode, when = rule.when, held = held } }
end

local function describe(answer: types.Answer): string
	if answer.rule then
		local rule = answer.rule
		return `{answer.option}, chosen by the {rule.mode} policy: {rule.when} {if rule.held then "held" else "did not hold"}`
	end
	local to = if answer.to then ` to {answer.to}` else ""
	return `{answer.option}{to}, answered by {answer.name or "a person"}`
end

-- Why a person's `answer` to the question the run waits at may not send the
-- run back to `to`, or nil when it may. The answer must be the question's own
-- send-back answer, one that leads back to the question; and `to` an agent
-- node a client works that comes before the question and has run, passed or
-- failed. A node earlier than the workflow's own is the person's choice.
local function sendBack(view: View, question: string, answer: string, to: string): string?
	local byId: { [string]: Node } = {}
	for _, node in view.run.workflow.nodes do
		byId[node.id] = node
	end
	local asked = byId[question]
	local on = (asked.on or {}) :: { [string]: string }
	if not on[answer] or not validate.reaches(byId, on[answer], question) then
		local back = {}
		for _, option in asked.options or {} do
			if on[option] and validate.reaches(byId, on[option], question) then
				table.insert(back, option)
			end
		end
		local which = if #back > 0 then `; {question} sends the run back with {table.concat(back, ", ")}` else `, and no answer of {question} does`
		return `{answer} does not send the run back, so it takes no --to{which}`
	end
	local node = byId[to]
	if not node then
		return `{to} is not a node of {view.run.workflow.id}`
	end
	if not validate.reaches(byId, to, question) then
		return `{to} comes after {question}, so the run cannot be sent back to it`
	end
	if node.kind ~= "agent" then
		return `{to} is a {node.kind} node, and only an agent node's work is sent back`
	end
	for _, entry in view.records do
		if entry.id == to and not entry.asCheck then
			return nil
		end
	end
	return `{to} has not run, so there is nothing to send back to`
end

-- The allowed commands of the run: from the brief in state, else from the
-- latest recorded packet of `targetNode` (or any earlier agent node).
local function allowedCommands(d: Drive, targetNode: string): { string }
	local brief = d.view.checkpoint.state.brief
	if typeof(brief) == "table" and typeof(brief.allow) == "table" then
		local out: { string } = {}
		for _, item in brief.allow do
			if typeof(item) == "string" then
				table.insert(out, item)
			end
		end
		if #out > 0 then
			return out
		end
	end
	local function packetCommands(nodeId: string, attempt: number?): { string }?
		if typeof(attempt) ~= "number" or attempt < 1 then
			return nil
		end
		local file = `{d.view.dir}/packets/{nodeId}-{attempt}.json`
		if not runtime.isFile(file) then
			return nil
		end
		local ok, decoded = pcall(decode, file)
		if not ok or typeof(decoded) ~= "table" or typeof((decoded :: any).commands) ~= "table" then
			return nil
		end
		local out: { string } = {}
		for _, item in (decoded :: any).commands do
			if typeof(item) == "string" then
				table.insert(out, item)
			end
		end
		return if #out > 0 then out else nil
	end
	for index = #d.view.records, 1, -1 do
		local entry = d.view.records[index]
		if entry.id == targetNode and not entry.asCheck then
			local found = packetCommands(entry.id, entry.attempts)
			if found then
				return found
			end
		end
	end
	for index = #d.view.records, 1, -1 do
		local entry = d.view.records[index]
		if entry.kind == "agent" and not entry.asCheck then
			local found = packetCommands(entry.id, entry.attempts)
			if found then
				return found
			end
		end
	end
	return {}
end

-- Visits nodes from the checkpoint until the run ends or waits. A person's
-- `answer` to the node the run waits on carries their `note`, if they gave one,
-- and their name, `by`, and the node `to` they send the run back to, if they
-- named one; `closing` closes the agent node the run waits on.
local function drive(d: Drive, answer: string?, note: string?, closing: types.Closing?, by: string?, to: string?)
	local cp, dir = d.view.checkpoint, d.view.dir
	local limits = d.run.workflow.limits
	local maxVisits, maxUsd = limits and limits.visits, limits and limits.usd
	local finally = d.run.workflow.finally

	local function record(entry: NodeRecord)
		cp.visits[entry.id] = (cp.visits[entry.id] or 0) + 1
		cp.sequence += 1
		entry.n = cp.sequence
		save(string.format("%s/nodes/%03d-%s.json", dir, entry.n, entry.id), entry)
		table.insert(d.view.records, entry)
		cp.cost += entry.cost or 0
	end
	-- The run stops: through the workflow's `finally` node when it has one and
	-- is not already there, else at once.
	local function stop(at: string, reason: string)
		cp.told = nil
		cp.stopped = { at = at, reason = reason }
		if finally and not cp.finalizing then
			cp.finalizing, cp.next = true, finally
		else
			cp.next = nil
		end
	end
	-- A node that failed for good: on to its `onFail` node, or the run stops.
	local function failed(node: Node)
		if node.onFail and not cp.finalizing then
			cp.next = node.onFail
		else
			stop(node.id, "failed")
		end
	end
	-- An agent's checks not recorded in their own place, because the run moved
	-- on without reaching them: a failed one counts as its node failing there.
	local function flush(): boolean
		for _, node in d.run.workflow.nodes do
			local pending = cp.checked[node.id]
			if pending and pending.status == "failed" then
				table.clear(cp.checked)
				emit(d, {
					kind = "node.opened",
					node = node.id,
					nodeKind = node.kind,
					role = resolvedRole(d, node),
				}, node.id, "working")
				record(pending)
				failed(node)
				emit(d, {
					kind = "node.closed",
					node = pending.id,
					nodeKind = pending.kind,
					status = pending.status,
					summary = pending.summary,
				}, cp.next or pending.id, "working")
				return true
			end
		end
		table.clear(cp.checked)
		return false
	end

	cp.status = "running"
	while cp.next do
		local node = d.byId[cp.next]
		local pending = cp.checked[node.id]
		if not pending and flush() then
			checkpoint(dir, cp)
			continue
		end
		-- The `finally` visit of a stopped run is never itself stopped by a limit,
		-- nor is an agent node already open for a client.
		local final = cp.finalizing and node.id == finally
		local exempt = final or (cp.working ~= nil and cp.working.node == node.id)
		local visits = cp.visits[node.id] or 0
		if maxVisits and visits >= maxVisits and not exempt then
			stop(node.id, `{node.id} has been visited {visits} time(s), the workflow's limit`)
			-- On disk before the finally node reads the run.
			checkpoint(dir, cp)
			continue
		end
		local declaredBudget: any = resolve.node(node, cp.state, d.run.inputs).budget
		local budget, unbounded = projected(d, node, declaredBudget)
		if maxUsd and unbounded and not exempt then
			stop(node.id, unbounded :: string)
			checkpoint(dir, cp)
			continue
		end
		if maxUsd and not exempt then
			local capApplies, _, left = capRemaining(d, node, budget, maxUsd, cp.cost)
			if capApplies then
				if left then
					stop(node.id, string.format("$%.4f left, under a quarter of the $%.4f budget", left, budget))
					checkpoint(dir, cp)
					continue
				end
			elseif cp.cost + budget > maxUsd then
				stop(node.id, string.format("$%.4f spent, and up to $%.4f more would pass the ceiling of $%.4f", cp.cost, budget, maxUsd))
				checkpoint(dir, cp)
				continue
			end
		end
		local entry: NodeRecord, nextId: string?
		-- An agent node left with a check failing on its last attempt.
		local byCheck = false
		if pending then
			cp.checked[node.id] = nil
			emit(d, {
				kind = "node.opened",
				node = node.id,
				nodeKind = node.kind,
				role = resolvedRole(d, node),
			}, node.id, "working")
			entry, nextId = pending, node.next
			d.say(`{entry.status}  {node.id} ({node.kind}, as a check): {entry.summary}`)
		elseif node.kind == "human" then
			cp.told = nil
			local chosen: types.Answer
			if answer then
				local person: types.Answer = { option = answer, by = "person", note = note, name = by, to = to }
				chosen, answer = person, nil
			elseif d.run.policy == "interactive" then
				emit(d, {
					kind = "node.opened",
					node = node.id,
					nodeKind = node.kind,
					role = resolvedRole(d, node),
				}, node.id, "working")
				cp.status = "awaiting"
				local awaitingData: Awaiting = { node = node.id, question = node.question, options = node.options }
				save(`{dir}/awaiting.json`, awaitingData)
				d.view.awaiting = awaitingData
				emit(d, {
					kind = "answer.awaited",
					node = node.id,
					question = node.question,
					options = node.options,
				}, node.id, "awaiting-answer")
				break
			else
				emit(d, {
					kind = "node.opened",
					node = node.id,
					nodeKind = node.kind,
					role = resolvedRole(d, node),
				}, node.id, "working")
				chosen = decide(d, node)
			end
			emit(d, {
				kind = "answer.given",
				node = node.id,
				option = chosen.option,
				by = chosen.by,
				name = if typeof(chosen.name) == "string" and chosen.name ~= "" then chosen.name else nil,
				to = if typeof(chosen.to) == "string" and chosen.to ~= "" then chosen.to else nil,
				note = if typeof(chosen.note) == "string" and chosen.note ~= "" then chosen.note else nil,
			}, node.id, "working")
			local asked: NodeRecord = { n = 0, id = node.id, kind = node.kind, status = "passed", summary = describe(chosen), seconds = 0, answer = chosen }
			entry = asked
			nextId = chosen.to or (node.on :: { [string]: string })[chosen.option]
			if chosen.by == "person" and string.match(chosen.note or "", "%S") and nextId and validate.reaches(d.byId, nextId :: string, node.id) then
				local found = noteCommands.check(chosen.note :: string, allowedCommands(d, nextId :: string))
				if found then
					d.say(found.warning)
					emit(d, {
						kind = "answer.warned",
						node = node.id,
						to = nextId :: string,
						warning = found.warning,
						commands = runtime.jsonArray(found.disallowed),
						allowed = runtime.jsonArray(found.allowed),
					}, node.id, "working")
				end
				cp.told = { by = by or "a person", note = chosen.note :: string, to = nextId :: string, from = node.id }
			end
			-- Every answer, in the shared state, for the nodes that act on one.
			cp.state.answers = cp.state.answers or {}
			cp.state.answers[node.id] = chosen.option
			cp.state.lastAnswer = { node = node.id, option = chosen.option }
			d.say(`{entry.status}  {node.id} (human): {entry.summary}`)
		else
			local result
			if node.kind == "agent" then
				local clientNote: { by: string, note: string }? = if note
					then { by = if typeof(by) == "string" and string.match(by, "%S") ~= nil then by else "a person", note = note }
					else nil
				note = nil
				local visited, outcome = visitPulled(d, node, closing, clientNote)
				closing = nil
				if visited == nil then
					cp.status = "awaiting"
					break
				end
				entry, result = visited, outcome :: Result
			else
				emit(d, {
					kind = "node.opened",
					node = node.id,
					nodeKind = node.kind,
					role = resolvedRole(d, node),
				}, node.id, "working")
				entry, result = visitCode(d, node)
			end
			if node.handoff and result.ok then
				cp.handoffs[node.id] = result.handoff
				save(`{dir}/handoffs/{node.id}.json`, result.handoff)
			end
			applyPins(d, node.id, result.pins)
			if node.kind == "agent" and entry.status == "failed" then
				-- A check that failed its last attempt is still recorded in its
				-- own place, and the run goes where that check fails to; any
				-- other failure drops the checks of an attempt that failed.
				for _, held in cp.checked do
					byCheck = byCheck or (held.status == "failed" and not final)
				end
				if not byCheck then
					table.clear(cp.checked)
				end
			end
			nextId = node.next
			d.say(`{entry.status}  {node.id} ({node.kind}, {string.format("%.1f", entry.seconds)}s): {entry.summary}`)
		end
		record(entry)
		if final then
			-- The `finally` node has run; the run ends here whatever it found.
			cp.next = nil
		elseif byCheck then
			-- On as before: its checks are recorded as the run reaches them, and
			-- the failing one sends it where that check fails to.
			cp.next = nextId
		elseif entry.status == "failed" then
			failed(node)
		else
			cp.next = nextId
		end
		checkpoint(dir, cp)
		if node.kind == "human" then
			d.view.awaiting = nil
			if runtime.isFile(`{dir}/awaiting.json`) then
				runtime.removeFile(`{dir}/awaiting.json`)
			end
		end
		emit(d, {
			kind = "node.closed",
			node = entry.id,
			nodeKind = entry.kind,
			status = entry.status,
			summary = entry.summary,
		}, cp.next or entry.id, "working")
		if not cp.next and cp.status == "running" and not cp.stopped and flush() then
			checkpoint(dir, cp)
		end
	end
	if cp.status == "running" then
		cp.status = if cp.stopped then "stopped" else "finished"
	end
	checkpoint(dir, cp)
	if cp.status == "finished" then
		emitEnded(d, { kind = "run.finished" })
	elseif cp.status == "stopped" then
		emitEnded(d, {
			kind = "run.stopped",
			node = if cp.stopped and cp.stopped.at ~= "" then cp.stopped.at else nil,
			reason = if cp.stopped and cp.stopped.reason ~= "" then cp.stopped.reason else nil,
		})
	end
end

-- What a person asks for when they ask a failed agent node to be judged again.
export type RecheckRequest = {
	node: string,
	note: string,
	-- Who asked.
	by: string,
	-- The framework's commit the checks run at.
	commit: string,
}

-- The files in one fingerprint and not the other, in order.
local function differences(a: types.Fingerprint, b: types.Fingerprint): { string }
	local seen: { [string]: number } = {}
	for _, file in a.files do
		seen[file] = (seen[file] or 0) + 1
	end
	for _, file in b.files do
		seen[file] = (seen[file] or 0) - 1
	end
	local out = {}
	for file, count in seen do
		if count ~= 0 then
			table.insert(out, file)
		end
	end
	table.sort(out)
	return out
end

-- Judges a failed agent node again: every one of its checks, on its workspace
-- as it stands, with no new attempt, no client and no spend. Refused, naming
-- why, unless the run is paused, the node's last attempt failed a check
-- rather than timing out or running out of budget, and the workspace is as
-- that attempt left it. The recheck is recorded as its own entry, whatever
-- it finds; when every check passes the run goes on to the node's `next`,
-- and when one fails the run stays where it was. True when it passed.
local function recheck(d: Drive, request: RecheckRequest): (boolean?, string?)
	local cp, dir = d.view.checkpoint, d.view.dir
	if cp.status ~= "awaiting" then
		return nil, `the run is {cp.status}, not paused, so nothing is rechecked`
	end
	local declared = d.byId[request.node]
	if not declared or declared.kind ~= "agent" then
		return nil, `{request.node} is not an agent node of {d.run.workflow.id}`
	end
	if cp.working and cp.working.node == request.node then
		local open = cp.working :: types.Working
		for _, session in open.sessions do
			if session.attempt == open.attempt and session.timedOut then
				return nil, `{request.node}'s attempt {open.attempt} timed out, so its work may be unfinished, and the node waits on that attempt: resume it with a client`
			end
		end
		return nil, `{request.node} is still open for a client, so it has not failed`
	end
	-- The node's last visit, and whether a recheck since passed it.
	local found: NodeRecord? = nil
	local passedSince = false
	for _, entry in d.view.records do
		if entry.id == request.node and not entry.asCheck then
			if entry.recheck then
				passedSince = passedSince or entry.status == "passed"
			else
				found, passedSince = entry, false
			end
		end
	end
	if not found then
		return nil, `{request.node} has not run`
	end
	if passedSince then
		return nil, `{request.node} passed a recheck already`
	end
	-- A node its checks failed on its last attempt, or one whose next attempt
	-- was refused after that; either way a check failed it.
	local last = found :: NodeRecord
	local attempt = last.attempts or 0
	local failedCheck: types.CheckRecord? = nil
	for _, check in last.checks or {} do
		if check.attempt == attempt and not check.ok then
			failedCheck = check
		end
	end
	if last.status ~= "failed" and not failedCheck then
		return nil, `{request.node}'s last visit passed, so there is nothing to judge again`
	end
	local details: any = last.details or {}
	for _, session in details.sessions or {} do
		if session.attempt == attempt and session.timedOut then
			return nil, `{request.node}'s attempt {attempt} timed out, so its work may be unfinished: answer it, or let it run again`
		end
		if session.attempt == attempt and session.exhausted then
			return nil, `{request.node}'s attempt {attempt} ran out of budget, so its work may be unfinished: answer it, or let it run again`
		end
	end
	if not failedCheck then
		return nil, `{request.node}'s attempt {attempt} failed no check ({last.summary}), so a recheck has nothing to judge again`
	end
	local implementation = d.implementations.agent[declared.run :: string]
	if not implementation or not implementation.fingerprint then
		return nil, `{request.node} keeps no record of its workspace, so whether it changed cannot be told`
	end
	local pulled = implementation
	local node: Node = resolve.node(declared, cp.state, d.run.inputs)
	local state, given = scope(d, node)
	local ctx: AgentContext = table.freeze({
		state = state,
		inputs = d.run.inputs,
		run = d.run,
		node = node,
		tools = d.tools,
		handoffs = given,
		history = {},
		attempt = attempt,
		feedback = {},
	})
	local now = (pulled.fingerprint :: (AgentContext) -> types.Fingerprint?)(ctx)
	local before: types.Fingerprint? = details.workspace or (if pulled.recorded then pulled.recorded(last) else nil)
	if not now then
		return nil, `{request.node}'s workspace is gone`
	end
	if not before then
		return nil, `{request.node}'s attempt {attempt} recorded nothing of its workspace, so whether it changed cannot be told`
	end
	local was, is = before :: types.Fingerprint, now :: types.Fingerprint
	local changed = differences(was, is)
	if #changed > 0 then
		return nil, `the workspace changed since attempt {attempt} closed: {table.concat(changed, ", ")}`
	end
	if was.head and is.head and was.head ~= is.head then
		return nil, `the workspace changed since attempt {attempt} closed: it stands on {string.sub(is.head, 1, 7)}, not {string.sub(was.head, 1, 7)}`
	end
	if was.sha256 and was.sha256 ~= is.sha256 then
		return nil, `the workspace changed since attempt {attempt} closed: the same files, with other contents`
	end

	local began = os.clock()
	emit(d, { kind = "run.resumed", node = node.id }, node.id, "working")
	emit(d, {
		kind = "node.opened",
		node = node.id,
		nodeKind = node.kind,
		role = if typeof(node.role) == "string" and node.role ~= "" then node.role else nil,
	}, node.id, "working")
	local checkNodes = checksOf(d, node)
	local checks: { types.CheckRecord } = {}
	local held: { [string]: { result: Result, seconds: number } } = {}
	local result: Result = { ok = true, summary = "", handoff = cp.handoffs[node.id] }
	local failing = runChecks(d, node, checkNodes, state, result, attempt, checks, held)
	local ok = failing == nil
	local verdict = if failing then held[failing.id].result.summary else `every check passed, {#checkNodes} of {#checkNodes}`
	local first = failedCheck :: types.CheckRecord
	local entry: NodeRecord = {
		n = 0,
		id = node.id,
		kind = node.kind,
		status = statusOf(ok),
		summary = if failing then `rechecked attempt {attempt}, and {failing.id} still fails: {verdict}` else `rechecked attempt {attempt}: {verdict}`,
		seconds = os.clock() - began,
		attempts = attempt,
		checks = checks,
		recheck = {
			by = request.by,
			note = request.note,
			commit = request.commit,
			attempt = attempt,
			before = { check = first.node, summary = first.summary },
			after = { ok = ok, check = if failing then failing.id else nil, summary = verdict },
			compared = if was.sha256 then "hash" else "files",
		},
	}
	cp.sequence += 1
	entry.n = cp.sequence
	save(string.format("%s/nodes/%03d-%s.json", dir, entry.n, entry.id), entry)
	table.insert(d.view.records, entry)
	d.say(`{entry.status}  {node.id} (recheck): {entry.summary}`)
	if not ok then
		checkpoint(dir, cp)
		emit(d, {
			kind = "node.closed",
			node = node.id,
			nodeKind = node.kind,
			status = entry.status,
			summary = entry.summary,
		}, if d.view.awaiting then d.view.awaiting.node else node.id, "awaiting-answer")
		return false, nil
	end
	-- As though the attempt had passed: its checks go to their own place, and
	-- the run takes the node's `next`.
	table.clear(cp.checked)
	holdChecks(cp, checkNodes, held)
	cp.working = nil
	cp.next = node.next
	cp.status = "running"
	d.view.awaiting = nil
	if runtime.isFile(`{dir}/awaiting.json`) then
		runtime.removeFile(`{dir}/awaiting.json`)
	end
	checkpoint(dir, cp)
	emit(d, {
		kind = "node.closed",
		node = node.id,
		nodeKind = node.kind,
		status = entry.status,
		summary = entry.summary,
	}, cp.next or node.id, "working")
	return true, nil
end

-- What a person asks for when they ask a failed agent node to be tried again.
export type RetryRequest = {
	node: string,
	note: string,
	-- Who asked.
	by: string,
	-- The framework's commit the attempt runs at.
	commit: string,
}

-- A failed agent node tried again, from the question its failure led the run
-- to: a new visit, its attempt numbered after its last, given the feedback its
-- last attempt failed on, under every limit and ceiling a visit keeps. The
-- person's asking is recorded as the question's own entry, and the run goes
-- on from the node. Nil when it may, else why not.
local function retry(d: Drive, request: RetryRequest): string?
	local cp, dir, awaiting = d.view.checkpoint, d.view.dir, d.view.awaiting
	if cp.status ~= "awaiting" or not awaiting then
		return `the run is {cp.status}, not waiting on a person, so nothing is retried`
	end
	if awaiting.kind == "agent" then
		return `the run waits on a client at {awaiting.node}, not on a person, so nothing is retried: resume it with a client`
	end
	local declared = d.byId[request.node]
	if not declared or declared.kind ~= "agent" then
		return `{request.node} is not an agent node of {d.run.workflow.id}`
	end
	-- Its last visit, and where that is in the record.
	local found: NodeRecord?, at = nil, 0
	for index, entry in d.view.records do
		if entry.id == request.node and not entry.asCheck and not entry.recheck then
			found, at = entry, index
		end
	end
	if not found then
		return `{request.node} has not run`
	end
	local last = found :: NodeRecord
	if last.status ~= "failed" then
		return `{request.node}'s last visit passed, so there is nothing to retry`
	end
	-- Only its own checks may follow it; anything else that passed since means
	-- the run went on from its failure.
	local own = declared.checks or {}
	for index = at + 1, #d.view.records do
		local entry = d.view.records[index]
		if entry.status == "passed" and entry.id == request.node then
			return `{request.node} passed a recheck since it failed, so there is nothing to retry`
		elseif entry.status == "passed" and not (entry.asCheck and table.find(own, entry.id)) then
			return `{entry.id} passed since {request.node} failed, so the run has gone on from it`
		end
	end
	-- What its last attempt was told, or, in a record that kept none, what
	-- its checks said of that attempt.
	local details: any = last.details or {}
	local feedback: { string } = {}
	if typeof(details.feedback) == "table" then
		for _, item in details.feedback do
			table.insert(feedback, tostring(item))
		end
	else
		for _, check in last.checks or {} do
			if check.attempt == last.attempts and not check.ok then
				table.insert(feedback, check.summary)
			end
		end
	end
	if #feedback == 0 then
		table.insert(feedback, last.summary)
	end
	local attempt = lastAttempt(d.view.records, request.node) + 1
	emit(d, { kind = "run.resumed", node = awaiting.node }, awaiting.node, "working")
	local entry: NodeRecord = {
		n = 0,
		id = awaiting.node,
		kind = "human",
		status = "passed",
		summary = `retry {request.node} as attempt {attempt}, asked by {request.by}: {request.note}`,
		seconds = 0,
		retry = { node = request.node, by = request.by, note = request.note, commit = request.commit, attempt = attempt },
	}
	cp.visits[entry.id] = (cp.visits[entry.id] or 0) + 1
	cp.sequence += 1
	entry.n = cp.sequence
	save(string.format("%s/nodes/%03d-%s.json", dir, entry.n, entry.id), entry)
	table.insert(d.view.records, entry)
	d.say(`{entry.status}  {entry.id} (human): {entry.summary}`)
	cp.retry = { node = request.node, feedback = feedback }
	cp.told = { by = request.by, note = request.note, to = request.node }
	table.clear(cp.checked)
	cp.working = nil
	cp.next = request.node
	cp.status = "running"
	d.view.awaiting = nil
	if runtime.isFile(`{dir}/awaiting.json`) then
		runtime.removeFile(`{dir}/awaiting.json`)
	end
	checkpoint(dir, cp)
	emit(d, {
		kind = "node.closed",
		node = entry.id,
		nodeKind = entry.kind,
		status = entry.status,
		summary = entry.summary,
	}, cp.next or entry.id, "working")
	return nil
end

export type CreateOptions = {
	file: string,
	root: string,
	-- Where run directories go; root/runs by default.
	runs: string?,
	inputs: { [string]: any },
	policy: Mode?,
	-- What a launcher pins of the client it will start.
	client: types.HarnessPins?,
	implementations: Implementations,
	log: ((string) -> ())?,
}

local function stamp(): string
	return os.date("!%Y%m%dT%H%M%SZ") :: string
end

-- Every way `inputs` differ from what the workflow declares.
local function checkInputs(wf: Workflow, inputs: { [string]: any }): { string }
	local issues = {}
	local declared = wf.inputs or {}
	for name in inputs do
		if not declared[name] then
			table.insert(issues, `inputs.{name}: {wf.id} takes no input called {name}`)
		end
	end
	for name, kind in declared do
		local value = inputs[name]
		local optional = string.sub(kind, -1) == "?"
		local base = string.gsub(kind, "%?$", "")
		if value == nil then
			if not optional then
				table.insert(issues, `inputs.{name}: is required`)
			end
		elseif (base == "list") ~= (typeof(value) == "table") then
			table.insert(issues, `inputs.{name}: expected a {base}`)
		end
	end
	table.sort(issues)
	return issues
end

-- A new run of a workflow: its directory, run.json, and a checkpoint at the
-- start node. No node runs until it is resumed.
function workflow.create(options: CreateOptions): View
	local wf, issues = workflow.load(options.file, options.implementations, options.root)
	if not wf then
		error(table.concat(issues, "\n"), 0)
	end
	local policy: Mode = options.policy or "interactive"
	if not validate.MODES[policy] then
		error(`{policy} is not a mode: a run is interactive or chained`, 0)
	end
	local inputIssues = checkInputs(wf, options.inputs)
	if #inputIssues > 0 then
		error(table.concat(inputIssues, "\n"), 0)
	end
	local runs = options.runs or `{options.root}/runs`
	events.sweep(runs)
	local id = `{stamp()}-{string.sub(runtime.sha256(options.file .. tostring(os.clock()) .. tostring(math.random())), 1, 6)}`
	local dir = `{runs}/{id}`
	for _, path in { runs, dir, `{dir}/nodes`, `{dir}/handoffs` } do
		if not runtime.isDir(path) then
			runtime.makeDir(path)
		end
	end
	local run: Run = {
		id = id,
		workflow = wf,
		name = `{wf.id}@{wf.version}`,
		file = options.file,
		root = options.root,
		inputs = options.inputs,
		policy = policy,
		runtime = runtime.name,
		harness = options.client,
		started = os.date("!%Y-%m-%dT%H:%M:%SZ") :: string,
		pins = {},
	}
	save(`{dir}/run.json`, run)
	local cp: Checkpoint = { status = "running", next = wf.start, sequence = 0, visits = {}, cost = 0, state = {}, handoffs = {}, checked = {} }
	checkpoint(dir, cp)
	local startTarget = if typeof(options.inputs.target) == "string" and options.inputs.target ~= "" then options.inputs.target else nil
	local seq, at = events.append(dir, id, {
		kind = "run.started",
		workflow = wf.id,
		version = wf.version,
		policy = policy,
		target = startTarget,
	}, { say = options.log })
	if seq and at then
		local entry = events.activeEntry(dir, run, cp, nil, seq, at, wf.start, "working")
		events.updateIndex(events.runsDirOf(dir), { kind = "upsert", entry = entry }, options.log)
	end
	return workflow.read(dir)
end

export type ResumeOptions = {
	dir: string,
	-- The answer to the `human` node the run awaits.
	answer: string?,
	-- What the person says with their answer, or to the next attempt of an
	-- agent node waiting on a client.
	note: string?,
	-- The node a send-back answer sends the run to, in place of the one the
	-- workflow names for it.
	to: string?,
	-- Who the person is, for a send-back answer or a note to a waiting client.
	by: string?,
	-- Closes the agent node the run waits on, judging what its client left.
	closing: types.Closing?,
	-- Stops a run that has not ended, where it waits, through the workflow's
	-- `finally` node, as any stopped run ends.
	stop: boolean?,
	-- Why the run is stopped, recorded with it; "stopped by a person" when absent.
	reason: string?,
	-- Judges a failed agent node again, on its workspace as it stands.
	recheck: RecheckRequest?,
	-- Tries a failed agent node again, from the question the run waits at.
	retry: RetryRequest?,
	-- Whether the client that will work any attempt this resume opens reports
	-- what it spends, as its launcher says; nil when no launcher starts one.
	spend: boolean?,
	-- Whether that launcher is capped: its command fills a `{usd}` placeholder,
	-- so its client is told a dollar limit and stops there.
	capped: boolean?,
	implementations: Implementations,
	-- Receives one line per node as it finishes.
	log: ((string) -> ())?,
}

-- Whether `answer` at `view`'s current wait is `stop` taken at a client wait,
-- where there is no menu of options to take it from: it stops the run
-- exactly as `--stop` does, never opening a client. A `human` wait's own
-- `stop` option, if its workflow declares one, is left to its menu.
function workflow.stopsAtClient(view: View, answer: string?): boolean
	local cp = view.checkpoint
	return answer == "stop" and cp.status == "awaiting" and view.awaiting ~= nil and view.awaiting.kind == "agent"
end

-- Drives a run from its checkpoint: a new one from its start, a crashed one
-- from the first node it did not finish, a waiting one from its `human` node
-- with an answer. Writes report.md from the run directory once it stops.
-- Returns the run as it then is, or nil and why the resume was refused.
function workflow.resume(options: ResumeOptions): (View?, string?)
	events.sweep(events.runsDirOf(options.dir))
	local view = workflow.read(options.dir)
	local cp = view.checkpoint
	local rechecking: RecheckRequest?, retrying: RetryRequest? = options.recheck, options.retry
	local stopAtClient = workflow.stopsAtClient(view, options.answer)
	if (options.stop or stopAtClient) and not rechecking and not retrying then
		if options.closing ~= nil or options.note ~= nil or options.to ~= nil or (options.stop and options.answer ~= nil) then
			return nil, "a stop goes alone, with no answer, no note and no client closing a node"
		end
		if cp.status == "finished" or cp.status == "stopped" then
			return nil, `the run is {cp.status} already`
		end
		local at = if view.awaiting then view.awaiting.node elseif cp.working then cp.working.node else (cp.next or "its start")
		local reason = options.reason or "stopped by a person"
		local _, issues = validate.workflow(view.run.workflow, options.implementations, view.run.root)
		local finally = if #issues == 0 then view.run.workflow.finally else nil
		cp.stopped = { at = at, reason = reason }
		cp.working = nil
		cp.told = nil
		cp.finalizing = if finally then true else nil
		cp.next = finally
		if runtime.isFile(`{options.dir}/awaiting.json`) then
			runtime.removeFile(`{options.dir}/awaiting.json`)
		end
		if not finally then
			cp.status = "stopped"
			checkpoint(options.dir, cp)
			local say = options.log or function(_line: string) end
			local tracker: events.Tracker = { seq = events.lastSeq(options.dir) }
			events.append(options.dir, view.run.id, {
				kind = "run.stopped",
				node = if at ~= "" then at else nil,
				reason = if reason ~= "" then reason else nil,
			}, { tracker = tracker, say = say })
			events.updateIndex(events.runsDirOf(options.dir), { kind = "remove", id = view.run.id }, say)
			local final = workflow.read(options.dir)
			local render = options.implementations.report[view.run.workflow.report or ""] or report.render
			runtime.writeFile(`{options.dir}/report.md`, render(final))
			return final, nil
		end
		cp.status = "running"
		checkpoint(options.dir, cp)
		view = workflow.read(options.dir)
		cp = view.checkpoint
		-- The stop is spent: driving on to `finally` takes no answer of its own,
		-- whether this stop came as `--stop` or as `stop` at a client wait.
		options = table.clone(options)
		options.answer = nil
	else
		local _, issues = validate.workflow(view.run.workflow, options.implementations, view.run.root)
		if #issues > 0 then
			return nil, table.concat(issues, "\n")
		end
	end
	if rechecking or retrying then
		local what = if rechecking then "recheck" else "retry"
		if options.answer ~= nil or options.closing ~= nil or options.stop or (rechecking and retrying) then
			return nil, `a {what} goes alone, with no answer, no stop, no other recheck or retry, and no client closing a node`
		end
		local note = if rechecking then rechecking.note elseif retrying then retrying.note else nil
		if string.match(note or "", "%S") == nil then
			return nil, if rechecking
				then "a recheck says why: give --note with the reason the node is judged again"
				else "a retry says why: give --note with the reason the node is tried again"
		end
		local run = table.clone(view.run) :: any
		run.dir = options.dir
		local byId: { [string]: Node } = {}
		for _, node in view.run.workflow.nodes do
			byId[node.id] = node
		end
		local say = options.log or function(_line: string) end
		local d: Drive = {
			view = view,
			run = table.freeze(run),
			byId = byId,
			implementations = options.implementations,
			tools = workflow.tools(say),
			say = say,
			spend = options.spend,
			capped = options.capped,
			tracker = { seq = events.lastSeq(options.dir) },
		}
		if retrying then
			local refused = retry(d, retrying)
			if refused then
				return nil, refused
			end
			drive(d, nil, nil, nil)
		elseif rechecking then
			local passed, refused = recheck(d, rechecking)
			if passed == nil then
				return nil, refused
			end
			if passed then
				drive(d, nil, nil, nil)
			end
		end
		local final = workflow.read(options.dir)
		local render = options.implementations.report[view.run.workflow.report or ""] or report.render
		runtime.writeFile(`{options.dir}/report.md`, render(final))
		return final, nil
	end
	if options.to ~= nil and options.answer == nil then
		return nil, "--to says where a send-back answer sends the run: give --answer too"
	end
	if options.note ~= nil and options.answer == nil then
		if options.closing ~= nil then
			return nil, "a note for a waiting client goes alone, with no client closing a node"
		end
		if cp.status ~= "awaiting" or not view.awaiting then
			return nil, `the run is {cp.status}, not waiting on a client at an agent node, so the note has nowhere to go`
		end
		if view.awaiting.kind ~= "agent" or not (cp.working and cp.working.opened) then
			return nil, `the run waits on a person at {view.awaiting.node}, not on a client at an agent node: a note goes with an answer, a recheck or a retry`
		end
		if string.match(options.note, "%S") == nil then
			return nil, "a note for a waiting client must not be empty"
		end
	end
	if cp.status == "awaiting" then
		local awaiting = view.awaiting :: Awaiting
		if awaiting.kind == "agent" then
			if options.answer ~= nil then
				return nil, `{awaiting.node} waits on a client, not an answer: it closes with limen work done`
			end
			if options.closing == nil and options.note == nil then
				return view, nil
			end
		else
			if options.closing ~= nil then
				return nil, `{awaiting.node} waits on a person's answer, and no client works it`
			end
			if options.answer == nil then
				return view, nil
			end
			local options_ = awaiting.options :: { string }
			if not table.find(options_, options.answer) then
				return nil, `{options.answer} is not an answer {awaiting.node} takes; it takes {table.concat(options_, ", ")}`
			end
			if options.to ~= nil then
				local refused = sendBack(view, awaiting.node, options.answer :: string, options.to)
				if refused then
					return nil, refused
				end
			end
		end
	elseif options.answer ~= nil then
		return nil, `the run is {cp.status}, not waiting on an answer`
	elseif options.closing ~= nil then
		return nil, `the run is {cp.status}, and no agent node is open for a client`
	end
	if cp.status == "finished" or cp.status == "stopped" then
		return view, nil
	end
	local run = table.clone(view.run) :: any
	run.dir = options.dir
	local byId: { [string]: Node } = {}
	for _, node in view.run.workflow.nodes do
		byId[node.id] = node
	end
	local say = options.log or function(_line: string) end
	local d: Drive = {
		view = view,
		run = table.freeze(run),
		byId = byId,
		implementations = options.implementations,
		tools = workflow.tools(say),
		say = say,
		spend = options.spend,
		capped = options.capped,
		tracker = { seq = events.lastSeq(options.dir) },
	}
	local isInitialStart = d.tracker.seq == 1
		and cp.sequence == 0
		and cp.status == "running"
		and cp.working == nil
		and cp.stopped == nil
		and not options.stop
	if not isInitialStart then
		local resumeNode = (view.awaiting and view.awaiting.node)
			or (cp.working and cp.working.node)
			or cp.next
			or (cp.stopped and cp.stopped.at)
		emit(d, { kind = "run.resumed", node = resumeNode }, cp.next or resumeNode, "working")
	end
	-- Read past the checks above, which narrow each to a type no wider than it was.
	local given = options :: any
	local answer: string?, to: string? = given.answer, given.to
	drive(d, answer, options.note, options.closing, options.by, to)
	local final = workflow.read(options.dir)
	local render = options.implementations.report[view.run.workflow.report or ""] or report.render
	runtime.writeFile(`{options.dir}/report.md`, render(final))
	return final, nil
end

-- The packet of the agent node a run waits on, rendered again from the run
-- directory alone, and whether it is the packet the run recorded, byte for
-- byte. Nil and why, when no packet waits.
function workflow.packet(dir: string, implementations: Implementations): (string?, string?)
	local view = workflow.read(dir)
	local working = view.checkpoint.working
	if not working or not working.opened or not working.packet then
		return nil, `the run is {view.checkpoint.status}, and no agent node waits for a client`
	end
	local node: Node? = nil
	for _, candidate in view.run.workflow.nodes do
		if candidate.id == working.node then
			node = candidate
		end
	end
	local implementation = implementations.agent[(node :: Node).run :: string]
	if not implementation then
		return nil, `{working.node} runs no implementation a client works`
	end
	local data = runtime.jsonDecode(runtime.readFile(`{dir}/{working.packet.data}`)) :: any
	local text = implementation.render(data)
	if runtime.sha256(text) ~= working.packet.sha256 then
		return nil, `{working.node}'s packet renders differently from the one recorded, {working.packet.sha256}`
	end
	return text, nil
end

-- Why a client's word that the node the run waits on is done would be
-- refused, before anything closes; empty when it would not.
function workflow.ready(dir: string, implementations: Implementations): { string }
	local view = workflow.read(dir)
	local working = view.checkpoint.working
	if not working or not working.opened or not working.packet then
		return { `the run is {view.checkpoint.status}, and no agent node waits for a client` }
	end
	local implementation: any = nil
	for _, node in view.run.workflow.nodes do
		if node.id == working.node then
			implementation = implementations.agent[node.run :: string]
		end
	end
	if not implementation or not implementation.ready then
		return {}
	end
	local data = runtime.jsonDecode(runtime.readFile(`{dir}/{working.packet.data}`)) :: any
	local issues: { string } = implementation.ready(workflow.tools(function(_line: string) end), data)
	return issues
end

-- The files the role of the agent node the run waits on may read in its
-- workspace, as its implementation tells them, under `folder` when one is
-- given. Nil and why, when no node waits or its implementation cannot tell.
function workflow.files(dir: string, implementations: Implementations, folder: string?): ({ string }?, string?)
	local view = workflow.read(dir)
	local cp = view.checkpoint
	local working = cp.working
	if not working or not working.opened or not working.packet then
		return nil, `the run is {cp.status}, and no agent node waits for a client`
	end
	local declared: Node? = nil
	for _, candidate in view.run.workflow.nodes do
		if candidate.id == working.node then
			declared = candidate
		end
	end
	local implementation = implementations.agent[(declared :: Node).run :: string]
	if not implementation or not implementation.files then
		return nil, `{working.node} cannot tell which files its role may read`
	end
	local node: Node = resolve.node(declared :: Node, working.state or cp.state, view.run.inputs)
	local given: { [string]: unknown } = {}
	for _, sender in node.receives or {} do
		given[sender] = cp.handoffs[sender]
	end
	local run = table.clone(view.run) :: any
	run.dir = dir
	local ctx: AgentContext = table.freeze({
		state = if node.receives then working.state or {} else cp.state,
		inputs = view.run.inputs,
		run = table.freeze(run),
		node = node,
		tools = workflow.tools(function(_line: string) end),
		handoffs = given,
		history = {},
		attempt = working.attempt,
		feedback = working.feedback,
	})
	local packet = runtime.jsonDecode(runtime.readFile(`{dir}/{working.packet.data}`)) :: any
	local list = implementation.files :: (AgentContext, { [string]: any }, string?) -> ({ string }?, string?)
	return list(ctx, packet, folder)
end

-- A client's session on the agent node the run waits on, kept with the
-- attempt: its spend counts toward the node, and the state the node's checks
-- read holds its events. Clears the node's launcher.
function workflow.client(dir: string, session: types.ClientSession, log: ((string) -> ())?)
	local view = workflow.read(dir)
	local cp = view.checkpoint
	local working = cp.working
	if not working then
		error(`the run is {cp.status}, and no agent node is open for a client`, 2)
	end
	table.insert(working.sessions, session)
	working.cost += session.cost or 0
	working.launched = nil
	local state = working.state or cp.state
	state.sessions = state.sessions or {}
	table.insert(state.sessions, {
		node = working.node,
		attempt = session.attempt,
		launcher = session.launcher,
		workspace = session.workspace,
		commands = session.commands,
		init = session.init,
		events = session.events or {},
		transcript = session.transcript,
		cost = session.cost or 0,
		turns = session.turns or 0,
		seconds = session.seconds,
		ok = session.ok,
		reason = session.reason,
		output = session.output,
		interrupted = session.interrupted,
		refused = session.refused,
		refusedCommands = session.refusedCommands,
		refusedPaths = session.refusedPaths,
		wait = session.wait,
		model = session.model,
		reported = session.reported,
		reportError = session.reportError,
	})
	checkpoint(dir, cp)
	local seq, at = events.append(dir, view.run.id, {
		kind = "session.ended",
		node = working.node,
		attempt = session.attempt,
		launcher = if typeof(session.launcher) == "string" and session.launcher ~= "" then session.launcher else nil,
		outcome = events.sessionOutcome(session),
		reason = if typeof(session.reason) == "string" and session.reason ~= "" then session.reason else nil,
		reported = if session.reported and session.reported.models and #session.reported.models > 0
			then { models = runtime.jsonArray(session.reported.models) }
			else nil,
		reportError = if typeof(session.reportError) == "string" and session.reportError ~= "" then session.reportError else nil,
	}, { say = log })
	if seq and at then
		local entry = events.activeEntry(dir, view.run, cp, view.awaiting, seq, at, working.node, "waiting-for-client")
		events.updateIndex(events.runsDirOf(dir), { kind = "upsert", entry = entry }, log)
	end
end

-- Marks the attempt the run waits on as worked by a launcher's client, or,
-- with nil, as worked by none. `limen work done` reads it, and leaves closing a
-- launched attempt to whoever launched it.
function workflow.launch(dir: string, launched: { launcher: string, attempt: number, transcript: string?, model: string? }?, log: ((string) -> ())?)
	local view = workflow.read(dir)
	local cp = view.checkpoint
	if not cp.working then
		error(`the run is {cp.status}, and no agent node is open for a client`, 2)
	end
	cp.working.launched = launched
	checkpoint(dir, cp)
	if launched then
		local model = if typeof(launched.model) == "string" and launched.model ~= "" then launched.model else nil
		local pins = view.run.pins :: { [string]: any }
		if pins == nil then
			pins = {}
			view.run.pins = pins
		end
		if pins.launcher == nil then
			local nextPins: { [string]: schema.PinValue } = { launcher = launched.launcher }
			pins.launcher = launched.launcher
			if model then
				pins.model = model
				nextPins.model = model
			end
			saveRun(dir, view.run)
			events.append(dir, view.run.id, {
				kind = "run.pinned",
				node = cp.working.node,
				pins = nextPins,
			}, { say = log })
		end
		local seq, at = events.append(dir, view.run.id, {
			kind = "session.started",
			node = cp.working.node,
			attempt = launched.attempt,
			launcher = launched.launcher,
			model = model,
			transcript = if typeof(launched.transcript) == "string" and launched.transcript ~= "" then launched.transcript else nil,
		}, { say = log })
		if seq and at then
			local entry = events.activeEntry(dir, view.run, cp, view.awaiting, seq, at, cp.working.node, "working")
			events.updateIndex(events.runsDirOf(dir), { kind = "upsert", entry = entry }, log)
		end
	end
end

return table.freeze(workflow)
