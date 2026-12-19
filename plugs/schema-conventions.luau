--!strict
-- The schema-conventions check plug: verifies that every published schema
-- under the configured directory follows the published-schema conventions and
-- validates against the glossary.
--
--   lune run plugs/schema-conventions.luau [<snapshot.json> | <repo-dir>] [<settings.json>]
--
-- With no arguments, checks the current directory with default settings (no
-- project-specific schema directory configured). A relative settings path
-- resolves against the checked repository.
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local runtime = require("@runtime")
local schema = require("@schema")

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

local function resolveTarget(): (string, string?)
	local arg1 = runtime.args[1]
	local arg2 = runtime.args[2]
	if arg1 == nil or arg1 == "" then
		return normalizePath(runtime.cwd()), nil
	end
	if runtime.isDir(arg1) then
		return normalizePath(arg1), if typeof(arg2) == "string" and arg2 ~= "" then arg2 else nil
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
	return normalizePath(worktree), if typeof(arg2) == "string" and arg2 ~= "" then arg2 else nil
end

local repoRoot, settingsArg = resolveTarget()

if settingsArg == nil then
	runtime.print("no settings given: no schema directory configured; nothing project-specific checked")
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

if settings.dir == nil or settings.dir == "" then
	runtime.print("no schema directory configured in settings: nothing checked")
	runtime.exit(0)
end
if typeof(settings.dir) ~= "string" then
	die("settings.dir: expected a relative directory path string")
end

local dirRel = string.gsub(settings.dir :: string, "\\", "/")
local schemasDir = if isAbsolute(dirRel) then dirRel else `{repoRoot}/{dirRel}`
if not runtime.isDir(schemasDir) then
	runtime.print(`schema directory does not exist: {dirRel}`)
	runtime.print(`schema directory does not exist: {dirRel}`)
	runtime.exit(1)
end

local loaded, issues = schema.load.schemas(schemasDir)
if not loaded or #issues > 0 then
	local first = issues[1] or "published schema validation failed"
	runtime.print(`{#issues} schema convention violation(s) in {dirRel}: {first}`)
	for _, issue in issues do
		runtime.print(issue)
	end
	return runtime.exit(1)
end

local count = 0
for _ in loaded :: { [string]: { [string]: any } } do
	count += 1
end
runtime.print(`{count} published schema(s) in {dirRel} follow the conventions and validate against the glossary`)
runtime.exit(0)
