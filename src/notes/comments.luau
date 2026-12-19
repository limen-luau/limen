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

-- The comment policy rule that caps an implementation comment block.
local IMPLEMENTATION_LINES = "implementation-lines"

-- The commit policy rule whose patterns name a project's private planning.
local PLANNING = "planning-references"

comments.IMPLEMENTATION_LINES = IMPLEMENTATION_LINES
comments.PLANNING = PLANNING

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

-- The line numbers `diff -U0` says were added.
function comments.added(diff: string): { [number]: boolean }
	local lines: { [number]: boolean } = {}
	for start, count in string.gmatch(diff, "\n@@ %-%d+,?%d* %+(%d+),?(%d*) @@") do
		local first, n = tonumber(start) :: number, if count == "" then 1 else tonumber(count) :: number
		for line = first, first + n - 1 do
			lines[line] = true
		end
	end
	return lines
end

-- Every way the comments in `text` break the rules, judging only the lines
-- in `added`. `maxLines` caps implementation comment blocks alone.
function comments.findings(path: string, text: string, added: { [number]: boolean }, maxLines: number?, vocabulary: { string }): { string }
	local found: { string } = {}
	local lines = comments.lines(path, text)
	local sizes = comments.blocks(lines)
	local reported: { [number]: boolean } = {}
	for _, entry in lines do
		if added[entry.line] then
			for _, reference in comments.references(entry.text) do
				table.insert(found, `{path}:{entry.line} names {reference}: {entry.text}`)
			end
			for _, pattern in vocabulary do
				local hit = string.match(entry.text, pattern)
				if hit then
					table.insert(found, `{path}:{entry.line} uses the planning term "{hit}": {entry.text}`)
				end
			end
			local size = sizes[entry.block]
			if entry.kind == "implementation" and maxLines and size > maxLines and not reported[entry.block] then
				reported[entry.block] = true
				table.insert(found, `{path}:{entry.line} is in a block of {size} implementation comment lines, more than {maxLines}; move the reasons to a note`)
			end
		end
	end
	return found
end

type PolicyLike = { rules: { { [string]: any } } }

-- The most lines an implementation comment block may run to, from a composed
-- comment policy, or nil when it sets no limit.
function comments.limit(policy: PolicyLike?): number?
	for _, rule in if policy then policy.rules else {} do
		if rule.check == IMPLEMENTATION_LINES and typeof(rule.max) == "number" then
			return rule.max
		end
	end
	return nil
end

-- What is wrong with a composed comment policy: a check nothing evaluates,
-- or a limit that is not a whole number of lines.
function comments.validate(policy: PolicyLike): { string }
	local problems = {}
	for _, rule in policy.rules do
		if rule.check ~= IMPLEMENTATION_LINES then
			table.insert(problems, `policies.comments: rule {rule.id} checks {tostring(rule.check)}, and the only check is {IMPLEMENTATION_LINES}`)
		elseif typeof(rule.max) ~= "number" or rule.max < 1 or rule.max % 1 ~= 0 then
			table.insert(problems, `policies.comments: rule {rule.id}: max is the most lines an implementation comment block may run to, a whole number above zero`)
		end
	end
	return problems
end

-- The patterns of a composed commit policy's planning references rule.
function comments.vocabulary(policy: PolicyLike?): { string }
	local out: { string } = {}
	for _, rule in if policy then policy.rules else {} do
		if rule.id == PLANNING then
			for _, entry in rule.patterns or {} do
				table.insert(out, entry.pattern)
			end
		end
	end
	return out
end

return table.freeze(comments)
