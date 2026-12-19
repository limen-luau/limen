--!strict
-- Neutrality helpers for this repository's scripts and tests, backed by
-- @conventions/neutrality and packs/jig/settings/neutrality.json.

local core = require("@conventions/neutrality")
local runtime = require("@runtime")

export type File = core.File
export type Hit = core.Hit
export type Counts = core.Counts

local SETTINGS_REL = "packs/jig/settings/neutrality.json"

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "/+$", "") :: string
	return if out == "" then "." else out
end

local function repoRoot(): string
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

type LoadedSettings = {
	names: { string },
	scope: { string },
	strip: { string },
	marks: { string },
	config: core.Config,
}

local cachedSettings: LoadedSettings? = nil

local function loadSettings(): LoadedSettings
	if cachedSettings then
		return cachedSettings
	end
	local settingsFile = `{repoRoot()}/{SETTINGS_REL}`
	local decoded = runtime.jsonDecode(runtime.readFile(settingsFile)) :: { [string]: any }
	local names = table.freeze(decoded.names :: { string })
	local scope = table.freeze(decoded.scope :: { string })
	local strip = table.freeze((decoded.strip or {}) :: { string })
	local marks = table.freeze((decoded.exampleMarks or core.DEFAULT_EXAMPLE_MARKS) :: { string })
	local loaded: LoadedSettings = {
		names = names,
		scope = scope,
		strip = strip,
		marks = marks,
		config = {
			names = names,
			strip = strip,
			exampleMarks = marks,
			commentPrefixes = decoded.commentPrefixes,
		},
	}
	cachedSettings = loaded
	return loaded
end

local neutrality = {}

neutrality.BASELINE = SETTINGS_REL

function neutrality.scan(files: { File }): { Hit }
	return core.scan(files, loadSettings().config)
end

neutrality.count = core.count
neutrality.compare = core.compare
neutrality.prune = core.prune
neutrality.encode = core.encodeBaseline

-- Every file in this repository's scope under `root`, by its path relative to it.
function neutrality.files(root: string): { File }
	local out: { File } = {}
	local function walk(dir: string)
		for _, name in runtime.listDir(`{root}/{dir}`) do
			local path = `{dir}/{name}`
			if runtime.isDir(`{root}/{path}`) then
				walk(path)
			else
				table.insert(out, { path = path, text = runtime.readFile(`{root}/{path}`) })
			end
		end
	end
	for _, dir in loadSettings().scope do
		if runtime.isDir(`{root}/{dir}`) then
			walk(dir)
		end
	end
	table.sort(out, function(a: File, b: File): boolean
		return a.path < b.path
	end)
	return out
end

-- A baseline's text read (from a settings object or bare baseline object), or
-- an empty one; nil and why when it is not valid.
function neutrality.decode(text: string?): (Counts?, string?)
	if text == nil then
		return {}, nil
	end
	local ok, decoded = pcall(runtime.jsonDecode, text)
	if not ok or typeof(decoded) ~= "table" then
		return nil, "the baseline is not a JSON object"
	end
	local tbl = decoded :: { [string]: unknown }
	if tbl.baseline ~= nil and typeof(tbl.baseline) == "table" then
		return core.validateBaseline(tbl.baseline)
	end
	return core.validateBaseline(tbl)
end

-- Encodes the full settings JSON with a replacement baseline, keeping keys deterministic.
function neutrality.encodeSettings(settings: { [string]: any }, baseline: Counts): string
	local function stringList(values: { string }?, indent: string): string
		local items = {}
		for _, value in values or {} do
			table.insert(items, string.format("%q", value))
		end
		if #items == 0 then
			return "[]"
		end
		if #items <= 6 then
			return `[{table.concat(items, ", ")}]`
		end
		local lines = {}
		for _, item in items do
			table.insert(lines, `{indent}\t{item}`)
		end
		return `[\n{table.concat(lines, ",\n")}\n{indent}]`
	end
	local baselineBlock = string.gsub(core.encodeBaseline(baseline), "\n$", "")
	baselineBlock = string.gsub(baselineBlock, "\n", "\n\t") :: string
	local parts = {
		`\t"names": {stringList(settings.names, "\t")}`,
		`\t"scope": {stringList(settings.scope, "\t")}`,
		`\t"strip": {stringList(settings.strip, "\t")}`,
		`\t"exampleMarks": {stringList(settings.exampleMarks, "\t")}`,
		`\t"commentPrefixes": {stringList(settings.commentPrefixes, "\t")}`,
	}
	if typeof(settings.against) == "string" and settings.against ~= "" then
		table.insert(parts, `\t"against": {string.format("%q", settings.against)}`)
	end
	table.insert(parts, `\t"baseline": {baselineBlock}`)
	return `\{\n{table.concat(parts, ",\n")}\n\}\n`
end

return table.freeze(neutrality)
