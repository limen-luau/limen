--!strict
-- A run's report, and two runs side by side, from their run directories alone.

local commandLogs = require("./logs")
local events = require("./events")
local types = require("./types")

type View = types.View
type NodeRecord = types.NodeRecord

local report = {}

local function outcome(view: View): string
	local cp = view.checkpoint
	if cp.status == "stopped" and cp.stopped then
		return if cp.stopped.reason == "failed" then `stopped at {cp.stopped.at}` else `stopped at {cp.stopped.at}: {cp.stopped.reason}`
	elseif cp.status == "awaiting" then
		return if cp.working then `awaiting a client at {cp.next}` else `awaiting an answer at {cp.next}`
	end
	return cp.status
end

-- Every node's record in visit order, then every node never visited, as not run.
function report.outline(view: View): { NodeRecord }
	local cp = view.checkpoint
	local out = table.clone(view.records)
	local visited: { [string]: boolean } = {}
	for _, record in view.records do
		visited[record.id] = true
	end
	local why = if cp.stopped
		then `not run: the run stopped at {cp.stopped.at}`
		elseif cp.status == "awaiting" then `not run: the run awaits {if cp.working then "a client" else "an answer"} at {cp.next}`
		else "not run"
	for _, node in view.run.workflow.nodes do
		if not visited[node.id] then
			local skipped: NodeRecord = { n = 0, id = node.id, kind = node.kind, status = "not run", summary = why, seconds = 0 }
			table.insert(out, skipped)
		end
	end
	return out
end

-- Every interrupted session recorded in the run's visits or still on an open
-- node, in order, with its reason and the wait before the next try.
local function interruptionsOf(view: View): { { node: string, attempt: number, reason: string?, wait: number? } }
	local out = {}
	for _, entry in view.records do
		local details: any = entry.details
		if typeof(details) == "table" and not entry.asCheck then
			if typeof(details.interruptions) == "table" then
				for _, item in details.interruptions do
					table.insert(out, {
						node = entry.id,
						attempt = item.attempt,
						reason = item.reason,
						wait = item.wait,
					})
				end
			else
				for _, session in details.sessions or {} do
					if session.interrupted then
						table.insert(out, {
							node = entry.id,
							attempt = session.attempt,
							reason = session.reason,
							wait = session.wait,
						})
					end
				end
			end
		end
	end
	local working = view.checkpoint.working
	if working then
		for _, session in working.sessions do
			if session.interrupted then
				table.insert(out, {
					node = working.node,
					attempt = session.attempt,
					reason = session.reason,
					wait = session.wait,
				})
			end
		end
	end
	return out
end

local function modelMismatchWarning(attempt: number, requested: unknown, reported: unknown): string?
	if typeof(requested) ~= "string" or requested == "" or typeof(reported) ~= "table" then
		return nil
	end
	local rawModels = (reported :: any).models
	if typeof(rawModels) ~= "table" or #rawModels == 0 then
		return nil
	end
	local models: { string } = {}
	local differs = false
	for _, item in rawModels do
		if typeof(item) == "string" and item ~= "" then
			table.insert(models, item)
			if item ~= requested then
				differs = true
			end
		end
	end
	if not differs or #models == 0 then
		return nil
	end
	return `attempt {attempt}: requested model \`{requested}\`, but \`{table.concat(models, "`, `")}\` answered.`
end

-- Every review-note command warning in the event log and every session model
-- mismatch recorded in the run's visits or open node, in order.
local function warningsOf(view: View): { { node: string, warning: string } }
	local out = {}
	if typeof(view.dir) == "string" and view.dir ~= "" then
		local ok, list = pcall(events.read, view.dir)
		if ok and typeof(list) == "table" then
			for _, entry in list do
				if entry.kind == "answer.warned" and typeof(entry.warning) == "string" then
					table.insert(out, {
						node = entry.node or "review",
						warning = entry.warning,
					})
				end
			end
		end
	end
	for _, entry in view.records do
		local details: any = entry.details
		if typeof(details) == "table" and not entry.asCheck then
			for _, session in details.sessions or {} do
				local warning = modelMismatchWarning(session.attempt, session.model, session.reported)
				if warning then
					table.insert(out, { node = entry.id, warning = warning })
				end
			end
		end
	end
	local working = view.checkpoint.working
	if working then
		for _, session in working.sessions do
			local warning = modelMismatchWarning(session.attempt, session.model, session.reported)
			if warning then
				table.insert(out, { node = working.node, warning = warning })
			end
		end
	end
	return out
end

-- The engine's report: what ran, in order, and how the run ended.
function report.render(view: View): string
	local run = view.run
	local inputs = {}
	for name, value in run.inputs do
		local shown = if typeof(value) == "table" then table.concat(value :: { string }, ", ") else tostring(value)
		table.insert(inputs, `\`{name}={shown}\``)
	end
	table.sort(inputs)
	local lines = {
		`# Run {run.id}`,
		"",
		`- Workflow: {run.name}`,
		`- Policy: {run.policy}`,
		`- Inputs: {if #inputs > 0 then table.concat(inputs, ", ") else "none"}`,
		`- Outcome: {outcome(view)}`,
		string.format("- Cost: $%.4f", view.checkpoint.cost),
		"",
		"## Nodes",
		"",
		"| # | Node | Kind | Outcome | Seconds | Summary |",
		"| ---: | :--- | :--- | :--- | ---: | :--- |",
	}
	for _, record in report.outline(view) do
		-- A later visit's attempts are numbered after an earlier one's.
		local attempts = if record.first and record.first == record.attempts
			then ` (attempt {record.first})`
			elseif record.first then ` (attempts {record.first} to {record.attempts})`
			elseif record.attempts then ` ({record.attempts} attempt(s))`
			else ""
		local asCheck = if record.asCheck then ", as a check" else ""
		local summary = string.gsub(record.summary, "|", "\\|")
		local n = if record.n > 0 then tostring(record.n) else ""
		table.insert(lines, `| {n} | {record.id} | {record.kind} | {record.status}{attempts}{asCheck} | {string.format("%.1f", record.seconds)} | {summary} |`)
	end
	local failedLogs = commandLogs.failedIn(view.records, if view.checkpoint.working then view.checkpoint.working.checks else nil)
	if #failedLogs > 0 then
		table.insert(lines, "")
		table.insert(lines, "## Command logs")
		table.insert(lines, "")
		for _, item in failedLogs do
			local what = if item.label then `{item.label}: \`{item.command}\`` else `\`{item.command}\``
			local exitPart = if item.code ~= nil then ` (exit {item.code})` else ""
			table.insert(lines, `- \`{item.node}\`, {what}{exitPart}: \`{item.log}\``)
		end
	end
	local interruptions = interruptionsOf(view)
	if #interruptions > 0 then
		table.insert(lines, "")
		table.insert(lines, "## Interruptions")
		table.insert(lines, "")
		for _, item in interruptions do
			local why = item.reason or "no reason reported"
			local followed = if typeof(item.wait) == "number"
				then `waited {item.wait}s before the next try`
				else "no further try, left open"
			table.insert(lines, `- \`{item.node}\`, attempt {item.attempt}: {why}; {followed}.`)
		end
	end
	local warnings = warningsOf(view)
	if #warnings > 0 then
		table.insert(lines, "")
		table.insert(lines, "## Warnings")
		table.insert(lines, "")
		for _, item in warnings do
			table.insert(lines, `- \`{item.node}\`: {item.warning}`)
		end
	end
	if view.awaiting then
		local awaiting = view.awaiting
		table.insert(lines, "")
		table.insert(lines, `## Awaiting {awaiting.node}`)
		table.insert(lines, "")
		if awaiting.kind == "agent" then
			table.insert(lines, `Attempt {awaiting.attempt} waits for a client. Its packet is \`{awaiting.packet}\`, sha256 \`{awaiting.sha256}\`.`)
		else
			table.insert(lines, `{awaiting.question} Answers: {table.concat(awaiting.options :: { string }, ", ")}.`)
		end
	end
	local senders = {}
	for sender in view.checkpoint.handoffs do
		table.insert(senders, sender)
	end
	table.sort(senders)
	if #senders > 0 then
		table.insert(lines, "")
		table.insert(lines, "## Handoffs")
		table.insert(lines, "")
		for _, sender in senders do
			table.insert(lines, `- {sender}: \`handoffs/{sender}.json\``)
		end
	end
	return table.concat(lines, "\n") .. "\n"
end

local function cell(record: NodeRecord?): string
	if not record then
		return "-"
	end
	local text = `{record.id}: {record.status}`
	local answer = record.answer
	if answer then
		text ..= if answer.rule
			then `, {answer.option} by policy ({answer.rule.when} {if answer.rule.held then "held" else "did not hold"})`
			else `, {answer.option} by {answer.name or "a person"}`
	end
	return text
end

-- Two runs' visits side by side, with every visit that differs marked, and
-- the nodes they differ at.
function report.diff(a: View, b: View): (string, { string })
	local left: { string }, right: { string } = {}, {}
	local width = #`{a.run.id} ({a.run.policy})`
	local count = math.max(#a.records, #b.records)
	for i = 1, count do
		left[i], right[i] = cell(a.records[i]), cell(b.records[i])
		width = math.max(width, #left[i])
	end
	local function row(mark: string, n: string, l: string, r: string): string
		return `{mark} {string.rep(" ", 3 - #n)}{n}  {l}{string.rep(" ", width - #l)}  {r}`
	end
	local lines = { row(" ", "", `{a.run.id} ({a.run.policy})`, `{b.run.id} ({b.run.policy})`) }
	local differ: { string } = {}
	for i = 1, count do
		local same = left[i] == right[i]
		if not same then
			local record = (a.records[i] or b.records[i]) :: NodeRecord
			table.insert(differ, record.id)
		end
		table.insert(lines, row(if same then " " else "*", tostring(i), left[i], right[i]))
	end
	table.insert(lines, `outcome: {outcome(a)} | {outcome(b)}`)
	table.insert(lines, if #differ == 0 then "the runs visit the same nodes with the same outcomes" else `{#differ} visit(s) differ: {table.concat(differ, ", ")}`)
	return table.concat(lines, "\n") .. "\n", differ
end

return table.freeze(report)
