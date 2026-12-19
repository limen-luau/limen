--!strict
-- What a Luau file requires, resolved to files, and everything those require
-- in turn: enough to prove which modules a file can reach.
--
-- Requires resolve as Luau resolves them: `@alias/rest` through the aliases in
-- .luaurc, `@self/rest` from an init file's own directory, and `./rest` or
-- `../rest` from the requiring file's directory (an init file's parent). A
-- module is `name.luau`, `name.lua` or `name/init.luau`. Aliases that point
-- outside the repository (the runtimes' type definitions) are not followed.

local runtime = require("@runtime")

export type Graph = {
	-- Every file reached, `/`-separated and relative to the root, to the file
	-- that first required it ("" for the start).
	reached: { [string]: string },
	-- Requires that resolved to no file, as "file: spec".
	unresolved: { string },
}

local imports = {}

-- The aliases in `root`/.luaurc that point inside the repository.
function imports.aliases(root: string): { [string]: string }
	local decoded = runtime.jsonDecode(runtime.readFile(`{root}/.luaurc`)) :: any
	local aliases = {}
	for name, target in decoded.aliases or {} do
		if typeof(target) == "string" and string.sub(target, 1, 2) == "./" then
			aliases[name] = string.gsub(string.sub(target, 3), "/+$", "")
		end
	end
	return aliases
end

local function directory(path: string): string
	return string.match(path, "^(.*)/[^/]*$") or ""
end

local function normalize(path: string): string
	local parts = {}
	for part in string.gmatch(path, "[^/]+") do
		if part == ".." then
			table.remove(parts)
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	return table.concat(parts, "/")
end

local function moduleFile(root: string, base: string): string?
	for _, candidate in { `{base}.luau`, `{base}.lua`, `{base}/init.luau` } do
		if runtime.isFile(`{root}/{candidate}`) then
			return candidate
		end
	end
	return nil
end

-- The specs `source` requires, in order.
function imports.specs(source: string): { string }
	local found = {}
	for spec in string.gmatch(source, "require%s*%(?%s*[\"'`]([^\"'`]+)[\"'`]") do
		table.insert(found, spec)
	end
	return found
end

-- The file `spec`, required from `file`, resolves to; nil for one outside the
-- repository; false for one that resolves to nothing.
function imports.resolve(root: string, aliases: { [string]: string }, file: string, spec: string): (string | false)?
	local isInit = string.match(file, "/init%.luau?$") ~= nil or file == "init.luau"
	local base: string
	local alias, rest = string.match(spec, "^@([%w_]+)/?(.*)$")
	if alias == "self" then
		base = if rest ~= "" then `{directory(file)}/{rest}` else directory(file)
	elseif alias then
		local target = aliases[alias :: string]
		if not target then
			return nil
		end
		base = if rest ~= "" then `{target}/{rest}` else target
	else
		local from = if isInit then directory(directory(file)) else directory(file)
		base = if from == "" then spec else `{from}/{spec}`
	end
	local resolved = moduleFile(root, normalize(base))
	if not resolved then
		return false
	end
	return resolved
end

-- Every file `start` reaches through its requires.
function imports.graph(root: string, start: string, aliases: { [string]: string }?): Graph
	local names = aliases or imports.aliases(root)
	local graph: Graph = { reached = { [start] = "" }, unresolved = {} }
	local queue = { start }
	while #queue > 0 do
		local file = table.remove(queue, 1) :: string
		for _, spec in imports.specs(runtime.readFile(`{root}/{file}`)) do
			local resolved = imports.resolve(root, names, file, spec)
			if resolved == false then
				table.insert(graph.unresolved, `{file}: {spec}`)
			elseif resolved and graph.reached[resolved] == nil then
				graph.reached[resolved] = file
				table.insert(queue, resolved)
			end
		end
	end
	return graph
end

-- The chain of requires from the start of `graph` to `file`.
function imports.chain(graph: Graph, file: string): { string }
	local chain = { file }
	local at = graph.reached[file]
	while at and at ~= "" do
		table.insert(chain, 1, at)
		at = graph.reached[at]
	end
	return chain
end

-- Where a harness's code lives, and the one module there with none.
local HARNESS = "src/harness/"
local HARNESS_TYPES = "src/harness/types.luau"

-- Why a deterministic or gate node module breaks the rule that it cannot reach a
-- harness: it requires the runtime or a harness itself, so it could start a
-- process its tools would refuse, or its requires reach a harness's code.
function imports.deterministic(root: string, file: string, aliases: { [string]: string }?): { string }
	local problems = {}
	for _, spec in imports.specs(runtime.readFile(`{root}/{file}`)) do
		local alias = string.match(spec, "^@([%w_]+)")
		if alias == "runtime" or alias == "harness" then
			table.insert(problems, `{file}: requires {spec}; a deterministic or gate node reaches processes only through its tools, and never a harness`)
		end
	end
	local graph = imports.graph(root, file, aliases)
	local reached = {}
	for path in graph.reached do
		if string.sub(path, 1, #HARNESS) == HARNESS and path ~= HARNESS_TYPES then
			table.insert(reached, path)
		end
	end
	table.sort(reached)
	for _, path in reached do
		table.insert(problems, `{file}: reaches {path} through {table.concat(imports.chain(graph, path), " -> ")}; a deterministic or gate node never reaches a harness`)
	end
	return problems
end

return table.freeze(imports)
