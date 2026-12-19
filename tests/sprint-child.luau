--!strict
-- A chained sprint run whose agent nodes the scripted client works in this
-- process, which ends the process the first time a client is at work, leaving
-- the marker behind so the next process goes on: a test sees a sprint run end
-- its process mid-run and a fresh one take it up.
--
--   lune run tests/sprint-child.luau <root> <runs> <crash marker> start <workflow> <brief>
--   lune run tests/sprint-child.luau <root> <runs> <crash marker> resume <run directory>

local act = require("./fixtures/pull/act")
local runtime = require("@runtime")
local work = require("@work")
local workflow = require("@workflow")

local root, runs, marker = runtime.args[1], runtime.args[2], runtime.args[3]
local implementations = workflow.implementations()
work.register(implementations)

local dir: string
if runtime.args[4] == "start" then
	local created = workflow.create({
		file = runtime.args[5],
		root = root,
		runs = runs,
		inputs = { brief = runtime.args[6] },
		policy = "chained",
		implementations = implementations,
	})
	dir = created.dir
else
	dir = runtime.args[5]
end
local view = workflow.resume({ dir = dir, implementations = implementations }) :: workflow.View
for _ = 1, 20 do
	if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
		break
	end
	local text = workflow.packet(dir, implementations) :: string
	local acted = act.act(text, "good")
	if not runtime.isFile(marker) then
		runtime.writeFile(marker, "")
		runtime.exit(3)
	end
	view = workflow.resume({ dir = dir, closing = { by = "client", note = acted.note }, implementations = implementations }) :: workflow.View
end
runtime.exit(if view.checkpoint.status == "finished" then 0 else 1)
