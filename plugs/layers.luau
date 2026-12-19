--!strict
-- The layers check plug: verifies that Luau imports follow the repository's
-- layering rules. Settings list rules, each a set of files and what they may
-- not require or reach.
--
--   lune run plugs/layers.luau [<snapshot.json> | <repo-dir>] [<settings.json>]
--
-- With no arguments, checks the current directory with default settings (no
-- project-specific rules). A relative settings path resolves against the
-- checked repository.
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local glob = require("@scope/glob")
local imports = require("@imports")
local runtime = require("@runtime")

type Rule = {
	id: string,
	files: { glob.Glob },
	exclude: { glob.Glob },
	forbidAliases: { [string]: boolean },
	forbidReach: { glob.Glob },
	exceptReach: { glob.Glob },
	allowReach: { glob.Glob }?,
	reason: string?,
}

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

local function compileGlobs(list: unknown, label: string): { glob.Glob }
	if list == nil then
		return {}
	end
	if typeof(list) ~= "table" then
		die(`{label}: expected an array of glob strings`)
	end
	local out: { glob.Glob } = {}
	for index, item in list :: { unknown } do
		if typeof(item) ~= "string" or item == "" then
			die(`{label}[{index}]: expected a non-empty glob string`)
		end
		table.insert(out, glob.compile(item :: string))
	end
	return out
end

local function matchesAny(patterns: { glob.Glob }, path: string): boolean
	for _, pattern in patterns do
		if glob.matches(pattern, path) then
			return true
		end
	end
	return false
end

local function parseRules(rawRules: unknown): { Rule }
	if rawRules == nil then
		return {}
	end
	if typeof(rawRules) ~= "table" then
		die("settings.rules: expected an array of rule objects")
	end
	local rules: { Rule } = {}
	for index, entry in rawRules :: { unknown } do
		if typeof(entry) ~= "table" then
			die(`settings.rules[{index}]: expected an object`)
		end
		local tbl = entry :: { [string]: unknown }
		local id = if typeof(tbl.id) == "string" and tbl.id ~= "" then tbl.id else `rule-{index}`
		local files = compileGlobs(tbl.files, `settings.rules[{index}].files`)
		if #files == 0 then
			die(`settings.rules[{index}].files: expected at least one glob`)
		end
		local exclude = compileGlobs(tbl.exclude, `settings.rules[{index}].exclude`)
		local forbidAliases: { [string]: boolean } = {}
		if tbl.forbidAliases ~= nil then
			if typeof(tbl.forbidAliases) ~= "table" then
				die(`settings.rules[{index}].forbidAliases: expected an array of alias names`)
			end
			for aIdx, alias in tbl.forbidAliases :: { unknown } do
				if typeof(alias) ~= "string" or alias == "" then
					die(`settings.rules[{index}].forbidAliases[{aIdx}]: expected a non-empty string`)
				end
				forbidAliases[alias :: string] = true
			end
		end
		local forbidReach = compileGlobs(tbl.forbidReach, `settings.rules[{index}].forbidReach`)
		local exceptReach = compileGlobs(tbl.exceptReach, `settings.rules[{index}].exceptReach`)
		local allowReach: { glob.Glob }? = nil
		if tbl.allowReach ~= nil then
			allowReach = compileGlobs(tbl.allowReach, `settings.rules[{index}].allowReach`)
		end
		local reason: string? = nil
		if tbl.reason ~= nil then
			if typeof(tbl.reason) ~= "string" then
				die(`settings.rules[{index}].reason: expected a string`)
			end
			reason = tbl.reason :: string
		end
		table.insert(rules, {
			id = id,
			files = files,
			exclude = exclude,
			forbidAliases = forbidAliases,
			forbidReach = forbidReach,
			exceptReach = exceptReach,
			allowReach = allowReach,
			reason = reason,
		})
	end
	return rules
end

local repoRoot, settingsArg = resolveTarget()

if settingsArg == nil then
	runtime.print("no settings given: 0 layer rule(s) checked; nothing project-specific checked")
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

local skip: { [string]: boolean } = { [".git"] = true }
if settings.skip ~= nil then
	if typeof(settings.skip) ~= "table" then
		die("settings.skip: expected an array of directory names")
	end
	skip = {}
	for index, name in settings.skip :: { unknown } do
		if typeof(name) ~= "string" or name == "" then
			die(`settings.skip[{index}]: expected a non-empty string`)
		end
		skip[name :: string] = true
	end
end

local extensions: { string } = { ".luau", ".lua" }
if settings.extensions ~= nil then
	if typeof(settings.extensions) ~= "table" then
		die("settings.extensions: expected an array of file extensions")
	end
	extensions = {}
	for index, ext in settings.extensions :: { unknown } do
		if typeof(ext) ~= "string" or ext == "" then
			die(`settings.extensions[{index}]: expected a non-empty string`)
		end
		table.insert(extensions, ext :: string)
	end
end

local rules = parseRules(settings.rules)
if #rules == 0 then
	runtime.print("0 layer rule(s) configured: nothing to check")
	runtime.exit(0)
end

local function hasExtension(name: string): boolean
	for _, ext in extensions do
		if #name >= #ext and string.sub(name, -#ext) == ext then
			return true
		end
	end
	return false
end

local files: { string } = {}
local function walk(dir: string)
	local full = if dir == "" then repoRoot else `{repoRoot}/{dir}`
	for _, name in runtime.listDir(full) do
		local path = if dir == "" then name else `{dir}/{name}`
		if runtime.isDir(`{repoRoot}/{path}`) then
			if not skip[name] then
				walk(path)
			end
		elseif hasExtension(name) then
			table.insert(files, path)
		end
	end
end
walk("")
table.sort(files)

local aliases: { [string]: string } = {}
if runtime.isFile(`{repoRoot}/.luaurc`) then
	local aliasOk, loadedAliases = pcall(imports.aliases, repoRoot)
	if not aliasOk then
		die(`failed to read .luaurc: {tostring(loadedAliases)}`)
	end
	aliases = loadedAliases :: { [string]: string }
end

local graphs: { [string]: imports.Graph } = {}
local function graphFor(path: string): imports.Graph
	local cached = graphs[path]
	if not cached then
		cached = imports.graph(repoRoot, path, aliases)
		graphs[path] = cached
	end
	return cached
end

local sources: { [string]: string } = {}
local function sourceFor(path: string): string
	local cached = sources[path]
	if cached == nil then
		cached = runtime.readFile(`{repoRoot}/{path}`)
		sources[path] = cached
	end
	return cached
end

local findings: { string } = {}
local function addFinding(text: string)
	table.insert(findings, text)
end

for _, rule in rules do
	local suffix = if rule.reason and rule.reason ~= "" then `; {rule.reason}` else ""
	local checksAliases = next(rule.forbidAliases) ~= nil
	local checksGraph = #rule.forbidReach > 0 or rule.allowReach ~= nil

	for _, path in files do
		if not matchesAny(rule.files, path) or matchesAny(rule.exclude, path) then
			continue
		end

		if checksAliases then
			for _, spec in imports.specs(sourceFor(path)) do
				local alias = string.match(spec, "^@([%w_]+)")
				if alias and rule.forbidAliases[alias] then
					addFinding(`{path}: requires {spec}{suffix}`)
				end
			end
		end

		if checksGraph then
			local graph = graphFor(path)
			local reachedList: { string } = {}
			for reached in graph.reached do
				table.insert(reachedList, reached)
			end
			table.sort(reachedList)

			if #rule.forbidReach > 0 then
				for _, reached in reachedList do
					if matchesAny(rule.forbidReach, reached) and not matchesAny(rule.exceptReach, reached) then
						addFinding(
							`{path}: reaches {reached} through {table.concat(imports.chain(graph, reached), " -> ")}{suffix}`
						)
					end
				end
			end

			if rule.allowReach ~= nil then
				local allowed = rule.allowReach :: { glob.Glob }
				for _, reached in reachedList do
					if not matchesAny(allowed, reached) then
						addFinding(
							`{path}: reaches {reached} through {table.concat(imports.chain(graph, reached), " -> ")}{suffix}`
						)
					end
				end
			end
		end
	end
end

if #findings > 0 then
	runtime.print(`{#findings} layer violation(s) across {#files} file(s): {findings[1]}`)
	for _, finding in findings do
		runtime.print(finding)
	end
	runtime.exit(1)
end

runtime.print(`checked {#files} file(s) against {#rules} layer rule(s): no violations`)
runtime.exit(0)
