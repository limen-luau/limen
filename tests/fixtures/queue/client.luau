--!strict
-- A client for a queue's runs that does, for each brief, what a plan says:
-- it finds the brief from the run's inputs, notes the time it started beside
-- the plan, waits as long as the plan asks, then either ends the way a
-- client that never started does, or works the packet as the scripted
-- client does, with the plan's behaviour.
--
--   lune run tests/fixtures/queue/client.luau <plan file> <run directory> <prompt>
--
-- The plan is JSON: each brief by its id, { "wait": <seconds>, "behaviour":
-- "<behaviour>" | "unstarted" }, and `client` and `unstarted`, the scripted
-- client's file and the stream a client that never started prints. A brief
-- it does not name is worked at once, as "good". Each start is a file in the
-- folder named for the plan file with `.starts` added: `<brief id>-<seconds>`.

local act = require("../pull/act")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

local planFile, dir = runtime.args[1], runtime.args[2]

local plan = runtime.jsonDecode(runtime.readFile(planFile)) :: any
local run = runtime.jsonDecode(runtime.readFile(`{dir}/run.json`)) :: any
local id = string.match((string.gsub(run.inputs.brief, "\\", "/")), "([^/]+)%.md$") :: string
local step = plan[id] or {}
-- A file per start, so clients started at once never write one file.
local now = runtime.now()
runtime.writeFile(`{planFile}.starts/{id}-{string.format("%.3f", now)}`, `{now}\n`)
if step.wait then
	runtime.sleep(step.wait)
end
if step.behaviour == "unstarted" then
	runtime.print(runtime.readFile(plan.unstarted))
	runtime.exit(1)
end
local view = workflow.read(dir)
local working = view.checkpoint.working
local packetRef = if working then working.packet else nil
if not working or not packetRef then
	runtime.print(runtime.jsonEncode({ kind = "done", ok = true, output = "", cost = 0, turns = 0 }))
	return runtime.exit(0)
end
local text = runtime.readFile(`{dir}/{packetRef.file}`)
local acted = act.act(text, (step.behaviour or "good") :: act.Behaviour)
if acted.done then
	local packet = act.read(text)
	local doneDir = `{packet.workspace}/.limen/local/run`
	workspace.makeDirs(runtime :: any, doneDir)
	runtime.writeFile(`{doneDir}/done.json`, runtime.jsonEncode({ attempt = working.attempt, note = acted.note }) .. "\n")
end
runtime.print(runtime.jsonEncode({ kind = "done", ok = true, output = "done", cost = 0, turns = 1 }))
runtime.exit(0)
