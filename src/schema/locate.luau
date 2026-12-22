--!strict
-- One locator for target files: walks up from a starting path to the nearest
-- `.jig/jig.json` file, else falls back to `targets/<id>.json` under jig's
-- root. Never stops at a bare `.jig/` folder, since a worktree keeps run files
-- there without a `jig.json`.

local runtime = require("@runtime")

local locate = {}

locate.SEAT = ".jig/jig.json"

local function slashes(path: string): string
	return (string.gsub(path, "\\", "/"))
end

function locate.isAbsolute(path: string): boolean
	local norm = slashes(path)
	return string.match(norm, "^%a:") ~= nil or string.match(norm, "^/") ~= nil
end

function locate.normalize(path: string): string
	local norm = slashes(path)
	local prefix = string.match(norm, "^(%a:)") or ""
	local rooted = string.match(norm, "^%a?:?/") ~= nil
	local parts: { string } = {}
	for part in string.gmatch(string.sub(norm, #prefix + 1), "[^/]+") do
		if part == ".." then
			if #parts > 0 and parts[#parts] ~= ".." then
				table.remove(parts)
			elseif not rooted then
				table.insert(parts, "..")
			end
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	return prefix .. (if rooted then "/" else "") .. table.concat(parts, "/")
end

function locate.absolute(path: string): string
	local norm = slashes(path)
	if locate.isAbsolute(norm) then
		return locate.normalize(norm)
	end
	return locate.normalize(`{slashes(runtime.cwd())}/{norm}`)
end

function locate.join(dir: string, path: string): string
	if locate.isAbsolute(path) then
		return locate.normalize(path)
	end
	local base = string.gsub(slashes(dir), "/+$", "")
	if base == "" or base == "." then
		return locate.normalize(path)
	end
	return locate.normalize(`{base}/{path}`)
end

function locate.parentDir(path: string): string
	local norm = string.gsub(slashes(path), "/+$", "")
	local parent = string.match(norm, "^(.*)/[^/]+$")
	if parent == nil then
		return "."
	elseif parent == "" then
		return "/"
	elseif string.match(parent, "^%a:$") then
		return parent .. "/"
	end
	return parent
end

function locate.isSeat(file: string): boolean
	local norm = slashes(file)
	return norm == locate.SEAT or string.match(norm, "/%.jig/jig%.json$") ~= nil
end

function locate.hasSeat(dir: string): boolean
	local base = string.gsub(slashes(dir), "/+$", "")
	return runtime.isFile(`{base}/{locate.SEAT}`)
end

-- The absolute directory holding `.jig/` for a `.jig/jig.json` target file.
function locate.seatRoot(file: string): string
	local abs = locate.absolute(file)
	local root = string.match(abs, "^(.*)/%.jig/jig%.json$")
	if root == nil or root == "" then
		return "/"
	end
	if string.match(root, "^%a:$") then
		return root .. "/"
	end
	return root
end

local function ancestors(dir: string): { string }
	local path = string.gsub(slashes(dir), "/+$", "") :: string
	local found: { string } = {}
	while path ~= "" do
		table.insert(found, path)
		local parent = string.match(path, "^(.*)/[^/]*$")
		if parent == nil or parent == path then
			break
		end
		if parent == "" then
			table.insert(found, "/")
			break
		end
		if string.match(parent, "^%a:$") then
			table.insert(found, parent .. "/")
			break
		end
		path = parent
	end
	return found
end

-- Walks up from `start` (its directory when `start` is not a directory) to the
-- nearest `.jig/jig.json` file. Returns its absolute path, or nil.
function locate.walkUp(start: string): string?
	local abs = locate.absolute(start)
	local dir = if runtime.isDir(abs) then abs else locate.parentDir(abs)
	for _, at in ancestors(dir) do
		local base = if string.sub(at, -1) == "/" then string.sub(at, 1, -2) else at
		local candidate = `{base}/{locate.SEAT}`
		if runtime.isFile(candidate) then
			return candidate
		end
	end
	return nil
end

local function repoTarget(root: string, id: string): string
	local base = string.gsub(slashes(root), "/+$", "")
	if base == "" or base == "." then
		return `targets/{id}.json`
	end
	return `{base}/targets/{id}.json`
end

-- Finds a target's file: walks up from `from` (or from `idOrPath` when it is
-- a directory) to the nearest `.jig/jig.json`, accepts an existing or explicit
-- file path directly, and otherwise returns `targets/<id>.json` under `root`.
function locate.target(root: string, idOrPath: string, from: string?): string
	if typeof(from) == "string" and from ~= "" then
		local seated = locate.walkUp(from)
		if seated then
			return seated
		end
		return repoTarget(root, idOrPath)
	end
	if runtime.isFile(idOrPath) then
		return idOrPath
	end
	if runtime.isDir(idOrPath) then
		local seated = locate.walkUp(idOrPath)
		if seated then
			return seated
		end
		return `{string.gsub(slashes(idOrPath), "/+$", "")}/{locate.SEAT}`
	end
	if string.find(idOrPath, "[/\\]") or string.match(idOrPath, "%.json$") then
		return idOrPath
	end
	return repoTarget(root, idOrPath)
end

-- The target file for a run: the file recorded in `run.pins.targetFile` when
-- present (never re-walking from a worktree, and never silently falling back
-- if gone), else `locate.target(run.root, id)` for old runs or workflows
-- without a brief node.
function locate.forRun(
	run: { read root: string, read pins: { [string]: any }?, read inputs: { [string]: any }? },
	state: { [string]: any }?,
	shared: { [string]: any }?,
	inputs: { [string]: any }?
): (string?, string?)
	local brief = (state and state.brief) or (shared and shared.brief)
	local id = (typeof(brief) == "table" and brief.target)
		or (run.pins and run.pins.target)
		or (inputs and inputs.target)
		or (run.inputs and run.inputs.target)
	local targetId: string? = if typeof(id) == "string" and id ~= "" then id else nil
	local recorded = run.pins and run.pins.targetFile
	if typeof(recorded) == "string" and recorded ~= "" then
		return recorded, targetId
	end
	if not targetId then
		return nil, nil
	end
	return locate.target(run.root, targetId), targetId
end

-- Resolves a loaded target's checkout directory to an absolute normalized path.
function locate.checkout(target: { read path: string }, targetFile: string, fallbackRoot: string): string
	if locate.isAbsolute(target.path) then
		return locate.normalize(target.path)
	end
	local normFile = locate.absolute(targetFile)
	local base = string.match(normFile, "^(.*)/targets/[^/]+$") or locate.absolute(fallbackRoot)
	return locate.join(base, target.path)
end

-- Maps a seat key (`jig/<name>`) to `packs/<name>` under `root`, falling back
-- to `fallbackPacks/<name>` when given. Returns the absolute normalized path,
-- or nil and why when the key's namespace is unsupported.
function locate.seatDir(key: string, root: string?, fallbackPacks: string?): (string?, string?)
	local prefix, name = string.match(key, "^([^/]+)/(.+)$")
	if prefix ~= "jig" or not name or name == "" then
		return nil, `seat {key}: only jig/<name> packs in jig's packs/ are supported`
	end
	local basePacks = if root and root ~= "" then `{string.gsub(slashes(root), "/+$", "")}/packs` else "packs"
	local primary = locate.absolute(`{basePacks}/{name}`)
	if not runtime.isFile(`{primary}/pack.json`) and fallbackPacks and fallbackPacks ~= "" then
		local alt = locate.absolute(`{string.gsub(slashes(fallbackPacks), "/+$", "")}/{name}`)
		if runtime.isFile(`{alt}/pack.json`) then
			return alt, nil
		end
	end
	return primary, nil
end

local JIG_ROOT: string = (function(): string
	local source = string.gsub(debug.info(1, "s"), "\\", "/")
	source = string.match(source, '^%[string "(.*)"%]$') or source
	source = string.gsub(source, "^@", "")
	local matched = string.match(source, "^(.*)/src/schema")
	if not matched or matched == "" or matched == "." then
		return locate.absolute(".")
	end
	return locate.absolute(matched)
end)()

-- This repository's root directory, normalized and absolute.
function locate.jigRoot(): string
	return JIG_ROOT
end

-- This repository's own `packs/` directory, normalized and absolute.
function locate.jigPacks(): string
	return `{JIG_ROOT}/packs`
end

-- This repository's published pack helper API directory, normalized and absolute.
function locate.jigApi(): string
	return `{JIG_ROOT}/src/api`
end

-- `.luaurc` contents exposing only `@jig` to pack checks.
function locate.apiLuaurc(): string
	return runtime.jsonEncode({
		aliases = {
			jig = locate.jigApi(),
		},
	}) .. "\n"
end

-- Whether `path` equals or sits below `dir`, case-insensitively on normalized paths.
function locate.isInside(path: string, dir: string): boolean
	local normPath = string.lower((string.gsub(locate.absolute(path), "/+$", "")))
	local normDir = string.lower((string.gsub(locate.absolute(dir), "/+$", "")))
	return normPath == normDir or string.sub(normPath, 1, #normDir + 1) == normDir .. "/"
end

return table.freeze(locate)
