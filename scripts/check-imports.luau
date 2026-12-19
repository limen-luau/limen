--!strict
-- Fails if any Luau file outside src/runtime/ requires a runtime's own modules,
-- if a deterministic or gate node can reach a harness, or if the workflow
-- engine reaches any workflow's modules.
--
--   lune run scripts/check-imports [root]
--
-- `root` is the repository to check, this one by default.
--
-- @lune and @lute are each one runtime's built-ins. @std is Lute's standard
-- library and does not resolve on Lune, so it counts as Lute's too. Everything
-- else reaches a runtime through @runtime.
--
-- Every module under `deterministic/`, `gates/`, or `conventions/` in src/
-- reaches no harness and never requires @runtime directly.
--
-- Every script under plugs/ may require libraries, including @runtime, but
-- may never require @harness or reach src/harness/ beyond its types.
--
-- src/workflow/ is the engine. It names no workflow, so nothing it requires
-- may be outside src/workflow/, src/runtime/, src/schema/ and src/harness/.

local imports = require("@imports")
local runtime = require("@runtime")

local RUNTIME_ALIASES = { lune = true, lute = true, std = true }
local ALLOWED = "src/runtime/"
local SKIP = { [".git"] = true, scratch = true, runs = true }
local ENGINE = "src/workflow/"
local ENGINE_REACHES = { "src/workflow/", "src/runtime/", "src/schema/", "src/harness/" }
local PLUGS = "plugs/"
local HARNESS = "src/harness/"
local HARNESS_TYPES = "src/harness/types.luau"

local root = runtime.args[1] or "."

local function walk(dir: string, found: { string })
	for _, name in runtime.listDir(if dir == "" then root else `{root}/{dir}`) do
		local path = if dir == "" then name else dir .. "/" .. name
		if runtime.isDir(`{root}/{path}`) then
			if not SKIP[name] then
				walk(path, found)
			end
		elseif string.match(name, "%.luau?$") then
			table.insert(found, path)
		end
	end
end

local files = {}
walk("", files)

local violations = 0
for _, path in files do
	if string.sub(path, 1, #ALLOWED) ~= ALLOWED then
		local lineNumber = 0
		for line in string.gmatch(runtime.readFile(`{root}/{path}`) .. "\n", "([^\n]*)\n") do
			lineNumber += 1
			for alias in string.gmatch(line, "require%s*%(?%s*[\"'`]@([%w_]+)/") do
				if RUNTIME_ALIASES[alias] then
					violations += 1
					runtime.print(`{path}:{lineNumber}: requires @{alias}/; outside {ALLOWED}, require @runtime instead`)
				end
			end
		end
	end
end

local nodes = 0
local aliases = imports.aliases(root)
for _, path in files do
	if
		string.sub(path, 1, 4) == "src/"
		and (
			string.find(path, "/deterministic/", 1, true)
			or string.find(path, "/gates/", 1, true)
			or string.find(path, "/conventions/", 1, true)
		)
	then
		nodes += 1
		for _, problem in imports.deterministic(root, path, aliases) do
			violations += 1
			runtime.print(problem)
		end
	end
end

local plugs = 0
for _, path in files do
	if string.sub(path, 1, #PLUGS) == PLUGS then
		plugs += 1
		for _, spec in imports.specs(runtime.readFile(`{root}/{path}`)) do
			if string.match(spec, "^@([%w_]+)") == "harness" then
				violations += 1
				runtime.print(`{path}: requires {spec}; a script in {PLUGS} may require libraries but never a harness`)
			end
		end
		local graph = imports.graph(root, path, aliases)
		for reached in graph.reached do
			if string.sub(reached, 1, #HARNESS) == HARNESS and reached ~= HARNESS_TYPES then
				violations += 1
				runtime.print(`{path}: reaches {reached} through {table.concat(imports.chain(graph, reached), " -> ")}; a script in {PLUGS} never reaches a harness`)
			end
		end
	end
end

local engine = 0
for _, path in files do
	if string.sub(path, 1, #ENGINE) == ENGINE then
		engine += 1
		local graph = imports.graph(root, path, aliases)
		for reached in graph.reached do
			local inside = false
			for _, prefix in ENGINE_REACHES do
				inside = inside or string.sub(reached, 1, #prefix) == prefix
			end
			if not inside then
				violations += 1
				runtime.print(`{path}: reaches {reached} through {table.concat(imports.chain(graph, reached), " -> ")}; the engine names no workflow`)
			end
		end
	end
end

if violations > 0 then
	runtime.print(`{violations} violation(s): runtime imports outside {ALLOWED}, a deterministic or gate node reaching a harness, or the engine reaching a workflow`)
	runtime.exit(1)
end
runtime.print(`checked {#files} files: no runtime imports outside {ALLOWED}`)
runtime.print(`checked {nodes} deterministic, gate and convention module(s): none reaches a harness`)
runtime.print(`checked {plugs} plug script(s): none reaches a harness`)
runtime.print(`checked {engine} engine module(s): none reaches a workflow`)
