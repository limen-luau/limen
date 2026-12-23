--!strict
-- A scripted client for interrupted-session tests: tracks how many times it
-- has been started in a state file and follows the matching action from its
-- argument list, printing events for tests/fixtures/pull/reader.luau's
-- passthrough mode.
--
--   lune run tests/fixtures/pull/interrupted-client.luau <state> <run> <action>...

local act = require("./act")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

local stateFile = runtime.args[1]
local dir = runtime.args[2]

local count = 0
if runtime.isFile(stateFile) then
	count = tonumber((string.gsub(runtime.readFile(stateFile), "%s+", ""))) or 0
end
count += 1
runtime.writeFile(stateFile, `{count}\n`)

local action = runtime.args[2 + count] or runtime.args[#runtime.args] or "good"

runtime.print(runtime.jsonEncode({ kind = "text", text = `try {count}: {action}` }))

local interruptedReason = string.match(action, "^interrupted:(.*)$")
if interruptedReason ~= nil then
	runtime.print(runtime.jsonEncode({
		kind = "done",
		ok = false,
		output = "",
		cost = 0,
		turns = 1,
		reason = interruptedReason,
		interrupted = true,
	}))
	runtime.exit(1)
elseif action == "no-done" then
	runtime.exit(1)
elseif action == "refused" then
	runtime.print(runtime.jsonEncode({
		kind = "done",
		ok = false,
		output = "",
		cost = 0,
		turns = 1,
		reason = "refused a command it was not allowed",
	}))
	runtime.exit(1)
end

local view = workflow.read(dir)
local working = view.checkpoint.working
local packetRef = if working then working.packet else nil
if not working or not packetRef then
	runtime.print(runtime.jsonEncode({ kind = "done", ok = true, output = "done", cost = 0, turns = 1 }))
	return runtime.exit(0)
end

local text = runtime.readFile(`{dir}/{packetRef.file}`)
local acted = act.act(text, "good")
if acted.done then
	local packet = act.read(text)
	local doneDir = `{packet.workspace}/.limen/local/run`
	workspace.makeDirs(runtime :: any, doneDir)
	runtime.writeFile(`{doneDir}/done.json`, runtime.jsonEncode({ attempt = working.attempt, note = acted.note }) .. "\n")
end
runtime.print(runtime.jsonEncode({ kind = "done", ok = true, output = "done", cost = 0, turns = 2 }))
runtime.exit(0)
