--!strict
-- One locator for target files: walks up from a starting path to the nearest
-- `.limen/limen.json` file, else falls back to `targets/<id>.json` under limen's
-- root. Never stops at a bare `.limen/` folder, since a worktree keeps run files
-- there without a `limen.json`.

local apiVersion = require("../api/version")
local runtime = require("@runtime")

export type ApiFs = {
	read readFile: (path: string) -> string,
	read writeFile: (path: string, contents: string) -> (),
	read isFile: (path: string) -> boolean,
	read isDir: (path: string) -> boolean,
	read makeDir: (path: string) -> (),
	read removeDir: (path: string) -> (),
	read sha256: (data: string) -> string,
	read jsonEncode: (value: unknown) -> string,
}

local locate = {}

locate.SEAT = ".limen/limen.json"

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
	return norm == locate.SEAT or string.match(norm, "/%.limen/limen%.json$") ~= nil
end

function locate.hasSeat(dir: string): boolean
	local base = string.gsub(slashes(dir), "/+$", "")
	return runtime.isFile(`{base}/{locate.SEAT}`)
end

-- The absolute directory holding `.limen/` for a `.limen/limen.json` target file.
function locate.seatRoot(file: string): string
	local abs = locate.absolute(file)
	local root = string.match(abs, "^(.*)/%.limen/limen%.json$")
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
-- nearest `.limen/limen.json` file. Returns its absolute path, or nil.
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
-- a directory) to the nearest `.limen/limen.json`, accepts an existing or explicit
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

-- Maps a seat key (`limen/<name>`) to `packs/<name>` under `root`, falling back
-- to `fallbackPacks/<name>` when given. Returns the absolute normalized path,
-- or nil and why when the key's namespace is unsupported.
function locate.seatDir(key: string, root: string?, fallbackPacks: string?): (string?, string?)
	local prefix, name = string.match(key, "^([^/]+)/(.+)$")
	if prefix ~= "limen" or not name or name == "" then
		return nil, `seat {key}: only limen/<name> packs in limen's packs/ are supported`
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

local LIMEN_ROOT: string = (function(): string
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
function locate.limenRoot(): string
	return LIMEN_ROOT
end

-- This repository's own `packs/` directory, normalized and absolute.
function locate.limenPacks(): string
	return `{LIMEN_ROOT}/packs`
end

-- This repository's published pack helper API directory, normalized and absolute.
function locate.limenApi(): string
	return `{LIMEN_ROOT}/src/api`
end

local API_STAMP = ".api-version"

local API_SOURCES: { { dest: string, src: string } } = {
	{ dest = "init.luau", src = "src/api/init.luau" },
	{ dest = "version.luau", src = "src/api/version.luau" },
	{ dest = "glob.luau", src = "src/scope/glob.luau" },
	{ dest = "changes.luau", src = "src/api/changes.luau" },
	{ dest = "findings.luau", src = "src/api/findings.luau" },
	{ dest = "runtime/init.luau", src = "src/runtime/init.luau" },
	{ dest = "runtime/lune.luau", src = "src/runtime/lune.luau" },
	{ dest = "runtime/lute.luau", src = "src/runtime/lute.luau" },
	{ dest = "runtime/host.luau", src = "src/runtime/host.luau" },
	{ dest = "runtime/json.luau", src = "src/runtime/json.luau" },
	{ dest = "runtime/types.luau", src = "src/runtime/types.luau" },
}

local COMMENTS_EXPORT = table.concat({
	"return table.freeze({",
	"\tlanguage = comments.language,",
	"\tkind = comments.kind,",
	"\tlines = function(path: string, text: string): { Line }?",
	"\t\tif not comments.language(path) then",
	"\t\t\treturn nil",
	"\t\tend",
	"\t\treturn comments.lines(path, text)",
	"\tend,",
	"\tblocks = comments.blocks,",
	"})",
}, "\n") .. "\n"

local COMMITS_EXPORT = table.concat({
	"return table.freeze({",
	"\tparse = commits.parse,",
	"\tlogArgs = commits.logArgs,",
	"\tentries = commits.entries,",
	"\tvalidate = commits.validate,",
	"\tfindings = commits.findings,",
	"\tcheck = commits.check,",
	"\tlog = commits.log,",
	"\tdescribe = commits.describe,",
	"\texample = commits.example,",
	"})",
}, "\n") .. "\n"

type ApiFile = { dest: string, content: string }

local function makeDirs(io: ApiFs, dir: string)
	local norm = string.gsub(slashes(dir), "/+$", "")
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

local function apiFiles(io: ApiFs): ({ ApiFile }, string)
	local files: { ApiFile } = {}
	local hashParts: { string } = {}
	for _, spec in API_SOURCES do
		local content = io.readFile(`{LIMEN_ROOT}/{spec.src}`)
		table.insert(files, { dest = spec.dest, content = content })
		table.insert(hashParts, `{spec.dest}\0{io.sha256(content)}\n`)
	end
	local rawCommits = io.readFile(`{LIMEN_ROOT}/src/conventions/commits.luau`)
	local commitsContent, replaced = string.gsub(rawCommits, "return table%.freeze%(commits%)%s*$", function()
		return COMMITS_EXPORT
	end, 1)
	if replaced ~= 1 then
		error("src/conventions/commits.luau did not end with return table.freeze(commits)", 0)
	end
	table.insert(files, { dest = "commits.luau", content = commitsContent })
	table.insert(hashParts, `commits.luau\0{io.sha256(commitsContent)}\n`)
	local rawComments = io.readFile(`{LIMEN_ROOT}/src/notes/comments.luau`)
	local commentsContent, commentsReplaced = string.gsub(rawComments, "return table%.freeze%(comments%)%s*$", function()
		return COMMENTS_EXPORT
	end, 1)
	if commentsReplaced ~= 1 then
		error("src/notes/comments.luau did not end with return table.freeze(comments)", 0)
	end
	table.insert(files, { dest = "comments.luau", content = commentsContent })
	table.insert(hashParts, `comments.luau\0{io.sha256(commentsContent)}\n`)
	local stamp = `{apiVersion}\n{io.sha256(table.concat(hashParts))}\n`
	return files, stamp
end

-- `.luaurc` contents exposing only `@limen` to pack checks, pointing at `apiPath`
-- (default `./api`, a self-contained copy beside `.luaurc`).
function locate.apiLuaurc(apiPath: string?): string
	return runtime.jsonEncode({
		aliases = {
			limen = apiPath or "./api",
		},
	}) .. "\n"
end

-- Copies the published `@limen` modules as a self-contained tree into `apiDir`,
-- refreshing whenever the API version, contents, or files differ.
function locate.syncApi(apiDir: string, fs: ApiFs?): string
	local io: ApiFs = fs or (runtime :: any)
	local target = string.gsub(locate.absolute(apiDir), "/+$", "")
	local files, stamp = apiFiles(io)
	local stampPath = `{target}/{API_STAMP}`
	if io.isFile(stampPath) and io.readFile(stampPath) == stamp then
		local complete = true
		for _, file in files do
			if not io.isFile(`{target}/{file.dest}`) then
				complete = false
				break
			end
		end
		if complete then
			return target
		end
	end
	if io.isDir(target) then
		io.removeDir(target)
	end
	makeDirs(io, `{target}/runtime`)
	for _, file in files do
		io.writeFile(`{target}/{file.dest}`, file.content)
	end
	io.writeFile(stampPath, stamp)
	return target
end

-- Materializes the self-contained `@limen` API copy at `<parentDir>/api` and
-- writes `<parentDir>/.luaurc` pointing `@limen` to `./api`.
function locate.provisionApi(parentDir: string, fs: ApiFs?): string
	local io: ApiFs = fs or (runtime :: any)
	local base = string.gsub(locate.absolute(parentDir), "/+$", "")
	makeDirs(io, base)
	local apiDir = locate.syncApi(`{base}/api`, io)
	local rcPath = `{base}/.luaurc`
	local rcContents = locate.apiLuaurc("./api")
	if not io.isFile(rcPath) or io.readFile(rcPath) ~= rcContents then
		io.writeFile(rcPath, rcContents)
	end
	return apiDir
end

-- Whether `path` equals or sits below `dir`, case-insensitively on normalized paths.
function locate.isInside(path: string, dir: string): boolean
	local normPath = string.lower((string.gsub(locate.absolute(path), "/+$", "")))
	local normDir = string.lower((string.gsub(locate.absolute(dir), "/+$", "")))
	return normPath == normDir or string.sub(normPath, 1, #normDir + 1) == normDir .. "/"
end

return table.freeze(locate)
