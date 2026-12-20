--!strict
-- What a run's brief leads to, from a jig root: the brief itself
-- wherever its lifecycle has it now, the workflow its target's pack overrides,
-- and a launcher from the layers of that pack. `jig` asks these for a run it
-- starts or resumes.

local brief = require("@brief")
local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")

local lookup = {}

-- A run's brief, where its lifecycle has it now: a run names the brief by the
-- path it started from, in queued/, and the brief moves to active/ when the
-- run starts, so a resumed run finds it in the other folder.
function lookup.brief(file: unknown): string?
	if typeof(file) ~= "string" then
		return nil
	end
	if runtime.isFile(file) then
		return file
	end
	local dir, folder, name = string.match((string.gsub(file, "\\", "/")), "^(.*)/(%a+)/([^/]+)$")
	local other = if folder == "queued" then "active" elseif folder == "active" then "queued" else nil
	if dir and other and runtime.isFile(`{dir}/{other}/{name}`) then
		return `{dir}/{other}/{name}`
	end
	return nil
end

-- The target a run's brief is for, and its composed pack; or nil and why.
local function packOf(root: string, inputs: { [string]: any }, pins: { [string]: any }?): (schema.Target?, schema.LoadedPack?, string?)
	local targetFile: string
	local expectedId: string? = nil
	local recorded = pins and pins.targetFile
	if typeof(recorded) == "string" and recorded ~= "" then
		targetFile = recorded
	else
		local file = lookup.brief(inputs.brief)
		if not file then
			return nil, nil, "the run has no brief"
		end
		local parsed, issues = brief.parse(runtime.readFile(file))
		if not parsed then
			return nil, nil, table.concat(issues, "; ")
		end
		expectedId = parsed.target
		targetFile = schema.locate.target(root, parsed.target, file)
	end
	local target, targetIssues = schema.load.target(targetFile)
	if not target then
		return nil, nil, table.concat(targetIssues, "; ")
	end
	if expectedId and target.id ~= expectedId then
		return nil, nil, `{targetFile} is for target {target.id}, not {expectedId} as the brief names`
	end
	local loaded, packIssues = scope.packFor(target, nil, { root = root, targetFile = targetFile })
	if not loaded then
		return target, nil, table.concat(packIssues, "; ")
	end
	return target, loaded, nil
end

-- A workflow named by id, run on a brief whose target's pack overrides it:
-- that override's file.
function lookup.override(root: string, name: string, inputs: { [string]: any }, pins: { [string]: any }?): string?
	local _, loaded = packOf(root, inputs, pins)
	return if loaded then loaded.workflows[name] else nil
end

-- A launcher by id, from the layers of the pack of the target a run's brief
-- is for, the person's layer among them; or nil and why.
function lookup.launcher(root: string, id: string, inputs: { [string]: any }, pins: { [string]: any }?): (schema.Launcher?, string?)
	local target, loaded, problem = packOf(root, inputs, pins)
	if not loaded then
		if problem == "the run has no brief" then
			return nil, "a launcher comes from the pack of the brief's target, and the run has no brief"
		end
		return nil, problem
	end
	local launcher = loaded.launchers[id]
	if not launcher then
		local ids = {}
		for known in loaded.launchers do
			table.insert(ids, known)
		end
		table.sort(ids)
		return nil, `no launcher is called {id} in the layers of {(target :: schema.Target).pack}; there are {if #ids > 0 then table.concat(ids, ", ") else "none"}`
	end
	return launcher, nil
end

return table.freeze(lookup)
