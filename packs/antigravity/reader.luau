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
		table.insert(found, {
			kind = "init",
			init = {
				tools = runtime.jsonArray(tools),
				skills = runtime.jsonArray({}),
				commands = runtime.jsonArray({}),
				plugins = runtime.jsonArray({}),
				builtins = runtime.jsonArray({}),
				agents = runtime.jsonArray({}),
				model = tostring(e.init.model or ""),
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
		local reason: string? = nil
		if not succeeded then
			reason = if typeof(r.error) == "string" and r.error ~= "" then r.error else tostring(r.status)
		elseif #denied > 0 then
			succeeded = false
			reason = `it was refused a {table.concat(denied, ", ")} it was not allowed, which ended its turn`
		end
		local interrupted = not succeeded and #denied == 0 and not timedOut and isInterruption(reason)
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
