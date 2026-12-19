--!strict
-- A handoff's value checked against its schema in schemas/handoffs/,
-- delegated to the shared schema checker in src/schema/.

local checker = require("@schema/checker")

local handoff = {}

-- Every way `value` breaks `schema` (or schema errors if `schema` is refused).
function handoff.check(schema: { [string]: any }, value: unknown, glossary: { [string]: any }?): { string }
	local issues, schemaErrors = checker.check(schema, value, {
		root = "handoff",
		glossary = glossary,
	})
	if #schemaErrors > 0 then
		return schemaErrors
	end
	return issues :: { string }
end

return table.freeze(handoff)
