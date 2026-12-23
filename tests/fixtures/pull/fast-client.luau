--!strict
-- A fast scripted client for launcher tests that do not test the shell
-- `limen work` command line itself: reads the open attempt's packet directly
-- from the run directory, acts on it with `act.act`, and records `done.json`
-- for its launcher to close the node.
--
--   lune run tests/fixtures/pull/fast-client.luau <behaviour> <run dir> [--usd <n>] [--turns <n>]

local act = require("./act")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

local behaviour = runtime.args[1] :: act.Behaviour
local dir = runtime.args[2]

for index = 3, #runtime.args - 1 do
	local name = string.match(runtime.args[index], "^%-%-(%a+)$")
	if name then
		runtime.print(`budget {name} {runtime.args[index + 1]}`)
	end
end

local view = workflow.read(dir)
local working = view.checkpoint.working
local packetRef = if working then working.packet else nil
if not working or not packetRef then
	return runtime.exit(0)
end

local text = runtime.readFile(`{dir}/{packetRef.file}`)
runtime.print(`packet sha256 {runtime.sha256(text)}`)
local acted = act.act(text, behaviour)
for _, line in acted.found do
	runtime.print(`found {line}`)
end
if not acted.done then
	runtime.print("exiting without saying it is done")
	return runtime.exit(0)
end

local packet = act.read(text)
local doneDir = `{packet.workspace}/.limen/local/run`
workspace.makeDirs(runtime :: any, doneDir)
runtime.writeFile(`{doneDir}/done.json`, runtime.jsonEncode({ attempt = working.attempt, note = acted.note }) .. "\n")
runtime.exit(0)
