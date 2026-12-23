--!strict
-- The neutrality check plug: verifies that configured directories name no
-- configured project, language or toolchain beyond a baseline that may only
-- shrink, and that the baseline holds no stale entries.
--
--   lune run plugs/neutrality.luau [<snapshot.json> | <repo-dir>] [<settings.json>] [--against <ref>]
--
-- With no arguments, checks the current directory with default settings (no
-- project-specific names or scope). A relative settings path resolves against
-- the checked repository.
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local neutrality = require("@conventions/neutrality")
local runtime = require("@runtime")

local function die(message: string): never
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

local function parseArgs(): ({ string }, string?)
	local positional: { string } = {}
	local against: string? = nil
	local index = 1
	while index <= #runtime.args do
		local arg = runtime.args[index]
		if arg == "--against" then
			local value = runtime.args[index + 1]
			if typeof(value) ~= "string" or value == "" then
				die("--against requires a git ref")
			end
			against = value
			index += 2
		else
			table.insert(positional, arg)
			index += 1
		end
	end
	return positional, against
end

local function resolveTarget(positional: { string }): (string, string?, string?, { [string]: any }?)
	local arg1 = positional[1]
	local arg2 = positional[2]
	if arg1 == nil or arg1 == "" then
		return normalizePath(runtime.cwd()), nil, nil, nil
	end
	if runtime.isDir(arg1) then
		return normalizePath(arg1), if typeof(arg2) == "string" and arg2 ~= "" then arg2 else nil, nil, nil
	end
	if not runtime.isFile(arg1) then
		die(`snapshot or directory does not exist: {arg1}`)
	end
	local decodedOk, decoded = pcall(runtime.jsonDecode, runtime.readFile(arg1))
	if not decodedOk or typeof(decoded) ~= "table" then
		die(`snapshot is not valid JSON: {arg1}`)
	end
	local snapshot = decoded :: { [string]: any }
	if snapshot.version ~= 1 then
		die(`unsupported snapshot version: {tostring(snapshot.version)}`)
	end
	local worktree = snapshot.worktree
	if typeof(worktree) ~= "string" or worktree == "" then
		die("no worktree: a worktree node runs before any gate")
	end
	local base = if typeof(snapshot.base) == "string" and snapshot.base ~= "" then snapshot.base else nil
	return normalizePath(worktree), if typeof(arg2) == "string" and arg2 ~= "" then arg2 else nil, base, snapshot
end

local function stringArray(value: unknown, label: string): { string }
	if value == nil then
		return {}
	end
	if typeof(value) ~= "table" then
		die(`{label}: expected an array of strings`)
	end
	local out: { string } = {}
	for index, item in value :: { unknown } do
		if typeof(item) ~= "string" then
			die(`{label}[{index}]: expected a string`)
		end
		table.insert(out, item :: string)
	end
	return out
end

local function allowedForMap(value: unknown, label: string): { [string]: { string } }?
	if value == nil then
		return nil
	end
	if typeof(value) ~= "table" then
		die(`{label}: expected an object mapping names to arrays of paths`)
	end
	local out: { [string]: { string } } = {}
	for key, paths in value :: { [unknown]: unknown } do
		if typeof(key) ~= "string" then
			die(`{label}: expected string keys`)
		end
		out[string.lower(key :: string)] = stringArray(paths, `{label}.{key}`)
	end
	return out
end

local function parseGroups(settings: { [string]: unknown }): { neutrality.Group }
	if settings.groups ~= nil then
		if typeof(settings.groups) ~= "table" then
			die("settings.groups: expected an array of group objects")
		end
		local out: { neutrality.Group } = {}
		for index, item in settings.groups :: { unknown } do
			if typeof(item) ~= "table" then
				die(`settings.groups[{index}]: expected an object`)
			end
			local tbl = item :: { [string]: unknown }
			local id: string? = nil
			if tbl.id ~= nil then
				if typeof(tbl.id) ~= "string" then
					die(`settings.groups[{index}].id: expected a string`)
				end
				id = tbl.id :: string
			end
			local group: neutrality.Group = {
				id = id,
				names = stringArray(tbl.names, `settings.groups[{index}].names`),
				scope = if tbl.scope ~= nil then stringArray(tbl.scope, `settings.groups[{index}].scope`) else nil,
				exclude = if tbl.exclude ~= nil then stringArray(tbl.exclude, `settings.groups[{index}].exclude`) else nil,
				allowed = if tbl.allowed ~= nil then stringArray(tbl.allowed, `settings.groups[{index}].allowed`) else nil,
				allowedFor = allowedForMap(tbl.allowedFor, `settings.groups[{index}].allowedFor`),
				strip = if tbl.strip ~= nil then stringArray(tbl.strip, `settings.groups[{index}].strip`) else nil,
				exampleMarks = if tbl.exampleMarks ~= nil then stringArray(tbl.exampleMarks, `settings.groups[{index}].exampleMarks`) else nil,
				commentPrefixes = if tbl.commentPrefixes ~= nil then stringArray(tbl.commentPrefixes, `settings.groups[{index}].commentPrefixes`) else nil,
			}
			table.insert(out, group)
		end
		return out
	end
	return {
		{
			names = stringArray(settings.names, "settings.names"),
			scope = if settings.scope ~= nil then stringArray(settings.scope, "settings.scope") else nil,
			exclude = if settings.exclude ~= nil then stringArray(settings.exclude, "settings.exclude") else nil,
			allowed = if settings.allowed ~= nil then stringArray(settings.allowed, "settings.allowed") else nil,
			allowedFor = allowedForMap(settings.allowedFor, "settings.allowedFor"),
		},
	}
end

local function relativeToRepo(repoRoot: string, settingsPath: string, settingsFile: string): string?
	if not isAbsolute(settingsPath) then
		local rel = string.gsub(settingsPath, "\\", "/")
		rel = string.gsub(rel, "^%./", "") :: string
		return rel
	end
	local absRoot = if isAbsolute(repoRoot) then repoRoot else normalizePath(`{normalizePath(runtime.cwd())}/{repoRoot}`)
	local normFile = normalizePath(settingsFile)
	local prefix = absRoot .. "/"
	if string.lower(string.sub(normFile, 1, #prefix)) == string.lower(prefix) then
		return string.sub(normFile, #prefix + 1)
	end
	return nil
end

local function listCandidatePaths(root: string, snapshot: { [string]: any }?): { string }
	local set: { [string]: boolean } = {}
	local listed = runtime.run("git", { "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard" })
	if listed.ok then
		for path in string.gmatch(listed.stdout, "[^%z]+") do
			if string.sub(path, 1, 5) ~= ".git/" and string.sub(path, 1, 11) ~= ".limen/local/" then
				set[path] = true
			end
		end
		if snapshot and typeof(snapshot.changed) == "table" then
			for _, entry in snapshot.changed do
				if typeof(entry) == "table" then
					local row = entry :: { [string]: unknown }
					if typeof(row.path) == "string" and row.path ~= "" then
						local path = string.gsub(row.path :: string, "\\", "/")
						if string.sub(path, 1, 5) ~= ".git/" and string.sub(path, 1, 11) ~= ".limen/local/" then
							set[path] = true
						end
					end
				end
			end
		end
	else
		local function walk(dir: string)
			local full = if dir == "" then root else `{root}/{dir}`
			for _, name in runtime.listDir(full) do
				local path = if dir == "" then name else `{dir}/{name}`
				if name == ".git" or path == ".limen/local" then
					continue
				end
				if runtime.isDir(`{root}/{path}`) then
					walk(path)
				else
					set[path] = true
				end
			end
		end
		walk("")
	end
	local out: { string } = {}
	for path in set do
		if runtime.isFile(`{root}/{path}`) then
			table.insert(out, path)
		end
	end
	table.sort(out)
	return out
end

local function collectFiles(root: string, groups: { neutrality.Group }, skipRel: string?, snapshot: { [string]: any }?): { neutrality.File }
	local candidates = listCandidatePaths(root, snapshot)
	local out: { neutrality.File } = {}
	for _, path in candidates do
		if skipRel and path == skipRel then
			continue
		end
		local needed = false
		for _, group in groups do
			if neutrality.inScope(group, path) then
				needed = true
				break
			end
		end
		if needed then
			table.insert(out, { path = path, text = runtime.readFile(`{root}/{path}`) })
		end
	end
	return out
end

local positional, cliAgainst = parseArgs()
local repoRoot, settingsArg, snapshotBase, snapshot = resolveTarget(positional)

if settingsArg == nil then
	runtime.print("no settings given: 0 name(s) and 0 path(s) configured; nothing project-specific checked")
	return runtime.exit(0)
end

local settingsPath = settingsArg :: string
local settingsFile = if isAbsolute(settingsPath) then settingsPath else `{repoRoot}/{settingsPath}`
if not runtime.isFile(settingsFile) then
	die(`settings file does not exist: {settingsFile}`)
end
local okSettings, decodedSettings = pcall(runtime.jsonDecode, runtime.readFile(settingsFile))
if not okSettings or typeof(decodedSettings) ~= "table" then
	die(`settings file is not valid JSON: {settingsFile}`)
end
local settings = decodedSettings :: { [string]: unknown }

local groups = parseGroups(settings)
local strip = stringArray(settings.strip, "settings.strip")
local exampleMarks: { string }? = if settings.exampleMarks ~= nil
	then stringArray(settings.exampleMarks, "settings.exampleMarks")
	else nil
local commentPrefixes: { string }? = if settings.commentPrefixes ~= nil
	then stringArray(settings.commentPrefixes, "settings.commentPrefixes")
	else nil

local baseline, baseErr = neutrality.validateBaseline(settings.baseline)
if not baseline then
	die(`{settingsFile}: {baseErr}`)
end

local settingsAgainst: string? = nil
if settings.against ~= nil then
	if typeof(settings.against) ~= "string" then
		die("settings.against: expected a string")
	end
	local againstStr = settings.against :: string
	if againstStr ~= "" then
		settingsAgainst = againstStr
	end
end

local againstRef = cliAgainst or snapshotBase or settingsAgainst
local reference: neutrality.Counts? = nil
if againstRef and not isAbsolute(settingsPath) then
	local gitRel = string.gsub(settingsPath, "\\", "/")
	local shown = runtime.run("git", { "-C", repoRoot, "show", `{againstRef}:{gitRel}` })
	if shown.ok then
		local refOk, refDecoded = pcall(runtime.jsonDecode, shown.stdout)
		if refOk and typeof(refDecoded) == "table" then
			local refTbl = refDecoded :: { [string]: unknown }
			local refBaseline = neutrality.validateBaseline(refTbl.baseline)
			if refBaseline then
				reference = refBaseline
			end
		end
	end
end

local settingsRel = relativeToRepo(repoRoot, settingsPath, settingsFile)
local files = collectFiles(repoRoot, groups, settingsRel, snapshot)
local hits = neutrality.scan(files, {
	groups = groups,
	strip = strip,
	exampleMarks = exampleMarks,
	commentPrefixes = commentPrefixes,
})
local counts = neutrality.count(hits)
local problems = neutrality.compare(counts, baseline :: neutrality.Counts, reference)

if #problems > 0 then
	local findings: { string } = {}
	for _, line in problems do
		table.insert(findings, line)
	end
	for _, hit in hits do
		local allowed = ((baseline :: neutrality.Counts)[hit.path] or {})[hit.name] or 0
		if ((counts[hit.path] or {})[hit.name] or 0) > allowed then
			table.insert(findings, `  {hit.path}:{hit.line}: {hit.name}: {string.match(hit.text, "^%s*(.-)%s*$")}`)
		end
	end
	runtime.print(`{#problems} neutrality violation(s): {problems[1]}`)
	for _, line in findings do
		runtime.print(line)
	end
	runtime.exit(1)
end

local entries = 0
for _, perFile in baseline :: neutrality.Counts do
	for _ in perFile do
		entries += 1
	end
end
runtime.print(`{#hits} named reference(s) across {#files} file(s), each in the baseline ({entries} entries); nothing new`)
runtime.exit(0)
