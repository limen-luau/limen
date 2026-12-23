--!strict
-- Status and import plug runners for typed documents: provision the `@jig`
-- helper API (`.jig/local/api/` for installed packs, or an isolated staging
-- folder beside `api/` and `.luaurc` for local and bundled packs), expand
-- command placeholders, execute plugs in the target checkout, and clean up
-- temporary files when the command finishes.

local docsIndex = require("./index")
local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

export type Runner = {
	derive: (doc: docsIndex.Document, statusPlug: schema.LoadedStatusPlug) -> schema.DocumentStatus,
	cleanup: () -> (),
}

export type Options = {
	target: schema.Target,
	targetFile: string,
	checkout: string,
	buildIndex: () -> docsIndex.Index,
	readOnly: boolean?,
}

export type ImportResult = {
	ok: boolean,
	content: string?,
	reasons: { string },
}

export type ImportRunner = {
	run: (sourceFile: string, relPath: string, importPlug: schema.LoadedImportPlug) -> ImportResult,
	cleanup: () -> (),
}

export type ImportOptions = {
	target: schema.Target,
	targetFile: string,
	checkout: string,
}

local plug = {}

local nonce = 0

local function nonEmptyLines(text: string): { string }
	local out: { string } = {}
	local normalized = string.gsub(text, "\r\n", "\n")
	for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
		local trimmed = string.match(line, "^%s*(.-)%s*$") or ""
		if trimmed ~= "" then
			table.insert(out, trimmed)
		end
	end
	return out
end

local function firstNonEmptyLine(text: string): string
	return nonEmptyLines(text)[1] or ""
end

local function copyPackTree(from: string, to: string)
	workspace.makeDirs(runtime :: any, to)
	for _, name in runtime.listDir(from) do
		if name == ".git" then
			continue
		end
		local src = `{from}/{name}`
		local dst = `{to}/{name}`
		if runtime.isDir(src) then
			copyPackTree(src, dst)
		elseif runtime.isFile(src) then
			runtime.writeFile(dst, runtime.readFile(src))
		end
	end
end

local function ancestorLuaurc(dir: string): string?
	local current = string.gsub(schema.locate.absolute(dir), "/+$", "")
	while current ~= "" do
		local candidate = `{current}/.luaurc`
		if runtime.isFile(candidate) then
			return candidate
		end
		local parent = string.match(current, "^(.*)/[^/]+$")
		if not parent or parent == current then
			break
		end
		current = parent
	end
	return nil
end

local function luaurcHasJig(file: string): boolean
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(file))
	if not ok or typeof(decoded) ~= "table" then
		return false
	end
	local aliases = (decoded :: { [string]: unknown }).aliases
	return typeof(aliases) == "table" and typeof((aliases :: { [string]: unknown }).jig) == "string"
end

local function packMentionsJigAlias(dir: string): boolean
	local function scan(at: string): boolean
		for _, name in runtime.listDir(at) do
			if name == ".git" then
				continue
			end
			local full = `{at}/{name}`
			if runtime.isDir(full) then
				if scan(full) then
					return true
				end
			elseif (string.sub(name, -5) == ".luau" or string.sub(name, -4) == ".lua") and runtime.isFile(full) then
				if string.find(runtime.readFile(full), "@jig", 1, true) ~= nil then
					return true
				end
			end
		end
		return false
	end
	return runtime.isDir(dir) and scan(dir)
end

local function unknown(reason: string): schema.DocumentStatus
	return { status = "unknown", detail = reason }
end

local function parseOutput(stdout: string): schema.DocumentStatus
	local trimmed = string.match(stdout, "^%s*(.-)%s*$") or ""
	if trimmed == "" then
		return unknown("status plug printed no output")
	end
	local decOk, decoded = pcall(runtime.jsonDecode, trimmed)
	if not decOk then
		return unknown(`status plug output is not valid JSON: {firstNonEmptyLine(tostring(decoded))}`)
	end
	if typeof(decoded) ~= "table" then
		return unknown("status plug output must be a JSON object")
	end
	local tbl = decoded :: { [unknown]: unknown }
	for key in tbl do
		if typeof(key) ~= "string" then
			return unknown("status plug output must be a JSON object")
		end
		if key ~= "status" and key ~= "detail" then
			return unknown(`status plug output has unexpected field "{key}"`)
		end
	end
	local statusVal = tbl.status
	if typeof(statusVal) ~= "string" or statusVal == "" then
		return unknown("status plug output must include a non-empty string status")
	end
	if string.find(statusVal, "%s") ~= nil then
		return unknown("status plug status must be a single word with no whitespace")
	end
	local detailVal = tbl.detail
	if detailVal ~= nil and typeof(detailVal) ~= "string" then
		return unknown("status plug detail must be a string")
	end
	return {
		status = statusVal,
		detail = if typeof(detailVal) == "string" and detailVal ~= "" then detailVal else nil,
	}
end

type PackSpec = {
	dir: string,
	pack: string,
}

type Provisioner = {
	runOpts: runtime.SpawnOptions,
	ensureTempDir: () -> string,
	packDirFor: (spec: PackSpec) -> string,
	cleanup: () -> (),
}

local function createProvisioner(target: schema.Target, targetFile: string, checkout: string, readOnly: boolean?): Provisioner
	local tempDir: string? = nil
	local stagedPacks: { [string]: string } = {}
	local stageCount = 0

	local env = workspace.envFor(target.env, checkout, {
		bin = target.bin,
		checkout = checkout,
		os = runtime.os,
		env = runtime.env,
	})
	local runOpts: runtime.SpawnOptions = {
		cwd = checkout,
		env = if next(env) ~= nil then env else nil,
	}

	local function ensureTempDir(): string
		if tempDir then
			return tempDir
		end
		nonce += 1
		local tag = string.sub(runtime.sha256(`{tostring(os.clock())}|{tostring(math.random())}|{nonce}`), 1, 10)
		local dir = workspace.normalize(`{runtime.tempDir()}/jig-docs-{tag}`)
		workspace.makeDirs(runtime :: any, dir)
		tempDir = dir
		return dir
	end

	local function packDirFor(spec: PackSpec): string
		local absDir = schema.locate.absolute(spec.dir)
		local jigDir = schema.install.jigDirFor(targetFile)
		if not readOnly and schema.install.isInsideLocal(absDir, jigDir) then
			local localDir = `{jigDir}/{schema.install.LOCAL}`
			schema.locate.provisionApi(localDir)
			return absDir
		end
		if not schema.locate.isInside(absDir, schema.locate.jigRoot()) then
			local existingRc = ancestorLuaurc(absDir)
			if existingRc and not luaurcHasJig(existingRc) and not packMentionsJigAlias(absDir) then
				return absDir
			end
		end
		local cacheKey = `{spec.pack}|{string.lower(absDir)}`
		if stagedPacks[cacheKey] then
			return stagedPacks[cacheKey]
		end
		local stageRoot = `{ensureTempDir()}/packs`
		schema.locate.provisionApi(stageRoot)
		stageCount += 1
		local safePack = string.gsub(spec.pack, "/", "-")
		local dest = `{stageRoot}/{safePack}-{stageCount}`
		if runtime.isDir(dest) then
			runtime.removeDir(dest)
		end
		copyPackTree(absDir, dest)
		stagedPacks[cacheKey] = dest
		return dest
	end

	local function cleanup()
		if tempDir and runtime.isDir(tempDir) then
			pcall(workspace.remove, runtime, tempDir)
		end
		tempDir = nil
	end

	return {
		runOpts = runOpts,
		ensureTempDir = ensureTempDir,
		packDirFor = packDirFor,
		cleanup = cleanup,
	}
end

-- Creates a command-scoped status plug runner that builds and writes `{index}`
-- at most once, provisions or stages each pack at most once, and cleans up any
-- temporary files when `cleanup` is called.
function plug.new(options: Options): Runner
	local prov = createProvisioner(options.target, options.targetFile, options.checkout, options.readOnly)
	local indexPath: string? = nil

	local function ensureIndex(): string
		if indexPath then
			return indexPath
		end
		local dir = prov.ensureTempDir()
		local file = `{dir}/index.json`
		local data = options.buildIndex()
		runtime.writeFile(file, runtime.jsonEncode(data) .. "\n")
		indexPath = file
		return file
	end

	local function derive(doc: docsIndex.Document, statusPlug: schema.LoadedStatusPlug): schema.DocumentStatus
		local idxPath = ensureIndex()
		local packDir = prov.packDirFor(statusPlug)
		local argv: { string } = {}
		for _, part in statusPlug.run do
			local expanded = string.gsub(part, "{pack}", function()
				return packDir
			end)
			expanded = string.gsub(expanded, "{document}", function()
				return doc.path
			end)
			expanded = string.gsub(expanded, "{index}", function()
				return idxPath
			end)
			table.insert(argv, expanded)
		end
		local program = argv[1]
		local args: { string } = {}
		table.move(argv, 2, #argv, 1, args)
		local ok, ranOrErr = pcall(runtime.run, program, args, prov.runOpts)
		if not ok then
			return unknown(`status plug could not run: {firstNonEmptyLine(tostring(ranOrErr))}`)
		end
		local res = ranOrErr :: runtime.RunResult
		if not res.ok or res.code ~= 0 then
			local errLine = firstNonEmptyLine(res.stderr)
			if errLine == "" then
				errLine = firstNonEmptyLine(res.stdout)
			end
			local suffix = if errLine ~= "" then `: {errLine}` else ""
			return unknown(`status plug exited {res.code}{suffix}`)
		end
		return parseOutput(res.stdout)
	end

	local function cleanup()
		prov.cleanup()
		indexPath = nil
	end

	return {
		derive = derive,
		cleanup = cleanup,
	}
end

-- Creates a command-scoped import plug runner sharing the status plug runtime
-- rules: `@jig` provisioning or staging, target env and checkout cwd, `{pack}`,
-- `{source}`, and temporary `{output}` expansion, and cleanup on completion.
function plug.newImporter(options: ImportOptions): ImportRunner
	local prov = createProvisioner(options.target, options.targetFile, options.checkout)
	local outCount = 0

	local function run(sourceFile: string, relPath: string, importPlug: schema.LoadedImportPlug): ImportResult
		local packDir = prov.packDirFor(importPlug)
		local absSource = workspace.normalize(schema.locate.absolute(sourceFile))
		outCount += 1
		local outPath = workspace.normalize(`{prov.ensureTempDir()}/out/{outCount}/{relPath}`)
		local outParent = string.match(outPath, "^(.*)/[^/]+$")
		if outParent then
			workspace.makeDirs(runtime :: any, outParent)
		end

		local argv: { string } = {}
		for _, part in importPlug.run do
			local expanded = string.gsub(part, "{pack}", function()
				return packDir
			end)
			expanded = string.gsub(expanded, "{source}", function()
				return absSource
			end)
			expanded = string.gsub(expanded, "{output}", function()
				return outPath
			end)
			table.insert(argv, expanded)
		end
		local program = argv[1]
		local args: { string } = {}
		table.move(argv, 2, #argv, 1, args)

		local ok, ranOrErr = pcall(runtime.run, program, args, prov.runOpts)
		if not ok then
			return {
				ok = false,
				content = nil,
				reasons = { `import plug could not run: {firstNonEmptyLine(tostring(ranOrErr))}` },
			}
		end
		local res = ranOrErr :: runtime.RunResult
		if not res.ok or res.code ~= 0 then
			local reasons = nonEmptyLines(res.stderr)
			if #reasons == 0 then
				reasons = nonEmptyLines(res.stdout)
			end
			if #reasons == 0 then
				reasons = { `import plug exited {res.code}` }
			end
			return {
				ok = false,
				content = nil,
				reasons = reasons,
			}
		end
		if not runtime.isFile(outPath) then
			return {
				ok = false,
				content = nil,
				reasons = { "import plug exited 0 without writing output" },
			}
		end
		return {
			ok = true,
			content = runtime.readFile(outPath),
			reasons = {},
		}
	end

	return {
		run = run,
		cleanup = prov.cleanup,
	}
end

return table.freeze(plug)
