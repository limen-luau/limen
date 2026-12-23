--!strict
-- Generates a read-only catalog of pack sockets, discovered packs with their
-- socket contributions, declared document kinds, a pack-by-socket matrix, and
-- optional target layer composition and seats. Writes nothing to disk.
--
--   lune run limen catalog [--packs <dir>]... [--target <dir>] [--pack <id>] [--format markdown | json]

local glob = require("@scope/glob")
local markdown = require("@markdown")
local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

local catalog = {}

catalog.USAGE = {
	"lune run limen catalog [--packs <dir>]... [--target <dir>] [--pack <id>] [--format markdown | json]",
}

catalog.GUIDES_DESCRIPTION = "Markdown authoring guides referenced through roles' reads.pack."

-- Manifest metadata and layering properties of schemas/pack.json that are not sockets a pack fills.
local NON_SOCKET_PROPERTIES: { [string]: boolean } = {
	id = true,
	version = true,
	extends = true,
	requires = true,
	remove = true,
	review = true,
}

local BUILTIN_SOCKETS: { [string]: boolean } = {
	roles = true,
	checks = true,
	guides = true,
	kinds = true,
	launchers = true,
	policies = true,
	templates = true,
	workflows = true,
}

export type BuildOptions = {
	root: string?,
	cliRoot: string?,
	bundled: (string | false)?,
	packs: { string }?,
	target: string?,
	pack: string?,
	packSchema: string?,
	person: (string | false)?,
	displayBase: string?,
}

export type CommandOptions = {
	cliRoot: string?,
}

local function sortedKeys(map: { [string]: any }): { string }
	local keys: { string } = {}
	for key in map do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
end

local function displayPath(absPath: string, relBase: string?): string
	local norm = schema.locate.normalize(absPath)
	if relBase and relBase ~= "" then
		local base = string.gsub(schema.locate.normalize(relBase), "/+$", "")
		local lowerNorm = string.lower(norm)
		local lowerBase = string.lower(base)
		if lowerNorm == lowerBase then
			return "."
		elseif string.sub(lowerNorm, 1, #lowerBase + 1) == lowerBase .. "/" then
			return string.sub(norm, #base + 2)
		end
	end
	return norm
end

local function isMarkdown(path: string): boolean
	local lower = string.lower(path)
	return string.sub(lower, -3) == ".md" or string.sub(lower, -9) == ".markdown"
end

local function listPackFiles(dir: string): { string }
	local out: { string } = {}
	local function walk(at: string, prefix: string)
		for _, name in runtime.listDir(at) do
			if name == ".git" then
				continue
			end
			local full = `{at}/{name}`
			if runtime.isDir(full) then
				walk(full, `{prefix}{name}/`)
			elseif runtime.isFile(full) then
				table.insert(out, `{prefix}{name}`)
			end
		end
	end
	if runtime.isDir(dir) then
		walk(dir, "")
	end
	table.sort(out)
	return out
end

-- Recursively finds every directory holding a pack.json under `rootDir` at any depth.
local function findPackDirs(rootDir: string): { string }
	local found: { string } = {}
	local function walk(at: string)
		if runtime.isFile(`{at}/pack.json`) then
			table.insert(found, at)
		end
		local entries = runtime.listDir(at)
		table.sort(entries)
		for _, name in entries do
			if name == ".git" then
				continue
			end
			local child = `{at}/{name}`
			if runtime.isDir(child) then
				walk(child)
			end
		end
	end
	if runtime.isDir(rootDir) then
		walk(rootDir)
	end
	return found
end

local function readJsonFile(path: string): (boolean, unknown, string?)
	if not runtime.isFile(path) then
		return false, nil, `{path} does not exist`
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(path))
	if not ok then
		return false, nil, `{path} is not valid JSON: {decoded}`
	end
	return true, decoded, nil
end

local function isClosingPunct(ch: string): boolean
	return ch == '"' or ch == "'" or ch == ")" or ch == "]" or ch == "*" or ch == "_"
end

local function isAbbreviation(text: string, dotIndex: number): boolean
	local tail = string.lower(string.sub(text, math.max(1, dotIndex - 4), dotIndex))
	return tail == "e.g."
		or tail == "i.e."
		or string.match(tail, "[^%a]e%.g%.$") ~= nil
		or string.match(tail, "[^%a]i%.e%.$") ~= nil
end

-- First sentence of a paragraph, ignoring dots inside code spans or mid-token.
local function firstSentence(paragraph: string): string
	local text = string.gsub(paragraph, "%s+", " ")
	text = string.match(text, "^%s*(.-)%s*$") or ""
	if text == "" then
		return ""
	end
	local inCode = false
	local i = 1
	local len = #text
	while i <= len do
		local ch = string.sub(text, i, i)
		if ch == "`" then
			inCode = not inCode
		elseif not inCode and (ch == "." or ch == "!" or ch == "?") then
			local endAt = i
			while endAt < len and isClosingPunct(string.sub(text, endAt + 1, endAt + 1)) do
				endAt += 1
			end
			if endAt == len then
				return string.sub(text, 1, endAt)
			end
			local after = string.sub(text, endAt + 1, endAt + 1)
			if string.match(after, "%s") ~= nil and not (ch == "." and isAbbreviation(text, i)) then
				return string.sub(text, 1, endAt)
			end
		end
		i += 1
	end
	return text
end

-- Reads the first sentence of the first paragraph of a pack's README, or nil.
function catalog.summary(packDir: string): string?
	if not runtime.isDir(packDir) then
		return nil
	end
	local readmeName: string? = nil
	local entries = runtime.listDir(packDir)
	table.sort(entries)
	for _, name in entries do
		if string.lower(name) == "readme.md" and runtime.isFile(`{packDir}/{name}`) then
			readmeName = name
			break
		end
	end
	if not readmeName then
		return nil
	end
	local page = markdown.parse(runtime.readFile(`{packDir}/{readmeName}`))
	for _, block in page.blocks do
		if block.kind == "paragraph" then
			local sentence = firstSentence(block.text)
			if sentence ~= "" then
				return sentence
			end
		end
	end
	return nil
end

-- Reads the catalog socket list from a pack JSON schema plus guides.
function catalog.sockets(packSchemaPath: string): ({ schema.CatalogSocket }?, { string })
	local ok, decoded, err = readJsonFile(packSchemaPath)
	if not ok then
		return nil, { err or `could not read {packSchemaPath}` }
	end
	if typeof(decoded) ~= "table" or typeof((decoded :: any).properties) ~= "table" then
		return nil, { `{packSchemaPath}: expected a schema object with properties` }
	end
	local props = (decoded :: { [string]: any }).properties :: { [string]: any }
	local out: { schema.CatalogSocket } = {}
	local seen: { [string]: boolean } = {}
	for _, name in sortedKeys(props) do
		if not NON_SOCKET_PROPERTIES[name] then
			local def = props[name]
			local desc = if typeof(def) == "table" and typeof(def.description) == "string" then def.description else ""
			table.insert(out, { id = name, description = desc })
			seen[name] = true
		end
	end
	if not seen.guides then
		table.insert(out, { id = "guides", description = catalog.GUIDES_DESCRIPTION })
	end
	table.sort(out, function(a: schema.CatalogSocket, b: schema.CatalogSocket): boolean
		return a.id < b.id
	end)
	return runtime.jsonArray(out), {}
end

type Discovered = {
	dir: string,
	origin: schema.CatalogOrigin,
	manifest: { [string]: any },
}

local function findExtendedDir(
	packDir: string,
	extId: string,
	extVersion: string,
	bundledDir: string?,
	targetLimenDir: string?,
	byId: { [string]: { Discovered } }
): string?
	local sibling = `{schema.locate.parentDir(packDir)}/{extId}`
	if runtime.isFile(`{sibling}/pack.json`) then
		return sibling
	end
	if schema.packid.isLibraryPack(extId) then
		local bareSibling = `{schema.locate.parentDir(packDir)}/{schema.packid.bareName(extId)}`
		if runtime.isFile(`{bareSibling}/pack.json`) then
			local ok, decoded = readJsonFile(`{bareSibling}/pack.json`)
			if ok and typeof(decoded) == "table" and (decoded :: any).id == extId then
				return bareSibling
			end
		end
	end
	if targetLimenDir then
		local installed = `{schema.install.packsDir(targetLimenDir)}/{extId}`
		if runtime.isFile(`{installed}/pack.json`) then
			return installed
		end
	end
	if bundledDir and not schema.packid.isLibraryPack(extId) then
		local bundled = `{bundledDir}/{extId}`
		if runtime.isFile(`{bundled}/pack.json`) then
			return bundled
		end
	end
	local candidates = byId[extId]
	if candidates then
		for _, item in candidates do
			if item.manifest.version == extVersion then
				return item.dir
			end
		end
		if #candidates > 0 then
			return candidates[1].dir
		end
	end
	return nil
end

local function readRoleFiles(packDir: string, manifest: { [string]: any }): { { [string]: any } }
	local out: { { [string]: any } } = {}
	local roles = manifest.roles
	if typeof(roles) ~= "table" then
		return out
	end
	for _, rel in roles :: { unknown } do
		if typeof(rel) == "string" then
			local ok, decoded = readJsonFile(`{packDir}/{rel}`)
			if ok and typeof(decoded) == "table" then
				table.insert(out, decoded :: { [string]: any })
			end
		end
	end
	return out
end

-- Resolves a role's label from this pack or its extended lower layers.
local function resolveRoleLabel(
	packDir: string,
	manifest: { [string]: any },
	roleId: string,
	bundledDir: string?,
	targetLimenDir: string?,
	byId: { [string]: { Discovered } },
	visited: { [string]: boolean }
): string?
	local key = workspace.pathKey(packDir)
	if visited[key] then
		return nil
	end
	visited[key] = true
	for _, role in readRoleFiles(packDir, manifest) do
		if role.id == roleId and typeof(role.label) == "string" and role.label ~= "" then
			return role.label
		end
	end
	local extends = manifest.extends
	if typeof(extends) == "table" then
		for i = #(extends :: { unknown }), 1, -1 do
			local ref = (extends :: { unknown })[i]
			if typeof(ref) == "string" then
				local extId, extVersion = schema.packid.parseRef(ref)
				if extId and extVersion then
					local lowerDir = findExtendedDir(packDir, extId, extVersion, bundledDir, targetLimenDir, byId)
					if lowerDir then
						local ok, lowerManifest = readJsonFile(`{lowerDir}/pack.json`)
						if ok and typeof(lowerManifest) == "table" then
							local found = resolveRoleLabel(
								lowerDir,
								lowerManifest :: { [string]: any },
								roleId,
								bundledDir,
								targetLimenDir,
								byId,
								visited
							)
							if found then
								return found
							end
						end
					end
				end
			end
		end
	end
	return nil
end

local function lowerLayerHasFile(
	packDir: string,
	manifest: { [string]: any },
	relPath: string,
	bundledDir: string?,
	targetLimenDir: string?,
	byId: { [string]: { Discovered } },
	visited: { [string]: boolean }
): boolean
	local extends = manifest.extends
	if typeof(extends) ~= "table" then
		return false
	end
	for _, ref in extends :: { unknown } do
		if typeof(ref) == "string" then
			local extId, extVersion = string.match(ref, "^([^@]+)@(.+)$")
			if extId and extVersion then
				local lowerDir = findExtendedDir(packDir, extId, extVersion, bundledDir, targetLimenDir, byId)
				if lowerDir then
					local key = workspace.pathKey(lowerDir)
					if not visited[key] then
						visited[key] = true
						if runtime.isFile(`{lowerDir}/{relPath}`) then
							return true
						end
						local ok, lowerManifest = readJsonFile(`{lowerDir}/pack.json`)
						if
							ok
							and typeof(lowerManifest) == "table"
							and lowerLayerHasFile(lowerDir, lowerManifest :: { [string]: any }, relPath, bundledDir, targetLimenDir, byId, visited)
						then
							return true
						end
					end
				end
			end
		end
	end
	return false
end

local function extractDynamicItems(raw: unknown): { string }
	local items: { string } = {}
	if raw == nil then
		return items
	end
	if typeof(raw) == "table" then
		local tbl = raw :: { [unknown]: unknown }
		if next(tbl) == nil then
			return items
		end
		if tbl[1] ~= nil then
			for _, entry in tbl :: { unknown } do
				if typeof(entry) == "string" and entry ~= "" then
					table.insert(items, entry)
				elseif typeof(entry) == "table" and typeof((entry :: any).id) == "string" and (entry :: any).id ~= "" then
					table.insert(items, (entry :: any).id)
				else
					table.insert(items, tostring(entry))
				end
			end
			return items
		end
		for _, key in sortedKeys(tbl :: { [string]: any }) do
			if key ~= "" then
				table.insert(items, key)
			end
		end
		return items
	end
	if typeof(raw) == "string" and raw ~= "" then
		return { raw }
	end
	if typeof(raw) == "boolean" and raw == true then
		return { "true" }
	end
	if typeof(raw) == "number" then
		return { tostring(raw) }
	end
	return items
end

local function mapIds(raw: unknown): { string }
	if typeof(raw) ~= "table" then
		local empty: { string } = {}
		return runtime.jsonArray(empty)
	end
	return runtime.jsonArray(sortedKeys(raw :: { [string]: any }))
end

-- Resolves the base kind `<pack>/<kind>` from another pack for `kindId` declared
-- in `packDir` by reading its kind manifest and following same-pack extends.
local function localCrossPackBase(
	packDir: string,
	packId: string,
	manifestKinds: { [string]: unknown },
	kindId: string
): string?
	local visited: { [string]: boolean } = {}
	local currentId: string? = kindId
	while currentId ~= nil and not visited[currentId] do
		visited[currentId] = true
		local rel = manifestKinds[currentId]
		if typeof(rel) ~= "string" then
			return nil
		end
		local ok, decoded = readJsonFile(`{packDir}/{rel}`)
		if not ok or typeof(decoded) ~= "table" then
			return nil
		end
		local ext = (decoded :: { [string]: unknown }).extends
		if typeof(ext) ~= "string" then
			return nil
		end
		local basePack, baseId = schema.kind.parseRef(ext)
		if not basePack or not baseId then
			return nil
		end
		if basePack ~= packId then
			return `{basePack}/{baseId}`
		end
		currentId = baseId
	end
	return nil
end

-- Builds the full catalog structure in memory without writing any files.
function catalog.build(options: BuildOptions?): (schema.Catalog?, { string })
	local opts = options or ({} :: BuildOptions)
	local limenRoot = schema.locate.absolute(opts.root or ".")
	local cliRoot = schema.locate.absolute(opts.cliRoot or limenRoot)
	local displayBase = if opts.displayBase ~= nil then opts.displayBase else cliRoot
	local packSchemaPath = opts.packSchema or `{limenRoot}/schemas/pack.json`

	local sockets, socketIssues = catalog.sockets(packSchemaPath)
	if not sockets then
		return nil, socketIssues
	end

	local bundledDir: string? = nil
	if opts.bundled ~= false then
		bundledDir = if typeof(opts.bundled) == "string"
			then schema.locate.absolute(opts.bundled)
			else `{limenRoot}/packs`
	end

	local candidates: { { dir: string, origin: schema.CatalogOrigin } } = {}
	local seenDirs: { [string]: boolean } = {}
	local function addCandidate(dir: string, origin: schema.CatalogOrigin)
		local abs = schema.locate.absolute(dir)
		local key = workspace.pathKey(abs)
		if not seenDirs[key] then
			seenDirs[key] = true
			table.insert(candidates, { dir = abs, origin = origin })
		end
	end

	if bundledDir and runtime.isDir(bundledDir) then
		for _, dir in findPackDirs(bundledDir) do
			addCandidate(dir, "bundled")
		end
	end

	for _, packsDir in opts.packs or {} do
		if not runtime.isDir(packsDir) then
			return nil, { `--packs directory does not exist: {packsDir}` }
		end
		for _, dir in findPackDirs(packsDir) do
			addCandidate(dir, "packs")
		end
	end

	local targetView: schema.CatalogTarget? = nil
	local targetLimenDir: string? = nil
	local resolvedKindBasesByDir: { [string]: { [string]: string } } = {}
	local resolvedKindsByDir: { [string]: { [string]: schema.LoadedKind } } = {}
	local function recordResolvedPack(loadedPack: schema.LoadedPack, overwrite: boolean)
		for _, rec in loadedPack.declaredKinds do
			local dirKey = workspace.pathKey(rec.entry.dir)
			local kindBucket = resolvedKindsByDir[dirKey]
			if not kindBucket then
				kindBucket = {}
				resolvedKindsByDir[dirKey] = kindBucket
			end
			if overwrite or kindBucket[rec.entry.id] == nil then
				kindBucket[rec.entry.id] = rec.entry
			end
			for _, anc in rec.entry.ancestors do
				local ancPack = schema.kind.parseQualified(anc)
				if ancPack and ancPack ~= rec.entry.pack then
					local bucket = resolvedKindBasesByDir[dirKey]
					if not bucket then
						bucket = {}
						resolvedKindBasesByDir[dirKey] = bucket
					end
					if overwrite or bucket[rec.entry.id] == nil then
						bucket[rec.entry.id] = anc
					end
					break
				end
			end
		end
	end
	if opts.target then
		local targetFile = schema.locate.target(cliRoot, opts.target)
		local target, targetIssues = schema.load.target(targetFile)
		if not target then
			return nil, targetIssues
		end
		local baseRoot = if schema.locate.isSeat(targetFile)
			then limenRoot
			else (string.match(schema.locate.absolute(targetFile), "^(.*)/targets/[^/]+$") or cliRoot)
		local packOpts: schema.PackForOptions = {
			root = baseRoot,
			targetFile = targetFile,
			packs = bundledDir,
			person = opts.person,
		}
		local active, activeIssues = schema.load.activePacks(target, packOpts)
		if not active then
			return nil, activeIssues
		end
		local loaded = active.pack
		for _, activePack in active.packs do
			recordResolvedPack(activePack, true)
		end

		local limenDir = schema.locate.parentDir(schema.locate.absolute(targetFile))
		targetLimenDir = limenDir
		if string.sub(target.pack, 1, 2) == "./" then
			local localDir = schema.locate.join(limenDir, target.pack)
			if runtime.isFile(`{localDir}/pack.json`) then
				addCandidate(localDir, "target-local")
			end
		end
		local lockFile = schema.install.lockFileFor(targetFile)
		if runtime.isFile(lockFile) then
			local lock = schema.install.readLock(lockFile)
			if lock then
				local installedRoot = schema.install.packsDir(limenDir)
				for _, id in sortedKeys(lock.packs) do
					local entry = lock.packs[id]
					local instDir = `{installedRoot}/{id}`
					local tagOk = not schema.packid.isLibraryPack(id) or entry.tag == schema.packid.tagFor(id, entry.version)
					local okManifest, decodedManifest = readJsonFile(`{instDir}/pack.json`)
					if
						tagOk
						and okManifest
						and typeof(decodedManifest) == "table"
						and (decodedManifest :: any).id == entry.id
						and (decodedManifest :: any).version == entry.version
						and schema.install.hashTree(instDir) == entry.sha256
					then
						addCandidate(instDir, "target-installed")
					end
				end
			end
		end
		if (schema.locate.isSeat(targetFile) or runtime.isFile(lockFile)) and runtime.isDir(`{limenDir}/packs`) then
			for _, dir in findPackDirs(`{limenDir}/packs`) do
				addCandidate(dir, "target-local")
			end
		end

		local layers: { schema.CatalogLayer } = {}
		for _, layer in loaded.layers do
			table.insert(layers, {
				id = layer.id,
				version = layer.version,
				location = displayPath(schema.locate.absolute(layer.dir), displayBase),
				person = layer.person == true,
			})
		end
		local seats: { schema.CatalogSeat } = {}
		if target.seats then
			for _, seatKey in sortedKeys(target.seats) do
				local seat = target.seats[seatKey]
				table.insert(seats, {
					key = seatKey,
					version = seat.version,
					settings = runtime.jsonArray(sortedKeys(seat.settings)),
				})
			end
		end
		targetView = {
			id = target.id,
			file = displayPath(schema.locate.absolute(targetFile), displayBase),
			pack = target.pack,
			layers = runtime.jsonArray(layers),
			seats = runtime.jsonArray(seats),
		}
	end

	local discovered: { Discovered } = {}
	local byId: { [string]: { Discovered } } = {}
	local issues: { string } = {}
	for _, candidate in candidates do
		local ok, decoded, err = readJsonFile(`{candidate.dir}/pack.json`)
		if not ok or typeof(decoded) ~= "table" then
			table.insert(issues, err or `{candidate.dir}/pack.json: expected a JSON object`)
			continue
		end
		local manifest = decoded :: { [string]: any }
		if typeof(manifest.id) ~= "string" or manifest.id == "" or typeof(manifest.version) ~= "string" or manifest.version == "" then
			table.insert(issues, `{candidate.dir}/pack.json: id and version are required`)
			continue
		end
		local item: Discovered = {
			dir = candidate.dir,
			origin = candidate.origin,
			manifest = manifest,
		}
		table.insert(discovered, item)
		local list = byId[manifest.id]
		if not list then
			list = {}
			byId[manifest.id] = list
		end
		table.insert(list, item)
	end
	if #issues > 0 then
		return nil, issues
	end

	-- Load and resolve kinds for non-target packs so cross-pack inheritance works without --target.
	local extraLoaded: { schema.LoadedPack } = {}
	local fallbackPacksDir = bundledDir or `{limenRoot}/packs`
	for _, item in discovered do
		local dirKey = workspace.pathKey(item.dir)
		if
			resolvedKindsByDir[dirKey] == nil
			and typeof(item.manifest.kinds) == "table"
			and next(item.manifest.kinds :: { [string]: unknown }) ~= nil
		then
			local loadedExtra = schema.load.pack(item.dir, {
				person = false,
				packs = fallbackPacksDir,
				deferKinds = true,
			})
			if loadedExtra then
				table.insert(extraLoaded, loadedExtra)
			end
		end
	end
	if #extraLoaded > 0 then
		schema.load.resolveKinds(extraLoaded)
		for _, loadedExtra in extraLoaded do
			recordResolvedPack(loadedExtra, false)
		end
	end

	type KindSummary = {
		key: string?,
		hasStatus: boolean,
		hasImport: boolean,
		extends: string?,
	}
	local byKindRef: { [string]: KindSummary } = {}
	for _, bucket in resolvedKindsByDir do
		for _, entry in bucket do
			local ref = `{entry.qualified}@{entry.version}`
			if byKindRef[ref] == nil then
				byKindRef[ref] = {
					key = entry.key,
					hasStatus = entry.status ~= nil,
					hasImport = entry.import ~= nil,
					extends = entry.extends,
				}
			end
		end
	end

	local rawKindsByDir: { [string]: { [string]: schema.Kind } } = {}
	for _, item in discovered do
		local dirKey = workspace.pathKey(item.dir)
		local manifestKinds = item.manifest.kinds
		if typeof(manifestKinds) == "table" then
			local resolvedBucket = resolvedKindsByDir[dirKey]
			for _, kindId in sortedKeys(manifestKinds :: { [string]: any }) do
				if resolvedBucket == nil or resolvedBucket[kindId] == nil then
					local rel = (manifestKinds :: { [string]: unknown })[kindId]
					if typeof(rel) ~= "string" then
						table.insert(issues, `{item.dir}/pack.json: pack.kinds.{kindId}: expected a relative JSON file path`)
						continue
					end
					local kindPath = `{item.dir}/{rel}`
					local okKind, decodedKind, kindErr = readJsonFile(kindPath)
					if not okKind then
						table.insert(issues, kindErr or `could not read {kindPath}`)
						continue
					end
					local kindDef, kindProblems = schema.validate.kind(decodedKind)
					if not kindDef then
						for _, problem in kindProblems do
							table.insert(issues, `{kindPath}: {problem}`)
						end
						continue
					end
					local bucket = rawKindsByDir[dirKey]
					if not bucket then
						bucket = {}
						rawKindsByDir[dirKey] = bucket
					end
					bucket[kindId] = kindDef
					local ref = `{item.manifest.id}/{kindId}@{kindDef.version}`
					if byKindRef[ref] == nil then
						byKindRef[ref] = {
							key = kindDef.key,
							hasStatus = kindDef.status ~= nil,
							hasImport = kindDef.import ~= nil,
							extends = kindDef.extends,
						}
					end
				end
			end
		end
	end
	if #issues > 0 then
		return nil, issues
	end

	local function resolveInherited(
		extendsRef: string?,
		keyField: string?,
		keyInherited: boolean,
		hasStatus: boolean,
		statusInherited: boolean,
		hasImport: boolean,
		importInherited: boolean
	): (string?, boolean, boolean, boolean, boolean, boolean)
		local visited: { [string]: boolean } = {}
		local current = extendsRef
		while current ~= nil and not visited[current] do
			visited[current] = true
			local parent = byKindRef[current]
			if not parent then
				break
			end
			if keyField == nil and parent.key ~= nil then
				keyField = parent.key
				keyInherited = true
			end
			if not hasStatus and parent.hasStatus then
				hasStatus = true
				statusInherited = true
			end
			if not hasImport and parent.hasImport then
				hasImport = true
				importInherited = true
			end
			current = parent.extends
		end
		return keyField, keyInherited, hasStatus, statusInherited, hasImport, importInherited
	end

	type KindRow = { entry: schema.CatalogKind, location: string }
	local packs: { schema.CatalogPack } = {}
	local kindRows: { KindRow } = {}
	for _, item in discovered do
		local manifest = item.manifest
		local roleFiles = readRoleFiles(item.dir, manifest)
		local roles: { schema.CatalogRole } = {}
		local guideSet: { [string]: boolean } = {}
		local packFilesCache: { string }? = nil

		for _, role in roleFiles do
			if typeof(role.id) == "string" and role.id ~= "" then
				local label = resolveRoleLabel(item.dir, manifest, role.id, bundledDir, targetLimenDir, byId, {}) or role.id
				table.insert(roles, { id = role.id, label = label })
			end
			local reads = role.reads
			local readsPack = if typeof(reads) == "table" then (reads :: any).pack else nil
			if typeof(readsPack) == "table" then
				for _, entry in readsPack :: { unknown } do
					if typeof(entry) ~= "string" then
						continue
					end
					if string.find(entry, "[*?]") then
						if not packFilesCache then
							packFilesCache = listPackFiles(item.dir)
						end
						for _, rel in packFilesCache :: { string } do
							if isMarkdown(rel) and glob.match(entry, rel) then
								guideSet[rel] = true
							end
						end
					elseif isMarkdown(entry) then
						if
							runtime.isFile(`{item.dir}/{entry}`)
							or not lowerLayerHasFile(item.dir, manifest, entry, bundledDir, targetLimenDir, byId, {})
						then
							guideSet[entry] = true
						end
					end
				end
			end
		end

		if typeof(manifest.guides) == "table" then
			for _, entry in manifest.guides :: { unknown } do
				if typeof(entry) == "table" then
					local e = entry :: { [string]: any }
					if typeof(e.path) == "string" and e.path ~= "" then
						guideSet[e.path] = true
					end
				end
			end
		end

		local guides = runtime.jsonArray(sortedKeys(guideSet))

		local checks: { schema.CatalogCheck } = {}
		if typeof(manifest.checks) == "table" then
			for _, entry in manifest.checks :: { unknown } do
				if typeof(entry) == "table" then
					local e = entry :: { [string]: any }
					if typeof(e.id) == "string" and e.id ~= "" and typeof(e.claim) == "string" and e.claim ~= "" then
						table.insert(checks, { id = e.id, claim = e.claim })
					end
				end
			end
		end

		local extends: { string } = {}
		if typeof(manifest.extends) == "table" then
			for _, ref in manifest.extends :: { unknown } do
				if typeof(ref) == "string" then
					table.insert(extends, ref)
				end
			end
		end

		local kindIds = mapIds(manifest.kinds)
		local kindBases: { [string]: string } = {}
		local resolvedForDir = resolvedKindBasesByDir[workspace.pathKey(item.dir)]
		if typeof(manifest.kinds) == "table" then
			local manifestKinds = manifest.kinds :: { [string]: unknown }
			for _, kindId in kindIds do
				local baseKind = (if resolvedForDir then resolvedForDir[kindId] else nil)
					or localCrossPackBase(item.dir, manifest.id, manifestKinds, kindId)
				if baseKind then
					kindBases[kindId] = baseKind
				end
			end
		end

		local contributions: schema.CatalogContributions = {
			roles = runtime.jsonArray(roles),
			checks = runtime.jsonArray(checks),
			guides = guides,
			kinds = kindIds,
			launchers = mapIds(manifest.launchers),
			policies = mapIds(manifest.policies),
			templates = mapIds(manifest.templates),
			workflows = mapIds(manifest.workflows),
		}
		for _, socket in sockets do
			if not BUILTIN_SOCKETS[socket.id] then
				local extra = extractDynamicItems(manifest[socket.id])
				if #extra > 0 then
					contributions[socket.id] = runtime.jsonArray(extra)
				end
			end
		end

		local location = displayPath(item.dir, displayBase)
		local resolvedKinds = resolvedKindsByDir[workspace.pathKey(item.dir)]
		local rawKinds = rawKindsByDir[workspace.pathKey(item.dir)]
		for _, kindId in kindIds do
			local resolved = if resolvedKinds then resolvedKinds[kindId] else nil
			local kindVersion: string
			local kindExtends: string?
			local kindDescription: string?
			local keyField: string?
			local keyInherited = false
			local hasStatus = false
			local statusInherited = false
			local hasImport = false
			local importInherited = false

			if resolved then
				kindVersion = resolved.version
				kindExtends = resolved.extends
				kindDescription = resolved.kind.description
				keyField = resolved.key
				keyInherited = resolved.key ~= nil and resolved.kind.key == nil
				hasStatus = resolved.status ~= nil
				statusInherited = resolved.status ~= nil and resolved.kind.status == nil
				hasImport = resolved.import ~= nil
				importInherited = resolved.import ~= nil and resolved.kind.import == nil
				if resolved.extends ~= nil and #resolved.ancestors == 0 then
					keyField, keyInherited, hasStatus, statusInherited, hasImport, importInherited = resolveInherited(
						resolved.extends,
						keyField,
						keyInherited,
						hasStatus,
						statusInherited,
						hasImport,
						importInherited
					)
				end
			else
				local rawKind = if rawKinds then rawKinds[kindId] else nil
				if not rawKind then
					continue
				end
				kindVersion = rawKind.version
				kindExtends = rawKind.extends
				kindDescription = rawKind.description
				keyField = rawKind.key
				hasStatus = rawKind.status ~= nil
				hasImport = rawKind.import ~= nil
				if rawKind.extends ~= nil then
					keyField, keyInherited, hasStatus, statusInherited, hasImport, importInherited = resolveInherited(
						rawKind.extends,
						keyField,
						false,
						hasStatus,
						false,
						hasImport,
						false
					)
				end
			end

			local plugs: schema.CatalogKindPlugs = {}
			if hasStatus then
				plugs.status = if statusInherited then "inherited" else "declared"
			end
			if hasImport then
				plugs.import = if importInherited then "inherited" else "declared"
			end
			local kindKey: schema.CatalogKindKey? = if keyField ~= nil
				then { field = keyField, inherited = keyInherited }
				else nil
			table.insert(kindRows, {
				location = location,
				entry = {
					id = `{manifest.id}/{kindId}`,
					version = kindVersion,
					key = kindKey,
					extends = kindExtends,
					plugs = plugs,
					description = kindDescription,
				},
			})
		end

		table.insert(packs, {
			id = manifest.id,
			version = manifest.version,
			location = location,
			origin = item.origin,
			summary = catalog.summary(item.dir),
			extends = runtime.jsonArray(extends),
			contributions = contributions,
			kindBases = if next(kindBases) ~= nil then kindBases else nil,
		})
	end

	table.sort(packs, function(a: schema.CatalogPack, b: schema.CatalogPack): boolean
		if a.id ~= b.id then
			return a.id < b.id
		end
		if a.version ~= b.version then
			return a.version < b.version
		end
		return a.location < b.location
	end)

	table.sort(kindRows, function(a: KindRow, b: KindRow): boolean
		if a.entry.id ~= b.entry.id then
			return a.entry.id < b.entry.id
		end
		if a.entry.version ~= b.entry.version then
			return a.entry.version < b.entry.version
		end
		return a.location < b.location
	end)
	local kinds: { schema.CatalogKind } = {}
	for _, row in kindRows do
		table.insert(kinds, row.entry)
	end

	local activeTargetPacks: { [string]: boolean }? = nil
	if targetView then
		local set: { [string]: boolean } = {}
		for _, layer in targetView.layers do
			set[layer.id] = true
		end
		for _, seat in targetView.seats do
			local seatPack = string.match(seat.key, "^limen/(.+)$") or seat.key
			set[seatPack] = true
		end
		activeTargetPacks = set
	end

	if opts.pack then
		local query = opts.pack
		local resolvedPackId: string? = nil
		if string.sub(query, 1, 1) == "@" then
			for _, entry in packs do
				if entry.id == query then
					resolvedPackId = query
					break
				end
			end
			if not resolvedPackId then
				return nil, { `unknown pack "{query}"` }
			end
		else
			local function collectDistinct(filterSet: { [string]: boolean }?): { string }
				local seen: { [string]: boolean } = {}
				local out: { string } = {}
				for _, entry in packs do
					if (filterSet == nil or filterSet[entry.id] == true) and schema.packid.bareName(entry.id) == query then
						if not seen[entry.id] then
							seen[entry.id] = true
							table.insert(out, entry.id)
						end
					end
				end
				table.sort(out)
				return out
			end
			local matches: { string } = if activeTargetPacks ~= nil then collectDistinct(activeTargetPacks) else {}
			if #matches == 0 then
				matches = collectDistinct(nil)
			end
			if #matches == 0 then
				return nil, { `unknown pack "{query}"` }
			elseif #matches > 1 then
				return nil, { `pack "{query}" is ambiguous; candidates: {table.concat(matches, ", ")}` }
			end
			resolvedPackId = matches[1]
		end

		local filteredPacks: { schema.CatalogPack } = {}
		for _, entry in packs do
			if entry.id == resolvedPackId then
				table.insert(filteredPacks, entry)
			end
		end
		packs = filteredPacks

		local filteredKinds: { schema.CatalogKind } = {}
		for _, entry in kinds do
			local kPack = schema.kind.parseQualified(entry.id)
			if kPack == resolvedPackId then
				table.insert(filteredKinds, entry)
			end
		end
		kinds = filteredKinds
	end

	local matrix: { schema.CatalogMatrixRow } = {}
	for _, entry in packs do
		local filled: { [string]: boolean } = {}
		for _, socket in sockets do
			local items = entry.contributions[socket.id]
			filled[socket.id] = typeof(items) == "table" and #(items :: { unknown }) > 0
		end
		table.insert(matrix, {
			id = entry.id,
			version = entry.version,
			location = entry.location,
			sockets = filled,
		})
	end

	return {
		version = 1,
		sockets = sockets,
		packs = runtime.jsonArray(packs),
		kinds = runtime.jsonArray(kinds),
		matrix = runtime.jsonArray(matrix),
		target = targetView,
	},
		{}
end

local function cell(text: string): string
	local clean = string.gsub(text, "[\r\n]+", " ")
	return (string.gsub(clean, "|", "\\|"))
end

local function codeList(items: { string }): string
	local parts: { string } = {}
	for _, item in items do
		table.insert(parts, `\`{item}\``)
	end
	return table.concat(parts, ", ")
end

-- Renders the catalog as Markdown tables and pack listings.
function catalog.renderMarkdown(doc: schema.Catalog): string
	local lines: { string } = {}
	table.insert(lines, "# Pack catalog")
	table.insert(lines, "")
	table.insert(lines, "## Sockets")
	table.insert(lines, "")
	table.insert(lines, "| Socket | Description |")
	table.insert(lines, "| :--- | :--- |")
	for _, socket in doc.sockets do
		table.insert(lines, `| \`{cell(socket.id)}\` | {cell(socket.description)} |`)
	end

	table.insert(lines, "")
	table.insert(lines, "## Packs")
	if #doc.packs == 0 then
		table.insert(lines, "")
		table.insert(lines, "No packs found.")
	else
		for _, entry in doc.packs do
			table.insert(lines, "")
			table.insert(lines, `### \`{entry.id}\` {entry.version}`)
			if entry.summary then
				table.insert(lines, "")
				table.insert(lines, entry.summary)
			end
			table.insert(lines, "")
			table.insert(lines, `- Location: \`{entry.location}\` ({entry.origin})`)
			if #entry.extends > 0 then
				table.insert(lines, `- Extends: {codeList(entry.extends)}`)
			end
			local c = entry.contributions
			if #c.roles > 0 then
				local labels: { string } = {}
				for _, role in c.roles do
					table.insert(labels, role.label)
				end
				table.insert(lines, `- Roles: {table.concat(labels, ", ")}`)
			end
			if #c.checks > 0 then
				table.insert(lines, "- Checks:")
				for _, item in c.checks do
					table.insert(lines, `  - \`{item.id}\`: {item.claim}`)
				end
			end
			if #c.guides > 0 then
				table.insert(lines, `- Guides: {codeList(c.guides)}`)
			end
			if #c.kinds > 0 then
				local kindItems: { string } = {}
				local bases = entry.kindBases
				for _, kindId in c.kinds do
					local baseKind = if bases then bases[kindId] else nil
					if baseKind then
						table.insert(kindItems, `\`{kindId}\` (extends \`{baseKind}\`)`)
					else
						table.insert(kindItems, `\`{kindId}\``)
					end
				end
				table.insert(lines, `- Kinds: {table.concat(kindItems, ", ")}`)
			end
			if #c.launchers > 0 then
				table.insert(lines, `- Launchers: {codeList(c.launchers)}`)
			end
			if #c.policies > 0 then
				table.insert(lines, `- Policies: {codeList(c.policies)}`)
			end
			if #c.templates > 0 then
				table.insert(lines, `- Templates: {codeList(c.templates)}`)
			end
			if #c.workflows > 0 then
				table.insert(lines, `- Workflows: {codeList(c.workflows)}`)
			end
			for _, socket in doc.sockets do
				if not BUILTIN_SOCKETS[socket.id] then
					local extra = c[socket.id]
					if typeof(extra) == "table" and #(extra :: { string }) > 0 then
						table.insert(lines, `- {socket.id}: {codeList(extra :: { string })}`)
					end
				end
			end
		end
	end

	table.insert(lines, "")
	table.insert(lines, "## Kinds")
	table.insert(lines, "")
	if #doc.kinds == 0 then
		table.insert(lines, "No kinds found.")
	else
		table.insert(lines, "| Kind | Version | Key | Extends | Plugs | Description |")
		table.insert(lines, "| :--- | :--- | :--- | :--- | :--- | :--- |")
		for _, entry in doc.kinds do
			local keyText = ""
			if entry.key then
				keyText = `\`{cell(entry.key.field)}\``
				if entry.key.inherited then
					keyText ..= " (inherited)"
				end
			end
			local extendsText = if entry.extends then `\`{cell(entry.extends)}\`` else ""
			local plugParts: { string } = {}
			if entry.plugs.status then
				local label = "`status`"
				if entry.plugs.status == "inherited" then
					label ..= " (inherited)"
				end
				table.insert(plugParts, label)
			end
			if entry.plugs.import then
				local label = "`import`"
				if entry.plugs.import == "inherited" then
					label ..= " (inherited)"
				end
				table.insert(plugParts, label)
			end
			local plugsText = table.concat(plugParts, ", ")
			local descText = if entry.description then cell(entry.description) else ""
			table.insert(
				lines,
				`| \`{cell(entry.id)}\` | {cell(entry.version)} | {keyText} | {extendsText} | {plugsText} | {descText} |`
			)
		end
	end

	table.insert(lines, "")
	table.insert(lines, "## Matrix")
	table.insert(lines, "")
	local header = { "Pack", "Version", "Location" }
	local sep = { ":---", ":---", ":---" }
	for _, socket in doc.sockets do
		table.insert(header, cell(socket.id))
		table.insert(sep, ":---:")
	end
	table.insert(lines, "| " .. table.concat(header, " | ") .. " |")
	table.insert(lines, "| " .. table.concat(sep, " | ") .. " |")
	for _, row in doc.matrix do
		local cells = { `\`{cell(row.id)}\``, cell(row.version), `\`{cell(row.location)}\`` }
		for _, socket in doc.sockets do
			table.insert(cells, if row.sockets[socket.id] then "x" else "")
		end
		table.insert(lines, "| " .. table.concat(cells, " | ") .. " |")
	end

	if doc.target then
		local t = doc.target
		table.insert(lines, "")
		table.insert(lines, `## Target: \`{t.id}\``)
		table.insert(lines, "")
		table.insert(lines, `- Manifest: \`{t.file}\``)
		table.insert(lines, `- Pack: \`{t.pack}\``)
		table.insert(lines, "")
		table.insert(lines, "### Layers")
		table.insert(lines, "")
		table.insert(lines, "| # | Pack | Version | Kind | Location |")
		table.insert(lines, "| ---: | :--- | :--- | :--- | :--- |")
		for index, layer in t.layers do
			local kind = if layer.person then "person layer" else "pack"
			table.insert(lines, `| {index} | \`{cell(layer.id)}\` | {cell(layer.version)} | {kind} | \`{cell(layer.location)}\` |`)
		end
		table.insert(lines, "")
		table.insert(lines, "### Seats")
		table.insert(lines, "")
		if #t.seats == 0 then
			table.insert(lines, "None.")
		else
			table.insert(lines, "| Seat | Version | Settings |")
			table.insert(lines, "| :--- | :--- | :--- |")
			for _, seat in t.seats do
				local settingText = if #seat.settings > 0 then codeList(seat.settings) else ""
				table.insert(lines, `| \`{cell(seat.key)}\` | {cell(seat.version)} | {settingText} |`)
			end
		end
	end

	return table.concat(lines, "\n")
end

-- Renders the catalog as one JSON document conforming to schemas/catalog.json.
function catalog.renderJson(doc: schema.Catalog): string
	return runtime.jsonEncode(doc)
end

-- Entry point for `lune run limen catalog`.
function catalog.command(args: { string }, root: string, options: CommandOptions?): number
	local opts = options or ({} :: CommandOptions)
	local packsDirs: { string } = {}
	local targetArg: string? = nil
	local packArg: string? = nil
	local formatArg: string? = nil

	local index = 1
	while index <= #args do
		local arg = args[index]
		if arg == "--packs" then
			local value = args[index + 1]
			if not value or value == "" then
				runtime.eprint(`usage: {catalog.USAGE[1]}`)
				return 2
			end
			table.insert(packsDirs, value)
			index += 2
		elseif arg == "--target" then
			local value = args[index + 1]
			if targetArg ~= nil or not value or value == "" then
				runtime.eprint(`usage: {catalog.USAGE[1]}`)
				return 2
			end
			targetArg = value
			index += 2
		elseif arg == "--pack" then
			local value = args[index + 1]
			if packArg ~= nil or not value or value == "" then
				runtime.eprint(`usage: {catalog.USAGE[1]}`)
				return 2
			end
			packArg = value
			index += 2
		elseif arg == "--format" then
			local value = args[index + 1]
			if formatArg ~= nil or (value ~= "markdown" and value ~= "json") then
				runtime.eprint(`usage: {catalog.USAGE[1]}`)
				return 2
			end
			formatArg = value
			index += 2
		else
			runtime.eprint(`usage: {catalog.USAGE[1]}`)
			return 2
		end
	end

	local doc, issues = catalog.build({
		root = root,
		cliRoot = opts.cliRoot or root,
		packs = packsDirs,
		target = targetArg,
		pack = packArg,
	})
	if not doc then
		for _, issue in issues do
			runtime.eprint(issue)
		end
		return 1
	end

	local format = formatArg or "markdown"
	if format == "json" then
		runtime.print(catalog.renderJson(doc))
	else
		runtime.print(catalog.renderMarkdown(doc))
	end
	return 0
end

return table.freeze(catalog)
