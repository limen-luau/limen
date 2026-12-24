--!strict
-- Agent Client Protocol (ACP) client driver over JSON-RPC 2.0 on stdio.
-- Starts the client process, sends `initialize`, opens a session in the
-- workspace with no MCP servers via `session/new`, sends the prompt via
-- `session/prompt`, writes live session events as `session/update` arrives,
-- answers `session/request_permission` requests from the node's allowed
-- commands and workspace boundary, and sends `session/cancel` at the turn
-- wall-time limit before stopping the process.

local runtime = require("@runtime")
local types = require("./types")

export type AcpOptions = {
	program: string,
	args: { string },
	workspace: string,
	env: { [string]: string }?,
	prompt: string,
	transcriptPath: string,
	eventsPath: string,
	timestamp: (() -> string)?,
	limit: number,
	startupTimeout: number?,
	cancelGrace: number?,
	doneGrace: number?,
	doneCheck: (() -> boolean)?,
	model: string?,
	bare: boolean?,
	matchCommand: ((command: string) -> boolean)?,
}

export type AcpResult = {
	ok: boolean,
	output: string,
	cost: number,
	turns: number,
	seconds: number,
	init: types.Init?,
	events: { types.Event },
	reason: string?,
	timedOut: boolean?,
	exhausted: boolean?,
	unstarted: boolean?,
	interrupted: boolean?,
	refused: boolean?,
	refusedCommands: { string }?,
	refusedPaths: { string }?,
}

local acp = {}

acp.PROTOCOL_VERSION = 1
acp.DEFAULT_STARTUP_TIMEOUT = 180
acp.DEFAULT_CANCEL_GRACE = 2
acp.DEFAULT_EXIT_GRACE = 1
acp.DEFAULT_DONE_GRACE = 5

-- Polls `isDone` while a client runs; once true, calls `onExpire` after
-- `grace` seconds unless the session has ended or the returned cancel runs.
function acp.watchDone(isDone: () -> boolean, grace: number, isEnded: () -> boolean, onExpire: () -> ()): () -> ()
	local cancelled = false
	local cancelTimer: (() -> ())? = nil
	local function stop()
		cancelled = true
		if cancelTimer then
			cancelTimer()
			cancelTimer = nil
		end
	end
	local function poll()
		cancelTimer = nil
		if cancelled or isEnded() then
			cancelled = true
			return
		end
		local ok, done = pcall(isDone)
		if ok and done then
			cancelTimer = runtime.after(grace, function()
				cancelTimer = nil
				if not cancelled and not isEnded() then
					onExpire()
				end
			end)
			return
		end
		cancelTimer = runtime.after(0.05, poll)
	end
	cancelTimer = runtime.after(0.05, poll)
	return stop
end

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

local COMMAND_FIELDS = { "command", "CommandLine", "commandLine", "cmd" }
local PATH_FIELDS = {
	"path",
	"Path",
	"file_path",
	"filePath",
	"TargetFile",
	"AbsolutePath",
	"DirectoryPath",
	"SearchDirectory",
	"destination",
	"source",
	"from",
	"to",
	"old_path",
	"new_path",
}
local PATH_ARRAY_FIELDS = { "paths", "Paths", "files" }
local EDIT_KINDS: { [string]: boolean } = { edit = true, delete = true, move = true }

local function nonEmpty(value: unknown): string?
	return if typeof(value) == "string" and value ~= "" then value else nil
end

local function extractModelConfig(optionsList: unknown): (string?, string?)
	if typeof(optionsList) ~= "table" then
		return nil, nil
	end
	local byId: { id: string, value: string? }? = nil
	for _, item in optionsList :: { any } do
		if typeof(item) == "table" then
			local optId = nonEmpty(item.id)
			if optId then
				local val = nonEmpty(item.currentValue)
				if item.category == "model" then
					return optId, val
				elseif optId == "model" and not byId then
					byId = { id = optId, value = val }
				end
			end
		end
	end
	if byId then
		return byId.id, byId.value
	end
	return nil, nil
end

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

local function slashes(path: string): string
	return (string.gsub(path, "\\", "/"))
end

-- Resolves `path` against `dir` and reports whether it stays inside `dir`.
local function isInsideWorkspace(path: string, dir: string): boolean
	if path == "" then
		return false
	end
	local p = slashes(path)
	if p == "~" or string.sub(p, 1, 2) == "~/" or string.sub(p, 1, 1) == "~" then
		return false
	end
	p = string.gsub(p, "^/(%a)/", "%1:/") :: string
	local base = slashes(dir)
	base = string.gsub(base, "^/(%a)/", "%1:/") :: string
	if not (string.match(p, "^%a:") or string.match(p, "^/")) then
		p = `{base}/{p}`
	end
	local function canonical(raw: string): string
		local prefix = string.match(raw, "^(%a:)") or ""
		local parts: { string } = {}
		for part in string.gmatch(string.sub(raw, #prefix + 1), "[^/]+") do
			if part == ".." then
				table.remove(parts)
			elseif part ~= "." then
				table.insert(parts, part)
			end
		end
		return string.lower(prefix .. "/" .. table.concat(parts, "/"))
	end
	local full, root = canonical(p), canonical(base)
	return full == root or string.sub(full, 1, #root + 1) == root .. "/"
end

local function isArrayTable(tbl: { [any]: unknown }): boolean
	if next(tbl) == nil then
		return false
	end
	for key in tbl do
		if typeof(key) ~= "number" then
			return false
		end
	end
	return true
end

local function normalizeInput(rawInput: unknown): { [string]: unknown }
	if typeof(rawInput) == "table" then
		local tbl = rawInput :: { [any]: unknown }
		if isArrayTable(tbl) then
			return { args = rawInput }
		end
		local copy: { [string]: unknown } = {}
		for key, value in tbl do
			if typeof(key) == "string" then
				copy[key] = value
			end
		end
		if copy.command == nil then
			for _, field in COMMAND_FIELDS do
				if typeof(copy[field]) == "string" then
					copy.command = copy[field]
					break
				end
			end
		end
		return copy
	elseif rawInput ~= nil then
		return { value = rawInput }
	end
	return {}
end

local function extractCommand(input: { [string]: unknown }, rawInput: unknown): string?
	for _, field in COMMAND_FIELDS do
		local value = input[field]
		if typeof(value) == "string" then
			return value
		end
	end
	if typeof(rawInput) == "string" then
		return rawInput
	end
	return nil
end

local function extractPaths(locations: unknown, input: { [string]: unknown }): { string }
	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	local function add(value: unknown)
		if typeof(value) == "string" and value ~= "" and not seen[value] then
			seen[value] = true
			table.insert(out, value)
		end
	end
	if typeof(locations) == "table" then
		for _, item in locations :: { any } do
			if typeof(item) == "table" then
				add(item.path)
			elseif typeof(item) == "string" then
				add(item)
			end
		end
	end
	for _, field in PATH_FIELDS do
		add(input[field])
	end
	for _, field in PATH_ARRAY_FIELDS do
		local list = input[field]
		if typeof(list) == "table" then
			for _, item in list :: { any } do
				add(item)
			end
		end
	end
	return out
end

local function extractContentText(content: unknown): string?
	if typeof(content) == "string" then
		return content
	end
	if typeof(content) == "table" then
		local tbl = content :: { [string]: unknown }
		if typeof(tbl.text) == "string" then
			return tbl.text
		end
		if typeof(tbl.content) == "table" and typeof((tbl.content :: any).text) == "string" then
			return (tbl.content :: any).text
		end
	end
	return nil
end

local function extractToolResultText(update: { [string]: any }): string
	if typeof(update.content) == "table" then
		local parts: { string } = {}
		for _, item in update.content :: { any } do
			if typeof(item) == "table" then
				local text = extractContentText(item)
				if text then
					table.insert(parts, text)
				elseif item.type == "diff" and typeof(item.path) == "string" then
					table.insert(parts, `diff: {item.path}`)
				elseif item.type == "terminal" and typeof(item.terminalId) == "string" then
					table.insert(parts, `terminal: {item.terminalId}`)
				end
			elseif typeof(item) == "string" then
				table.insert(parts, item)
			end
		end
		if #parts > 0 then
			return table.concat(parts, "\n")
		end
	end
	local raw = update.rawOutput
	if typeof(raw) == "string" then
		return raw
	elseif typeof(raw) == "table" then
		local tbl = raw :: { [string]: any }
		if typeof(tbl.output) == "string" then
			return tbl.output
		elseif typeof(tbl.text) == "string" then
			return tbl.text
		elseif typeof(tbl.content) == "string" then
			return tbl.content
		elseif typeof(tbl.error) == "string" then
			return tbl.error
		elseif typeof(tbl.error) == "table" and typeof(tbl.error.message) == "string" then
			return tbl.error.message
		end
		return runtime.jsonEncode(raw)
	elseif raw ~= nil then
		return tostring(raw)
	end
	return ""
end

local function formatRpcError(err: unknown): string
	if typeof(err) == "table" then
		local tbl = err :: { [string]: any }
		if typeof(tbl.message) == "string" and tbl.message ~= "" then
			return tbl.message
		end
		return runtime.jsonEncode(err)
	end
	return tostring(err)
end

local function sessionEventRecord(event: types.Event, at: string, seq: number): { [string]: any }
	local raw = event :: any
	local record: { [string]: any } = table.clone(raw)
	record.at = at
	record.seq = seq
	if raw.kind == "init" and typeof(raw.init) == "table" then
		local initCopy = table.clone(raw.init)
		for _, field in { "tools", "skills", "commands", "plugins", "builtins", "agents" } do
			if typeof(initCopy[field]) == "table" then
				initCopy[field] = runtime.jsonArray(initCopy[field])
			end
		end
		if typeof(initCopy.mcpServers) == "table" then
			initCopy.mcpServers = runtime.jsonArray(initCopy.mcpServers)
		end
		record.init = initCopy
	elseif raw.kind == "call" and typeof(raw.paths) == "table" then
		record.paths = runtime.jsonArray(raw.paths)
	elseif raw.kind == "plan" and typeof(raw.entries) == "table" then
		record.entries = runtime.jsonArray(raw.entries)
	elseif raw.kind == "permission" and typeof(raw.paths) == "table" then
		record.paths = runtime.jsonArray(raw.paths)
	elseif raw.kind == "done" then
		if typeof(raw.refusedCommands) == "table" then
			record.refusedCommands = runtime.jsonArray(raw.refusedCommands)
		end
		if typeof(raw.refusedPaths) == "table" then
			record.refusedPaths = runtime.jsonArray(raw.refusedPaths)
		end
	end
	return record
end

local function writeAtomic(path: string, body: string)
	local tmp = `{path}.tmp`
	local wroteOk = pcall(runtime.writeFile, tmp, body)
	if wroteOk then
		local renamedOk = pcall(runtime.rename, tmp, path)
		if renamedOk then
			return
		end
		pcall(runtime.removeFile, tmp)
	end
	runtime.writeFile(path, body)
end

local function findOption(optionsList: unknown, preferredKinds: { string }, fallbackFirst: boolean): string?
	if typeof(optionsList) ~= "table" then
		return nil
	end
	for _, wantKind in preferredKinds do
		for _, item in optionsList :: { any } do
			if typeof(item) == "table" and item.kind == wantKind then
				local optId = nonEmpty(item.optionId)
				if optId then
					return optId
				end
			end
		end
	end
	if fallbackFirst then
		for _, item in optionsList :: { any } do
			if typeof(item) == "table" then
				local optId = nonEmpty(item.optionId)
				if optId then
					return optId
				end
			end
		end
	end
	return nil
end

type ToolState = {
	id: string,
	tool: string,
	title: string?,
	toolKind: string?,
	input: { [string]: unknown },
	rawInput: unknown,
	locations: unknown,
	paths: { string },
	emittedCall: boolean,
	emittedResult: boolean,
	callEvent: any?,
}

-- Runs one ACP session over stdio and returns its normalized outcome and events.
function acp.run(options: AcpOptions): AcpResult
	local now = options.timestamp or function(): string
		return os.date("!%Y-%m-%dT%H:%M:%SZ") :: string
	end
	local startupTimeout = options.startupTimeout or acp.DEFAULT_STARTUP_TIMEOUT
	local cancelGrace = options.cancelGrace or acp.DEFAULT_CANCEL_GRACE
	local doneGrace = options.doneGrace or acp.DEFAULT_DONE_GRACE
	local began = os.clock()

	local child = runtime.spawn(options.program, options.args, {
		cwd = options.workspace,
		env = options.env,
	})

	local ended = false
	local wroteLine = false
	local timedOut = false
	local startupTimedOut = false
	local stoppedAfterDone = false
	local modelSetFailed = false
	local nextReqId = 0
	local cancelStartup: (() -> ())? = nil
	local cancelTurn: (() -> ())? = nil
	local cancelGraceTimer: (() -> ())? = nil
	local cancelDoneWatch: (() -> ())? = nil

	local function allocId(): number
		nextReqId += 1
		return nextReqId
	end

	local events: { types.Event } = {}
	local eventLines: { string } = {}
	local eventSeq = 0
	local openCoalesce: { kind: "text" | "thought", event: any, record: { [string]: any }, lineIndex: number }? = nil
	local outputParts: { string } = {}
	local init: types.Init? = nil
	local sessionId: string? = nil
	local lastCostUsd: number? = nil
	local sawUpdate = false
	local promptResponded = false
	local promptOk = false
	local exhausted = false
	local refused = false
	local failureReason: string? = nil
	local toolCalls: { [string]: ToolState } = {}
	local syntheticToolSeq = 0

	local function flushEvents()
		writeAtomic(options.eventsPath, table.concat(eventLines))
	end

	local function emitEvent(event: types.Event)
		openCoalesce = nil
		eventSeq += 1
		table.insert(events, event)
		local record = sessionEventRecord(event, now(), eventSeq)
		table.insert(eventLines, runtime.jsonEncode(record) .. "\n")
		flushEvents()
	end

	local function emitChunk(kind: "text" | "thought", text: string)
		if openCoalesce ~= nil and openCoalesce.kind == kind then
			openCoalesce.event.text ..= text
			openCoalesce.record.text = openCoalesce.event.text
			eventLines[openCoalesce.lineIndex] = runtime.jsonEncode(openCoalesce.record) .. "\n"
			flushEvents()
			return
		end
		local event: any = { kind = kind, text = text }
		eventSeq += 1
		table.insert(events, event)
		local record = sessionEventRecord(event, now(), eventSeq)
		table.insert(eventLines, runtime.jsonEncode(record) .. "\n")
		openCoalesce = {
			kind = kind,
			event = event,
			record = record,
			lineIndex = #eventLines,
		}
		flushEvents()
	end

	local function send(payload: { [string]: unknown })
		child:write(runtime.jsonEncode(payload) .. "\n")
	end

	local function upsertTool(raw: { [string]: any }): ToolState
		local maybeId = nonEmpty(raw.toolCallId)
		local id: string
		if maybeId then
			id = maybeId
		else
			syntheticToolSeq += 1
			id = `acp-call-{syntheticToolSeq}`
		end
		local existing = toolCalls[id]
		if not existing then
			local input = normalizeInput(raw.rawInput)
			local toolName = nonEmpty(raw.name) or nonEmpty(raw.title) or nonEmpty(raw.kind) or "tool"
			local state: ToolState = {
				id = id,
				tool = toolName,
				title = nonEmpty(raw.title),
				toolKind = nonEmpty(raw.kind),
				input = input,
				rawInput = raw.rawInput,
				locations = raw.locations,
				paths = extractPaths(raw.locations, input),
				emittedCall = false,
				emittedResult = false,
				callEvent = nil,
			}
			toolCalls[id] = state
			return state
		end
		local updatedName = nonEmpty(raw.name) or nonEmpty(raw.title)
		if updatedName then
			existing.tool = updatedName
		end
		if nonEmpty(raw.title) then
			existing.title = nonEmpty(raw.title)
		end
		if nonEmpty(raw.kind) then
			existing.toolKind = nonEmpty(raw.kind)
		end
		if raw.rawInput ~= nil then
			existing.rawInput = raw.rawInput
			existing.input = normalizeInput(raw.rawInput)
		end
		if raw.locations ~= nil then
			existing.locations = raw.locations
		end
		if raw.locations ~= nil or raw.rawInput ~= nil then
			existing.paths = extractPaths(existing.locations, existing.input)
		end
		if existing.callEvent then
			existing.callEvent.input = existing.input
			existing.callEvent.paths = existing.paths
		end
		return existing
	end

	local function handleUpdate(update: { [string]: any })
		local kind = update.sessionUpdate
		if typeof(kind) ~= "string" then
			return
		end
		sawUpdate = true
		if kind == "agent_message_chunk" then
			local text = extractContentText(update.content)
			if text ~= nil then
				table.insert(outputParts, text)
				emitChunk("text", text)
			end
		elseif kind == "agent_thought_chunk" then
			local text = extractContentText(update.content)
			if text ~= nil then
				emitChunk("thought", text)
			end
		elseif kind == "plan" then
			local entries: { types.PlanEntry } = {}
			if typeof(update.entries) == "table" then
				for _, item in update.entries :: { any } do
					if typeof(item) == "table" then
						table.insert(entries, {
							content = if typeof(item.content) == "string" then item.content else tostring(item.content or ""),
							status = nonEmpty(item.status) or "pending",
							priority = nonEmpty(item.priority),
						})
					end
				end
			end
			emitEvent({ kind = "plan", entries = entries })
		elseif kind == "tool_call" or kind == "tool_call_update" then
			local state = upsertTool(update)
			if not state.emittedCall then
				state.emittedCall = true
				local callEvent: types.Event = {
					kind = "call",
					id = state.id,
					tool = state.tool,
					input = state.input,
					paths = state.paths,
				}
				state.callEvent = callEvent
				emitEvent(callEvent)
			end
			if (update.status == "completed" or update.status == "failed") and not state.emittedResult then
				state.emittedResult = true
				emitEvent({
					kind = "result",
					id = state.id,
					text = extractToolResultText(update),
					isError = update.status == "failed",
				})
			end
		elseif kind == "usage_update" then
			local used = if typeof(update.used) == "number" and update.used >= 0 then math.floor(update.used) else nil
			local size = if typeof(update.size) == "number" and update.size >= 0 then math.floor(update.size) else nil
			if used ~= nil and size ~= nil then
				local cost: types.UsageCost? = nil
				if typeof(update.cost) == "table" then
					local amount = (update.cost :: any).amount
					local currency = nonEmpty((update.cost :: any).currency)
					if typeof(amount) == "number" and amount >= 0 and currency then
						cost = { amount = amount, currency = currency }
						if string.upper(currency) == "USD" then
							lastCostUsd = amount
						end
					end
				end
				emitEvent({
					kind = "usage",
					used = used,
					size = size,
					cost = cost,
				})
			end
		end
	end

	local function handlePermission(reqId: unknown, params: { [string]: any })
		local rawTool = if typeof(params.toolCall) == "table" then params.toolCall :: { [string]: any } else {}
		local state = if nonEmpty(rawTool.toolCallId) then upsertTool(rawTool) else nil
		local id = if state then state.id else nonEmpty(rawTool.toolCallId)
		local toolName = if state then state.tool else (nonEmpty(rawTool.name) or nonEmpty(rawTool.title) or nonEmpty(rawTool.kind))
		local toolKind = if state then state.toolKind else nonEmpty(rawTool.kind)
		local input = if state then state.input else normalizeInput(rawTool.rawInput)
		local rawInput = if state then state.rawInput else rawTool.rawInput
		local paths = if state then state.paths else extractPaths(rawTool.locations, input)
		local command = extractCommand(input, rawInput)

		local decision: types.PermissionDecision = "reject"
		local reason = "tool call not allowed"
		if timedOut then
			decision = "reject"
			reason = "session cancelled"
		elseif options.bare == true then
			decision = "allow"
			reason = "hardening off"
		elseif toolKind == "execute" or command ~= nil then
			if command == nil or command == "" then
				decision = "reject"
				reason = "command missing"
			elseif options.matchCommand ~= nil and options.matchCommand(command) then
				decision = "allow"
				reason = "matches allowed command"
			else
				decision = "reject"
				reason = "command not on allowed list"
			end
		elseif toolKind ~= nil and EDIT_KINDS[toolKind] then
			if #paths == 0 then
				decision = "reject"
				reason = "edit names no path"
			else
				local allInside = true
				for _, path in paths do
					if not isInsideWorkspace(path, options.workspace) then
						allInside = false
						break
					end
				end
				if allInside then
					decision = "allow"
					reason = "edit inside workspace"
				else
					decision = "reject"
					reason = "edit outside workspace"
				end
			end
		end

		local optionId: string? = nil
		local outcome: { [string]: unknown }
		if timedOut then
			outcome = { outcome = "cancelled" }
		elseif decision == "allow" then
			if options.bare == true then
				optionId = findOption(params.options, { "allow_once", "allow_always" }, true)
			else
				optionId = findOption(params.options, { "allow_once" }, false)
			end
			if optionId then
				outcome = { outcome = "selected", optionId = optionId }
			else
				decision = "reject"
				reason = "no allow-once option offered"
				local rejectId = findOption(params.options, { "reject_once", "reject_always" }, false)
				if rejectId then
					optionId = rejectId
					outcome = { outcome = "selected", optionId = rejectId }
				else
					outcome = { outcome = "cancelled" }
				end
			end
		else
			optionId = findOption(params.options, { "reject_once", "reject_always" }, false)
			if optionId then
				outcome = { outcome = "selected", optionId = optionId }
			else
				outcome = { outcome = "cancelled" }
			end
		end

		pcall(send, {
			jsonrpc = "2.0",
			id = reqId,
			result = { outcome = outcome },
		})

		emitEvent({
			kind = "permission",
			id = id,
			tool = toolName,
			toolKind = toolKind,
			command = command,
			paths = paths,
			decision = decision,
			optionId = optionId,
			reason = reason,
		})
	end

	local function handleIncomingMessage(msg: { [string]: any })
		local method = msg.method
		if typeof(method) ~= "string" then
			return
		end
		if method == "session/update" and typeof(msg.params) == "table" and typeof((msg.params :: any).update) == "table" then
			handleUpdate((msg.params :: any).update :: { [string]: any })
		elseif method == "session/request_permission" and msg.id ~= nil then
			local permParams: { [string]: any } = if typeof(msg.params) == "table" then msg.params :: { [string]: any } else {}
			handlePermission(msg.id, permParams)
		elseif msg.id ~= nil then
			pcall(send, {
				jsonrpc = "2.0",
				id = msg.id,
				error = { code = -32601, message = `unsupported client method: {method}` },
			})
		end
	end

	local function readNextJson(): ({ [string]: any }?, boolean)
		while true do
			local line = child:readLine()
			if line == nil then
				return nil, true
			end
			wroteLine = true
			runtime.appendFile(options.transcriptPath, line .. "\n")
			if string.match(line, "%S") == nil then
				continue
			end
			local okDec, decoded = pcall(runtime.jsonDecode, line)
			if okDec and typeof(decoded) == "table" then
				return decoded :: { [string]: any }, false
			end
		end
	end

	local function waitResponse(expectedId: number): ({ [string]: any }?, string?)
		while true do
			local msg, eof = readNextJson()
			if eof or msg == nil then
				return nil, "eof"
			end
			if msg.id == expectedId and msg.method == nil then
				return msg, nil
			end
			handleIncomingMessage(msg)
		end
	end

	local loopOk, loopErr = pcall(function()
		-- Startup timer covers initialize and session/new without consuming turn wall time.
		cancelStartup = runtime.after(startupTimeout, function()
			if not ended then
				startupTimedOut = true
				pcall(child.kill, child)
			end
		end)

		local initId = allocId()
		send({
			jsonrpc = "2.0",
			id = initId,
			method = "initialize",
			params = {
				protocolVersion = acp.PROTOCOL_VERSION,
				clientInfo = { name = "limen", version = "0.1.0" },
				clientCapabilities = {},
			},
		})
		local initResp, initReadErr = waitResponse(initId)
		if initReadErr or not initResp then
			failureReason = if startupTimedOut then `timed out during startup after {startupTimeout} seconds` else "exited before answering initialize"
			return
		end
		if initResp.error ~= nil then
			failureReason = `initialize failed: {formatRpcError(initResp.error)}`
			return
		end

		local newId = allocId()
		send({
			jsonrpc = "2.0",
			id = newId,
			method = "session/new",
			params = {
				cwd = options.workspace,
				mcpServers = runtime.jsonArray({}),
			},
		})
		local newResp, newReadErr = waitResponse(newId)
		if newReadErr or not newResp then
			failureReason = if startupTimedOut then `timed out during startup after {startupTimeout} seconds` else "exited before answering session/new"
			return
		end
		if newResp.error ~= nil then
			failureReason = `session/new failed: {formatRpcError(newResp.error)}`
			return
		end
		local newResult: { [string]: any } = if typeof(newResp.result) == "table" then newResp.result :: { [string]: any } else {}
		local sid = nonEmpty(newResult.sessionId)
		if not sid then
			failureReason = "session/new returned no sessionId"
			return
		end
		sessionId = sid

		if cancelStartup then
			cancelStartup()
			cancelStartup = nil
		end

		local modelConfigId, configModelValue = extractModelConfig(newResult.configOptions)
		local reportedModel: string? = configModelValue
		if reportedModel == nil then
			if typeof(newResult.models) == "table" then
				reportedModel = nonEmpty((newResult.models :: any).currentModelId)
			elseif typeof(newResult.model) == "string" then
				reportedModel = nonEmpty(newResult.model)
			end
		end

		local requestedModel = nonEmpty(options.model)
		if requestedModel then
			if modelConfigId then
				local setId = allocId()
				send({
					jsonrpc = "2.0",
					id = setId,
					method = "session/set_config_option",
					params = {
						sessionId = sid,
						configId = modelConfigId,
						value = requestedModel,
					},
				})
				local setResp, setReadErr = waitResponse(setId)
				if setReadErr or not setResp then
					failureReason = if startupTimedOut
						then `timed out during startup after {startupTimeout} seconds`
						else "exited before answering session/set_config_option"
					return
				end
				if setResp.error ~= nil then
					modelSetFailed = true
					failureReason = `session/set_config_option failed: {formatRpcError(setResp.error)}`
					return
				end
				local setResult: { [string]: any } = if typeof(setResp.result) == "table" then setResp.result :: { [string]: any } else {}
				local _, updatedModel = extractModelConfig(setResult.configOptions)
				reportedModel = updatedModel or requestedModel
			elseif typeof(newResult.models) == "table" then
				local setId = allocId()
				send({
					jsonrpc = "2.0",
					id = setId,
					method = "session/set_model",
					params = {
						sessionId = sid,
						modelId = requestedModel,
					},
				})
				local setResp, setReadErr = waitResponse(setId)
				if setReadErr or not setResp then
					failureReason = if startupTimedOut
						then `timed out during startup after {startupTimeout} seconds`
						else "exited before answering session/set_model"
					return
				end
				if setResp.error ~= nil then
					modelSetFailed = true
					failureReason = `session/set_model failed: {formatRpcError(setResp.error)}`
					return
				end
				local setResult: { [string]: any } = if typeof(setResp.result) == "table" then setResp.result :: { [string]: any } else {}
				if typeof(setResult.models) == "table" then
					reportedModel = nonEmpty((setResult.models :: any).currentModelId) or requestedModel
				else
					reportedModel = requestedModel
				end
			end
		end

		init = {
			tools = {},
			mcpServers = {},
			skills = {},
			commands = {},
			plugins = {},
			builtins = {},
			agents = {},
			model = reportedModel,
			session = sid,
			cwd = options.workspace,
		}
		emitEvent({ kind = "init", init = init :: types.Init })

		if options.doneCheck then
			cancelDoneWatch = acp.watchDone(options.doneCheck, doneGrace, function(): boolean
				return ended
			end, function()
				stoppedAfterDone = true
				pcall(child.kill, child)
			end)
		end

		-- Turn wall-time timer starts once the session is open.
		cancelTurn = runtime.after(options.limit, function()
			if not ended then
				timedOut = true
				pcall(send, {
					jsonrpc = "2.0",
					method = "session/cancel",
					params = { sessionId = sid },
				})
				cancelGraceTimer = runtime.after(cancelGrace, function()
					if not ended then
						pcall(child.kill, child)
					end
				end)
			end
		end)

		local promptId = allocId()
		send({
			jsonrpc = "2.0",
			id = promptId,
			method = "session/prompt",
			params = {
				sessionId = sid,
				prompt = {
					{ type = "text", text = options.prompt },
				},
			},
		})
		local promptResp, promptReadErr = waitResponse(promptId)
		if promptReadErr or not promptResp then
			return
		end
		promptResponded = true
		if promptResp.error ~= nil then
			promptOk = false
			failureReason = formatRpcError(promptResp.error)
			return
		end
		local result: { [string]: any } = if typeof(promptResp.result) == "table" then promptResp.result :: { [string]: any } else {}
		local stopReason = nonEmpty(result.stopReason)
		if stopReason == nil or stopReason == "end_turn" then
			promptOk = true
		elseif stopReason == "cancelled" then
			promptOk = false
			failureReason = if timedOut then `timed out after {options.limit} seconds` else "cancelled"
		elseif stopReason == "max_tokens" or stopReason == "max_turn_requests" then
			promptOk = false
			exhausted = true
			failureReason = stopReason
		elseif stopReason == "refusal" then
			promptOk = false
			refused = true
			failureReason = "refused"
		else
			promptOk = false
			failureReason = stopReason
		end
	end)

	ended = true
	if cancelStartup then
		cancelStartup()
		cancelStartup = nil
	end
	if cancelTurn then
		cancelTurn()
		cancelTurn = nil
	end
	if cancelGraceTimer then
		cancelGraceTimer()
		cancelGraceTimer = nil
	end
	if cancelDoneWatch then
		cancelDoneWatch()
		cancelDoneWatch = nil
	end
	if not loopOk then
		pcall(child.kill, child)
		pcall(child.wait, child)
		error(loopErr, 0)
	end

	pcall(child.closeStdin, child)
	local waitOk: boolean, status: unknown
	if timedOut or startupTimedOut or stoppedAfterDone then
		pcall(child.kill, child)
		waitOk, status = pcall(child.wait, child)
	else
		local cancelExit = runtime.after(acp.DEFAULT_EXIT_GRACE, function()
			pcall(child.kill, child)
		end)
		waitOk, status = pcall(child.wait, child)
		cancelExit()
	end
	local exitStatus: runtime.ExitStatus = if waitOk and typeof(status) == "table" then status :: runtime.ExitStatus else { ok = false, code = -1 }
	local seconds = os.clock() - began

	if not wroteLine then
		runtime.appendFile(options.transcriptPath, "\n")
	end

	local clientDone = stoppedAfterDone
	if not clientDone and options.doneCheck then
		local okCheck, flag = pcall(options.doneCheck)
		clientDone = okCheck and flag == true
	end

	local interrupted = false
	local unstarted = false
	local finalReason: string? = failureReason
	if modelSetFailed then
		unstarted = true
	elseif clientDone then
		if stoppedAfterDone then
			timedOut = false
		end
		if stoppedAfterDone or not promptResponded then
			promptOk = true
			finalReason = nil
		end
	elseif timedOut then
		finalReason = `timed out after {options.limit} seconds`
	elseif startupTimedOut then
		timedOut = true
		finalReason = `timed out during startup after {startupTimeout} seconds`
	elseif not promptResponded then
		if sessionId ~= nil then
			interrupted = true
			if not finalReason then
				finalReason = if not exitStatus.ok
					then `exited with {exitStatus.code} without reporting a result`
					else "exited without reporting a result"
			end
		elseif isInterruption(finalReason) then
			interrupted = true
		elseif finalReason == nil then
			interrupted = true
			finalReason = if not exitStatus.ok
				then `exited with {exitStatus.code} without reporting a result`
				else "exited without reporting a result"
		else
			unstarted = true
		end
	elseif not promptOk then
		if not exhausted and not refused and isInterruption(finalReason) then
			interrupted = true
		elseif not sawUpdate and not exhausted and not refused then
			unstarted = true
		end
	end

	local ok = not timedOut and not interrupted and not unstarted and not exhausted and not refused and promptOk
	local output = table.concat(outputParts)
	local cost = lastCostUsd or 0
	local turns = if promptResponded or sawUpdate then 1 else 0

	emitEvent({
		kind = "done",
		ok = ok,
		output = output,
		cost = cost,
		turns = turns,
		reason = if not ok then finalReason else nil,
		timedOut = if timedOut then true else nil,
		exhausted = if exhausted then true else nil,
		unstarted = if unstarted then true else nil,
		interrupted = if interrupted then true else nil,
		refused = if refused then true else nil,
	})

	return {
		ok = ok,
		output = output,
		cost = cost,
		turns = turns,
		seconds = seconds,
		init = init,
		events = events,
		reason = if not ok then finalReason else nil,
		timedOut = if timedOut then true else nil,
		exhausted = if exhausted then true else nil,
		unstarted = if unstarted then true else nil,
		interrupted = if interrupted then true else nil,
		refused = if refused then true else nil,
	}
end

return table.freeze(acp)
