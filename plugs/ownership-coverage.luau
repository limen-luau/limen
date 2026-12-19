--!strict
-- The ownership-coverage check plug: verifies that every tracked file in the
-- repository has exactly one owning role in the pack that binds it.
--
--   lune run plugs/ownership-coverage.luau [<snapshot.json> | <repo-dir>] [<settings.json>]
--
-- With no arguments, checks the current directory with default settings (no
-- pack configured). A relative settings path resolves against the checked
-- repository.
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")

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

local function resolveTarget(): (string, string?, { [string]: any }?)
	local arg1 = runtime.args[1]
	local arg2 = runtime.args[2]
	if arg1 == nil or arg1 == "" then
		return normalizePath(runtime.cwd()), nil, nil
	end
	if runtime.isDir(arg1) then
		return normalizePath(arg1), if typeof(arg2) == "string" and arg2 ~= "" then arg2 else nil, nil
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
	return normalizePath(worktree), if typeof(arg2) == "string" and arg2 ~= "" then arg2 else nil, snapshot
end

local repoRoot, settingsArg, snapshot = resolveTarget()

if settingsArg == nil then
	runtime.print("no settings given: no pack configured; nothing project-specific checked")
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

if settings.pack == nil or settings.pack == "" then
	runtime.print("no pack configured in settings: nothing checked")
	runtime.exit(0)
end
if typeof(settings.pack) ~= "string" then
	die("settings.pack: expected a relative pack directory path string")
end

local packRel = string.gsub(settings.pack :: string, "\\", "/")
local packDir = if isAbsolute(packRel) then packRel else `{repoRoot}/{packRel}`
local loaded, packIssues = schema.load.pack(packDir, { person = false })
if not loaded then
	local first = packIssues[1] or `pack at {packRel} could not be loaded`
	runtime.print(`pack {packRel} failed to load: {first}`)
	for _, issue in packIssues do
		runtime.print(issue)
	end
	return runtime.exit(1)
end

local loadedPack = loaded :: schema.LoadedPack
local targetId = loadedPack.pack.id
if settings.target ~= nil then
	if typeof(settings.target) ~= "string" or settings.target == "" then
		die("settings.target: expected a non-empty target id string")
	end
	targetId = settings.target :: string
end

local tracked, trackedErr = scope.tracked(repoRoot)
if not tracked then
	die(`failed to list tracked files in {repoRoot}: {trackedErr or "unknown error"}`)
end

local fileSet: { [string]: boolean } = {}
for _, path in tracked :: { string } do
	fileSet[path] = true
end

-- In a gate snapshot before commit, fold in newly added untracked files and
-- omit deleted files so ownership coverage judges the pending tree.
if snapshot and typeof(snapshot.changed) == "table" then
	for _, entry in snapshot.changed do
		if typeof(entry) == "table" then
			local row = entry :: { [string]: unknown }
			if typeof(row.path) == "string" and row.path ~= "" then
				local code = if typeof(row.code) == "string" then row.code :: string else ""
				local path = row.path :: string
				if code == "??" then
					fileSet[path] = true
				elseif string.find(code, "D", 1, true) and not runtime.isFile(`{repoRoot}/{path}`) then
					fileSet[path] = nil
				end
			end
		end
	end
end

local files: { string } = {}
for path in fileSet do
	table.insert(files, path)
end
table.sort(files)

local result = scope.ownership(loadedPack.roles, targetId, files)
local findings: { string } = {}
for _, path in result.unmapped do
	table.insert(findings, `{targetId}: unmapped: {path}: no role owns it`)
end
for _, shared in result.shared do
	table.insert(findings, `{targetId}: owned by more than one role: {shared.path}: {table.concat(shared.roles, ", ")}`)
end

if #findings > 0 then
	runtime.print(
		`{targetId}: {#result.unmapped} unmapped, {#result.shared} owned by more than one role ({result.tracked} tracked): {findings[1]}`
	)
	for _, finding in findings do
		runtime.print(finding)
	end
	runtime.exit(1)
end

runtime.print(
	`{targetId}: {result.tracked} tracked, {result.mapped} mapped, 0 unmapped, 0 owned by more than one role`
)
runtime.exit(0)
