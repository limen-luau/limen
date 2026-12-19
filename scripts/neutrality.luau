--!strict
-- The framework names no project, language or toolchain: the same code and
-- data must serve any target. This finds every place in its code and data
-- that names one from the list below, and holds what already does to a
-- baseline that may only shrink, as ESLint's suppressions file and RuboCop's
-- todo file do. scripts/check-neutrality runs it; tests/run checks it.
--
-- The list lives here, outside what is scanned. jig, the framework's own
-- name, is not a project's; nor are Luau, Lune and Lute, the language and
-- runtimes it is written in. A whole-line comment may name one to give an example, when it
-- says so on that line: "for example", "such as" or "e.g.".
--
-- The baseline counts, per file, how often each name appears beyond that:
-- `{ "<file>": { "<name>": <count> } }`. A file that names one more often
-- than its baseline fails; so does a baseline that allows more than a file
-- has, until it is pruned; and so does one that allows more than the
-- baseline it is compared with, the one on the main branch.

local runtime = require("@runtime")

local neutrality = {}

-- Projects, languages and toolchains, lowercase, matched as whole words.
neutrality.NAMES = table.freeze({
	"dew",
	"aether",
	"vide",
	"vello",
	"roblox",
	"rust",
	"rustc",
	"rustup",
	"rustfmt",
	"cargo",
	"clippy",
	"crates",
	"pesde",
	"wally",
	"rokit",
	"selene",
	"stylua",
	"pnpm",
	"npm",
	"npx",
	"yarn",
	"node_modules",
	"python",
	"pip",
	"poetry",
	"gradle",
	"maven",
	"typescript",
	"javascript",
	"astro",
})

-- What is scanned, relative to the repository's root.
neutrality.SCOPE = table.freeze({ "src", "workflows", "schemas", "packs/base" })

neutrality.BASELINE = "scripts/neutrality-baseline.json"

-- The words on a comment line that mark it as giving an example.
local MARKS = { "for example", "such as", "e.g." }

export type File = { path: string, text: string }
export type Hit = { path: string, line: number, name: string, text: string }
export type Counts = { [string]: { [string]: number } }

local function escape(text: string): string
	return (string.gsub(text, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
end

-- `line`, lowercase, with the framework's own name taken out.
local function plain(line: string): string
	return (string.gsub(string.lower(line), "%f[%w]jig%f[^%w]", " "))
end

local function example(line: string): boolean
	if not string.match(line, "^%s*%-%-") then
		return false
	end
	local lower = string.lower(line)
	for _, mark in MARKS do
		if string.find(lower, mark, 1, true) then
			return true
		end
	end
	return false
end

-- Every name the files hold, by file and line, but for those in a comment
-- marked as an example.
function neutrality.scan(files: { File }): { Hit }
	local hits: { Hit } = {}
	for _, file in files do
		local number = 0
		for line in string.gmatch(file.text .. "\n", "([^\n]*)\n") do
			number += 1
			if not example(line) then
				local text = plain(line)
				for _, name in neutrality.NAMES do
					for _ in string.gmatch(" " .. text .. " ", `%f[%w_]{escape(name)}%f[^%w_]`) do
						table.insert(hits, { path = file.path, line = number, name = name, text = line })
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

local function sorted(map: { [string]: any }): { string }
	local keys = {}
	for key in map do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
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
				table.insert(problems, `the baseline allows "{name}" {allowed} time(s) in {path}, which names it {found}: prune the baseline`)
			end
		end
	end
	if reference then
		for _, path in sorted(baseline) do
			for _, name in sorted(baseline[path]) do
				local allowed, before = baseline[path][name], (reference[path] or {})[name] or 0
				if allowed > before then
					table.insert(problems, `the baseline allows "{name}" {allowed} time(s) in {path}, and the one it is compared with {before}: it may only shrink`)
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

-- The baseline as JSON, its files and names sorted, one file to a line.
function neutrality.encode(baseline: Counts): string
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

-- Every file in the scope under `root`, by its path relative to it.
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
	for _, dir in neutrality.SCOPE do
		if runtime.isDir(`{root}/{dir}`) then
			walk(dir)
		end
	end
	table.sort(out, function(a: File, b: File): boolean
		return a.path < b.path
	end)
	return out
end

-- A baseline's text read, or an empty one; nil and why when it is not one.
function neutrality.decode(text: string?): (Counts?, string?)
	if text == nil then
		return {}, nil
	end
	local ok, decoded = pcall(runtime.jsonDecode, text)
	if not ok or typeof(decoded) ~= "table" then
		return nil, "the baseline is not a JSON object"
	end
	return decoded :: Counts, nil
end

return table.freeze(neutrality)
