--!strict
-- What an Antigravity CLI client printed with `--output-format stream-json`,
-- read as the events every harness reports. Each line is one JSON object
-- whose `event` names it and holds it under the same name:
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
-- The stream reports no spend, as a subscription pays for it, and no MCP
-- servers, so a session's init leaves them out and its record says they were
-- not reported. A subagent's own tool calls never reach the stream: only the
-- call that started it does. Read as Antigravity CLI 1.5 writes it; a later
-- version may change the shape.

local runtime = require("@runtime")
local types = require("./types")

type Event = types.Event

-- The parameters of the client's own tools that name a file or folder.
local PATH_FIELDS = { "Path" }

local antigravity = {}

-- The finish reason of a session that stopped at its own time limit.
antigravity.TIMED_OUT = "print_timeout"

-- A reader of one session's stream, line by line, which keeps the calls it
-- has seen and the reply so far between lines.
function antigravity.reader(): (line: string) -> { Event }
	local called: { [string]: boolean } = {}
	local reply: { string } = {}
	-- Whether the session took any step of its own: a reply, a call or a message.
	local stepped = false
	-- The conversations seen, each keeping its working files in a folder of its own.
	local conversations: { [string]: boolean } = {}
	return function(line: string): { Event }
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
					tools = tools,
					skills = {},
					commands = {},
					plugins = {},
					builtins = {},
					agents = {},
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
					table.insert(found, { kind = "call", id = id, tool = tool, input = input, paths = paths } :: Event)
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
			local reason: string? = nil
			-- An error result with no turn counted and no step seen: the client
			-- refused to begin, as for a model it does not know.
			local unstarted = not succeeded and r.num_turns == 0 and not stepped
			if not succeeded then
				reason = if typeof(r.error) == "string" and r.error ~= "" then r.error else tostring(r.status)
			elseif #denied > 0 then
				-- A request it was not allowed ends the session's turn there.
				succeeded = false
				reason = `it was refused a {table.concat(denied, ", ")} it was not allowed, which ended its turn`
			end
			table.insert(found, {
				kind = "done",
				ok = succeeded,
				output = if typeof(r.response) == "string" then r.response else table.concat(reply),
				cost = 0,
				turns = if typeof(r.num_turns) == "number" then r.num_turns else 0,
				reason = reason,
				timedOut = if r.finished_reason == antigravity.TIMED_OUT then true else nil,
				unstarted = if unstarted then true else nil,
			} :: Event)
		end
		return found
	end
end

return table.freeze(antigravity)
