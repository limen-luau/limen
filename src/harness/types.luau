--!strict
-- What a harness is to the orchestrator: something that starts an agent
-- session in a directory, with a prompt, MCP servers and a budget, streams what
-- the session does, and returns its output and transcript. Every harness
-- reports the same events, so nothing outside its implementation knows which
-- harness ran.

export type McpServer = {
	command: string,
	args: { string },
}

export type Budget = {
	-- The most the session may spend, in US dollars.
	usd: number,
	-- The most model turns it may take; when absent, only the spend is capped.
	turns: number?,
	-- The most wall time a client may take, in seconds, before it is stopped.
	seconds: number?,
}

export type SessionOptions = {
	-- The session's working directory: the only files it may open itself.
	cwd: string,
	prompt: string,
	-- MCP servers by name. The session is given these and no others.
	mcp: { [string]: McpServer },
	budget: Budget,
	-- A model name the harness understands.
	model: string,
	-- A directory outside `cwd` where the harness may keep its own files, such
	-- as a configuration it writes for the session.
	scratch: string,
	-- What the session may do: "read" (the default) reads, finds and searches
	-- files; "write" also edits and writes them and runs the commands `allow`
	-- names.
	profile: Profile?,
	-- The write profile only: the commands the session may run, as patterns
	-- where `*` matches anything, such as "git commit *".
	allow: { string }?,
	-- Environment variables for the session and every command it runs.
	env: { [string]: string }?,
	-- Confinement switches to leave off, by id. Only the canary test sets it,
	-- to show what each switch holds.
	without: { string }?,
	-- Switches that are off unless named, by id. Only the probes set it.
	with: { string }?,
}

export type Profile = "read" | "write"

-- What the session was given, as it reports it when it starts.
-- A tool a session has: one the harness provides, or one of an MCP server's.
export type Tool = {
	name: string,
	-- The MCP server's name; nil for one the harness provides.
	server: string?,
}

export type Init = {
	tools: { Tool },
	-- Absent when the client does not report its MCP servers.
	mcpServers: { { name: string, status: string } }?,
	skills: { string },
	commands: { string },
	-- Plugins from the user or the account; a harness's built-in plugins are
	-- in `builtins`.
	plugins: { string },
	builtins: { string },
	agents: { string },
	model: string,
	-- Where the session may keep memory between sessions, when it can.
	memory: string?,
	cwd: string,
}

export type Event =
	{ kind: "init", init: Init }
	-- A tool call. `server` is the MCP server's name for a server's tool, nil
	-- for one the harness provides; `paths` are the file paths in its input.
	| { kind: "call", id: string, server: string?, tool: string, input: { [string]: unknown }, paths: { string } }
	| { kind: "result", id: string, text: string, isError: boolean }
	| { kind: "text", text: string }
	-- A folder the client keeps this session's own working files in, such as
	-- a tool's output it saved rather than returned; `~` is the user's home.
	| { kind: "scratch", path: string }
	-- `timedOut` when the client stopped itself at a time limit it was given;
	-- `exhausted` when it stopped because its spend or turns ran out;
	-- `unstarted` when it ended in an error before taking a turn, as each
	-- reader says its client reports that.
	| { kind: "done", ok: boolean, output: string, cost: number, turns: number, reason: string?, timedOut: boolean?, exhausted: boolean?, unstarted: boolean? }

export type Outcome = {
	-- The session finished on its own and reported success.
	ok: boolean,
	-- Its final answer.
	output: string,
	cost: number,
	turns: number,
	-- Why it did not finish, when it did not.
	reason: string?,
	init: Init?,
	events: { Event },
	-- Everything the session wrote, as it wrote it.
	transcript: string,
	seconds: number,
}

export type Session = {
	-- The next event, or nil once the session has ended.
	next: (self: Session) -> Event?,
	-- Reads every remaining event and returns the outcome.
	finish: (self: Session) -> Outcome,
}

-- A switch that keeps the session inside its context, and what it closes.
export type Switch = {
	id: string,
	closes: string,
}

export type Identity = {
	harness: string,
	version: string,
}

-- A file or folder a harness reads from its working directory and from
-- every directory above it.
export type Upward = {
	name: string,
	what: string,
}

export type Harness = {
	id: string,
	identity: (self: Harness) -> Identity,
	-- What it reads from above its working directory: a workspace with any of
	-- these over it is not clean.
	upward: { Upward },
	-- Its configuration folder for this user, given the process's environment.
	userConfig: (self: Harness, env: (name: string) -> string?) -> string?,
	-- The tools it gives a session of its own, beside the MCP servers' tools:
	-- reading, finding and searching files in the working directory.
	fileTools: { string },
	-- The programs this harness starts. A deterministic step may run none of them.
	programs: { string },
	-- Every switch it applies to a read session, in the order it applies them.
	confinement: { Switch },
	-- Each profile's tools and switches, for a harness that has more than the
	-- read profile.
	profiles: { [Profile]: { tools: { string }, switches: { Switch } } }?,
	start:(self: Harness, options: SessionOptions) -> Session,
}

return nil
