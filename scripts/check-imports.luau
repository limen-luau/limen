--!strict
-- Entry point for this repository's layering check: runs plugs/layers.luau
-- with packs/limen/settings/layers.json.
--
--   lune run scripts/check-imports [root]
--
-- `root` is the repository to check, this one by default.

local runtime = require("@runtime")

local SETTINGS_REL = "packs/limen/settings/layers.json"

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

local repo = scriptRoot()
local root = normalizePath(runtime.args[1] or ".")
local settings = if runtime.isFile(`{root}/{SETTINGS_REL}`) then SETTINGS_REL else `{repo}/{SETTINGS_REL}`

local result = runtime.run(runtime.executable, { "run", `{repo}/plugs/layers.luau`, root, settings })
local stdout = string.gsub(result.stdout, "\r?\n$", "")
if stdout ~= "" then
	runtime.print(stdout)
end
local stderr = string.gsub(result.stderr, "\r?\n$", "")
if stderr ~= "" then
	runtime.eprint(stderr)
end
runtime.exit(result.code)
