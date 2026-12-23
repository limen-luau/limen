--!strict
-- What a run's brief leads to, from a limen root: the brief itself
-- wherever its lifecycle has it now, the workflow its target's pack overrides,
-- and a launcher from the layers of that pack. `limen` asks these for a run it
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

-- A launcher by id: from the composed pack of the run's brief's target (the
-- person's layer included) when it declares one, else from the client pack
-- `packs/<id>`; or nil and why. Returns the declaring pack's origin too.
function lookup.launcher(root: string, id: string, inputs: { [string]: any }, pins: { [string]: any }?): (schema.Launcher?, string?, schema.FileOrigin?)
	local target, loaded, problem = packOf(root, inputs, pins)
	if loaded and loaded.launchers[id] then
		return loaded.launchers[id], nil, loaded.launcherOrigins[id]
	end
	if not loaded and problem ~= "the run has no brief" then
		return nil, problem, nil
	end
	if not loaded then
		local personDir = schema.person.chosen()
		if personDir then
			local personPack, personIssues = schema.load.pack(personDir, { person = false })
			if not personPack then
				return nil, table.concat(personIssues, "; "), nil
			end
			if personPack.launchers[id] then
				return personPack.launchers[id], nil, personPack.launcherOrigins[id]
			end
		end
	end

	local own = schema.locate.limenPacks()
	local rootPacks = schema.locate.absolute(`{string.gsub(string.gsub(root, "\\", "/"), "/+$", "")}/packs`)
	local dirs = { rootPacks }
	if string.lower(rootPacks) ~= string.lower(own) then
		table.insert(dirs, own)
	end
	for _, packsDir in dirs do
		local launcher, issues, origin = schema.load.clientLauncher(packsDir, id)
		if #issues > 0 then
			return nil, table.concat(issues, "; "), nil
		end
		if launcher then
			return launcher, nil, origin
		end
	end

	local known: { [string]: boolean } = {}
	for name in schema.load.allClientLaunchers(root) do
		known[name] = true
	end
	if loaded then
		for name in loaded.launchers do
			known[name] = true
		end
	end
	local ids = {}
	for name in known do
		table.insert(ids, name)
	end
	table.sort(ids)
	local where = if target then ` in the layers of {target.pack} or packs/{id}` else ` in packs/{id}`
	return nil, `no launcher is called {id}{where}; there are {if #ids > 0 then table.concat(ids, ", ") else "none"}`, nil
end

return table.freeze(lookup)
