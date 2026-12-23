--!strict
-- A fixture client that reads its packet from .limen/local/run/packet.md in
-- its workspace, reports Read tool calls on that file (relative and absolute)
-- for the passthrough reader, completes the node through act.act, and records
-- done.json for its launcher to close the node.
--
--   lune run tests/fixtures/pull/packet-client.luau <behaviour> <prompt>

local act = require("./act")
local runtime = require("@runtime")
local workspace = require("@workspace")

local behaviour = (runtime.args[1] or "good") :: act.Behaviour
local prompt = runtime.args[2] or ""

local cwd = (string.gsub(runtime.cwd(), "\\", "/"))
cwd = (string.gsub(cwd, "/+$", ""))
local rel = ".limen/local/run/packet.md"
local abs = `{cwd}/{rel}`
local exists = runtime.isFile(rel)
local text = if exists then runtime.readFile(rel) else ""

local function emit(event: { [string]: any })
	runtime.print(runtime.jsonEncode(event))
end

emit({
	kind = "init",
	init = {
		tools = runtime.jsonArray({ { name = "Read" }, { name = "Write" } }),
		mcpServers = runtime.jsonArray({}),
		skills = runtime.jsonArray({}),
		commands = runtime.jsonArray({}),
		plugins = runtime.jsonArray({}),
		builtins = runtime.jsonArray({}),
		agents = runtime.jsonArray({}),
		model = "fixture",
		cwd = cwd,
	},
})
emit({
	kind = "call",
	id = "c1",
	tool = "Read",
	input = { file_path = rel },
	paths = runtime.jsonArray({ rel }),
})
emit({
	kind = "result",
	id = "c1",
	text = if exists then "read packet" else "missing",
	isError = not exists,
})
emit({
	kind = "call",
	id = "c2",
	tool = "Read",
	input = { file_path = abs },
	paths = runtime.jsonArray({ abs }),
})
emit({
	kind = "result",
	id = "c2",
	text = if exists then "read packet" else "missing",
	isError = not exists,
})

if exists and string.find(text, "\nWorkspace: ", 1, true) ~= nil then
	local acted = act.act(text, behaviour)
	if acted.done then
		local attempt = tonumber(string.match(text, "attempt (%d+), of the run")) or 1
		local doneDir = `{cwd}/.limen/local/run`
		workspace.makeDirs(runtime :: any, doneDir)
		runtime.writeFile(`{doneDir}/done.json`, runtime.jsonEncode({ attempt = attempt, note = acted.note }) .. "\n")
	end
end

emit({
	kind = "done",
	ok = true,
	output = runtime.jsonEncode({ prompt = prompt, packet = text, workspace = cwd, exists = exists }),
	cost = 0,
	turns = 1,
})
runtime.exit(0)
