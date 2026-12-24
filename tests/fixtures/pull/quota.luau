--!strict
-- Scripted client for tests/client-accounting.luau: its first try reports
-- its account's quota reached, with the seconds until it resets; later
-- tries finish normally, as a client does once the quota resets. Speaks
-- harness events directly, read back through tests/fixtures/pull/reader.luau
-- in passthrough mode.
--
--   lune run tests/fixtures/pull/quota.luau <state> <run> <resetSeconds>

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

runtime.print(runtime.jsonEncode({
	kind = "init",
	init = {
		tools = runtime.jsonArray({}),
		skills = runtime.jsonArray({}),
		commands = runtime.jsonArray({}),
		plugins = runtime.jsonArray({}),
		builtins = runtime.jsonArray({}),
		agents = runtime.jsonArray({}),
		cwd = ".",
	},
}))

if count == 1 then
	runtime.print(runtime.jsonEncode({
		kind = "done",
		ok = false,
		output = "",
		cost = 0,
		turns = 0,
		quota = resetSeconds,
	}))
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
runtime.print(runtime.jsonEncode({ kind = "done", ok = true, output = "done", cost = 0, turns = 2 }))
runtime.exit(0)
