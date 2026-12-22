--!strict
-- Installs sourced packs from git tags into `.jig/local/packs/<id>/`, records
-- their commits and file-tree hashes in `.jig/jig.lock`, and resolves
-- installed packs offline against that lock.

local locate = require("./locate")
local runtime = require("@runtime")
local types = require("./types")
local validate = require("./validate")

export type LockEntry = {
	id: string,
	version: string,
	source: string,
	commit: string,
	sha256: string,
}

export type Lock = {
	version: number,
	packs: { [string]: LockEntry },
}

export type Resolved = {
	dir: string,
	source: string,
	commit: string,
}

export type Installed = {
	id: string,
	version: string,
	source: string,
	commit: string,
	dir: string,
	sha256: string,
}

local install = {}

install.LOCK = "jig.lock"
install.LOCAL = "local"

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function makeDirs(dir: string)
	local norm = string.gsub(string.gsub(dir, "\\", "/"), "/+$", "")
	if norm == "" or runtime.isDir(norm) then
		return
	end
	local parent = string.match(norm, "^(.*)/[^/]+$")
	if parent and parent ~= "" and not string.match(parent, "^%a:$") then
		makeDirs(parent)
	end
	if not runtime.isDir(norm) then
		runtime.makeDir(norm)
	end
end

-- Compact JSON laid out with tabs for human-readable `.jig/jig.lock`.
local function pretty(compact: string): string
	local out, depth, quoted, index = {}, 0, false, 1
	local function newline()
		table.insert(out, "\n" .. string.rep("\t", depth))
	end
	while index <= #compact do
		local char = string.sub(compact, index, index)
		if quoted then
			table.insert(out, char)
			if char == "\\" then
				index += 1
				table.insert(out, string.sub(compact, index, index))
			elseif char == '"' then
				quoted = false
			end
		elseif char == '"' then
			quoted = true
			table.insert(out, char)
		elseif char == "{" or char == "[" then
			local close = if char == "{" then "}" else "]"
			if string.sub(compact, index + 1, index + 1) == close then
				table.insert(out, char .. close)
				index += 1
			else
				table.insert(out, char)
				depth += 1
				newline()
			end
		elseif char == "}" or char == "]" then
			depth -= 1
			newline()
			table.insert(out, char)
		elseif char == "," then
			table.insert(out, char)
			newline()
		elseif char == ":" then
			table.insert(out, ": ")
		else
			table.insert(out, char)
		end
		index += 1
	end
	return table.concat(out) .. "\n"
end

function install.isUrl(source: string): boolean
	return string.match(source, "^%a[%w+%.%-]*://") ~= nil or string.match(source, "^[^/\\]+@[^/\\:]+:.+") ~= nil
end

function install.normalizeSource(source: string): string
	if install.isUrl(source) then
		return source
	end
	return (string.gsub(source, "\\", "/"))
end

function install.resolveSource(source: string, baseDir: string): string
	if install.isUrl(source) then
		return source
	end
	return locate.absolute(locate.join(baseDir, source))
end

function install.jigDirFor(targetFile: string): string
	return locate.parentDir(locate.absolute(targetFile))
end

function install.targetDirFor(targetFile: string): string
	if locate.isSeat(targetFile) then
		return locate.seatRoot(targetFile)
	end
	return locate.parentDir(locate.absolute(targetFile))
end

function install.lockFileFor(targetFile: string): string
	return `{install.jigDirFor(targetFile)}/{install.LOCK}`
end

function install.packsDir(jigDir: string): string
	return `{jigDir}/{install.LOCAL}/packs`
end

function install.packsDirFor(targetFile: string): string
	return install.packsDir(install.jigDirFor(targetFile))
end

local function normLower(path: string): string
	return string.lower((string.gsub(locate.absolute(path), "/+$", "")))
end

local function pathsOverlap(a: string, b: string): boolean
	local na = normLower(a)
	local nb = normLower(b)
	return na == nb
		or string.sub(na, 1, #nb + 1) == nb .. "/"
		or string.sub(nb, 1, #na + 1) == na .. "/"
end

function install.isInsideLocal(path: string, jigDir: string): boolean
	local normPath = normLower(path)
	local normLocal = normLower(`{jigDir}/{install.LOCAL}`)
	return normPath == normLocal or string.sub(normPath, 1, #normLocal + 1) == normLocal .. "/"
end

-- Deterministic sha256 over every file under `dir` (excluding `.git`).
function install.hashTree(dir: string): string
	local files: { string } = {}
	local function walk(at: string, prefix: string)
		for _, name in runtime.listDir(at) do
			if name == ".git" then
				continue
			end
			local full = `{at}/{name}`
			local rel = if prefix == "" then name else `{prefix}/{name}`
			if runtime.isDir(full) then
				walk(full, rel)
			elseif runtime.isFile(full) then
				table.insert(files, rel)
			end
		end
	end
	if runtime.isDir(dir) then
		walk(dir, "")
	end
	table.sort(files)
	local parts: { string } = {}
	for _, rel in files do
		local fileSha = runtime.sha256(runtime.readFile(`{dir}/{rel}`))
		table.insert(parts, `{rel}\0{fileSha}\n`)
	end
	return runtime.sha256(table.concat(parts))
end

local function copyWithoutGit(from: string, to: string)
	makeDirs(to)
	for _, name in runtime.listDir(from) do
		if name == ".git" then
			continue
		end
		local src = `{from}/{name}`
		local dst = `{to}/{name}`
		if runtime.isDir(src) then
			copyWithoutGit(src, dst)
		elseif runtime.isFile(src) then
			runtime.writeFile(dst, runtime.readFile(src))
		end
	end
end

function install.readLock(lockFile: string): (Lock?, string?)
	if not runtime.isFile(lockFile) then
		return nil, `no {install.LOCK} found`
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(lockFile))
	if not ok or typeof(decoded) ~= "table" then
		return nil, `{install.LOCK} is not valid JSON`
	end
	local tbl = decoded :: { [string]: unknown }
	if tbl.version ~= 1 or typeof(tbl.packs) ~= "table" then
		return nil, `{install.LOCK} is malformed`
	end
	local packs: { [string]: LockEntry } = {}
	for key, entry in tbl.packs :: { [unknown]: unknown } do
		if typeof(key) ~= "string" or typeof(entry) ~= "table" then
			return nil, `{install.LOCK} has a malformed pack entry`
		end
		local e = entry :: { [string]: unknown }
		if
			typeof(e.id) ~= "string"
			or typeof(e.version) ~= "string"
			or typeof(e.source) ~= "string"
			or typeof(e.commit) ~= "string"
			or typeof(e.sha256) ~= "string"
		then
			return nil, `{install.LOCK} entry for {key} is missing required fields`
		end
		packs[key] = {
			id = e.id,
			version = e.version,
			source = e.source,
			commit = e.commit,
			sha256 = e.sha256,
		}
	end
	return { version = 1, packs = packs }, nil
end

-- Offline resolution for a pack `id@expectedVersion` against `target.sources`
-- and `.jig/jig.lock`. Returns (nil, nil) when `id` has no source.
function install.resolve(
	target: types.Target,
	targetFile: string?,
	id: string,
	expectedVersion: string
): (Resolved?, string?)
	local sources = target.sources
	if not sources or sources[id] == nil then
		return nil, nil
	end
	if not targetFile or targetFile == "" then
		return nil, `pack {id}@{expectedVersion} is sourced and requires a target file to resolve; run jig install <target dir>`
	end
	local targetDir = install.targetDirFor(targetFile)
	local jigDir = install.jigDirFor(targetFile)
	local lockFile = `{jigDir}/{install.LOCK}`
	local packDir = `{install.packsDir(jigDir)}/{id}`
	local legacyPackDir = `{jigDir}/packs/{id}`
	local normSource = install.normalizeSource(sources[id])

	local lock, lockErr = install.readLock(lockFile)
	if not lock then
		return nil, `pack {id}@{expectedVersion} is not installed ({lockErr}); run jig install {targetDir}`
	end
	local entry = lock.packs[id]
	if not entry then
		return nil, `pack {id}@{expectedVersion} is not installed (absent from {install.LOCK}); run jig install {targetDir}`
	end
	if entry.version ~= expectedVersion then
		return nil, `pack {id}@{expectedVersion} is installed at {entry.version}; run jig install {targetDir}`
	end
	if entry.source ~= normSource then
		return nil, `pack {id}@{expectedVersion} is installed from {entry.source}, not {normSource}; run jig install {targetDir}`
	end
	if not runtime.isFile(`{packDir}/pack.json`) then
		if runtime.isFile(`{legacyPackDir}/pack.json`) then
			return nil, `pack {id}@{expectedVersion} is in the old location ({legacyPackDir}) instead of {packDir}; run jig install {targetDir}`
		end
		return nil, `pack {id}@{expectedVersion} is not installed at {packDir}; run jig install {targetDir}`
	end
	local okManifest, decodedManifest = pcall(runtime.jsonDecode, runtime.readFile(`{packDir}/pack.json`))
	if
		not okManifest
		or typeof(decodedManifest) ~= "table"
		or (decodedManifest :: { [string]: unknown }).id ~= id
		or (decodedManifest :: { [string]: unknown }).version ~= expectedVersion
	then
		return nil, `pack {id}@{expectedVersion} at {packDir} does not match {install.LOCK}; run jig install {targetDir}`
	end
	local actualSha = install.hashTree(packDir)
	if actualSha ~= entry.sha256 then
		return nil, `pack {id}@{expectedVersion} installed files no longer match {install.LOCK}; run jig install {targetDir}`
	end
	return {
		dir = packDir,
		source = entry.source,
		commit = entry.commit,
	}, nil
end

export type RunOptions = {
	-- Bundled packs directory, defaulting to jig's own `packs/`.
	packs: string?,
}

type Wanted = {
	id: string,
	version: string,
	where: string,
	fromLocal: boolean?,
}

type LocalPackInfo = {
	dir: string,
	id: string,
	version: string,
}

local function isBundled(id: string, bundledDir: string): boolean
	return runtime.isFile(`{bundledDir}/{id}/pack.json`)
end

local function collectWanted(
	target: types.Target,
	targetFile: string,
	bundledDir: string
): ({ Wanted }?, { [string]: Wanted }?, { string }, LocalPackInfo?)
	local jigDir = install.jigDirFor(targetFile)
	if string.sub(target.pack, 1, 2) == "./" then
		local localDir = locate.normalize(locate.join(jigDir, target.pack))
		if install.isInsideLocal(localDir, jigDir) then
			return nil, nil, { `target.pack {target.pack} must not be inside .jig/local/` }, nil
		end
	end
	local sources = target.sources
	if not sources or next(sources) == nil then
		return {}, {}, {}, nil
	end
	local existingLock = install.readLock(`{jigDir}/{install.LOCK}`)
	local byId: { [string]: Wanted } = {}
	local issues: { string } = {}
	local localPack: LocalPackInfo? = nil

	local function want(id: string, version: string, where: string, fromLocal: boolean?)
		if sources[id] == nil then
			return
		end
		local existing = byId[id]
		if existing then
			if existing.version ~= version then
				table.insert(
					issues,
					`pack {id} is pinned to {existing.version} ({existing.where}) and {version} ({where})`
				)
			elseif fromLocal then
				existing.fromLocal = true
			end
			return
		end
		byId[id] = { id = id, version = version, where = where, fromLocal = fromLocal }
	end

	if string.sub(target.pack, 1, 2) == "./" then
		local dir = locate.normalize(locate.join(jigDir, target.pack))
		local manifest = `{dir}/pack.json`
		if not runtime.isFile(manifest) then
			table.insert(issues, `{manifest} does not exist`)
			return nil, nil, issues, nil
		end
		local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(manifest))
		if not ok then
			table.insert(issues, `{manifest} is not valid JSON: {decoded}`)
			return nil, nil, issues, nil
		end
		local pack, packIssues = validate.pack(decoded)
		if not pack then
			for _, problem in packIssues do
				table.insert(issues, `{manifest}: {problem}`)
			end
			return nil, nil, issues, nil
		end
		localPack = { dir = dir, id = pack.id, version = pack.version }
		local siblingRoot = locate.parentDir(dir)
		for index, ref in pack.extends do
			local id, version = string.match(ref, "^([^@]+)@(.+)$")
			if id and version then
				if id == pack.id then
					table.insert(issues, `cycle in pack extends: {pack.id}@{pack.version} -> {id}@{version}`)
				elseif sources[id] ~= nil then
					want(id, version, `pack.extends[{index}]`, true)
				elseif not isBundled(id, bundledDir) then
					local lockedBefore = existingLock ~= nil and existingLock.packs[id] ~= nil
					local hasSibling = not lockedBefore and runtime.isFile(`{siblingRoot}/{id}/pack.json`)
					if not hasSibling then
						table.insert(
							issues,
							`{pack.id}@{pack.version}: pack.extends[{index}]: extends {id}@{version}, which is not bundled and has no source in target.sources`
						)
					end
				end
			end
		end
	else
		local id, version = string.match(target.pack, "^([^@]+)@(.+)$")
		if id and version then
			if sources[id] ~= nil then
				want(id, version, "target.pack", false)
			elseif not isBundled(id, bundledDir) then
				table.insert(
					issues,
					`target.pack: {id}@{version} is not bundled and has no source in target.sources`
				)
			end
		end
	end

	if target.seats then
		local keys: { string } = {}
		for key in target.seats do
			table.insert(keys, key)
		end
		table.sort(keys)
		for _, key in keys do
			local seat = target.seats[key]
			local id = string.match(key, "^jig/(.+)$") or key
			want(id, seat.version, `target.seats[{string.format("%q", key)}]`, false)
		end
	end

	local packsRoot = install.packsDir(jigDir)
	local list: { Wanted } = {}
	for _, item in byId do
		local dest = locate.normalize(`{packsRoot}/{item.id}`)
		if localPack and pathsOverlap(dest, localPack.dir) then
			table.insert(issues, `pack {item.id} install path {dest} collides with target.pack {target.pack}`)
		else
			table.insert(list, item)
		end
	end
	if #issues > 0 then
		return nil, nil, issues, localPack
	end
	table.sort(list, function(a: Wanted, b: Wanted): boolean
		return a.id < b.id
	end)
	return list, byId, {}, localPack
end

-- Fetches every sourced pack referenced by `target` and transitively extended
-- by those packs, verifies each tag and `pack.json`, and atomically updates
-- `.jig/local/packs/<id>/` and `.jig/jig.lock`.
function install.run(target: types.Target, targetFile: string, options: RunOptions?): ({ Installed }?, { string })
	local sources = target.sources
	local jigDir = install.jigDirFor(targetFile)
	local lockFile = `{jigDir}/{install.LOCK}`
	local bundledDir = (options and options.packs) or locate.jigPacks()

	local wanted, byIdMap, collectIssues, localPack = collectWanted(target, targetFile, bundledDir)
	if not wanted or not byIdMap then
		return nil, collectIssues
	end
	if #wanted == 0 then
		if runtime.isFile(lockFile) then
			local tmp = `{lockFile}.tmp`
			runtime.writeFile(tmp, pretty(runtime.jsonEncode({ version = 1, packs = {} })))
			runtime.rename(tmp, lockFile)
		end
		return {}, {}
	end

	local sourceMap = sources :: { [string]: string }
	local byId: { [string]: Wanted } = byIdMap
	local token = string.sub(runtime.sha256(`{targetFile}:{runtime.now()}:{os.clock()}:{math.random()}`), 1, 12)
	local stageDir = `{runtime.tempDir()}/jig-install-{token}`
	makeDirs(stageDir)

	local function cleanup()
		pcall(runtime.removeDir, stageDir)
	end

	type Staged = {
		id: string,
		version: string,
		source: string,
		commit: string,
		sha256: string,
		filesDir: string,
	}

	local staged: { Staged } = {}
	local done: { [string]: boolean } = {}
	local active: { [string]: number } = {}
	local stack: { string } = {}
	local issues: { string } = {}

	local function recordCycle(id: string, version: string)
		local start = active[id]
		local parts: { string } = {}
		for idx = start, #stack do
			table.insert(parts, stack[idx])
		end
		table.insert(parts, `{id}@{version}`)
		table.insert(issues, `cycle in pack extends: {table.concat(parts, " -> ")}`)
	end

	local visit: (id: string, version: string, where: string, fromLocal: boolean) -> ()
	visit = function(id: string, version: string, where: string, fromLocal: boolean)
		if #issues > 0 then
			return
		end
		if active[id] ~= nil then
			recordCycle(id, version)
			return
		end
		local existing = byId[id]
		if existing then
			if existing.version ~= version then
				table.insert(
					issues,
					`pack {id} is pinned to {existing.version} ({existing.where}) and {version} ({where})`
				)
				return
			end
		else
			byId[id] = { id = id, version = version, where = where, fromLocal = fromLocal }
		end
		if done[id] then
			return
		end

		local dest = locate.normalize(`{install.packsDir(jigDir)}/{id}`)
		if localPack and pathsOverlap(dest, localPack.dir) then
			table.insert(issues, `pack {id} install path {dest} collides with target.pack {target.pack}`)
			return
		end

		local rawSource = sourceMap[id]
		local normSource = install.normalizeSource(rawSource)
		local cloneSource = install.resolveSource(rawSource, jigDir)
		local tag = `v{version}`
		local cloneDir = `{stageDir}/clone-{id}`

		local cloned = runtime.run("git", { "clone", "--depth", "1", "--branch", tag, cloneSource, cloneDir })
		if not cloned.ok then
			local detail = trim(cloned.stderr ~= "" and cloned.stderr or cloned.stdout)
			table.insert(issues, `pack {id}@{version}: source {normSource}, tag {tag}: git clone failed ({detail})`)
			return
		end

		local tagRef = runtime.run("git", { "-C", cloneDir, "rev-parse", "--verify", "--quiet", `refs/tags/{tag}^\{commit}` })
		if not tagRef.ok then
			table.insert(
				issues,
				`pack {id}@{version}: source {normSource}, tag {tag}: tag {tag} not found (fetched ref was not a tag)`
			)
			return
		end
		local commit = trim(tagRef.stdout)

		local manifestPath = `{cloneDir}/pack.json`
		if not runtime.isFile(manifestPath) then
			table.insert(issues, `pack {id}@{version}: source {normSource}, tag {tag}: no pack.json at repository root`)
			return
		end
		local okDecode, decoded = pcall(runtime.jsonDecode, runtime.readFile(manifestPath))
		if not okDecode then
			table.insert(
				issues,
				`pack {id}@{version}: source {normSource}, tag {tag}: pack.json is not valid JSON ({decoded})`
			)
			return
		end
		local pack, packIssues = validate.pack(decoded)
		if not pack then
			table.insert(
				issues,
				`pack {id}@{version}: source {normSource}, tag {tag}: pack.json is invalid ({table.concat(packIssues, "; ")})`
			)
			return
		end
		if pack.id ~= id or pack.version ~= version then
			table.insert(
				issues,
				`pack {id}@{version}: source {normSource}, tag {tag}: pack.json says {pack.id}@{pack.version}`
			)
			return
		end

		local filesDir = `{stageDir}/files/{id}`
		copyWithoutGit(cloneDir, filesDir)
		local treeSha = install.hashTree(filesDir)
		table.insert(staged, {
			id = id,
			version = version,
			source = normSource,
			commit = commit,
			sha256 = treeSha,
			filesDir = filesDir,
		})

		table.insert(stack, `{id}@{version}`)
		active[id] = #stack
		local chainLabel = table.concat(stack, " -> ")
		for index, ref in pack.extends do
			if #issues > 0 then
				break
			end
			local extId, extVersion = string.match(ref, "^([^@]+)@(.+)$")
			if extId and extVersion then
				local extWhere = `{chainLabel}: pack.extends[{index}]`
				if active[extId] ~= nil then
					recordCycle(extId, extVersion)
				elseif fromLocal and localPack and extId == localPack.id then
					table.insert(
						issues,
						`cycle in pack extends: {localPack.id}@{localPack.version} -> {chainLabel} -> {extId}@{extVersion}`
					)
				elseif sourceMap[extId] ~= nil then
					visit(extId, extVersion, extWhere, fromLocal)
				elseif not isBundled(extId, bundledDir) then
					table.insert(
						issues,
						`{extWhere}: extends {extId}@{extVersion}, which is not bundled and has no source in target.sources`
					)
				end
			end
		end
		active[id] = nil
		table.remove(stack)
		done[id] = true
	end

	for _, item in wanted do
		visit(item.id, item.version, item.where, item.fromLocal == true)
		if #issues > 0 then
			break
		end
	end

	if #issues > 0 then
		cleanup()
		return nil, issues
	end

	table.sort(staged, function(a: Staged, b: Staged): boolean
		return a.id < b.id
	end)

	-- Every pack fetched and verified: replace installed directories and lock.
	local packsRoot = install.packsDir(jigDir)
	makeDirs(packsRoot)
	runtime.writeFile(`{jigDir}/{install.LOCAL}/.luaurc`, locate.apiLuaurc())
	local lockPacks: { [string]: LockEntry } = {}
	local installed: { Installed } = {}

	for _, item in staged do
		local dest = `{packsRoot}/{item.id}`
		local incoming = `{packsRoot}/.{item.id}.installing`
		if runtime.isDir(incoming) then
			runtime.removeDir(incoming)
		end
		copyWithoutGit(item.filesDir, incoming)
		if runtime.isDir(dest) then
			runtime.removeDir(dest)
		end
		runtime.rename(incoming, dest)

		lockPacks[item.id] = {
			id = item.id,
			version = item.version,
			source = item.source,
			commit = item.commit,
			sha256 = item.sha256,
		}
		table.insert(installed, {
			id = item.id,
			version = item.version,
			source = item.source,
			commit = item.commit,
			dir = dest,
			sha256 = item.sha256,
		})
	end

	local lockTmp = `{lockFile}.tmp`
	runtime.writeFile(lockTmp, pretty(runtime.jsonEncode({ version = 1, packs = lockPacks })))
	runtime.rename(lockTmp, lockFile)

	-- Remove legacy `.jig/packs/<id>/` copies for locked ids, keeping the
	-- project's own pack and any folder without a matching pack.json.
	for id in lockPacks do
		local legacyDir = `{jigDir}/packs/{id}`
		if localPack and pathsOverlap(legacyDir, localPack.dir) then
			continue
		end
		local manifest = `{legacyDir}/pack.json`
		if runtime.isDir(legacyDir) and runtime.isFile(manifest) then
			local okDecode, decoded = pcall(runtime.jsonDecode, runtime.readFile(manifest))
			if okDecode and typeof(decoded) == "table" and (decoded :: { [string]: unknown }).id == id then
				runtime.removeDir(legacyDir)
			end
		end
	end

	cleanup()
	return installed, {}
end

return table.freeze(install)
