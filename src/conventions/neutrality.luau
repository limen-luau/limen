--!strict
-- Pure neutrality scanner and baseline comparison. Finds configured words in
-- files (skipping comment lines marked as examples, after stripping configured
-- self names), counts hits per file and word, compares against a baseline that
-- may only shrink, and prunes stale entries.

export type File = { path: string, text: string }
export type Hit = { path: string, line: number, name: string, text: string }
export type Counts = { [string]: { [string]: number } }

export type Config = {
	names: { string },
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

-- Every configured name the files hold, by file and line, except in comment
-- lines marked as examples.
function neutrality.scan(files: { File }, config: Config): { Hit }
	local hits: { Hit } = {}
	if #config.names == 0 then
		return hits
	end
	local prefixes = config.commentPrefixes or neutrality.DEFAULT_COMMENT_PREFIXES
	local marks: { string } = {}
	for _, mark in config.exampleMarks or neutrality.DEFAULT_EXAMPLE_MARKS do
		table.insert(marks, string.lower(mark))
	end
	local stripPatterns: { string } = {}
	for _, word in config.strip or {} do
		if word ~= "" then
			table.insert(stripPatterns, `%f[%w]{escape(string.lower(word))}%f[^%w]`)
		end
	end
	local nameEntries: { { name: string, pattern: string } } = {}
	for _, name in config.names do
		if name ~= "" then
			local lower = string.lower(name)
			table.insert(nameEntries, { name = lower, pattern = `%f[%w_]{escape(lower)}%f[^%w_]` })
		end
	end

	for _, file in files do
		local number = 0
		local normalized = string.gsub(file.text, "\r\n", "\n")
		for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
			number += 1
			if not isExample(line, prefixes, marks) then
				local text = plain(line, stripPatterns)
				for _, entry in nameEntries do
					for _ in string.gmatch(" " .. text .. " ", entry.pattern) do
						table.insert(hits, { path = file.path, line = number, name = entry.name, text = line })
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
