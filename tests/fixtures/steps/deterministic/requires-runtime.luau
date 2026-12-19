--!strict
-- A deterministic node that requires the runtime, so it could start any
-- process. scripts/check-imports must refuse it.
local runtime = require("@runtime")

return function(): string
	return runtime.name
end
