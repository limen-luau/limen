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

local runtime = require("@runtime")

local planFile, dir, prompt = runtime.args[1], runtime.args[2], runtime.args[3]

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
local result = runtime.run(runtime.executable, { "run", plan.client, step.behaviour or "good", prompt })
runtime.print(result.stdout)
runtime.exit(result.code)
