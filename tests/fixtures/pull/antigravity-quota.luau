--!strict
-- Scripted Antigravity-style client for tests/client-accounting.luau: its
-- first try's only output says the account's quota is reached; later tries
-- finish normally, as the run does once the quota resets.
--
--   lune run tests/fixtures/pull/antigravity-quota.luau <state> <run> <resetSeconds>

local act = require("./act")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

local stateFile = runtime.args[1]
local dir = runtime.args[2]
local resetSeconds = tonumber(runtime.args[3]) or 2

local count = 0
if runtime.isFile(stateFile) then
	count = tonumber((string.gsub(runtime.readFile(stateFile), "%s+", ""))) or 0
end
count += 1
runtime.writeFile(stateFile, `{count}\n`)

runtime.print(runtime.jsonEncode({ event = "init", init = { tools = runtime.jsonArray({}), model = "antigravity-test", cwd = "." } }))

if count == 1 then
	local h = math.floor(resetSeconds / 3600)
	local rem = resetSeconds - h * 3600
	local m = math.floor(rem / 60)
	local s = rem - m * 60
	local message = string.format("Individual quota reached for this account. Resets in %dh%dm%ds", h, m, s)
	runtime.print(runtime.jsonEncode({ event = "result", result = { status = "ERROR", error = message, num_turns = 0 } }))
	runtime.exit(1)
end

local view = workflow.read(dir)
local working = view.checkpoint.working
local packetRef = if working then working.packet else nil
if working and packetRef then
	local text = runtime.readFile(`{dir}/{packetRef.file}`)
	local acted = act.act(text, "good")
	if acted.done then
		local packet = act.read(text)
		local doneDir = `{packet.workspace}/.limen/local/run`
		workspace.makeDirs(runtime :: any, doneDir)
		runtime.writeFile(`{doneDir}/done.json`, runtime.jsonEncode({ attempt = working.attempt, note = acted.note }) .. "\n")
	end
end
runtime.print(runtime.jsonEncode({ event = "result", result = { status = "SUCCESS", response = "done", num_turns = 2 } }))
runtime.exit(0)
