--!strict
-- Entry point for this repository's neutrality check: runs plugs/neutrality.luau
-- with packs/limen/settings/neutrality.json, optionally pruning the baseline first.
--
--   lune run scripts/check-neutrality [root] [--against <ref>] [--prune]
--
-- `root` is the repository, this one by default. `--against` names the ref
-- whose baseline this one may only shrink from, `main` by default; a ref
-- without one is skipped. `--prune` lowers the baseline to what is there.

local neutrality = require("./neutrality")
local runtime = require("@runtime")

local SETTINGS_REL = neutrality.BASELINE

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "/+$", "") :: string
	return if out == "" then "." else out
end

local function scriptRoot(): string
	local source = string.gsub(debug.info(1, "s"), "\\", "/")
	source = string.match(source, '^%[string "(.*)"%]$') or string.gsub(source, "^@", "")
	local matched = string.match(source, "^(.*)/scripts/[^/]+$")
	local here = if matched and matched ~= "" then matched else "."
	if not string.match(here, "^%a:") and not string.match(here, "^/") then
		here = `{normalizePath(runtime.cwd())}/{here}`
	end
	here = string.gsub(here, "/%./", "/") :: string
	here = string.gsub(here, "/%.$", "") :: string
	return normalizePath(here)
end

local root, against, prune = ".", "main", false
local index = 1
while index <= #runtime.args do
	local arg = runtime.args[index]
	if arg == "--against" then
		against = runtime.args[index + 1]
		index += 2
	elseif arg == "--prune" then
		prune = true
		index += 1
	else
		root = arg
		index += 1
	end
end

local repo = scriptRoot()
local normalizedRoot = normalizePath(root)
local hasLocalSettings = runtime.isFile(`{normalizedRoot}/{SETTINGS_REL}`)
local settingsArg = if hasLocalSettings then SETTINGS_REL else `{repo}/{SETTINGS_REL}`
local settingsFull = if hasLocalSettings then `{normalizedRoot}/{SETTINGS_REL}` else settingsArg

if prune then
	if not runtime.isFile(settingsFull) then
		runtime.eprint(`{settingsFull}: settings file does not exist`)
		runtime.exit(2)
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(settingsFull))
	if not ok or typeof(decoded) ~= "table" then
		runtime.eprint(`{settingsFull}: settings file is not valid JSON`)
		runtime.exit(2)
	end
	local tbl = decoded :: { [string]: any }
	local baseline, problem = neutrality.decode(runtime.readFile(settingsFull))
	if not baseline then
		runtime.eprint(`{settingsFull}: {problem}`)
		runtime.exit(2)
	end
	local counts = neutrality.count(neutrality.scan(neutrality.files(normalizedRoot)))
	local pruned = neutrality.prune(counts, baseline :: neutrality.Counts)
	runtime.writeFile(settingsFull, neutrality.encodeSettings(tbl, pruned))
	runtime.print(`pruned {settingsFull}`)
end

local argv = { "run", `{repo}/plugs/neutrality.luau`, normalizedRoot, settingsArg }
if against and against ~= "" then
	table.insert(argv, "--against")
	table.insert(argv, against)
end
local result = runtime.run(runtime.executable, argv)
local stdout = string.gsub(result.stdout, "\r?\n$", "")
if stdout ~= "" then
	runtime.print(stdout)
end
local stderr = string.gsub(result.stderr, "\r?\n$", "")
if stderr ~= "" then
	runtime.eprint(stderr)
end
runtime.exit(result.code)
