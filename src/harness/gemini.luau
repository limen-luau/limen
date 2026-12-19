--!strict
-- What a Gemini CLI client printed with `--output-format stream-json`, read
-- as the events every harness reports. Each line is one JSON event:
--
--   init          the session's id and model
--   message       the prompt, then the model's text in pieces (`delta`)
--   tool_use      a tool call: `tool_name`, `tool_id`, `parameters`
--   tool_result   its outcome: `tool_id`, `status`, `output` or `error`
--   error         a warning or an error the client raised
--   result        the end: `status`, and `stats` of tokens and tool calls
--
-- The stream reports no spend, since a subscription pays for it, and no MCP
-- servers, so a session's init leaves them out and its record says they were
-- not reported. Nor does it count turns, so they are counted here: a turn is
-- one reply of the model, which begins with its first text or tool call
-- after the prompt or after the results of its last calls. Read as Gemini
-- CLI 0.36 writes it; a later version may change the shape.

local runtime = require("@runtime")
local types = require("./types")

type Event = types.Event

-- The parameters of Gemini CLI's own tools that name a file or folder.
local PATH_FIELDS = { "file_path", "absolute_path", "dir_path", "path", "directory" }

local gemini = {}

-- A reader of one session's stream, line by line, which keeps the turn count
-- and the model's last reply between lines.
function gemini.reader(): (line: string) -> { Event }
	local turns = 0
	local inReply = false
	local reply: { string } = {}
	local problem: string? = nil
	return function(line: string): { Event }
		local ok, decoded = pcall(runtime.jsonDecode, line)
		if not ok or typeof(decoded) ~= "table" then
			return {}
		end
		local e = decoded :: any
		local found: { Event } = {}
		local function replying()
			if not inReply then
				inReply = true
				turns += 1
				table.clear(reply)
			end
		end
		if e.type == "init" then
			table.insert(found, {
				kind = "init",
				init = {
					tools = {},
					skills = {},
					commands = {},
					plugins = {},
					builtins = {},
					agents = {},
					model = tostring(e.model or ""),
					cwd = "",
				},
			} :: Event)
		elseif e.type == "message" and e.role == "assistant" and typeof(e.content) == "string" then
			replying()
			table.insert(reply, e.content)
			table.insert(found, { kind = "text", text = e.content } :: Event)
		elseif e.type == "tool_use" then
			replying()
			local input = if typeof(e.parameters) == "table" then e.parameters else {}
			local paths = {}
			for _, field in PATH_FIELDS do
				if typeof(input[field]) == "string" then
					table.insert(paths, input[field])
				end
			end
			if e.tool_name == "glob" and typeof(input.pattern) == "string" then
				table.insert(paths, input.pattern)
			end
			table.insert(found, { kind = "call", id = tostring(e.tool_id), tool = tostring(e.tool_name), input = input, paths = paths } :: Event)
		elseif e.type == "tool_result" then
			inReply = false
			local text = if typeof(e.output) == "string" then e.output elseif typeof(e.error) == "table" then tostring(e.error.message) else ""
			table.insert(found, { kind = "result", id = tostring(e.tool_id), text = text, isError = e.status == "error" } :: Event)
		elseif e.type == "error" and e.severity == "error" then
			problem = tostring(e.message)
		elseif e.type == "result" then
			local succeeded = e.status == "success" and problem == nil
			table.insert(found, {
				kind = "done",
				ok = succeeded,
				output = table.concat(reply),
				cost = 0,
				turns = turns,
				reason = if succeeded then nil else (problem or tostring(e.status)),
				-- Turns are counted here, from its replies and calls, so an error
				-- with none counted is one before its first reply.
				unstarted = if not succeeded and turns == 0 then true else nil,
			} :: Event)
		end
		return found
	end
end

return table.freeze(gemini)
