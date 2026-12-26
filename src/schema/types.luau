--!strict
-- Schema v0: the shape of a context pack and everything it names.
-- ./validate.luau checks data against these at runtime, field for field.

-- A path pattern relative to a target's root: `/`-separated, with `*` for part
-- of one segment, `?` for one character and `**` for any number of segments.
export type Glob = string

-- Globs per target, keyed by target id.
export type TargetGlobs = { [string]: { Glob } }

-- "<id>@1.2.3", "@<library>/<pack>@1.2.3", or "./..." (resolved from .limen/).
export type PackRef = string

export type Role = {
	id: string,
	label: string,
	-- Who the role's output is for.
	audience: string,
	-- The paths this role is responsible for, per target.
	owns: TargetGlobs,
	-- The only things this role may read: target paths, and paths inside its pack.
	reads: {
		targets: TargetGlobs,
		pack: { string },
	},
	-- What must never reach this role or appear in its output. Forbids win over reads.
	forbids: {
		paths: TargetGlobs,
		vocabulary: { string },
	},
	-- The paths other roles may read as this role's contract, per target.
	exposes: TargetGlobs,
}

export type Pack = {
	id: string,
	version: string,
	-- Packs layered beneath this one, lowest first. Each is composed with
	-- whatever it extends before this pack is laid over it.
	extends: { PackRef },
	-- Paths inside the pack to role files.
	-- A role whose id a lower layer has is laid over that role, field by field.
	roles: { string },
	-- Policies by kind, each a path inside the pack: `commits` is the commit
	-- policy. A lower layer's policy of the same kind is patched rule by rule.
	policies: { [string]: string }?,
	-- Templates by name, each a path inside the pack: `record` renders a
	-- run's record. A later layer's template of the same name wins.
	templates: { [string]: string }?,
	-- Overrides of workflows, by the id of the workflow each overrides, each a
	-- path inside the pack. A later layer's override of the same id wins.
	workflows: { [string]: string }?,
	-- Launchers by id, each a path inside the pack. A later layer's launcher
	-- of the same id wins.
	launchers: { [string]: string }?,
	-- Document kinds by id, each a path inside the pack.
	kinds: { [string]: string }?,
	-- Guides declared by this pack to embed in agent packets whenever a target seats it.
	guides: { PackGuide }?,
	-- Checks declared by this pack to run whenever a target seats it.
	checks: { PackCheck }?,
	-- Compatible host API version ranges required by this pack.
	requires: PackRequires?,
	-- What a person should check before the pack is trusted, when it was drafted.
	review: { string }?,
	-- Entries of lower layers this layer takes out, by id. An id no lower
	-- layer has is an error.
	remove: PackRemoval?,
}

-- One word of a launcher's command, or a group of words left out whole when
-- a placeholder in it has no value, such as `["--max-turns", "{turns}"]`.
export type LauncherArg = string | { string }

-- How to start one agent client in a node's workspace: a command template
-- and what of the client's reports limen reads. Placeholders: {prompt},
-- {workspace}, {run} (the run's directory), {model}, {usd} and {turns} (the
-- node's budget), and {allow}, a word by itself that becomes one word per
-- command the packet allows in each form `allow` gives.
export type LauncherProtocol = "stream" | "acp"

export type Launcher = {
	id: string,
	description: string?,
	-- How limen speaks to the client: "stream" (the default) reads output lines,
	-- while "acp" drives the client over JSON-RPC 2.0 on stdio.
	protocol: LauncherProtocol?,
	command: { LauncherArg },
	-- Arguments that confine the client, after the command. A client works
	-- without them; they only narrow what it can reach.
	hardening: { LauncherArg }?,
	-- Arguments in the hardening's place when it is left off, for a client
	-- whose hardening is also what lets it work unattended: without them it
	-- would wait on a question nobody answers.
	unhardened: { LauncherArg }?,
	-- What the client reads on its standard input, as a template.
	stdin: string?,
	-- The forms each allowed command is written in for {allow}, each holding
	-- {command}: one word per command in each form, such as one rule for each
	-- shell a client may run it in.
	allow: { string }?,
	-- How the client matches a command against an allowed one: "glob", the
	-- default, where `*` matches anything; or "regex", where each allowed
	-- command is written as a regular expression for {command}, its text
	-- literal and each `*` any run of characters that cannot chain or
	-- substitute another command.
	matches: ("glob" | "regex")?,
	-- "either" for a client that may write a path's separators either way, as
	-- one that rewrites them for its platform does: each "/" in an allowed
	-- command stands for either separator.
	slashes: "either"?,
	-- Whether the client reports what it spent, in US dollars.
	spend: boolean,
	-- Program and arguments that read the client's output line by line, when
	-- limen reads it; `{pack}` is the client pack's directory.
	reader: { string }?,
	-- Program and arguments run once after a session ends, given reader events
	-- as JSON lines on stdin; `{pack}` is the client pack's directory and
	-- `{home}` is the user's home directory.
	report: { string }?,
	-- What the client reads as instructions from its directory and every one above.
	upward: { { name: string, what: string } }?,
	-- The client's own configuration folder, `~` for the home directory.
	config: string?,
	-- Seconds to wait after the agent runs `limen work done` for this
	-- launcher's client to exit before stopping it and judging what it left;
	-- overrides the runner's default grace.
	doneGrace: number?,
}

-- One ordered level-2 section heading declared by a document kind.
export type KindSection = {
	heading: string,
	required: boolean,
	description: string?,
}

-- Target kind and cardinality for a front matter reference field.
export type KindReference = {
	kind: string,
	many: boolean?,
}

-- One document kind declared by a pack.
export type Kind = {
	version: string,
	extends: string?,
	description: string?,
	key: string?,
	references: { [string]: KindReference }?,
	status: { string }?,
	import: { string }?,
	schema: { [string]: any },
	sections: { KindSection },
	template: string?,
	guide: string?,
}

export type PackRemoval = {
	roles: { string }?,
}

export type PackRequires = {
	limen: string?,
}

-- One guide declared by a pack, embedded in agent packets when a target seats
-- the pack. Shares one id namespace with `PackCheck`.
export type PackGuide = {
	id: string,
	path: string,
	claim: string,
}

-- One check declared by a pack, run when a target seats the pack.
-- Placeholders in `run`: `{pack}` (the pack's directory), `{snapshot}`
-- (the run's snapshot), `{settings}` (the seat's settings JSON file) and
-- `{findings}` (the findings JSON file path in the run directory).
export type PackCheck = {
	id: string,
	claim: string,
	run: { string },
}

-- One pack seated by a target: the version it was written for, its settings
-- object passed to the pack's checks as JSON, optional part ids switched off,
-- and optional notes on why.
export type PackSeat = {
	version: string,
	settings: { [string]: any },
	off: { string }?,
	notes: string?,
}

-- One rule of a policy. `check` names the evaluator that judges it; a rule
-- without one patches the rule of the same id in a lower layer. Every other
-- field is the evaluator's.
export type PolicyRule = {
	id: string,
	check: string?,
	-- A later layer turns a rule off without removing it.
	off: boolean?,
	[string]: any,
}

export type Policy = {
	id: string,
	version: string,
	-- Where the rules come from, for a person reading a finding.
	source: string,
	rules: { PolicyRule },
	-- Rules of lower layers this layer takes out, by id. An id no lower layer
	-- has is an error.
	remove: { string }?,
}

-- One pack layer that contributed to a composed policy.
export type PolicyLayer = {
	pack: string,
	source: string,
	version: string?,
	file: string?,
	sha256: string?,
	packSource: string?,
	commit: string?,
}

-- A policy once every layer has been laid over the ones below it.
export type ComposedPolicy = {
	kind: string,
	-- Each layer that holds the policy, lowest first, and its source.
	layers: { PolicyLayer },
	-- The rules that are on, in the order they were first declared.
	rules: { PolicyRule },
}

-- How a run's accepted work reaches the target's base branch.
--   branch         the run's branch is left, with how to merge it
--   fast-forward   the base branch moves to the run's, only when no checkout
--                  of it has uncommitted changes
--   pull-request   declared, and refused: publishing is the user's say
export type Integration = "branch" | "fast-forward" | "pull-request"

export type Target = {
	id: string,
	-- The target's checkout, relative to this repository's root; optional in
	-- .limen/limen.json, where load.target fills in the directory holding .limen/.
	path: string,
	pack: PackRef,
	-- What a checkout of the target needs before its commands run, such as
	-- installing dependencies: run in order wherever work happens, in a run's
	-- worktree before its first agent node and before `limen checks`.
	setup: { Command }?,
	-- Files a workspace needs for its commands to run, apart from what a
	-- role may read, such as a toolchain file: every workspace gets them, no
	-- role may change them, and they are never part of a role's context.
	environment: { Glob }?,
	-- Standing commands that must pass on any change to the target.
	checks: { Check }?,
	-- Pack and library repositories keyed by flat pack id or `@<library>`: a
	-- git URL, or a path to a repository (absolute, or relative to `.limen/`).
	sources: { [string]: string }?,
	-- Seated packs keyed by `limen/<name>` (bundled), `<id>` (flat sourced), or
	-- `@<library>/<pack>` (library sourced), whose checks run after the target's.
	seats: { [string]: PackSeat }?,
	-- Where a run's worktrees of the target go, relative to its checkout;
	-- `{id}` is the target's id. "../{id}-runs" when absent.
	worktrees: string?,
	-- The remote a run fetches its base from before it branches, such as
	-- "origin": its worktree starts at the remote's commit for the base, not
	-- the checkout's own. A run branches from the local base when absent.
	fetch: string?,
	-- Environment variables for every command and session in a worktree;
	-- `{worktree}` in a value is the worktree's absolute path.
	env: { [string]: string }?,
	-- Ordered tool directories, each absolute or relative to the target's
	-- checkout, placed first on PATH before `env` PATH and the inherited PATH.
	bin: { string }?,
	-- Default model name per launcher id, used when a run gives no model input.
	models: { [string]: string }?,
	-- Where the target keeps its own planning, relative to its checkout.
	planning: Planning?,
	-- How accepted work reaches the base branch; "branch" when absent.
	integrate: Integration?,
	-- The template a record is rendered with, by its name in the pack; "record"
	-- when absent.
	record: string?,
	-- What a person should check before the target is trusted, when it was drafted.
	review: { string }?,
}

-- A target's planning layout. `briefs` holds `queued/` and `active/`; a
-- record goes in `records` as `<id>.md`.
export type Planning = {
	-- ".artifacts" when absent.
	root: string?,
	-- "briefs" when absent, inside `root`.
	briefs: string?,
	-- "records" when absent, inside `root`.
	records: string?,
	-- Where notes are, inside `root`; "notes" when absent.
	notes: string?,
}

-- A command run in a directory of the target's checkout.
export type Command = {
	-- Relative to the checkout's root; "." for the root itself.
	cwd: string,
	run: { string },
	-- Globs of the target's paths: when given, the step reruns after an
	-- attempt only when the work changed a file one of them matches. Does
	-- not skip the step at setup time.
	paths: { Glob }?,
	-- Role ids for which this setup step runs at setup time; when omitted,
	-- it runs for every role.
	roles: { string }?,
}

-- A named standing check command run in a directory of the target's checkout.
export type Check = {
	id: string,
	-- Relative to the checkout's root; "." for the root itself.
	cwd: string,
	run: { string },
	-- Globs of the target's paths: when given, the check runs only when the
	-- work changed a file one of them matches, as a CI job's path filter does.
	paths: { Glob }?,
	-- When true, runs concurrently with other concurrent checks after all
	-- non-concurrent checks finish.
	concurrent: boolean?,
}

-- One uncommitted change from `git status --porcelain=v1 -z`.
export type ChangedFile = {
	code: string,
	path: string,
}

-- A role's identifier and scope resolved for the run's target.
export type SnapshotRole = {
	id: string,
	owns: { Glob },
	reads: {
		targets: { Glob },
		pack: { Glob },
	},
	forbids: {
		paths: { Glob },
		vocabulary: { string },
	},
	exposes: { Glob },
}

-- The receiving node of a handoff and the pack roles resolved for the target.
export type HandoffReceiver = {
	node: string,
	role: SnapshotRole,
	inputs: { string },
	roles: { SnapshotRole },
	target: string?,
}

-- The inputs a handoff sender recorded reading during its attempt.
export type SeenInputs = {
	dir: string,
	files: { string },
}

-- The run state written outside the worktree before a gate node runs.
export type Snapshot = {
	version: number,
	run: string,
	node: string,
	attempt: number,
	worktree: string?,
	base: string?,
	head: string?,
	changed: { ChangedFile },
	paths: { string },
	role: SnapshotRole?,
	policies: { [string]: ComposedPolicy },
	brief: string?,
	plan: string?,
	allowNoChange: boolean?,
	flags: { string }?,
	handoff: string?,
	receiver: HandoffReceiver?,
	seen: SeenInputs?,
}

export type RunNodeKind = "deterministic" | "gate" | "agent" | "human"
export type RunPolicyMode = "interactive" | "chained"
export type SessionOutcome = "finished" | "failed" | "timed-out" | "unstarted" | "exhausted" | "interrupted" | "refused"
export type ActiveRunState = "working" | "waiting-for-client" | "awaiting-answer"

export type PinValue = string | number | boolean

export type RunEventKind =
	"run.started"
	| "run.resumed"
	| "node.opened"
	| "attempt.noted"
	| "attempt.started"
	| "session.started"
	| "session.ended"
	| "checks.started"
	| "check.passed"
	| "check.failed"
	| "answer.awaited"
	| "answer.given"
	| "answer.warned"
	| "run.pinned"
	| "node.closed"
	| "run.finished"
	| "run.stopped"
	| "client.quota"

export type SessionReported = {
	models: { string }?,
}

-- One line of a run's append-only event log (events.jsonl).
export type RunEvent = {
	at: string,
	run: string,
	seq: number,
	kind: RunEventKind,
	workflow: string?,
	version: string?,
	policy: RunPolicyMode?,
	target: string?,
	node: string?,
	nodeKind: RunNodeKind?,
	role: string?,
	attempt: number?,
	launcher: string?,
	model: string?,
	transcript: string?,
	outcome: SessionOutcome?,
	reason: string?,
	reported: SessionReported?,
	reportError: string?,
	check: string?,
	summary: string?,
	question: string?,
	options: { string }?,
	option: string?,
	by: ("person" | "policy")?,
	name: string?,
	to: string?,
	note: string?,
	warning: string?,
	commands: { string }?,
	allowed: { string }?,
	pins: { [string]: PinValue }?,
	status: ("passed" | "failed")?,
	resets: string?,
	wait: number?,
}

-- The process that wrote a `working` entry: its id and this machine's name.
export type ActiveRunner = {
	pid: number,
	host: string,
}

-- Summary entry for one active run in runs/active.json.
export type ActiveRun = {
	id: string,
	workflow: string,
	target: string?,
	brief: string?,
	node: string?,
	state: ActiveRunState,
	seq: number,
	at: string,
	dir: string,
	-- The process that wrote this entry, present only while `state` is `working`.
	runner: ActiveRunner?,
	-- Whether a sweep found this entry's runner gone and moved it to
	-- `waiting-for-client` without a client ever picking it up.
	interrupted: boolean?,
}

-- runs/active.json: index of runs that have not finished or stopped.
export type ActiveRuns = {
	version: number,
	updated: string,
	runs: { ActiveRun },
}

export type SessionEventKind = "init" | "call" | "result" | "text" | "thought" | "plan" | "usage" | "permission" | "scratch" | "done"

export type SessionPlanEntry = {
	content: string,
	status: string,
	priority: string?,
}

export type SessionUsageCost = {
	amount: number,
	currency: string,
}

export type SessionPermissionDecision = "allow" | "reject"

export type SessionTool = {
	name: string,
	server: string?,
}

export type SessionMcpServer = {
	name: string,
	status: string,
}

export type SessionInit = {
	tools: { SessionTool },
	mcpServers: { SessionMcpServer }?,
	skills: { string },
	commands: { string },
	plugins: { string },
	builtins: { string },
	agents: { string },
	model: string?,
	session: string?,
	memory: string?,
	cwd: string,
}

-- One line of a session's neutral event log (sessions/<node>-<attempt>-<n>.events.jsonl).
export type SessionEvent = {
	at: string,
	seq: number,
	kind: SessionEventKind,
	init: SessionInit?,
	id: string?,
	server: string?,
	tool: string?,
	input: { [string]: unknown }?,
	paths: { string }?,
	text: string?,
	isError: boolean?,
	entries: { SessionPlanEntry }?,
	used: number?,
	size: number?,
	toolKind: string?,
	command: string?,
	decision: SessionPermissionDecision?,
	optionId: string?,
	path: string?,
	ok: boolean?,
	output: string?,
	cost: (number | SessionUsageCost)?,
	turns: number?,
	reason: string?,
	timedOut: boolean?,
	exhausted: boolean?,
	unstarted: boolean?,
	interrupted: boolean?,
	refused: boolean?,
	refusedCommands: { string }?,
	refusedPaths: { string }?,
	-- Seconds until the client's account quota resets, when a done event ended
	-- the session because it reported the quota reached.
	quota: number?,
}

export type CatalogOrigin = "bundled" | "packs" | "target-local" | "target-installed"

export type CatalogSocket = {
	id: string,
	description: string,
}

export type CatalogRole = {
	id: string,
	label: string,
}

export type CatalogCheck = {
	id: string,
	claim: string,
}

export type CatalogContributions = {
	roles: { CatalogRole },
	checks: { CatalogCheck },
	guides: { string },
	kinds: { string },
	launchers: { string },
	policies: { string },
	templates: { string },
	workflows: { string },
	[string]: any,
}

export type CatalogPack = {
	id: string,
	version: string,
	location: string,
	origin: CatalogOrigin,
	summary: string?,
	extends: { PackRef },
	contributions: CatalogContributions,
	kindBases: { [string]: string }?,
}

export type CatalogPlugOrigin = "declared" | "inherited"

export type CatalogKindKey = {
	field: string,
	inherited: boolean,
}

export type CatalogKindPlugs = {
	status: CatalogPlugOrigin?,
	import: CatalogPlugOrigin?,
}

export type CatalogKind = {
	id: string,
	version: string,
	key: CatalogKindKey?,
	extends: string?,
	plugs: CatalogKindPlugs,
	description: string?,
}

export type CatalogMatrixRow = {
	id: string,
	version: string,
	location: string,
	sockets: { [string]: boolean },
}

export type CatalogLayer = {
	id: string,
	version: string,
	location: string,
	person: boolean,
}

export type CatalogSeat = {
	key: string,
	version: string,
	settings: { string },
}

export type CatalogTarget = {
	id: string,
	file: string,
	pack: string,
	layers: { CatalogLayer },
	seats: { CatalogSeat },
}

-- Output of `limen catalog --format json`.
export type Catalog = {
	version: number,
	sockets: { CatalogSocket },
	packs: { CatalogPack },
	kinds: { CatalogKind },
	matrix: { CatalogMatrixRow },
	target: CatalogTarget?,
}

export type FindingSeverity = "error" | "warning" | "info"

-- One structured finding reported by a check.
export type Finding = {
	path: string,
	line: number?,
	rule: string,
	message: string,
	severity: FindingSeverity,
	added: boolean,
}

-- Structured findings document written by a check (`schemas/finding.json`).
export type FindingsDocument = {
	version: number,
	check: string,
	findings: { Finding },
}

export type DocumentStatus = {
	status: string,
	detail: string?,
}

export type DocumentSection = {
	heading: string,
	line: number,
}

export type DocumentKey = string | number

export type DocumentReferenceTarget = string | { string }

export type DocumentRecord = {
	path: string,
	kind: string?,
	baseKind: string?,
	version: string?,
	title: string?,
	key: DocumentKey?,
	fields: { [string]: unknown },
	references: { [string]: DocumentReferenceTarget },
	sections: { DocumentSection },
	status: DocumentStatus?,
	problems: { string }?,
}

-- JSON output of `limen docs list | show | check --format json` (`schemas/documents.json`).
export type DocumentsOutput = {
	version: number,
	target: string,
	documents: { DocumentRecord },
	problems: { string }?,
	notices: { string }?,
}

export type ChangeFactsInterface = {
	name: string,
	signature: string,
	default: string?,
}

export type ChangeFactsDecision = {
	decision: string,
	reason: string,
	anchors: { string }?,
}

-- Handoff carrying what a change does and why (`schemas/handoffs/change-facts.json`).
export type ChangeFacts = {
	behavior: string,
	interfaces: { ChangeFactsInterface },
	constraints: { string },
	decisions: { ChangeFactsDecision },
	open: { string },
}

export type WorkspaceTarget = {
	path: string,
	id: string?,
}

-- A workspace file listing targets (`schemas/workspace.json`).
export type WorkspaceConfig = {
	targets: { WorkspaceTarget },
}

export type CoordinateRunningStanding = "unfinished" | "client"

export type CoordinateRunningRun = {
	id: string,
	standing: CoordinateRunningStanding,
	node: string?,
	brief: string?,
	attempt: number?,
	started: string?,
}

export type CoordinateWaitingRun = {
	id: string,
	node: string,
	question: string,
	resume: string,
	options: { string }?,
	brief: string?,
	started: string?,
}

export type CoordinateUnlandedRun = {
	id: string,
	brief: string?,
	branch: string?,
	base: string?,
	head: string?,
	merge: string?,
	note: string?,
}

export type CoordinateDocumentKind = {
	kind: string,
	total: number,
	byStatus: { [string]: number }?,
}

export type CoordinateLoadedTarget = {
	ok: true,
	id: string,
	path: string,
	checkout: string,
	running: { CoordinateRunningRun },
	waiting: { CoordinateWaitingRun },
	unlanded: { CoordinateUnlandedRun },
	queued: { string },
	documents: { CoordinateDocumentKind }?,
}

export type CoordinateFailedTarget = {
	ok: false,
	id: string?,
	path: string,
	error: string,
}

export type CoordinateTarget = CoordinateLoadedTarget | CoordinateFailedTarget

-- JSON output of `limen coordinate --format json` (`schemas/coordinate.json`).
export type CoordinateReport = {
	version: number,
	workspace: string?,
	targets: { CoordinateTarget },
}

export type RunsReportFilters = {
	target: string?,
	since: string?,
}

export type RunsReportRow = {
	role: string,
	launcher: string,
	model: string,
	runs: number,
	accepted: number,
	firstAttemptPasses: number,
	passedCount: number,
	meanAttemptsToPass: number?,
	gateFailures: { [string]: number },
	totalCost: number?,
	meanCost: number?,
	costCount: number,
	meanTurns: number?,
	turnsCount: number,
	meanImplementMinutes: number?,
	implementMinutesCount: number,
}

export type RunsReportMissingField = {
	field: string,
	records: number,
	rows: number,
}

-- JSON output of `limen runs report --json` (`schemas/runs-report.json`).
export type RunsReport = {
	version: number,
	filters: RunsReportFilters?,
	records: number,
	unreadable: number,
	rows: { RunsReportRow },
	missingFields: { RunsReportMissingField },
}

return nil
