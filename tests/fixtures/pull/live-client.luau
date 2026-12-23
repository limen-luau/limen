--!strict
-- Scripted client for live-transcripts tests: prints initial JSON event lines
-- and waits on a release file before acting on the packet and finishing, or
-- exits silently without printing when run in "silent" mode.
--
--   lune run tests/fixtures/pull/live-client.luau wait <run dir> <release file>
--   lune run tests/fixtures/pull/live-client.luau silent

local act = require("./act")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

local mode = runtime.args[1] or "wait"
if mode == "silent" then
	runtime.exit(0)
end

local dir = runtime.args[2]
local releaseFile = runtime.args[3]

local initLine = runtime.jsonEncode({
	kind = "init",
	init = {
		tools = runtime.jsonArray({}),
		skills = runtime.jsonArray({}),
		commands = runtime.jsonArray({}),
		plugins = runtime.jsonArray({}),
		builtins = runtime.jsonArray({}),
		agents = runtime.jsonArray({}),
		model = "live-fixture",
		cwd = runtime.cwd(),
	},
})
runtime.print(initLine)
runtime.print(runtime.jsonEncode({ kind = "text", text = "first live line" }))
runtime.print(runtime.jsonEncode({ kind = "text", text = "second live line" }))

local deadline = runtime.now() + 15
while not runtime.isFile(releaseFile) and runtime.now() < deadline do
	runtime.sleep(0.01)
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

runtime.print(runtime.jsonEncode({ kind = "text", text = "final line after release" }))
runtime.print(runtime.jsonEncode({ kind = "done", ok = true, output = "done", cost = 0, turns = 1 }))
runtime.exit(0)
