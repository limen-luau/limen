--!strict
-- Placeholder declarations, validation, expansion, and pack/`@limen` helper API
-- staging shared by every plug socket: pack checks, document kind status and
-- import plugs, launcher reader/report commands, and workflow gate commands.

local install = require("./install")
local locate = require("./locate")
local runtime = require("@runtime")

export type Socket = "check" | "status" | "import" | "launcher" | "workflow"

export type ExpandOptions = {
	-- When true, allowed placeholders absent from `values` stay intact for a
	-- later expansion pass (such as `{home}` on a launcher report command).
	partial: boolean?,
}

export type StageFs = locate.ApiFs & {
	read listDir: (path: string) -> { string },
	read jsonDecode: (text: string) -> unknown,
}

export type PackSpec = {
	dir: string,
	pack: string,
}

export type StageOptions = {
	targetFile: string,
	stageRoot: string | (() -> string),
	readOnly: boolean?,
	fs: StageFs?,
}

export type PackStager = (spec: PackSpec, seatSlug: string?) -> string

local plugs = {}

-- Allowed placeholders for each plug socket, in declared order.
local ALLOWED: { [Socket]: { string } } = {
	check = table.freeze({ "pack", "snapshot", "settings", "findings" }),
	status = table.freeze({ "pack", "document", "index" }),
	import = table.freeze({ "pack", "source", "output" }),
	launcher = table.freeze({
		"pack",
		"prompt",
		"workspace",
		"run",
		"model",
		"usd",
		"turns",
		"seconds",
		"allow",
		"allowJson",
		"command",
		"home",
	}),
	workflow = table.freeze({ "limen", "snapshot" }),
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
function plugs.expand(
	command: { string },
	values: { [string]: string },
	socket: Socket?,
	options: ExpandOptions?
): { string }
	local allowed = if socket then ALLOWED_SET[socket] else nil
	local allowedText = if socket then formatAllowed(socket) else ""
	local partial = if options and options.partial then true else false
	local argv: { string } = {}
	for _, part in command do
		local expanded = string.gsub(part, "{([^{}]*)}", function(name: string): string
			if allowed and not allowed[name] then
				error(`unknown placeholder "\{{name}}" for {socket} plug (allowed: {allowedText})`, 2)
			end
			local replacement = values[name]
			if replacement == nil then
				if allowed and not partial then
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

local function makeDirs(io: StageFs, dir: string)
	local norm = string.gsub(string.gsub(dir, "\\", "/"), "/+$", "")
	if norm == "" or io.isDir(norm) then
		return
	end
	local parent = string.match(norm, "^(.*)/[^/]+$")
	if parent and parent ~= "" and not string.match(parent, "^%a:$") then
		makeDirs(io, parent)
	end
	if not io.isDir(norm) then
		io.makeDir(norm)
	end
end

local function copyPackTree(io: StageFs, from: string, to: string)
	makeDirs(io, to)
	for _, name in io.listDir(from) do
		if name == ".git" then
			continue
		end
		local src = `{from}/{name}`
		local dst = `{to}/{name}`
		if io.isDir(src) then
			copyPackTree(io, src, dst)
		elseif io.isFile(src) then
			io.writeFile(dst, io.readFile(src))
		end
	end
end

local function ancestorLuaurc(io: StageFs, dir: string): string?
	local current = string.gsub(locate.absolute(dir), "/+$", "")
	while current ~= "" do
		local candidate = `{current}/.luaurc`
		if io.isFile(candidate) then
			return candidate
		end
		local parent = string.match(current, "^(.*)/[^/]+$")
		if not parent or parent == current then
			break
		end
		current = parent
	end
	return nil
end

local function luaurcHasLimen(io: StageFs, file: string): boolean
	local ok, decoded = pcall(io.jsonDecode, io.readFile(file))
	if not ok or typeof(decoded) ~= "table" then
		return false
	end
	local aliases = (decoded :: { [string]: unknown }).aliases
	return typeof(aliases) == "table" and typeof((aliases :: { [string]: unknown }).limen) == "string"
end

local function packMentionsLimenAlias(io: StageFs, dir: string): boolean
	local function scan(at: string): boolean
		for _, name in io.listDir(at) do
			if name == ".git" then
				continue
			end
			local full = `{at}/{name}`
			if io.isDir(full) then
				if scan(full) then
					return true
				end
			elseif (string.sub(name, -5) == ".luau" or string.sub(name, -4) == ".lua") and io.isFile(full) then
				if string.find(io.readFile(full), "@limen", 1, true) ~= nil then
					return true
				end
			end
		end
		return false
	end
	return io.isDir(dir) and scan(dir)
end

-- Returns a stateful pack stager ensuring `@limen` resolves to an isolated copy
-- of the published helper API: provisions `.limen/local/api/` for installed
-- packs (unless `readOnly`), leaves external packs with their own non-`@limen`
-- `.luaurc` untouched, and otherwise stages packs under `stageRoot` beside
-- `api/` and `.luaurc`.
function plugs.packStager(options: StageOptions): PackStager
	local io: StageFs = options.fs or (runtime :: any)
	local limenDir = install.limenDirFor(options.targetFile)
	local staged: { [string]: string } = {}
	local stageCount = 0

	return function(spec: PackSpec, seatSlug: string?): string
		local absDir = locate.absolute(spec.dir)
		if not options.readOnly and install.isInsideLocal(absDir, limenDir) then
			local localDir = `{limenDir}/{install.LOCAL}`
			locate.provisionApi(localDir, io)
			return absDir
		end
		if not locate.isInside(absDir, locate.limenRoot()) then
			local existingRc = ancestorLuaurc(io, absDir)
			if existingRc and not luaurcHasLimen(io, existingRc) and not packMentionsLimenAlias(io, absDir) then
				return absDir
			end
		end
		local prefix = seatSlug or spec.pack
		local cacheKey = `{prefix}|{string.lower(absDir)}`
		if staged[cacheKey] then
			return staged[cacheKey]
		end
		local stageRoot = if typeof(options.stageRoot) == "function"
			then (options.stageRoot :: () -> string)()
			else options.stageRoot :: string
		locate.provisionApi(stageRoot, io)
		local packSlug = string.gsub(spec.pack, "/", "-")
		local dest: string
		if seatSlug then
			dest = `{stageRoot}/{seatSlug}-{packSlug}`
		else
			stageCount += 1
			dest = `{stageRoot}/{packSlug}-{stageCount}`
		end
		if io.isDir(dest) then
			io.removeDir(dest)
		end
		copyPackTree(io, absDir, dest)
		staged[cacheKey] = dest
		return dest
	end
end

return table.freeze(plugs)
