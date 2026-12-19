--!strict
-- A deterministic node that reaches a harness through the workflow runner,
-- which requires one. scripts/check-imports must refuse it.
local workflow = require("@workflow")

return function(_ctx: workflow.DeterministicContext): workflow.Result
	return { ok = true, summary = "reached" }
end
