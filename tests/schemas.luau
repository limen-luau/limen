--!strict
-- The schema checker, published-schema conventions, and schemas/glossary.json:
-- every supported keyword passes and fails its witnesses; unsupported keywords,
-- untranslatable patterns, bad $refs, and convention violations are refused as
-- schema errors naming the path and keyword; empty Luau tables work as both
-- empty arrays and empty objects; and every published schema under schemas/
-- validates against the glossary. Run from tests/run or tests/only schemas.

local runtime = require("@runtime")
local schema = require("@schema")

type Report = (ok: boolean, label: string, detail: string) -> ()

local checker = schema.checker

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function contains(lines: { string }?, needle: string): boolean
	if not lines then
		return false
	end
	for _, line in lines do
		if string.find(line, needle, 1, true) then
			return true
		end
	end
	return false
end

return function(report: Report)
	-- Published schemas on disk: glossary and every schema under schemas/.
	local glossary, glossaryIssues = schema.load.glossary("schemas")
	report(glossary ~= nil, "schemas/glossary.json validates as a published glossary", joined(glossaryIssues))
	local loaded, schemaIssues = schema.load.schemas("schemas")
	report(
		loaded ~= nil and loaded["glossary.json"] ~= nil and loaded["handoffs/change-facts.json"] ~= nil,
		"every published schema under schemas/ validates against the conventions and glossary",
		joined(schemaIssues)
	)

	local changeFacts = if loaded then loaded["handoffs/change-facts.json"] else nil
	report(
		changeFacts ~= nil
			and changeFacts["$schema"] == checker.DRAFT
			and changeFacts["$id"] == "schema:/handoffs/change-facts.json"
			and changeFacts.version == "0.1.0"
			and changeFacts.layer == "socket",
		"schemas/handoffs/change-facts.json declares 2020-12 $schema, $id, version, and layer",
		if changeFacts then runtime.jsonEncode({ ["$id"] = changeFacts["$id"], version = changeFacts.version, layer = changeFacts.layer }) else "missing"
	)

	if changeFacts and glossary then
		local validFacts = {
			behavior = "Validates schemas strictly.",
			interfaces = { { name = "check", signature = "(schema, value) -> (issues?, schemaErrors)" } },
			constraints = { "Pure Luau." },
			decisions = { { decision = "Refuse unknown keywords", reason = "Prevent silent unenforced rules." } },
			open = {},
		}
		local okIssues, okSchemaErrs = checker.check(changeFacts, validFacts, { root = "handoff", glossary = glossary })
		report(
			#okSchemaErrs == 0 and okIssues ~= nil and #okIssues == 0,
			"change-facts.json accepts a valid handoff (including empty array open = {})",
			`schema: {joined(okSchemaErrs)}; value: {joined(okIssues)}`
		)
		local badFacts = table.clone(validFacts)
		badFacts.behavior = nil :: any
		badFacts.extra = "nope"
		local badIssues, badSchemaErrs = checker.check(changeFacts, badFacts, { root = "handoff", glossary = glossary })
		report(
			#badSchemaErrs == 0 and contains(badIssues, "handoff.behavior: is required") and contains(badIssues, "handoff.extra: is not allowed"),
			"change-facts.json rejects missing required and extra properties, naming each field",
			joined(badIssues)
		)
	end

	-- Empty Luau table dual reading: both empty array and empty object.
	local emptyAsArray, emptyArrayErrs = checker.check({ type = "array" }, {})
	local emptyMinFail, _ = checker.check({ type = "array", minItems = 1 }, {})
	local emptyMaxPass, _ = checker.check({ type = "array", maxItems = 0 }, {})
	report(
		#emptyArrayErrs == 0 and emptyAsArray ~= nil and #emptyAsArray == 0 and contains(emptyMinFail, "0 item(s), fewer than 1") and emptyMaxPass ~= nil and #emptyMaxPass == 0,
		"an empty Luau table is accepted as an empty array and checked by minItems/maxItems",
		`pass: {joined(emptyAsArray)}; minItems: {joined(emptyMinFail)}`
	)
	local emptyAsObj, emptyObjErrs = checker.check({ type = "object", additionalProperties = false }, {})
	local emptyReqFail, _ = checker.check({ type = "object", required = { "name" } }, {})
	report(
		#emptyObjErrs == 0 and emptyAsObj ~= nil and #emptyAsObj == 0 and contains(emptyReqFail, "value.name: is required"),
		"an empty Luau table is accepted as an empty object and checked by required",
		`pass: {joined(emptyAsObj)}; required: {joined(emptyReqFail)}`
	)
	local emptyAsString, _ = checker.check({ type = "string" }, {})
	local arrayAsObj, _ = checker.check({ type = "object" }, { "a" })
	local objAsArray, _ = checker.check({ type = "array" }, { a = 1 })
	local emptyTypedArray, _ = checker.check({ type = "array", required = { "a" } }, {})
	local emptyTypedObj, _ = checker.check({ type = "object", minItems = 1 }, {})
	report(
		contains(emptyAsString, "expected string")
			and contains(arrayAsObj, "expected object, got array")
			and contains(objAsArray, "expected array, got object")
			and emptyTypedArray ~= nil
			and #emptyTypedArray == 0
			and emptyTypedObj ~= nil
			and #emptyTypedObj == 0,
		"empty tables reject primitives, non-empty arrays/objects do not cross, and declared type disambiguates empty tables",
		`str: {joined(emptyAsString)}; arr->obj: {joined(arrayAsObj)}; obj->arr: {joined(objAsArray)}`
	)

	-- Supported keywords: type (including integer, boolean, null, type lists),
	-- additionalProperties subschema, items, maxLength (UTF-8), enum, const.
	local rich = {
		type = "object",
		required = { "count", "kind", "version", "tags", "meta" },
		additionalProperties = false,
		properties = {
			count = { type = "integer" },
			kind = { type = "string", const = "item" },
			version = { type = "string", enum = { "v1", "v2" } },
			optional = { type = { "string", "null" }, maxLength = 3 },
			tags = { type = "array", minItems = 1, maxItems = 2, items = { type = "string", maxLength = 4 } },
			meta = { type = "object", additionalProperties = { type = "number" } },
			active = { type = "boolean", const = false },
		},
	}
	local richOk, richSchemaErrs = checker.check(rich, {
		count = 2,
		kind = "item",
		version = "v2",
		optional = "a\226\128\148b", -- 3 UTF-8 code points (a, em-dash, b)
		tags = { "ok" },
		meta = { score = 1.5 },
		active = false,
	})
	report(#richSchemaErrs == 0 and richOk ~= nil and #richOk == 0, "all value-checking keywords accept a valid value (UTF-8 maxLength counted in code points)", joined(richOk))

	local richBad, _ = checker.check(rich, {
		count = 1.5,
		kind = "other",
		version = "v3",
		optional = "abcd",
		tags = { "a", "b", "toolong" },
		meta = { score = "bad" },
		active = true,
	})
	report(
		contains(richBad, "value.count: expected integer")
			and contains(richBad, 'value.kind: expected "item"')
			and contains(richBad, "value.version: must be one of")
			and contains(richBad, "value.optional: 4 characters, more than the 3 allowed")
			and contains(richBad, "value.tags: 3 item(s), more than 2")
			and contains(richBad, "value.tags[3]: 7 characters, more than the 4 allowed")
			and contains(richBad, "value.meta.score: expected number")
			and contains(richBad, "value.active: expected false"),
		"type, integer, const, enum, maxLength, minItems/maxItems, items, and additionalProperties subschema each report failing fields",
		joined(richBad)
	)

	-- Pattern: ECMA-262 regular expressions (not Lua patterns).
	local patternCases = {
		{ "^[a-z][a-z0-9-]*$", "change-facts", true },
		{ "^[a-z][a-z0-9-]*$", "Change-Facts", false },
		{ "^[0-9a-f]{64}$", string.rep("a", 64), true },
		{ "^[0-9a-f]{64}$", string.rep("a", 63), false },
		{ "^\\d{4}-\\d{2}-\\d{2}$", "2026-12-16", true },
		{ "^\\d{4}-\\d{2}-\\d{2}$", "26-12-16", false },
		{ "cat|dog", "my dog ran", true },
		{ "cat|dog", "my bird ran", false },
		{ "^(?:ab)+$", "ababab", true },
		{ "^(?:ab)+$", "aba", false },
		{ "%d+", "%ddd", true },
		{ "%d+", "123", false },
	}
	local patternAllOk = true
	local patternDetail = "all matched as ECMA-262"
	for _, case in patternCases do
		local pat, input, want = case[1] :: string, case[2] :: string, case[3] :: boolean
		local issues, errs = checker.check({ type = "string", pattern = pat }, input)
		local got = #errs == 0 and issues ~= nil and #issues == 0
		if got ~= want then
			patternAllOk = false
			patternDetail = `pattern "{pat}" on "{input}": expected {want}, got {got} ({joined(errs)}; {joined(issues)})`
			break
		end
	end
	report(patternAllOk, "pattern uses ECMA-262 semantics (unanchored, quantifiers, alternation, shorthands, not Lua %d)", patternDetail)

	-- Refused patterns: unsupported regex constructs are refused as schema errors naming the pattern.
	local badPatterns = {
		"(?=foo)bar",
		"(?<=foo)bar",
		"(a)\\1",
		"\\p{L}+",
		"\\bword\\b",
		"[z-a]",
		"[unclosed",
		"*nothing",
		"a{5,2}",
	}
	local refusedAll = true
	local refusedDetail = "all refused as schema errors"
	for _, pat in badPatterns do
		local issues, errs = checker.check({ type = "object", properties = { code = { type = "string", pattern = pat } } }, { code = "foo" })
		if issues ~= nil or not contains(errs, "schema error at schema.properties.code.pattern") or not contains(errs, pat) then
			refusedAll = false
			refusedDetail = `pattern "{pat}" was not refused cleanly: {joined(errs)}`
			break
		end
	end
	report(refusedAll, "unsupported or malformed patterns are refused as schema errors naming the pattern and path", refusedDetail)

	-- $ref and $defs: internal refs (including recursive + sibling keywords) and glossary refs (absolute & relative).
	local withRefs = {
		["$id"] = "schema:/handoffs/example.json",
		["$defs"] = {
			id = { type = "string", pattern = "^[a-z][a-z0-9-]*$" },
			node = {
				type = "object",
				required = { "id" },
				additionalProperties = false,
				properties = {
					id = { ["$ref"] = "#/$defs/id", maxLength = 10 },
					child = { ["$ref"] = "#/$defs/node" },
				},
			},
		},
		type = "object",
		required = { "layer", "relLayer", "tree" },
		additionalProperties = false,
		properties = {
			layer = { ["$ref"] = "schema:/glossary.json#/$defs/layer" },
			relLayer = { ["$ref"] = "../glossary.json#/$defs/layer" },
			tree = { ["$ref"] = "#/$defs/node" },
		},
	}
	local refOk, refSchemaErrs = checker.check(withRefs, {
		layer = "socket",
		relLayer = "seat",
		tree = { id = "root", child = { id = "leaf" } },
	}, { glossary = glossary })
	report(#refSchemaErrs == 0 and refOk ~= nil and #refOk == 0, "$ref resolves same-schema definitions (recursive + sibling maxLength) and glossary definitions (absolute and relative)", `{joined(refSchemaErrs)}; {joined(refOk)}`)

	local refBad, refBadSchemaErrs = checker.check(withRefs, {
		layer = "pack",
		relLayer = "other",
		tree = { id = "way-too-long-id", child = { id = "BAD" } },
	}, { glossary = glossary })
	report(
		#refBadSchemaErrs == 0
			and contains(refBad, "value.layer: must be one of")
			and contains(refBad, "value.relLayer: must be one of")
			and contains(refBad, "value.tree.id: 15 characters, more than the 10 allowed")
			and contains(refBad, "value.tree.child.id: does not match pattern"),
		"$ref checks values through both local and glossary definitions",
		joined(refBad)
	)

	-- Refused schemas: unsupported keywords at root, nested, in unused $defs,
	-- deferred keywords, root-only keywords nested, bad $ref, cyclic $ref, and non-2020-12 $schema.
	local unsupportedRoot, unsupportedRootErrs = checker.check({ type = "string", format = "uri" }, "https://example.com")
	report(
		unsupportedRoot == nil and contains(unsupportedRootErrs, 'schema error at schema: unsupported keyword "format"'),
		"an unsupported keyword at root is refused as a schema error naming the keyword and path",
		joined(unsupportedRootErrs)
	)
	local unsupportedNested, unsupportedNestedErrs = checker.check({
		type = "object",
		properties = {
			count = { type = "number", default = 10 },
		},
	}, { count = 5 })
	report(
		unsupportedNested == nil and contains(unsupportedNestedErrs, 'schema error at schema.properties.count: unsupported keyword "default"'),
		"an unsupported keyword inside properties is refused as a schema error naming the keyword and path",
		joined(unsupportedNestedErrs)
	)
	local unsupportedUnusedDef, unsupportedDefErrs = checker.check({
		["$defs"] = { unused = { type = "object", dependentRequired = { a = { "b" } } } },
		type = "string",
	}, "ok")
	report(
		unsupportedUnusedDef == nil and contains(unsupportedDefErrs, 'schema error at schema.$defs.unused: unsupported keyword "dependentRequired"'),
		"an unsupported keyword inside an unused $defs entry is still refused as a schema error",
		joined(unsupportedDefErrs)
	)
	local deferredKeywords: { { string | any } } = {
		{ "format", "email" },
		{ "default", 1 },
		{ "dependentRequired", { a = { "b" } } },
		{ "dependentSchemas", { a = { type = "object" } } },
		{ "unevaluatedProperties", false },
		{ "unevaluatedItems", false },
		{ "contains", { type = "string" } },
		{ "prefixItems", { { type = "string" } } },
		{ "$anchor", "here" },
		{ "$dynamicRef", "#here" },
	}
	local deferredOk = true
	local deferredDetail = "all deferred keywords refused"
	for _, entry in deferredKeywords do
		local kw, kwVal = entry[1] :: string, entry[2]
		local issues, errs = checker.check({ [kw] = kwVal }, {})
		if issues ~= nil or not contains(errs, `unsupported keyword "{kw}"`) then
			deferredOk = false
			deferredDetail = `keyword "{kw}" was not refused: {joined(errs)}`
			break
		end
	end
	report(deferredOk, "every deferred keyword stays refused as a schema error naming the keyword", deferredDetail)
	local nestedRootOnly, nestedRootOnlyErrs = checker.check({
		type = "object",
		properties = { x = { type = "string", version = "0.1.0" } },
	}, { x = "a" })
	report(
		nestedRootOnly == nil and contains(nestedRootOnlyErrs, 'schema error at schema.properties.x: keyword "version" is only allowed at the schema root'),
		"a root-only metadata keyword inside a subschema is refused as a schema error",
		joined(nestedRootOnlyErrs)
	)
	local badRef, badRefErrs = checker.check({ ["$ref"] = "#/$defs/missing" }, "x")
	local externalRef, externalRefErrs = checker.check({ ["$ref"] = "schema:/other.json#/$defs/x" }, "x", { glossary = glossary })
	local cyclicRef, cyclicRefErrs = checker.check({
		["$defs"] = {
			a = { ["$ref"] = "#/$defs/b" },
			b = { ["$ref"] = "#/$defs/a" },
		},
		["$ref"] = "#/$defs/a",
	}, "x")
	local oldDraft, oldDraftErrs = checker.check({ ["$schema"] = "http://json-schema.org/draft-07/schema#", type = "string" }, "x")
	report(
		badRef == nil
			and contains(badRefErrs, "schema error at schema.$ref")
			and externalRef == nil
			and contains(externalRefErrs, "schema error at schema.$ref")
			and cyclicRef == nil
			and contains(cyclicRefErrs, 'cyclic "$ref"')
			and oldDraft == nil
			and contains(oldDraftErrs, "schema error at schema.$schema"),
		"unresolved $ref, external non-glossary $ref, direct $ref cycle, and non-2020-12 $schema are refused as schema errors",
		`missing: {joined(badRefErrs)}; ext: {joined(externalRefErrs)}; cycle: {joined(cyclicRefErrs)}; draft: {joined(oldDraftErrs)}`
	)

	-- Published-schema conventions & glossary ownership rules.
	if glossary then
		local badLayerErrs = checker.validatePublished({
			["$schema"] = checker.DRAFT,
			["$id"] = "schema:/example.json",
			version = "0.1.0",
			layer = "pack",
			type = "object",
		}, glossary, "example.json")
		report(
			contains(badLayerErrs, "schema error at schemas/example.json.layer"),
			"a published schema declaring a layer outside schemas/glossary.json (such as pack) is refused",
			joined(badLayerErrs)
		)

		local frameworkNameErrs = checker.validatePublished({
			["$schema"] = checker.DRAFT,
			["$id"] = "schema:/jig/example.json",
			version = "0.1.0",
			layer = "socket",
			type = "object",
		}, glossary, "jig/example.json")
		report(
			contains(frameworkNameErrs, "must not contain the framework's name"),
			"a published schema whose $id contains the framework's name is refused",
			joined(frameworkNameErrs)
		)

		local wrongPathErrs = checker.validatePublished({
			["$schema"] = checker.DRAFT,
			["$id"] = "schema:/other.json",
			version = "0.1.0",
			layer = "plug",
			type = "object",
		}, glossary, "example.json")
		report(
			contains(wrongPathErrs, 'expected "schema:/example.json"'),
			"a published schema whose $id does not match its path under schemas/ is refused",
			joined(wrongPathErrs)
		)

		local redefinesTermErrs = checker.validatePublished({
			["$schema"] = checker.DRAFT,
			["$id"] = "schema:/example.json",
			version = "0.1.0",
			layer = "seat",
			["$defs"] = {
				socket = { type = "string", const = "socket" },
			},
			type = "object",
		}, glossary, "example.json")
		report(
			contains(redefinesTermErrs, 'term "socket" is defined once in schemas/glossary.json'),
			"a published schema other than glossary.json redefining a glossary term is refused",
			joined(redefinesTermErrs)
		)

		local missingMetaErrs = checker.validatePublished({ type = "object" }, glossary, "bare.json")
		report(
			contains(missingMetaErrs, "schemas/bare.json.$schema")
				and contains(missingMetaErrs, "schemas/bare.json.$id")
				and contains(missingMetaErrs, "schemas/bare.json.version")
				and contains(missingMetaErrs, "schemas/bare.json.layer"),
			"a published schema missing $schema, $id, version, or layer is refused, naming each",
			joined(missingMetaErrs)
		)
	end

	-- 1. Strings and numbers: minLength (code points), minimum, maximum, exclusiveMinimum, exclusiveMaximum.
	do
	local minLenPass, minLenErrs = checker.check({ type = "string", minLength = 2 }, "a\226\128\148") -- 2 code points, 4 bytes
	local minLenFail, _ = checker.check({ type = "string", minLength = 3 }, "a\226\128\148")
	local minLenInvalidUtf8, _ = checker.check({ type = "string", minLength = 1 }, "\255")
	local minLenBadSchema, minLenBadErrs = checker.check({ type = "string", minLength = -1 }, "a")
	report(
		#minLenErrs == 0
			and minLenPass ~= nil
			and #minLenPass == 0
			and contains(minLenFail, "2 characters, fewer than the 3 required")
			and contains(minLenInvalidUtf8, "is not valid UTF-8")
			and minLenBadSchema == nil
			and contains(minLenBadErrs, "schema.minLength"),
		"minLength counts UTF-8 code points, rejects invalid UTF-8, and refuses negative bounds as schema errors",
		`fail: {joined(minLenFail)}; utf8: {joined(minLenInvalidUtf8)}; schema: {joined(minLenBadErrs)}`
	)

	local numSchema = {
		type = "object",
		properties = {
			inclusive = { type = "number", minimum = 0, maximum = 10 },
			exclusive = { type = "number", exclusiveMinimum = 0, exclusiveMaximum = 10 },
			retries = { type = "integer", minimum = 0, maximum = 2 },
			untyped = { minimum = 1 },
		},
	}
	local numPass, numSchemaErrs = checker.check(numSchema, { inclusive = 0, exclusive = 0.5, retries = 2, untyped = 1 })
	local numPassHi, _ = checker.check(numSchema, { inclusive = 10, exclusive = 9.5, retries = 0, untyped = "text" })
	local numFail, _ = checker.check(numSchema, { inclusive = -0.1, exclusive = 0, retries = 3, untyped = 0 })
	local numFailHi, _ = checker.check(numSchema, { inclusive = 10.1, exclusive = 10, retries = -1 })
	local nanFail, _ = checker.check({ minimum = 0 }, 0 / 0)
	local infFail, _ = checker.check({ maximum = 10 }, math.huge)
	local negInfFail, _ = checker.check({ exclusiveMinimum = -10 }, -math.huge)
	local badBound, badBoundErrs = checker.check({ exclusiveMinimum = true }, 5)
	local nanBound, nanBoundErrs = checker.check({ minimum = 0 / 0 }, 5)
	report(
		#numSchemaErrs == 0
			and numPass ~= nil
			and #numPass == 0
			and numPassHi ~= nil
			and #numPassHi == 0
			and contains(numFail, "value.inclusive: -0.1 is less than minimum 0")
			and contains(numFail, "value.exclusive: 0 must be greater than 0")
			and contains(numFail, "value.retries: 3 is greater than maximum 2")
			and contains(numFail, "value.untyped: 0 is less than minimum 1")
			and contains(numFailHi, "value.inclusive: 10.1 is greater than maximum 10")
			and contains(numFailHi, "value.exclusive: 10 must be less than 10")
			and contains(numFailHi, "value.retries: -1 is less than minimum 0")
			and contains(nanFail, "non-finite number")
			and contains(infFail, "non-finite number")
			and contains(negInfFail, "non-finite number")
			and badBound == nil
			and contains(badBoundErrs, "schema.exclusiveMinimum")
			and nanBound == nil
			and contains(nanBoundErrs, "schema.minimum"),
		"minimum, maximum, exclusiveMinimum, and exclusiveMaximum enforce bounds on numbers and integers and refuse NaN/inf",
		`low: {joined(numFail)}; high: {joined(numFailHi)}; nan: {joined(nanFail)}`
	)
	end

	-- 2. Objects: minProperties, maxProperties, propertyNames, patternProperties.
	do
	local objBoundsSchema = { type = "object", minProperties = 1, maxProperties = 2 }
	local objMinFail, objBoundsErrs = checker.check(objBoundsSchema, {})
	local objOnePass, _ = checker.check(objBoundsSchema, { a = 1 })
	local objMaxFail, _ = checker.check(objBoundsSchema, { a = 1, b = 2, c = 3 })
	local arrIgnoresMinProps, _ = checker.check({ type = "array", minProperties = 1 }, {})
	report(
		#objBoundsErrs == 0
			and contains(objMinFail, "0 properties, fewer than 1")
			and objOnePass ~= nil
			and #objOnePass == 0
			and contains(objMaxFail, "3 properties, more than 2")
			and arrIgnoresMinProps ~= nil
			and #arrIgnoresMinProps == 0,
		"minProperties and maxProperties enforce object key counts and respect array-typed empty tables",
		`min: {joined(objMinFail)}; max: {joined(objMaxFail)}`
	)

	local propNamesSchema = {
		type = "object",
		propertyNames = { pattern = "^[a-z][a-z0-9_]*$", maxLength = 5 },
	}
	local propNamesPass, propNamesErrs = checker.check(propNamesSchema, { ok = 1, a_2 = 2 })
	local propNamesFail, _ = checker.check(propNamesSchema, { BAD = 1, toolong = 2 })
	local propNamesFalsePass, _ = checker.check({ type = "object", propertyNames = false }, {})
	local propNamesFalseFail, _ = checker.check({ type = "object", propertyNames = false }, { a = 1 })
	report(
		#propNamesErrs == 0
			and propNamesPass ~= nil
			and #propNamesPass == 0
			and contains(propNamesFail, "value.BAD (property name): does not match pattern")
			and contains(propNamesFail, "value.toolong (property name): 7 characters, more than the 5 allowed")
			and propNamesFalsePass ~= nil
			and #propNamesFalsePass == 0
			and contains(propNamesFalseFail, "value.a (property name): is not allowed"),
		"propertyNames validates every object key against its subschema (including boolean false)",
		joined(propNamesFail)
	)

	local patPropsSchema = {
		type = "object",
		properties = { x = { type = "integer" } },
		patternProperties = {
			["^x"] = { minimum = 10 },
			["^num_"] = { type = "number", maximum = 5 },
		},
		additionalProperties = false,
	}
	local patPropsPass, patPropsErrs = checker.check(patPropsSchema, { x = 12, num_a = 3.5 })
	local patPropsBothFail, _ = checker.check(patPropsSchema, { x = 5.5, num_a = 9, extra = 1 })
	local patPropsBadRegex, patPropsBadRegexErrs = checker.check({
		type = "object",
		patternProperties = { ["(?=bad)x"] = { type = "string" } },
	}, { x = "a" })
	report(
		#patPropsErrs == 0
			and patPropsPass ~= nil
			and #patPropsPass == 0
			and contains(patPropsBothFail, "value.x: expected integer")
			and contains(patPropsBothFail, "value.x: 5.5 is less than minimum 10")
			and contains(patPropsBothFail, "value.num_a: 9 is greater than maximum 5")
			and contains(patPropsBothFail, "value.extra: is not allowed")
			and patPropsBadRegex == nil
			and contains(patPropsBadRegexErrs, "patternProperties")
			and contains(patPropsBadRegexErrs, "(?=bad)x"),
		"patternProperties applies alongside properties, satisfies additionalProperties, and refuses unsupported regexes",
		`fail: {joined(patPropsBothFail)}; badRegex: {joined(patPropsBadRegexErrs)}`
	)
	end

	-- 3. Arrays: uniqueItems via JSON equality.
	do
	local uniqSchema = { type = "array", uniqueItems = true }
	local uniqPass, uniqErrs = checker.check(uniqSchema, { 1, true, "1", { a = 1 }, { a = 2 } })
	local uniqNumDup, _ = checker.check(uniqSchema, { 1, 2, 1.0 })
	local uniqObjDup, _ = checker.check(uniqSchema, { { a = 1, b = { 2, 3 } }, { b = { 2, 3 }, a = 1 } })
	local uniqEmptyDup, _ = checker.check(uniqSchema, { {}, {} })
	local uniqFalsePass, _ = checker.check({ type = "array", uniqueItems = false }, { "a", "a" })
	local uniqBadSchema, uniqBadErrs = checker.check({ type = "array", uniqueItems = "yes" }, {})
	report(
		#uniqErrs == 0
			and uniqPass ~= nil
			and #uniqPass == 0
			and contains(uniqNumDup, "value[3]: duplicates value[1]")
			and contains(uniqObjDup, "value[2]: duplicates value[1]")
			and contains(uniqEmptyDup, "value[2]: duplicates value[1]")
			and uniqFalsePass ~= nil
			and #uniqFalsePass == 0
			and uniqBadSchema == nil
			and contains(uniqBadErrs, "schema.uniqueItems"),
		"uniqueItems enforces deep JSON equality (numbers, key-order-independent objects, empty tables) and allows duplicates when false",
		`num: {joined(uniqNumDup)}; obj: {joined(uniqObjDup)}`
	)
	end

	-- 4. Composition: allOf, anyOf, oneOf, not, if/then/else, and empty-table disambiguation.
	do
	local allOfSchema = {
		allOf = {
			{ type = "object", required = { "a" } },
			{ type = "object", required = { "b" } },
		},
	}
	local allOfPass, allOfErrs = checker.check(allOfSchema, { a = 1, b = 2 })
	local allOfFail, _ = checker.check(allOfSchema, { a = 1 })
	report(
		#allOfErrs == 0 and allOfPass ~= nil and #allOfPass == 0 and contains(allOfFail, "value.b: is required (in allOf[2])"),
		"allOf requires every branch and names the failing branch",
		joined(allOfFail)
	)

	local anyOfSchema = {
		anyOf = {
			{ type = "string", minLength = 2 },
			{ type = "integer", minimum = 10 },
		},
	}
	local anyOfPassStr, anyOfErrs = checker.check(anyOfSchema, "ok")
	local anyOfPassInt, _ = checker.check(anyOfSchema, 10)
	local anyOfFail, _ = checker.check(anyOfSchema, 5)
	report(
		#anyOfErrs == 0
			and anyOfPassStr ~= nil
			and #anyOfPassStr == 0
			and anyOfPassInt ~= nil
			and #anyOfPassInt == 0
			and contains(anyOfFail, "matched 0 of 2 anyOf branches")
			and contains(anyOfFail, "in anyOf[1]")
			and contains(anyOfFail, "in anyOf[2]"),
		"anyOf passes when at least one branch matches and names each failing branch when none match",
		joined(anyOfFail)
	)

	local oneOfSchema = {
		oneOf = {
			{ type = "number", maximum = 10 },
			{ type = "number", minimum = 5 },
			{ type = "string" },
		},
	}
	local oneOfPass, oneOfErrs = checker.check(oneOfSchema, 2)
	local oneOfZero, _ = checker.check(oneOfSchema, true)
	local oneOfTwo, _ = checker.check(oneOfSchema, 7)
	report(
		#oneOfErrs == 0
			and oneOfPass ~= nil
			and #oneOfPass == 0
			and contains(oneOfZero, "matched 0 of 3 oneOf branches (expected 1)")
			and contains(oneOfZero, "in oneOf[1]")
			and contains(oneOfZero, "in oneOf[3]")
			and contains(oneOfTwo, "matched 2 of 3 oneOf branches (expected 1: matched oneOf[1], oneOf[2])"),
		"oneOf passes on exactly one match and states how many branches matched when 0 or more than 1",
		`zero: {joined(oneOfZero)}; two: {joined(oneOfTwo)}`
	)

	local notSchema = { type = "string", ["not"] = { pattern = "^git\\s+commit(?:$|[^A-Za-z0-9-])" } }
	local notPass, notErrs = checker.check(notSchema, "git status")
	local notFail, _ = checker.check(notSchema, "git commit -m hi")
	report(
		#notErrs == 0 and notPass ~= nil and #notPass == 0 and contains(notFail, 'must not match "not" schema'),
		"not passes when its subschema fails and fails on primitives and tables alike when it matches",
		joined(notFail)
	)

	local ifSchema = {
		type = "object",
		required = { "kind" },
		["if"] = { properties = { kind = { const = "shell" } } },
		["then"] = { required = { "command" } },
		["else"] = { required = { "argv" } },
	}
	local ifThenPass, ifErrs = checker.check(ifSchema, { kind = "shell", command = "echo hi" })
	local ifThenFail, _ = checker.check(ifSchema, { kind = "shell" })
	local ifElsePass, _ = checker.check(ifSchema, { kind = "argv", argv = { "echo" } })
	local ifElseFail, _ = checker.check(ifSchema, { kind = "argv" })
	local ifOnlyThenPass, _ = checker.check({
		type = "object",
		["if"] = { required = { "a" } },
		["then"] = { required = { "b" } },
	}, { c = 1 })
	local emptyIf, emptyIfErrs = checker.check({ ["if"] = { type = "string" } }, "x")
	local orphanThen, orphanThenErrs = checker.check({ ["then"] = { type = "string" } }, "x")
	local orphanElse, orphanElseErrs = checker.check({ ["else"] = { type = "string" } }, "x")
	report(
		#ifErrs == 0
			and ifThenPass ~= nil
			and #ifThenPass == 0
			and contains(ifThenFail, "value.command: is required (in then)")
			and ifElsePass ~= nil
			and #ifElsePass == 0
			and contains(ifElseFail, "value.argv: is required (in else)")
			and ifOnlyThenPass ~= nil
			and #ifOnlyThenPass == 0
			and emptyIf == nil
			and contains(emptyIfErrs, '"if" requires a sibling "then" or "else"')
			and orphanThen == nil
			and contains(orphanThenErrs, '"then" requires a sibling "if"')
			and orphanElse == nil
			and contains(orphanElseErrs, '"else" requires a sibling "if"'),
		"if/then/else selects the matching branch, names the branch on failure, and refuses bare if or orphan then/else",
		`then: {joined(ifThenFail)}; else: {joined(ifElseFail)}; bareIf: {joined(emptyIfErrs)}`
	)

	-- Composition and the empty Luau table: type settles {} so oneOf does not count two matches.
	local emptyOneOfArr, emptyOneOfArrErrs = checker.check({
		type = "array",
		oneOf = { { type = "array" }, { type = "object" } },
	}, {})
	local emptyOneOfObj, emptyOneOfObjErrs = checker.check({
		type = "object",
		oneOf = { { type = "array" }, { type = "object" } },
	}, {})
	local emptyAllOfThenOneOf, emptyAllOfErrs = checker.check({
		allOf = {
			{ type = "array" },
			{ oneOf = { { type = "array" }, { type = "object" } } },
		},
	}, {})
	local emptyBranchDistinguish, _ = checker.check({
		oneOf = { { type = "array", minItems = 1 }, { type = "object" } },
	}, {})
	local emptyUnsettled, _ = checker.check({
		oneOf = { { type = "array" }, { type = "object" } },
	}, {})
	local emptyContradiction, _ = checker.check({
		allOf = { { type = "array" }, { type = "object" } },
	}, {})
	report(
		#emptyOneOfArrErrs == 0
			and emptyOneOfArr ~= nil
			and #emptyOneOfArr == 0
			and #emptyOneOfObjErrs == 0
			and emptyOneOfObj ~= nil
			and #emptyOneOfObj == 0
			and #emptyAllOfErrs == 0
			and emptyAllOfThenOneOf ~= nil
			and #emptyAllOfThenOneOf == 0
			and emptyBranchDistinguish ~= nil
			and #emptyBranchDistinguish == 0
			and contains(emptyUnsettled, "matched 2 of 2 oneOf branches")
			and contains(emptyContradiction, "expected object, got empty array (in allOf[2])"),
		"oneOf with array and object branches does not double-count an empty table when type settles it",
		`arr: {joined(emptyOneOfArr)}; obj: {joined(emptyOneOfObj)}; unsettled: {joined(emptyUnsettled)}; clash: {joined(emptyContradiction)}`
	)
	end

	-- 5. Cross-schema $ref (by $id, schema:/..., and relative URI) and cross-schema cycles.
	if loaded and glossary then
		local crossSchema = {
			["$schema"] = checker.DRAFT,
			["$id"] = "schema:/handoffs/cross-example.json",
			version = "0.1.0",
			layer = "socket",
			type = "object",
			required = { "id", "glob", "layer" },
			additionalProperties = false,
			properties = {
				id = { ["$ref"] = "schema:/sockets/check.json#/$defs/id" },
				glob = { ["$ref"] = "../sockets/check.json#/$defs/glob" },
				layer = { ["$ref"] = "../glossary.json#/$defs/layer" },
			},
		}
		local crossPubErrs = checker.validatePublished(crossSchema, glossary, "handoffs/cross-example.json", loaded)
		local crossPass, crossCheckErrs = checker.check(
			crossSchema,
			{ id = "my-check", glob = "src/**/*.luau", layer = "socket" },
			{ schemas = loaded }
		)
		local crossFail, _ = checker.check(
			crossSchema,
			{ id = "Bad_Id", glob = "../escape", layer = "pack" },
			{ schemas = loaded }
		)
		report(
			#crossPubErrs == 0
				and #crossCheckErrs == 0
				and crossPass ~= nil
				and #crossPass == 0
				and contains(crossFail, "value.id: does not match pattern")
				and contains(crossFail, "value.glob: does not match pattern")
				and contains(crossFail, "value.layer: must be one of"),
			"cross-schema $ref resolves by schema:/ $id and relative URI from load.schemas while keeping glossary refs working",
			`pub: {joined(crossPubErrs)}; check: {joined(crossCheckErrs)}; fail: {joined(crossFail)}`
		)

		-- Mutual structural cross-schema recursion through load.schemas on disk.
		local tempDir = "scratch/test-cross-schemas"
		if runtime.isDir(tempDir) then
			runtime.removeDir(tempDir)
		end
		runtime.makeDir(tempDir)
		runtime.makeDir(`{tempDir}/sub`)
		runtime.writeFile(`{tempDir}/glossary.json`, runtime.readFile("schemas/glossary.json"))
		runtime.writeFile(
			`{tempDir}/a.json`,
			runtime.jsonEncode({
				["$schema"] = checker.DRAFT,
				["$id"] = "schema:/a.json",
				version = "0.1.0",
				layer = "socket",
				type = "object",
				additionalProperties = false,
				properties = {
					name = { type = "string", minLength = 1 },
					b = { ["$ref"] = "sub/b.json" },
				},
			})
		)
		runtime.writeFile(
			`{tempDir}/sub/b.json`,
			runtime.jsonEncode({
				["$schema"] = checker.DRAFT,
				["$id"] = "schema:/sub/b.json",
				version = "0.1.0",
				layer = "socket",
				type = "object",
				additionalProperties = false,
				properties = {
					count = { type = "integer", minimum = 0 },
					a = { ["$ref"] = "../a.json" },
				},
			})
		)
		local tempLoaded, tempLoadIssues = schema.load.schemas(tempDir)
		local mutualPass: { string }? = nil
		local mutualFail: { string }? = nil
		local mutualCycleTerminated = false
		if tempLoaded and tempLoaded["a.json"] then
			local mErrs: { string }
			mutualPass, mErrs = checker.check(
				tempLoaded["a.json"],
				{ name = "top", b = { count = 1, a = { name = "inner", b = { count = 2 } } } },
				{ schemas = tempLoaded }
			)
			mutualFail = checker.check(
				tempLoaded["a.json"],
				{ name = "top", b = { count = -1, a = { name = "" } } },
				{ schemas = tempLoaded }
			)
			local cyclicVal: { [string]: any } = { name = "loop" }
			cyclicVal.b = { count = 0, a = cyclicVal }
			local cycIssues, cycErrs = checker.check(tempLoaded["a.json"], cyclicVal, { schemas = tempLoaded })
			mutualCycleTerminated = #mErrs == 0 and #cycErrs == 0 and cycIssues ~= nil and #cycIssues == 0
		end
		-- Missing cross-schema target must be refused by load.schemas.
		runtime.writeFile(
			`{tempDir}/dangling.json`,
			runtime.jsonEncode({
				["$schema"] = checker.DRAFT,
				["$id"] = "schema:/dangling.json",
				version = "0.1.0",
				layer = "socket",
				["$ref"] = "schema:/does-not-exist.json",
			})
		)
		local danglingLoaded, danglingIssues = schema.load.schemas(tempDir)
		runtime.removeDir(tempDir)
		report(
			tempLoaded ~= nil
				and #tempLoadIssues == 0
				and mutualPass ~= nil
				and #mutualPass == 0
				and contains(mutualFail, "value.b.count: -1 is less than minimum 0")
				and contains(mutualFail, "value.b.a.name: 0 characters, fewer than the 1 required")
				and mutualCycleTerminated
				and danglingLoaded == nil
				and contains(danglingIssues, 'schema:/does-not-exist.json'),
			"load.schemas resolves mutual cross-schema $refs, value walk terminates on recursion, and dangling cross-schema $refs are refused",
			`load: {joined(tempLoadIssues)}; fail: {joined(mutualFail)}; dangling: {joined(danglingIssues)}`
		)

		-- Non-consuming cross-schema cycles (direct and via composition) are refused as schema errors.
		local directA = { ["$id"] = "schema:/cycle-a.json", ["$ref"] = "schema:/cycle-b.json" }
		local directB = { ["$id"] = "schema:/cycle-b.json", ["$ref"] = "schema:/cycle-a.json" }
		local directCyc, directCycErrs = checker.check(directA, "x", { schemas = { ["schema:/cycle-a.json"] = directA, ["schema:/cycle-b.json"] = directB } })

		local compA = { ["$id"] = "schema:/comp-a.json", allOf = { { ["$ref"] = "schema:/comp-b.json" } } }
		local compB = { ["$id"] = "schema:/comp-b.json", oneOf = { { type = "string" }, { ["$ref"] = "schema:/comp-a.json" } } }
		local compCyc, compCycErrs = checker.check(compA, "x", { schemas = { ["schema:/comp-a.json"] = compA, ["schema:/comp-b.json"] = compB } })

		local netRef, netRefErrs = checker.check({ ["$ref"] = "https://example.com/remote.json" }, "x", { schemas = loaded })
		report(
			directCyc == nil
				and contains(directCycErrs, 'cyclic "$ref"')
				and compCyc == nil
				and contains(compCycErrs, 'cyclic "$ref"')
				and netRef == nil
				and contains(netRefErrs, "https://example.com/remote.json"),
			"non-consuming cross-schema $ref cycles (direct and via composition) and network $refs are refused as schema errors",
			`direct: {joined(directCycErrs)}; comp: {joined(compCycErrs)}; net: {joined(netRefErrs)}`
		)
	end
end
