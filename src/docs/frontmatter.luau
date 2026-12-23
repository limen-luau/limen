--!strict
-- Pure-Luau front matter, heading, and body-link parser for typed documents.
-- Parses a YAML-subset front matter block (scalars, quoted strings, numbers,
-- booleans, null, flow/block arrays, and flow/block objects) and extracts the
-- document title, level-2 headings, and Markdown links outside fenced code
-- blocks and HTML comments.

local json = require("@runtime/json")

export type Section = {
	heading: string,
	line: number,
	level: number,
}

export type Link = {
	target: string,
	line: number,
}

export type ParsedMarkdown = {
	hasFrontmatter: boolean,
	hasKindKey: boolean,
	hasStatusKey: boolean,
	frontmatter: { [string]: unknown }?,
	frontmatterError: string?,
	title: string?,
	sections: { Section },
	links: { Link },
}

local frontmatter = {}

local function trim(text: string): string
	return (string.match(text, "^%s*(.-)%s*$")) :: string
end

local function isBlankOrComment(line: string): boolean
	local stripped = trim(line)
	return stripped == "" or string.sub(stripped, 1, 1) == "#"
end

local function indentOf(line: string): number
	local spaces = string.match(line, "^( *)") or ""
	return #spaces
end

local function parseDoubleQuoted(text: string, start: number): (string?, number, string?)
	local out: { string } = {}
	local i = start + 1
	local len = #text
	while i <= len do
		local ch = string.sub(text, i, i)
		if ch == "\\" then
			local nextCh = string.sub(text, i + 1, i + 1)
			if nextCh == "" then
				return nil, i, "unterminated escape in double-quoted string"
			elseif nextCh == "n" then
				table.insert(out, "\n")
			elseif nextCh == "r" then
				table.insert(out, "\r")
			elseif nextCh == "t" then
				table.insert(out, "\t")
			elseif nextCh == '"' or nextCh == "\\" or nextCh == "/" then
				table.insert(out, nextCh)
			else
				table.insert(out, nextCh)
			end
			i += 2
		elseif ch == '"' then
			return table.concat(out), i + 1, nil
		else
			table.insert(out, ch)
			i += 1
		end
	end
	return nil, start, "unterminated double-quoted string"
end

local function parseSingleQuoted(text: string, start: number): (string?, number, string?)
	local out: { string } = {}
	local i = start + 1
	local len = #text
	while i <= len do
		local ch = string.sub(text, i, i)
		if ch == "'" then
			if string.sub(text, i + 1, i + 1) == "'" then
				table.insert(out, "'")
				i += 2
			else
				return table.concat(out), i + 1, nil
			end
		else
			table.insert(out, ch)
			i += 1
		end
	end
	return nil, start, "unterminated single-quoted string"
end

local function parseUnquotedScalar(raw: string): unknown
	local text = trim(raw)
	if text == "true" then
		return true
	elseif text == "false" then
		return false
	elseif text == "null" or text == "~" then
		return nil
	end
	if string.match(text, "^%-?%d+$") or string.match(text, "^%-?%d+%.%d+$") then
		local num = tonumber(text)
		if num ~= nil then
			return num
		end
	end
	return text
end

-- Forward declaration for recursive flow value parsing.
local parseFlowValue: (text: string, pos: number) -> (unknown, number, string?)

local function skipWs(text: string, pos: number): number
	local _, after = string.find(text, "^%s*", pos)
	return if after then after + 1 else pos
end

local function parseFlowArray(text: string, pos: number): ({ unknown }?, number, string?)
	local out: { unknown } = json.array({})
	local i = skipWs(text, pos + 1)
	if string.sub(text, i, i) == "]" then
		return out, i + 1, nil
	end
	while i <= #text do
		local val, nextPos, err = parseFlowValue(text, i)
		if err then
			return nil, nextPos, err
		end
		table.insert(out, val)
		i = skipWs(text, nextPos)
		local ch = string.sub(text, i, i)
		if ch == "," then
			i = skipWs(text, i + 1)
		elseif ch == "]" then
			return out, i + 1, nil
		else
			return nil, i, 'expected "," or "]" in array'
		end
	end
	return nil, pos, 'unterminated "[" array'
end

local function parseFlowObject(text: string, pos: number): ({ [string]: unknown }?, number, string?)
	local out: { [string]: unknown } = {}
	local i = skipWs(text, pos + 1)
	if string.sub(text, i, i) == "}" then
		return out, i + 1, nil
	end
	while i <= #text do
		local ch = string.sub(text, i, i)
		local key: string? = nil
		local err: string? = nil
		if ch == '"' then
			key, i, err = parseDoubleQuoted(text, i)
		elseif ch == "'" then
			key, i, err = parseSingleQuoted(text, i)
		else
			local startKey = i
			while i <= #text do
				local c = string.sub(text, i, i)
				if c == ":" or c == "," or c == "}" then
					break
				end
				i += 1
			end
			local rawKey = trim(string.sub(text, startKey, i - 1))
			if rawKey == "" then
				return nil, startKey, "expected object key"
			end
			key = rawKey
		end
		if err or not key then
			return nil, i, err or "invalid object key"
		end
		local keyName = key :: string
		i = skipWs(text, i)
		if string.sub(text, i, i) ~= ":" then
			return nil, i, 'expected ":" after object key'
		end
		i = skipWs(text, i + 1)
		local val, nextPos, valErr = parseFlowValue(text, i)
		if valErr then
			return nil, nextPos, valErr
		end
		out[keyName] = val
		i = skipWs(text, nextPos)
		local sep = string.sub(text, i, i)
		if sep == "," then
			i = skipWs(text, i + 1)
		elseif sep == "}" then
			return out, i + 1, nil
		else
			return nil, i, 'expected "," or "}" in object'
		end
	end
	return nil, pos, 'unterminated "{" object'
end

parseFlowValue = function(text: string, pos: number): (unknown, number, string?)
	local i = skipWs(text, pos)
	local ch = string.sub(text, i, i)
	if ch == "" then
		return nil, i, "expected a value"
	elseif ch == '"' then
		return parseDoubleQuoted(text, i)
	elseif ch == "'" then
		return parseSingleQuoted(text, i)
	elseif ch == "[" then
		return parseFlowArray(text, i)
	elseif ch == "{" then
		return parseFlowObject(text, i)
	end
	local startVal = i
	while i <= #text do
		local c = string.sub(text, i, i)
		if c == "," or c == "]" or c == "}" then
			break
		end
		i += 1
	end
	local raw = trim(string.sub(text, startVal, i - 1))
	return parseUnquotedScalar(raw), i, nil
end

local function parseInlineValue(raw: string): (unknown, string?)
	local text = trim(raw)
	if text == "" then
		return nil, nil
	end
	local first = string.sub(text, 1, 1)
	if first == '"' then
		local val, nextPos, err = parseDoubleQuoted(text, 1)
		if err then
			return nil, err
		end
		local tail = trim(string.sub(text, nextPos))
		if tail ~= "" and string.sub(tail, 1, 1) ~= "#" then
			return nil, `unexpected text after quoted string: {tail}`
		end
		return val, nil
	elseif first == "'" then
		local val, nextPos, err = parseSingleQuoted(text, 1)
		if err then
			return nil, err
		end
		local tail = trim(string.sub(text, nextPos))
		if tail ~= "" and string.sub(tail, 1, 1) ~= "#" then
			return nil, `unexpected text after quoted string: {tail}`
		end
		return val, nil
	elseif first == "[" or first == "{" then
		local val, nextPos, err = parseFlowValue(text, 1)
		if err then
			return nil, err
		end
		local tail = trim(string.sub(text, nextPos))
		if tail ~= "" and string.sub(tail, 1, 1) ~= "#" then
			return nil, `unexpected trailing characters: {tail}`
		end
		return val, nil
	end
	return parseUnquotedScalar(text), nil
end

local function nextContentLine(lines: { string }, start: number, stop: number): number?
	for idx = start, stop do
		if not isBlankOrComment(lines[idx]) then
			return idx
		end
	end
	return nil
end

local parseMapping: (lines: { string }, start: number, stop: number, minIndent: number) -> ({ [string]: unknown }?, number, string?)

local function parseSequence(
	lines: { string },
	start: number,
	stop: number,
	seqIndent: number
): ({ unknown }?, number, string?)
	local out: { unknown } = json.array({})
	local idx = start
	while idx <= stop do
		local nextIdx = nextContentLine(lines, idx, stop)
		if not nextIdx then
			return out, stop + 1, nil
		end
		idx = nextIdx
		local line = lines[idx]
		local ind = indentOf(line)
		if ind < seqIndent then
			return out, idx, nil
		end
		local rest = string.sub(line, ind + 1)
		local itemRaw = string.match(rest, "^%-%s+(.*)$")
		local bareDash = rest == "-"
		if not itemRaw and not bareDash then
			return out, idx, nil
		end
		if ind ~= seqIndent then
			return nil, idx, `front matter line {idx}: inconsistent list indentation`
		end
		if bareDash or trim(itemRaw or "") == "" then
			local childIdx = nextContentLine(lines, idx + 1, stop)
			if childIdx and indentOf(lines[childIdx]) > seqIndent then
				local childInd = indentOf(lines[childIdx])
				local childRest = string.sub(lines[childIdx], childInd + 1)
				if string.match(childRest, "^%-(%s|$)") then
					local nested, afterIdx, err = parseSequence(lines, childIdx, stop, childInd)
					if err then
						return nil, afterIdx, err
					end
					table.insert(out, nested)
					idx = afterIdx
				else
					local nested, afterIdx, err = parseMapping(lines, childIdx, stop, childInd)
					if err then
						return nil, afterIdx, err
					end
					table.insert(out, nested)
					idx = afterIdx
				end
			else
				table.insert(out, nil)
				idx += 1
			end
		else
			local val, err = parseInlineValue(itemRaw :: string)
			if err then
				return nil, idx, `front matter line {idx}: {err}`
			end
			table.insert(out, val)
			idx += 1
		end
	end
	return out, idx, nil
end

parseMapping = function(
	lines: { string },
	start: number,
	stop: number,
	baseIndent: number
): ({ [string]: unknown }?, number, string?)
	local out: { [string]: unknown } = {}
	local idx = start
	while idx <= stop do
		local nextIdx = nextContentLine(lines, idx, stop)
		if not nextIdx then
			return out, stop + 1, nil
		end
		idx = nextIdx
		local line = lines[idx]
		local ind = indentOf(line)
		if ind < baseIndent then
			return out, idx, nil
		end
		if ind > baseIndent then
			return nil, idx, `front matter line {idx}: unexpected indentation`
		end
		local rest = string.sub(line, ind + 1)
		local key, valRaw = string.match(rest, "^([A-Za-z0-9_%-%.]+)%s*:%s*(.-)%s*$")
		if not key then
			return nil, idx, `front matter line {idx}: expected "key: value"`
		end
		if valRaw == "" then
			local childIdx = nextContentLine(lines, idx + 1, stop)
			if childIdx then
				local childInd = indentOf(lines[childIdx])
				local childRest = string.sub(lines[childIdx], childInd + 1)
				if childInd >= baseIndent and (childRest == "-" or string.match(childRest, "^%-%s")) then
					local listVal, afterIdx, err = parseSequence(lines, childIdx, stop, childInd)
					if err then
						return nil, afterIdx, err
					end
					out[key] = listVal
					idx = afterIdx
				elseif childInd > baseIndent then
					local mapVal, afterIdx, err = parseMapping(lines, childIdx, stop, childInd)
					if err then
						return nil, afterIdx, err
					end
					out[key] = mapVal
					idx = afterIdx
				else
					idx += 1
				end
			else
				idx += 1
			end
		else
			local val, err = parseInlineValue(valRaw :: string)
			if err then
				return nil, idx, `front matter line {idx}: {err}`
			end
			out[key] = val
			idx += 1
		end
	end
	return out, idx, nil
end

-- Extracts destination targets from Markdown links on one body line, skipping
-- inline code spans. Handles `[label](dest)`, `[label](<dest> "title")`,
-- image links, and `[id]: dest` reference definitions.
local function extractLineLinks(line: string, lineNum: number, out: { Link })
	local refDest = string.match(line, "^ ? ? ?%[[^%]]+%]:%s*(.+)$")
	if refDest then
		local trimmed = trim(refDest)
		if trimmed ~= "" then
			local target: string? = nil
			if string.sub(trimmed, 1, 1) == "<" then
				local close = string.find(trimmed, ">", 2, true)
				if close then
					target = string.sub(trimmed, 2, close - 1)
				end
			else
				target = string.match(trimmed, "^(%S+)")
			end
			if target and target ~= "" then
				table.insert(out, { target = target, line = lineNum })
			end
		end
		return
	end

	local len = #line
	local function scanRange(startPos: number, endPos: number)
		local i = startPos
		while i <= endPos do
			local ch = string.sub(line, i, i)
			if ch == "\\" then
				i += 2
			elseif ch == "`" then
				local tickEnd = i
				while tickEnd < endPos and string.sub(line, tickEnd + 1, tickEnd + 1) == "`" do
					tickEnd += 1
				end
				local ticks = string.sub(line, i, tickEnd)
				local closeAt = string.find(line, ticks, tickEnd + 1, true)
				if closeAt and closeAt + #ticks - 1 <= endPos then
					i = closeAt + #ticks
				else
					i = tickEnd + 1
				end
			elseif ch == "[" then
				local depth = 1
				local j = i + 1
				while j <= endPos and depth > 0 do
					local c = string.sub(line, j, j)
					if c == "\\" then
						j += 2
					elseif c == "`" then
						local tEnd = j
						while tEnd < endPos and string.sub(line, tEnd + 1, tEnd + 1) == "`" do
							tEnd += 1
						end
						local ticks = string.sub(line, j, tEnd)
						local cAt = string.find(line, ticks, tEnd + 1, true)
						if cAt and cAt + #ticks - 1 <= endPos then
							j = cAt + #ticks
						else
							j = tEnd + 1
						end
					elseif c == "[" then
						depth += 1
						j += 1
					elseif c == "]" then
						depth -= 1
						if depth > 0 then
							j += 1
						end
					else
						j += 1
					end
				end
				if depth == 0 and j < endPos and string.sub(line, j + 1, j + 1) == "(" then
					scanRange(i + 1, j - 1)
					local p = j + 2
					while p <= endPos and (string.sub(line, p, p) == " " or string.sub(line, p, p) == "\t") do
						p += 1
					end
					local target = ""
					local closedAt: number? = nil
					if p <= endPos and string.sub(line, p, p) == "<" then
						local gt = p + 1
						while gt <= endPos do
							local c = string.sub(line, gt, gt)
							if c == "\\" then
								gt += 2
							elseif c == ">" then
								break
							else
								gt += 1
							end
						end
						if gt <= endPos and string.sub(line, gt, gt) == ">" then
							target = string.sub(line, p + 1, gt - 1)
							local k = gt + 1
							local pDepth = 1
							while k <= endPos and pDepth > 0 do
								local c = string.sub(line, k, k)
								if c == "\\" then
									k += 2
								elseif c == "(" then
									pDepth += 1
									k += 1
								elseif c == ")" then
									pDepth -= 1
									if pDepth == 0 then
										closedAt = k
									else
										k += 1
									end
								else
									k += 1
								end
							end
						end
					else
						local destStart = p
						local destEnd: number? = nil
						local pDepth = 0
						local k = p
						while k <= endPos do
							local c = string.sub(line, k, k)
							if c == "\\" then
								k += 2
							elseif c == "(" then
								pDepth += 1
								k += 1
							elseif c == ")" then
								if pDepth == 0 then
									if destEnd == nil then
										destEnd = k - 1
									end
									closedAt = k
									break
								else
									pDepth -= 1
									k += 1
								end
							elseif (c == " " or c == "\t") and pDepth == 0 then
								if destEnd == nil then
									destEnd = k - 1
								end
								k += 1
							else
								k += 1
							end
						end
						if closedAt and destEnd and destEnd >= destStart then
							target = string.sub(line, destStart, destEnd)
						end
					end
					if closedAt then
						if target ~= "" then
							table.insert(out, { target = target, line = lineNum })
						end
						i = closedAt + 1
					else
						i += 1
					end
				else
					i += 1
				end
			else
				i += 1
			end
		end
	end
	scanRange(1, len)
end

-- Parses a Markdown source into structured front matter, title, level-2
-- headings, and body links outside fenced code blocks and HTML comments.
function frontmatter.parseDocument(source: string): ParsedMarkdown
	local normalized = string.gsub(source, "\r\n", "\n")
	local lines = string.split(normalized, "\n")

	local hasFm = false
	local hasKindKey = false
	local hasStatusKey = false
	local fm: { [string]: unknown }? = nil
	local fmErr: string? = nil
	local bodyStart = 1

	if lines[1] and string.match(lines[1], "^%-%-%-%s*$") then
		local closeAt: number? = nil
		for idx = 2, #lines do
			if string.match(lines[idx], "^%-%-%-%s*$") then
				closeAt = idx
				break
			end
		end
		if closeAt then
			hasFm = true
			bodyStart = closeAt + 1
			for idx = 2, closeAt - 1 do
				if string.match(lines[idx], "^kind%s*:") then
					hasKindKey = true
				end
				if string.match(lines[idx], "^status%s*:") then
					hasStatusKey = true
				end
			end
			local parsed, _, err = parseMapping(lines, 2, closeAt - 1, 0)
			if err then
				fmErr = err
			else
				fm = parsed or {}
				if fm and fm.kind ~= nil then
					hasKindKey = true
				end
				if fm and fm.status ~= nil then
					hasStatusKey = true
				end
			end
		end
	end

	local sections: { Section } = {}
	local links: { Link } = {}
	local leadingH1: string? = nil
	local fenceChar: string? = nil
	local fenceLen = 0
	local inComment = false

	for idx = bodyStart, #lines do
		local line = lines[idx]
		if fenceChar then
			local trimmed = trim(line)
			if #trimmed >= fenceLen and string.match(trimmed, `^{fenceChar}+$`) then
				fenceChar = nil
				fenceLen = 0
			end
			continue
		end

		local backticks = string.match(line, "^ ? ? ?(```+)[^`]*$")
		if backticks then
			fenceChar = "`"
			fenceLen = #backticks
			continue
		end
		local tildes = string.match(line, "^ ? ? ?(~~~+)")
		if tildes then
			fenceChar = "~"
			fenceLen = #tildes
			continue
		end

		if inComment then
			if string.find(line, "-->", 1, true) then
				inComment = false
			end
			continue
		end
		if string.find(line, "<!--", 1, true) then
			if not string.find(line, "-->", 1, true) then
				inComment = true
			end
			continue
		end

		local hashes, heading = string.match(line, "^ ? ? ?(#+)%s+(.-)%s*#*%s*$")
		if hashes and #hashes <= 6 and heading and heading ~= "" then
			if #hashes == 1 and leadingH1 == nil then
				leadingH1 = heading
			elseif #hashes == 2 then
				table.insert(sections, { heading = heading, line = idx, level = 2 })
			end
		end
		extractLineLinks(line, idx, links)
	end

	local title: string? = nil
	if fm and typeof(fm.title) == "string" and fm.title ~= "" then
		title = fm.title :: string
	elseif leadingH1 and leadingH1 ~= "" then
		title = leadingH1
	end

	return {
		hasFrontmatter = hasFm,
		hasKindKey = hasKindKey,
		hasStatusKey = hasStatusKey,
		frontmatter = fm,
		frontmatterError = fmErr,
		title = title,
		sections = sections,
		links = links,
	}
end

return table.freeze(frontmatter)
