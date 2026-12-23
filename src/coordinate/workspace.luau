--!strict
-- Workspace file loading, target resolution, and `jig workspace check [<dir>]`.
-- Reads `jig-workspace.json` at a workspace folder's root without modifying
-- anything on disk.

local docs = require("@docs")
local runtime = require("@runtime")
local schema = require("@schema")

local ws = {}

ws.FILENAME = "jig-workspace.json"

ws.USAGE = {
	"lune run jig workspace check [<dir>]",
}

export type LoadedTarget = {
	path: string,
	targetFile: string,
	target: schema.Target,
	checkout: string,
	active: schema.ActivePacks,
	registry: docs.KindRegistry,
}

export type CommandOptions = {
	cliRoot: string?,
	cwd: string?,
	person: (string | false)?,
	write: ((line: string) -> ())?,
}

-- Resolves a workspace directory or direct file path to `(workspaceFile, workspaceDir)`.
function ws.fileFor(dirOrFile: string): (string, string)
	local abs = schema.locate.absolute(dirOrFile)
	if runtime.isFile(abs) then
		return abs, schema.locate.parentDir(abs)
	end
	local dir = string.gsub(abs, "/+$", "") :: string
	return `{dir}/{ws.FILENAME}`, dir
end

-- Loads and validates a workspace JSON file against `schemas/workspace.json`.
function ws.load(file: string): (schema.WorkspaceConfig?, { string })
	if not runtime.isFile(file) then
		return nil, { `workspace file does not exist: {file}` }
	end
	local readOk, raw = pcall(runtime.readFile, file)
	if not readOk then
		return nil, { `could not read {file}: {tostring(raw)}` }
	end
	local decOk, decoded = pcall(runtime.jsonDecode, raw)
	if not decOk then
		return nil, { `workspace file is not valid JSON: {tostring(decoded)}` }
	end
	return schema.validate.workspace(decoded, "workspace")
end

-- Pack-loading options matching `jig docs` and `jig validate`.
function ws.packOptionsFor(
	targetFile: string,
	root: string,
	cliRoot: string,
	person: (string | false)?
): schema.PackForOptions
	if schema.locate.isSeat(targetFile) then
		return { root = root, targetFile = targetFile, packs = `{root}/packs`, person = person }
	end
	local normFile = schema.locate.absolute(targetFile)
	local base = string.match(normFile, "^(.*)/targets/[^/]+$") or cliRoot
	return { root = base, targetFile = targetFile, packs = `{root}/packs`, person = person }
end

-- Loads a single workspace target entry, verifying path existence, target
-- manifest validity, optional id match, checkout existence, active packs, and
-- kind registry. Returns `(loaded, nil, id)` or `(nil, reason, knownId?)`.
function ws.loadEntry(
	workspaceDir: string,
	entry: schema.WorkspaceTarget,
	root: string,
	cliRoot: string,
	person: (string | false)?
): (LoadedTarget?, string?, string?)
	local resolved = if schema.locate.isAbsolute(entry.path)
		then schema.locate.normalize(entry.path)
		else schema.locate.join(workspaceDir, entry.path)

	local targetFile: string
	if runtime.isFile(resolved) then
		targetFile = resolved
	elseif runtime.isDir(resolved) then
		local seat = `{resolved}/{schema.locate.SEAT}`
		if not runtime.isFile(seat) then
			return nil, `target directory has no {schema.locate.SEAT}: {resolved}`, entry.id
		end
		targetFile = seat
	else
		return nil, `target path does not exist: {entry.path} ({resolved})`, entry.id
	end

	local target, targetIssues = schema.load.target(targetFile)
	if not target then
		return nil, table.concat(targetIssues, "; "), entry.id
	end

	if entry.id ~= nil and target.id ~= entry.id then
		return nil, `target id mismatch: workspace names "{entry.id}", target declares "{target.id}"`, entry.id
	end

	local checkout = schema.locate.checkout(target, targetFile, workspaceDir)
	if not runtime.isDir(checkout) then
		return nil, `target checkout does not exist: {checkout}`, target.id
	end

	local active, activeIssues = schema.load.activePacks(target, ws.packOptionsFor(targetFile, root, cliRoot, person))
	if not active then
		return nil, table.concat(activeIssues, "; "), target.id
	end

	local reg, regIssues = docs.registry(active.packs)
	if not reg then
		return nil, table.concat(regIssues, "; "), target.id
	end

	return {
		path = entry.path,
		targetFile = targetFile,
		target = target,
		checkout = checkout,
		active = active,
		registry = reg,
	}, nil, target.id
end

local function printUsage(): number
	for index, line in ws.USAGE do
		local prefix = if index == 1 then "usage: " else "       "
		runtime.eprint(`{prefix}{line}`)
	end
	return 2
end

-- Entry point for `lune run jig workspace check [<dir>]`.
function ws.command(args: { string }, root: string, options: CommandOptions?): number
	local opts = options or ({} :: CommandOptions)
	local cliRoot = opts.cliRoot or root
	local cwd = opts.cwd or runtime.cwd()
	local writeLine = opts.write or runtime.print

	if args[1] ~= "check" then
		return printUsage()
	end
	local positional: { string } = {}
	for i = 2, #args do
		local arg = args[i]
		if string.sub(arg, 1, 2) == "--" then
			return printUsage()
		end
		table.insert(positional, arg)
	end
	if #positional > 1 then
		return printUsage()
	end

	local file, wsDir = ws.fileFor(positional[1] or cwd)
	local config, loadIssues = ws.load(file)
	if not config then
		for _, issue in loadIssues do
			writeLine(issue)
		end
		writeLine(`workspace {file}: {#loadIssues} issue(s)`)
		return 1
	end

	local issues: { string } = {}
	local seenIds: { [string]: string } = {}
	for _, entry in config.targets do
		local loaded, err = ws.loadEntry(wsDir, entry, root, cliRoot, opts.person)
		if not loaded then
			local line = `{entry.path}: {err}`
			table.insert(issues, line)
			writeLine(line)
		else
			local prev = seenIds[loaded.target.id]
			if prev then
				local line = `{entry.path}: duplicate target id "{loaded.target.id}" (already listed at {prev})`
				table.insert(issues, line)
				writeLine(line)
			else
				seenIds[loaded.target.id] = entry.path
				writeLine(`target {loaded.target.id}: ok ({loaded.checkout})`)
			end
		end
	end

	if #issues > 0 then
		writeLine(`workspace {file}: {#issues} issue(s)`)
		return 1
	end
	writeLine(`workspace {file}: {#config.targets} target(s) valid`)
	return 0
end

return table.freeze(ws)
