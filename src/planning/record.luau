--!strict
-- A run's record: a view of the run, as a trace is of a run in an agent
-- framework. `build` reads the run directory alone, with no clock, no
-- environment and no reading of the target, into a typed record: the brief,
-- the inputs and pins, every visit, each gate's last result, the agent's
-- claims beside those results, the handoffs, and every answer to a `human`
-- node with the note a person gave with it. The record node keeps it as
-- record.json in the run directory, and `render` turns it into Markdown
-- through a template the target's pack names. The date it gives is the one
-- the record node pinned into run.json, and the node's own visit is left out,
-- so building and rendering again from the directory gives the same bytes.

local briefs = require("@brief")
local commandLogs = require("@workflow/logs")
local gates = require("@gates")
local template = require("@template")
local workflow = require("@workflow/types")

type View = workflow.View
type NodeRecord = workflow.NodeRecord

local record = {}

-- The shape's version, which a template may test. From 2, `flags`: each flag
-- the brief raised, with the answer the work gave it.
record.VERSION = 2

-- What each built-in gate verifies, read from src/gates/ so one table owns it.
local CLAIMS = gates.CLAIMS

record.CLAIMS = CLAIMS

-- Words in an agent's answer that make a sentence a claim about a gate: a
-- keyword heuristic, said as one wherever it is shown.
local SAYS: { [string]: { string } } = {
	commands = { "test", "build", "pass", "green", "done when" },
	ownership = { "own", "only changed", "only touched" },
	["commit-rules"] = { "message", "conventional" },
	paths = { "outside", "path" },
	clearance = { "handoff" },
	comments = { "comment" },
	plan = { "plan", "commit" },
}

local function sentences(text: string): { string }
	local out = {}
	for sentence in string.gmatch(string.gsub(text, "\r?\n", " ") .. " ", "(.-[%.!?])%s") do
		local trimmed = string.match(sentence, "^%s*(.-)%s*$") :: string
		if trimmed ~= "" then
			table.insert(out, trimmed)
		end
	end
	return out
end

-- The fence that holds `text` verbatim: longer than any run of backticks in it.
local function fence(text: string): string
	local longest = 2
	for run in string.gmatch(text, "`+") do
		longest = math.max(longest, #run)
	end
	return string.rep("`", longest + 1)
end

local function short(sha: unknown): string
	return if typeof(sha) == "string" then string.sub(sha, 1, 7) else ""
end

-- Each gate's last outcome, in the order gates first ran.
local function gateResults(records: { NodeRecord }, isGate: (id: string) -> boolean): ({ string }, { [string]: { ok: boolean, summary: string } })
	local order: { string } = {}
	local last: { [string]: { ok: boolean, summary: string } } = {}
	local function note(id: string, ok: boolean, summary: string)
		if not last[id] then
			table.insert(order, id)
		end
		last[id] = { ok = ok, summary = summary }
	end
	for _, entry in records do
		for _, check in entry.checks or {} do
			if isGate(check.node) then
				note(check.node, check.ok, check.summary)
			end
		end
		if entry.kind == "gate" then
			note(entry.id, entry.status == "passed", entry.summary)
		end
	end
	return order, last
end

-- Each flag the brief raised, by its number, with the answer the last plan
-- check that judged it found in the plan: unanswered when no check did. Read
-- from the run directory alone, as the record is.
function record.flags(view: View): { { [string]: any } }
	local brief = view.checkpoint.state.brief
	local sections = if typeof(brief) == "table" and typeof(brief.sections) == "table" then brief.sections else {}
	local asked = briefs.flags(sections.Flag)
	if #asked == 0 then
		return {}
	end
	local judged: any = nil
	local function look(checks: { workflow.CheckRecord }?, node: string)
		for _, check in checks or {} do
			local details: any = check.details
			if typeof(details) == "table" and typeof(details.flags) == "table" then
				judged = { node = node, attempt = check.attempt, flags = details.flags }
			end
		end
	end
	for _, entry in view.records do
		local details: any = entry.details
		if typeof(details) == "table" and typeof(details.flags) == "table" then
			judged = { node = entry.id, attempt = entry.attempts, flags = details.flags }
		end
		look(entry.checks, entry.id)
	end
	local working = view.checkpoint.working
	if working then
		look(working.checks, working.node)
	end
	local out: { { [string]: any } } = {}
	for index, flag in asked do
		local answer: any = if judged then judged.flags[index] else nil
		local answered = typeof(answer) == "table" and typeof(answer.found) == "string" and typeof(answer.evidence) == "string"
		local item: { [string]: any } = {
			number = index,
			flag = flag,
			answered = answered,
			found = if answered then answer.found else nil,
			evidence = if answered then answer.evidence else nil,
			node = if judged then judged.node else nil,
			attempt = if judged then judged.attempt else nil,
		}
		table.insert(out, item)
	end
	return out
end

-- How the run's work reached its base, or did not, in one sentence.
local function integration(pins: { [string]: any }): { [string]: any }
	local done = pins.integrated
	if typeof(done) ~= "table" then
		return { strategy = "none", done = false, summary = "Not integrated." }
	end
	if done.noChange then
		return {
			strategy = done.strategy,
			done = done.strategy == "fast-forward",
			summary = "No changes were found to commit, so the commit was skipped.",
		}
	end
	if done.strategy == "fast-forward" then
		return {
			strategy = done.strategy,
			done = true,
			summary = `Fast-forwarded \`{done.branch}\` from \`{short(done.from)}\` to \`{short(done.to)}\`.`,
		}
	end
	local why = if typeof(done.reason) == "string" then ` {done.reason}` else ""
	return {
		strategy = done.strategy,
		done = false,
		summary = `Left on \`{done.branch}\` for \`{done.base}\`; merge it with \`{done.how}\`.{why}`,
	}
end

-- The record of the run in `view`. `self` is the record node's id, whose own
-- visit is not part of what it records.
function record.build(view: View, self: string): { [string]: any }
	local run, cp = view.run, view.checkpoint
	local state = cp.state
	local brief = state.brief or {}
	local pins: { [string]: any } = run.pins or {}
	local records: { NodeRecord } = {}
	for _, entry in view.records do
		if entry.id ~= self then
			table.insert(records, entry)
		end
	end
	local declared: { [string]: any } = {}
	for _, node in run.workflow.nodes do
		declared[node.id] = node
	end

	local inputs = {}
	local names = {}
	for name in run.inputs do
		table.insert(names, name)
	end
	table.sort(names)
	for _, name in names do
		local value = run.inputs[name]
		table.insert(inputs, { name = name, value = if typeof(value) == "table" then table.concat(value, ", ") else tostring(value) })
	end

	local nodes = {}
	for _, entry in records do
		local node = declared[entry.id] or {}
		table.insert(nodes, {
			n = entry.n,
			id = entry.id,
			kind = entry.kind,
			status = entry.status,
			summary = entry.summary,
			attempts = entry.attempts,
			first = entry.first,
			cost = entry.cost,
			asCheck = entry.asCheck,
			inputs = node.inputs,
		})
	end

	-- A gate node is known by the built-in gate it runs, or by its own id when
	-- it runs a command list. Built-in claims apply only to built-in gates.
	local gateNode: { [string]: boolean } = {}
	local runOf: { [string]: string } = {}
	local claimOf: { [string]: string } = {}
	for id, node in declared do
		if node.kind == "gate" then
			gateNode[id] = true
			if typeof(node.run) == "string" then
				runOf[id] = node.run
			end
			if typeof(node.claim) == "string" then
				claimOf[id] = node.claim
			end
		end
	end
	local function isGate(id: string): boolean
		return gateNode[id] == true or CLAIMS[id] ~= nil
	end
	local order, last = gateResults(records, isGate)
	local gates = {}
	for _, id in order do
		local gate = runOf[id] or id
		local claim = claimOf[id]
			or (if runOf[id] then CLAIMS[runOf[id]] else nil)
			or (if not gateNode[id] then CLAIMS[id] else nil)
			or `The gate {gate} passes`
		table.insert(gates, {
			id = id,
			gate = gate,
			claim = claim,
			ok = last[id].ok,
			result = if last[id].ok then "Passed" else "**Failed**",
			summary = last[id].summary,
		})
	end

	-- The agent's last answer, sentence by sentence, beside the gates.
	local answer = ""
	for _, session in state.sessions or {} do
		if typeof(session.output) == "string" and session.output ~= "" then
			answer = session.output
		end
	end
	local claims = {}
	if answer ~= "" then
		local said = sentences(answer)
		for _, gate in gates do
			local about = {}
			for _, sentence in said do
				local lower = string.lower(sentence)
				for _, word in SAYS[gate.gate] or {} do
					if string.find(lower, word, 1, true) then
						table.insert(about, sentence)
						break
					end
				end
			end
			table.insert(claims, {
				gate = gate.id,
				ok = gate.ok,
				result = if gate.ok then "Passed" else "Failed",
				said = if #about > 0 then table.concat(about, " ") else "Nothing",
				contradicted = #about > 0 and not gate.ok,
			})
		end
	end

	local handoffs = {}
	local senders = {}
	for sender in cp.handoffs do
		table.insert(senders, sender)
	end
	table.sort(senders)
	for _, sender in senders do
		local node = declared[sender] or {}
		table.insert(handoffs, {
			from = sender,
			to = node.handoff and node.handoff.to,
			schema = node.handoff and node.handoff.schema,
			inputs = node.inputs,
			value = cp.handoffs[sender],
		})
	end

	local answers = {}
	for _, entry in records do
		local given = entry.answer
		if given then
			local node = declared[entry.id] or {}
			local how = if given.rule
				then `by the {given.rule.mode} policy: {given.rule.when} {if given.rule.held then "held" else "did not hold"}`
				elseif given.name then `by {given.name}`
				else "by a person"
			table.insert(answers, {
				node = entry.id,
				question = node.question or entry.id,
				option = if given.to then `{given.option} to {given.to}` else given.option,
				by = given.by,
				rule = given.rule,
				how = how,
				note = given.note,
			})
		end
	end

	-- What ran before any session: each setup step, and each Done when command
	-- the preflight ran on the unchanged base, by the nodes that ran them.
	local setup, preflight = {}, {}
	for _, entry in records do
		local details: any = entry.details
		local nodeRun = (declared[entry.id] or {}).run
		if typeof(details) == "table" and nodeRun == "setup" then
			for _, step in details.steps or {} do
				table.insert(setup, { node = entry.id, command = step.command, status = step.status, log = step.log })
			end
		elseif typeof(details) == "table" and nodeRun == "preflight" then
			for index, command in details.commands or {} do
				table.insert(preflight, {
					node = entry.id,
					index = index,
					command = (string.gsub(string.gsub(command.command, "%s+", " "), "|", "\\|")),
					expected = if command.expected == "fail"
						then "fails before the change"
						elseif command.expected == "count" then "no worse than the base"
						else "passes",
					result = if command.expected == "count"
						then (if command.count then `counted {command.count}` else `printed no count, exited {command.code}`)
						elseif command.ok then "passed"
						else `exited {command.code}`,
					workspace = details.workspace,
					log = command.log,
				})
			end
		end
	end

	-- Each packet an agent node gave a client, by its hash, and each client
	-- session a launcher reported: which launcher, what MCP servers the client
	-- had, what it spent, and how it ended.
	local packets, clients, tooled, interruptions, warnings = {}, {}, {}, {}, {}
	-- Each failed agent node a person had judged again, and what it found.
	local rechecks = {}
	for _, entry in records do
		local asked: any = (entry :: any).recheck
		if typeof(asked) == "table" then
			table.insert(rechecks, {
				node = entry.id,
				attempt = asked.attempt,
				by = asked.by,
				note = asked.note,
				commit = asked.commit,
				before = `{asked.before.check} failed: {asked.before.summary}`,
				after = if asked.after.ok then asked.after.summary else `{asked.after.check} failed: {asked.after.summary}`,
				passed = asked.after.ok == true,
				compared = if asked.compared == "hash" then "its hash" else "its changed files, as the attempt recorded no hash",
			})
		end
	end
	-- Each failed agent node a person had tried again, from the question its
	-- failure led the run to.
	local retries = {}
	for _, entry in records do
		local asked: any = (entry :: any).retry
		if typeof(asked) == "table" then
			table.insert(retries, {
				node = asked.node,
				at = entry.id,
				attempt = asked.attempt,
				by = asked.by,
				note = asked.note,
				commit = asked.commit,
			})
		end
	end
	for _, entry in records do
		local details: any = entry.details
		if typeof(details) == "table" and not entry.asCheck then
			for _, packet in details.packets or {} do
				table.insert(packets, { node = entry.id, attempt = packet.attempt, sha256 = packet.sha256 })
			end
			for _, session in details.sessions or {} do
				local servers = session.mcpServers
				local ended = if session.timedOut
					then `stopped: {session.reason}`
					elseif typeof(session.quota) == "table" then `quota reached: resets {session.quota.resets}`
					elseif session.interrupted then `interrupted: {session.reason or "no reason reported"}{if typeof(session.wait) == "number" then ` (waited {session.wait}s before next try)` else " (left open)"}`
					elseif session.reason then session.reason
					else "exited"
				ended = (string.gsub(ended, "|", "\\|"))
				local requested = if typeof(session.model) == "string" and session.model ~= "" then session.model else nil
				local reportedModels: { string } = {}
				if typeof(session.reported) == "table" and typeof(session.reported.models) == "table" then
					for _, item in session.reported.models do
						if typeof(item) == "string" and item ~= "" then
							table.insert(reportedModels, item)
						end
					end
				end
				local reportedText = if #reportedModels > 0
					then (string.gsub(table.concat(reportedModels, ", "), "|", "\\|"))
					elseif typeof(session.reportError) == "string" and session.reportError ~= "" then (string.gsub(`report failed: {session.reportError}`, "|", "\\|"))
					else "not reported"
				if requested and #reportedModels > 0 then
					local differs = false
					for _, item in reportedModels do
						if item ~= requested then
							differs = true
							break
						end
					end
					if differs then
						table.insert(
							warnings,
							`\`{entry.id}\`, attempt {session.attempt}: requested model \`{requested}\`, but \`{table.concat(reportedModels, "`, `")}\` answered.`
						)
					end
				end
				table.insert(clients, {
					node = entry.id,
					attempt = session.attempt,
					launcher = session.launcher or "none",
					model = requested or "client default",
					reported = reportedText,
					reportedModels = if #reportedModels > 0 then reportedModels else nil,
					reportError = if typeof(session.reportError) == "string" and session.reportError ~= "" then session.reportError else nil,
					servers = if typeof(servers) ~= "table" then "not reported" elseif #servers == 0 then "none" else table.concat(servers, ", "),
					spent = if typeof(session.cost) == "number"
						then string.format("$%.4f", session.cost)
						elseif typeof(session.tokens) == "number" then string.format("~%d tokens (estimated)", session.tokens)
						else "not reported",
					turns = if typeof(session.turns) == "number" then tostring(session.turns) else "not reported",
					ended = ended,
				})
				if typeof(session.tools) == "table" and #session.tools > 0 then
					table.insert(tooled, { node = entry.id, attempt = session.attempt, count = #session.tools, names = table.concat(session.tools, ", ") })
				end
			end
			if typeof(details.interruptions) == "table" then
				for _, item in details.interruptions do
					table.insert(interruptions, {
						node = entry.id,
						attempt = item.attempt,
						launcher = item.launcher or "none",
						reason = item.reason or "no reason reported",
						wait = if typeof(item.wait) == "number" then `waited {item.wait}s before the next try` else "no further try, left open",
					})
				end
			else
				for _, session in details.sessions or {} do
					if session.interrupted then
						table.insert(interruptions, {
							node = entry.id,
							attempt = session.attempt,
							launcher = session.launcher or "none",
							reason = session.reason or "no reason reported",
							wait = if typeof(session.wait) == "number" then `waited {session.wait}s before the next try` else "no further try, left open",
						})
					end
				end
			end
		end
	end

	local found = {}
	for _, entry in records do
		if entry.status == "failed" and not isGate(entry.id) then
			table.insert(found, `\`{entry.id}\` failed: {entry.summary}`)
		end
		-- Counted within the visit: a later visit numbers after an earlier one.
		local made = if entry.attempts then entry.attempts - (entry.first or 1) + 1 else 0
		if made > 1 then
			table.insert(found, `\`{entry.id}\` took {made} attempts: {entry.summary}`)
		end
	end
	for _, gate in gates do
		if not gate.ok then
			table.insert(found, `\`{gate.id}\` failed: {gate.summary}`)
		end
	end
	if cp.stopped and cp.stopped.reason ~= "failed" then
		table.insert(found, `The run stopped at \`{cp.stopped.at}\`: {cp.stopped.reason}.`)
	end
	local flags = record.flags(view)
	for _, flag in flags do
		if not flag.answered then
			table.insert(found, `Flag {flag.number} was not answered: {flag.flag}`)
		end
	end

	local failedLogs = commandLogs.failedIn(records, nil)
	local commandLogRows = {}
	for _, item in failedLogs do
		table.insert(commandLogRows, {
			node = item.node,
			label = item.label,
			command = item.command,
			code = item.code,
			exitPart = if item.code ~= nil then ` (exit {item.code})` else nil,
			log = item.log,
		})
	end

	local commits = {}
	for _, commit in pins.commits or {} do
		table.insert(commits, { sha = commit.sha, short = short(commit.sha), subject = commit.subject })
	end
	local uncommitted: { [string]: any }? = nil
	if typeof(pins.uncommitted) == "table" then
		local saved = pins.uncommitted
		uncommitted = {
			dir = saved.dir,
			patch = saved.patch,
			untrackedDir = saved.untrackedDir,
			untracked = saved.untracked,
		}
	end
	local writtenNotes = {}
	local skippedNotes = {}
	local notesSkipped: string? = nil
	local function readDropped(raw: unknown): { { anchor: string, reason: string } }?
		if typeof(raw) ~= "table" then
			return nil
		end
		local out: { { anchor: string, reason: string } } = {}
		for _, drop in raw :: { any } do
			if typeof(drop) == "table" and typeof(drop.anchor) == "string" then
				table.insert(out, {
					anchor = drop.anchor,
					reason = if typeof(drop.reason) == "string" then drop.reason else "",
				})
			end
		end
		return if #out > 0 then out else nil
	end
	if typeof(pins.notes) == "table" then
		if typeof(pins.notes.written) == "table" then
			for _, item in pins.notes.written do
				local anchorsList = if typeof(item.anchors) == "table" then item.anchors else {}
				table.insert(writtenNotes, {
					id = item.id,
					path = item.path,
					decision = item.decision,
					anchors = anchorsList,
					anchorsText = table.concat(anchorsList, ", "),
					dropped = readDropped(item.dropped),
				})
			end
		end
		if typeof(pins.notes.skippedDecisions) == "table" then
			for _, item in pins.notes.skippedDecisions do
				if typeof(item) == "table" and typeof(item.decision) == "string" then
					local anchorsList = if typeof(item.anchors) == "table" then item.anchors else {}
					table.insert(skippedNotes, {
						decision = item.decision,
						anchors = anchorsList,
						anchorsText = table.concat(anchorsList, ", "),
						dropped = readDropped(item.dropped),
					})
				end
			end
		end
		if typeof(pins.notes.skipped) == "string" and pins.notes.skipped ~= "" then
			notesSkipped = pins.notes.skipped
		end
	end
	local worktree = state.worktree or {}
	local text = string.gsub(string.gsub(brief.text or "", "\r\n", "\n"), "\n+$", "") :: string
	local ended = if cp.stopped
		then `Stopped at \`{cp.stopped.at}\`{if cp.stopped.reason == "failed" then "" else ": " .. cp.stopped.reason}`
		else "Finished"
	return {
		record = record.VERSION,
		title = brief.title or brief.id or run.id,
		brief = {
			id = brief.id,
			title = brief.title,
			target = brief.target,
			role = brief.role,
			base = brief.base,
			workflow = brief.workflow,
			text = text,
			fence = fence(text),
		},
		run = {
			id = run.id,
			workflow = run.name,
			policy = run.policy,
			harness = if run.harness and run.harness.version then `{run.harness.id}@{run.harness.version}` elseif run.harness then run.harness.id else nil,
			started = run.started,
			closed = pins.closed or "undated",
		},
		inputs = inputs,
		outcome = {
			status = if cp.stopped then "stopped" else "finished",
			stopped = cp.stopped,
			ended = ended,
			cost = cp.cost,
			costText = string.format("$%.4f", cp.cost),
		},
		work = {
			branch = worktree.branch,
			base = worktree.commit,
			baseShort = short(worktree.commit),
			commits = commits,
		},
		uncommitted = uncommitted,
		integration = integration(pins),
		nodes = nodes,
		gates = gates,
		flags = flags,
		claims = claims,
		handoffs = handoffs,
		notes = writtenNotes,
		skippedNotes = skippedNotes,
		notesSkipped = notesSkipped,
		answers = answers,
		warnings = warnings,
		found = found,
		logs = commandLogRows,
		setup = setup,
		preflight = preflight,
		packets = packets,
		clients = clients,
		tooled = tooled,
		interruptions = interruptions,
		rechecks = rechecks,
		retries = retries,
	}
end

-- A record as Markdown, through `source`, a template.
function record.render(data: { [string]: any }, source: string): string
	return template.render(source, data)
end

return table.freeze(record)
