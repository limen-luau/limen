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

export type Limits = {
	implementation: number?,
	module: number?,
	doc: number?,
	docPublic: boolean?,
}

type Language = "rust" | "luau"

local comments = {}

-- The comment policy rules that cap each kind of comment block.
local IMPLEMENTATION_LINES = "implementation-lines"
local MODULE_LINES = "module-lines"
local DOC_LINES = "doc-lines"

-- The commit policy rule whose patterns name a project's private planning.
local PLANNING = "planning-references"

local KNOWN_CHECKS: { [string]: boolean } = {
	[IMPLEMENTATION_LINES] = true,
	[MODULE_LINES] = true,
	[DOC_LINES] = true,
}

local LUAU_KEYWORDS: { [string]: boolean } = {
	["and"] = true,
	["break"] = true,
	["do"] = true,
	["else"] = true,
	["elseif"] = true,
	["end"] = true,
	["false"] = true,
	["for"] = true,
	["function"] = true,
	["if"] = true,
	["in"] = true,
	["local"] = true,
	["nil"] = true,
	["not"] = true,
	["or"] = true,
	["repeat"] = true,
	["return"] = true,
	["then"] = true,
	["true"] = true,
	["until"] = true,
	["while"] = true,
}

comments.IMPLEMENTATION_LINES = IMPLEMENTATION_LINES
comments.MODULE_LINES = MODULE_LINES
comments.DOC_LINES = DOC_LINES
comments.PLANNING = PLANNING

-- The language a path's extension names, or nil for one this does not read.
function comments.language(path: string): Language?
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

-- Whether a comment starting with `///` or `/**` is an outer doc comment
-- attached to the following item rather than an inner module header.
local function isOuterDoc(comment: string): boolean
	return string.match(comment, "^///[^/]") ~= nil
		or comment == "///"
		or string.match(comment, "^/%*%*[^%*/]") ~= nil
		or comment == "/**"
end

-- The kind of the comment that starts `comment`, its marker first.
function comments.kind(language: Language, comment: string): Kind
	if language == "rust" then
		local doc = isOuterDoc(comment) or string.match(comment, "^//!") ~= nil or string.match(comment, "^/%*!") ~= nil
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
	local isBraceLang = language == "rust"
	local marker = if isBraceLang then "//" else "--"
	local quotes = if isBraceLang then '"' else "\"'`"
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
		elseif not isBraceLang and opening and previous < 0 and string.match(line, "^%s*%-%-!%a") then
			-- A Luau file directive (such as --!strict) is not part of the module header.
			continue
		else
			local open, close
			if isBraceLang then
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
			if isBraceLang and previous < 0 and isOuterDoc(comment) then
				opening = false
			else
				kind = "module"
				if closing then
					closingKind = "module"
				end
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

local function splitLines(text: string): { string }
	local out: { string } = {}
	for line in string.gmatch(string.gsub(text, "\r\n", "\n") .. "\n", "([^\n]*)\n") do
		table.insert(out, line)
	end
	return out
end

-- Updates `[` / `]` nesting depth across one attribute line, ignoring strings
-- and trailing line comments.
local function updateBracketDepth(line: string, depth: number): number
	local inString = false
	local index = 1
	while index <= #line do
		local char = string.sub(line, index, index)
		if inString then
			if char == "\\" then
				index += 1
			elseif char == '"' then
				inString = false
			end
		elseif char == '"' then
			inString = true
		elseif char == "/" and string.sub(line, index + 1, index + 1) == "/" then
			break
		elseif char == "[" then
			depth += 1
		elseif char == "]" then
			depth = math.max(0, depth - 1)
		end
		index += 1
	end
	return depth
end

-- The first declaration line after `afterLine`, skipping blank lines and
-- `#[...]` attributes (including multi-line ones).
local function nextBraceDeclaration(sourceLines: { string }, afterLine: number): string?
	local attrDepth = 0
	for index = afterLine + 1, #sourceLines do
		local line = sourceLines[index]
		local trimmed = string.match(line, "^%s*(.-)%s*$") :: string
		if attrDepth > 0 then
			attrDepth = updateBracketDepth(line, attrDepth)
		elseif trimmed == "" then
			continue
		elseif string.match(trimmed, "^#%s*%[") then
			attrDepth = updateBracketDepth(line, 0)
		else
			return trimmed
		end
	end
	return nil
end

-- The identifier of the table a Luau module returns at top level
-- (`return M` or `return table.freeze(M)`), or nil.
local function returnedTable(sourceLines: { string }): string?
	local found: string? = nil
	for _, line in sourceLines do
		if string.sub(line, 1, 6) == "return" and string.match(line, "^return%s+") then
			local frozen = string.match(line, "^return%s+table%.freeze%(%s*([%a_][%w_]*)%s*%)")
			if frozen and not LUAU_KEYWORDS[frozen] then
				found = frozen
			else
				local name = string.match(line, "^return%s+([%a_][%w_]*)%s*$")
					or string.match(line, "^return%s+([%a_][%w_]*)%s*%-%-")
					or string.match(line, "^return%s+([%a_][%w_]*)%s*::")
					or string.match(line, "^return%s+([%a_][%w_]*)%s*;")
				if name and not LUAU_KEYWORDS[name] then
					found = name
				else
					found = nil
				end
			end
		end
	end
	return found
end

-- Strips leading Luau function attributes (such as `@native`) from a line.
local function stripLuauAttributes(line: string): string
	local rest = line
	while true do
		local after = string.match(rest, "^@[%a_][%w_]*%s*(.*)$")
		if not after then
			break
		end
		rest = after
	end
	return rest
end

-- The first declaration line after `afterLine` in Luau, skipping blank lines
-- and standalone `@attr` lines.
local function nextLuauDeclaration(sourceLines: { string }, afterLine: number): string?
	for index = afterLine + 1, #sourceLines do
		local trimmed = string.match(sourceLines[index], "^%s*(.-)%s*$") :: string
		if trimmed == "" then
			continue
		end
		if string.match(trimmed, "^@[%a_]") then
			local rest = stripLuauAttributes(trimmed)
			if rest == "" or string.sub(rest, 1, 1) == "{" or string.sub(rest, 1, 1) == "(" then
				continue
			end
			return rest
		end
		return trimmed
	end
	return nil
end

local function isPublicLuauDeclaration(decl: string, exportedTable: string?): boolean
	if string.match(decl, "^export%s+type%s+[%a_][%w_]*") then
		return true
	end
	if not exportedTable then
		return false
	end
	if string.match(decl, `^function%s+{exportedTable}[%.:][%a_][%w_]*`) then
		return true
	end
	if string.match(decl, `^{exportedTable}%.[%w_%.]*%s*=%s*function%f[^%w_]`) then
		return true
	end
	return false
end

-- Which `doc` comment blocks in `lines` sit on a public declaration, keyed by
-- block number. Public means an unrestricted `pub` item in brace syntax, or a
-- function on the module's returned table (`function M.name`, `M.name = function`)
-- or `export type` in Luau.
function comments.publicDocBlocks(path: string, text: string, lines: { Line }): { [number]: boolean }
	local language = comments.language(path)
	local out: { [number]: boolean } = {}
	if not language then
		return out
	end
	local blockEnd: { [number]: number } = {}
	local hasDoc = false
	for _, entry in lines do
		if entry.kind == "doc" then
			hasDoc = true
			blockEnd[entry.block] = entry.line
		end
	end
	if not hasDoc then
		return out
	end
	local sourceLines = splitLines(text)
	if language == "rust" then
		for block, endLine in blockEnd do
			local decl = nextBraceDeclaration(sourceLines, endLine)
			if decl and string.match(decl, "^pub%s") then
				out[block] = true
			end
		end
	else
		local exportedTable = returnedTable(sourceLines)
		for block, endLine in blockEnd do
			local decl = nextLuauDeclaration(sourceLines, endLine)
			if decl and isPublicLuauDeclaration(decl, exportedTable) then
				out[block] = true
			end
		end
	end
	return out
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

local function normalizeLimits(value: (number | Limits)?): Limits
	if typeof(value) == "number" then
		return { implementation = value }
	elseif typeof(value) == "table" then
		return value
	end
	return {}
end

-- Every way the comments in `text` break the rules, judging only the lines
-- in `added`. `maxLinesOrLimits` accepts either a single implementation limit
-- or a `Limits` table covering implementation, module and doc blocks.
function comments.findings(
	path: string,
	text: string,
	added: { [number]: boolean },
	maxLinesOrLimits: (number | Limits)?,
	vocabulary: { string }
): { string }
	local limits = normalizeLimits(maxLinesOrLimits)
	local found: { string } = {}
	local lines = comments.lines(path, text)
	local sizes = comments.blocks(lines)
	local publicDocs = if limits.doc and not limits.docPublic then comments.publicDocBlocks(path, text, lines) else {}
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
			if not reported[entry.block] then
				if entry.kind == "implementation" and limits.implementation and size > limits.implementation then
					reported[entry.block] = true
					table.insert(
						found,
						`{path}:{entry.line} is in a block of {size} implementation comment lines, more than {limits.implementation}; move the reasons to a note`
					)
				elseif entry.kind == "module" and limits.module and size > limits.module then
					reported[entry.block] = true
					table.insert(
						found,
						`{path}:{entry.line} is in a module header of {size} lines, more than {limits.module}; move the reasons to a note`
					)
				elseif entry.kind == "doc" and limits.doc and size > limits.doc and (limits.docPublic or not publicDocs[entry.block]) then
					reported[entry.block] = true
					table.insert(
						found,
						`{path}:{entry.line} is in a block of {size} doc comment lines, more than {limits.doc}; move the reasons to a note`
					)
				end
			end
		end
	end
	return found
end

type PolicyLike = { rules: { { [string]: any } } }

-- The block-length limits a composed comment policy sets, per kind.
function comments.limits(policy: PolicyLike?): Limits
	local out: Limits = {}
	for _, rule in if policy then policy.rules else {} do
		if rule.off then
			continue
		end
		if rule.check == IMPLEMENTATION_LINES and typeof(rule.max) == "number" then
			out.implementation = rule.max
		elseif rule.check == MODULE_LINES and typeof(rule.max) == "number" then
			out.module = rule.max
		elseif rule.check == DOC_LINES and typeof(rule.max) == "number" then
			out.doc = rule.max
			out.docPublic = rule.public == true
		end
	end
	return out
end

-- The most lines an implementation comment block may run to, from a composed
-- comment policy, or nil when it sets no limit.
function comments.limit(policy: PolicyLike?): number?
	return comments.limits(policy).implementation
end

-- What is wrong with a composed comment policy: a check nothing evaluates,
-- a limit that is not a whole number of lines, or an invalid `public` flag.
function comments.validate(policy: PolicyLike): { string }
	local problems = {}
	for _, rule in policy.rules do
		if not KNOWN_CHECKS[rule.check] then
			table.insert(
				problems,
				`policies.comments: rule {rule.id} checks {tostring(rule.check)}, and the checks are {IMPLEMENTATION_LINES}, {MODULE_LINES} and {DOC_LINES}`
			)
		else
			if typeof(rule.max) ~= "number" or rule.max < 1 or rule.max % 1 ~= 0 then
				table.insert(
					problems,
					`policies.comments: rule {rule.id}: max must be a whole number above zero`
				)
			end
			if rule.public ~= nil then
				if rule.check ~= DOC_LINES then
					table.insert(
						problems,
						`policies.comments: rule {rule.id}: public applies only to {DOC_LINES}`
					)
				elseif typeof(rule.public) ~= "boolean" then
					table.insert(
						problems,
						`policies.comments: rule {rule.id}: public must be a boolean`
					)
				end
			end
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
