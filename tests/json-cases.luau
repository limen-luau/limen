--!strict
-- The JSON encoding cases tests/json.luau checks on every runtime.

local runtime = require("@runtime")

export type Case = {
	label: string,
	value: () -> unknown,
	expected: string,
}

local CASES: { Case } = {
	{ label = "an empty table", value = function()
		return {}
	end, expected = "{}" },
	{ label = "an empty table marked as an array", value = function()
		return runtime.jsonArray({})
	end, expected = "[]" },
	{
		label = "empty tables nested in an object",
		value = function()
			return { capabilities = { tools = {} }, resources = runtime.jsonArray({}) }
		end,
		expected = '{"capabilities":{"tools":{}},"resources":[]}',
	},
	{ label = "an empty table inside an array", value = function()
		return { 1, 2, {} }
	end, expected = "[1,2,{}]" },
	{ label = "an object, with its keys sorted", value = function()
		return { b = 1, a = 2, c = { z = true, y = false } }
	end, expected = '{"a":2,"b":1,"c":{"y":false,"z":true}}' },
	{ label = "null where a value must be present", value = function()
		return { id = runtime.jsonNull }
	end, expected = '{"id":null}' },
	{ label = "integers and fractions", value = function()
		return { 3, -7, 1.5, 0 }
	end, expected = "[3,-7,1.5,0]" },
	{
		label = "newlines and quotes, escaped onto one line",
		value = function()
			return "line\nbreak\r\t\"quoted\"\\\1"
		end,
		expected = '"line\\nbreak\\r\\t\\"quoted\\"\\\\\\u0001"',
	},
	{ label = "UTF-8, kept as it is", value = function()
		return "caf\u{e9} \u{2192}"
	end, expected = '"caf\u{e9} \u{2192}"' },
}

return CASES
