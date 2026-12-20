--!strict
-- Shared settings, snapshot, and declared-file reader for the versions pack.
-- Reads settings only from `{settings}` and declared files only from the
-- worktree named by the snapshot (or directory argument).

local runtime = require("@runtime")
local schemes = require("./schemes")

export type BuildSource = "commits" | "release-count"

export type DeclaredSpec = {
	file: string,
	key: string,
	format: "toml" | "json",
	segments: { string },
}

export type Settings = {
	scheme: schemes.Scheme,
	build: BuildSource?,
	declared: { DeclaredSpec },
}

export type DeclaredVersion = {
	file: string,
	key: string,
	raw: string,
	parsed: schemes.Version,
}

local declared = {}

function declared.die(message: string): never
	runtime.eprint(message)
	return runtime.exit(2)
end

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "/+$", "") :: string
	return if out == "" then "." else out
end

local function isAbsolute(path: string): boolean
	return string.match(path, "^%a:") ~= nil or string.match(path, "^/") ~= nil
end

local function splitKey(key: string): { string }?
	if key == "" then
		return nil
	end
	local segments: { string } = {}
	local start = 1
	while true do
		local at = string.find(key, ".", start, true)
		local seg = if at then string.sub(key, start, at - 1) else string.sub(key, start)
		if seg == "" then
			return nil
		end
		table.insert(segments, seg)
		if not at then
			break
		end
		start = at + 1
	end
	return segments
end

local function extensionFormat(file: string): ("toml" | "json")?
	local lower = string.lower(file)
	if string.sub(lower, -5) == ".toml" then
		return "toml"
	elseif string.sub(lower, -5) == ".json" then
		return "json"
	end
	return nil
end

local function isSafeRelative(path: string): boolean
	if path == "" or isAbsolute(path) or string.find(path, "\\", 1, true) ~= nil then
		return false
	end
	for seg in string.gmatch(path, "[^/]+") do
		if seg == ".." then
			return false
		end
	end
	return true
end

local function isArray(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end
	local tbl = value :: { [unknown]: unknown }
	local count = 0
	for k in tbl do
		if typeof(k) ~= "number" or k < 1 or k % 1 ~= 0 then
			return false
		end
		count += 1
	end
	return count > 0 and count == #tbl
end

function declared.resolveTarget(): (string, string)
	local arg1 = runtime.args[1]
	local arg2 = runtime.args[2]
	if typeof(arg1) ~= "string" or arg1 == "" then
		declared.die("expected a snapshot file or repository directory as the first argument")
	end
	if typeof(arg2) ~= "string" or arg2 == "" then
		declared.die("expected a settings JSON file as the second argument")
	end

	local worktree: string
	if runtime.isDir(arg1) then
		worktree = normalizePath(arg1)
	else
		if not runtime.isFile(arg1) then
			declared.die(`snapshot or directory does not exist: {arg1}`)
		end
		local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(arg1))
		if not ok or typeof(decoded) ~= "table" then
			declared.die(`snapshot is not valid JSON: {arg1}`)
		end
		local snapshot = decoded :: { [string]: any }
		if snapshot.version ~= 1 then
			declared.die(`unsupported snapshot version: {tostring(snapshot.version)}`)
		end
		if typeof(snapshot.worktree) ~= "string" or snapshot.worktree == "" then
			declared.die("no worktree: a worktree node runs before any gate")
		end
		worktree = normalizePath(snapshot.worktree)
	end

	local settingsFile = if isAbsolute(arg2) then normalizePath(arg2) else `{worktree}/{arg2}`
	return worktree, settingsFile
end

function declared.loadSettings(settingsFile: string): Settings
	if not runtime.isFile(settingsFile) then
		declared.die(`settings file does not exist: {settingsFile}`)
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(settingsFile))
	if not ok or typeof(decoded) ~= "table" then
		declared.die(`settings file is not valid JSON: {settingsFile}`)
	end
	local raw = decoded :: { [string]: unknown }

	if not schemes.isScheme(raw.scheme) then
		declared.die(`settings.scheme: expected "semver" or "cargo-build", got {tostring(raw.scheme)}`)
	end
	local scheme = raw.scheme :: schemes.Scheme

	local build: BuildSource? = nil
	if raw.build ~= nil then
		if raw.build ~= "commits" and raw.build ~= "release-count" then
			declared.die(`settings.build: expected "commits" or "release-count", got {tostring(raw.build)}`)
		end
		build = raw.build :: BuildSource
	end
	if scheme == "cargo-build" and build == nil then
		declared.die('settings.build: required for scheme "cargo-build" ("commits" or "release-count")')
	end

	if typeof(raw.declared) ~= "table" then
		declared.die("settings.declared: expected a non-empty array of { file, key } objects")
	end
	local list = raw.declared :: { unknown }
	if #list == 0 then
		declared.die("settings.declared: expected at least one declared file")
	end

	local specs: { DeclaredSpec } = {}
	for index, entry in list do
		if typeof(entry) ~= "table" then
			declared.die(`settings.declared[{index}]: expected an object with file and key`)
		end
		local item = entry :: { [string]: unknown }
		if typeof(item.file) ~= "string" or not isSafeRelative(item.file) then
			declared.die(`settings.declared[{index}].file: expected a relative file path inside the worktree`)
		end
		local file = item.file :: string
		local format = extensionFormat(file)
		if not format then
			declared.die(`settings.declared[{index}].file: unsupported extension on "{file}" (expected .toml or .json)`)
		end
		if typeof(item.key) ~= "string" then
			declared.die(`settings.declared[{index}].key: expected a dotted key string`)
		end
		local segments = splitKey(item.key :: string)
		if not segments then
			declared.die(`settings.declared[{index}].key: invalid dotted key "{item.key}"`)
		end
		table.insert(specs, {
			file = file,
			key = item.key :: string,
			format = format,
			segments = segments,
		})
	end

	return {
		scheme = scheme,
		build = build,
		declared = specs,
	}
end

function declared.loadContext(): (string, Settings)
	local worktree, settingsFile = declared.resolveTarget()
	return worktree, declared.loadSettings(settingsFile)
end

-- Traverses a decoded document along dotted `segments`. Refuses arrays
-- (such as TOML arrays of tables) with a message naming the array segment.
local function lookup(doc: unknown, spec: DeclaredSpec): (unknown?, string?)
	local cur: unknown = doc
	local traversed: { string } = {}
	for _, seg in spec.segments do
		if isArray(cur) then
			local at = if #traversed > 0 then table.concat(traversed, ".") else "<root>"
			return nil, `{spec.file} ({spec.key}): "{at}" is an array of tables (array); dotted keys traverse tables only`
		end
		if typeof(cur) ~= "table" then
			local at = if #traversed > 0 then table.concat(traversed, ".") else "<root>"
			return nil, `{spec.file} ({spec.key}): "{at}" is {typeof(cur)}, not a table`
		end
		local nextVal = (cur :: { [string]: unknown })[seg]
		table.insert(traversed, seg)
		if nextVal == nil then
			return nil, `{spec.file} ({spec.key}): key not found at "{table.concat(traversed, ".")}"`
		end
		cur = nextVal
	end
	return cur, nil
end

function declared.readAll(worktree: string, settings: Settings): ({ DeclaredVersion }, { string })
	local versions: { DeclaredVersion } = {}
	local findings: { string } = {}

	for _, spec in settings.declared do
		if spec.format == "toml" and runtime.lacks.toml then
			declared.die(`cannot read {spec.file}: {runtime.lacks.toml}`)
		end
		local fullPath = `{worktree}/{spec.file}`
		if not runtime.isFile(fullPath) then
			table.insert(findings, `{spec.file}: file does not exist`)
			continue
		end
		local text = runtime.readFile(fullPath)
		local decodeOk, decoded: unknown
		if spec.format == "toml" then
			decodeOk, decoded = pcall(runtime.tomlDecode, text)
		else
			decodeOk, decoded = pcall(runtime.jsonDecode, text)
		end
		if not decodeOk or typeof(decoded) ~= "table" then
			table.insert(findings, `{spec.file}: invalid {string.upper(spec.format)}: {tostring(decoded)}`)
			continue
		end
		local val, lookupErr = lookup(decoded, spec)
		if lookupErr then
			table.insert(findings, lookupErr)
			continue
		end
		if typeof(val) ~= "string" then
			table.insert(findings, `{spec.file} ({spec.key}): expected a version string, got {typeof(val)}`)
			continue
		end
		local parsed, parseErr = schemes.parse(settings.scheme, val :: string)
		if not parsed then
			table.insert(findings, `{spec.file} ({spec.key}): invalid {settings.scheme} version "{val}": {parseErr}`)
			continue
		end
		table.insert(versions, {
			file = spec.file,
			key = spec.key,
			raw = val :: string,
			parsed = parsed,
		})
	end

	return versions, findings
end

function declared.sameVersion(scheme: schemes.Scheme, a: DeclaredVersion, b: DeclaredVersion): boolean
	if scheme == "cargo-build" then
		return schemes.compare(scheme, a.parsed, b.parsed) == 0
	end
	return a.raw == b.raw
end

return table.freeze(declared)
