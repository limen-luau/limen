--!strict
-- Refused commands and paths: normalises a command line (slashes, quotes, and
-- a leading call operator), matches a refused command against a packet's
-- allowed lines, formats a bounded failure summary, and builds feedback for
-- the next attempt. Pure Luau.

local refused = {}

refused.MAX_SUMMARY = 3

local function trim(text: string): string
	return string.match(text, "^%s*(.-)%s*$") or ""
end

local function escapePattern(text: string): string
	return (string.gsub(text, "([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1"))
end

-- Normalises a command line for comparison against allowed lines: trims outer
-- whitespace, strips a leading `&` call operator, turns backslashes into
-- forward slashes, strips single and double quotes, and collapses spaces.
function refused.normalize(command: string): string
	local out = trim(command)
	out = (string.gsub(out, "^&%s*", ""))
	out = (string.gsub(out, "\\", "/"))
	out = (string.gsub(out, "[\"']", ""))
	out = (string.gsub(out, "%s+", " "))
	return trim(out)
end

-- Matches a refused command against a list of allowed lines after normalising
-- slashes, quotes, and a leading call operator. Entries containing `<path>`
-- or `*` also match as single-command templates without chaining operators.
function refused.matchCommand(command: string, allowed: { string }): string?
	local target = refused.normalize(command)
	if target == "" then
		return nil
	end
	for _, entry in allowed do
		if typeof(entry) == "string" and entry ~= "" then
			if refused.normalize(entry) == target then
				return entry
			end
		end
	end
	for _, entry in allowed do
		if typeof(entry) == "string" and entry ~= "" then
			local norm = refused.normalize(entry)
			local placeholder = if string.find(norm, "<path>", 1, true)
				then "<path>"
				elseif string.find(norm, "*", 1, true) then "*"
				else nil
			if placeholder then
				local startAt, endAt = string.find(norm, placeholder, 1, true)
				if startAt and endAt then
					local before = escapePattern(string.sub(norm, 1, startAt - 1))
					local after = escapePattern(string.sub(norm, endAt + 1))
					if string.match(target, `^{before}[^;|&]+{after}$`) then
						return entry
					end
				end
			end
		end
	end
	return nil
end

local function matchesPrefix(target: string, base: string): boolean
	local normBase = refused.normalize(base)
	if normBase == "" then
		return false
	end
	if target == normBase then
		return true
	end
	local prefix = normBase .. " "
	if string.sub(target, 1, #prefix) ~= prefix then
		return false
	end
	local tail = string.sub(target, #prefix + 1)
	return string.find(tail, "[;|&]") == nil
end

-- Matches a refused command against every allowed command recorded in a
-- packet (brief commands, show, done, files, remove, and notesFor).
function refused.matchPacket(command: string, packet: { [string]: any }): string?
	local exact: { string } = {}
	if typeof(packet.commands) == "table" then
		for _, item in packet.commands do
			if typeof(item) == "string" then
				table.insert(exact, item)
			end
		end
	end
	for _, key in { "show", "done", "files" } do
		if typeof(packet[key]) == "string" then
			table.insert(exact, packet[key])
		end
	end
	local hit = refused.matchCommand(command, exact)
	if hit then
		return hit
	end
	local target = refused.normalize(command)
	if target == "" then
		return nil
	end
	for _, key in { "done", "files" } do
		local base = packet[key]
		if typeof(base) == "string" and matchesPrefix(target, base) then
			return base
		end
	end
	if typeof(packet.remove) == "string" and matchesPrefix(target, packet.remove) then
		return `{packet.remove} <path>`
	end
	if typeof(packet.notesFor) == "string" then
		return refused.matchCommand(command, { packet.notesFor })
	end
	return nil
end

-- Formats refused commands and paths for a one-line summary: at most three
-- named items, followed by a count of the rest.
function refused.summarize(commands: { string }?, paths: { string }?): string?
	local items: { string } = {}
	local seenCmd: { [string]: boolean } = {}
	for _, cmd in commands or {} do
		if not seenCmd[cmd] then
			seenCmd[cmd] = true
			table.insert(items, `\`{cmd}\``)
		end
	end
	local seenPath: { [string]: boolean } = {}
	for _, path in paths or {} do
		if not seenPath[path] then
			seenPath[path] = true
			table.insert(items, `read \`{path}\``)
		end
	end
	if #items == 0 then
		return nil
	end
	local limit = math.min(#items, refused.MAX_SUMMARY)
	local shown = table.concat(items, ", ", 1, limit)
	if #items > refused.MAX_SUMMARY then
		return `{shown}, and {#items - refused.MAX_SUMMARY} more`
	end
	return shown
end

-- Feedback lines for the next attempt's packet, naming each refused command
-- (beside the exact allowed line when one matches) and each refused path.
function refused.feedback(commands: { string }?, paths: { string }?, packet: { [string]: any }): { string }
	local out: { string } = {}
	local seenCmd: { [string]: boolean } = {}
	for _, cmd in commands or {} do
		if not seenCmd[cmd] then
			seenCmd[cmd] = true
			local matched = refused.matchPacket(cmd, packet)
			if matched then
				table.insert(out, `The client refused \`{cmd}\`. Run the exact allowed line instead: \`{matched}\``)
			else
				table.insert(out, `The client refused \`{cmd}\`, which is not on the allowed list.`)
			end
		end
	end
	local seenPath: { [string]: boolean } = {}
	for _, path in paths or {} do
		if not seenPath[path] then
			seenPath[path] = true
			table.insert(out, `The client refused to read \`{path}\`.`)
		end
	end
	return out
end

return table.freeze(refused)
