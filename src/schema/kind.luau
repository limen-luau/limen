--!strict
-- Document kind helpers: parsing qualified kind references, comparing semantic
-- versions, auditing a kind's front matter schema and section list, and
-- checking that a specialized kind neither removes fields/sections nor widens
-- any schema constraint of its base kind. Pure Luau.

local checker = require("./checker")
local packid = require("./packid")
local types = require("./types")

local kind = {}

local ALL_TYPES: { [string]: boolean } = {
	object = true,
	array = true,
	string = true,
	number = true,
	integer = true,
	boolean = true,
	null = true,
}

local function sortedKeys(map: { [string]: any }): { string }
	local keys: { string } = {}
	for key in map do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
end

-- Splits `<pack>/<kind>` or `@<library>/<pack>/<kind>` into pack id and kind
-- id, or nil when malformed.
function kind.parseQualified(name: string): (string?, string?)
	if string.sub(name, 1, 1) == "@" then
		local lib, pack, id = string.match(name, "^@([^/@]+)/([^/@]+)/([^/@]+)$")
		if
			not lib
			or not pack
			or not id
			or lib == packid.RESERVED_LIBRARY
			or not packid.isId(lib)
			or not packid.isId(pack)
			or not packid.isId(id)
		then
			return nil, nil
		end
		return `@{lib}/{pack}`, id
	end
	local pack, id = string.match(name, "^([^/@]+)/([^/@]+)$")
	if not pack or not id or not packid.isId(pack) or not packid.isId(id) then
		return nil, nil
	end
	return pack, id
end

-- Splits `<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>` into
-- pack id, kind id, and version, or nil when malformed.
function kind.parseRef(ref: string): (string?, string?, string?)
	local qualified, ver = string.match(ref, "^(.+)@([^@]+)$")
	if not qualified or not ver or not packid.isVersion(ver) then
		return nil, nil, nil
	end
	local pack, id = kind.parseQualified(qualified)
	if not pack or not id then
		return nil, nil, nil
	end
	return pack, id, ver
end

-- Compares two `major.minor.patch` versions: -1 if a < b, 0 if equal, 1 if a > b.
function kind.compareVersion(a: string, b: string): number
	local a1, a2, a3 = string.match(a, "^(%d+)%.(%d+)%.(%d+)$")
	local b1, b2, b3 = string.match(b, "^(%d+)%.(%d+)%.(%d+)$")
	local pa = { tonumber(a1) or 0, tonumber(a2) or 0, tonumber(a3) or 0 }
	local pb = { tonumber(b1) or 0, tonumber(b2) or 0, tonumber(b3) or 0 }
	for i = 1, 3 do
		if pa[i] < pb[i] then
			return -1
		elseif pa[i] > pb[i] then
			return 1
		end
	end
	return 0
end

local function tableShape(value: { [unknown]: unknown }): string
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

local function followLocalPointer(doc: { [string]: any }, ref: string): { [string]: any }?
	if ref == "#" or ref == "" then
		return doc
	end
	if string.sub(ref, 1, 2) ~= "#/" then
		return nil
	end
	local current: unknown = doc
	local rest = string.sub(ref, 3)
	for segment in string.gmatch(rest .. "/", "([^/]*)/") do
		if typeof(current) ~= "table" then
			return nil
		end
		local unslashed = string.gsub(segment, "~1", "/")
		local key = string.gsub(unslashed, "~0", "~")
		local tbl = current :: { [any]: unknown }
		local nextVal = tbl[key]
		if nextVal == nil and string.match(key, "^%d+$") then
			nextVal = tbl[(tonumber(key) :: number) + 1]
		end
		if nextVal == nil then
			return nil
		end
		current = nextVal
	end
	return if typeof(current) == "table" then current :: { [string]: any } else nil
end

-- Dereferences a local `$ref`, merging sibling keywords over the target so
-- narrowing checks see the effective constraints on one node.
local function deref(node: unknown, doc: { [string]: any }, depth: number?): unknown
	local level = depth or 0
	if typeof(node) ~= "table" or level > 16 then
		return node
	end
	local tbl = node :: { [string]: any }
	local ref = tbl["$ref"]
	if typeof(ref) ~= "string" then
		return tbl
	end
	local target = followLocalPointer(doc, ref)
	if not target then
		return tbl
	end
	local resolved = deref(target, doc, level + 1)
	if typeof(resolved) ~= "table" then
		return tbl
	end
	local merged: { [string]: any } = {}
	for k, v in resolved :: { [string]: any } do
		if k ~= "$defs" then
			merged[k] = v
		end
	end
	for k, v in tbl do
		if k ~= "$ref" and k ~= "$defs" then
			merged[k] = v
		end
	end
	return merged
end

local function schemaAllowsObject(node: { [string]: any }): boolean
	local declared = node.type
	if declared == nil then
		return true
	end
	if typeof(declared) == "string" then
		return declared == "object"
	end
	if typeof(declared) == "table" then
		for _, item in declared :: { unknown } do
			if item == "object" then
				return true
			end
		end
		return false
	end
	return false
end

-- Audits a validated kind definition beyond its structural JSON shape: the
-- front matter JSON Schema must pass the checker and allow objects, and
-- section headings must be unique.
function kind.check(def: types.Kind, path: string?): { string }
	local root = path or "kind"
	local issues: { string } = {}
	local schemaErrors = checker.validateSchema(def.schema, { schemaRoot = `{root}.schema` })
	for _, err in schemaErrors do
		table.insert(issues, err)
	end
	if #schemaErrors == 0 then
		local resolved = deref(def.schema, def.schema)
		if typeof(resolved) == "table" and not schemaAllowsObject(resolved :: { [string]: any }) then
			table.insert(issues, `{root}.schema.type: front matter schema must allow "object"`)
		end
	end
	local seenHeadings: { [string]: boolean } = {}
	for index, section in def.sections do
		if seenHeadings[section.heading] then
			table.insert(issues, `{root}.sections[{index}]: duplicate section heading "{section.heading}"`)
		else
			seenHeadings[section.heading] = true
		end
	end
	return issues
end

-- Returns whether `schemaObj` explicitly mentions `fieldName` in `properties`
-- or `required`, so document validation knows whether to keep envelope keys
-- like `kind` and `version` when `additionalProperties: false` is set.
function kind.schemaDeclaresField(schemaObj: { [string]: any }, fieldName: string): boolean
	local seen: { [any]: boolean } = {}
	local function visit(node: unknown): boolean
		if typeof(node) ~= "table" then
			return false
		end
		local tbl = node :: { [string]: any }
		if seen[tbl] then
			return false
		end
		seen[tbl] = true
		if typeof(tbl.properties) == "table" and (tbl.properties :: { [string]: unknown })[fieldName] ~= nil then
			return true
		end
		if typeof(tbl.required) == "table" then
			for _, name in tbl.required :: { unknown } do
				if name == fieldName then
					return true
				end
			end
		end
		if typeof(tbl["$ref"]) == "string" then
			local target = followLocalPointer(schemaObj, tbl["$ref"])
			if target and visit(target) then
				return true
			end
		end
		for _, listKey in { "allOf", "anyOf", "oneOf" } do
			if typeof(tbl[listKey]) == "table" then
				for _, branch in tbl[listKey] :: { unknown } do
					if visit(branch) then
						return true
					end
				end
			end
		end
		for _, subKey in { "if", "then", "else" } do
			if visit(tbl[subKey]) then
				return true
			end
		end
		return false
	end
	return visit(schemaObj)
end

local function valueType(value: unknown): string
	if value == nil then
		return "null"
	end
	local t = typeof(value)
	if t == "boolean" or t == "string" then
		return t
	elseif t == "number" then
		return if math.floor(value :: number) == value then "integer" else "number"
	elseif t == "table" then
		local shape = tableShape(value :: { [unknown]: unknown })
		return if shape == "array" then "array" else "object"
	end
	return t
end

local function effectiveTypes(node: { [string]: any }): { [string]: boolean }
	local out: { [string]: boolean } = {}
	if node.type ~= nil then
		if typeof(node.type) == "string" then
			out[node.type] = true
			if node.type == "number" then
				out.integer = true
			end
		elseif typeof(node.type) == "table" then
			for _, item in node.type :: { string } do
				out[item] = true
				if item == "number" then
					out.integer = true
				end
			end
		end
		return out
	end
	if node.const ~= nil then
		out[valueType(node.const)] = true
		return out
	end
	if typeof(node.enum) == "table" then
		for _, item in node.enum :: { unknown } do
			out[valueType(item)] = true
		end
		return out
	end
	for t in ALL_TYPES do
		out[t] = true
	end
	return out
end

local function formatTypeSet(set: { [string]: boolean }): string
	local list = sortedKeys(set)
	return table.concat(list, " | ")
end

local function lowerBound(node: { [string]: any }): (number?, boolean)
	local val: number? = nil
	local strict = false
	if typeof(node.minimum) == "number" then
		val = node.minimum
		strict = false
	end
	if typeof(node.exclusiveMinimum) == "number" then
		if val == nil or node.exclusiveMinimum > val then
			val = node.exclusiveMinimum
			strict = true
		elseif node.exclusiveMinimum == val then
			strict = true
		end
	end
	return val, strict
end

local function upperBound(node: { [string]: any }): (number?, boolean)
	local val: number? = nil
	local strict = false
	if typeof(node.maximum) == "number" then
		val = node.maximum
		strict = false
	end
	if typeof(node.exclusiveMaximum) == "number" then
		if val == nil or node.exclusiveMaximum < val then
			val = node.exclusiveMaximum
			strict = true
		elseif node.exclusiveMaximum == val then
			strict = true
		end
	end
	return val, strict
end

local function checkAgainstBase(
	baseNode: { [string]: any },
	baseDoc: { [string]: any },
	value: unknown,
	path: string
): ({ string }?, { string })
	if baseNode ~= baseDoc and baseDoc["$defs"] ~= nil and baseNode["$defs"] == nil then
		local wrapped = table.clone(baseNode)
		wrapped["$defs"] = baseDoc["$defs"]
		return checker.check(wrapped, value, { root = path })
	end
	return checker.check(baseNode, value, { root = path })
end

local function checkSubschemaNarrowing(
	baseRaw: unknown,
	childRaw: unknown,
	baseDoc: { [string]: any },
	childDoc: { [string]: any },
	path: string,
	baseLabel: string,
	issues: { string }
)
	local base = deref(baseRaw, baseDoc)
	local child = deref(childRaw, childDoc)

	if jsonEqual(base, child) then
		return
	end
	if base == true then
		return
	end
	if child == false then
		return
	end
	if base == false then
		table.insert(issues, `{path}: widens forbidden schema from {baseLabel}`)
		return
	end
	if child == true then
		if typeof(base) == "table" and next(base :: { [string]: any }) == nil then
			return
		end
		table.insert(issues, `{path}: widens schema from {baseLabel} to allow any value`)
		return
	end
	if typeof(base) ~= "table" or typeof(child) ~= "table" then
		table.insert(issues, `{path}: incompatible schema compared to {baseLabel}`)
		return
	end

	local b = base :: { [string]: any }
	local c = child :: { [string]: any }

	-- If child wraps constraints in allOf and at least one branch narrows base,
	-- the conjunction is at least as narrow as base.
	if typeof(c.allOf) == "table" and b.allOf == nil then
		for _, branch in c.allOf :: { unknown } do
			local branchIssues: { string } = {}
			checkSubschemaNarrowing(b, branch, baseDoc, childDoc, path, baseLabel, branchIssues)
			if #branchIssues == 0 then
				return
			end
		end
	end

	-- Finite-value narrowing: if child restricts to const or enum and every
	-- permitted value satisfies base, child is strictly a subset of base.
	if c.const ~= nil then
		local valIssues, errs = checkAgainstBase(b, baseDoc, c.const, path)
		if #errs == 0 and valIssues ~= nil and #valIssues == 0 then
			return
		end
		table.insert(issues, `{path}: const value does not satisfy base schema in {baseLabel}`)
		return
	end
	if typeof(c.enum) == "table" and #(c.enum :: { unknown }) > 0 then
		local allPass = true
		for _, item in c.enum :: { unknown } do
			local valIssues, errs = checkAgainstBase(b, baseDoc, item, path)
			if #errs > 0 or valIssues == nil or #valIssues > 0 then
				allPass = false
				break
			end
		end
		if allPass then
			return
		end
		if b.enum ~= nil or b.const ~= nil then
			table.insert(issues, `{path}: enum widens allowed values beyond {baseLabel}`)
			return
		end
		table.insert(issues, `{path}: enum includes a value not allowed by {baseLabel}`)
		return
	end

	-- Base const or enum cannot be dropped without a finite subset above.
	if b.const ~= nil then
		table.insert(issues, `{path}: widens const constraint from {baseLabel}`)
		return
	end
	if b.enum ~= nil then
		table.insert(issues, `{path}: widens enum constraint from {baseLabel}`)
		return
	end

	-- Type narrowing (integer is a subset of number).
	local baseTypes = effectiveTypes(b)
	local childTypes = effectiveTypes(c)
	for t in childTypes do
		if not baseTypes[t] then
			table.insert(
				issues,
				`{path}: widens type from {formatTypeSet(baseTypes)} to {formatTypeSet(childTypes)} (base {baseLabel})`
			)
			break
		end
	end

	-- String bounds and pattern.
	if b.minLength ~= nil then
		if c.minLength == nil or c.minLength < b.minLength then
			table.insert(issues, `{path}: widens minLength from {b.minLength} to {tostring(c.minLength)} (base {baseLabel})`)
		end
	end
	if b.maxLength ~= nil then
		if c.maxLength == nil or c.maxLength > b.maxLength then
			table.insert(issues, `{path}: widens maxLength from {b.maxLength} to {tostring(c.maxLength)} (base {baseLabel})`)
		end
	end
	if b.pattern ~= nil and c.pattern ~= b.pattern then
		table.insert(issues, `{path}: changes or removes pattern "{b.pattern}" from {baseLabel}`)
	end

	-- Numeric bounds.
	local bLo, bLoStrict = lowerBound(b)
	if bLo ~= nil then
		local cLo, cLoStrict = lowerBound(c)
		if cLo == nil or cLo < bLo or (cLo == bLo and bLoStrict and not cLoStrict) then
			table.insert(issues, `{path}: widens numeric lower bound from {baseLabel}`)
		end
	end
	local bHi, bHiStrict = upperBound(b)
	if bHi ~= nil then
		local cHi, cHiStrict = upperBound(c)
		if cHi == nil or cHi > bHi or (cHi == bHi and bHiStrict and not cHiStrict) then
			table.insert(issues, `{path}: widens numeric upper bound from {baseLabel}`)
		end
	end

	-- Array constraints.
	if b.minItems ~= nil then
		if c.minItems == nil or c.minItems < b.minItems then
			table.insert(issues, `{path}: widens minItems from {b.minItems} to {tostring(c.minItems)} (base {baseLabel})`)
		end
	end
	if b.maxItems ~= nil then
		if c.maxItems == nil or c.maxItems > b.maxItems then
			table.insert(issues, `{path}: widens maxItems from {b.maxItems} to {tostring(c.maxItems)} (base {baseLabel})`)
		end
	end
	if b.uniqueItems == true and c.uniqueItems ~= true then
		table.insert(issues, `{path}: removes uniqueItems constraint from {baseLabel}`)
	end
	if b.items ~= nil then
		if c.items == nil then
			table.insert(issues, `{path}: removes items schema from {baseLabel}`)
		else
			checkSubschemaNarrowing(b.items, c.items, baseDoc, childDoc, `{path}.items`, baseLabel, issues)
		end
	end

	-- Object constraints: required, properties, additionalProperties, counts, patterns.
	if typeof(b.required) == "table" then
		local childReq: { [string]: boolean } = {}
		if typeof(c.required) == "table" then
			for _, name in c.required :: { string } do
				childReq[name] = true
			end
		end
		for _, name in b.required :: { string } do
			if not childReq[name] then
				table.insert(issues, `{path}.required: removes required field "{name}" from {baseLabel}`)
			end
		end
	end

	if typeof(b.properties) == "table" then
		local bProps = b.properties :: { [string]: unknown }
		local cProps: { [string]: unknown } = if typeof(c.properties) == "table" then c.properties :: any else {}
		for _, name in sortedKeys(bProps) do
			if cProps[name] == nil then
				table.insert(issues, `{path}.properties.{name}: removes field "{name}" from {baseLabel}`)
			else
				checkSubschemaNarrowing(
					bProps[name],
					cProps[name],
					baseDoc,
					childDoc,
					`{path}.properties.{name}`,
					baseLabel,
					issues
				)
			end
		end
	end

	if b.additionalProperties == false then
		if c.additionalProperties ~= false then
			table.insert(issues, `{path}.additionalProperties: widens additionalProperties from false in {baseLabel}`)
		end
	elseif typeof(b.additionalProperties) == "table" then
		if c.additionalProperties == nil or c.additionalProperties == true then
			table.insert(issues, `{path}.additionalProperties: widens additionalProperties beyond {baseLabel}`)
		elseif c.additionalProperties ~= false then
			checkSubschemaNarrowing(
				b.additionalProperties,
				c.additionalProperties,
				baseDoc,
				childDoc,
				`{path}.additionalProperties`,
				baseLabel,
				issues
			)
		end
		-- Newly added named properties must also satisfy base's additionalProperties schema.
		if typeof(c.properties) == "table" then
			local bProps: { [string]: unknown } = if typeof(b.properties) == "table" then b.properties :: any else {}
			local cProps = c.properties :: { [string]: unknown }
			for _, name in sortedKeys(cProps) do
				if bProps[name] == nil then
					checkSubschemaNarrowing(
						b.additionalProperties,
						cProps[name],
						baseDoc,
						childDoc,
						`{path}.properties.{name}`,
						baseLabel,
						issues
					)
				end
			end
		end
	end

	if b.minProperties ~= nil then
		if c.minProperties == nil or c.minProperties < b.minProperties then
			table.insert(issues, `{path}: widens minProperties from {b.minProperties} to {tostring(c.minProperties)} (base {baseLabel})`)
		end
	end
	if b.maxProperties ~= nil then
		if c.maxProperties == nil or c.maxProperties > b.maxProperties then
			table.insert(issues, `{path}: widens maxProperties from {b.maxProperties} to {tostring(c.maxProperties)} (base {baseLabel})`)
		end
	end
	if b.propertyNames ~= nil then
		if c.propertyNames == nil then
			table.insert(issues, `{path}: removes propertyNames constraint from {baseLabel}`)
		else
			checkSubschemaNarrowing(
				b.propertyNames,
				c.propertyNames,
				baseDoc,
				childDoc,
				`{path}.propertyNames`,
				baseLabel,
				issues
			)
		end
	end
	if typeof(b.patternProperties) == "table" then
		local bPat = b.patternProperties :: { [string]: unknown }
		local cPat: { [string]: unknown } = if typeof(c.patternProperties) == "table" then c.patternProperties :: any else {}
		for _, pat in sortedKeys(bPat) do
			if cPat[pat] == nil then
				table.insert(issues, `{path}.patternProperties: removes pattern "{pat}" from {baseLabel}`)
			else
				checkSubschemaNarrowing(
					bPat[pat],
					cPat[pat],
					baseDoc,
					childDoc,
					`{path}.patternProperties[{string.format("%q", pat)}]`,
					baseLabel,
					issues
				)
			end
		end
	end

	-- Logical combinators.
	if typeof(b.allOf) == "table" then
		for index, bBranch in b.allOf :: { unknown } do
			local matched = false
			if typeof(c.allOf) == "table" then
				for _, cBranch in c.allOf :: { unknown } do
					local probe: { string } = {}
					checkSubschemaNarrowing(bBranch, cBranch, baseDoc, childDoc, `{path}.allOf[{index}]`, baseLabel, probe)
					if #probe == 0 then
						matched = true
						break
					end
				end
			end
			if not matched then
				local probe: { string } = {}
				checkSubschemaNarrowing(bBranch, c, baseDoc, childDoc, `{path}.allOf[{index}]`, baseLabel, probe)
				if #probe > 0 then
					for _, msg in probe do
						table.insert(issues, msg)
					end
				end
			end
		end
	end
	if typeof(b.anyOf) == "table" then
		local bBranches = b.anyOf :: { unknown }
		if typeof(c.anyOf) == "table" then
			for cIndex, cBranch in c.anyOf :: { unknown } do
				local ok = false
				for _, bBranch in bBranches do
					local probe: { string } = {}
					checkSubschemaNarrowing(bBranch, cBranch, baseDoc, childDoc, `{path}.anyOf[{cIndex}]`, baseLabel, probe)
					if #probe == 0 then
						ok = true
						break
					end
				end
				if not ok then
					table.insert(issues, `{path}.anyOf[{cIndex}]: does not narrow any branch of {baseLabel}`)
				end
			end
		else
			local ok = false
			for _, bBranch in bBranches do
				local probe: { string } = {}
				checkSubschemaNarrowing(bBranch, c, baseDoc, childDoc, path, baseLabel, probe)
				if #probe == 0 then
					ok = true
					break
				end
			end
			if not ok then
				table.insert(issues, `{path}: does not narrow any anyOf branch of {baseLabel}`)
			end
		end
	end
	if b.oneOf ~= nil and not jsonEqual(b.oneOf, c.oneOf) then
		table.insert(issues, `{path}.oneOf: changes oneOf constraint from {baseLabel}`)
	end
	if b["not"] ~= nil and not jsonEqual(b["not"], c["not"]) then
		table.insert(issues, `{path}.not: changes "not" constraint from {baseLabel}`)
	end
	if b["if"] ~= nil then
		if not jsonEqual(b["if"], c["if"]) then
			table.insert(issues, `{path}.if: changes "if" condition from {baseLabel}`)
		else
			if b["then"] ~= nil then
				if c["then"] == nil then
					table.insert(issues, `{path}.then: removes "then" branch from {baseLabel}`)
				else
					checkSubschemaNarrowing(b["then"], c["then"], baseDoc, childDoc, `{path}.then`, baseLabel, issues)
				end
			end
			if b["else"] ~= nil then
				if c["else"] == nil then
					table.insert(issues, `{path}.else: removes "else" branch from {baseLabel}`)
				else
					checkSubschemaNarrowing(b["else"], c["else"], baseDoc, childDoc, `{path}.else`, baseLabel, issues)
				end
			end
		end
	end
end

-- Verifies that `child` is a valid specialization of `base`: it may add front
-- matter fields and sections and narrow schemas, but may not remove any field
-- or section, reorder base sections, relax a required section, change a base
-- key or reference contract, or widen any schema constraint.
function kind.checkSpecialization(
	base: types.Kind,
	child: types.Kind,
	baseLabel: string,
	isSubtype: ((sub: string, super: string) -> boolean)?
): { string }
	local issues: { string } = {}

	checkSubschemaNarrowing(base.schema, child.schema, base.schema, child.schema, "kind.schema", baseLabel, issues)

	if base.key ~= nil and child.key ~= nil and child.key ~= base.key then
		table.insert(issues, `kind.key: changes key field "{base.key}" to "{child.key}" (base {baseLabel})`)
	end

	if base.references ~= nil and child.references ~= nil then
		for _, field in sortedKeys(base.references) do
			local baseRef = base.references[field]
			local childRef = child.references[field]
			if childRef ~= nil then
				if (childRef.many == true) ~= (baseRef.many == true) then
					table.insert(
						issues,
						`kind.references.{field}.many: changes reference cardinality from {baseLabel}`
					)
				end
				if childRef.kind ~= baseRef.kind then
					local narrows = isSubtype ~= nil and isSubtype(childRef.kind, baseRef.kind)
					if not narrows then
						table.insert(
							issues,
							`kind.references.{field}.kind: changes referenced kind "{baseRef.kind}" to "{childRef.kind}" (base {baseLabel})`
						)
					end
				end
			end
		end
	end

	local childPos: { [string]: number } = {}
	local childByHeading: { [string]: types.KindSection } = {}
	for index, section in child.sections do
		childPos[section.heading] = index
		childByHeading[section.heading] = section
	end

	local lastPos = 0
	local lastHeading: string? = nil
	for _, baseSection in base.sections do
		local pos = childPos[baseSection.heading]
		local childSection = childByHeading[baseSection.heading]
		if pos == nil or childSection == nil then
			table.insert(issues, `kind.sections: removes section "{baseSection.heading}" from {baseLabel}`)
		else
			if pos < lastPos then
				table.insert(
					issues,
					`kind.sections: reorders section "{baseSection.heading}" before "{lastHeading}" (base {baseLabel})`
				)
			end
			if baseSection.required and not childSection.required then
				table.insert(
					issues,
					`kind.sections: makes required section "{baseSection.heading}" optional (base {baseLabel})`
				)
			end
			lastPos = pos
			lastHeading = baseSection.heading
		end
	end

	return issues
end

return table.freeze(kind)
