--!strict
-- A regular expression matcher for the witnesses of the allow lists a
-- launcher gives a client that matches commands by regular expression: as
-- much of the syntax as those lists use, read as RE2 and its kin read it.
-- Groups with alternatives, `?`, `*` and `+`, character classes with ranges
-- and negation, `.`, `^` and `$`, and escapes, `\r`, `\n` and `\t` among
-- them. Backtracking, which is enough for a command line.

local regex = {}

type Node = {
	kind: string,
	char: string?,
	-- A class: its characters and ranges, and whether it is negated.
	set: { [string]: boolean }?,
	ranges: { { string } }?,
	negated: boolean?,
	-- A group's alternatives, each a sequence; a quantifier's node and its kind.
	alternatives: { { Node } }?,
	node: Node?,
	quantifier: string?,
}

local ESCAPES: { [string]: string } = { r = "\r", n = "\n", t = "\t" }

local function parse(pattern: string): Node
	local at = 1
	local function peek(): string
		return string.sub(pattern, at, at)
	end
	local alternation: () -> Node
	local function atom(): Node
		local char = peek()
		at += 1
		if char == "(" then
			local inner = alternation()
			if peek() ~= ")" then
				error(`unclosed group in {pattern}`)
			end
			at += 1
			return inner
		elseif char == "[" then
			local set: { [string]: boolean }, ranges: { { string } } = {}, {}
			local negated = peek() == "^"
			if negated then
				at += 1
			end
			local first = true
			while peek() ~= "]" or first do
				first = false
				local c = peek()
				if c == "" then
					error(`unclosed class in {pattern}`)
				end
				at += 1
				if c == "\\" then
					local e = peek()
					at += 1
					c = ESCAPES[e] or e
				end
				if peek() == "-" and string.sub(pattern, at + 1, at + 1) ~= "]" then
					local high = string.sub(pattern, at + 1, at + 1)
					at += 2
					table.insert(ranges, { c, high })
				else
					set[c] = true
				end
			end
			at += 1
			return { kind = "class", set = set, ranges = ranges, negated = negated }
		elseif char == "\\" then
			local e = peek()
			at += 1
			return { kind = "char", char = ESCAPES[e] or e }
		elseif char == "^" then
			return { kind = "start" }
		elseif char == "$" then
			return { kind = "end" }
		elseif char == "." then
			return { kind = "any" }
		end
		return { kind = "char", char = char }
	end
	local function sequence(): { Node }
		local out: { Node } = {}
		while at <= #pattern and peek() ~= "|" and peek() ~= ")" do
			local node = atom()
			local q = peek()
			if q == "?" or q == "*" or q == "+" then
				at += 1
				local wrapped: Node = { kind = "repeat", node = node, quantifier = q }
				node = wrapped
			end
			table.insert(out, node)
		end
		return out
	end
	alternation = function(): Node
		local alternatives = { sequence() }
		while peek() == "|" do
			at += 1
			table.insert(alternatives, sequence())
		end
		return { kind = "group", alternatives = alternatives }
	end
	local root = alternation()
	if at <= #pattern then
		error(`unexpected {peek()} at {at} in {pattern}`)
	end
	return root
end

local function inClass(node: Node, c: string): boolean
	local found = (node.set :: { [string]: boolean })[c] == true
	for _, range in node.ranges :: { { string } } do
		found = found or (c >= range[1] and c <= range[2])
	end
	return if node.negated then not found else found
end

local match: (node: Node, text: string, at: number, k: (number) -> boolean) -> boolean

local function sequence(nodes: { Node }, index: number, text: string, at: number, k: (number) -> boolean): boolean
	if index > #nodes then
		return k(at)
	end
	return match(nodes[index], text, at, function(next: number): boolean
		return sequence(nodes, index + 1, text, next, k)
	end)
end

match = function(node: Node, text: string, at: number, k: (number) -> boolean): boolean
	local kind = node.kind
	if kind == "group" then
		for _, alternative in node.alternatives :: { { Node } } do
			if sequence(alternative, 1, text, at, k) then
				return true
			end
		end
		return false
	elseif kind == "char" then
		return string.sub(text, at, at) == node.char and k(at + 1)
	elseif kind == "any" then
		local c = string.sub(text, at, at)
		return c ~= "" and c ~= "\n" and k(at + 1)
	elseif kind == "class" then
		local c = string.sub(text, at, at)
		return c ~= "" and inClass(node, c) and k(at + 1)
	elseif kind == "start" then
		return at == 1 and k(at)
	elseif kind == "end" then
		return at == #text + 1 and k(at)
	end
	-- A repeat, greedy.
	local inner = node.node :: Node
	if node.quantifier == "?" then
		return match(inner, text, at, k) or k(at)
	end
	local function more(from: number): boolean
		return match(inner, text, from, function(next: number): boolean
			return next > from and more(next)
		end) or k(from)
	end
	if node.quantifier == "+" then
		return match(inner, text, at, function(next: number): boolean
			return more(next)
		end)
	end
	return more(at)
end

-- Whether `pattern` matches `text` from its first character, as an anchored
-- pattern matches the whole of it.
function regex.matches(pattern: string, text: string): boolean
	return match(parse(pattern), text, 1, function(_at: number): boolean
		return true
	end)
end

-- The pattern inside an allow list entry such as `command(regex:<pattern>)`.
function regex.inside(entry: string): string
	return string.match(entry, "^command%(regex:(.*)%)$") or entry
end

return table.freeze(regex)
