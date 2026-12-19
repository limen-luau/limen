--!strict
-- Prints each JSON encoding case, encoded on this runtime, one line per case,
-- so tests/json.luau can compare one runtime's bytes with the other's.
--
--   lune run tests/encode
--   lute run tests/encode.luau

local runtime = require("@runtime")
local cases = require("./json-cases")

for _, case in cases do
	runtime.print(runtime.jsonEncode(case.value()))
end
