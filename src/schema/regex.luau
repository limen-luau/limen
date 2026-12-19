--!strict
-- A strict subset of ECMA-262 regular expressions for JSON Schema `pattern`.
-- Matches unanchored by default over Unicode code points, as JSON Schema
-- requires, and refuses any construct it cannot implement faithfully rather
-- than matching loosely. Pure Luau.

local regex = {}

export type Matcher = (text: string) -> boolean

type ClassAtom = {
	chars: { [number]: boolean },
	ranges: { { number } },
	shorthands: { string },
	negated: boolean,
}

type Node = {
	kind: string,
	code: number?,
	shorthand: string?,
	class: ClassAtom?,
	alternatives: { { Node } }?,
	node: Node?,
	min: number?,
	max: number?,
	lazy: boolean?,
}

local BYTE_CARET = string.byte("^")
local BYTE_DOLLAR = string.byte("$")
local BYTE_BACKSLASH = string.byte("\\")
local BYTE_DOT = string.byte(".")
local BYTE_STAR = string.byte("*")
local BYTE_PLUS = string.byte("+")
local BYTE_QUESTION = string.byte("?")
local BYTE_LPAREN = string.byte("(")
local BYTE_RPAREN = string.byte(")")
local BYTE_LBRACKET = string.byte("[")
local BYTE_RBRACKET = string.byte("]")
local BYTE_LBRACE = string.byte("{")
local BYTE_RBRACE = string.byte("}")
local BYTE_PIPE = string.byte("|")
local BYTE_DASH = string.byte("-")
local BYTE_COLON = string.byte(":")
local BYTE_COMMA = string.byte(",")
local BYTE_0 = string.byte("0")
local BYTE_9 = string.byte("9")
local BYTE_A = string.byte("A")
local BYTE_Z = string.byte("Z")
local BYTE_a = string.byte("a")
local BYTE_z = string.byte("z")
local BYTE_UNDERSCORE = string.byte("_")

local CONTROL_ESCAPES: { [number]: number } = {
	[string.byte("n")] = 10,
	[string.byte("r")] = 13,
	[string.byte("t")] = 9,
	[string.byte("f")] = 12,
	[string.byte("v")] = 11,
}

local SHORTHANDS: { [number]: string } = {
	[string.byte("d")] = "d",
	[string.byte("D")] = "D",
	[string.byte("w")] = "w",
	[string.byte("W")] = "W",
	[string.byte("s")] = "s",
	[string.byte("S")] = "S",
}

local LITERAL_ESCAPES: { [number]: boolean } = {}
for _, ch in string.split("^$\\.*+?()[]{}|/-,:=!<>@#%&~`'\"", "") do
	if ch ~= "" then
		LITERAL_ESCAPES[string.byte(ch)] = true
	end
end

local UNSUPPORTED_ESCAPES: { [number]: string } = {
	[string.byte("b")] = 'word boundary "\\b"',
	[string.byte("B")] = 'word boundary "\\B"',
	[string.byte("p")] = 'Unicode property escape "\\p"',
	[string.byte("P")] = 'Unicode property escape "\\P"',
	[string.byte("k")] = 'named backreference "\\k"',
	[string.byte("x")] = 'hex escape "\\x"',
	[string.byte("u")] = 'Unicode escape "\\u"',
	[string.byte("c")] = 'control escape "\\c"',
}

local WHITESPACE: { [number]: boolean } = {
	[9] = true,
	[10] = true,
	[11] = true,
	[12] = true,
	[13] = true,
	[32] = true,
	[0x00A0] = true,
	[0x1680] = true,
	[0x2028] = true,
	[0x2029] = true,
	[0x202F] = true,
	[0x205F] = true,
	[0x3000] = true,
	[0xFEFF] = true,
}

local function toCodePoints(text: string): { number }?
	if utf8.len(text) == nil then
		return nil
	end
	local points = {}
	for _, cp in utf8.codes(text) do
		table.insert(points, cp)
	end
	return points
end

local function charText(cp: number): string
	return utf8.char(cp)
end

local function isDigit(cp: number): boolean
	return cp >= BYTE_0 and cp <= BYTE_9
end

local function isWord(cp: number): boolean
	return (cp >= BYTE_a and cp <= BYTE_z) or (cp >= BYTE_A and cp <= BYTE_Z) or (cp >= BYTE_0 and cp <= BYTE_9) or cp == BYTE_UNDERSCORE
end

local function isSpace(cp: number): boolean
	return WHITESPACE[cp] == true or (cp >= 0x2000 and cp <= 0x200A)
end

local function matchesShorthand(name: string, cp: number): boolean
	if name == "d" then
		return isDigit(cp)
	elseif name == "D" then
		return not isDigit(cp)
	elseif name == "w" then
		return isWord(cp)
	elseif name == "W" then
		return not isWord(cp)
	elseif name == "s" then
		return isSpace(cp)
	elseif name == "S" then
		return not isSpace(cp)
	end
	return false
end

local function matchesClass(atom: ClassAtom, cp: number): boolean
	local hit = atom.chars[cp] == true
	if not hit then
		for _, range in atom.ranges do
			if cp >= range[1] and cp <= range[2] then
				hit = true
				break
			end
		end
	end
	if not hit then
		for _, name in atom.shorthands do
			if matchesShorthand(name, cp) then
				hit = true
				break
			end
		end
	end
	return if atom.negated then not hit else hit
end

local function isSingleStep(node: Node): boolean
	local k = node.kind
	return k == "char" or k == "any" or k == "shorthand" or k == "class"
end

local function matchesSingleStep(node: Node, cp: number): boolean
	local k = node.kind
	if k == "char" then
		return cp == node.code
	elseif k == "any" then
		return cp ~= 10 and cp ~= 13 and cp ~= 0x2028 and cp ~= 0x2029
	elseif k == "shorthand" then
		return matchesShorthand(node.shorthand :: string, cp)
	elseif k == "class" then
		return matchesClass(node.class :: ClassAtom, cp)
	end
	return false
end

local function parse(pattern: string): (Node?, string?)
	local points = toCodePoints(pattern)
	if not points then
		return nil, `pattern "{pattern}" is not valid UTF-8`
	end
	local len = #points
	local at = 1

	local function fail(reason: string): (any, string)
		return nil, `unsupported pattern "{pattern}": {reason}`
	end

	local function decodeEscape(): (string?, number?, string?)
		if at > len then
			return nil, nil, `unsupported pattern "{pattern}": trailing backslash`
		end
		local cp = points[at]
		at += 1
		local short = SHORTHANDS[cp]
		if short then
			return short, nil, nil
		end
		local ctrl = CONTROL_ESCAPES[cp]
		if ctrl then
			return nil, ctrl, nil
		end
		if LITERAL_ESCAPES[cp] then
			return nil, cp, nil
		end
		if isDigit(cp) then
			return nil, nil, `unsupported pattern "{pattern}": backreference or octal escape "\\{charText(cp)}" is not supported`
		end
		local known = UNSUPPORTED_ESCAPES[cp]
		if known then
			return nil, nil, `unsupported pattern "{pattern}": {known} is not supported`
		end
		return nil, nil, `unsupported pattern "{pattern}": escape "\\{charText(cp)}" is not supported`
	end

	local function parseClass(): (Node?, string?)
		local negated = false
		if at <= len and points[at] == BYTE_CARET then
			negated = true
			at += 1
		end
		local chars: { [number]: boolean } = {}
		local ranges: { { number } } = {}
		local shorthands: { string } = {}
		while at <= len do
			if points[at] == BYTE_RBRACKET then
				at += 1
				return { kind = "class", class = { chars = chars, ranges = ranges, shorthands = shorthands, negated = negated } }, nil
			end
			local leftShort: string? = nil
			local leftCode: number? = nil
			if points[at] == BYTE_BACKSLASH then
				at += 1
				local short, code, err = decodeEscape()
				if err then
					return nil, err
				end
				leftShort, leftCode = short, code
			else
				leftCode = points[at]
				at += 1
			end

			if at + 1 <= len and points[at] == BYTE_DASH and points[at + 1] ~= BYTE_RBRACKET then
				at += 1
				local rightShort: string? = nil
				local rightCode: number? = nil
				if points[at] == BYTE_BACKSLASH then
					at += 1
					local short, code, err = decodeEscape()
					if err then
						return nil, err
					end
					rightShort, rightCode = short, code
				else
					rightCode = points[at]
					at += 1
				end
				if leftShort or rightShort or not leftCode or not rightCode then
					return fail("character range cannot use a shorthand class")
				end
				local lo, hi = leftCode :: number, rightCode :: number
				if lo > hi then
					return fail(`invalid character range "{charText(lo)}-{charText(hi)}"`)
				end
				table.insert(ranges, { lo, hi })
			elseif leftShort then
				table.insert(shorthands, leftShort)
			elseif leftCode then
				chars[leftCode] = true
			end
		end
		return fail("unclosed character class")
	end

	local function parseBraceQuantifier(): (number?, number?, string?)
		local start = at
		local minDigits = {}
		while at <= len and isDigit(points[at]) do
			table.insert(minDigits, charText(points[at]))
			at += 1
		end
		if #minDigits == 0 then
			return nil, nil, `unsupported pattern "{pattern}": invalid quantifier at position {start}`
		end
		local minVal = tonumber(table.concat(minDigits)) :: number
		if at <= len and points[at] == BYTE_RBRACE then
			at += 1
			return minVal, minVal, nil
		end
		if at <= len and points[at] == BYTE_COMMA then
			at += 1
			if at <= len and points[at] == BYTE_RBRACE then
				at += 1
				return minVal, math.huge, nil
			end
			local maxDigits = {}
			while at <= len and isDigit(points[at]) do
				table.insert(maxDigits, charText(points[at]))
				at += 1
			end
			if #maxDigits > 0 and at <= len and points[at] == BYTE_RBRACE then
				at += 1
				local maxVal = tonumber(table.concat(maxDigits)) :: number
				if maxVal < minVal then
					return nil, nil, `unsupported pattern "{pattern}": quantifier range \{{minVal},{maxVal}\} is out of order`
				end
				return minVal, maxVal, nil
			end
		end
		return nil, nil, `unsupported pattern "{pattern}": invalid quantifier at position {start}`
	end

	local parseAlternation: () -> (Node?, string?)

	local function parseAtom(): (Node?, string?)
		local cp = points[at]
		at += 1
		if cp == BYTE_LPAREN then
			if at <= len and points[at] == BYTE_QUESTION then
				if at + 1 <= len and points[at + 1] == BYTE_COLON then
					at += 2
				else
					local marker = if at + 1 <= len then charText(points[at + 1]) else ""
					if marker == "=" or marker == "!" then
						return fail(`lookahead "(?{marker}...)" is not supported`)
					elseif marker == "<" then
						local nextChar = if at + 2 <= len then charText(points[at + 2]) else ""
						if nextChar == "=" or nextChar == "!" then
							return fail(`lookbehind "(?<{nextChar}...)" is not supported`)
						end
						return fail('named capture group "(?<...)" is not supported')
					end
					return fail(`group construct "(?{marker}..." is not supported`)
				end
			end
			local inner, err = parseAlternation()
			if err then
				return nil, err
			end
			if at > len or points[at] ~= BYTE_RPAREN then
				return fail("unclosed group")
			end
			at += 1
			return inner, nil
		elseif cp == BYTE_LBRACKET then
			return parseClass()
		elseif cp == BYTE_BACKSLASH then
			local short, code, err = decodeEscape()
			if err then
				return nil, err
			end
			if short then
				return { kind = "shorthand", shorthand = short }, nil
			end
			return { kind = "char", code = code }, nil
		elseif cp == BYTE_CARET then
			return { kind = "start" }, nil
		elseif cp == BYTE_DOLLAR then
			return { kind = "end" }, nil
		elseif cp == BYTE_DOT then
			return { kind = "any" }, nil
		elseif cp == BYTE_STAR or cp == BYTE_PLUS or cp == BYTE_QUESTION or cp == BYTE_LBRACE then
			return fail(`nothing to repeat before "{charText(cp)}"`)
		elseif cp == BYTE_RBRACE then
			return fail('unexpected "}" (escape as "\\}")')
		end
		return { kind = "char", code = cp }, nil
	end

	local function parseSequence(): ({ Node }?, string?)
		local out: { Node } = {}
		while at <= len and points[at] ~= BYTE_PIPE and points[at] ~= BYTE_RPAREN do
			local atom, err = parseAtom()
			if err or not atom then
				return nil, err
			end
			local minVal: number? = nil
			local maxVal: number? = nil
			if at <= len then
				local q = points[at]
				if q == BYTE_QUESTION then
					at += 1
					minVal, maxVal = 0, 1
				elseif q == BYTE_STAR then
					at += 1
					minVal, maxVal = 0, math.huge
				elseif q == BYTE_PLUS then
					at += 1
					minVal, maxVal = 1, math.huge
				elseif q == BYTE_LBRACE then
					at += 1
					local qMin, qMax, qErr = parseBraceQuantifier()
					if qErr then
						return nil, qErr
					end
					minVal, maxVal = qMin, qMax
				end
			end
			if minVal ~= nil then
				if atom.kind == "start" or atom.kind == "end" then
					return fail("cannot quantify an anchor")
				end
				local lazy = false
				if at <= len and points[at] == BYTE_QUESTION then
					lazy = true
					at += 1
				end
				if at <= len and (points[at] == BYTE_STAR or points[at] == BYTE_PLUS or points[at] == BYTE_QUESTION or points[at] == BYTE_LBRACE) then
					return fail(`unexpected quantifier "{charText(points[at])}"`)
				end
				local wrapped: Node = { kind = "repeat", node = atom :: Node, min = minVal, max = maxVal, lazy = lazy }
				atom = wrapped
			end
			table.insert(out, atom)
		end
		return out, nil
	end

	parseAlternation = function(): (Node?, string?)
		local first, err = parseSequence()
		if err or not first then
			return nil, err
		end
		local alternatives: { { Node } } = { first }
		while at <= len and points[at] == BYTE_PIPE do
			at += 1
			local branch, branchErr = parseSequence()
			if branchErr or not branch then
				return nil, branchErr
			end
			table.insert(alternatives, branch)
		end
		return { kind = "group", alternatives = alternatives }, nil
	end

	local root, err = parseAlternation()
	if err or not root then
		return nil, err
	end
	if at <= len then
		return fail(`unexpected "{charText(points[at])}" at position {at}`)
	end
	return root, nil
end

local matchNode: (node: Node, points: { number }, at: number, k: (number) -> boolean) -> boolean

local function matchSequence(nodes: { Node }, index: number, points: { number }, at: number, k: (number) -> boolean): boolean
	if index > #nodes then
		return k(at)
	end
	return matchNode(nodes[index], points, at, function(nextAt: number): boolean
		return matchSequence(nodes, index + 1, points, nextAt, k)
	end)
end

matchNode = function(node: Node, points: { number }, at: number, k: (number) -> boolean): boolean
	local kind = node.kind
	if kind == "group" then
		for _, alternative in node.alternatives :: { { Node } } do
			if matchSequence(alternative, 1, points, at, k) then
				return true
			end
		end
		return false
	elseif isSingleStep(node) then
		local cp = points[at]
		return cp ~= nil and matchesSingleStep(node, cp) and k(at + 1)
	elseif kind == "start" then
		return at == 1 and k(at)
	elseif kind == "end" then
		return at == #points + 1 and k(at)
	end

	-- Repetition: iterative for single-step atoms so long strings stay O(1) stack.
	local inner = node.node :: Node
	local minVal = node.min :: number
	local maxVal = node.max :: number
	local lazy = node.lazy == true
	if isSingleStep(inner) then
		local limit = #points - at + 1
		if maxVal < limit then
			limit = maxVal
		end
		local reached = 0
		while reached < limit and matchesSingleStep(inner, points[at + reached]) do
			reached += 1
		end
		if reached < minVal then
			return false
		end
		if lazy then
			for count = minVal, reached do
				if k(at + count) then
					return true
				end
			end
		else
			for count = reached, minVal, -1 do
				if k(at + count) then
					return true
				end
			end
		end
		return false
	end

	local function step(from: number, count: number): boolean
		if count >= minVal and lazy then
			if k(from) then
				return true
			end
		end
		if count < maxVal then
			local matched = matchNode(inner, points, from, function(nextAt: number): boolean
				-- Stop repeating zero-width matches once `minVal` is satisfied.
				if nextAt == from and count >= minVal then
					return false
				end
				return step(nextAt, count + 1)
			end)
			if matched then
				return true
			end
		end
		if count >= minVal and not lazy then
			return k(from)
		end
		return false
	end
	return step(at, 0)
end

-- Compiles `pattern` into a matcher, or returns nil and why it was refused.
function regex.compile(pattern: string): (Matcher?, string?)
	local root, err = parse(pattern)
	if err or not root then
		return nil, err
	end
	local compiled = root :: Node
	local function accept(_at: number): boolean
		return true
	end
	return function(text: string): boolean
		local points = toCodePoints(text)
		if not points then
			return false
		end
		for start = 1, #points + 1 do
			if matchNode(compiled, points, start, accept) then
				return true
			end
		end
		return false
	end,
		nil
end

-- Tests `text` against `pattern`; returns nil and a reason when `pattern` is refused.
function regex.test(pattern: string, text: string): (boolean?, string?)
	local matcher, err = regex.compile(pattern)
	if err or not matcher then
		return nil, err
	end
	return matcher(text), nil
end

return table.freeze(regex)
