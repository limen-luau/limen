--!strict
-- Child worker for the run liveness tests: writes one working entry to the
-- shared index, then exits, leaving an entry whose runner is gone.
--
--   lune run tests/run-liveness-child.luau <runsDir> <runId>

local events = require("@workflow/events")
local runtime = require("@runtime")

local runsDir = runtime.args[1]
local runId = runtime.args[2]

local ok = events.updateIndex(runsDir, {
	kind = "upsert",
	entry = {
		id = runId,
		workflow = "sprint",
		target = "example",
		brief = "orphan",
		node = "preflight",
		state = "working",
		seq = 1,
		at = events.timestamp(),
		dir = `{runsDir}/{runId}`,
	},
})
if not ok then
	runtime.eprint(`failed to update index for {runId}`)
	runtime.exit(1)
end
