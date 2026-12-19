--!strict
-- What a queue did, read from the run records its queue file names: how each
-- brief's latest run stands, what every run of it cost, and which flags its
-- work left unanswered. Nothing here is counted or kept apart from the runs:
-- change a run's record and the summary changes with it.
--
-- A brief is accepted when its run finished and integrated its work; stopped
-- when its run stopped or finished without integrating; waiting when its run
-- waits on a person's answer; otherwise when its run waits on a client, has
-- not ended, has no directory, or it has no run yet.
--
-- A run's cost is its checkpoint's. An attempt a client worked with no cost
-- recorded is named, so a total is never taken for more than it is; a client
-- whose launcher says it spends nothing costs nothing, and is not named.

local record = require("@planning/record")
local runtime = require("@runtime")
local workflow = require("@workflow")

local summary = {}

export type Kind = "accepted" | "stopped" | "waiting" | "client" | "unfinished"

-- How a run stands, in a few words.
function summary.standing(view: workflow.View): (Kind, string)
	local cp, pins = view.checkpoint, (view.run.pins or {}) :: { [string]: any }
	local where = if typeof(pins.record) == "string" then pins.record else `{view.dir}/report.md`
	if cp.status == "finished" and pins.integrated ~= nil then
		return "accepted", `accepted; record {where}`
	elseif cp.status == "finished" then
		return "stopped", `stopped: it ended without integrating its work; record {where}`
	elseif cp.status == "stopped" then
		local at = if cp.stopped then `stopped at {cp.stopped.at}: {cp.stopped.reason}` else "stopped"
		return "stopped", `{at}; record {where}`
	elseif cp.status == "awaiting" and view.awaiting and view.awaiting.kind ~= "agent" then
		return "waiting", `waiting at {view.awaiting.node}: {view.awaiting.question}`
	elseif cp.status == "awaiting" and view.awaiting then
		return "client", `waits on a client at {view.awaiting.node}`
	end
	return "unfinished", `unfinished, its next node {cp.next or "unknown"}`
end

-- Each attempt of the run a client worked whose cost nothing recorded, as
-- `<node> attempt <n>`. An attempt is priced when a session of it reported a
-- cost, when its launcher says its client spends nothing, or when the run
-- opened it under such a launcher. The open attempt, still waiting on its
-- client, has spent nothing yet.
function summary.unpriced(view: workflow.View): { string }
	local out: { string } = {}
	local function look(node: string, packets: { any }?, sessions: { any }?, free: { number }?, open: number?)
		local priced: { [number]: boolean } = {}
		for _, attempt in free or {} do
			priced[attempt] = true
		end
		for _, session in sessions or {} do
			if typeof(session.cost) == "number" or session.free == true then
				priced[session.attempt] = true
			end
		end
		local seen: { [number]: boolean } = {}
		for _, packet in packets or {} do
			local attempt = packet.attempt
			if not seen[attempt] and not priced[attempt] and attempt ~= open then
				table.insert(out, `{node} attempt {attempt}`)
			end
			seen[attempt] = true
		end
	end
	for _, entry in view.records do
		local details: any = entry.details
		if typeof(details) == "table" and not entry.asCheck then
			look(entry.id, details.packets, details.sessions, details.unpriced, nil)
		end
	end
	local working = view.checkpoint.working
	if working then
		look(working.node, working.packets, working.sessions, working.unpriced, if working.opened then working.attempt else nil)
	end
	return out
end

-- What the queue file holds of one brief.
export type Entry = { target: string, id: string, brief: string, runs: { string }, ended: string? }

export type Brief = {
	target: string,
	id: string,
	-- accepted, stopped, waiting or otherwise.
	bucket: string,
	line: string,
	run: string?,
	cost: number,
	-- Each run of the brief with attempts no cost was recorded for, and them.
	unpriced: { { run: string, attempts: { string } } },
	-- The numbers and words of the flags its latest run left unanswered.
	unanswered: { { number: number, flag: string } },
}

export type Summary = {
	briefs: { Brief },
	counts: { accepted: number, stopped: number, waiting: number, otherwise: number },
	cost: number,
}

-- One brief of a queue, from the runs its entry names in `runs`.
function summary.brief(entry: Entry, runs: string): Brief
	local out: Brief = { target = entry.target, id = entry.id, bucket = "otherwise", line = "", cost = 0, unpriced = {}, unanswered = {} }
	for _, id in entry.runs do
		local dir = `{runs}/{id}`
		if runtime.isFile(`{dir}/run.json`) then
			local view = workflow.read(dir)
			out.cost += view.checkpoint.cost
			local attempts = summary.unpriced(view)
			if #attempts > 0 then
				table.insert(out.unpriced, { run = id, attempts = attempts })
			end
		end
	end
	local latest = entry.runs[#entry.runs]
	if not latest then
		-- No run, so no record: the runner says why when it stopped the brief.
		out.bucket = if entry.ended then "stopped" else "otherwise"
		out.line = entry.ended or "not started"
		return out
	end
	out.run = latest
	local dir = `{runs}/{latest}`
	if not runtime.isFile(`{dir}/run.json`) then
		out.line = `run {latest}, whose directory is gone`
		return out
	end
	local view = workflow.read(dir)
	local kind, text = summary.standing(view)
	out.bucket = if kind == "accepted" or kind == "stopped" or kind == "waiting" then kind else "otherwise"
	out.line = `{entry.ended or text}; run {latest}`
	for _, flag in record.flags(view) do
		if not flag.answered then
			table.insert(out.unanswered, { number = flag.number, flag = flag.flag })
		end
	end
	return out
end

-- Every brief of the queue `book`, its runs in `runs`, and the counts and
-- total cost they add up to.
function summary.of(book: { briefs: { Entry } }, runs: string): Summary
	local out: Summary = { briefs = {}, counts = { accepted = 0, stopped = 0, waiting = 0, otherwise = 0 }, cost = 0 }
	for _, entry in book.briefs do
		local brief = summary.brief(entry, runs)
		table.insert(out.briefs, brief)
		local counts = out.counts :: any
		counts[brief.bucket] += 1
		out.cost += brief.cost
	end
	return out
end

-- The summary as lines of text, for a person.
function summary.render(name: string, file: string, data: Summary): string
	local lines = { `queue {name}: {file}` }
	local function bucket(label: string, key: string)
		local count = (data.counts :: any)[key]
		table.insert(lines, "")
		table.insert(lines, `{label}: {count}`)
		for _, brief in data.briefs do
			if brief.bucket == key then
				table.insert(lines, `  {brief.target} {brief.id}: {brief.line}; {string.format("$%.4f", brief.cost)}`)
			end
		end
	end
	bucket("accepted", "accepted")
	bucket("stopped", "stopped")
	bucket("waiting", "waiting")
	bucket("otherwise", "otherwise")
	table.insert(lines, "")
	table.insert(lines, string.format("cost: $%.4f over %d brief(s)", data.cost, #data.briefs))
	local unpriced = {}
	for _, brief in data.briefs do
		for _, run in brief.unpriced do
			table.insert(unpriced, `  run {run.run} ({brief.target} {brief.id}): {table.concat(run.attempts, ", ")}`)
		end
	end
	if #unpriced > 0 then
		table.insert(lines, "no cost recorded for these attempts, so the total may be short:")
		table.move(unpriced, 1, #unpriced, #lines + 1, lines)
	end
	local unanswered = {}
	for _, brief in data.briefs do
		for _, flag in brief.unanswered do
			table.insert(unanswered, `  {brief.target} {brief.id}, flag {flag.number}: {flag.flag}`)
		end
	end
	table.insert(lines, "")
	if #unanswered > 0 then
		table.insert(lines, "flags unanswered:")
		table.move(unanswered, 1, #unanswered, #lines + 1, lines)
	else
		table.insert(lines, "flags unanswered: none")
	end
	table.insert(lines, "")
	table.insert(lines, `{data.counts.accepted} accepted, {data.counts.stopped} stopped, {data.counts.waiting} waiting, {data.counts.otherwise} otherwise`)
	return table.concat(lines, "\n")
end

return table.freeze(summary)
