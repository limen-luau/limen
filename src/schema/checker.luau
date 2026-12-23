--!strict
-- A pure-Luau JSON Schema 2020-12 checker that refuses every keyword or
-- regular expression construct it does not enforce. Schema errors are reported
-- apart from value errors, naming the schema path and keyword so a reader
-- knows which file to fix.

local regex = require("./regex")

local checker = {}

checker.DRAFT = "https://json-schema.org/draft/2020-12/schema"
checker.ID_PREFIX = "schema:/"
checker.GLOSSARY_ID = "schema:/glossary.json"

-- Terms defined once in schemas/glossary.json; no other published schema may define them.
local GLOSSARY_TERMS: { string } = { "socket", "plug", "seat", "pack" }
local RESERVED_DEFS: { [string]: boolean } = {
	socket = true,
	plug = true,
	seat = true,
	pack = true,
	layer = true,
}

local VALID_TYPES: { [string]: boolean } = {
	object = true,
	array = true,
	string = true,
	number = true,
	integer = true,
	boolean = true,
	null = true,
}

local SUBSCHEMA_KEYWORDS: { [string]: boolean } = {
	type = true,
	properties = true,
	required = true,
	additionalProperties = true,
	minProperties = true,
	maxProperties = true,
	propertyNames = true,
	patternProperties = true,
	items = true,
	minItems = true,
	maxItems = true,
	uniqueItems = true,
	minLength = true,
	maxLength = true,
	minimum = true,
	maximum = true,
	exclusiveMinimum = true,
	exclusiveMaximum = true,
	enum = true,
	const = true,
	pattern = true,
	allOf = true,
	anyOf = true,
	oneOf = true,
	["not"] = true,
	["if"] = true,
	["then"] = true,
	["else"] = true,
	["$ref"] = true,
	["$defs"] = true,
	title = true,
	description = true,
}

local ROOT_ONLY_KEYWORDS: { [string]: boolean } = {
	["$schema"] = true,
	["$id"] = true,
	version = true,
	layer = true,
}

export type Options = {
	-- Value path prefix in value errors (default "value").
	root: string?,
	-- Schema path prefix in schema errors (default "schema").
	schemaRoot: string?,
	-- Decoded schemas/glossary.json, used to resolve glossary $refs and check `layer`.
	glossary: { [string]: any }?,
	-- Published schemas for cross-schema $ref resolution, keyed by $id or path under schemas/.
	schemas: { [string]: { [string]: any } }?,
	-- When true, require published-schema conventions ($schema, $id, version, layer).
	published: boolean?,
	-- Path relative to schemas/ (such as "handoffs/change-facts.json"), checked against $id.
	path: string?,
}

type TableShape = "empty" | "array" | "object" | "mixed"
type EmptyKind = "array" | "object"

local function tableShape(value: { [unknown]: unknown }): TableShape
	if next(value) == nil then
		return "empty"
	end
	local count, strings, ints = 0, 0, 0
	for key in value do
		count += 1
		if typeof(key) == "string" then
			strings += 1
		elseif typeof(key) == "number" and key >= 1 and math.floor(key) == key then
			ints += 1
		else
			return "mixed"
		end
	end
	if strings == count then
		return "object"
	end
	if ints == count and count == #value then
		return "array"
	end
	return "mixed"
end

local function isObjectTable(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end
	local shape = tableShape(value :: { [unknown]: unknown })
	return shape == "object" or shape == "empty"
end

local function isArrayTable(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end
	local shape = tableShape(value :: { [unknown]: unknown })
	return shape == "array" or shape == "empty"
end

local function isNonNegativeInt(value: unknown): boolean
	return typeof(value) == "number"
		and value == value
		and value ~= math.huge
		and value ~= -math.huge
		and value >= 0
		and math.floor(value) == value
end

local function isFiniteNumber(value: unknown): boolean
	return typeof(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function sortedKeys(map: { [string]: any }): { string }
	local keys: { string } = {}
	for key in map do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
end

local function formatValue(value: unknown): string
	if value == nil then
		return "null"
	end
	local kind = typeof(value)
	if kind == "string" then
		return string.format("%q", value :: string)
	elseif kind == "number" or kind == "boolean" then
		return tostring(value)
	elseif kind == "table" then
		local shape = tableShape(value :: { [unknown]: unknown })
		if shape == "empty" then
			return "{}"
		elseif shape == "array" then
			local parts = {}
			for _, item in value :: { unknown } do
				table.insert(parts, formatValue(item))
			end
			return "[" .. table.concat(parts, ", ") .. "]"
		elseif shape == "object" then
			local parts = {}
			for _, key in sortedKeys(value :: { [string]: any }) do
				table.insert(parts, string.format("%q: %s", key, formatValue((value :: { [string]: unknown })[key])))
			end
			return "{" .. table.concat(parts, ", ") .. "}"
		end
	end
	return kind
end

local function jsonEqual(a: unknown, b: unknown): boolean
	if a == b then
		return true
	end
	if typeof(a) ~= "table" or typeof(b) ~= "table" then
		return false
	end
	local ta, tb = a :: { [unknown]: unknown }, b :: { [unknown]: unknown }
	local sa, sb = tableShape(ta), tableShape(tb)
	if sa == "empty" and sb == "empty" then
		return true
	end
	if sa ~= sb then
		return false
	end
	if sa == "array" then
		if #ta ~= #tb then
			return false
		end
		for i = 1, #ta do
			if not jsonEqual(ta[i], tb[i]) then
				return false
			end
		end
		return true
	elseif sa == "object" then
		local countA, countB = 0, 0
		for key, valA in ta do
			countA += 1
			if tb[key] == nil or not jsonEqual(valA, tb[key]) then
				return false
			end
		end
		for _ in tb do
			countB += 1
		end
		return countA == countB
	end
	return false
end

local function kindOf(value: unknown, emptyKind: EmptyKind?): string
	if value == nil then
		return "null"
	end
	local kind = typeof(value)
	if kind == "number" then
		if not isFiniteNumber(value) then
			return "non-finite number"
		end
		return "number"
	elseif kind == "table" then
		local shape = tableShape(value :: { [unknown]: unknown })
		if shape == "empty" then
			if emptyKind == "array" then
				return "empty array"
			elseif emptyKind == "object" then
				return "empty object"
			end
			return "empty table"
		end
		return shape
	end
	return kind
end

local function matchesType(want: string, value: unknown, emptyKind: EmptyKind?): boolean
	if want == "null" then
		return value == nil
	elseif want == "boolean" then
		return typeof(value) == "boolean"
	elseif want == "string" then
		return typeof(value) == "string"
	elseif want == "number" then
		return isFiniteNumber(value)
	elseif want == "integer" then
		return isFiniteNumber(value) and math.floor(value :: number) == value
	elseif want == "array" then
		if typeof(value) ~= "table" then
			return false
		end
		local shape = tableShape(value :: { [unknown]: unknown })
		return shape == "array" or (shape == "empty" and emptyKind ~= "object")
	elseif want == "object" then
		if typeof(value) ~= "table" then
			return false
		end
		local shape = tableShape(value :: { [unknown]: unknown })
		return shape == "object" or (shape == "empty" and emptyKind ~= "array")
	end
	return false
end

local function typeAllows(declared: unknown, target: string): boolean
	if typeof(declared) == "string" then
		return declared == target
	elseif typeof(declared) == "table" then
		for _, item in declared :: { string } do
			if item == target then
				return true
			end
		end
	end
	return false
end

-- Resolves a relative URI path against a base URI of the form `scheme:/path`.
local function resolveUri(baseId: string?, uriPart: string): string?
	if uriPart == "" then
		return baseId
	end
	if string.match(uriPart, "^[a-zA-Z][a-zA-Z0-9+%.%-]*:") then
		return uriPart
	end
	if not baseId then
		return nil
	end
	local scheme, basePath = string.match(baseId, "^([a-zA-Z][a-zA-Z0-9+%.%-]*):(/.*)$")
	if not scheme or not basePath then
		return nil
	end
	local raw: string
	if string.sub(uriPart, 1, 1) == "/" then
		raw = uriPart
	else
		local dir = string.match(basePath, "^(.*/)[^/]*$") or "/"
		raw = dir .. uriPart
	end
	local segments: { string } = {}
	for part in string.gmatch(raw, "[^/]+") do
		if part == ".." then
			table.remove(segments)
		elseif part ~= "." then
			table.insert(segments, part)
		end
	end
	return `{scheme}:/{table.concat(segments, "/")}`
end

local function unescapePointer(segment: string): string
	local unslashed = string.gsub(segment, "~1", "/")
	return (string.gsub(unslashed, "~0", "~"))
end

local function followPointer(doc: { [string]: any }, fragment: string): (unknown, string?)
	if fragment == "" then
		return doc, nil
	end
	if string.sub(fragment, 1, 1) ~= "/" then
		return nil, `fragment "#{fragment}" is not a JSON Pointer`
	end
	local current: unknown = doc
	local rest = string.sub(fragment, 2)
	for segment in string.gmatch(rest .. "/", "([^/]*)/") do
		if typeof(current) ~= "table" then
			return nil, `pointer "#/{rest}" cannot step into {typeof(current)}`
		end
		local key = unescapePointer(segment)
		local tbl = current :: { [any]: unknown }
		local nextVal = tbl[key]
		if nextVal == nil and string.match(key, "^%d+$") then
			nextVal = tbl[(tonumber(key) :: number) + 1]
		end
		if nextVal == nil then
			return nil, `pointer "#/{rest}" does not exist`
		end
		current = nextVal
	end
	return current, nil
end

type Resolved = {
	schema: { [string]: any },
	doc: { [string]: any },
	path: string,
}

type SchemaMap = { [string]: { [string]: any } }

type CheckContext = {
	patterns: { [string]: regex.Matcher },
	byId: SchemaMap,
	rootDoc: { [string]: any },
	rootLabel: string,
	active: { [any]: { [any]: boolean } },
}

local function indexSchemas(
	doc: { [string]: any }?,
	glossary: { [string]: any }?,
	schemas: SchemaMap?
): (SchemaMap, { [string]: any }?)
	local byId: SchemaMap = {}
	if schemas then
		for key, entry in schemas do
			if isObjectTable(entry) then
				if typeof(entry["$id"]) == "string" and entry["$id"] ~= "" then
					byId[entry["$id"] :: string] = entry
				end
				if string.sub(key, 1, #checker.ID_PREFIX) == checker.ID_PREFIX then
					if byId[key] == nil then
						byId[key] = entry
					end
				elseif key ~= "" then
					local fromKey = checker.ID_PREFIX .. string.gsub(key, "\\", "/")
					if byId[fromKey] == nil then
						byId[fromKey] = entry
					end
				end
			end
		end
	end
	local resolvedGlossary = glossary
	if resolvedGlossary and isObjectTable(resolvedGlossary) then
		local glossId = if typeof(resolvedGlossary["$id"]) == "string" and resolvedGlossary["$id"] ~= ""
			then resolvedGlossary["$id"] :: string
			else checker.GLOSSARY_ID
		byId[glossId] = resolvedGlossary
	elseif resolvedGlossary == nil and byId[checker.GLOSSARY_ID] ~= nil then
		resolvedGlossary = byId[checker.GLOSSARY_ID]
	end
	if doc and typeof(doc["$id"]) == "string" and doc["$id"] ~= "" then
		local docId = doc["$id"] :: string
		if byId[docId] == nil then
			byId[docId] = doc
		end
	end
	return byId, resolvedGlossary
end

local function labelForDoc(doc: { [string]: any }, rootDoc: { [string]: any }, rootLabel: string): string
	if doc == rootDoc then
		return rootLabel
	end
	if typeof(doc["$id"]) == "string" and doc["$id"] ~= "" then
		return doc["$id"] :: string
	end
	return "schema"
end

local function resolveRef(
	ref: string,
	currentDoc: { [string]: any },
	byId: SchemaMap,
	rootDoc: { [string]: any },
	rootLabel: string
): (Resolved?, string?)
	local hashAt = string.find(ref, "#", 1, true)
	local uriPart = if hashAt then string.sub(ref, 1, hashAt - 1) else ref
	local fragment = if hashAt then string.sub(ref, hashAt + 1) else ""

	local targetDoc: { [string]: any }? = nil
	if uriPart == "" then
		targetDoc = currentDoc
	else
		local baseId = if typeof(currentDoc["$id"]) == "string" then currentDoc["$id"] :: string else nil
		local resolved = resolveUri(baseId, uriPart)
		if not resolved then
			return nil, `cannot resolve "$ref" "{ref}" (relative reference requires a "$id" base URI)`
		end
		if baseId and resolved == baseId then
			targetDoc = currentDoc
		elseif byId[resolved] ~= nil then
			targetDoc = byId[resolved]
		else
			return nil, `cannot resolve "$ref" "{ref}" (schema "{resolved}" was not found)`
		end
	end

	local target, err = followPointer(targetDoc :: { [string]: any }, fragment)
	if err then
		return nil, `cannot resolve "$ref" "{ref}": {err}`
	end
	if not isObjectTable(target) then
		return nil, `"$ref" "{ref}" does not point to a schema object`
	end
	local docLabel = labelForDoc(targetDoc :: { [string]: any }, rootDoc, rootLabel)
	local ptrLabel = if fragment == "" then docLabel else `{docLabel}#{fragment}`
	return { schema = target :: { [string]: any }, doc = targetDoc :: { [string]: any }, path = ptrLabel }, nil
end

type CompileState = {
	errors: { string },
	patterns: { [string]: regex.Matcher },
	glossary: { [string]: any }?,
	byId: SchemaMap,
	rootDoc: { [string]: any },
	rootLabel: string,
	seen: { [any]: boolean },
	published: boolean,
}

local function addSchemaError(state: CompileState, path: string, message: string)
	table.insert(state.errors, `schema error at {path}: {message}`)
end

local function checkIdConvention(state: CompileState, id: string, path: string, expectedPath: string?)
	if string.sub(id, 1, #checker.ID_PREFIX) ~= checker.ID_PREFIX then
		addSchemaError(state, path, `"$id" "{id}" must start with "{checker.ID_PREFIX}"`)
		return
	end
	local rel = string.sub(id, #checker.ID_PREFIX + 1)
	if not string.match(rel, "^[a-z0-9][a-z0-9/%.%-_]*%.json$") or string.find(rel, "//", 1, true) or string.find(rel, "..", 1, true) then
		addSchemaError(state, path, `"$id" "{id}" must be "{checker.ID_PREFIX}<relative-path>.json" using lowercase ASCII`)
	end
	local lower = string.lower(id)
	if string.find(lower, "%f[%w]limen%f[^%w]") then
		addSchemaError(state, path, `"$id" "{id}" must not contain the framework's name`)
	end
	if expectedPath then
		local normalized = string.gsub(expectedPath, "\\", "/")
		local expectedId = checker.ID_PREFIX .. normalized
		if id ~= expectedId then
			addSchemaError(state, path, `"$id" is "{id}", expected "{expectedId}" for schemas/{normalized}`)
		end
	end
end

local function getMatcher(pattern: string, patterns: { [string]: regex.Matcher }): regex.Matcher
	local matcher = patterns[pattern]
	if not matcher then
		matcher = regex.compile(pattern) :: regex.Matcher
		patterns[pattern] = matcher
	end
	return matcher
end

local function tagBranch(issue: string, branch: string): string
	local prefix, inner = string.match(issue, "^(.-) %(in ([^%)]+)%)$")
	if prefix and inner then
		return `{prefix} (in {branch}/{inner})`
	end
	return `{issue} (in {branch})`
end

local function typeEmptyKind(declared: unknown): EmptyKind?
	if declared == nil then
		return nil
	end
	local allowsArray = typeAllows(declared, "array")
	local allowsObject = typeAllows(declared, "object")
	if allowsArray and not allowsObject then
		return "array"
	elseif allowsObject and not allowsArray then
		return "object"
	end
	return nil
end

local function collectSettledTypes(
	node: { [string]: any },
	doc: { [string]: any },
	ctx: CheckContext,
	flags: { array: boolean, object: boolean },
	visited: { [any]: boolean }
)
	if visited[node] then
		return
	end
	visited[node] = true
	local direct = typeEmptyKind(node.type)
	if direct == "array" then
		flags.array = true
	elseif direct == "object" then
		flags.object = true
	end
	if typeof(node["$ref"]) == "string" then
		local resolved = resolveRef(node["$ref"], doc, ctx.byId, ctx.rootDoc, ctx.rootLabel)
		if resolved then
			collectSettledTypes(resolved.schema, resolved.doc, ctx, flags, visited)
		end
	end
	if typeof(node.allOf) == "table" then
		for _, branch in node.allOf :: { unknown } do
			if typeof(branch) == "table" then
				collectSettledTypes(branch :: { [string]: any }, doc, ctx, flags, visited)
			end
		end
	end
end

local function inferEmptyKind(node: { [string]: any }, doc: { [string]: any }, ctx: CheckContext): EmptyKind?
	local direct = typeEmptyKind(node.type)
	if direct then
		return direct
	end
	local flags = { array = false, object = false }
	collectSettledTypes(node, doc, ctx, flags, {})
	if flags.array and not flags.object then
		return "array"
	elseif flags.object and not flags.array then
		return "object"
	end
	return nil
end

local function checkValue(
	node: { [string]: any },
	doc: { [string]: any },
	value: unknown,
	path: string,
	issues: { string },
	ctx: CheckContext,
	emptyKind: EmptyKind?
)
	local function checkSubschema(
		sub: unknown,
		subDoc: { [string]: any },
		subValue: unknown,
		subPath: string,
		subIssues: { string },
		subEmptyKind: EmptyKind?
	)
		if sub == true then
			return
		elseif sub == false then
			table.insert(subIssues, `{subPath}: is not allowed`)
			return
		elseif typeof(sub) == "table" then
			checkValue(sub :: { [string]: any }, subDoc, subValue, subPath, subIssues, ctx, subEmptyKind)
		end
	end

	local function runBody()
		local isEmptyTable = typeof(value) == "table" and tableShape(value :: { [unknown]: unknown }) == "empty"
		local currentEmptyKind = emptyKind
		if currentEmptyKind == nil and isEmptyTable then
			currentEmptyKind = inferEmptyKind(node, doc, ctx)
		end

		if typeof(node["$ref"]) == "string" then
			local resolved = resolveRef(node["$ref"], doc, ctx.byId, ctx.rootDoc, ctx.rootLabel)
			if resolved then
				checkValue(resolved.schema, resolved.doc, value, path, issues, ctx, currentEmptyKind)
			end
		end

		local want = node.type
		if want ~= nil then
			local ok = false
			if typeof(want) == "string" then
				ok = matchesType(want, value, emptyKind)
			elseif typeof(want) == "table" then
				for _, candidate in want :: { string } do
					if matchesType(candidate, value, emptyKind) then
						ok = true
						break
					end
				end
			end
			if not ok then
				local expected = if typeof(want) == "table" then table.concat(want :: { string }, " or ") else tostring(want)
				table.insert(issues, `{path}: expected {expected}, got {kindOf(value, emptyKind)}`)
				return
			end
		end

		if node.const ~= nil and not jsonEqual(value, node.const) then
			table.insert(issues, `{path}: expected {formatValue(node.const)}, got {formatValue(value)}`)
		end

		if node.enum ~= nil then
			local matched = false
			local formatted = {}
			for _, candidate in node.enum :: { unknown } do
				table.insert(formatted, formatValue(candidate))
				if jsonEqual(value, candidate) then
					matched = true
				end
			end
			if not matched then
				table.insert(issues, `{path}: must be one of {table.concat(formatted, ", ")}, got {formatValue(value)}`)
			end
		end

		if typeof(value) == "string" then
			local text = value :: string
			if node.minLength ~= nil or node.maxLength ~= nil then
				local length = utf8.len(text)
				if length == nil then
					table.insert(issues, `{path}: is not valid UTF-8`)
				else
					if node.minLength ~= nil and length < node.minLength then
						table.insert(issues, `{path}: {length} characters, fewer than the {node.minLength} required`)
					end
					if node.maxLength ~= nil and length > node.maxLength then
						table.insert(issues, `{path}: {length} characters, more than the {node.maxLength} allowed`)
					end
				end
			end
			if node.pattern ~= nil then
				local matcher = getMatcher(node.pattern, ctx.patterns)
				if not matcher(text) then
					table.insert(issues, `{path}: does not match pattern "{node.pattern}"`)
				end
			end
		elseif typeof(value) == "number" then
			if
				node.minimum ~= nil
				or node.maximum ~= nil
				or node.exclusiveMinimum ~= nil
				or node.exclusiveMaximum ~= nil
			then
				if not isFiniteNumber(value) then
					table.insert(issues, `{path}: expected a finite number, got {kindOf(value)}`)
				else
					local num = value :: number
					if node.minimum ~= nil and num < node.minimum then
						table.insert(issues, `{path}: {num} is less than minimum {node.minimum}`)
					end
					if node.maximum ~= nil and num > node.maximum then
						table.insert(issues, `{path}: {num} is greater than maximum {node.maximum}`)
					end
					if node.exclusiveMinimum ~= nil and num <= node.exclusiveMinimum then
						table.insert(issues, `{path}: {num} must be greater than {node.exclusiveMinimum}`)
					end
					if node.exclusiveMaximum ~= nil and num >= node.exclusiveMaximum then
						table.insert(issues, `{path}: {num} must be less than {node.exclusiveMaximum}`)
					end
				end
			end
		elseif typeof(value) == "table" then
			local tbl = value :: { [unknown]: unknown }
			local shape = tableShape(tbl)
			local asArray = shape == "array" or (shape == "empty" and currentEmptyKind ~= "object")
			local asObject = shape == "object" or (shape == "empty" and currentEmptyKind ~= "array")

			if asArray then
				local items = tbl :: { unknown }
				if node.minItems ~= nil and #items < node.minItems then
					table.insert(issues, `{path}: {#items} item(s), fewer than {node.minItems}`)
				end
				if node.maxItems ~= nil and #items > node.maxItems then
					table.insert(issues, `{path}: {#items} item(s), more than {node.maxItems}`)
				end
				if node.uniqueItems == true then
					for i = 2, #items do
						for j = 1, i - 1 do
							if jsonEqual(items[i], items[j]) then
								table.insert(issues, `{path}[{i}]: duplicates {path}[{j}] ({formatValue(items[i])})`)
								break
							end
						end
					end
				end
				if node.items == false and #items > 0 then
					table.insert(issues, `{path}[1]: no items are allowed`)
				elseif typeof(node.items) == "table" then
					for index, item in items do
						checkValue(node.items :: { [string]: any }, doc, item, `{path}[{index}]`, issues, ctx, nil)
					end
				end
			end

			if asObject then
				local fields = tbl :: { [string]: unknown }
				local fieldNames = sortedKeys(fields)
				local propCount = #fieldNames
				if node.minProperties ~= nil and propCount < node.minProperties then
					local unit = if propCount == 1 then "property" else "properties"
					table.insert(issues, `{path}: {propCount} {unit}, fewer than {node.minProperties}`)
				end
				if node.maxProperties ~= nil and propCount > node.maxProperties then
					local unit = if propCount == 1 then "property" else "properties"
					table.insert(issues, `{path}: {propCount} {unit}, more than {node.maxProperties}`)
				end
				for _, name in (node.required or {}) :: { string } do
					if fields[name] == nil then
						table.insert(issues, `{path}.{name}: is required`)
					end
				end
				if node.propertyNames ~= nil then
					for _, name in fieldNames do
						checkSubschema(node.propertyNames, doc, name, `{path}.{name} (property name)`, issues, nil)
					end
				end
				local properties = (node.properties or {}) :: { [string]: any }
				local patternProps = node.patternProperties :: { [string]: unknown }?
				local patternKeys = if patternProps then sortedKeys(patternProps) else nil
				for _, name in fieldNames do
					local matchedProp = false
					if properties[name] ~= nil then
						matchedProp = true
						checkSubschema(properties[name], doc, fields[name], `{path}.{name}`, issues, nil)
					end
					if patternProps and patternKeys then
						for _, pat in patternKeys do
							if getMatcher(pat, ctx.patterns)(name) then
								matchedProp = true
								checkSubschema(patternProps[pat], doc, fields[name], `{path}.{name}`, issues, nil)
							end
						end
					end
					if not matchedProp then
						if node.additionalProperties == false then
							table.insert(issues, `{path}.{name}: is not allowed`)
						elseif typeof(node.additionalProperties) == "table" then
							checkValue(node.additionalProperties :: { [string]: any }, doc, fields[name], `{path}.{name}`, issues, ctx, nil)
						end
					end
				end
			end
		end

		if node.allOf ~= nil then
			local allOfEmptyKind = currentEmptyKind
			for index, branch in node.allOf :: { unknown } do
				local branchIssues: { string } = {}
				checkSubschema(branch, doc, value, path, branchIssues, allOfEmptyKind)
				if #branchIssues == 0 then
					if allOfEmptyKind == nil and isEmptyTable and typeof(branch) == "table" then
						allOfEmptyKind = inferEmptyKind(branch :: { [string]: any }, doc, ctx)
					end
				else
					local label = `allOf[{index}]`
					for _, issue in branchIssues do
						table.insert(issues, tagBranch(issue, label))
					end
				end
			end
		end

		if node.anyOf ~= nil then
			local branches = node.anyOf :: { unknown }
			local matchedAny = false
			local perBranch: { { string } } = {}
			for index, branch in branches do
				local branchIssues: { string } = {}
				checkSubschema(branch, doc, value, path, branchIssues, currentEmptyKind)
				if #branchIssues == 0 then
					matchedAny = true
					break
				end
				perBranch[index] = branchIssues
			end
			if not matchedAny then
				table.insert(issues, `{path}: matched 0 of {#branches} anyOf branches`)
				for index, branchIssues in perBranch do
					local label = `anyOf[{index}]`
					for _, issue in branchIssues do
						table.insert(issues, tagBranch(issue, label))
					end
				end
			end
		end

		if node.oneOf ~= nil then
			local branches = node.oneOf :: { unknown }
			local matchedNames: { string } = {}
			local perBranch: { { string } } = {}
			for index, branch in branches do
				local branchIssues: { string } = {}
				checkSubschema(branch, doc, value, path, branchIssues, currentEmptyKind)
				if #branchIssues == 0 then
					table.insert(matchedNames, `oneOf[{index}]`)
				else
					perBranch[index] = branchIssues
				end
			end
			if #matchedNames == 0 then
				table.insert(issues, `{path}: matched 0 of {#branches} oneOf branches (expected 1)`)
				for index = 1, #branches do
					local branchIssues = perBranch[index]
					if branchIssues then
						local label = `oneOf[{index}]`
						for _, issue in branchIssues do
							table.insert(issues, tagBranch(issue, label))
						end
					end
				end
			elseif #matchedNames > 1 then
				table.insert(
					issues,
					`{path}: matched {#matchedNames} of {#branches} oneOf branches (expected 1: matched {table.concat(matchedNames, ", ")})`
				)
			end
		end

		if node["not"] ~= nil then
			local notIssues: { string } = {}
			checkSubschema(node["not"], doc, value, path, notIssues, currentEmptyKind)
			if #notIssues == 0 then
				table.insert(issues, `{path}: must not match "not" schema`)
			end
		end

		if node["if"] ~= nil then
			local ifIssues: { string } = {}
			checkSubschema(node["if"], doc, value, path, ifIssues, currentEmptyKind)
			if #ifIssues == 0 then
				if node["then"] ~= nil then
					local thenEmptyKind = currentEmptyKind
					if thenEmptyKind == nil and isEmptyTable and typeof(node["if"]) == "table" then
						thenEmptyKind = inferEmptyKind(node["if"] :: { [string]: any }, doc, ctx)
					end
					local thenIssues: { string } = {}
					checkSubschema(node["then"], doc, value, path, thenIssues, thenEmptyKind)
					for _, issue in thenIssues do
						table.insert(issues, tagBranch(issue, "then"))
					end
				end
			elseif node["else"] ~= nil then
				local elseIssues: { string } = {}
				checkSubschema(node["else"], doc, value, path, elseIssues, currentEmptyKind)
				for _, issue in elseIssues do
					table.insert(issues, tagBranch(issue, "else"))
				end
			end
		end
	end

	if typeof(value) == "table" then
		local seenNodes = ctx.active[value]
		if seenNodes and seenNodes[node] then
			return
		end
		if not seenNodes then
			seenNodes = {}
			ctx.active[value] = seenNodes
		end
		seenNodes[node] = true
		runBody()
		seenNodes[node] = nil
		if next(seenNodes) == nil then
			ctx.active[value] = nil
		end
		return
	end
	runBody()
end

-- Detects cycles across $ref and composition keywords that never descend into a property or item.
local function hasNonConsumingCycle(
	startNode: { [string]: any },
	startDoc: { [string]: any },
	state: CompileState
): boolean
	local active: { [any]: boolean } = {}
	local safe: { [any]: boolean } = {}

	local function visit(node: { [string]: any }, doc: { [string]: any }): boolean
		if active[node] then
			return true
		end
		if safe[node] then
			return false
		end
		active[node] = true

		local ref = node["$ref"]
		if typeof(ref) == "string" and ref ~= "" then
			local resolved = resolveRef(ref, doc, state.byId, state.rootDoc, state.rootLabel)
			if resolved and visit(resolved.schema, resolved.doc) then
				return true
			end
		end
		for _, listKey in { "allOf", "anyOf", "oneOf" } do
			local list = node[listKey]
			if isArrayTable(list) then
				for _, branch in list :: { unknown } do
					if isObjectTable(branch) and visit(branch :: { [string]: any }, doc) then
						return true
					end
				end
			end
		end
		for _, subKey in { "not", "if", "then", "else" } do
			local sub = node[subKey]
			if isObjectTable(sub) and visit(sub :: { [string]: any }, doc) then
				return true
			end
		end

		active[node] = nil
		safe[node] = true
		return false
	end

	return visit(startNode, startDoc)
end

local function validateNode(state: CompileState, node: unknown, doc: { [string]: any }, path: string, isRoot: boolean)
	local function validateSubschema(sub: unknown, subPath: string)
		if typeof(sub) == "boolean" then
			return
		end
		if isObjectTable(sub) then
			validateNode(state, sub, doc, subPath, false)
		else
			addSchemaError(state, subPath, `expected a boolean or schema object, got {kindOf(sub)}`)
		end
	end

	if not isObjectTable(node) then
		addSchemaError(state, path, `expected a schema object, got {kindOf(node)}`)
		return
	end
	local tbl = node :: { [string]: any }
	if state.seen[tbl] then
		return
	end
	state.seen[tbl] = true

	for _, key in sortedKeys(tbl) do
		if not SUBSCHEMA_KEYWORDS[key] then
			if ROOT_ONLY_KEYWORDS[key] then
				if not isRoot then
					addSchemaError(state, path, `keyword "{key}" is only allowed at the schema root`)
				end
			else
				addSchemaError(state, path, `unsupported keyword "{key}"`)
			end
		end
	end

	if isRoot then
		if tbl["$schema"] ~= nil then
			if tbl["$schema"] ~= checker.DRAFT then
				addSchemaError(state, `{path}.$schema`, `expected "{checker.DRAFT}", got {formatValue(tbl["$schema"])}`)
			end
		end
		if tbl["$id"] ~= nil then
			if typeof(tbl["$id"]) ~= "string" or tbl["$id"] == "" then
				addSchemaError(state, `{path}.$id`, `expected a non-empty string, got {kindOf(tbl["$id"])}`)
			elseif string.find(tbl["$id"], "#", 1, true) then
				addSchemaError(state, `{path}.$id`, `"$id" must not contain a "#" fragment`)
			end
		end
		if tbl.version ~= nil then
			if typeof(tbl.version) ~= "string" or not string.match(tbl.version, "^%d+%.%d+%.%d+$") then
				addSchemaError(state, `{path}.version`, `expected major.minor.patch version string, got {formatValue(tbl.version)}`)
			end
		end
		if tbl.layer ~= nil then
			if typeof(tbl.layer) ~= "string" or tbl.layer == "" then
				addSchemaError(state, `{path}.layer`, `expected a layer name string, got {formatValue(tbl.layer)}`)
			elseif state.glossary then
				local defs = state.glossary["$defs"]
				local layerDef = if typeof(defs) == "table" then defs.layer else nil
				if not isObjectTable(layerDef) then
					addSchemaError(state, `{path}.layer`, `glossary does not define "$defs.layer"`)
				else
					local before = #state.errors
					validateNode(state, layerDef, state.glossary, `{checker.GLOSSARY_ID}#/$defs/layer`, false)
					if #state.errors == before then
						local layerIssues: { string } = {}
						local layerCtx: CheckContext = {
							patterns = state.patterns,
							byId = state.byId,
							rootDoc = state.rootDoc,
							rootLabel = state.rootLabel,
							active = {},
						}
						checkValue(layerDef :: { [string]: any }, state.glossary, tbl.layer, `{path}.layer`, layerIssues, layerCtx, nil)
						for _, issue in layerIssues do
							addSchemaError(state, `{path}.layer`, `invalid layer ({issue})`)
						end
					end
				end
			end
		end
	end

	if tbl.title ~= nil and typeof(tbl.title) ~= "string" then
		addSchemaError(state, `{path}.title`, `expected a string, got {kindOf(tbl.title)}`)
	end
	if tbl.description ~= nil and typeof(tbl.description) ~= "string" then
		addSchemaError(state, `{path}.description`, `expected a string, got {kindOf(tbl.description)}`)
	end

	if tbl.type ~= nil then
		if typeof(tbl.type) == "string" then
			if not VALID_TYPES[tbl.type] then
				addSchemaError(state, `{path}.type`, `unsupported type "{tbl.type}"`)
			end
		elseif isArrayTable(tbl.type) and #(tbl.type :: { unknown }) > 0 then
			local seenTypes: { [string]: boolean } = {}
			for index, item in tbl.type :: { unknown } do
				if typeof(item) ~= "string" or not VALID_TYPES[item] then
					addSchemaError(state, `{path}.type[{index}]`, `unsupported type {formatValue(item)}`)
				elseif seenTypes[item] then
					addSchemaError(state, `{path}.type[{index}]`, `duplicate type "{item}"`)
				else
					seenTypes[item] = true
				end
			end
		else
			addSchemaError(state, `{path}.type`, `expected a type name or non-empty list of type names, got {kindOf(tbl.type)}`)
		end
	end

	if tbl.required ~= nil then
		if not isArrayTable(tbl.required) then
			addSchemaError(state, `{path}.required`, `expected an array of strings, got {kindOf(tbl.required)}`)
		else
			for index, item in tbl.required :: { unknown } do
				if typeof(item) ~= "string" then
					addSchemaError(state, `{path}.required[{index}]`, `expected a string, got {kindOf(item)}`)
				end
			end
		end
	end

	for _, name in { "minItems", "maxItems", "minLength", "maxLength", "minProperties", "maxProperties" } do
		if tbl[name] ~= nil and not isNonNegativeInt(tbl[name]) then
			addSchemaError(state, `{path}.{name}`, `expected a non-negative integer, got {formatValue(tbl[name])}`)
		end
	end

	for _, name in { "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum" } do
		if tbl[name] ~= nil and not isFiniteNumber(tbl[name]) then
			addSchemaError(state, `{path}.{name}`, `expected a finite number, got {formatValue(tbl[name])}`)
		end
	end

	if tbl.uniqueItems ~= nil and typeof(tbl.uniqueItems) ~= "boolean" then
		addSchemaError(state, `{path}.uniqueItems`, `expected a boolean, got {kindOf(tbl.uniqueItems)}`)
	end

	if tbl.enum ~= nil then
		if not isArrayTable(tbl.enum) or #(tbl.enum :: { unknown }) == 0 then
			addSchemaError(state, `{path}.enum`, `expected a non-empty array, got {kindOf(tbl.enum)}`)
		end
	end

	if tbl.pattern ~= nil then
		if typeof(tbl.pattern) ~= "string" then
			addSchemaError(state, `{path}.pattern`, `expected a string, got {kindOf(tbl.pattern)}`)
		elseif not state.patterns[tbl.pattern] then
			local matcher, err = regex.compile(tbl.pattern)
			if err or not matcher then
				addSchemaError(state, `{path}.pattern`, err or `unsupported pattern "{tbl.pattern}"`)
			else
				state.patterns[tbl.pattern] = matcher
			end
		end
	end

	if tbl.properties ~= nil then
		if not isObjectTable(tbl.properties) then
			addSchemaError(state, `{path}.properties`, `expected an object of subschemas, got {kindOf(tbl.properties)}`)
		else
			local props = tbl.properties :: { [string]: unknown }
			for _, key in sortedKeys(props) do
				validateNode(state, props[key], doc, `{path}.properties.{key}`, false)
			end
		end
	end

	if tbl.patternProperties ~= nil then
		if not isObjectTable(tbl.patternProperties) then
			addSchemaError(state, `{path}.patternProperties`, `expected an object of pattern subschemas, got {kindOf(tbl.patternProperties)}`)
		else
			local patternProps = tbl.patternProperties :: { [string]: unknown }
			for _, pat in sortedKeys(patternProps) do
				local patPath = `{path}.patternProperties[{formatValue(pat)}]`
				if not state.patterns[pat] then
					local matcher, err = regex.compile(pat)
					if err or not matcher then
						addSchemaError(state, patPath, err or `unsupported pattern "{pat}"`)
					else
						state.patterns[pat] = matcher
					end
				end
				validateSubschema(patternProps[pat], patPath)
			end
		end
	end

	if tbl.propertyNames ~= nil then
		validateSubschema(tbl.propertyNames, `{path}.propertyNames`)
	end

	if tbl.additionalProperties ~= nil then
		validateSubschema(tbl.additionalProperties, `{path}.additionalProperties`)
	end

	if tbl.items ~= nil then
		validateSubschema(tbl.items, `{path}.items`)
	end

	for _, listKey in { "allOf", "anyOf", "oneOf" } do
		local list = tbl[listKey]
		if list ~= nil then
			if not isArrayTable(list) or #(list :: { unknown }) == 0 then
				addSchemaError(state, `{path}.{listKey}`, `expected a non-empty array of subschemas, got {kindOf(list)}`)
			else
				for index, branch in list :: { unknown } do
					validateSubschema(branch, `{path}.{listKey}[{index}]`)
				end
			end
		end
	end

	if tbl["not"] ~= nil then
		validateSubschema(tbl["not"], `{path}.not`)
	end

	if tbl["if"] ~= nil then
		validateSubschema(tbl["if"], `{path}.if`)
		if tbl["then"] == nil and tbl["else"] == nil then
			addSchemaError(state, `{path}.if`, '"if" requires a sibling "then" or "else"')
		end
	end
	if tbl["then"] ~= nil then
		validateSubschema(tbl["then"], `{path}.then`)
		if tbl["if"] == nil then
			addSchemaError(state, `{path}.then`, '"then" requires a sibling "if"')
		end
	end
	if tbl["else"] ~= nil then
		validateSubschema(tbl["else"], `{path}.else`)
		if tbl["if"] == nil then
			addSchemaError(state, `{path}.else`, '"else" requires a sibling "if"')
		end
	end

	if tbl["$defs"] ~= nil then
		if not isObjectTable(tbl["$defs"]) then
			addSchemaError(state, `{path}.$defs`, `expected an object of subschemas, got {kindOf(tbl["$defs"])}`)
		else
			local defs = tbl["$defs"] :: { [string]: unknown }
			local docIsGlossary = doc == state.glossary and doc["$id"] == checker.GLOSSARY_ID
			for _, key in sortedKeys(defs) do
				if state.published and not docIsGlossary and RESERVED_DEFS[string.lower(key)] then
					addSchemaError(state, `{path}.$defs.{key}`, `term "{key}" is defined once in schemas/glossary.json; reference it with "$ref" instead of redefining it`)
				end
				validateNode(state, defs[key], doc, `{path}.$defs.{key}`, false)
			end
		end
	end

	if tbl["$ref"] ~= nil then
		if typeof(tbl["$ref"]) ~= "string" or tbl["$ref"] == "" then
			addSchemaError(state, `{path}.$ref`, `expected a non-empty reference string, got {kindOf(tbl["$ref"])}`)
		else
			local resolved, err = resolveRef(tbl["$ref"], doc, state.byId, state.rootDoc, state.rootLabel)
			if err or not resolved then
				addSchemaError(state, `{path}.$ref`, err or `unresolved "$ref" "{tbl["$ref"]}"`)
			else
				if hasNonConsumingCycle(tbl, doc, state) then
					addSchemaError(state, `{path}.$ref`, `cyclic "$ref" "{tbl["$ref"]}"`)
				end
				validateNode(state, resolved.schema, resolved.doc, resolved.path, resolved.schema == resolved.doc)
			end
		end
	end
end

local function compileSchema(schema: unknown, options: Options?): ({ string }, { [string]: regex.Matcher }, SchemaMap)
	local opts = options or {} :: Options
	local root = opts.schemaRoot or "schema"
	local published = opts.published == true
	local isGlossary = typeof(schema) == "table"
		and (schema :: any)["$id"] == checker.GLOSSARY_ID
		and (opts.path == nil or opts.path == "glossary.json")
	local docArg: { [string]: any }? = if isObjectTable(schema) then schema :: { [string]: any } else nil
	local initialGlossary = opts.glossary
	if isGlossary and initialGlossary == nil and docArg ~= nil then
		initialGlossary = docArg
	end
	local byId, glossary = indexSchemas(docArg, initialGlossary, opts.schemas)

	local state: CompileState = {
		errors = {},
		patterns = {},
		glossary = glossary,
		byId = byId,
		rootDoc = docArg or {},
		rootLabel = root,
		seen = {},
		published = published,
	}

	if not docArg then
		addSchemaError(state, root, `expected a schema object, got {kindOf(schema)}`)
		return state.errors, state.patterns, byId
	end

	local doc = docArg
	validateNode(state, doc, doc, root, true)

	if published then
		if doc["$schema"] == nil then
			addSchemaError(state, `{root}.$schema`, `is required; published schemas must declare "{checker.DRAFT}"`)
		end
		if doc["$id"] == nil then
			addSchemaError(state, `{root}.$id`, "is required on every published schema")
		elseif typeof(doc["$id"]) == "string" then
			checkIdConvention(state, doc["$id"], `{root}.$id`, opts.path)
		end
		if doc.version == nil then
			addSchemaError(state, `{root}.version`, "is required on every published schema")
		end
		if doc.layer == nil then
			addSchemaError(state, `{root}.layer`, "is required on every published schema")
		elseif glossary == nil then
			addSchemaError(state, `{root}.layer`, "cannot be checked without schemas/glossary.json")
		end
	end

	return state.errors, state.patterns, byId
end

-- Validates a schema document itself. Returns schema errors (empty when valid).
function checker.validateSchema(schema: unknown, options: Options?): { string }
	local errors = compileSchema(schema, options)
	return errors
end

-- Validates a published schema under schemas/ against the conventions and glossary.
function checker.validatePublished(
	schema: unknown,
	glossary: { [string]: any },
	relPath: string?,
	schemas: SchemaMap?
): { string }
	return checker.validateSchema(schema, {
		glossary = glossary,
		schemas = schemas,
		published = true,
		path = relPath,
		schemaRoot = if relPath then `schemas/{relPath}` else "schema",
	})
end

-- Validates schemas/glossary.json itself, ensuring it defines socket, plug, seat,
-- pack, and the set of layers a schema may declare.
function checker.validateGlossary(glossary: unknown): { string }
	if not isObjectTable(glossary) then
		return { `schema error at schemas/glossary.json: expected a schema object, got {kindOf(glossary)}` }
	end
	local doc = glossary :: { [string]: any }
	local errors = checker.validateSchema(doc, {
		glossary = doc,
		published = true,
		path = "glossary.json",
		schemaRoot = "schemas/glossary.json",
	})
	local defs = doc["$defs"]
	if not isObjectTable(defs) then
		table.insert(errors, 'schema error at schemas/glossary.json.$defs: glossary must define "$defs"')
		return errors
	end
	local defsMap = defs :: { [string]: any }
	for _, term in GLOSSARY_TERMS do
		if defsMap[term] == nil then
			table.insert(errors, `schema error at schemas/glossary.json.$defs.{term}: glossary must define "{term}"`)
		end
	end
	if defsMap.layer == nil then
		table.insert(errors, 'schema error at schemas/glossary.json.$defs.layer: glossary must define "layer"')
	elseif typeof(defsMap.layer) ~= "table" or not isArrayTable(defsMap.layer.enum) or #defsMap.layer.enum == 0 then
		table.insert(errors, 'schema error at schemas/glossary.json.$defs.layer: must declare the allowed layers with "enum"')
	end
	return errors
end

-- Checks `value` against `schema`.
-- Returns `(nil, schemaErrors)` if the schema itself is refused, or
-- `(valueIssues, {})` when the schema is accepted.
function checker.check(schema: unknown, value: unknown, options: Options?): ({ string }?, { string })
	local schemaErrors, patterns, byId = compileSchema(schema, options)
	if #schemaErrors > 0 then
		return nil, schemaErrors
	end
	local opts = options or {} :: Options
	local issues: { string } = {}
	local doc = schema :: { [string]: any }
	local ctx: CheckContext = {
		patterns = patterns,
		byId = byId,
		rootDoc = doc,
		rootLabel = opts.schemaRoot or "schema",
		active = {},
	}
	checkValue(doc, doc, value, opts.root or "value", issues, ctx, nil)
	return issues, {}
end

return table.freeze(checker)
