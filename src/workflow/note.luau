--!strict
-- Finds commands named in a review note that are not on the run's allowed list.
-- Only spans in backticks or in single or double quotes are inspected; a span
-- counts as a command when its first word matches the first word of some
-- allowed command of the run, and warns when the trimmed span is not itself
-- one of the allowed commands. Pure Luau.

export type CheckResult = {
	disallowed: { string },
	allowed: { string },
	warning: string,
}

local note = {}

local function trim(text: string): string
	return string.match(text, "^%s*(.-)%s*$") or ""
end

local function firstWord(text: string): string?
	return string.match(text, "^(%S+)")
end

-- Finds the next exact run of `ticks` backticks in `text` starting at `from`,
-- neither preceded nor followed by another backtick.
local function findBackticks(text: string, from: number, ticks: number): number?
	local len = #text
	local at = from
	while at <= len do
		local found = string.find(text, "`", at, true)
		if not found then
			return nil
		end
		local stop = found
		while stop < len and string.sub(text, stop + 1, stop + 1) == "`" do
			stop += 1
		end
		if stop - found + 1 == ticks then
			return found
		end
		at = stop + 1
	end
	return nil
end

-- Extracts every span enclosed in backticks, single quotes, or double quotes,
-- in order of appearance. Single quotes preceded by a word character or
-- closing delimiter are ignored so prose apostrophes do not pair with a later
-- quoted command.
function note.spans(text: string): { string }
	local out: { string } = {}
	local len = #text
	local i = 1
	while i <= len do
		local ch = string.sub(text, i, i)
		if ch == "`" then
			local stop = i
			while stop < len and string.sub(text, stop + 1, stop + 1) == "`" do
				stop += 1
			end
			local ticks = stop - i + 1
			local close = findBackticks(text, stop + 1, ticks)
			if close then
				table.insert(out, string.sub(text, stop + 1, close - 1))
				i = close + ticks
			else
				i = stop + 1
			end
		elseif ch == '"' then
			local close = string.find(text, '"', i + 1, true)
			if close then
				table.insert(out, string.sub(text, i + 1, close - 1))
				i = close + 1
			else
				i += 1
			end
		elseif ch == "'" then
			local prev = if i > 1 then string.sub(text, i - 1, i - 1) else ""
			if prev ~= "" and string.match(prev, "[%w`'\")%]]") then
				i += 1
			else
				local close: number? = nil
				local j = i + 1
				while j <= len do
					local found = string.find(text, "'", j, true)
					if not found then
						break
					end
					local after = if found < len then string.sub(text, found + 1, found + 1) else ""
					if after == "" or not string.match(after, "%w") then
						close = found
						break
					end
					j = found + 1
				end
				if close then
					table.insert(out, string.sub(text, i + 1, close - 1))
					i = close + 1
				else
					i += 1
				end
			end
		else
			i += 1
		end
	end
	return out
end

-- Normalized unique allowed commands, in order.
local function normalizeAllowed(allowed: { string }): ({ string }, { [string]: boolean }, { [string]: boolean })
	local list: { string } = {}
	local exact: { [string]: boolean } = {}
	local heads: { [string]: boolean } = {}
	for _, cmd in allowed do
		local trimmed = trim(cmd)
		if trimmed ~= "" and not exact[trimmed] then
			exact[trimmed] = true
			table.insert(list, trimmed)
			local head = firstWord(trimmed)
			if head then
				heads[head] = true
			end
		end
	end
	return list, exact, heads
end

-- Every quoted span in `text` whose first word matches some allowed command's
-- first word, excluding spans that equal an allowed command after trimming.
function note.disallowed(text: string, allowed: { string }): { string }
	local _, exact, heads = normalizeAllowed(allowed)
	if next(heads) == nil then
		return {}
	end
	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, span in note.spans(text) do
		local trimmed = trim(span)
		if trimmed ~= "" and not exact[trimmed] and not seen[trimmed] then
			local head = firstWord(trimmed)
			if head and heads[head] then
				seen[trimmed] = true
				table.insert(out, trimmed)
			end
		end
	end
	return out
end

local function quotedList(items: { string }): string
	local parts: { string } = {}
	for _, item in items do
		table.insert(parts, "`" .. item .. "`")
	end
	return table.concat(parts, ", ")
end

-- Formats the reviewer warning naming each disallowed command and the allowed
-- commands the agent may run instead, or nil when nothing is disallowed.
function note.warning(disallowed: { string }, allowed: { string }): string?
	local allowedList = normalizeAllowed(allowed)
	if #disallowed == 0 or #allowedList == 0 then
		return nil
	end
	local noun = if #disallowed == 1 then "a command" else "commands"
	return `warning: review note names {noun} the agent may not run: {quotedList(disallowed)}; allowed commands: {quotedList(allowedList)}`
end

-- Checks `text` against `allowed`, returning the disallowed commands, the
-- allowed alternatives, and the warning text; or nil when nothing warns.
function note.check(text: string, allowed: { string }): CheckResult?
	local allowedList = normalizeAllowed(allowed)
	if #allowedList == 0 then
		return nil
	end
	local found = note.disallowed(text, allowedList)
	local textWarning = note.warning(found, allowedList)
	if not textWarning then
		return nil
	end
	return {
		disallowed = found,
		allowed = allowedList,
		warning = textWarning,
	}
end

return table.freeze(note)
