--!strict
-- `{a.b}` placeholders in a node's fields, such as a role of "{brief.role}" or
-- a budget of "{brief.budget}", filled from the run's shared state and then
-- from its inputs. Pure Luau, so
-- a node with no harness can resolve a field the same way the runner does.

local resolve = {}

local function lookup(source: { [string]: any }, path: string): any
	local value: any = source
	for part in string.gmatch(path, "[^%.]+") do
		if typeof(value) ~= "table" then
			return nil
		end
		value = value[part]
	end
	return value
end

-- `text` with each `{a.b}` replaced by that value of `state`, else of
-- `inputs`. A placeholder that names nothing is left as it is.
function resolve.text(text: string, state: { [string]: any }, inputs: { [string]: any }): string
	return (string.gsub(text, "{([%w_%.]+)}", function(path: string): string
		local value = lookup(state, path)
		if value == nil then
			value = lookup(inputs, path)
		end
		if typeof(value) == "string" or typeof(value) == "number" then
			return tostring(value)
		end
		return `\{{path}\}`
	end))
end

-- The value one `{a.b}` placeholder names, of any type, or nil.
function resolve.value(placeholder: string, state: { [string]: any }, inputs: { [string]: any }): any
	local path = string.match(placeholder, "^{([%w_%.]+)}$")
	if not path then
		return nil
	end
	local value = lookup(state, path)
	if value == nil then
		value = lookup(inputs, path)
	end
	return value
end

-- `node` with its role and its budget resolved; the node itself when there is
-- nothing to fill. A budget is a whole `{a.b}` placeholder naming a table of
-- `usd`, and `turns` when it caps them, and is left as written when it names
-- anything else, so the runner can say what it named.
function resolve.node(node: any, state: { [string]: any }, inputs: { [string]: any }): any
	local role = typeof(node.role) == "string" and string.find(node.role, "{", 1, true) ~= nil
	local budget = typeof(node.budget) == "string"
	if not role and not budget then
		return node
	end
	local copy = table.clone(node)
	if role then
		copy.role = resolve.text(node.role, state, inputs)
	end
	if budget then
		local value = resolve.value(node.budget, state, inputs)
		if typeof(value) == "table" and typeof(value.usd) == "number" and (value.turns == nil or typeof(value.turns) == "number") then
			copy.budget = { usd = value.usd, turns = value.turns }
		end
	end
	return copy
end

return table.freeze(resolve)
