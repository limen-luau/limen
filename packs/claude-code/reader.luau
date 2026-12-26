--!strict
-- Reader process for Claude Code `--output-format stream-json` output.
-- Reads one line at a time from stdin and writes one line to stdout: a JSON
-- array of the events that line produced, possibly empty.

local runtime = require("@runtime")
local types = require("@harness/types")

type Event = types.Event
type Init = types.Init

local PATH_FIELDS = { "file_path", "path", "notebook_path" }

-- Error wording naming a connection, network or unavailable/overloaded service.
local INTERRUPTED_TERMS = {
	"connection",
	"disconnect",
	"econnreset",
	"econnrefused",
	"econnaborted",
	"epipe",
	"broken pipe",
	"socket hang up",
	"unexpected eof",
	"fetch failed",
	"network",
	"enetunreach",
	"ehostunreach",
	"enotfound",
	"unavailable",
	"overloaded",
	"bad gateway",
}

local function isInterruption(message: string?): boolean
	if not message or message == "" then
		return false
	end
	local lower = string.lower(message)
	for _, term in INTERRUPTED_TERMS do
		if string.find(lower, term, 1, true) then
			return true
		end
	end
	return false
end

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
	return runtime.jsonArray(out)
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
		tools = runtime.jsonArray(tools),
		mcpServers = runtime.jsonArray(servers),
		skills = list(e.skills),
		commands = list(e.slash_commands),
		plugins = runtime.jsonArray(plugins),
		builtins = runtime.jsonArray(builtins),
		agents = list(e.agents),
		model = if typeof(e.model) == "string" and e.model ~= "" then e.model else nil,
		memory = memory,
		cwd = tostring(e.cwd or ""),
	}
end

-- Tokens its own usage reports so far this session, kept across lines so a
-- client stopped before its final `result` event still has its spend estimated.
local totalTokens = 0
-- When the account's usage limit refused the session: the epoch second it
-- resets, from the client's rate-limit event.
local refusedUntil: number? = nil

local function tokensOf(usage: unknown): number?
	if typeof(usage) ~= "table" then
		return nil
	end
	local u = usage :: any
	local sum, any = 0, false
	for _, field in { "input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens" } do
		local value = tonumber(u[field])
		if value then
			sum += value
			any = true
		end
	end
	return if any then sum else nil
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

local function read(line: string): { Event }
	local ok, decoded = pcall(runtime.jsonDecode, line)
	if not ok or typeof(decoded) ~= "table" then
		return {}
	end
	local e = decoded :: any
	local found: { Event } = {}
	if e.type == "system" and e.subtype == "init" then
		table.insert(found, { kind = "init", init = initOf(e) } :: Event)
		-- Claude Code keeps a session's background task output under the system
		-- temporary folder, in claude/<working folder as a slug>/<session id>/,
		-- and spills long tool results under its config folder, in
		-- projects/<slug>/<session id>/; both folders are the session's own, as
		-- its workspace is.
		if typeof(e.session_id) == "string" and string.match(e.session_id, "^[%w%-]+$") and typeof(e.cwd) == "string" and e.cwd ~= "" then
			local slug = string.gsub(e.cwd, "[^%w%-]", "-")
			local temp = string.gsub(runtime.tempDir(), "\\", "/")
			table.insert(found, { kind = "scratch", path = `{temp}/claude/{slug}/{e.session_id}` } :: Event)
			local configured = runtime.env("CLAUDE_CONFIG_DIR")
			local config = if configured and configured ~= "" then string.gsub(configured, "\\", "/") else "~/.claude"
			table.insert(found, { kind = "scratch", path = `{config}/projects/{slug}/{e.session_id}` } :: Event)
		end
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
				table.insert(found, { kind = "call", id = tostring(block.id), server = server, tool = tool or name, input = input, paths = runtime.jsonArray(paths) } :: Event)
			elseif block.type == "text" and typeof(block.text) == "string" then
				table.insert(found, { kind = "text", text = block.text } :: Event)
			end
		end
		local messageTokens = tokensOf(e.message.usage)
		if messageTokens then
			totalTokens += messageTokens
			table.insert(found, { kind = "usage", used = totalTokens, size = messageTokens } :: Event)
		end
	elseif e.type == "user" and typeof(e.message) == "table" and typeof(e.message.content) == "table" then
		for _, block in e.message.content do
			if block.type == "tool_result" then
				table.insert(found, { kind = "result", id = tostring(block.tool_use_id), text = textOf(block.content), isError = block.is_error == true } :: Event)
			end
		end
	elseif e.type == "rate_limit_event" and typeof(e.rate_limit_info) == "table" then
		local info = e.rate_limit_info
		if info.status == "rejected" and tonumber(info.resetsAt) then
			refusedUntil = tonumber(info.resetsAt)
		end
	elseif e.type == "result" then
		local succeeded = e.subtype == "success" and e.is_error ~= true and refusedUntil == nil
		local exhausted = typeof(e.subtype) == "string" and string.match(e.subtype, "^error_max_") ~= nil
		local said: string? = if typeof(e.result) == "string" and e.result ~= "" then e.result else nil
		if not said and typeof(e.errors) == "table" then
			local parts = {}
			for _, item in e.errors do
				if typeof(item) == "string" and item ~= "" then
					table.insert(parts, item)
				end
			end
			if #parts > 0 then
				said = table.concat(parts, "; ")
			end
		end
		local quota: number? = if refusedUntil then math.max(1, refusedUntil - os.time()) else nil
		if quota then
			said = `the account's usage limit refused the session until {os.date("!%Y-%m-%dT%H:%M:%SZ", refusedUntil :: number)}`
		end
		local interrupted = not succeeded and not exhausted and (quota ~= nil or isInterruption(said))
		local unstarted = not succeeded and not exhausted and not interrupted and tonumber(e.num_turns) == 0
		table.insert(found, {
			kind = "done",
			ok = succeeded,
			output = if typeof(e.result) == "string" then e.result else "",
			cost = tonumber(e.total_cost_usd) or 0,
			turns = tonumber(e.num_turns) or 0,
			reason = if succeeded then nil elseif (unstarted or interrupted) and said then said else tostring(e.subtype),
			exhausted = if exhausted then true else nil,
			unstarted = if unstarted then true else nil,
			interrupted = if interrupted then true else nil,
			quota = quota,
		} :: Event)
	end
	return found
end

while true do
	local line = runtime.readLine()
	if line == nil then
		break
	end
	runtime.print(runtime.jsonEncode(runtime.jsonArray(read(line))))
end
