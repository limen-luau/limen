--!strict
-- Neutrality helpers for this repository's scripts and tests, backed by
-- @conventions/neutrality and packs/limen/settings/neutrality.json.

local core = require("@conventions/neutrality")
local runtime = require("@runtime")

export type File = core.File
export type Hit = core.Hit
export type Counts = core.Counts

local SETTINGS_REL = "packs/limen/settings/neutrality.json"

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
	groups: { core.Group },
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
	local strip = table.freeze((decoded.strip or {}) :: { string })
	local marks = table.freeze((decoded.exampleMarks or core.DEFAULT_EXAMPLE_MARKS) :: { string })
	local config: core.Config = {
		names = decoded.names,
		groups = decoded.groups,
		scope = decoded.scope,
		exclude = decoded.exclude,
		allowed = decoded.allowed,
		allowedFor = decoded.allowedFor,
		strip = strip,
		exampleMarks = marks,
		commentPrefixes = decoded.commentPrefixes,
	}
	local loaded: LoadedSettings = {
		groups = core.groups(config),
		strip = strip,
		marks = marks,
		config = config,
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
	local groups = loadSettings().groups
	local normalizedRoot = normalizePath(root)
	local candidates: { string } = {}
	local listed = runtime.run("git", { "-C", normalizedRoot, "ls-files", "-z", "--cached", "--others", "--exclude-standard" })
	if listed.ok then
		for path in string.gmatch(listed.stdout, "[^%z]+") do
			if string.sub(path, 1, 5) ~= ".git/" and string.find(path, ".limen/local/", 1, true) ~= 1 then
				table.insert(candidates, path)
			end
		end
	else
		local function walk(dir: string)
			local full = if dir == "" then normalizedRoot else `{normalizedRoot}/{dir}`
			for _, name in runtime.listDir(full) do
				local path = if dir == "" then name else `{dir}/{name}`
				if name == ".git" or path == ".limen/local" then
					continue
				end
				if runtime.isDir(`{normalizedRoot}/{path}`) then
					walk(path)
				else
					table.insert(candidates, path)
				end
			end
		end
		walk("")
	end
	table.sort(candidates)
	local out: { File } = {}
	for _, path in candidates do
		if path == SETTINGS_REL or not runtime.isFile(`{normalizedRoot}/{path}`) then
			continue
		end
		local needed = false
		for _, group in groups do
			if core.inScope(group, path) then
				needed = true
				break
			end
		end
		if needed then
			table.insert(out, { path = path, text = runtime.readFile(`{normalizedRoot}/{path}`) })
		end
	end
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
	local function encodeGroup(group: { [string]: any }, indent: string): string
		local inner = indent .. "\t"
		local fields = {}
		if typeof(group.id) == "string" and group.id ~= "" then
			table.insert(fields, `{inner}"id": {string.format("%q", group.id)}`)
		end
		table.insert(fields, `{inner}"names": {stringList(group.names, inner)}`)
		if group.scope ~= nil then
			table.insert(fields, `{inner}"scope": {stringList(group.scope, inner)}`)
		end
		if group.exclude ~= nil then
			table.insert(fields, `{inner}"exclude": {stringList(group.exclude, inner)}`)
		end
		if group.allowed ~= nil then
			table.insert(fields, `{inner}"allowed": {stringList(group.allowed, inner)}`)
		end
		if typeof(group.allowedFor) == "table" then
			local keys = {}
			for key in group.allowedFor do
				table.insert(keys, key)
			end
			table.sort(keys)
			local mapLines = {}
			for _, key in keys do
				table.insert(mapLines, `{inner}\t{string.format("%q", key)}: {stringList(group.allowedFor[key], inner .. "\t")}`)
			end
			if #mapLines == 0 then
				table.insert(fields, `{inner}"allowedFor": \{\}`)
			else
				table.insert(fields, `{inner}"allowedFor": \{\n{table.concat(mapLines, ",\n")}\n{inner}\}`)
			end
		end
		if group.exampleMarks ~= nil then
			table.insert(fields, `{inner}"exampleMarks": {stringList(group.exampleMarks, inner)}`)
		end
		return `\{\n{table.concat(fields, ",\n")}\n{indent}\}`
	end
	local baselineBlock = string.gsub(core.encodeBaseline(baseline), "\n$", "")
	baselineBlock = string.gsub(baselineBlock, "\n", "\n\t") :: string
	local parts = {}
	if typeof(settings.groups) == "table" then
		table.insert(parts, `\t"strip": {stringList(settings.strip, "\t")}`)
		table.insert(parts, `\t"exampleMarks": {stringList(settings.exampleMarks, "\t")}`)
		table.insert(parts, `\t"commentPrefixes": {stringList(settings.commentPrefixes, "\t")}`)
		if typeof(settings.against) == "string" and settings.against ~= "" then
			table.insert(parts, `\t"against": {string.format("%q", settings.against)}`)
		end
		local encodedGroups = {}
		for _, group in settings.groups do
			table.insert(encodedGroups, `\t\t{encodeGroup(group, "\t\t")}`)
		end
		table.insert(parts, `\t"groups": [\n{table.concat(encodedGroups, ",\n")}\n\t]`)
	else
		table.insert(parts, `\t"names": {stringList(settings.names, "\t")}`)
		table.insert(parts, `\t"scope": {stringList(settings.scope, "\t")}`)
		table.insert(parts, `\t"strip": {stringList(settings.strip, "\t")}`)
		table.insert(parts, `\t"exampleMarks": {stringList(settings.exampleMarks, "\t")}`)
		table.insert(parts, `\t"commentPrefixes": {stringList(settings.commentPrefixes, "\t")}`)
		if typeof(settings.against) == "string" and settings.against ~= "" then
			table.insert(parts, `\t"against": {string.format("%q", settings.against)}`)
		end
	end
	table.insert(parts, `\t"baseline": {baselineBlock}`)
	return `\{\n{table.concat(parts, ",\n")}\n\}\n`
end

return table.freeze(neutrality)
