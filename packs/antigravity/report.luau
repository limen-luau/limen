--!strict
-- Post-session report plug for Antigravity CLI.
-- Reads the session's reader events on stdin as JSON lines and the user's home
-- folder as its first argument, looks up the conversation log at
-- <home>/.gemini/antigravity-cli/brain/<conversation id>/.system_generated/logs/transcript.jsonl,
-- and prints `{ "models": ["<name>", ...] }` (distinct, in order of first use)
-- or `{}` when the conversation id or log is absent or names no models.
-- Exits 0 with output, 2 on bad input.

local runtime = require("@runtime")

local function badInput(message: string): never
	runtime.eprint(message)
	return runtime.exit(2)
end

local homeArg = runtime.args[1]
if typeof(homeArg) ~= "string" or homeArg == "" then
	badInput("usage: lune run report.luau <home>")
end
local home = string.gsub(string.gsub(homeArg, "\\", "/"), "/+$", "")
if home == "" then
	badInput("home directory must not be empty")
end

local conversationId: string? = nil
local lineNo = 0
while true do
	local line = runtime.readLine()
	if line == nil then
		break
	end
	lineNo += 1
	if string.match(line, "%S") == nil then
		continue
	end
	local ok, decoded = pcall(runtime.jsonDecode, line)
	if not ok or typeof(decoded) ~= "table" then
		badInput(`stdin line {lineNo}: expected a JSON object`)
	end
	local event = decoded :: { [any]: unknown }
	if next(event) ~= nil and event[1] ~= nil then
		badInput(`stdin line {lineNo}: expected a JSON object, got an array`)
	end
	if conversationId == nil and event.kind == "init" and typeof(event.init) == "table" then
		local init = event.init :: { [string]: unknown }
		if typeof(init.session) == "string" and init.session ~= "" then
			conversationId = init.session
		end
	end
end

if conversationId == nil or not string.match(conversationId, "^[%w%-]+$") then
	runtime.print("{}")
	runtime.exit(0)
end

local logPath = `{home}/.gemini/antigravity-cli/brain/{conversationId}/.system_generated/logs/transcript.jsonl`
if not runtime.isFile(logPath) then
	runtime.print("{}")
	runtime.exit(0)
end

local okRead, content = pcall(runtime.readFile, logPath)
if not okRead or typeof(content) ~= "string" then
	runtime.print("{}")
	runtime.exit(0)
end

local models: { string } = {}
local seen: { [string]: boolean } = {}
for line in string.gmatch(content, "[^\r\n]+") do
	if string.match(line, "%S") ~= nil then
		local okLine, entry = pcall(runtime.jsonDecode, line)
		if okLine and typeof(entry) == "table" then
			local model = (entry :: any).model
			if typeof(model) == "string" and model ~= "" and not seen[model] then
				seen[model] = true
				table.insert(models, model)
			end
		end
	end
end

if #models == 0 then
	runtime.print("{}")
else
	runtime.print(runtime.jsonEncode({ models = runtime.jsonArray(models) }))
end
runtime.exit(0)
