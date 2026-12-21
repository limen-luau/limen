--!strict
-- Child worker for concurrent `runs/active.json` tests: rapidly updates one
-- run's entry in the shared index so two OS processes contend on it at once.
--
--   lune run tests/run-events-child.luau <runsDir> <runId> <iterations>

local events = require("@workflow/events")
local runtime = require("@runtime")

local runsDir = runtime.args[1]
local runId = runtime.args[2]
local iterations = tonumber(runtime.args[3] or "15") or 15

for seq = 1, iterations do
	local ok = events.updateIndex(runsDir, {
		kind = "upsert",
		entry = {
			id = runId,
			workflow = "sprint",
			target = "example",
			brief = "concurrent",
			node = "implement",
			state = if seq == iterations then "waiting-for-client" else "working",
			seq = seq,
			at = events.timestamp(),
			dir = `{runsDir}/{runId}`,
		},
	})
	if not ok then
		runtime.eprint(`failed to update index for {runId} at seq {seq}`)
		runtime.exit(1)
	end
end

runtime.exit(0)
