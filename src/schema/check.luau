--!strict
-- Small checks that compose into the schema's validators. Each one takes a
-- value and the path of the field it came from, and adds an issue naming that
-- path for every way the value is wrong. A validator passes when it adds none.

export type Issues = { string }
export type Check = (value: unknown, path: string, issues: Issues) -> ()

-- A field of a record, and whether it may be left out.
export type Field = { check: Check, optional: boolean? }

local check = {}

local function describe(value: unknown): string
	if typeof(value) == "table" then
		return if next(value :: { [unknown]: unknown }) == nil then "an empty table" else "a table"
	end
	if typeof(value) == "string" then
		return string.format("the string %q", value :: string)
	end
	return typeof(value)
end

local function isArray(value: { [unknown]: unknown }): boolean
	local count = 0
	for key in value do
		if typeof(key) ~= "number" then
			return false
		end
		count += 1
	end
	return count == #value
end

local function keyPath(path: string, key: string): string
	if string.match(key, "^[%a_][%w_]*$") then
		return path .. "." .. key
	end
	return string.format("%s[%q]", path, key)
end

function check.issue(issues: Issues, path: string, message: string)
	table.insert(issues, path .. ": " .. message)
end

-- A non-empty string; with `pattern`, one matching it, else `explain` is reported.
function check.string(pattern: string?, explain: string?): Check
	return function(value, path, issues)
		if typeof(value) ~= "string" then
			check.issue(issues, path, "expected a string, got " .. describe(value))
		elseif value == "" then
			check.issue(issues, path, "must not be empty")
		elseif pattern and not string.match(value :: string, pattern) then
			check.issue(issues, path, `{describe(value)} {explain or ("does not match " .. pattern)}`)
		end
	end
end

-- A string that passes `test`, which returns a reason when it does not.
function check.stringWhere(test: (string) -> string?): Check
	local base = check.string()
	return function(value, path, issues)
		local before = #issues
		base(value, path, issues)
		if #issues == before then
			local reason = test(value :: string)
			if reason then
				check.issue(issues, path, `{describe(value)} {reason}`)
			end
		end
	end
end

function check.number(minimum: number?): Check
	return function(value, path, issues)
		if typeof(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
			check.issue(issues, path, "expected a number, got " .. describe(value))
		elseif minimum and (value :: number) < minimum then
			check.issue(issues, path, `must be at least {minimum}, got {value}`)
		end
	end
end

function check.boolean(): Check
	return function(value, path, issues)
		if typeof(value) ~= "boolean" then
			check.issue(issues, path, "expected true or false, got " .. describe(value))
		end
	end
end

-- One of `values`, each a string.
function check.oneOf(values: { string }): Check
	return function(value, path, issues)
		if typeof(value) ~= "string" or not table.find(values, value :: string) then
			check.issue(issues, path, `{describe(value)} is not one of {table.concat(values, ", ")}`)
		end
	end
end

function check.array(item: Check, nonEmpty: boolean?): Check
	return function(value, path, issues)
		if typeof(value) ~= "table" or not isArray(value :: { [unknown]: unknown }) then
			check.issue(issues, path, "expected a list, got " .. describe(value))
			return
		end
		local list = value :: { unknown }
		if nonEmpty and #list == 0 then
			check.issue(issues, path, "must list at least one entry")
		end
		for index, entry in list do
			item(entry, `{path}[{index}]`, issues)
		end
	end
end

-- A table from string keys, each passing `key`, to values passing `item`.
function check.map(key: Check, item: Check, nonEmpty: boolean?): Check
	return function(value, path, issues)
		if typeof(value) ~= "table" then
			check.issue(issues, path, "expected a table of named entries, got " .. describe(value))
			return
		end
		local entries = value :: { [unknown]: unknown }
		if next(entries) ~= nil and isArray(entries) then
			check.issue(issues, path, "expected a table of named entries, got a list")
			return
		end
		if nonEmpty and next(entries) == nil then
			check.issue(issues, path, "must have at least one entry")
		end
		for name, entry in entries do
			if typeof(name) ~= "string" then
				check.issue(issues, path, "has a key that is not a string: " .. tostring(name))
			else
				local at = keyPath(path, name :: string)
				key(name, at, issues)
				item(entry, at, issues)
			end
		end
	end
end

-- A table with exactly these fields: none missing unless optional, none extra.
function check.record(fields: { [string]: Field }): Check
	return function(value, path, issues)
		if typeof(value) ~= "table" then
			check.issue(issues, path, "expected a table, got " .. describe(value))
			return
		end
		local given = value :: { [unknown]: unknown }
		if next(given) ~= nil and isArray(given) then
			check.issue(issues, path, "expected a table of fields, got a list")
			return
		end
		local names = {}
		for name in fields do
			table.insert(names, name)
		end
		table.sort(names)
		for _, name in names do
			local field = fields[name]
			local entry = given[name]
			if entry == nil then
				if not field.optional then
					check.issue(issues, keyPath(path, name), "is required")
				end
			else
				field.check(entry, keyPath(path, name), issues)
			end
		end
		local extra = {}
		for name in given do
			if typeof(name) ~= "string" or fields[name :: string] == nil then
				table.insert(extra, tostring(name))
			end
		end
		table.sort(extra)
		for _, name in extra do
			check.issue(issues, keyPath(path, name), "is not a field of this schema")
		end
	end
end

return table.freeze(check)
