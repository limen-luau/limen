--!strict
-- Event, init, budget and upward-hazard types shared by client stream readers,
-- the launch read loop, and the workflow engine. Every client reader reports
-- the same events, so nothing in the core knows which client ran.

export type Budget = {
	-- The most the session may spend, in US dollars.
	usd: number,
	-- The most model turns it may take; when absent, only the spend is capped.
	turns: number?,
	-- The most wall time a client may take, in seconds, before it is stopped.
	seconds: number?,
}

-- A tool a session has: one the client provides, or one of an MCP server's.
export type Tool = {
	name: string,
	-- The MCP server's name; nil for one the client provides.
	server: string?,
}

-- What the session was given, as it reports it when it starts.
export type Init = {
	tools: { Tool },
	-- Absent when the client does not report its MCP servers.
	mcpServers: { { name: string, status: string } }?,
	skills: { string },
	commands: { string },
	-- Plugins from the user or the account; a client's built-in plugins are
	-- in `builtins`.
	plugins: { string },
	builtins: { string },
	agents: { string },
	-- Absent when the client does not report a model.
	model: string?,
	-- Absent when the client does not report a session identifier.
	session: string?,
	-- Where the session may keep memory between sessions, when it can.
	memory: string?,
	cwd: string,
}

export type PlanEntry = {
	content: string,
	status: string,
	priority: string?,
}

export type UsageCost = {
	amount: number,
	currency: string,
}

export type PermissionDecision = "allow" | "reject"

export type Event =
	{ kind: "init", init: Init }
	-- A tool call. `server` is the MCP server's name for a server's tool, nil
	-- for one the client provides; `paths` are the file paths in its input.
	| { kind: "call", id: string, server: string?, tool: string, input: { [string]: unknown }, paths: { string } }
	| { kind: "result", id: string, text: string, isError: boolean }
	| { kind: "text", text: string }
	| { kind: "thought", text: string }
	| { kind: "plan", entries: { PlanEntry } }
	| { kind: "usage", used: number, size: number, cost: UsageCost? }
	| {
		kind: "permission",
		id: string?,
		tool: string?,
		toolKind: string?,
		command: string?,
		paths: { string },
		decision: PermissionDecision,
		optionId: string?,
		reason: string?,
	}
	-- A folder the client keeps this session's own working files in, such as
	-- a tool's output it saved rather than returned; `~` is the user's home.
	| { kind: "scratch", path: string }
	-- `timedOut` when the client stopped itself at a time limit it was given;
	-- `exhausted` when it stopped because its spend or turns ran out;
	-- `unstarted` when it ended in an error before taking a turn, as each
	-- reader says its client reports that; `interrupted` when it ended because
	-- its connection dropped or its service was unavailable or overloaded;
	-- `refused` when it ended because a command or tool call was refused;
	-- `refusedCommands` and `refusedPaths` name the commands and file paths
	-- the client refused during the session, in order.
	| {
		kind: "done",
		ok: boolean,
		output: string,
		cost: number,
		turns: number,
		reason: string?,
		timedOut: boolean?,
		exhausted: boolean?,
		unstarted: boolean?,
		interrupted: boolean?,
		refused: boolean?,
		refusedCommands: { string }?,
		refusedPaths: { string }?,
		-- Seconds until the client's account quota resets, when it ended
		-- because its only output said the quota was reached.
		quota: number?,
	}

-- Post-session facts reported by a launcher's report plug.
export type Reported = {
	models: { string }?,
}

-- A file or folder a client reads from its working directory and from every
-- directory above it.
export type Upward = {
	name: string,
	what: string,
}

return nil
