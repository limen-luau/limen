--!strict
-- Claude Code, driven headless as a child process. This file is the only
-- place that names it or its flags.
--
-- A session reads its prompt from stdin, prints `stream-json`, and is read
-- until its `result` event: with MCP servers configured it does not always
-- exit by itself once it has answered, so the process is stopped then.

local runtime = require("@runtime")
local types = require("./types")

type Event = types.Event
type Init = types.Init

local PROGRAM = "claude"

local FILE_TOOLS = { "Read", "Glob", "Grep" }
local WRITE_TOOLS = { "Read", "Glob", "Grep", "Edit", "Write", "Bash" }

-- A switch: its flags, given the session, and what it closes. One marked
-- `optIn` is applied only when a session names it in `with`.
type SwitchSpec = { id: string, closes: string, flags: (options: types.SessionOptions) -> { string }, optIn: boolean? }

local function fixed(...: string): (options: types.SessionOptions) -> { string }
	local flags = { ... }
	return function(_options: types.SessionOptions): { string }
		return flags
	end
end

-- The minimal set of switches that keeps a read session inside its context:
-- each flag, and what it closes. The canary test (tests/canary.luau --ablate)
-- leaves each off in turn, and each lets something through; docs/probes.md
-- records what. Two flags tried beside these are left out because they close
-- nothing these leave open: `--permission-prompts none` refuses file tools
-- reaching outside the working directory, which `--restricted` already
-- refuses, and `--setting-sources ""` skips settings files, which
-- `--restricted` already ignores.
local SWITCHES: { SwitchSpec } = {
	{
		id = "restricted",
		closes = "user and project settings, the plugins they enable, auto memory, and file tools reaching outside the working directory",
		flags = fixed("--restricted"),
	},
	{
		id = "strict-mcp-config",
		closes = "MCP servers from the user's configuration and account, such as connectors",
		flags = fixed("--strict-mcp-config"),
	},
	{
		id = "disable-slash-commands",
		closes = "skills, from the user, plugins and the account",
		flags = fixed("--disable-slash-commands"),
	},
	{
		id = "tools",
		closes = "every built-in tool but reading, finding and searching files",
		flags = fixed("--tools", table.concat(FILE_TOOLS, ",")),
	},
}

-- What a write session may call without asking: editing and writing files,
-- and Bash for each allowed command, as the pattern the harness matches a
-- command against.
local function allowed(options: types.SessionOptions): { string }
	local patterns = { "Edit", "Write" }
	for _, command in options.allow or {} do
		table.insert(patterns, `Bash({command})`)
	end
	return patterns
end

-- The switches that keep a write session to its worktree and its allow list.
-- docs/probes.md records what each holds, from tests/canary.luau --write --ablate.
local WRITE_SWITCHES: { SwitchSpec } = {
	SWITCHES[1],
	SWITCHES[2],
	SWITCHES[3],
	{
		id = "tools",
		closes = "every built-in tool but files, editing them and Bash: PowerShell, the web, agents and the rest",
		flags = fixed("--tools", table.concat(WRITE_TOOLS, ",")),
	},
	{
		id = "permission-mode",
		closes = "any tool call no allow rule approves",
		flags = fixed("--permission-mode", "dontAsk"),
	},
	{
		id = "allow",
		closes = "every command but the allowed ones",
		flags = function(options: types.SessionOptions): { string }
			local flags = { "--allowedTools" }
			local patterns = allowed(options)
			table.move(patterns, 1, #patterns, 2, flags)
			return flags
		end,
	},
	{
		id = "safe-mode",
		closes = "customizations: CLAUDE.md, hooks, plugins, agents and output styles",
		flags = fixed("--safe-mode"),
		optIn = true,
	},
}

local PROFILES: { [types.Profile]: { SwitchSpec } } = { read = SWITCHES, write = WRITE_SWITCHES }

-- Input fields of the built-in tools that hold a file path or a glob.
local PATH_FIELDS = { "file_path", "path", "notebook_path" }

local function list(value: unknown): { string }
	local out = {}
	if typeof(value) == "table" then
		for _, item in value :: { unknown } do
			if typeof(item) == "string" then
				table.insert(out, item)
			elseif typeof(item) == "table" and typeof((item :: any).name) == "string" then
				table.insert(out, (item :: any).name)
			end
		end
	end
	return out
end

local function initOf(e: any): Init
	local servers = {}
	if typeof(e.mcp_servers) == "table" then
		for _, server in e.mcp_servers do
			table.insert(servers, { name = tostring(server.name), status = tostring(server.status) })
		end
	end
	local plugins, builtins = {}, {}
	if typeof(e.plugins) == "table" then
		for _, plugin in e.plugins do
			local name = tostring(plugin.source or plugin.name)
			if plugin.path == "builtin" or string.match(name, "@builtin$") then
				table.insert(builtins, name)
			else
				table.insert(plugins, name)
			end
		end
	end
	local memory: string? = nil
	if typeof(e.memory_paths) == "table" then
		for _, path in e.memory_paths do
			memory = tostring(path)
		end
	end
	local tools = {}
	for _, name in list(e.tools) do
		local server, tool = string.match(name, "^mcp__(.-)__(.+)$")
		table.insert(tools, { name = tool or name, server = server })
	end
	return {
		tools = tools,
		mcpServers = servers,
		skills = list(e.skills),
		commands = list(e.slash_commands),
		plugins = plugins,
		builtins = builtins,
		agents = list(e.agents),
		model = tostring(e.model or ""),
		memory = memory,
		cwd = tostring(e.cwd or ""),
	}
end

local function textOf(content: unknown): string
	if typeof(content) == "string" then
		return content
	end
	local parts = {}
	if typeof(content) == "table" then
		for _, block in content :: { any } do
			if typeof(block) == "table" and typeof(block.text) == "string" then
				table.insert(parts, block.text)
			end
		end
	end
	return table.concat(parts, "\n")
end

-- The events one line of the stream carries.
local function eventsOf(line: string): { Event }
	local ok, decoded = pcall(runtime.jsonDecode, line)
	if not ok or typeof(decoded) ~= "table" then
		return {}
	end
	local e = decoded :: any
	local found: { Event } = {}
	if e.type == "system" and e.subtype == "init" then
		table.insert(found, { kind = "init", init = initOf(e) } :: Event)
	elseif e.type == "assistant" and typeof(e.message) == "table" and typeof(e.message.content) == "table" then
		for _, block in e.message.content do
			if block.type == "tool_use" then
				local name = tostring(block.name)
				local server, tool = string.match(name, "^mcp__(.-)__(.+)$")
				local input = if typeof(block.input) == "table" then block.input else {}
				local paths = {}
				for _, field in PATH_FIELDS do
					if typeof(input[field]) == "string" then
						table.insert(paths, input[field])
					end
				end
				if name == "Glob" and typeof(input.pattern) == "string" then
					table.insert(paths, input.pattern)
				end
				table.insert(found, { kind = "call", id = tostring(block.id), server = server, tool = tool or name, input = input, paths = paths } :: Event)
			elseif block.type == "text" and typeof(block.text) == "string" then
				table.insert(found, { kind = "text", text = block.text } :: Event)
			end
		end
	elseif e.type == "user" and typeof(e.message) == "table" and typeof(e.message.content) == "table" then
		for _, block in e.message.content do
			if block.type == "tool_result" then
				table.insert(found, { kind = "result", id = tostring(block.tool_use_id), text = textOf(block.content), isError = block.is_error == true } :: Event)
			end
		end
	elseif e.type == "result" then
		local succeeded = e.subtype == "success" and e.is_error ~= true
		local exhausted = typeof(e.subtype) == "string" and string.match(e.subtype, "^error_max_") ~= nil
		-- An error result that counts no turn: the client ended before its
		-- first reply, and says why in its result when it says anything.
		local unstarted = not succeeded and not exhausted and tonumber(e.num_turns) == 0
		local said = if typeof(e.result) == "string" and e.result ~= "" then e.result else nil
		table.insert(found, {
			kind = "done",
			ok = succeeded,
			output = if typeof(e.result) == "string" then e.result else "",
			cost = tonumber(e.total_cost_usd) or 0,
			turns = tonumber(e.num_turns) or 0,
			reason = if succeeded then nil elseif unstarted and said then said else tostring(e.subtype),
			-- Its spend or its turns ran out: error_max_budget_usd, error_max_turns.
			exhausted = if exhausted then true else nil,
			unstarted = if unstarted then true else nil,
		} :: Event)
	end
	return found
end

local function argsFor(options: types.SessionOptions, config: string): { string }
	local args = {
		"-p",
		"--model",
		options.model,
		"--output-format",
		"stream-json",
		"--verbose",
		"--max-budget-usd",
		string.format("%.2f", options.budget.usd),
		"--no-session-persistence",
		"--mcp-config",
		config,
	}
	if options.budget.turns then
		table.insert(args, 7, "--max-turns")
		table.insert(args, 8, tostring(options.budget.turns))
	end
	local servers = {}
	for name in options.mcp do
		table.insert(servers, `mcp__{name}`)
	end
	table.sort(servers)
	if #servers > 0 then
		-- An MCP tool asks for permission before its first call; this answers yes
		-- for the servers given, and only for them.
		table.insert(args, "--allowedTools")
		table.insert(args, table.concat(servers, ","))
	end
	local without, with = {}, {}
	for _, id in options.without or {} do
		without[id] = true
	end
	for _, id in options.with or {} do
		with[id] = true
	end
	local profile: types.Profile = options.profile or "read"
	for _, switch in PROFILES[profile] do
		if if switch.optIn then with[switch.id] else not without[switch.id] then
			local flags = switch.flags(options)
			table.move(flags, 1, #flags, #args + 1, args)
		end
	end
	return args
end

local function start(_self: types.Harness, options: types.SessionOptions): types.Session
	local servers = {}
	for name, server in options.mcp do
		servers[name] = { command = server.command, args = runtime.jsonArray(server.args) }
	end
	local config = `{options.scratch}/mcp.json`
	runtime.writeFile(config, runtime.jsonEncode({ mcpServers = servers }))

	local began = os.clock()
	local child = runtime.spawn(PROGRAM, argsFor(options, config), { cwd = options.cwd, env = options.env })
	child:write(options.prompt)
	child:closeStdin()

	local lines: { string } = {}
	local pending: { Event } = {}
	local events: { Event } = {}
	local ended, timedOut = false, false
	local init: Init? = nil
	local done: Event? = nil

	-- A session that never reports a result is stopped at the turn budget's
	-- worth of time, or after an hour when its turns are not capped, so a hung
	-- harness cannot hang the run.
	local limit = if options.budget.turns then math.max(120, options.budget.turns * 60) else 3600
	local cancel = runtime.after(limit, function()
		if not ended then
			timedOut = true
			child:kill()
		end
	end)

	local session = {} :: types.Session
	function session.next(_s: types.Session): Event?
		while #pending == 0 do
			if ended then
				return nil
			end
			local line = child:readLine()
			if line == nil then
				ended = true
				break
			end
			table.insert(lines, line)
			for _, event in eventsOf(line) do
				table.insert(pending, event)
			end
		end
		local event = table.remove(pending, 1)
		if event == nil then
			return nil
		end
		table.insert(events, event)
		if event.kind == "init" then
			init = event.init
		elseif event.kind == "done" then
			done = event
			ended = true
			child:kill()
		end
		return event
	end
	function session.finish(s: types.Session): types.Outcome
		while s:next() do
		end
		ended = true
		cancel()
		-- Stopped, but not gone until it exits: on Windows a process holds its
		-- working directory, so the workspace cannot be removed before this.
		pcall(child.kill, child)
		pcall(child.wait, child)
		local final = done :: any
		return {
			ok = final ~= nil and final.ok,
			output = if final then final.output else "",
			cost = if final then final.cost else 0,
			turns = if final then final.turns else 0,
			reason = if final then final.reason elseif timedOut then `stopped after {limit} seconds without a result` else "ended without a result",
			init = init,
			events = events,
			transcript = table.concat(lines, "\n") .. "\n",
			seconds = os.clock() - began,
		}
	end
	return session
end

-- A profile's switches as the interface describes them: what each closes.
local function describe(specs: { SwitchSpec }): { types.Switch }
	local out: { types.Switch } = {}
	for _, switch in specs do
		if not switch.optIn then
			table.insert(out, { id = switch.id, closes = switch.closes })
		end
	end
	return table.freeze(out)
end

local switches = describe(SWITCHES)

local PROFILE_TOOLS: { [types.Profile]: { tools: { string }, switches: { types.Switch } } } = {
	read = { tools = FILE_TOOLS, switches = switches },
	write = { tools = WRITE_TOOLS, switches = describe(WRITE_SWITCHES) },
}

local identity: types.Identity? = nil

local harness: types.Harness = {
	id = "claude-code",
	identity = function(_self: types.Harness): types.Identity
		if not identity then
			local result = runtime.run(PROGRAM, { "--version" })
			identity = {
				harness = "claude-code",
				version = string.match(result.stdout, "(%d+%.%d+%.%d+)") or string.gsub(result.stdout, "%s+$", ""),
			}
		end
		return identity :: types.Identity
	end,
	-- CLAUDE.md files are read from the working directory and every parent, and
	-- AGENTS.md by the built-in agents-md plugin, which no switch turns off.
	upward = table.freeze({
		{ name = "CLAUDE.md", what = "an instruction file Claude Code reads from every parent" },
		{ name = "CLAUDE.local.md", what = "an instruction file Claude Code reads from every parent" },
		{ name = "AGENTS.md", what = "an instruction file the built-in agents-md plugin reads from every parent" },
		{ name = ".claude", what = "a Claude Code project folder: settings, skills, agents and commands" },
	}),
	userConfig = function(_self: types.Harness, env: (name: string) -> string?): string?
		local home = env("USERPROFILE") or env("HOME")
		return if home then `{(string.gsub(home, "\\", "/"))}/.claude` else nil
	end,
	fileTools = FILE_TOOLS,
	programs = { PROGRAM },
	confinement = switches,
	profiles = table.freeze(PROFILE_TOOLS),
	start = start,
}

-- What a Claude Code client printed with `--output-format stream-json`, read
-- as the events every harness reports: what the session was given, its tool
-- calls, and its result with what it spent. A launcher whose `reports` is
-- "claude-code" has its client's output read by this.
local function report(line: string): { Event }
	return eventsOf(line)
end

return table.freeze({ harness = table.freeze(harness), report = report })
