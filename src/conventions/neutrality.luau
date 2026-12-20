--!strict
-- Pure neutrality scanner and baseline comparison. Finds configured words in
-- files (skipping comment lines marked as examples, after stripping configured
-- self names), supporting named groups with per-group scope, exclusions and
-- path allowances (with `{name}` expansion), counts hits per file and word,
-- compares against a baseline that may only shrink, and prunes stale entries.

local glob = require("@scope/glob")

export type File = { path: string, text: string }
export type Hit = { path: string, line: number, name: string, text: string }
export type Counts = { [string]: { [string]: number } }

export type Group = {
	id: string?,
	names: { string },
	scope: { string }?,
	exclude: { string }?,
	allowed: { string }?,
	allowedFor: { [string]: { string } }?,
	strip: { string }?,
	exampleMarks: { string }?,
	commentPrefixes: { string }?,
}

export type Config = {
	names: { string }?,
	groups: { Group }?,
	scope: { string }?,
	exclude: { string }?,
	allowed: { string }?,
	allowedFor: { [string]: { string } }?,
	strip: { string }?,
	exampleMarks: { string }?,
	commentPrefixes: { string }?,
}

local neutrality = {}

neutrality.DEFAULT_EXAMPLE_MARKS = table.freeze({ "for example", "such as", "e.g." })
neutrality.DEFAULT_COMMENT_PREFIXES = table.freeze({ "--" })

local function escape(text: string): string
	return (string.gsub(text, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
end

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "^%./", "") :: string
	return out
end

-- Whether `path` matches a directory/file prefix or glob pattern.
function neutrality.matchesPath(pattern: string, path: string): boolean
	local pat = normalizePath(pattern)
	local target = normalizePath(path)
	if pat == "" then
		return false
	end
	if string.find(pat, "[%*%?]") then
		return glob.match(pat, target)
	end
	if string.sub(pat, -1) == "/" then
		return string.sub(target, 1, #pat) == pat
	end
	return target == pat or string.sub(target, 1, #pat + 1) == pat .. "/"
end

-- Whether `path` matches any pattern in `patterns`.
function neutrality.matchesAny(patterns: { string }?, path: string): boolean
	if not patterns then
		return false
	end
	for _, pattern in patterns do
		if neutrality.matchesPath(pattern, path) then
			return true
		end
	end
	return false
end

local function expandName(pattern: string, name: string): string
	return (string.gsub(pattern, "{name}", function()
		return name
	end))
end

local function isAllowedFor(group: Group, name: string, path: string): boolean
	if group.allowed then
		for _, pattern in group.allowed do
			if neutrality.matchesPath(expandName(pattern, name), path) then
				return true
			end
		end
	end
	if group.allowedFor then
		local specific = group.allowedFor[name]
		if specific then
			for _, pattern in specific do
				if neutrality.matchesPath(expandName(pattern, name), path) then
					return true
				end
			end
		end
	end
	return false
end

-- Resolves `config` into its normalized list of groups; a plain `names` config
-- becomes a single group.
function neutrality.groups(config: Config): { Group }
	if config.groups and #config.groups > 0 then
		return config.groups
	end
	return {
		{
			names = config.names or {},
			scope = config.scope,
			exclude = config.exclude,
			allowed = config.allowed,
			allowedFor = config.allowedFor,
			strip = config.strip,
			exampleMarks = config.exampleMarks,
			commentPrefixes = config.commentPrefixes,
		},
	}
end

-- Whether `path` falls inside `group`'s scope and outside its exclusions.
function neutrality.inScope(group: Group, path: string): boolean
	if group.scope and #group.scope > 0 and not neutrality.matchesAny(group.scope, path) then
		return false
	end
	if group.exclude and #group.exclude > 0 and neutrality.matchesAny(group.exclude, path) then
		return false
	end
	return true
end

local function sorted(map: { [string]: any }): { string }
	local keys = {}
	for key in map do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
end

-- Lowercase line with each configured self name stripped as a whole word.
local function plain(line: string, stripPatterns: { string }): string
	local text = string.lower(line)
	for _, pattern in stripPatterns do
		text = string.gsub(text, pattern, " ") :: string
	end
	return text
end

local function isExample(line: string, prefixes: { string }, marks: { string }): boolean
	if #marks == 0 or #prefixes == 0 then
		return false
	end
	local trimmed = string.match(line, "^%s*(.*)$") or ""
	local isComment = false
	for _, prefix in prefixes do
		if prefix ~= "" and string.sub(trimmed, 1, #prefix) == prefix then
			isComment = true
			break
		end
	end
	if not isComment then
		return false
	end
	local lower = string.lower(trimmed)
	for _, mark in marks do
		if mark ~= "" and string.find(lower, mark, 1, true) then
			return true
		end
	end
	return false
end

type CompiledGroup = {
	group: Group,
	prefixes: { string },
	marks: { string },
	stripPatterns: { string },
	nameEntries: { { name: string, pattern: string } },
}

local function compileGroup(group: Group, config: Config): CompiledGroup
	local prefixes = group.commentPrefixes or config.commentPrefixes or neutrality.DEFAULT_COMMENT_PREFIXES
	local rawMarks = if group.exampleMarks ~= nil
		then group.exampleMarks
		elseif config.exampleMarks ~= nil then config.exampleMarks
		else neutrality.DEFAULT_EXAMPLE_MARKS
	local marks: { string } = {}
	for _, mark in rawMarks do
		table.insert(marks, string.lower(mark))
	end
	local stripPatterns: { string } = {}
	for _, word in group.strip or config.strip or {} do
		if word ~= "" then
			table.insert(stripPatterns, `%f[%w]{escape(string.lower(word))}%f[^%w]`)
		end
	end
	local nameEntries: { { name: string, pattern: string } } = {}
	for _, name in group.names do
		if name ~= "" then
			local lower = string.lower(name)
			table.insert(nameEntries, { name = lower, pattern = `%f[%w_]{escape(lower)}%f[^%w_]` })
		end
	end
	local normalizedAllowedFor: { [string]: { string } }? = nil
	if group.allowedFor then
		local map: { [string]: { string } } = {}
		for key, paths in group.allowedFor do
			map[string.lower(key)] = paths
		end
		normalizedAllowedFor = map
	end
	local normalizedGroup: Group = {
		id = group.id,
		names = group.names,
		scope = group.scope,
		exclude = group.exclude,
		allowed = group.allowed,
		allowedFor = normalizedAllowedFor,
	}
	return {
		group = normalizedGroup,
		prefixes = prefixes,
		marks = marks,
		stripPatterns = stripPatterns,
		nameEntries = nameEntries,
	}
end

-- Every configured name the files hold, by file and line, respecting each
-- group's scope, exclusions, path allowances and example-comment rules.
function neutrality.scan(files: { File }, config: Config): { Hit }
	local hits: { Hit } = {}
	local compiled: { CompiledGroup } = {}
	for _, group in neutrality.groups(config) do
		local entry = compileGroup(group, config)
		if #entry.nameEntries > 0 then
			table.insert(compiled, entry)
		end
	end
	if #compiled == 0 then
		return hits
	end

	for _, file in files do
		local path = normalizePath(file.path)
		local active: { { compiled: CompiledGroup, entries: { { name: string, pattern: string } } } } = {}
		for _, item in compiled do
			if neutrality.inScope(item.group, path) then
				local remaining: { { name: string, pattern: string } } = {}
				for _, entry in item.nameEntries do
					if not isAllowedFor(item.group, entry.name, path) then
						table.insert(remaining, entry)
					end
				end
				if #remaining > 0 then
					table.insert(active, { compiled = item, entries = remaining })
				end
			end
		end
		if #active == 0 then
			continue
		end

		local number = 0
		local normalized = string.gsub(file.text, "\r\n", "\n")
		for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
			number += 1
			for _, item in active do
				if not isExample(line, item.compiled.prefixes, item.compiled.marks) then
					local text = plain(line, item.compiled.stripPatterns)
					for _, entry in item.entries do
						for _ in string.gmatch(" " .. text .. " ", entry.pattern) do
							table.insert(hits, { path = path, line = number, name = entry.name, text = line })
						end
					end
				end
			end
		end
	end
	return hits
end

function neutrality.count(hits: { Hit }): Counts
	local counts: Counts = {}
	for _, hit in hits do
		counts[hit.path] = counts[hit.path] or {}
		counts[hit.path][hit.name] = (counts[hit.path][hit.name] or 0) + 1
	end
	return counts
end

-- Everything wrong with `counts` against `baseline`, and with `baseline`
-- against `reference`, the baseline it may only shrink from, when given.
function neutrality.compare(counts: Counts, baseline: Counts, reference: Counts?): { string }
	local problems = {}
	for _, path in sorted(counts) do
		for _, name in sorted(counts[path]) do
			local found, allowed = counts[path][name], (baseline[path] or {})[name] or 0
			if found > allowed then
				table.insert(problems, `{path} names "{name}" {found} time(s), and the baseline allows {allowed}`)
			end
		end
	end
	for _, path in sorted(baseline) do
		for _, name in sorted(baseline[path]) do
			local allowed, found = baseline[path][name], (counts[path] or {})[name] or 0
			if found < allowed then
				table.insert(
					problems,
					`the baseline allows "{name}" {allowed} time(s) in {path}, which names it {found}: prune the baseline`
				)
			end
		end
	end
	if reference then
		for _, path in sorted(baseline) do
			for _, name in sorted(baseline[path]) do
				local allowed, before = baseline[path][name], (reference[path] or {})[name] or 0
				if allowed > before then
					table.insert(
						problems,
						`the baseline allows "{name}" {allowed} time(s) in {path}, and the one it is compared with {before}: it may only shrink`
					)
				end
			end
		end
	end
	return problems
end

-- `baseline` lowered to `counts` wherever a file names a name less often,
-- and never raised.
function neutrality.prune(counts: Counts, baseline: Counts): Counts
	local out: Counts = {}
	for path, names in baseline do
		for name, allowed in names do
			local found = math.min(allowed, (counts[path] or {})[name] or 0)
			if found > 0 then
				out[path] = out[path] or {}
				out[path][name] = found
			end
		end
	end
	return out
end

-- Validates a decoded baseline object (`{ "<file>": { "<name>": <count> } }`).
function neutrality.validateBaseline(value: unknown): (Counts?, string?)
	if value == nil then
		return {}, nil
	end
	if typeof(value) ~= "table" then
		return nil, "the baseline is not a JSON object"
	end
	local out: Counts = {}
	for path, entries in value :: { [unknown]: unknown } do
		if typeof(path) ~= "string" or typeof(entries) ~= "table" then
			return nil, `baseline entry {tostring(path)} is not a map of names to counts`
		end
		local perFile: { [string]: number } = {}
		for name, count in entries :: { [unknown]: unknown } do
			if typeof(name) ~= "string" or typeof(count) ~= "number" or count < 0 or math.floor(count) ~= count then
				return nil, `baseline entry {path}.{tostring(name)} must be a non-negative integer`
			end
			perFile[name] = count
		end
		out[path] = perFile
	end
	return out, nil
end

-- The baseline as JSON, its files and names sorted, one file to a line.
function neutrality.encodeBaseline(baseline: Counts): string
	local lines = {}
	for _, path in sorted(baseline) do
		local names = {}
		for _, name in sorted(baseline[path]) do
			table.insert(names, `"{name}": {baseline[path][name]}`)
		end
		table.insert(lines, `\t"{path}": \{ {table.concat(names, ", ")} \}`)
	end
	if #lines == 0 then
		return "{}\n"
	end
	return "{\n" .. table.concat(lines, ",\n") .. "\n}\n"
end

return table.freeze(neutrality)
