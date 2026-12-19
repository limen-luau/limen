--!strict
-- A later layer's value over an earlier one's, as JSON Merge Patch (RFC 7386)
-- composes them: an object merges field by field, at any depth, and anything
-- else, a list included, replaces what was there whole. Decoded JSON has no
-- null, so a layer can replace or add a field but never remove one. Pure Luau.

local merge = {}

-- A table with string keys only, or an empty one: what JSON calls an object.
local function isObject(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end
	for key in value :: { [unknown]: unknown } do
		if typeof(key) ~= "string" then
			return false
		end
	end
	return true
end

-- A deep copy, so a composed value shares no table with the layers it came from.
function merge.copy<T>(value: T): T
	if typeof(value) ~= "table" then
		return value
	end
	local out = {}
	for key, item in value :: any do
		out[key] = merge.copy(item)
	end
	return out :: any
end

-- `patch` laid over `base`, neither changed.
function merge.patch(base: unknown, patch: unknown): unknown
	if not isObject(patch) or next(patch :: any) == nil and not isObject(base) then
		return merge.copy(patch)
	end
	local out: { [string]: unknown } = if isObject(base) then merge.copy(base :: any) else {}
	for key, value in patch :: { [string]: unknown } do
		out[key] = merge.patch(out[key], value)
	end
	return out
end

return table.freeze(merge)
