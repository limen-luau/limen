--!strict
-- Reader process for Antigravity CLI `--output-format stream-json` output.
-- Reads one line at a time from stdin and writes one line to stdout: a JSON
-- array of the events that line produced, possibly empty. Keeps the calls
-- seen, reply text, conversations seen, and whether any step ran across lines.
--
--   init          the session's `cwd`, its `tools` by name, and its
--                 `permission_mode`
--   step_update   one step as it runs and once it is done: `step_type` is
--                 user_input, agent_response (`text_delta`, `usage`), tool
--                 (`tool_info` with `name`, `parameters`, then `output` or
--                 `error`), subagent (`subagent_info`) or system_message;
--                 `state` is ACTIVE, DONE or ERROR
--   result        the end: `status`, `response`, `error`, `num_turns`,
--                 `usage`, `finished_reason` and `denied_actions`
--
-- Read as Antigravity CLI 1.5 writes it; a later version may change the shape.

local runtime = require("@runtime")
local types = require("@harness/types")

type Event = types.Event

local PATH_FIELDS = { "Path" }
local TIMED_OUT = "print_timeout"
local QUOTA_PATTERN = "Individual quota reached.-[Rr]esets in (%d+)h(%d+)m(%d+)s"

-- Seconds until reset, when `text` says the account's quota was reached.
local function quotaSeconds(text: string?): number?
	if not text or text == "" then
		return nil
	end
	local h, m, s = string.match(text, QUOTA_PATTERN)
	if not h then
		return nil
	end
	return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s)
end
local COMMAND_REFUSAL = 'permission check failed for unsandboxed "'
local READ_REFUSAL = 'permission check failed for read_file "'
local MAX_NAMED_REFUSALS = 3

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

local called: { [string]: boolean } = {}
local reply: { string } = {}
local stepped = false
local conversations: { [string]: boolean } = {}
local refusedCommands: { string } = {}
local refusedPaths: { string } = {}
local refusedItems: { { kind: "command" | "path", value: string } } = {}
local seenCommand: { [string]: boolean } = {}
local seenPath: { [string]: boolean } = {}

local function extractRefused(message: string, prefix: string, fallbackParam: unknown): string?
	if string.sub(message, 1, #prefix) ~= prefix then
		return nil
	end
	local firstLine = string.match(message, "^([^\r\n]*)") or message
	local rest = string.sub(firstLine, #prefix + 1)
	if typeof(fallbackParam) == "string" and fallbackParam ~= "" then
		if string.sub(rest, 1, #fallbackParam + 1) == fallbackParam .. '"' then
			return fallbackParam
		end
	end
	local value = string.match(rest, '^(.-)":') or string.match(rest, '^(.+)"$')
	if value and value ~= "" then
		return value
	end
	return nil
end

local function recordRefusal(message: string, input: { [string]: any })
	local cmd = extractRefused(message, COMMAND_REFUSAL, input.CommandLine or input.command)
	if cmd then
		if not seenCommand[cmd] then
			seenCommand[cmd] = true
			table.insert(refusedCommands, cmd)
			table.insert(refusedItems, { kind = "command", value = cmd })
		end
		return
	end
	local path = extractRefused(message, READ_REFUSAL, input.Path)
	if path then
		if not seenPath[path] then
			seenPath[path] = true
			table.insert(refusedPaths, path)
			table.insert(refusedItems, { kind = "path", value = path })
		end
	end
end

local function formatRefusedItems(items: { { kind: "command" | "path", value: string } }): string?
	if #items == 0 then
		return nil
	end
	local shown: { string } = {}
	local limit = math.min(#items, MAX_NAMED_REFUSALS)
	for index = 1, limit do
		local item = items[index]
		if item.kind == "path" then
			table.insert(shown, `read \`{item.value}\``)
		else
			table.insert(shown, `\`{item.value}\``)
		end
	end
	local text = table.concat(shown, ", ")
	if #items > MAX_NAMED_REFUSALS then
		text ..= `, and {#items - MAX_NAMED_REFUSALS} more`
	end
	return text
end

local function read(line: string): { Event }
	local ok, decoded = pcall(runtime.jsonDecode, line)
	if not ok or typeof(decoded) ~= "table" then
		return {}
	end
	local e = decoded :: any
	local found: { Event } = {}
	if e.event == "init" and typeof(e.init) == "table" then
		local tools = {}
		for _, name in if typeof(e.init.tools) == "table" then e.init.tools else {} do
			if typeof(name) == "string" then
				table.insert(tools, { name = name })
			end
		end
		local conversation = if typeof(e.conversation_id) == "string" and e.conversation_id ~= ""
			then e.conversation_id
			elseif typeof(e.init.conversation_id) == "string" and e.init.conversation_id ~= "" then e.init.conversation_id
			else nil
		table.insert(found, {
			kind = "init",
			init = {
				tools = runtime.jsonArray(tools),
				skills = runtime.jsonArray({}),
				commands = runtime.jsonArray({}),
				plugins = runtime.jsonArray({}),
				builtins = runtime.jsonArray({}),
				agents = runtime.jsonArray({}),
				model = if typeof(e.init.model) == "string" and e.init.model ~= "" then e.init.model else nil,
				session = conversation,
				cwd = tostring(e.init.cwd or ""),
			},
		} :: Event)
	elseif e.event == "step_update" and typeof(e.step_update) == "table" then
		local step = e.step_update
		if step.step_type ~= "user_input" then
			stepped = true
		end
		local id = `{tostring(step.conversation_id or "")}:{tostring(step.step_index)}`
		local conversation = step.conversation_id
		if typeof(conversation) == "string" and string.match(conversation, "^[%w%-]+$") and not conversations[conversation] then
			conversations[conversation] = true
			table.insert(found, { kind = "scratch", path = `~/.gemini/antigravity-cli/brain/{conversation}` } :: Event)
		end
		if step.step_type == "agent_response" and typeof(step.text_delta) == "string" and step.text_delta ~= "" then
			table.insert(reply, step.text_delta)
			table.insert(found, { kind = "text", text = step.text_delta } :: Event)
		elseif step.step_type == "tool" or step.step_type == "subagent" then
			local info = if typeof(step.tool_info) == "table" then step.tool_info else {}
			local input = if typeof(info.parameters) == "table" then info.parameters
				elseif typeof(step.subagent_info) == "table" then step.subagent_info
				else {}
			if not called[id] then
				called[id] = true
				-- A command line under the name every harness's command takes.
				if typeof(input.CommandLine) == "string" and input.command == nil then
					input = table.clone(input)
					input.command = input.CommandLine
				end
				local paths = {}
				for _, field in PATH_FIELDS do
					if typeof(input[field]) == "string" then
						table.insert(paths, input[field])
					end
				end
				local tool = tostring(step.tool_name or info.name or step.step_type)
				table.insert(found, { kind = "call", id = id, tool = tool, input = input, paths = runtime.jsonArray(paths) } :: Event)
			end
			if step.state == "DONE" or step.state == "ERROR" then
				local failed = step.state == "ERROR" or typeof(info.error) == "table"
				local text = if typeof(info.output) == "string" then info.output
					elseif typeof(info.error) == "table" then tostring(info.error.message)
					else ""
				if failed and typeof(info.error) == "table" and typeof(info.error.message) == "string" then
					recordRefusal(info.error.message, input)
				end
				table.insert(found, { kind = "result", id = id, text = text, isError = failed } :: Event)
			end
		end
	elseif e.event == "result" and typeof(e.result) == "table" then
		local r = e.result
		local succeeded = r.status == "SUCCESS"
		local denied = {}
		for _, action in if typeof(r.denied_actions) == "table" then r.denied_actions else {} do
			if typeof(action) == "table" then
				table.insert(denied, tostring(action.action))
			end
		end
		local timedOut = r.finished_reason == TIMED_OUT
		local replyText = table.concat(reply)
		local quotaText = if typeof(r.error) == "string" and quotaSeconds(r.error) then r.error
			elseif typeof(r.response) == "string" and quotaSeconds(r.response) then r.response
			elseif quotaSeconds(replyText) then replyText
			else nil
		local quota = quotaSeconds(quotaText)
		local reason: string? = nil
		if quota then
			succeeded = false
			reason = quotaText
		elseif not succeeded then
			reason = if typeof(r.error) == "string" and r.error ~= "" then r.error else tostring(r.status)
		elseif #denied > 0 then
			succeeded = false
			local named = formatRefusedItems(refusedItems)
			if named then
				reason = `it was refused a {table.concat(denied, ", ")} it was not allowed, which ended its turn: {named}`
			else
				reason = `it was refused a {table.concat(denied, ", ")} it was not allowed, which ended its turn`
			end
		end
		local interrupted = not succeeded and #denied == 0 and not timedOut and (quota ~= nil or isInterruption(reason))
		local unstarted = not succeeded and not timedOut and not interrupted and r.num_turns == 0 and not stepped
		table.insert(found, {
			kind = "done",
			ok = succeeded,
			output = if typeof(r.response) == "string" then r.response else table.concat(reply),
			cost = 0,
			turns = if typeof(r.num_turns) == "number" then r.num_turns else 0,
			reason = reason,
			timedOut = if timedOut then true else nil,
			unstarted = if unstarted then true else nil,
			interrupted = if interrupted then true else nil,
			refused = if #denied > 0 then true else nil,
			refusedCommands = if #refusedCommands > 0 then runtime.jsonArray(refusedCommands) else nil,
			refusedPaths = if #refusedPaths > 0 then runtime.jsonArray(refusedPaths) else nil,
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
