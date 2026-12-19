--!strict
-- A gate that requires a harness, which a gate is never given.
-- scripts/check-imports run on this directory must fail.
local harness = require("@harness")

return function(): boolean
	return harness ~= nil
end
