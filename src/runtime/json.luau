--!strict
-- JSON encoding shared by every runtime, so each emits the same bytes.
--
-- A Luau table cannot say whether it is empty as an object or empty as an
-- array; Lune's encoder chose `{}` and Lute's `[]`. Here an empty table is an
-- object unless `array` marked it, `null` stands for JSON null, object keys are
-- sorted, and the output never contains a newline, so one value is one line.
-- Pure Luau: it requires no runtime module.

local json = {}

-- Encodes as JSON null. A nil field is simply absent; this is for a value that
-- must be present and null, such as the id of a response to unparseable input.
json.null = table.freeze({}) :: any

-- Tables marked as arrays, so an empty one encodes as `[]`.
local arrays: { [any]: boolean } = setmetatable({}, { __mode = "k" }) :: any

-- Marks `items` as an array and returns it.
function json.array<T>(items: { T }): { T }
	arrays[items] = true
	return items
end

local ESCAPES: { [string]: string } = {
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
}

local function escape(char: string): string
	return ESCAPES[char] or string.format("\\u%04x", string.byte(char))
end

local function encodeString(text: string, path: string): string
	if utf8.len(text) == nil then
		error(`{path}: not valid UTF-8`, 0)
	end
	return '"' .. string.gsub(text, '[%c"\\]', escape) .. '"'
end

local function encodeNumber(n: number, path: string): string
	if n ~= n or n == math.huge or n == -math.huge then
		error(`{path}: {n} has no JSON form`, 0)
	end
	if n == math.floor(n) and math.abs(n) < 2 ^ 53 then
		return string.format("%d", n)
	end
	return string.format("%.17g", n)
end

local encodeValue: (value: unknown, path: string, seen: { [any]: boolean }) -> string

local function encodeTable(value: { [unknown]: unknown }, path: string, seen: { [any]: boolean }): string
	if seen[value] then
		error(`{path}: a table cannot contain itself`, 0)
	end
	seen[value] = true
	local count, strings = 0, 0
	for key in value do
		count += 1
		if typeof(key) == "string" then
			strings += 1
		elseif typeof(key) ~= "number" then
			error(`{path}: a {typeof(key)} key has no JSON form`, 0)
		end
	end

	local out: { string } = {}
	if count > 0 and strings == 0 then
		if count ~= #value then
			error(`{path}: an array with holes or non-integer keys`, 0)
		end
		for index, item in value :: { unknown } do
			out[index] = encodeValue(item, `{path}[{index}]`, seen)
		end
		seen[value] = nil
		return "[" .. table.concat(out, ",") .. "]"
	end
	if count == 0 then
		seen[value] = nil
		return if arrays[value] then "[]" else "{}"
	end
	if strings ~= count then
		error(`{path}: a table with both string and number keys`, 0)
	end
	local keys: { string } = {}
	for key in value :: { [string]: unknown } do
		table.insert(keys, key)
	end
	table.sort(keys)
	for _, key in keys do
		table.insert(out, encodeString(key, path) .. ":" .. encodeValue(value[key], `{path}.{key}`, seen))
	end
	seen[value] = nil
	return "{" .. table.concat(out, ",") .. "}"
end

encodeValue = function(value: unknown, path: string, seen: { [any]: boolean }): string
	if value == json.null then
		return "null"
	end
	local kind = typeof(value)
	if kind == "string" then
		return encodeString(value :: string, path)
	elseif kind == "number" then
		return encodeNumber(value :: number, path)
	elseif kind == "boolean" then
		return if value then "true" else "false"
	elseif kind == "table" then
		return encodeTable(value :: { [unknown]: unknown }, path, seen)
	end
	error(`{path}: a {kind} has no JSON form`, 0)
end

-- One line of JSON. Raises, naming where in `value`, on anything JSON cannot hold.
function json.encode(value: unknown): string
	return encodeValue(value, "value", {})
end

return table.freeze(json)
