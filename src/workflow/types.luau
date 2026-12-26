--!strict
-- The types a workflow, its nodes, its implementations and its run directory
-- share. Kept apart from the runner so a deterministic or gate node can name
-- them without its requires reaching a harness: this module requires only
-- other types.

local harnessTypes = require("@harness/types")
local runtimeTypes = require("@runtime/types")

export type Kind = "deterministic" | "agent" | "gate" | "human"

-- How `human` nodes are resolved: by a person, or by each node's policy.
export type Mode = "interactive" | "chained"

export type Node = {
	id: string,
	kind: Kind,
	-- The implementation the node runs, by name, or for a gate node, a command
	-- list of strings; every kind but `human`.
	run: (string | { string })?,
	-- Gate nodes only: one sentence stating what passing guarantees.
	claim: string?,
	-- The node visited after this one passes. A node without one ends the run.
	next: string?,
	-- Every kind but `human`: the node visited when this one fails for good,
	-- in place of stopping the run.
	onFail: string?,
	-- Agent nodes only: retries after a failed attempt, 0 to 2.
	retries: number?,
	-- Agent nodes only: whether closing with no changed files is accepted
	-- without a commit plan or with an empty commit plan.
	allowNoChange: boolean?,
	-- Agent nodes only: the gate or deterministic nodes that judge each
	-- attempt, in order. The first to fail sends its feedback to the next one.
	checks: { string }?,
	-- Agent nodes only: what one attempt may spend. A workflow may write it as a
	-- `{a.b}` placeholder, filled from the run's state when the node runs.
	budget: harnessTypes.Budget?,
	role: string?,
	profile: string?,
	-- Agent nodes only: what the node's sessions are given to read, recorded
	-- in the run: "brief", "diff", "transcripts" (earlier sessions'), or a
	-- glob of the target's files.
	inputs: { string }?,
	-- A value this node hands to one later node, checked against a schema in
	-- schemas/handoffs/.
	handoff: { to: string, schema: string }?,
	-- The nodes whose handoffs this node is given, and nothing else of theirs.
	receives: { string }?,
	-- "none": the node is given no record of earlier nodes.
	history: "none"?,
	-- Human nodes only.
	question: string?,
	options: { string }?,
	on: { [string]: string }?,
	-- Per mode other than interactive: `when` a condition holds choose
	-- `choose`, else `else`.
	policy: { [string]: { [string]: string } }?,
}

export type Workflow = {
	id: string,
	version: string,
	description: string?,
	-- Each input's type: "string", "path" or "list", with "?" when it may be left out.
	inputs: { [string]: string }?,
	start: string,
	nodes: { Node },
	limits: { usd: number?, visits: number? }?,
	-- The registered report renderer to write report.md with, in place of the
	-- engine's own.
	report: string?,
	-- The node a stopped run visits before it ends, whatever stopped it.
	finally: string?,
}

-- What any node returns.
export type Result = {
	ok: boolean,
	-- One line for the report.
	summary: string,
	-- Anything the report should keep, as JSON.
	details: { [string]: unknown }?,
	-- What an agent should change, when a check fails.
	feedback: { string }?,
	-- What the node spent, in US dollars.
	cost: number?,
	-- A node that declares a handoff: the value it hands on.
	handoff: unknown?,
	-- Facts the run is now pinned to, merged into run.json, such as a bundle hash.
	pins: { [string]: unknown }?,
}

-- How a node's tools run a command: in a directory, with variables added to
-- the environment.
export type RunOptions = { cwd: string?, env: { [string]: string }? }

-- Tools a deterministic or gate node may use. None of them starts a harness.
export type Tools = {
	read run: (program: string, args: { string }, options: RunOptions?) -> runtimeTypes.RunResult,
	read readFile: (path: string) -> string,
	read writeFile: (path: string, contents: string) -> (),
	read isFile: (path: string) -> boolean,
	read isDir: (path: string) -> boolean,
	read makeDir: (path: string) -> (),
	read listDir: (path: string) -> { string },
	read removeDir: (path: string) -> (),
	read removeFile: (path: string) -> (),
	-- Moves a file over another in one step.
	read rename: (from: string, to: string) -> (),
	read sha256: (data: string) -> string,
	read jsonEncode: (value: unknown) -> string,
	read jsonDecode: (text: string) -> unknown,
	read jsonArray: (items: { any }) -> { any },
	read tempDir: () -> string,
	read env: (name: string) -> string?,
	read os: string,
	read log: (line: string) -> (),
	-- The runtime running this, by its path, to start this repository's
	-- scripts as a child from any directory.
	read executable: string,
	-- Optional concurrency primitives provided when the runtime can run
	-- multiple child commands at once.
	read defer: ((fn: () -> ()) -> ())?,
	read sleep: ((seconds: number) -> ())?,
}

-- What the launcher a run started with pinned about its client, so nodes can
-- plan around what it reads from above its directory.
export type HarnessPins = {
	id: string,
	-- The client's version, when recorded; nil for a launcher.
	version: string?,
	-- The pack layer that declared the launcher, when started with one.
	pack: string?,
	packVersion: string?,
	file: string?,
	sha256: string?,
	source: string?,
	commit: string?,
	upward: { harnessTypes.Upward },
	userConfig: string?,
	fileTools: { string },
}

-- run.json: what a run is, written when it begins and again whenever a node
-- returns pins.
export type Run = {
	id: string,
	-- The workflow as it was validated when the run began, so a resume runs
	-- the same graph whatever has happened to its file since.
	workflow: Workflow,
	-- id@version.
	name: string,
	file: string,
	-- This repository's root.
	root: string,
	inputs: { [string]: any },
	policy: Mode,
	runtime: string,
	harness: HarnessPins?,
	started: string,
	-- What nodes have pinned the run to, by name.
	pins: { [string]: any }?,
}

export type DeterministicContext = {
	-- Shared by every node of the run: what earlier nodes found. A node that
	-- receives handoffs gets a table of its own instead.
	read state: { [string]: any },
	read inputs: { [string]: any },
	-- The run, with its directory.
	read run: Run & { dir: string },
	read node: Node,
	read tools: Tools,
	-- The handoffs this node receives, by sender; for a check, the handoff of
	-- the attempt it judges.
	read handoffs: { [string]: unknown },
	-- For a check, the agent node and the attempt it judges.
	read judging: { node: string, attempt: number }?,
	-- This node's attempt or visit number, from 1.
	read attempt: number?,
	-- For a gate node, the snapshot file written before it ran.
	read snapshot: string?,
}

export type AgentContext = {
	read state: { [string]: any },
	read inputs: { [string]: any },
	read run: Run & { dir: string },
	read node: Node,
	read tools: Tools,
	read handoffs: { [string]: unknown },
	-- Every earlier node's record, unless the node's history is "none".
	read history: { NodeRecord },
	-- The attempt's number, counted across every visit of the run to the
	-- node: 1 on its first visit's first attempt.
	read attempt: number,
	-- The failed check's feedback, from the attempt before this one.
	read feedback: { string },
	-- What the person who sent the work back said, for every attempt of each
	-- agent node in the pass they reopened: with a review answer, or a retry.
	read told: { by: string, note: string, to: string?, from: string? }?,
	-- The commits made from the plans of this node's earlier visits that
	-- passed, in order, as the commit node after each recorded them.
	read committed: { { sha: string, subject: string } }?,
}

export type Status = "passed" | "failed" | "not run"

export type CheckRecord = {
	attempt: number,
	node: string,
	ok: boolean,
	summary: string,
	details: { [string]: unknown }?,
}

-- How a `human` node's question was answered.
export type Answer = {
	option: string,
	by: "person" | "policy",
	-- The policy rule that chose, when one did.
	rule: { mode: string, when: string, held: boolean }?,
	-- What the person said with their answer, kept with it as an annotation.
	note: string?,
	-- Who the person was, as the run was asked by them; nil in a record from
	-- before answers said.
	name: string?,
	-- The node a person's send-back answer sent the run to, when they named
	-- one rather than the node the workflow names for the answer.
	to: string?,
}

-- A person's note from a review send-back or retry, carried across the pass
-- it reopens until the next review clears or replaces it.
export type Told = { by: string, note: string, to: string, from: string? }

-- nodes/<n>-<node>.json: one visit.
export type NodeRecord = {
	-- The visit's place in the run, from 1.
	n: number,
	id: string,
	kind: Kind,
	status: Status,
	summary: string,
	seconds: number,
	-- An agent node: the number of its visit's last attempt. Attempts are
	-- numbered across every visit of a run to a node, so a later visit's
	-- first is `first`; nil when it is 1.
	attempts: number?,
	first: number?,
	-- An agent node's checks, as they ran on every attempt, in order.
	checks: { CheckRecord }?,
	details: { [string]: unknown }?,
	cost: number?,
	-- Recorded from an agent's attempt rather than run in its own place.
	asCheck: boolean?,
	-- A failed agent node judged again, on its workspace as it stood.
	recheck: Recheck?,
	answer: Answer?,
	-- A `human` node's question answered by trying a failed agent node again.
	retry: Retry?,
}

-- Who asked for a failed agent node to be tried again, from the question its
-- failure led the run to, why, at which commit of the framework, and the
-- attempt that opens.
export type Retry = {
	node: string,
	by: string,
	note: string,
	commit: string,
	attempt: number,
}

-- Who asked for a failed agent node to be judged again, why, at which
-- commit of the framework, and what its checks said before and now.
export type Recheck = {
	by: string,
	note: string,
	commit: string,
	attempt: number,
	before: { check: string, summary: string },
	after: { ok: boolean, check: string?, summary: string },
	-- How the workspace was found untouched: by its hash, or by its files alone.
	compared: "hash" | "files",
}

-- state.json: the checkpoint, rewritten after every visit.
export type Checkpoint = {
	status: "running" | "awaiting" | "finished" | "stopped",
	-- The node to visit next; nil once the run has ended.
	next: string?,
	-- Visits recorded so far.
	sequence: number,
	visits: { [string]: number },
	cost: number,
	state: { [string]: any },
	handoffs: { [string]: unknown },
	-- An agent's checks from its latest attempt, not yet recorded in their own place.
	checked: { [string]: NodeRecord },
	stopped: { at: string, reason: string }?,
	-- The run stopped and is visiting the workflow's `finally` node.
	finalizing: boolean?,
	-- The agent node a client is working, while it is open.
	working: Working?,
	-- A failed agent node a person asked to be tried again, until its visit
	-- opens: its first attempt is given this feedback.
	retry: { node: string, feedback: { string } }?,
	-- What a person said in sending the run on, for the node they sent it to.
	told: Told?,
}

-- A client's session on an open node, as whoever started it reports it.
export type ClientSession = {
	-- The launcher that started it; nil for a client nobody launched.
	launcher: string?,
	attempt: number,
	-- Where the client worked.
	workspace: string?,
	-- The commands the client's packet told it to run, whose paths the system named.
	commands: { string }?,
	-- Its transcript in the run directory, relative to it.
	transcript: string?,
	-- What the client reports, when its launcher reads its reports.
	cost: number?,
	-- Its launcher says the client spends nothing, so its cost is none rather
	-- than unknown; nil in a session recorded before sessions said.
	free: boolean?,
	turns: number?,
	-- Tokens its assistant events reported so far, when the client was stopped
	-- before it reported a cost; set together with `costEstimated`.
	tokens: number?,
	-- `cost` is nil and `tokens` stands in for it, estimated from tokens
	-- because the client was stopped before it reported a cost.
	costEstimated: boolean?,
	init: harnessTypes.Init?,
	events: { harnessTypes.Event }?,
	output: string?,
	seconds: number,
	ok: boolean,
	-- Why it did not end on its own, such as "timed out after 60 seconds".
	reason: string?,
	timedOut: boolean?,
	-- It stopped because its spend or its turns ran out.
	exhausted: boolean?,
	-- It ended in an error before taking a turn, as its client reports that:
	-- it never worked, so nothing it left is judged.
	unstarted: boolean?,
	-- It ended because its connection dropped, its service was unavailable or
	-- overloaded, or it exited without reporting a result.
	interrupted: boolean?,
	-- It ended because a command or tool call was refused by policy.
	refused: boolean?,
	-- Command lines the client refused during the session, in order.
	refusedCommands: { string }?,
	-- File paths the client refused to read during the session, in order.
	refusedPaths: { string }?,
	-- Set when the session ended because the client's only output said its
	-- account's quota was reached: when it resets, and how long that is from
	-- when the session ended.
	quota: { resets: string, wait: number }?,
	-- Seconds the launcher waited after this interrupted session before trying
	-- the same attempt again; nil when no retry followed.
	wait: number?,
	-- The model its launcher asked for, nil for the client's default, and why.
	model: string?,
	modelWhy: string?,
	-- Post-session facts reported by the launcher's report plug.
	reported: harnessTypes.Reported?,
	-- Why the launcher's report plug failed, when it did; never fails the session.
	reportError: string?,
}

-- An agent node that pauses the run, between its packet and its close.
export type Working = {
	node: string,
	-- The latest attempt's number, counted across every visit of the run to
	-- the node; until this visit opens one, the last of an earlier visit, or 0.
	attempt: number,
	-- This visit's first attempt; nil in a checkpoint from before attempts
	-- were numbered across visits, when every visit began at 1.
	first: number?,
	-- The attempt's packet has been written and waits for a client.
	opened: boolean,
	-- The packet's files in the run directory, and the rendered packet's hash.
	packet: { file: string, data: string, sha256: string }?,
	-- Every packet's hash, by attempt.
	packets: { { attempt: number, sha256: string } },
	feedback: { string },
	checks: { CheckRecord },
	-- Each check's result on the latest attempt.
	last: { [string]: { result: Result, seconds: number } },
	-- What the node's clients spent, in US dollars, as their launchers report it.
	cost: number,
	sessions: { ClientSession },
	-- What the person who sent the work back said, if they said anything.
	told: { by: string, note: string, to: string?, from: string? }?,
	-- A node that receives handoffs keeps its own state between opening and closing.
	state: { [string]: any }?,
	-- The launcher whose client works the attempt, while one does.
	launched: { launcher: string, attempt: number, transcript: string?, model: string? }?,
	began: number,
	-- What the workspace held when the latest attempt closed, before its checks.
	workspace: Fingerprint?,
	-- The attempts whose client reports no spend, which the ceiling priced at nothing.
	unpriced: { number }?,
	-- The attempts given fewer dollars than their budget, through a capped
	-- launcher whose ceiling had too little left for the whole of it.
	given: { { attempt: number, usd: number } }?,
}

-- What a node's workspace holds, so a later look can tell whether anything
-- changed: the commit it stands on, the files git shows as changed, and a
-- hash of those changes. `sha256` is nil for one known only by its files.
export type Fingerprint = {
	head: string?,
	files: { string },
	sha256: string?,
}

-- How an open node is closed: by the client, through `limen work done`, or by
-- whoever launched a client that exited without it.
export type Closing = {
	by: "client" | "runner",
	note: string?,
}

-- awaiting.json: what the run is waiting on. A `human` node waits on an
-- answer to its question; an agent node on a client, for its packet.
export type Awaiting = {
	node: string,
	-- "agent" for an agent node; absent for a `human` node.
	kind: "agent"?,
	question: string?,
	options: { string }?,
	-- An agent node: the attempt, its packet relative to the run directory and
	-- the packet's hash, once opened, and where its client works.
	attempt: number?,
	packet: string?,
	sha256: string?,
	workspace: string?,
}

-- What a pulled implementation's `open` returns: the packet's data, from
-- which `render` writes the packet, and where the client works.
export type Opened = {
	ok: boolean,
	summary: string?,
	packet: { [string]: any }?,
	workspace: string?,
}

-- An agent implementation the run pauses for: `open` prepares the node's
-- workspace and returns its packet's data, `render` writes the packet from
-- that data alone, and `close` takes what the client left once it is done.
-- The engine knows nothing of which client comes.
export type Pulled = {
	open: (ctx: AgentContext) -> Opened,
	render: (packet: { [string]: any }) -> string,
	close: (ctx: AgentContext, closing: Closing, packet: { [string]: any }) -> Result,
	-- Why a client's word that it is done is refused before anything closes,
	-- such as a handoff file missing a field; empty when it is not.
	ready: ((tools: Tools, packet: { [string]: any }) -> { string })?,
	-- The files the open attempt's role may read in its workspace, by their
	-- paths there, under a folder of it when one is given; nil and why when
	-- they cannot be told, or the folder is outside.
	files: ((ctx: AgentContext, packet: { [string]: any }, folder: string?) -> ({ string }?, string?))?,
	-- What the node's workspace holds now: taken as each attempt closes, and
	-- again before a recheck, which refuses when the two differ.
	fingerprint: ((ctx: AgentContext) -> Fingerprint?)?,
	-- What a record of the node says its workspace held when its last attempt
	-- closed, for a record made before fingerprints were taken.
	recorded: ((record: NodeRecord) -> Fingerprint?)?,
}

-- A run directory, read.
export type View = {
	dir: string,
	run: Run,
	checkpoint: Checkpoint,
	records: { NodeRecord },
	awaiting: Awaiting?,
}

export type Implementations = {
	deterministic: { [string]: (ctx: DeterministicContext) -> Result },
	gate: { [string]: (ctx: DeterministicContext) -> Result },
	-- Pulled implementations that pause the run for a client.
	agent: { [string]: Pulled },
	-- Report renderers, by name: report.md from a run directory alone.
	report: { [string]: (view: View) -> string },
}

return nil
