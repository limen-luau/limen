--!strict
-- Reader process for Gemini CLI `--output-format stream-json` output.
-- Reads one line at a time from stdin and writes one line to stdout: a JSON
-- array of the events that line produced, possibly empty. Keeps the turn count
-- and the model's last reply between lines.
--
--   init          the session's id and model
--   message       the prompt, then the model's text in pieces (`delta`)
--   tool_use      a tool call: `tool_name`, `tool_id`, `parameters`
--   tool_result   its outcome: `tool_id`, `status`, `output` or `error`
--   error         a warning or an error the client raised
--   result        the end: `status`, and `stats` of tokens and tool calls
--
-- Read as Gemini CLI 0.36 writes it; a later version may change the shape.

local runtime = require("@runtime")
local types = require("@harness/types")

type Event = types.Event

local PATH_FIELDS = { "file_path", "absolute_path", "dir_path", "path", "directory" }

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

local turns = 0
local inReply = false
local reply: { string } = {}
local problem: string? = nil

local function replying()
	if not inReply then
		inReply = true
		turns += 1
		table.clear(reply)
	end
end

local function read(line: string): { Event }
	local ok, decoded = pcall(runtime.jsonDecode, line)
	if not ok or typeof(decoded) ~= "table" then
		return {}
	end
	local e = decoded :: any
	local found: { Event } = {}
	if e.type == "init" then
		table.insert(found, {
			kind = "init",
			init = {
				tools = runtime.jsonArray({}),
				skills = runtime.jsonArray({}),
				commands = runtime.jsonArray({}),
				plugins = runtime.jsonArray({}),
				builtins = runtime.jsonArray({}),
				agents = runtime.jsonArray({}),
				model = if typeof(e.model) == "string" and e.model ~= "" then e.model else nil,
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
		table.insert(found, { kind = "call", id = tostring(e.tool_id), tool = tostring(e.tool_name), input = input, paths = runtime.jsonArray(paths) } :: Event)
	elseif e.type == "tool_result" then
		inReply = false
		local text = if typeof(e.output) == "string" then e.output elseif typeof(e.error) == "table" then tostring(e.error.message) else ""
		table.insert(found, { kind = "result", id = tostring(e.tool_id), text = text, isError = e.status == "error" } :: Event)
	elseif e.type == "error" and e.severity == "error" then
		problem = tostring(e.message)
	elseif e.type == "result" then
		local resultError: string? = if typeof(e.error) == "table" and typeof(e.error.message) == "string" and e.error.message ~= ""
			then e.error.message
			elseif typeof(e.error) == "string" and e.error ~= "" then e.error
			else nil
		local message = problem or resultError
		local succeeded = e.status == "success" and message == nil
		local reason = if succeeded then nil else (message or tostring(e.status))
		local interrupted = not succeeded and isInterruption(reason)
		local unstarted = not succeeded and not interrupted and turns == 0
		table.insert(found, {
			kind = "done",
			ok = succeeded,
			output = table.concat(reply),
			cost = 0,
			turns = turns,
			reason = reason,
			unstarted = if unstarted then true else nil,
			interrupted = if interrupted then true else nil,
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
