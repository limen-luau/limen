--!strict
-- The comments in a source file, by line: which lines are comment, of which
-- kind, and which run together as one block, for Rust and Luau. A comment
-- after code on the same line counts as a line of its own block. Strings are
-- skipped, so `"https://..."` is not a comment.
--
-- A doc comment documents an API: in Rust `///`, `//!`, `/** */` and
-- `/*! */`; in Luau `---`. Module documentation is a file's opening block, the
-- comment lines in a row that start it with no code before them, whatever
-- their markers, as Rust's `//!`, Python's module docstring and Go's package
-- comment document the file they open. Every other comment explains an
-- implementation: in Rust `//` and `/* */`, in Luau `--` and `--[[ ]]`. Lines
-- of one kind in a row make a block; a line of another kind starts a new one.
--
-- And the planning references a comment can hold: a milestone, a sprint, a
-- step or an ADR, which name notes no reader of the code can open. Pure Luau.

export type Kind = "doc" | "module" | "implementation"

export type Line = {
	-- The line's number in the file, from 1.
	line: number,
	-- The comment's text on that line, markers included.
	text: string,
	kind: Kind,
	-- Lines in a row that are comment of one kind share a block number.
	block: number,
}

local comments = {}

-- The language a path's extension names, or nil for one this does not read.
function comments.language(path: string): ("rust" | "luau")?
	if string.match(path, "%.rs$") then
		return "rust"
	elseif string.match(path, "%.luau?$") then
		return "luau"
	end
	return nil
end

-- Where a line comment starts in `line`, outside any string, or nil.
local function lineComment(line: string, marker: string, quotes: string): number?
	local quote: string? = nil
	local index = 1
	while index <= #line do
		local char = string.sub(line, index, index)
		if quote then
			if char == "\\" then
				index += 1
			elseif char == quote then
				quote = nil
			end
		elseif string.find(quotes, char, 1, true) then
			quote = char
		elseif string.sub(line, index, index + #marker - 1) == marker then
			return index
		end
		index += 1
	end
	return nil
end

-- The kind of the comment that starts `comment`, its marker first.
function comments.kind(language: "rust" | "luau", comment: string): Kind
	if language == "rust" then
		local doc = string.match(comment, "^///[^/]") or comment == "///" or string.match(comment, "^//!")
			or string.match(comment, "^/%*%*[^%*/]") or comment == "/**" or string.match(comment, "^/%*!")
		return if doc then "doc" else "implementation"
	end
	local doc = string.match(comment, "^%-%-%-[^%-]") or comment == "---"
	return if doc then "doc" else "implementation"
end

-- Every comment line of `text`, read as `path`'s language.
function comments.lines(path: string, text: string): { Line }
	local language = comments.language(path)
	local out: { Line } = {}
	if not language then
		return out
	end
	local marker = if language == "rust" then "//" else "--"
	local quotes = if language == "rust" then '"' else "\"'`"
	local block, previous, previousKind = 0, -1, nil :: Kind?
	-- What closes the block comment the reader is inside, if it is inside one,
	-- and that comment's kind.
	local closing: string? = nil
	local closingKind: Kind = "implementation"
	-- Whether the file's opening block may still be going: no code yet, and
	-- no gap after a comment line.
	local opening = true
	local number = 0
	for line in string.gmatch(string.gsub(text, "\r\n", "\n") .. "\n", "([^\n]*)\n") do
		number += 1
		local comment: string? = nil
		local kind: Kind = closingKind
		-- Where the comment starts on the line; text before it is code.
		local start = 1
		if closing then
			comment = line
			if string.find(line, closing, 1, true) then
				closing = nil
			end
		elseif number == 1 and string.sub(line, 1, 2) == "#!" then
			-- A shebang line is neither code nor comment.
			continue
		else
			local open, close
			if language == "rust" then
				local at = lineComment(line, "/*", quotes)
				local lineAt = lineComment(line, marker, quotes)
				if at and (not lineAt or at < lineAt) then
					open, close = at, "*/"
				end
			else
				local at = lineComment(line, "--", quotes)
				local equals = if at then string.match(line, "^%-%-%[(=*)%[", at) else nil
				if at and equals then
					open, close = at, `]{equals}]`
				end
			end
			if open and close then
				comment = string.sub(line, open)
				start = open
				kind = comments.kind(language, comment :: string)
				if not string.find(string.sub(line, open + 2), close, 1, true) then
					closing, closingKind = close, kind
				end
			else
				local at = lineComment(line, marker, quotes)
				if at then
					comment = string.sub(line, at)
					start = at
					kind = comments.kind(language, comment :: string)
				end
			end
		end
		local code = string.find(if comment then string.sub(line, 1, start - 1) else line, "%S") ~= nil
		if code or (not comment and previous > 0) then
			opening = false
		elseif comment and opening then
			kind = "module"
			if closing then
				closingKind = "module"
			end
		end
		if comment then
			if previous ~= number - 1 or previousKind ~= kind then
				block += 1
			end
			previous, previousKind = number, kind
			table.insert(out, { line = number, text = comment, kind = kind, block = block })
		end
	end
	return out
end

-- Each block's line count, by block number.
function comments.blocks(lines: { Line }): { [number]: number }
	local sizes: { [number]: number } = {}
	for _, entry in lines do
		sizes[entry.block] = (sizes[entry.block] or 0) + 1
	end
	return sizes
end

-- The planning references in `text`: a milestone, sprint or step by its number
-- or letter, and an ADR by its number.
function comments.references(text: string): { string }
	local found = {}
	for _, pattern in {
		"%f[%a][Mm]ilestones?%s+%d+",
		"%f[%a][Ss]prints?%s+%d+",
		"%f[%a][Ss]teps?%s+%u%f[^%w]",
		"%f[%a][Ss]teps?%s+%d+",
		"%f[%a]ADR%-?%d+",
	} do
		for match in string.gmatch(text, pattern) do
			table.insert(found, match)
		end
	end
	return found
end

return table.freeze(comments)
