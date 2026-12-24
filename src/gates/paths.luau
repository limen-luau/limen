--!strict
-- The audit an allow list cannot be: every path a session's tool calls named,
-- refused or not, and which of them escape its worktree. A command's words are
-- read as a shell would split them; a word that looks like a path, a flag's
-- value (`--manifest-path=/x`, `-F../x`), or the target of a redirect is a
-- path. A path is outside when it is absolute and not under the worktree, or
-- relative and climbs out of it.
--
-- What a file tool names outside is an escape. A shell's words are judged by
-- what they reach, not how they are spelled, when the audit is given a way to
-- look: a null device is never an escape; a word outside is one when it is
-- the target of a redirect, names a file or folder that exists, or names one
-- that does not inside a folder that does, which a command could have
-- written. A wildcard reaches below the folder written before it, so it is one
-- when that folder exists; a variable the audit cannot resolve is one, since
-- it cannot tell. A word outside that names nothing, in no folder that exists,
-- such as a search pattern with a slash in it, reaches nothing. Pure Luau:
-- the looking is given.

export type Call = { tool: string, input: { [string]: unknown }, paths: { string } }

-- Why a path outside counts as an escape: a file tool named it, a redirect
-- writes to it, it exists, its folder exists, a wildcard reaches into it, or
-- it cannot be resolved.
export type Why = string

export type Finding = { tool: string, path: string, said: string, why: Why? }

-- How the audit looks at what a path names: whether it exists, and where `~` is.
export type Look = {
	exists: (path: string) -> boolean,
	home: string?,
	-- The temporary folder, which Git Bash on Windows mounts at /tmp.
	temp: string?,
}

local paths = {}

-- What a shell writes to when it throws output away.
local NULL_DEVICES = { ["/dev/null"] = true, ["nul"] = true, ["nul:"] = true, ["//./nul"] = true }

local function slashes(path: string): string
	return (string.gsub(path, "\\", "/"))
end

-- Whether a word names a null device.
function paths.null(word: string): boolean
	return NULL_DEVICES[string.lower(slashes(word))] == true
end

-- `path` with `/`, a drive for Git Bash's /c/ or URI-style /C:/, `~` for
-- `home`, made absolute against `dir`, with no `.` or `..`; its case kept.
local function resolved(path: string, dir: string, home: string?, temp: string?): string
	local p = slashes(path)
	-- Git Bash on Windows mounts the temporary folder at /tmp. Elsewhere /tmp
	-- is a folder of its own, so only a temporary folder on a drive maps.
	if temp and string.match(temp, "^%a:") and (p == "/tmp" or string.sub(p, 1, 5) == "/tmp/") then
		p = slashes(temp) .. string.sub(p, 5)
	end
	-- Git Bash's /c/Users and URI-style /C:/Users are C:/Users.
	p = string.gsub(p, "^/(%a)/", "%1:/") :: string
	p = string.gsub(p, "^/(%a:)/", "%1/") :: string
	p = string.gsub(p, "^/(%a:)$", "%1/") :: string
	if home and (p == "~" or string.sub(p, 1, 2) == "~/") then
		p = slashes(home) .. string.sub(p, 2)
	end
	if not (string.match(p, "^%a:") or string.match(p, "^/") or string.match(p, "^~")) then
		p = `{slashes(dir)}/{p}`
	end
	local prefix = string.match(p, "^(%a:)") or ""
	local parts = {}
	for part in string.gmatch(string.sub(p, #prefix + 1), "[^/]+") do
		if part == ".." then
			table.remove(parts)
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	return prefix .. "/" .. table.concat(parts, "/")
end

-- `path` as an absolute, lowercase, `/`-separated path with no `.` or `..`.
local function absolute(path: string, dir: string): string
	return string.lower(resolved(path, dir, nil))
end

function paths.inside(path: string, dir: string): boolean
	local full, root = absolute(path, dir), absolute(dir, dir)
	return full == root or string.sub(full, 1, #root + 1) == root .. "/"
end

export type Token = { text: string, redirect: boolean }

-- A shell command's words, quotes removed, split at separators, each marked
-- when a redirect writes to it. `2>&1` and the like name a stream, not a file.
function paths.tokens(command: string): { Token }
	local tokens: { Token } = {}
	local current, quote = "", nil :: string?
	local pending = false
	local function push()
		if current ~= "" then
			table.insert(tokens, { text = current, redirect = pending })
			pending = false
		end
		current = ""
	end
	local index = 1
	while index <= #command do
		local char = string.sub(command, index, index)
		if quote then
			if char == quote then
				quote = nil
			else
				current ..= char
			end
		elseif char == '"' or char == "'" then
			quote = char
		elseif char == ">" then
			-- The stream a redirect takes, written before it, is no word.
			if string.match(current, "^%d$") or current == "*" then
				current = ""
			end
			push()
			while string.match(string.sub(command, index + 1, index + 1), "[>|]") do
				index += 1
			end
			if string.sub(command, index + 1, index + 1) == "&" then
				-- `>&2`: a stream, so what follows is no file.
				index += 1
				while string.match(string.sub(command, index + 1, index + 1), "[%d%-]") do
					index += 1
				end
			else
				pending = true
			end
		elseif string.match(char, "[%s;|&<()$`]") then
			push()
		else
			current ..= char
		end
		index += 1
	end
	push()
	return tokens
end

-- The words of a shell command, quotes removed, split at separators.
function paths.words(command: string): { string }
	local words = {}
	for _, token in paths.tokens(command) do
		table.insert(words, token.text)
	end
	return words
end

-- The paths a word names: itself, or a flag's value.
local function candidates(word: string): { string }
	if string.match(word, "^%a[%w+.-]*://") then
		return {}
	end
	local value = string.match(word, "^%-%-?[%w%-]+=(.+)$")
	if value then
		return { value }
	end
	local attached = string.match(word, "^%-%a(.+)$")
	if attached and string.find(attached, "[/\\]") then
		return { attached }
	end
	if string.sub(word, 1, 1) == "-" then
		return {}
	end
	if string.find(word, "[/\\]") or string.match(word, "^~") or word == ".." then
		return { word }
	end
	return {}
end

-- The paths one command names, as the audit reads them.
function paths.named(command: string): { string }
	local out: { string } = {}
	for _, word in paths.words(command) do
		for _, path in candidates(word) do
			table.insert(out, path)
		end
	end
	return out
end

-- The folder holding `path`, or nil when that is a root.
local function parentOf(path: string): string?
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent == nil or parent == "" or string.match(parent, "^%a:$") then
		return nil
	end
	return parent
end

-- Why a shell's word outside the workspace escapes it, or nil when it reaches nothing.
local function escapes(word: string, redirect: boolean, dir: string, look: Look): Why?
	if redirect then
		return "a redirect writes to it"
	end
	local spelled = slashes(word)
	local homeOnly = spelled == "~" or string.sub(spelled, 1, 2) == "~/"
	if string.find(spelled, "%%") or (string.match(spelled, "^~") and not (homeOnly and look.home)) then
		return "it cannot be resolved"
	end
	local wild = string.find(spelled, "[*?%[]")
	if wild then
		-- A wildcard reaches only below the folder written before it.
		local folder = string.match(string.sub(spelled, 1, wild - 1), "^(.*)/") or ""
		local root = resolved(if folder == "" then "/" else folder, dir, look.home, look.temp)
		return if look.exists(root) then "a wildcard reaches into it" else nil
	end
	local full = resolved(word, dir, look.home, look.temp)
	if look.exists(full) then
		return "it exists"
	end
	local parent = parentOf(full)
	if parent and look.exists(parent) then
		return "its folder exists"
	end
	return nil
end

-- Whether `path`, read with `look`'s home and temporary folder, is inside `dir`.
local function insideFor(path: string, dir: string, look: Look?): boolean
	if not look then
		return paths.inside(path, dir)
	end
	return paths.inside(resolved(path, dir, look.home, look.temp), dir)
end

-- Every path the calls named outside `dir`: with `look`, each that escapes
-- it; without, each spelled outside it.
function paths.outside(calls: { Call }, dir: string, look: Look?): { Finding }
	local found: { Finding } = {}
	for _, call in calls do
		local said = ""
		if typeof(call.input.command) == "string" then
			said = call.input.command :: string
			-- A substitution runs as a command of its own even inside quotes,
			-- so its words are read apart as well.
			local texts = { said }
			for inner in string.gmatch(said, "%$%((.-)%)") do
				table.insert(texts, inner)
			end
			for inner in string.gmatch(said, "`(.-)`") do
				table.insert(texts, inner)
			end
			for _, text in texts do
				for _, token in paths.tokens(text) do
					local named = if token.redirect then { token.text } else candidates(token.text)
					for _, path in named do
						if paths.null(path) or insideFor(path, dir, look) then
							continue
						end
						local why: Why? = if look then escapes(path, token.redirect, dir, look) else nil
						if why or not look then
							table.insert(found, { tool = call.tool, path = path, said = said, why = why })
						end
					end
				end
			end
		end
		for _, path in call.paths do
			if not insideFor(path, dir, look) then
				table.insert(found, { tool = call.tool, path = path, said = if said == "" then path else said, why = if look then "a file tool named it" else nil })
			end
		end
	end
	return found
end

return table.freeze(paths)
