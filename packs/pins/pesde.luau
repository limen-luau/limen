--!strict
-- Pesde manifest, lockfile, and installed-package reader for the pins pack.
-- Keeps all pesde.toml/pesde.lock parsing and package-store lookup in one
-- module so readers for other package managers can sit beside it.

local runtime = require("@limen/runtime")

export type Pin = {
	alias: string,
	repo: string,
	rawRepo: string,
	rev: string,
	section: string,
	path: string?,
}

export type Manifest = {
	path: string,
	dir: string,
	environment: string?,
	pins: { Pin },
}

export type LockEntry = {
	alias: string,
	repo: string,
	rawRepo: string,
	rev: string,
	kind: string?,
	path: string?,
	treeId: string?,
	graphKey: string,
}

export type Lockfile = {
	path: string,
	entries: { LockEntry },
}

export type InstalledPackage = {
	manifestPath: string,
	peers: { Pin },
}

local DEPENDENCY_SECTIONS = { "dependencies", "dev_dependencies", "peer_dependencies" }

local ENVIRONMENT_CONTAINERS: { [string]: string } = {
	roblox = "roblox_packages",
	roblox_server = "roblox_server_packages",
	luau = "luau_packages",
	lune = "lune_packages",
}

local DEFAULT_CONTAINERS = {
	"roblox_packages",
	"roblox_server_packages",
	"luau_packages",
	"lune_packages",
}

local SKIP_DIRS: { [string]: boolean } = {
	[".pesde"] = true,
	roblox_packages = true,
	roblox_server_packages = true,
	luau_packages = true,
	lune_packages = true,
}

local pesde = {}
pesde.SKIP_DIRS = table.freeze(SKIP_DIRS)

local function trim(text: string): string
	return (string.gsub(text, "^%s*(.-)%s*$", "%1"))
end

-- Normalizes GitHub URLs and trailing .git suffixes so shorthand "owner/repo"
-- and full URL pins compare under one key.
function pesde.normalizeRepo(raw: string): string
	local value = trim(raw)
	value = string.gsub(value, "^[Hh][Tt][Tt][Pp][Ss]?://[Gg][Ii][Tt][Hh][Uu][Bb]%.[Cc][Oo][Mm]/", "") :: string
	value = string.gsub(value, "/+$", "") :: string
	value = string.gsub(value, "%.[Gg][Ii][Tt]$", "") :: string
	value = string.gsub(value, "/+$", "") :: string
	return value
end

local function splitOwnerRepo(repo: string): (string?, string?)
	local owner, name = string.match(repo, "^([^/]+)/([^/]+)$")
	if owner and name then
		return owner, name
	end
	local tailOwner, tailName = string.match(repo, "/([^/]+)/([^/]+)$")
	return tailOwner, tailName
end

local function isSafeSubpath(path: string): boolean
	if path == "" or string.sub(path, 1, 1) == "/" or string.match(path, "^%a:") ~= nil or string.find(path, "\\", 1, true) ~= nil then
		return false
	end
	for seg in string.gmatch(path, "[^/]+") do
		if seg == ".." then
			return false
		end
	end
	return true
end

local function extractSectionPins(doc: { [string]: unknown }, section: string, out: { Pin })
	local tbl = doc[section]
	if typeof(tbl) ~= "table" then
		return
	end
	local entries = tbl :: { [unknown]: unknown }
	local aliases: { string } = {}
	for key in entries do
		if typeof(key) == "string" then
			table.insert(aliases, key)
		end
	end
	table.sort(aliases)
	for _, alias in aliases do
		local entry = entries[alias]
		if typeof(entry) ~= "table" then
			continue
		end
		local spec = entry :: { [string]: unknown }
		if typeof(spec.repo) == "string" and typeof(spec.rev) == "string" then
			local rawRepo = trim(spec.repo :: string)
			local repo = pesde.normalizeRepo(rawRepo)
			local rev = trim(spec.rev :: string)
			if repo ~= "" and rev ~= "" then
				local subpath: string? = nil
				if typeof(spec.path) == "string" then
					local cleaned = trim(spec.path :: string)
					if cleaned ~= "" then
						subpath = cleaned
					end
				end
				table.insert(out, {
					alias = alias,
					repo = repo,
					rawRepo = rawRepo,
					rev = rev,
					section = section,
					path = subpath,
				})
			end
		end
	end
end

local function decodeTomlFile(absPath: string, relPath: string): ({ [string]: unknown }?, string?)
	if not runtime.isFile(absPath) then
		return nil, `{relPath}: file does not exist`
	end
	local ok, decoded = pcall(runtime.tomlDecode, runtime.readFile(absPath))
	if not ok or typeof(decoded) ~= "table" then
		return nil, `{relPath}: invalid TOML: {tostring(decoded)}`
	end
	return decoded :: { [string]: unknown }, nil
end

function pesde.readManifest(worktree: string, relPath: string): (Manifest?, string?)
	local absPath = `{worktree}/{relPath}`
	local doc, err = decodeTomlFile(absPath, relPath)
	if not doc then
		return nil, err
	end

	local env: string? = nil
	if typeof(doc.target) == "table" then
		local targetTbl = doc.target :: { [string]: unknown }
		if typeof(targetTbl.environment) == "string" and targetTbl.environment ~= "" then
			env = targetTbl.environment :: string
		end
	end

	local pins: { Pin } = {}
	for _, section in DEPENDENCY_SECTIONS do
		extractSectionPins(doc, section, pins)
	end

	local dir = string.match(relPath, "^(.*)/[^/]+$") or ""
	return {
		path = relPath,
		dir = dir,
		environment = env,
		pins = pins,
	}, nil
end

local function isGraphNode(tbl: { [string]: unknown }): boolean
	return tbl.direct ~= nil
		or tbl.pkg_ref ~= nil
		or tbl.dependencies ~= nil
		or tbl.target ~= nil
		or tbl.ty ~= nil
		or tbl.resolved_ty ~= nil
end

local function extractLockNode(
	lockRelPath: string,
	graphKey: string,
	node: { [string]: unknown },
	entries: { LockEntry },
	errors: { string }
)
	local rawDirect = node.direct
	if rawDirect == nil then
		return
	end
	if typeof(rawDirect) ~= "table" then
		table.insert(
			errors,
			`{lockRelPath}: unsupported direct entry format for "{graphKey}" (expected [alias, specifier, kind] array)`
		)
		return
	end
	local direct = rawDirect :: { [unknown]: unknown }
	if
		typeof(direct[1]) ~= "string"
		or typeof(direct[2]) ~= "table"
		or (direct[3] ~= nil and typeof(direct[3]) ~= "string")
	then
		table.insert(
			errors,
			`{lockRelPath}: unsupported direct entry format for "{graphKey}" (expected [alias, specifier, kind] array)`
		)
		return
	end

	local alias = trim(direct[1] :: string)
	if alias == "" then
		table.insert(errors, `{lockRelPath}: empty alias in direct entry for "{graphKey}"`)
		return
	end

	local spec = direct[2] :: { [string]: unknown }
	local pkgRef = if typeof(node.pkg_ref) == "table" then node.pkg_ref :: { [string]: unknown } else nil
	local refTy = if pkgRef and typeof(pkgRef.ref_ty) == "string" then pkgRef.ref_ty :: string else nil
	local isGit = refTy == "git" or spec.repo ~= nil or spec.rev ~= nil
	if not isGit then
		return
	end

	if typeof(spec.repo) ~= "string" or typeof(spec.rev) ~= "string" then
		table.insert(
			errors,
			`{lockRelPath}: direct git entry "{alias}" ("{graphKey}") is missing string repo or rev`
		)
		return
	end
	local rawRepo = trim(spec.repo :: string)
	local repo = pesde.normalizeRepo(rawRepo)
	local rev = trim(spec.rev :: string)
	if repo == "" or rev == "" then
		table.insert(
			errors,
			`{lockRelPath}: direct git entry "{alias}" ("{graphKey}") has empty repo or rev`
		)
		return
	end

	local kind: string? = if typeof(direct[3]) == "string" and direct[3] ~= "" then direct[3] :: string else nil
	local subpath: string? = nil
	if typeof(spec.path) == "string" then
		local cleaned = trim(spec.path :: string)
		if cleaned ~= "" then
			subpath = cleaned
		end
	end
	local treeId: string? = nil
	if pkgRef and typeof(pkgRef.tree_id) == "string" then
		local cleaned = trim(pkgRef.tree_id :: string)
		if cleaned ~= "" then
			treeId = cleaned
		end
	end

	table.insert(entries, {
		alias = alias,
		repo = repo,
		rawRepo = rawRepo,
		rev = rev,
		kind = kind,
		path = subpath,
		treeId = treeId,
		graphKey = graphKey,
	})
end

-- Reads direct git dependency pins from the pesde.lock beside a manifest.
-- Returns (nil, {}) when no pesde.lock exists.
function pesde.readLock(worktree: string, manifest: Manifest): (Lockfile?, { string })
	local lockRelPath = if manifest.dir == "" then "pesde.lock" else `{manifest.dir}/pesde.lock`
	local lockAbsPath = `{worktree}/{lockRelPath}`
	if not runtime.isFile(lockAbsPath) then
		return nil, {}
	end

	local doc, err = decodeTomlFile(lockAbsPath, lockRelPath)
	if not doc then
		return nil, { err or `{lockRelPath}: failed to read lockfile` }
	end

	if doc.graph == nil then
		if
			doc.importers ~= nil
			or doc.packages ~= nil
			or (
				doc.name == nil
				and doc.version == nil
				and doc.target == nil
				and doc.overrides == nil
				and doc.workspace == nil
				and doc.format == nil
			)
		then
			return nil, { `{lockRelPath}: unsupported lockfile format (missing [graph] table)` }
		end
		return {
			path = lockRelPath,
			entries = {},
		}, {}
	end

	if typeof(doc.graph) ~= "table" then
		return nil, { `{lockRelPath}: expected [graph] to be a TOML table` }
	end

	local graph = doc.graph :: { [unknown]: unknown }
	local errors: { string } = {}
	local keys: { string } = {}
	for k in graph do
		if typeof(k) ~= "string" then
			table.insert(errors, `{lockRelPath}: expected [graph] to be a table keyed by package identifiers`)
			return nil, errors
		end
		table.insert(keys, k)
	end
	table.sort(keys)

	local entries: { LockEntry } = {}
	for _, graphKey in keys do
		local rawNode = graph[graphKey]
		if typeof(rawNode) ~= "table" then
			table.insert(errors, `{lockRelPath}: graph["{graphKey}"] is not a table`)
			continue
		end
		local node = rawNode :: { [string]: unknown }
		if isGraphNode(node) then
			extractLockNode(lockRelPath, graphKey, node, entries, errors)
			continue
		end
		if next(node) == nil then
			continue
		end

		local subKeys: { string } = {}
		local allTables = true
		local anyNode = false
		for subK, subV in node do
			if typeof(subK) ~= "string" or typeof(subV) ~= "table" then
				allTables = false
				break
			end
			table.insert(subKeys, subK)
			if isGraphNode(subV :: { [string]: unknown }) then
				anyNode = true
			end
		end

		if allTables and anyNode then
			table.sort(subKeys)
			for _, subK in subKeys do
				extractLockNode(lockRelPath, `{graphKey}/{subK}`, node[subK] :: { [string]: unknown }, entries, errors)
			end
		else
			table.insert(errors, `{lockRelPath}: unrecognized graph entry format for "{graphKey}"`)
		end
	end

	if #errors > 0 then
		return nil, errors
	end

	table.sort(entries, function(a: LockEntry, b: LockEntry): boolean
		if a.alias ~= b.alias then
			return a.alias < b.alias
		end
		if a.repo ~= b.repo then
			return a.repo < b.repo
		end
		if a.rev ~= b.rev then
			return a.rev < b.rev
		end
		return a.graphKey < b.graphKey
	end)

	return {
		path = lockRelPath,
		entries = entries,
	}, {}
end

local function containersFor(environment: string?): { string }
	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	if environment then
		local primary = ENVIRONMENT_CONTAINERS[environment]
		if primary then
			seen[primary] = true
			table.insert(out, primary)
		end
	end
	for _, name in DEFAULT_CONTAINERS do
		if not seen[name] then
			seen[name] = true
			table.insert(out, name)
		end
	end
	return out
end

local function isSafeSegment(seg: string): boolean
	return seg ~= "" and seg ~= "." and seg ~= ".." and string.find(seg, "/", 1, true) == nil and string.find(seg, "\\", 1, true) == nil
end

-- Parses segments below `.pesde` from a pesde linker module (string require or
-- Roblox instance bracket chain).
local function parseLinkerSegments(text: string): { string }?
	local strPath = string.match(text, '["\']%.?%.?/?%.pesde/([^"\']+)["\']')
	if strPath then
		local segments: { string } = {}
		for seg in string.gmatch(strPath, "[^/]+") do
			if not isSafeSegment(seg) then
				return nil
			end
			table.insert(segments, seg)
		end
		if #segments > 0 then
			return segments
		end
	end

	local _, after = string.find(text, '%[%s*["\']%.pesde["\']%s*%]')
	if not after then
		return nil
	end
	local segments: { string } = {}
	local pos = after + 1
	while pos <= #text do
		local s, e, quoted = string.find(text, '^%[%s*"([^"]+)"%s*%]', pos)
		if not s then
			s, e, quoted = string.find(text, "^%[%s*'([^']+)'%s*%]", pos)
		end
		if s and e and quoted then
			if not isSafeSegment(quoted) then
				return nil
			end
			table.insert(segments, quoted)
			pos = e + 1
			continue
		end
		local ds, de, ident = string.find(text, "^%.([%a_][%w_]*)", pos)
		if ds and de and ident then
			table.insert(segments, ident)
			pos = de + 1
			continue
		end
		break
	end
	if #segments > 0 then
		return segments
	end
	return nil
end

local function findViaLinker(containerAbs: string, containerRel: string, storeAbs: string, pin: Pin): (string?, string?)
	local linkCandidates = {
		`{containerAbs}/{pin.alias}.luau`,
		`{containerAbs}/{pin.alias}/init.luau`,
	}
	for _, linkFile in linkCandidates do
		if not runtime.isFile(linkFile) then
			continue
		end
		local segments = parseLinkerSegments(runtime.readFile(linkFile))
		if not segments then
			continue
		end
		for depth = #segments, 1, -1 do
			local sub = table.concat(segments, "/", 1, depth)
			local dirAbs = `{storeAbs}/{sub}`
			if pin.path and isSafeSubpath(pin.path) then
				local subToml = `{dirAbs}/{pin.path}/pesde.toml`
				if runtime.isFile(subToml) then
					return subToml, `{containerRel}/.pesde/{sub}/{pin.path}/pesde.toml`
				end
			end
			local tomlAbs = `{dirAbs}/pesde.toml`
			if runtime.isFile(tomlAbs) then
				return tomlAbs, `{containerRel}/.pesde/{sub}/pesde.toml`
			end
		end
	end
	return nil, nil
end

local function findDirectInStore(containerRel: string, storeAbs: string, pin: Pin): (string?, string?)
	local owner, repoName = splitOwnerRepo(pin.repo)
	local candidates: { string } = {}
	if owner and repoName then
		table.insert(candidates, `{owner}+{repoName}/{pin.rev}/{repoName}`)
		table.insert(candidates, `{owner}+{repoName}/{pin.rev}/{pin.alias}`)
		table.insert(candidates, `{owner}+{repoName}/{pin.rev}`)
		table.insert(candidates, `{owner}_{repoName}/{pin.rev}/{repoName}`)
		table.insert(candidates, `{owner}_{repoName}/{pin.rev}`)
	end
	table.insert(candidates, pin.alias)

	for _, relDir in candidates do
		if pin.path and isSafeSubpath(pin.path) then
			local subToml = `{storeAbs}/{relDir}/{pin.path}/pesde.toml`
			if runtime.isFile(subToml) then
				return subToml, `{containerRel}/.pesde/{relDir}/{pin.path}/pesde.toml`
			end
		end
		local tomlAbs = `{storeAbs}/{relDir}/pesde.toml`
		if runtime.isFile(tomlAbs) then
			return tomlAbs, `{containerRel}/.pesde/{relDir}/pesde.toml`
		end
	end
	return nil, nil
end

local function collectStoreManifests(storeAbs: string, relDir: string, depth: number, out: { string })
	if depth > 4 then
		return
	end
	local currentAbs = if relDir == "" then storeAbs else `{storeAbs}/{relDir}`
	if relDir ~= "" and runtime.isFile(`{currentAbs}/pesde.toml`) then
		table.insert(out, relDir)
		return
	end
	if depth == 4 then
		return
	end
	local ok, entries = pcall(runtime.listDir, currentAbs)
	if not ok then
		return
	end
	table.sort(entries)
	for _, entry in entries do
		if entry == ".git" or SKIP_DIRS[entry] then
			continue
		end
		local childAbs = `{currentAbs}/{entry}`
		if runtime.isDir(childAbs) then
			local childRel = if relDir == "" then entry else `{relDir}/{entry}`
			collectStoreManifests(storeAbs, childRel, depth + 1, out)
		end
	end
end

local function segmentMatchesRev(seg: string, rev: string): boolean
	local a = string.lower(seg)
	local b = string.lower(rev)
	if a == b then
		return true
	end
	if #b >= 7 and string.sub(a, 1, #b) == b then
		return true
	end
	if #a >= 7 and string.sub(b, 1, #a) == a then
		return true
	end
	return false
end

local function looksLikeCommitHash(seg: string): boolean
	return #seg >= 7 and string.match(seg, "^[0-9a-fA-F]+$") ~= nil
end

local function scanStore(containerRel: string, storeAbs: string, pin: Pin): (string?, string?)
	local dirs: { string } = {}
	collectStoreManifests(storeAbs, "", 0, dirs)
	if #dirs == 0 then
		return nil, nil
	end
	local owner, repoName = splitOwnerRepo(pin.repo)
	local lowerPlus = if owner and repoName then string.lower(`{owner}+{repoName}`) else nil
	local lowerUnder = if owner and repoName then string.lower(`{owner}_{repoName}`) else nil
	local lowerRepo = string.lower(pin.repo)
	local lowerAlias = string.lower(pin.alias)
	local lowerRepoName = if repoName then string.lower(repoName) else nil

	local bestScore = 0
	local bestDir: string? = nil

	for _, relDir in dirs do
		local segments: { string } = {}
		for seg in string.gmatch(relDir, "[^/]+") do
			table.insert(segments, seg)
		end
		local hasOwnerRepo = false
		local hasRev = false
		local hasOtherRev = false
		for _, seg in segments do
			local lowerSeg = string.lower(seg)
			if (lowerPlus and lowerSeg == lowerPlus) or (lowerUnder and lowerSeg == lowerUnder) then
				hasOwnerRepo = true
			end
			if segmentMatchesRev(seg, pin.rev) then
				hasRev = true
			elseif looksLikeCommitHash(seg) then
				hasOtherRev = true
			end
		end
		if hasOtherRev and not hasRev then
			continue
		end
		local leaf = string.lower(segments[#segments] or "")

		local nameMatchesRepo = false
		local nameLeafMatches = false
		local tomlAbs = `{storeAbs}/{relDir}/pesde.toml`
		local ok, decoded = pcall(runtime.tomlDecode, runtime.readFile(tomlAbs))
		if ok and typeof(decoded) == "table" then
			local pkgName = (decoded :: { [string]: unknown }).name
			if typeof(pkgName) == "string" then
				local lowerPkg = string.lower(pkgName)
				if lowerPkg == lowerRepo then
					nameMatchesRepo = true
				end
				local pkgLeaf = string.match(lowerPkg, "/([^/]+)$")
				if pkgLeaf and (pkgLeaf == lowerAlias or (lowerRepoName ~= nil and pkgLeaf == lowerRepoName)) then
					nameLeafMatches = true
				end
			end
		end

		local score = 0
		if (hasOwnerRepo or nameMatchesRepo) and hasRev then
			score = 4
		elseif hasOwnerRepo or nameMatchesRepo then
			score = 3
		elseif hasRev and (leaf == lowerAlias or (lowerRepoName ~= nil and leaf == lowerRepoName) or nameLeafMatches) then
			score = 2
		end

		if score > bestScore then
			bestScore = score
			bestDir = relDir
		end
	end

	if bestDir then
		return `{storeAbs}/{bestDir}/pesde.toml`, `{containerRel}/.pesde/{bestDir}/pesde.toml`
	end
	return nil, nil
end

-- Finds an installed package's own pesde.toml beside the consumer manifest and
-- returns its rev-pinned [peer_dependencies]. Returns (nil, nil) when not installed.
function pesde.readInstalledPeers(worktree: string, manifest: Manifest, pin: Pin): (InstalledPackage?, string?)
	local manifestAbs = if manifest.dir == "" then worktree else `{worktree}/{manifest.dir}`
	local relPrefix = if manifest.dir == "" then "" else `{manifest.dir}/`

	local foundAbs: string? = nil
	local foundRel: string? = nil

	for _, container in containersFor(manifest.environment) do
		local containerAbs = `{manifestAbs}/{container}`
		local storeAbs = `{containerAbs}/.pesde`
		if not runtime.isDir(storeAbs) then
			continue
		end
		local containerRel = `{relPrefix}{container}`
		foundAbs, foundRel = findViaLinker(containerAbs, containerRel, storeAbs, pin)
		if foundAbs then
			break
		end
		foundAbs, foundRel = findDirectInStore(containerRel, storeAbs, pin)
		if foundAbs then
			break
		end
		foundAbs, foundRel = scanStore(containerRel, storeAbs, pin)
		if foundAbs then
			break
		end
	end

	if not foundAbs or not foundRel then
		return nil, nil
	end
	local absPath = foundAbs :: string
	local relPath = foundRel :: string

	local doc, err = decodeTomlFile(absPath, relPath)
	if not doc then
		return nil, err
	end
	local peers: { Pin } = {}
	extractSectionPins(doc, "peer_dependencies", peers)
	return {
		manifestPath = relPath,
		peers = peers,
	}, nil
end

return table.freeze(pesde)
