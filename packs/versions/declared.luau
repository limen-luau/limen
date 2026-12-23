--!strict
-- Shared settings, snapshot, and declared-file reader for the versions pack.
-- Reads settings only from `{settings}` and declared files only from the
-- worktree named by the snapshot (or directory argument).

local runtime = require("@limen/runtime")
local schemes = require("./schemes")

export type BuildSource = "commits" | "release-count"

export type DeclaredSpec = {
	file: string,
	key: string,
	format: "toml" | "json",
	segments: { string },
}

export type UnitRule = {
	glob: string,
	declared: { DeclaredSpec },
	tag: string,
}

export type ResolvedUnit = {
	name: string,
	folder: string,
	tagPrefix: string,
	declared: { DeclaredSpec },
}

export type Settings = {
	scheme: schemes.Scheme,
	build: BuildSource?,
	declared: { DeclaredSpec },
	units: { UnitRule },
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

local function isSafeRelativeGlob(path: string): boolean
	if not isSafeRelative(path) then
		return false
	end
	if string.find(path, "//", 1, true) ~= nil then
		return false
	end
	local trimmed = string.gsub(path, "/+$", "")
	if trimmed == "" then
		return false
	end
	for seg in string.gmatch(trimmed, "[^/]+") do
		if seg == "." or seg == ".." then
			return false
		end
	end
	return true
end

local function splitPath(path: string): { string }
	local segments: { string } = {}
	for segment in string.gmatch(path, "[^/]+") do
		table.insert(segments, segment)
	end
	return segments
end

local function segmentMatches(pattern: string, text: string): boolean
	local p, t = 1, 1
	local star, resume = 0, 0
	while t <= #text do
		local c = string.sub(pattern, p, p)
		if c == "*" then
			star, resume = p, t
			p += 1
		elseif p <= #pattern and (c == "?" or c == string.sub(text, t, t)) then
			p += 1
			t += 1
		elseif star > 0 then
			resume += 1
			p, t = star + 1, resume
		else
			return false
		end
	end
	while string.sub(pattern, p, p) == "*" do
		p += 1
	end
	return p > #pattern
end

local function segmentsMatch(pattern: { string }, i: number, path: { string }, j: number): boolean
	if i > #pattern then
		return j > #path
	end
	if pattern[i] == "**" then
		for k = j, #path + 1 do
			if segmentsMatch(pattern, i + 1, path, k) then
				return true
			end
		end
		return false
	end
	if j > #path or not segmentMatches(pattern[i], path[j]) then
		return false
	end
	return segmentsMatch(pattern, i + 1, path, j + 1)
end

local function walkMatchingDirs(
	worktree: string,
	relDir: string,
	depth: number,
	firstStarStar: number?,
	patSegs: { string },
	out: { string }
)
	local fullDir = if relDir == "" then worktree else `{worktree}/{relDir}`
	local ok, entries = pcall(runtime.listDir, fullDir)
	if not ok or typeof(entries) ~= "table" then
		return
	end
	local sorted = table.clone(entries :: { string })
	table.sort(sorted)
	for _, entry in sorted do
		if entry == ".git" or entry == ".limen" then
			continue
		end
		local childRel = if relDir == "" then entry else `{relDir}/{entry}`
		local childFull = `{fullDir}/{entry}`
		if not runtime.isDir(childFull) then
			continue
		end
		if firstStarStar ~= nil then
			if depth < firstStarStar and not segmentMatches(patSegs[depth], entry) then
				continue
			end
			if segmentsMatch(patSegs, 1, splitPath(childRel), 1) then
				table.insert(out, childRel)
			end
			walkMatchingDirs(worktree, childRel, depth + 1, firstStarStar, patSegs, out)
		else
			if segmentMatches(patSegs[depth], entry) then
				if depth == #patSegs then
					table.insert(out, childRel)
				else
					walkMatchingDirs(worktree, childRel, depth + 1, nil, patSegs, out)
				end
			end
		end
	end
end

local function matchFolders(worktree: string, pattern: string): { string }
	local patSegs = splitPath(pattern)
	if #patSegs == 0 then
		return {}
	end
	local firstStarStar: number? = nil
	for idx, seg in patSegs do
		if seg == "**" then
			firstStarStar = idx
			break
		end
	end
	local out: { string } = {}
	walkMatchingDirs(worktree, "", 1, firstStarStar, patSegs, out)
	return out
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

local function parseDeclaredList(value: unknown, fieldPath: string): { DeclaredSpec }
	if typeof(value) ~= "table" then
		declared.die(`{fieldPath}: expected a non-empty array of \{ file, key \} objects`)
	end
	local list = value :: { unknown }
	if #list == 0 then
		declared.die(`{fieldPath}: expected at least one declared file`)
	end

	local specs: { DeclaredSpec } = {}
	for index, entry in list do
		if typeof(entry) ~= "table" then
			declared.die(`{fieldPath}[{index}]: expected an object with file and key`)
		end
		local item = entry :: { [string]: unknown }
		if typeof(item.file) ~= "string" or not isSafeRelative(item.file) then
			declared.die(`{fieldPath}[{index}].file: expected a relative file path inside the worktree`)
		end
		local file = item.file :: string
		local format = extensionFormat(file)
		if not format then
			declared.die(`{fieldPath}[{index}].file: unsupported extension on "{file}" (expected .toml or .json)`)
		end
		if typeof(item.key) ~= "string" then
			declared.die(`{fieldPath}[{index}].key: expected a dotted key string`)
		end
		local segments = splitKey(item.key :: string)
		if not segments then
			declared.die(`{fieldPath}[{index}].key: invalid dotted key "{item.key}"`)
		end
		table.insert(specs, {
			file = file,
			key = item.key :: string,
			format = format,
			segments = segments,
		})
	end
	return specs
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

	local specs: { DeclaredSpec } = {}
	if raw.declared ~= nil then
		specs = parseDeclaredList(raw.declared, "settings.declared")
	end

	local unitRules: { UnitRule } = {}
	if raw.units ~= nil then
		if typeof(raw.units) ~= "table" then
			declared.die("settings.units: expected a non-empty array of { glob, declared, tag } objects")
		end
		local list = raw.units :: { unknown }
		if #list == 0 then
			declared.die("settings.units: expected at least one unit rule")
		end
		for index, entry in list do
			if typeof(entry) ~= "table" then
				declared.die(`settings.units[{index}]: expected an object with glob, declared, and tag`)
			end
			local item = entry :: { [string]: unknown }
			if typeof(item.glob) ~= "string" or not isSafeRelativeGlob(item.glob) then
				declared.die(`settings.units[{index}].glob: expected a relative folder glob inside the worktree`)
			end
			local glob = string.gsub(item.glob :: string, "/+$", "")
			local unitDeclared = parseDeclaredList(item.declared, `settings.units[{index}].declared`)
			if typeof(item.tag) ~= "string" or item.tag == "" or string.find(item.tag, "%s") ~= nil then
				declared.die(`settings.units[{index}].tag: expected a non-empty tag prefix without whitespace`)
			end
			table.insert(unitRules, {
				glob = glob,
				declared = unitDeclared,
				tag = item.tag :: string,
			})
		end
	end

	if #specs == 0 and #unitRules == 0 then
		declared.die("settings: expected at least one of declared or units")
	end

	return {
		scheme = scheme,
		build = build,
		declared = specs,
		units = unitRules,
	}
end

function declared.resolveUnits(worktree: string, settings: Settings): ({ ResolvedUnit }, { string })
	local units: { ResolvedUnit } = {}
	local findings: { string } = {}
	local seenFolders: { [string]: boolean } = {}
	local seenPrefixes: { [string]: string } = {}

	for index, rule in settings.units do
		local folders = matchFolders(worktree, rule.glob)
		if #folders == 0 then
			table.insert(findings, `units[{index}] ("{rule.glob}"): glob matched no folders`)
			continue
		end
		for _, folder in folders do
			local name = string.match(folder, "([^/]+)$") or folder
			if seenFolders[folder] then
				table.insert(findings, `unit {name} ({folder}): matched by more than one units rule`)
				continue
			end
			seenFolders[folder] = true
			local tagPrefix = (string.gsub(rule.tag, "{name}", function()
				return name
			end))
			if seenPrefixes[tagPrefix] then
				table.insert(
					findings,
					`unit {name} ({folder}): tag prefix "{tagPrefix}" collides with {seenPrefixes[tagPrefix]}`
				)
				continue
			end
			seenPrefixes[tagPrefix] = folder
			local unitSpecs: { DeclaredSpec } = {}
			for _, spec in rule.declared do
				table.insert(unitSpecs, {
					file = `{folder}/{spec.file}`,
					key = spec.key,
					format = spec.format,
					segments = spec.segments,
				})
			end
			table.insert(units, {
				name = name,
				folder = folder,
				tagPrefix = tagPrefix,
				declared = unitSpecs,
			})
		end
	end

	return units, findings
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

function declared.readSpecs(
	worktree: string,
	scheme: schemes.Scheme,
	specs: { DeclaredSpec }
): ({ DeclaredVersion }, { string })
	local versions: { DeclaredVersion } = {}
	local findings: { string } = {}

	for _, spec in specs do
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
		local parsed, parseErr = schemes.parse(scheme, val :: string)
		if not parsed then
			table.insert(findings, `{spec.file} ({spec.key}): invalid {scheme} version "{val}": {parseErr}`)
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

function declared.readAll(worktree: string, settings: Settings): ({ DeclaredVersion }, { string })
	return declared.readSpecs(worktree, settings.scheme, settings.declared)
end

function declared.sameVersion(scheme: schemes.Scheme, a: DeclaredVersion, b: DeclaredVersion): boolean
	if scheme == "cargo-build" then
		return schemes.compare(scheme, a.parsed, b.parsed) == 0
	end
	return a.raw == b.raw
end

return table.freeze(declared)
