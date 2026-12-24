--!strict
-- Scripted ACP agent for tests. Speaks JSON-RPC 2.0 over stdio according to a
-- JSON script file passed as its first argument, and optionally writes a trace
-- of received requests, permission outcomes, and cancellations to its second
-- argument.
--
--   lune run tests/fixtures/acp/agent.luau <script.json> [<trace.json>]

local runtime = require("@runtime")

local scriptPath = runtime.args[1]
local tracePath = runtime.args[2]
if not scriptPath or not runtime.isFile(scriptPath) then
	runtime.exit(2)
end

local script = runtime.jsonDecode(runtime.readFile(scriptPath)) :: { [string]: any }
local sessionId = if typeof(script.sessionId) == "string" and script.sessionId ~= "" then script.sessionId else "acp-test-session"

local trace: { [string]: any } = {
	initialize = nil,
	sessionNew = nil,
	setConfigOption = nil,
	setModel = nil,
	prompt = nil,
	permissions = runtime.jsonArray({}),
	cancelled = false,
	cancelSessionId = nil,
}

local function flushTrace()
	if not tracePath then
		return
	end
	runtime.writeFile(tracePath, runtime.jsonEncode(trace) .. "\n")
end

local function send(msg: { [string]: unknown })
	runtime.print(runtime.jsonEncode(msg))
end

local function readMessage(): { [string]: any }?
	while true do
		local line = runtime.readLine()
		if line == nil then
			return nil
		end
		if string.match(line, "%S") == nil then
			continue
		end
		local ok, decoded = pcall(runtime.jsonDecode, line)
		if ok and typeof(decoded) == "table" then
			return decoded :: { [string]: any }
		end
	end
end

local function runPrompt(promptId: unknown)
	local stopReason = if typeof(script.stopReason) == "string" then script.stopReason else "end_turn"
	local steps = if typeof(script.steps) == "table" then script.steps :: { any } else {}
	for _, step in steps do
		if typeof(step) ~= "table" then
			continue
		end
		local kind = step.kind
		if kind == "update" and typeof(step.update) == "table" then
			send({
				jsonrpc = "2.0",
				method = "session/update",
				params = {
					sessionId = sessionId,
					update = step.update,
				},
			})
		elseif kind == "sleep" and typeof(step.seconds) == "number" then
			runtime.sleep(step.seconds)
		elseif kind == "waitFile" and typeof(step.path) == "string" then
			if typeof(step.signal) == "string" then
				runtime.writeFile(step.signal, "ready\n")
			end
			while not runtime.isFile(step.path) do
				runtime.sleep(0.02)
			end
		elseif kind == "permission" then
			local reqId = step.id or 100
			send({
				jsonrpc = "2.0",
				id = reqId,
				method = "session/request_permission",
				params = {
					sessionId = sessionId,
					toolCall = step.toolCall or {},
					options = runtime.jsonArray(step.options or {}),
				},
			})
			while true do
				local msg = readMessage()
				if msg == nil then
					return
				end
				if msg.id == reqId and msg.method == nil then
					local outcome = if typeof(msg.result) == "table" then (msg.result :: any).outcome else nil
					table.insert(trace.permissions, { id = reqId, outcome = outcome })
					flushTrace()
					break
				elseif msg.method == "session/cancel" then
					trace.cancelled = true
					trace.cancelSessionId = if typeof(msg.params) == "table" then (msg.params :: any).sessionId else nil
					flushTrace()
					stopReason = "cancelled"
					break
				end
			end
		elseif kind == "waitCancel" then
			if typeof(step.signal) == "string" then
				runtime.writeFile(step.signal, "waiting\n")
			end
			while true do
				local msg = readMessage()
				if msg == nil then
					return
				end
				if msg.method == "session/cancel" then
					trace.cancelled = true
					trace.cancelSessionId = if typeof(msg.params) == "table" then (msg.params :: any).sessionId else nil
					flushTrace()
					if step.hangAfterCancel == true then
						while readMessage() ~= nil do
						end
						return
					end
					send({
						jsonrpc = "2.0",
						id = promptId,
						result = { stopReason = "cancelled" },
					})
					return
				end
			end
		end
	end
	send({
		jsonrpc = "2.0",
		id = promptId,
		result = { stopReason = stopReason },
	})
end

while true do
	local msg = readMessage()
	if msg == nil then
		break
	end
	local method = msg.method
	if method == "initialize" then
		trace.initialize = msg.params
		flushTrace()
		send({
			jsonrpc = "2.0",
			id = msg.id,
			result = {
				protocolVersion = 1,
				agentInfo = { name = "scripted-acp", version = "0.1.0" },
				agentCapabilities = {},
			},
		})
	elseif method == "session/new" then
		trace.sessionNew = msg.params
		flushTrace()
		if typeof(script.newDelay) == "number" and script.newDelay > 0 then
			runtime.sleep(script.newDelay)
		end
		local result: { [string]: unknown } = { sessionId = sessionId }
		if typeof(script.configOptions) == "table" then
			result.configOptions = runtime.jsonArray(script.configOptions :: { any })
		end
		if typeof(script.model) == "string" and script.model ~= "" then
			result.models = { currentModelId = script.model }
		end
		send({
			jsonrpc = "2.0",
			id = msg.id,
			result = result,
		})
	elseif method == "session/set_config_option" then
		trace.setConfigOption = msg.params
		flushTrace()
		if script.rejectModel == true then
			send({
				jsonrpc = "2.0",
				id = msg.id,
				error = { code = -32602, message = "unknown model" },
			})
		else
			local params: { [string]: any } = if typeof(msg.params) == "table" then msg.params :: { [string]: any } else {}
			local updated: { any } = {}
			if typeof(script.configOptions) == "table" then
				for _, entry in script.configOptions :: { any } do
					if typeof(entry) == "table" then
						local copy = table.clone(entry)
						if copy.id == params.configId then
							copy.currentValue = params.value
						end
						table.insert(updated, copy)
					end
				end
			end
			send({
				jsonrpc = "2.0",
				id = msg.id,
				result = { configOptions = runtime.jsonArray(updated) },
			})
		end
	elseif method == "session/set_model" then
		trace.setModel = msg.params
		flushTrace()
		if script.rejectModel == true then
			send({
				jsonrpc = "2.0",
				id = msg.id,
				error = { code = -32602, message = "unknown model" },
			})
		else
			local params: { [string]: any } = if typeof(msg.params) == "table" then msg.params :: { [string]: any } else {}
			send({
				jsonrpc = "2.0",
				id = msg.id,
				result = { models = { currentModelId = params.modelId } },
			})
		end
	elseif method == "session/prompt" then
		trace.prompt = msg.params
		flushTrace()
		runPrompt(msg.id)
	elseif method == "session/cancel" then
		trace.cancelled = true
		trace.cancelSessionId = if typeof(msg.params) == "table" then (msg.params :: any).sessionId else nil
		flushTrace()
	elseif msg.id ~= nil then
		send({
			jsonrpc = "2.0",
			id = msg.id,
			error = { code = -32601, message = `unknown method {tostring(method)}` },
		})
	end
end
