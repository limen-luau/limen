--!strict
-- Templates in a subset of Mustache, logic-less, so a pack can say how a
-- record reads without code. Pure Luau.
--
--   {{name}}         the value, made safe inline in Markdown: line breaks
--                    become spaces and `|` is escaped, so it fits a table cell
--   {{{name}}}       the value as it is
--   {{#name}}...{{/name}}
--                    once per item of a list, once with the value as context
--                    when it is anything else that is set, else not at all
--   {{^name}}...{{/name}}
--                    once when the value is unset, false, empty or ""
--   {{! text}}       nothing
--
-- A name is looked up in the innermost context that has its first part,
-- then followed by its other parts, as `a.b.c`, where a number is a list's
-- item, as `a.1`; `.` is the context itself.
-- A section or comment tag alone on its line takes the line with it, as
-- Mustache's standalone tags do.

local template = {}

-- A token is text, a value, a section's open or its close; a node is text, a
-- value or a section with its children.
type Token = { kind: "text" | "value" | "open" | "close", text: string?, name: string?, raw: boolean?, inverted: boolean? }

type Node = { kind: "text" | "value" | "section", text: string?, name: string?, raw: boolean?, inverted: boolean?, children: { Node }? }

local function trim(text: string): string
	return string.match(text, "^%s*(.-)%s*$") :: string
end

-- The template's tokens, with standalone tags' lines taken out.
local function tokenize(source: string): { Token }
	local tokens: { Token } = {}
	local text = string.gsub(source, "\r\n", "\n") :: string
	local at = 1
	while at <= #text do
		local open = string.find(text, "{{", at, true)
		if not open then
			table.insert(tokens, { kind = "text", text = string.sub(text, at) } :: Token)
			break
		end
		local triple = string.sub(text, open, open + 2) == "{{{"
		local closer = if triple then "}}}" else "}}"
		local close = string.find(text, closer, open + #closer, true)
		if not close then
			error(`an unclosed tag at byte {open}`, 0)
		end
		local inner = string.sub(text, open + #closer, close - 1)
		local after = close + #closer
		local sigil = string.sub(inner, 1, 1)
		local standalone = not triple and (sigil == "#" or sigil == "^" or sigil == "/" or sigil == "!")
		local before = string.sub(text, at, open - 1)
		if standalone then
			-- Alone on its line: whitespace before it back to a line start, and
			-- whitespace after it up to a line end.
			local lineStart = string.match(before, "\n[ \t]*$") or (if at == 1 or string.sub(text, at - 1, at - 1) == "\n" then string.match(before, "^[ \t]*$") else nil)
			local rest = string.match(text, "^[ \t]*\n", after) or string.match(text, "^[ \t]*$", after)
			if lineStart and rest then
				before = string.sub(before, 1, #before - #lineStart + (if string.sub(lineStart, 1, 1) == "\n" then 1 else 0))
				after += #rest
			end
		end
		if before ~= "" then
			table.insert(tokens, { kind = "text", text = before } :: Token)
		end
		if triple then
			table.insert(tokens, { kind = "value", name = trim(inner), raw = true } :: Token)
		elseif sigil == "#" or sigil == "^" then
			table.insert(tokens, { kind = "open", name = trim(string.sub(inner, 2)), inverted = sigil == "^" } :: Token)
		elseif sigil == "/" then
			table.insert(tokens, { kind = "close", name = trim(string.sub(inner, 2)) } :: Token)
		elseif sigil == "&" then
			table.insert(tokens, { kind = "value", name = trim(string.sub(inner, 2)), raw = true } :: Token)
		elseif sigil ~= "!" then
			table.insert(tokens, { kind = "value", name = trim(inner), raw = false } :: Token)
		end
		at = after
	end
	return tokens
end

local function parse(tokens: { Token }): { Node }
	local root: { Node } = {}
	local stack: { { name: string, children: { Node } } } = { { name = "", children = root } }
	for _, token in tokens do
		local top = stack[#stack]
		if token.kind == "open" then
			local children: { Node } = {}
			table.insert(top.children, { kind = "section", name = token.name, inverted = token.inverted, children = children } :: Node)
			table.insert(stack, { name = token.name :: string, children = children })
		elseif token.kind == "close" then
			if #stack == 1 or top.name ~= token.name then
				error(`{"{{"}/{token.name}{"}}"} closes {if #stack == 1 then "no section" else top.name}`, 0)
			end
			table.remove(stack)
		elseif token.kind == "text" then
			table.insert(top.children, { kind = "text", text = token.text } :: Node)
		else
			table.insert(top.children, { kind = "value", name = token.name, raw = token.raw } :: Node)
		end
	end
	if #stack > 1 then
		error(`the section {stack[#stack].name} is never closed`, 0)
	end
	return root
end

local function isList(value: unknown): boolean
	return typeof(value) == "table" and (next(value :: any) == nil or (value :: any)[1] ~= nil)
end

local function lookup(stack: { unknown }, name: string): unknown
	if name == "." then
		return stack[#stack]
	end
	local first = string.match(name, "^[^%.]+") :: string
	local value: unknown = nil
	for index = #stack, 1, -1 do
		local context = stack[index]
		if typeof(context) == "table" and not isList(context) and (context :: any)[first] ~= nil then
			value = (context :: any)[first]
			break
		end
	end
	-- A part that is a number indexes a list, as `items.1` is its first item.
	for part in string.gmatch(string.sub(name, #first + 2), "[^%.]+") do
		if typeof(value) ~= "table" then
			return nil
		end
		value = (value :: any)[tonumber(part) or part]
	end
	return value
end

local function falsy(value: unknown): boolean
	return value == nil or value == false or value == "" or (isList(value) and next(value :: any) == nil)
end

local function show(value: unknown, raw: boolean): string
	if value == nil then
		return ""
	end
	local text = tostring(value)
	if raw then
		return text
	end
	return (string.gsub(string.gsub(text, "\r?\n", " "), "|", "\\|"))
end

local function render(nodes: { Node }, stack: { unknown }, out: { string })
	for _, node in nodes do
		if node.kind == "text" then
			table.insert(out, node.text :: string)
		elseif node.kind == "value" then
			table.insert(out, show(lookup(stack, node.name :: string), node.raw == true))
		else
			local value = lookup(stack, node.name :: string)
			if node.inverted then
				if falsy(value) then
					render(node.children :: { Node }, stack, out)
				end
			elseif not falsy(value) then
				for _, item in if isList(value) then value :: { unknown } else { value } do
					table.insert(stack, item)
					render(node.children :: { Node }, stack, out)
					table.remove(stack)
				end
			end
		end
	end
end

-- `source` rendered with `data`, or an error naming what is malformed.
function template.render(source: string, data: unknown): string
	local out: { string } = {}
	render(parse(tokenize(source)), { data }, out)
	return table.concat(out)
end

return table.freeze(template)
