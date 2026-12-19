--!strict
-- A deterministic node naming only the workflow's types, which reach a
-- harness's types and no harness. scripts/check-imports must accept it.
local workflow = require("@workflow/types")

return function(_ctx: workflow.DeterministicContext): workflow.Result
	return { ok = true, summary = "types only" }
end
