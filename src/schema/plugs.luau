--!strict
-- Placeholder declarations, validation, and expansion shared by every plug
-- socket: pack checks, document kind status plugs, and document kind import
-- plugs.

export type Socket = "check" | "status" | "import"

local plugs = {}

-- Allowed placeholders for each plug socket, in declared order.
local ALLOWED: { [Socket]: { string } } = {
	check = table.freeze({ "pack", "snapshot", "settings", "findings" }),
	status = table.freeze({ "pack", "document", "index" }),
	import = table.freeze({ "pack", "source", "output" }),
}

plugs.ALLOWED = table.freeze(ALLOWED)

local ALLOWED_SET: { [Socket]: { [string]: boolean } } = {}
for socket, names in ALLOWED do
	local set: { [string]: boolean } = {}
	for _, name in names do
		set[name] = true
	end
	ALLOWED_SET[socket] = table.freeze(set)
end

local function formatAllowed(socket: Socket): string
	local parts: { string } = {}
	for _, name in ALLOWED[socket] do
		table.insert(parts, `\{{name}}`)
	end
	return table.concat(parts, ", ")
end

-- Validates every `{...}` placeholder in `command` against `socket`'s allowed
-- set, returning one issue per unknown placeholder naming the socket and the
-- allowed set.
function plugs.validate(socket: Socket, command: { string }, path: string?): { string }
	local allowed = ALLOWED_SET[socket]
	if not allowed then
		error(`unknown plug socket: {tostring(socket)}`, 2)
	end
	local issues: { string } = {}
	local allowedText = formatAllowed(socket)
	for index, part in command do
		for name in string.gmatch(part, "{([^{}]*)}") do
			if not allowed[name] then
				local where = if path then `{path}[{index}]: ` else ""
				table.insert(
					issues,
					`{where}unknown placeholder "\{{name}}" for {socket} plug (allowed: {allowedText})`
				)
			end
		end
	end
	return issues
end

-- Whether any argument in `command` contains the literal placeholder `{name}`.
function plugs.uses(command: { string }, name: string): boolean
	local needle = `\{{name}}`
	for _, part in command do
		if string.find(part, needle, 1, true) ~= nil then
			return true
		end
	end
	return false
end

-- Expands every `{name}` placeholder in `command` from `values`. When `socket`
-- is given, every placeholder must belong to that socket's allowed set.
function plugs.expand(command: { string }, values: { [string]: string }, socket: Socket?): { string }
	local allowed = if socket then ALLOWED_SET[socket] else nil
	local allowedText = if socket then formatAllowed(socket) else ""
	local argv: { string } = {}
	for _, part in command do
		local expanded = string.gsub(part, "{([^{}]*)}", function(name: string): string
			if allowed and not allowed[name] then
				error(`unknown placeholder "\{{name}}" for {socket} plug (allowed: {allowedText})`, 2)
			end
			local replacement = values[name]
			if replacement == nil then
				if allowed then
					error(`missing value for placeholder "\{{name}}" in {socket} plug`, 2)
				end
				return `\{{name}}`
			end
			return replacement
		end)
		table.insert(argv, expanded)
	end
	return argv
end

return table.freeze(plugs)
