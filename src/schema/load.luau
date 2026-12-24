--!strict
-- Reads a pack directory, or a target file, from disk and validates it whole.
-- Issues name the file and then the field, like
-- `roles/technical-writer.json: role.reads.targets.example[2]: ...`; an issue in a
-- layer below the pack begins with that layer's id.
--
-- A pack is composed from the packs it extends, lowest first: each `extends`
-- entry is found beside the pack, as `../<id>`, at the version it names, and
-- is composed with whatever it extends in turn. Then each layer is laid over
-- the ones below it, by id:
--
--   roles          a role of an id a lower layer has is laid over that role
--                  as a JSON merge patch; the composed role must be whole
--   policies       rule by rule: a rule naming a `check` adds or replaces the
--                  rule of its id, one without patches it, and patching an id
--                  no lower layer has is an error
--   templates, workflows
--                  a later layer's of the same name wins
--
-- A layer may also take out what a lower layer has, by id, as Kustomize's
-- `$patch: delete` does and as JSON Patch's `remove` refuses a path that is
-- not there: pack.json's `remove` names roles, and a policy's `remove` names
-- rules. An id no lower layer has is an issue, and so is one the same layer
-- both removes and gives.
--
-- A person's layer, when there is one (see person.luau), is laid directly
-- over `base`, the framework's defaults, or lowest when the pack does not
-- extend base. It extends nothing itself: it is one layer, the same under
-- every product.
--
-- A layer that cannot be found is an issue, and the rest is composed without
-- it, so whatever depended on it is named too.

local checker = require("./checker")
local compat = require("./compat")
local install = require("./install")
local kindMod = require("./kind")
local locate = require("./locate")
local merge = require("./merge")
local packid = require("./packid")
local person = require("./person")
local plugs = require("./plugs")
local runtime = require("@runtime")
local types = require("./types")
local validate = require("./validate")

export type Issues = validate.Issues

-- One pack of a composition: its id, version and directory, whether it is the
-- person's layer, and its git source and commit when installed from a source.
export type Layer = {
	id: string,
	version: string,
	dir: string,
	person: boolean?,
	source: string?,
	commit: string?,
}

-- One file from a pack layer: the layer's id and version, the file's path
-- relative to that layer's folder, the sha256 of the bytes read, and its git
-- source and commit when installed from a source.
export type FileOrigin = {
	pack: string,
	version: string,
	file: string,
	sha256: string,
	source: string?,
	commit: string?,
}

-- Where a composed role came from: the highest layer that gave or patched it,
-- plus every contributing layer in composition order, lowest first.
export type RoleOrigin = {
	pack: string,
	version: string,
	file: string,
	sha256: string,
	source: string?,
	commit: string?,
	layers: { FileOrigin },
}

-- One guide declared by a pack layer, with the layer's id, version, directory,
-- pack-relative file path, bytes read, sha256, and source/commit when installed.
export type LoadedGuide = {
	id: string,
	path: string,
	claim: string,
	text: string,
	dir: string,
	pack: string,
	version: string,
	file: string,
	sha256: string,
	source: string?,
	commit: string?,
}

-- One check declared by a pack layer, with the layer's id, version, directory
-- (so `{pack}` resolves to where its files live), file below that folder,
-- sha256 of the bytes read, and its source and commit when installed.
export type LoadedCheck = {
	id: string,
	claim: string,
	run: { string },
	dir: string,
	pack: string,
	version: string,
	file: string,
	sha256: string,
	source: string?,
	commit: string?,
}

-- Status plug command bound to the pack layer that declared it so `{pack}`
-- resolves to that pack's folder even when inherited by a specialized kind.
export type LoadedStatusPlug = {
	run: { string },
	dir: string,
	pack: string,
}

-- Import plug command bound to the pack layer that declared it so `{pack}`
-- resolves to that pack's folder even when inherited by a specialized kind.
export type LoadedImportPlug = {
	run: { string },
	dir: string,
	pack: string,
}

-- One document kind declared by a pack layer, composed across layers and
-- checked against any base kind it extends.
export type LoadedKind = {
	id: string,
	pack: string,
	qualified: string,
	version: string,
	extends: string?,
	ancestors: { string },
	key: string?,
	references: { [string]: types.KindReference },
	status: LoadedStatusPlug?,
	import: LoadedImportPlug?,
	kind: types.Kind,
	dir: string,
	origin: FileOrigin,
}

-- One declared kind record before or after specialization resolution.
export type DeclaredKind = {
	entry: LoadedKind,
	label: string,
}

export type LoadedPack = {
	-- The pack itself, the top layer, as its pack.json says.
	pack: types.Pack,
	-- Every layer, lowest first, the pack itself last.
	layers: { Layer },
	-- The person's layer, when one was composed in.
	person: Layer?,
	roles: { types.Role },
	-- Where each role came from, by role id.
	roleOrigins: { [string]: RoleOrigin },
	-- Each policy, by kind, composed.
	policies: { [string]: types.ComposedPolicy },
	-- Each template's file, by name.
	templates: { [string]: string },
	-- Each workflow override's file, by the id of the workflow it overrides.
	workflows: { [string]: string },
	-- Each launcher, by id, validated.
	launchers: { [string]: types.Launcher },
	-- Where each launcher came from, by launcher id.
	launcherOrigins: { [string]: FileOrigin },
	-- Each document kind, by id, validated and composed.
	kinds: { [string]: LoadedKind },
	-- Where each document kind came from, by kind id.
	kindOrigins: { [string]: FileOrigin },
	-- Every document kind declared across all layers of this pack, for cross-pack resolution.
	declaredKinds: { DeclaredKind },
	-- Each guide declared by the pack, in order.
	guides: { LoadedGuide },
	-- Each check declared by the pack, in order.
	checks: { LoadedCheck },
}

local load = {}

-- `label` begins every issue about the file: where it is named, and as what.
-- Reads the file once and returns the sha256 of the decoded bytes.
local function readJson(file: string, label: string, issues: Issues): (boolean, unknown, string?)
	if not runtime.isFile(file) then
		table.insert(issues, `{label} does not exist`)
		return false, nil, nil
	end
	local bytes = runtime.readFile(file)
	local ok, decoded = pcall(runtime.jsonDecode, bytes)
	if not ok then
		table.insert(issues, `{label} is not valid JSON: {decoded}`)
		return false, nil, nil
	end
	return true, decoded, runtime.sha256(bytes)
end

-- A layer read: its pack.json, validated, its manifest hash, and where issues about it begin.
type Read = { layer: Layer, pack: types.Pack, prefix: string, sha256: string }

local function parentOf(dir: string): string
	local normalized = string.gsub(dir, "\\", "/")
	return string.match(normalized, "^(.*)/[^/]+/?$") or "."
end

type LayerOrigin = { source: string, commit: string }
type SourcedResolver = (id: string, version: string) -> (install.Resolved?, string?)

-- Every layer of the pack at `dir`, lowest first, each once. `chain` holds
-- the packs being read, so a pack that extends itself is caught. When
-- `packsDir` is given, an `extends` entry not beside the pack itself is looked
-- up there (such as limen's own `packs/` for a project-local pack).
local function layersOf(
	dir: string,
	prefix: string,
	chain: { [string]: boolean },
	out: { Read },
	seen: { [string]: boolean },
	issues: Issues,
	packsDir: string?,
	resolve: SourcedResolver?,
	origin: LayerOrigin?
): (boolean, boolean?)
	local ok, decoded, sha = readJson(dir .. "/pack.json", `{prefix}{dir}/pack.json`, issues)
	if not ok then
		return false, false
	end
	local pack, packIssues = validate.pack(decoded)
	for _, problem in packIssues do
		table.insert(issues, `{prefix}pack.json: {problem}`)
	end
	if not pack then
		return false, false
	end
	if pack.requires and pack.requires.limen then
		if not compat.satisfies(compat.API_VERSION, pack.requires.limen) then
			table.insert(
				issues,
				`{prefix}pack.json: pack.requires.limen: pack {pack.id}@{pack.version} requires limen API {pack.requires.limen}, but the running API version is {compat.API_VERSION}`
			)
			return false, false
		end
	end
	chain[pack.id] = true
	for index, ref in pack.extends do
		local id, version = packid.parseRef(ref)
		local sourced: install.Resolved? = nil
		if resolve and id and version then
			local resolved, resolveErr = resolve(id, version)
			if resolveErr then
				table.insert(issues, resolveErr)
				chain[pack.id] = nil
				return false, true
			end
			sourced = resolved
		end
		local below: string
		local childOrigin: LayerOrigin? = nil
		if sourced then
			below = sourced.dir
			childOrigin = { source = sourced.source, commit = sourced.commit }
		elseif origin then
			below = if packsDir then `{packsDir}/{id}` else `packs/{id}`
		elseif id and packid.isLibraryPack(id) then
			local bare = packid.bareName(id)
			local sibling = `{parentOf(dir)}/{bare}`
			below = if runtime.isFile(`{sibling}/pack.json`) then sibling else `{parentOf(dir)}/{id}`
		else
			below = `{parentOf(dir)}/{id}`
			local fallback = if packsDir then `{packsDir}/{id}` else nil
			if not runtime.isFile(`{below}/pack.json`) and fallback and runtime.isFile(`{fallback}/pack.json`) then
				below = fallback
			end
		end
		local where = `{prefix}pack.json: pack.extends[{index}]: {ref}`
		if chain[id :: string] then
			table.insert(issues, `{where}: extends a pack that extends it, so the layers have no order`)
		elseif not seen[id :: string] then
			if not runtime.isFile(`{below}/pack.json`) then
				table.insert(issues, `{where}: no pack at {below}`)
			else
				local count = #out
				local childOk, abort = layersOf(below, `{id}: `, chain, out, seen, issues, packsDir, resolve, childOrigin)
				if abort then
					chain[pack.id] = nil
					return false, true
				end
				if childOk then
					local found = out[#out]
					if #out > count and (found.layer.id ~= id or found.layer.version ~= version) then
						table.insert(issues, `{where}: {below} is {found.layer.id}@{found.layer.version}`)
					end
				end
			end
		end
	end
	chain[pack.id] = nil
	if not seen[pack.id] then
		seen[pack.id] = true
		table.insert(out, {
			layer = {
				id = pack.id,
				version = pack.version,
				dir = dir,
				source = if origin then origin.source else nil,
				commit = if origin then origin.commit else nil,
			},
			pack = pack,
			prefix = prefix,
			sha256 = sha :: string,
		})
	end
	return true, false
end

local function each<T>(
	read: Read,
	paths: { string },
	field: string,
	validator: (unknown, string?) -> (T?, Issues),
	name: string,
	issues: Issues
): { { value: T, label: string, file: string, sha256: string } }
	local found = {}
	for index, path in paths do
		local label = `{read.prefix}{path}`
		local ok, decoded, sha = readJson(`{read.layer.dir}/{path}`, `{read.prefix}pack.json: pack.{field}[{index}]: {path}`, issues)
		if ok then
			local value, problems = validator(decoded, name)
			for _, problem in problems do
				table.insert(issues, `{label}: {problem}`)
			end
			if value then
				table.insert(found, { value = value, label = label, file = path, sha256 = sha :: string })
			end
		end
	end
	return found
end

-- Two entries of one layer with one id are a mistake; across layers, the later wins.
local function unique(read: Read, items: { { value: any, label: string } }, what: string, issues: Issues)
	local seen = {}
	for _, item in items do
		if seen[item.value.id] then
			table.insert(issues, `{read.prefix}pack.json: two {what} have the id {item.value.id}`)
		end
		seen[item.value.id] = true
	end
end

-- Entries by id across layers, a later one replacing an earlier, in the order
-- each id first appeared.
type ById<T> = { order: { string }, byId: { [string]: T } }

local function put<T>(into: ById<T>, id: string, value: T)
	if into.byId[id] == nil then
		table.insert(into.order, id)
	end
	into.byId[id] = value
end

local function drop<T>(from: ById<T>, id: string)
	from.byId[id] = nil
	local index = table.find(from.order, id)
	if index then
		table.remove(from.order, index)
	end
end

-- Takes out of `from` each id a layer removes, before the layer's own entries
-- are laid; `own` holds the ids the layer gives.
local function removeFrom<T>(from: ById<T>, ids: { string }?, own: { [string]: boolean }, where: string, what: string, issues: Issues)
	for index, id in ids or {} do
		if own[id] then
			table.insert(issues, `{where}[{index}]: this layer both removes and gives {what} {id}`)
		elseif from.byId[id] == nil then
			table.insert(issues, `{where}[{index}]: no lower layer has {what} {id}`)
		else
			drop(from, id)
		end
	end
end

local function idsOf(items: { { value: any, label: string } }): { [string]: boolean }
	local out = {}
	for _, item in items do
		out[item.value.id] = true
	end
	return out
end

-- One layer's policy laid over the composition below it.
local function layPolicy(composed: types.ComposedPolicy, policy: types.Policy, read: Read, file: string, sha256: string, label: string, issues: Issues)
	table.insert(composed.layers, {
		pack = read.layer.id,
		version = read.layer.version,
		source = policy.source,
		file = file,
		sha256 = sha256,
		packSource = read.layer.source,
		commit = read.layer.commit,
	})
	local own: { [string]: boolean } = {}
	for _, rule in policy.rules do
		own[rule.id] = true
	end
	for index, id in policy.remove or {} do
		local where = `{label}: policy.remove[{index}]`
		local at = nil
		for position, rule in composed.rules do
			if rule.id == id then
				at = position
			end
		end
		if own[id] then
			table.insert(issues, `{where}: this layer both removes and gives the rule {id}`)
		elseif not at then
			table.insert(issues, `{where}: no lower layer has the rule {id}`)
		else
			table.remove(composed.rules, at)
		end
	end
	local byId: { [string]: number } = {}
	for index, rule in composed.rules do
		byId[rule.id] = index
	end
	local seen: { [string]: boolean } = {}
	for index, rule in policy.rules do
		local where = `{label}: policy.rules[{index}]`
		if seen[rule.id] then
			table.insert(issues, `{where}: two rules of this layer have the id {rule.id}`)
			continue
		end
		seen[rule.id] = true
		local at = byId[rule.id]
		if rule.check then
			-- A rule that names its check is the whole rule: added, or put in place of the one below.
			if at then
				composed.rules[at] = merge.copy(rule)
			else
				table.insert(composed.rules, merge.copy(rule))
				byId[rule.id] = #composed.rules
			end
		elseif at then
			composed.rules[at] = merge.patch(composed.rules[at], rule) :: types.PolicyRule
		else
			table.insert(issues, `{where}: {rule.id} patches no rule of a lower layer; give it a check to add it`)
		end
	end
end

-- The person's layer read from `dir`, and placed among `reads`: directly
-- over base, or lowest.
local function layPerson(dir: string, reads: { Read }, issues: Issues): Layer?
	local ok, decoded, sha = readJson(`{dir}/pack.json`, `the person's layer: {dir}/pack.json`, issues)
	if not ok then
		return nil
	end
	local pack, packIssues = validate.pack(decoded)
	local prefix = `person {if pack then pack.id else dir}: `
	for _, problem in packIssues do
		table.insert(issues, `{prefix}pack.json: {problem}`)
	end
	if not pack then
		return nil
	end
	if pack.requires and pack.requires.limen then
		if not compat.satisfies(compat.API_VERSION, pack.requires.limen) then
			table.insert(
				issues,
				`{prefix}pack.json: pack.requires.limen: pack {pack.id}@{pack.version} requires limen API {pack.requires.limen}, but the running API version is {compat.API_VERSION}`
			)
			return nil
		end
	end
	if #pack.extends > 0 then
		table.insert(issues, `{prefix}pack.json: pack.extends: a person's layer extends nothing; it is laid over base wherever base is`)
		return nil
	end
	local at = 1
	for index, read in reads do
		if read.layer.id == pack.id then
			table.insert(issues, `{prefix}pack.json: pack.id: {pack.id} is a layer of the pack already`)
			return nil
		end
		if read.layer.id == "base" then
			at = index + 1
		end
	end
	local layer: Layer = { id = pack.id, version = pack.version, dir = dir, person = true }
	table.insert(reads, at, { layer = layer, pack = pack, prefix = prefix, sha256 = sha :: string })
	return layer
end

export type Options = {
	-- The person's layer: a pack directory, or false for none. Left out, the
	-- one this process chose with person.use.
	person: (string | false)?,
	-- Fallback packs directory for `extends` entries not beside the pack itself.
	packs: string?,
	-- Resolver for sourced `extends` entries declared on a target.
	resolve: SourcedResolver?,
	-- Provenance for the top layer when loaded from an installed source.
	origin: LayerOrigin?,
	-- When true, skips kind `extends` resolution so the caller can resolve kinds
	-- once every active pack on a target has been loaded.
	deferKinds: boolean?,
}

export type PackForOptions = {
	-- Explicit pack directory to use in place of `target.pack`.
	dir: string?,
	-- Context repository root holding `packs/`.
	root: string?,
	-- The target file `target` was loaded from, for resolving a `./` pack path.
	targetFile: string?,
	-- Fallback packs directory (such as limen's own `packs/`) when `root` differs.
	packs: string?,
	-- Forwarded to `load.pack`.
	person: (string | false)?,
	-- Forwarded to `load.pack`; skips cross-pack kind resolution when true.
	deferKinds: boolean?,
}

-- The file and sha256 for a pack check: the script named under `{pack}/` when
-- present in the layer's folder, else the layer's `pack.json` manifest.
local function checkOrigin(dir: string, run: { string }, manifestSha: string): (string, string)
	for _, part in run do
		local norm = string.gsub(part, "\\", "/")
		local rel = string.match(norm, "^{pack}/(.+)$")
		if rel then
			local full = `{dir}/{rel}`
			if runtime.isFile(full) then
				return rel, runtime.sha256(runtime.readFile(full))
			end
		end
	end
	return "pack.json", manifestSha
end

-- Resolves kind specialization chains and verifies narrowing across every
-- loaded pack in `packs` (the target's pack and layers plus all seated packs
-- and their layers). Fails naming both sides on inactive base packs, missing
-- versions, conflicting definitions, cycles, and widened specializations.
function load.resolveKinds(packs: { LoadedPack }): Issues
	local issues: Issues = {}
	local activePackIds: { [string]: boolean } = {}
	local declaredByRef: { [string]: DeclaredKind } = {}
	local declaredByQualified: { [string]: DeclaredKind } = {}
	local canonicalList: { DeclaredKind } = {}
	local duplicates: { [DeclaredKind]: { DeclaredKind } } = {}

	for _, loaded in packs do
		for _, layer in loaded.layers do
			activePackIds[layer.id] = true
		end
		for _, rec in loaded.declaredKinds do
			local ref = `{rec.entry.qualified}@{rec.entry.version}`
			local existing = declaredByQualified[rec.entry.qualified]
			if existing then
				if existing.entry.version ~= rec.entry.version or existing.entry.origin.sha256 ~= rec.entry.origin.sha256 then
					table.insert(
						issues,
						`conflicting definitions for kind {rec.entry.qualified}: {existing.entry.version} vs {rec.entry.version}`
					)
				else
					local list = duplicates[existing]
					if not list then
						list = {}
						duplicates[existing] = list
					end
					table.insert(list, rec)
				end
			else
				declaredByQualified[rec.entry.qualified] = rec
				declaredByRef[ref] = rec
				table.insert(canonicalList, rec)
			end
		end
	end

	-- 1 = visiting (on stack), 2 = resolved cleanly, 3 = failed or cyclic.
	local visitState: { [DeclaredKind]: number } = {}
	local stack: { DeclaredKind } = {}

	local function resolveKind(record: DeclaredKind): boolean
		local st = visitState[record]
		if st == 2 then
			return true
		end
		if st == 1 or st == 3 then
			return false
		end
		visitState[record] = 1
		table.insert(stack, record)

		local ok = true
		local ext = record.entry.extends
		if ext then
			local baseRec = declaredByRef[ext]
			if not baseRec then
				ok = false
				local basePack, baseId = kindMod.parseRef(ext)
				if basePack and not activePackIds[basePack] then
					table.insert(
						issues,
						`{record.label}: kind {record.entry.qualified}: kind.extends: {ext}: pack {basePack} is not active`
					)
				else
					local other = if basePack and baseId then declaredByQualified[`{basePack}/{baseId}`] else nil
					if other then
						table.insert(
							issues,
							`{record.label}: kind {record.entry.qualified}: kind.extends: {ext}, but {basePack}/{baseId} is at {other.entry.version}`
						)
					elseif basePack and baseId then
						table.insert(
							issues,
							`{record.label}: kind {record.entry.qualified}: kind.extends: unknown kind {ext} (active pack {basePack} declares no kind {baseId})`
						)
					else
						table.insert(issues, `{record.label}: kind {record.entry.qualified}: kind.extends: unknown kind {ext}`)
					end
				end
			elseif visitState[baseRec] == 1 then
				ok = false
				local cycleNames: { string } = {}
				local startIdx = table.find(stack, baseRec) or 1
				for i = startIdx, #stack do
					table.insert(cycleNames, stack[i].entry.qualified)
				end
				table.insert(cycleNames, baseRec.entry.qualified)
				table.insert(
					issues,
					`{record.label}: kind {record.entry.qualified}: kind.extends: {ext}: cyclic kind extension ({table.concat(cycleNames, " -> ")})`
				)
			else
				local baseOk = resolveKind(baseRec)
				if not baseOk then
					ok = false
				else
					local seenAnc: { [string]: boolean } = {}
					local ancestors: { string } = {}
					local function addAnc(name: string)
						if not seenAnc[name] then
							seenAnc[name] = true
							table.insert(ancestors, name)
						end
					end
					addAnc(baseRec.entry.qualified)
					for _, anc in baseRec.entry.ancestors do
						addAnc(anc)
					end
					record.entry.ancestors = ancestors

					local effectiveBase = table.clone(baseRec.entry.kind)
					effectiveBase.key = baseRec.entry.key
					effectiveBase.references = baseRec.entry.references
					local function isSubtype(sub: string, super: string): boolean
						if sub == super then
							return true
						end
						local rec = declaredByQualified[sub]
						if not rec then
							return false
						end
						resolveKind(rec)
						return table.find(rec.entry.ancestors, super) ~= nil
					end
					local specIssues = kindMod.checkSpecialization(effectiveBase, record.entry.kind, ext, isSubtype)
					for _, problem in specIssues do
						table.insert(issues, `{record.label}: kind {record.entry.qualified}: {problem}`)
					end
					if record.entry.key == nil then
						record.entry.key = baseRec.entry.key
					end
					local mergedRefs: { [string]: types.KindReference } = {}
					for field, ref in baseRec.entry.references do
						mergedRefs[field] = merge.copy(ref)
					end
					for field, ref in record.entry.references do
						mergedRefs[field] = merge.copy(ref)
					end
					record.entry.references = mergedRefs
					if record.entry.status == nil then
						record.entry.status = baseRec.entry.status
					end
					if record.entry.import == nil then
						record.entry.import = baseRec.entry.import
					end
				end
			end
		end

		table.remove(stack)
		visitState[record] = if ok then 2 else 3
		local dupes = duplicates[record]
		if dupes then
			for _, dupe in dupes do
				dupe.entry.ancestors = table.clone(record.entry.ancestors)
				dupe.entry.key = record.entry.key
				dupe.entry.references = merge.copy(record.entry.references)
				dupe.entry.status = record.entry.status
				dupe.entry.import = record.entry.import
			end
		end
		return ok
	end

	for _, record in canonicalList do
		resolveKind(record)
	end
	return issues
end

function load.pack(dir: string, options: Options?): (LoadedPack?, Issues)
	local issues: Issues = {}
	local reads: { Read } = {}
	if not layersOf(dir, "", {}, reads, {}, issues, options and options.packs, options and options.resolve, options and options.origin) then
		return nil, issues
	end
	local top = reads[#reads]
	local personDir: string? = nil
	if options and options.person ~= nil then
		personDir = if options.person == false then nil else options.person :: string
	else
		personDir = person.chosen()
	end
	local personLayer = if personDir then layPerson(personDir, reads, issues) else nil

	local roles: ById<{ value: { [string]: any }, label: string, origin: RoleOrigin }> = { order = {}, byId = {} }
	local policies: { [string]: types.ComposedPolicy } = {}
	local policyOrder: { string } = {}
	local templates: { [string]: string } = {}
	local workflows: { [string]: string } = {}
	local launchers: { [string]: types.Launcher } = {}
	local launcherOrigins: { [string]: FileOrigin } = {}
	local loadedKinds: ById<DeclaredKind> = { order = {}, byId = {} }
	local declaredList: { DeclaredKind } = {}
	local guides: ById<LoadedGuide> = { order = {}, byId = {} }
	local checks: ById<LoadedCheck> = { order = {}, byId = {} }

	for _, read in reads do
		local pack = read.pack
		local roleParts = each(read, pack.roles, "roles", validate.rolePart, "role", issues)
		unique(read, roleParts, "roles", issues)
		local removal: types.PackRemoval = pack.remove or {}
		local where = `{read.prefix}pack.json: pack.remove`
		removeFrom(roles, removal.roles, idsOf(roleParts), `{where}.roles`, "a role", issues)
		for _, part in roleParts do
			local below = roles.byId[part.value.id]
			local layerOrigin: FileOrigin = {
				pack = read.layer.id,
				version = read.layer.version,
				file = part.file,
				sha256 = part.sha256,
				source = read.layer.source,
				commit = read.layer.commit,
			}
			local roleLayers: { FileOrigin } = if below then table.clone(below.origin.layers) else {}
			table.insert(roleLayers, layerOrigin)
			put(roles, part.value.id, {
				value = merge.patch(if below then below.value else nil, part.value) :: any,
				label = part.label,
				origin = {
					pack = layerOrigin.pack,
					version = layerOrigin.version,
					file = layerOrigin.file,
					sha256 = layerOrigin.sha256,
					source = layerOrigin.source,
					commit = layerOrigin.commit,
					layers = roleLayers,
				},
			})
		end

		local kinds = {}
		for kind in pack.policies or {} do
			table.insert(kinds, kind)
		end
		table.sort(kinds)
		for _, kind in kinds do
			local path = (pack.policies :: { [string]: string })[kind]
			local label = `{read.prefix}{path}`
			local ok, decoded, sha = readJson(`{read.layer.dir}/{path}`, `{read.prefix}pack.json: pack.policies.{kind}: {path}`, issues)
			if ok then
				local policy, problems = validate.policy(decoded)
				for _, problem in problems do
					table.insert(issues, `{label}: {problem}`)
				end
				if policy then
					if not policies[kind] then
						policies[kind] = { kind = kind, layers = {}, rules = {} }
						table.insert(policyOrder, kind)
					end
					layPolicy(policies[kind], policy, read, path, sha :: string, label, issues)
				end
			end
		end
		for _, named in { { field = "templates", into = templates }, { field = "workflows", into = workflows } } do
			local field, into = named.field, named.into
			for name, path in ((pack :: any)[field] or {}) :: { [string]: string } do
				local file = `{read.layer.dir}/{path}`
				if not runtime.isFile(file) then
					table.insert(issues, `{read.prefix}pack.json: pack.{field}.{name}: {path} does not exist`)
				end
				into[name] = file
			end
		end
		local ids = {}
		for id in pack.launchers or {} do
			table.insert(ids, id)
		end
		table.sort(ids)
		for _, id in ids do
			local path = (pack.launchers :: { [string]: string })[id]
			local label = `{read.prefix}{path}`
			local ok, decoded, sha = readJson(`{read.layer.dir}/{path}`, `{read.prefix}pack.json: pack.launchers.{id}: {path}`, issues)
			if ok then
				local launcher, problems = validate.launcher(decoded)
				for _, problem in problems do
					table.insert(issues, `{label}: {problem}`)
				end
				if launcher and launcher.id ~= id then
					table.insert(issues, `{label}: launcher.id: is {launcher.id}, and pack.json names it {id}`)
				elseif launcher then
					if launcher.reader or launcher.report then
						local packDir = locate.absolute(read.layer.dir)
						launcher = table.clone(launcher)
						if launcher.reader then
							local readerIssues = plugs.validate("launcher", launcher.reader, "launcher.reader")
							for _, problem in readerIssues do
								table.insert(issues, `{label}: {problem}`)
							end
							if #readerIssues == 0 then
								launcher.reader = plugs.expand(launcher.reader, { pack = packDir }, "launcher", { partial = true })
							end
						end
						if launcher.report then
							local reportIssues = plugs.validate("launcher", launcher.report, "launcher.report")
							for _, problem in reportIssues do
								table.insert(issues, `{label}: {problem}`)
							end
							if #reportIssues == 0 then
								launcher.report = plugs.expand(launcher.report, { pack = packDir }, "launcher", { partial = true })
							end
						end
					end
					launchers[id] = launcher
					launcherOrigins[id] = {
						pack = read.layer.id,
						version = read.layer.version,
						file = path,
						sha256 = sha :: string,
						source = read.layer.source,
						commit = read.layer.commit,
					}
				end
			end
		end
		local kindIds: { string } = {}
		for id in pack.kinds or {} do
			table.insert(kindIds, id)
		end
		table.sort(kindIds)
		for _, id in kindIds do
			local path = (pack.kinds :: { [string]: string })[id]
			local label = `{read.prefix}{path}`
			local ok, decoded, sha = readJson(`{read.layer.dir}/{path}`, `{read.prefix}pack.json: pack.kinds.{id}: {path}`, issues)
			if ok then
				local kindDef, problems = validate.kind(decoded)
				for _, problem in problems do
					table.insert(issues, `{label}: {problem}`)
				end
				if kindDef then
					local extraProblems = kindMod.check(kindDef, "kind")
					for _, problem in extraProblems do
						table.insert(issues, `{label}: {problem}`)
					end
					if kindDef.status then
						for _, problem in plugs.validate("status", kindDef.status, "kind.status") do
							table.insert(issues, `{label}: {problem}`)
						end
					end
					if kindDef.import then
						for _, problem in plugs.validate("import", kindDef.import, "kind.import") do
							table.insert(issues, `{label}: {problem}`)
						end
					end
					if kindDef.template and not runtime.isFile(`{read.layer.dir}/{kindDef.template}`) then
						table.insert(issues, `{label}: kind.template: {kindDef.template} does not exist`)
					end
					if kindDef.guide and not runtime.isFile(`{read.layer.dir}/{kindDef.guide}`) then
						table.insert(issues, `{label}: kind.guide: {kindDef.guide} does not exist`)
					end
					if #extraProblems == 0 then
						local qualified = `{read.layer.id}/{id}`
						local origin: FileOrigin = {
							pack = read.layer.id,
							version = read.layer.version,
							file = path,
							sha256 = sha :: string,
							source = read.layer.source,
							commit = read.layer.commit,
						}
						local entry: LoadedKind = {
							id = id,
							pack = read.layer.id,
							qualified = qualified,
							version = kindDef.version,
							extends = kindDef.extends,
							ancestors = {},
							key = kindDef.key,
							references = if kindDef.references then merge.copy(kindDef.references) else {},
							status = if kindDef.status
								then {
									run = merge.copy(kindDef.status),
									dir = locate.absolute(read.layer.dir),
									pack = read.layer.id,
								}
								else nil,
							import = if kindDef.import
								then {
									run = merge.copy(kindDef.import),
									dir = locate.absolute(read.layer.dir),
									pack = read.layer.id,
								}
								else nil,
							kind = kindDef,
							dir = locate.absolute(read.layer.dir),
							origin = origin,
						}
						local record: DeclaredKind = { entry = entry, label = label }
						table.insert(declaredList, record)

						local prev = loadedKinds.byId[id]
						if prev then
							local prevRef = `{prev.entry.qualified}@{prev.entry.version}`
							local extendsPrev = kindDef.extends == prevRef
							local higherVersion = kindMod.compareVersion(kindDef.version, prev.entry.version) > 0
							if not extendsPrev and not higherVersion then
								table.insert(
									issues,
									`{label}: kind {id} ({kindDef.version}) cannot replace {prevRef}; extend it or declare a higher version`
								)
							else
								put(loadedKinds, id, record)
							end
						else
							put(loadedKinds, id, record)
						end
					end
				end
			end
		end
		local seenGuides: { [string]: boolean } = {}
		for index, item in pack.guides or {} do
			if seenGuides[item.id] then
				table.insert(issues, `{read.prefix}pack.json: pack {read.layer.id}: two guides have the id {item.id}`)
			else
				seenGuides[item.id] = true
				local full = `{read.layer.dir}/{item.path}`
				if not runtime.isFile(full) then
					table.insert(issues, `{read.prefix}pack.json: pack.guides[{index}]: pack {read.layer.id}: {item.path} does not exist`)
				else
					local bytes = runtime.readFile(full)
					put(guides, item.id, {
						id = item.id,
						path = item.path,
						claim = item.claim,
						text = bytes,
						dir = read.layer.dir,
						pack = read.layer.id,
						version = read.layer.version,
						file = item.path,
						sha256 = runtime.sha256(bytes),
						source = read.layer.source,
						commit = read.layer.commit,
					})
				end
			end
		end
		local seenChecks: { [string]: boolean } = {}
		for index, item in pack.checks or {} do
			if seenChecks[item.id] then
				table.insert(issues, `{read.prefix}pack.json: pack {read.layer.id}: two checks have the id {item.id}`)
			else
				seenChecks[item.id] = true
				local plugIssues = plugs.validate("check", item.run, `pack.checks[{index}].run`)
				for _, problem in plugIssues do
					table.insert(issues, `{read.prefix}pack.json: pack {read.layer.id}: check {item.id}: {problem}`)
				end
				if #plugIssues == 0 then
					local checkFile, checkSha = checkOrigin(read.layer.dir, item.run, read.sha256)
					put(checks, item.id, {
						id = item.id,
						claim = item.claim,
						run = merge.copy(item.run),
						dir = read.layer.dir,
						pack = read.layer.id,
						version = read.layer.version,
						file = checkFile,
						sha256 = checkSha,
						source = read.layer.source,
						commit = read.layer.commit,
					})
				end
			end
		end
	end

	-- Each role whole once every layer has been laid over it.
	local composed: { types.Role } = {}
	local roleOrigins: { [string]: RoleOrigin } = {}
	for _, id in roles.order do
		local entry = roles.byId[id]
		local role, problems = validate.role(entry.value)
		for _, problem in problems do
			table.insert(issues, `{entry.label}: {problem}`)
		end
		if role then
			table.insert(composed, role)
			roleOrigins[role.id] = entry.origin
		end
	end
	for _, kind in policyOrder do
		local on = {}
		for _, rule in policies[kind].rules do
			if not rule.off then
				table.insert(on, rule)
			end
		end
		policies[kind].rules = on
	end

	local layers = {}
	for _, read in reads do
		table.insert(layers, read.layer)
	end
	local composedGuides: { LoadedGuide } = {}
	for _, id in guides.order do
		table.insert(composedGuides, guides.byId[id])
	end
	local composedChecks: { LoadedCheck } = {}
	for _, id in checks.order do
		table.insert(composedChecks, checks.byId[id])
	end
	local composedKinds: { [string]: LoadedKind } = {}
	local kindOrigins: { [string]: FileOrigin } = {}
	for _, id in loadedKinds.order do
		local rec = loadedKinds.byId[id]
		composedKinds[id] = rec.entry
		kindOrigins[id] = rec.entry.origin
	end
	local result: LoadedPack = {
		pack = top.pack,
		layers = layers,
		person = personLayer,
		roles = composed,
		roleOrigins = roleOrigins,
		policies = policies,
		templates = templates,
		workflows = workflows,
		launchers = launchers,
		launcherOrigins = launcherOrigins,
		kinds = composedKinds,
		kindOrigins = kindOrigins,
		declaredKinds = declaredList,
		guides = composedGuides,
		checks = composedChecks,
	}
	if not (options and options.deferKinds) then
		for _, problem in load.resolveKinds({ result }) do
			table.insert(issues, problem)
		end
	end
	if #issues > 0 then
		return nil, issues
	end
	return result, issues
end

local function loadPackFor(target: types.Target, options: PackForOptions?, deferKinds: boolean): (LoadedPack?, Issues)
	local opts = options or ({} :: PackForOptions)
	local rootPacks = if opts.root then `{string.gsub(string.gsub(opts.root, "\\", "/"), "/+$", "")}/packs` else nil
	local packsDir = opts.packs or rootPacks
	local resolve: SourcedResolver? = if target.sources and next(target.sources) ~= nil
		then function(id: string, version: string): (install.Resolved?, string?)
			return install.resolve(target, opts.targetFile, id, version)
		end
		else nil

	if string.sub(target.pack, 1, 2) == "./" then
		local packDir: string
		if opts.dir then
			packDir = opts.dir
		elseif opts.targetFile then
			packDir = locate.join(locate.parentDir(opts.targetFile), target.pack)
			if install.isInsideLocal(packDir, install.limenDirFor(opts.targetFile)) then
				return nil, { `target {target.id}: target.pack: {target.pack} must not be inside .limen/local/` }
			end
		else
			return nil, { `target {target.id}: target.pack: {target.pack} requires the target file to resolve from` }
		end
		return load.pack(packDir, {
			person = opts.person,
			packs = packsDir or "packs",
			resolve = resolve,
			deferKinds = deferKinds,
		})
	end

	local id, version = packid.parseRef(target.pack)
	local origin: LayerOrigin? = nil
	local packDir: string
	if opts.dir then
		packDir = opts.dir
	elseif resolve and id and version then
		local sourced, resolveErr = resolve(id, version)
		if resolveErr then
			return nil, { resolveErr }
		end
		if sourced then
			packDir = sourced.dir
			origin = { source = sourced.source, commit = sourced.commit }
		elseif packid.isLibraryPack(id) then
			return nil, {
				`target {target.id}: target.pack: {target.pack}: library {packid.sourceKeyFor(id)} has no source in target.sources`,
			}
		elseif rootPacks then
			packDir = `{rootPacks}/{id}`
			if not runtime.isFile(`{packDir}/pack.json`) and opts.packs and runtime.isFile(`{opts.packs}/{id}/pack.json`) then
				packDir = `{opts.packs}/{id}`
			end
		elseif opts.packs then
			packDir = `{opts.packs}/{id}`
		else
			packDir = `packs/{id}`
		end
	elseif id and packid.isLibraryPack(id) then
		return nil, {
			`target {target.id}: target.pack: {target.pack}: library {packid.sourceKeyFor(id)} has no source in target.sources`,
		}
	elseif rootPacks then
		packDir = `{rootPacks}/{id}`
		if not runtime.isFile(`{packDir}/pack.json`) and opts.packs and runtime.isFile(`{opts.packs}/{id}/pack.json`) then
			packDir = `{opts.packs}/{id}`
		end
	elseif opts.packs then
		packDir = `{opts.packs}/{id}`
	else
		packDir = `packs/{id}`
	end
	local loaded, issues = load.pack(packDir, {
		person = opts.person,
		packs = packsDir,
		resolve = resolve,
		origin = origin,
		deferKinds = deferKinds,
	})
	if loaded and (loaded.pack.id ~= id or loaded.pack.version ~= version) then
		if origin and opts.targetFile then
			return nil, {
				`pack {id}@{version} at {packDir} is {loaded.pack.id}@{loaded.pack.version}; run limen install {install.targetDirFor(opts.targetFile)}`,
			}
		end
		table.insert(
			issues,
			`target {target.id}: target.pack: pinned to {target.pack}, but {packDir} is {loaded.pack.id}@{loaded.pack.version}`
		)
		return nil, issues
	end
	return loaded, issues
end

-- Derives pack-loading options for a target loaded from `targetFile`.
function load.packOptionsFor(
	targetFile: string,
	root: string,
	cliRoot: string,
	person: (string | false)?
): PackForOptions
	if locate.isSeat(targetFile) then
		return { root = root, targetFile = targetFile, packs = `{root}/packs`, person = person }
	end
	local normFile = locate.absolute(targetFile)
	local base = string.match(normFile, "^(.*)/targets/[^/]+$") or cliRoot
	return { root = base, targetFile = targetFile, packs = `{root}/packs`, person = person }
end

export type LocatedTarget = {
	file: string,
	target: types.Target?,
	checkout: string?,
	issues: Issues?,
}

-- Resolves the single target for `cwd`: walks up to the nearest seated
-- `.limen/limen.json`, else matches `cliRoot/targets/*.json` (sorted by name) by
-- checkout containing `cwd`. Returns `(matched, candidates)` where `candidates`
-- lists every valid central target under `cliRoot/targets/` when no seated
-- target was found.
function load.targetForDir(
	cliRoot: string,
	cwd: string
): (LocatedTarget?, { { target: types.Target, file: string, checkout: string } })
	local seated = locate.walkUp(cwd)
	if seated then
		local target, issues = load.target(seated)
		local checkout = if target then locate.checkout(target, seated, cliRoot) else nil
		return {
			file = seated,
			target = target,
			checkout = checkout,
			issues = if target then nil else issues,
		}, {}
	end
	local targetsDir = `{cliRoot}/targets`
	local candidates: { { target: types.Target, file: string, checkout: string } } = {}
	if not runtime.isDir(targetsDir) then
		return nil, candidates
	end
	local names = runtime.listDir(targetsDir)
	table.sort(names)
	local matched: LocatedTarget? = nil
	for _, name in names do
		if string.match(name, "%.json$") then
			local file = `{targetsDir}/{name}`
			local target = load.target(file)
			if target then
				local checkout = locate.checkout(target, file, cliRoot)
				table.insert(candidates, {
					target = target,
					file = file,
					checkout = checkout,
				})
				if not matched and locate.isInside(cwd, checkout) then
					local hit: LocatedTarget = {
						file = file,
						target = target,
						checkout = checkout,
					}
					matched = hit
				end
			end
		end
	end
	return matched, candidates
end

-- Loads the pack a target names: either a `./` path resolved from the `.limen/`
-- directory (never inside `.limen/local/`, its `extends` resolving sourced packs
-- from `.limen/local/packs/<id>` and bundled packs from `packsDir`), or
-- `id@version` from `.limen/local/packs/<id>` when sourced, else `packs/<id>`.
-- When the target seats packs and `deferKinds` is not set, loads every active
-- pack before resolving kind specializations so cross-pack `extends` resolves.
function load.packFor(target: types.Target, options: PackForOptions?): (LoadedPack?, Issues)
	local opts = options or ({} :: PackForOptions)
	if opts.deferKinds then
		return loadPackFor(target, opts, true)
	end
	if target.seats and next(target.seats) ~= nil then
		local active, issues = load.activePacks(target, opts)
		if not active then
			return nil, issues
		end
		return active.pack, {}
	end
	return loadPackFor(target, opts, false)
end

-- Loads the launcher `id` declared by a client pack under `packsDir`: first
-- checking `<packsDir>/<id>`, then scanning client packs under `packsDir`
-- whose manifest declares `launchers[id]`. Returns (nil, {}, nil) when none
-- exists.
function load.clientLauncher(packsDir: string, id: string): (types.Launcher?, Issues, FileOrigin?)
	local base = string.gsub(string.gsub(packsDir, "\\", "/"), "/+$", "")
	local direct = `{base}/{id}`
	if runtime.isFile(`{direct}/pack.json`) then
		local loaded, issues = load.pack(direct, { person = false, packs = packsDir })
		if not loaded then
			return nil, issues, nil
		end
		if loaded.launchers[id] then
			return loaded.launchers[id], {}, loaded.launcherOrigins[id]
		end
	end
	if not runtime.isDir(base) then
		return nil, {}, nil
	end
	for _, name in runtime.listDir(base) do
		local manifest = `{base}/{name}/pack.json`
		if runtime.isFile(manifest) then
			local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(manifest))
			if
				ok
				and typeof(decoded) == "table"
				and typeof((decoded :: any).launchers) == "table"
				and (decoded :: any).launchers[name] ~= nil
				and (decoded :: any).launchers[id] ~= nil
			then
				local loaded, issues = load.pack(`{base}/{name}`, { person = false, packs = packsDir })
				if not loaded then
					return nil, issues, nil
				end
				return loaded.launchers[id], {}, loaded.launcherOrigins[id]
			end
		end
	end
	return nil, {}, nil
end

-- Every launcher declared by any client pack directly under `packsDir`.
function load.clientLaunchers(packsDir: string): { [string]: types.Launcher }
	local out: { [string]: types.Launcher } = {}
	local base = string.gsub(string.gsub(packsDir, "\\", "/"), "/+$", "")
	if not runtime.isDir(base) then
		return out
	end
	for _, name in runtime.listDir(base) do
		local manifest = `{base}/{name}/pack.json`
		if runtime.isFile(manifest) then
			local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(manifest))
			if ok and typeof(decoded) == "table" and typeof((decoded :: any).launchers) == "table" and (decoded :: any).launchers[name] ~= nil then
				local loaded = load.pack(`{base}/{name}`, { person = false, packs = packsDir })
				if loaded then
					for launcherId, launcher in loaded.launchers do
						out[launcherId] = launcher
					end
				end
			end
		end
	end
	return out
end

-- Every client pack launcher visible from `root` (limen's own `packs/` overlaid
-- with `<root>/packs` when `root` differs).
function load.allClientLaunchers(root: string?): { [string]: types.Launcher }
	local own = locate.limenPacks()
	local out = load.clientLaunchers(own)
	if root and root ~= "" then
		local rootPacks = locate.absolute(`{string.gsub(string.gsub(root, "\\", "/"), "/+$", "")}/packs`)
		if string.lower(rootPacks) ~= string.lower(own) then
			for id, launcher in load.clientLaunchers(rootPacks) do
				out[id] = launcher
			end
		end
	end
	return out
end

export type SeatOptions = {
	-- Context repository root holding `packs/`.
	root: string?,
	-- Fallback packs directory when `root` differs.
	packs: string?,
	-- Target file `target` was loaded from, for resolving sourced seats.
	targetFile: string?,
	-- When true, skips kind resolution so the caller resolves across all active packs.
	deferKinds: boolean?,
}

export type LoadedSeat = {
	key: string,
	dir: string,
	seat: types.PackSeat,
	pack: LoadedPack,
	off: {
		guides: { string },
		checks: { string },
	},
}

-- Every pack active on a target: its primary pack (and layers) plus every
-- seated pack (and its layers), with kinds resolved across the whole set.
export type ActivePacks = {
	pack: LoadedPack,
	seats: { LoadedSeat },
	packs: { LoadedPack },
}

-- Loads every pack seated by `target`, in key order, refusing any seat whose
-- pack is missing, fails lock verification, or mismatches its pinned version.
function load.seats(target: types.Target, options: SeatOptions?): ({ LoadedSeat }?, Issues)
	local issues: Issues = {}
	local out: { LoadedSeat } = {}
	if not target.seats then
		return out, issues
	end
	local opts = options or ({} :: SeatOptions)
	local rootPacks = if opts.root and opts.root ~= "" then `{string.gsub(string.gsub(opts.root, "\\", "/"), "/+$", "")}/packs` else nil
	local packsDir = opts.packs or rootPacks
	local resolve: SourcedResolver? = if target.sources and next(target.sources) ~= nil
		then function(id: string, version: string): (install.Resolved?, string?)
			return install.resolve(target, opts.targetFile, id, version)
		end
		else nil

	local keys: { string } = {}
	for key in target.seats do
		table.insert(keys, key)
	end
	table.sort(keys)

	for _, key in keys do
		local seat = (target.seats :: { [string]: types.PackSeat })[key]
		local builtinName = string.match(key, "^limen/(.+)$")
		local isLimen = builtinName ~= nil
		local expectedId = builtinName or key
		local sourced, resolveErr = install.resolve(target, opts.targetFile, expectedId, seat.version)
		if resolveErr then
			table.insert(issues, resolveErr)
			continue
		end
		local packDir: string?
		local dirErr: string?
		local origin: LayerOrigin? = nil
		if sourced then
			packDir = sourced.dir
			origin = { source = sourced.source, commit = sourced.commit }
		elseif packid.isLibraryPack(expectedId) then
			table.insert(
				issues,
				`target {target.id}: target.seats[{string.format("%q", key)}]: library {packid.sourceKeyFor(expectedId)} has no source in target.sources`
			)
			continue
		elseif not isLimen then
			table.insert(
				issues,
				`target {target.id}: target.seats[{string.format("%q", key)}]: {expectedId} has no source in target.sources (use limen/{expectedId} for a bundled pack)`
			)
			continue
		else
			packDir, dirErr = locate.seatDir(key, opts.root, opts.packs)
		end
		if not packDir then
			table.insert(issues, `target {target.id}: target.seats[{string.format("%q", key)}]: {dirErr}`)
			continue
		end
		local resolvedDir: string = packDir
		local loaded, packIssues = load.pack(resolvedDir, {
			person = false,
			packs = packsDir,
			resolve = if origin then resolve else nil,
			origin = origin,
			deferKinds = true,
		})
		if not loaded then
			for _, problem in packIssues do
				table.insert(issues, `target {target.id}: target.seats[{string.format("%q", key)}]: {problem}`)
			end
			continue
		end
		if loaded.pack.id ~= expectedId then
			table.insert(
				issues,
				`target {target.id}: target.seats[{string.format("%q", key)}]: expected pack {expectedId}, but {resolvedDir} is {loaded.pack.id}@{loaded.pack.version}`
			)
			continue
		end
		if loaded.pack.version ~= seat.version then
			table.insert(
				issues,
				`target {target.id}: target.seats[{string.format("%q", key)}]: seat expects version {seat.version}, but {resolvedDir} is {loaded.pack.id}@{loaded.pack.version}`
			)
			continue
		end
		local declared: { [string]: boolean } = {}
		for _, item in loaded.guides do
			declared[item.id] = true
		end
		for _, item in loaded.checks do
			declared[item.id] = true
		end
		local offSet: { [string]: boolean } = {}
		local badOff = false
		for index, offId in seat.off or {} do
			if not declared[offId] then
				table.insert(
					issues,
					`target {target.id}: target.seats[{string.format("%q", key)}].off[{index}]: pack {loaded.pack.id} declares no guide or check with id {offId}`
				)
				badOff = true
			else
				offSet[offId] = true
			end
		end
		if badOff then
			continue
		end
		local activeGuides: { LoadedGuide } = {}
		local offGuides: { string } = {}
		for _, item in loaded.guides do
			item.dir = locate.absolute(item.dir)
			if offSet[item.id] then
				table.insert(offGuides, item.id)
			else
				table.insert(activeGuides, item)
			end
		end
		local activeChecks: { LoadedCheck } = {}
		local offChecks: { string } = {}
		for _, item in loaded.checks do
			item.dir = locate.absolute(item.dir)
			if offSet[item.id] then
				table.insert(offChecks, item.id)
			else
				table.insert(activeChecks, item)
			end
		end
		loaded.guides = activeGuides
		loaded.checks = activeChecks
		table.insert(out, {
			key = key,
			dir = resolvedDir,
			seat = seat,
			pack = loaded,
			off = {
				guides = offGuides,
				checks = offChecks,
			},
		})
	end
	if #issues > 0 then
		return nil, issues
	end
	if not opts.deferKinds and #out > 0 then
		local seatPacks: { LoadedPack } = {}
		for _, item in out do
			table.insert(seatPacks, item.pack)
		end
		local kindIssues = load.resolveKinds(seatPacks)
		if #kindIssues > 0 then
			return nil, kindIssues
		end
	end
	return out, issues
end

-- Gathers every pack active on `target` (the target's pack with its layers and
-- every seated pack with its layers) before resolving kind specializations
-- across the combined set.
function load.activePacks(target: types.Target, options: PackForOptions?): (ActivePacks?, Issues)
	local opts = options or ({} :: PackForOptions)
	local loadedPack, packIssues = loadPackFor(target, opts, true)
	if not loadedPack then
		return nil, packIssues
	end
	local rootPacks = if opts.root and opts.root ~= ""
		then `{string.gsub(string.gsub(opts.root, "\\", "/"), "/+$", "")}/packs`
		else nil
	local seatPacks = if opts.packs ~= nil
		then opts.packs
		elseif rootPacks and runtime.isDir(rootPacks) then nil
		else locate.limenPacks()
	local seats, seatIssues = load.seats(target, {
		root = opts.root,
		packs = seatPacks,
		targetFile = opts.targetFile,
		deferKinds = true,
	})
	if not seats then
		return nil, seatIssues
	end
	local allPacks: { LoadedPack } = { loadedPack }
	for _, seat in seats do
		table.insert(allPacks, seat.pack)
	end
	local kindIssues = load.resolveKinds(allPacks)
	if #kindIssues > 0 then
		return nil, kindIssues
	end
	if target.setup then
		local roleIds: { [string]: boolean } = {}
		for _, role in loadedPack.roles do
			roleIds[role.id] = true
		end
		local roleIssues: Issues = {}
		for stepIndex, step in target.setup do
			if step.roles then
				for roleIndex, roleId in step.roles do
					if not roleIds[roleId] then
						table.insert(
							roleIssues,
							`target {target.id}: target.setup[{stepIndex}].roles[{roleIndex}]: pack {loadedPack.pack.id} has no role {roleId}`
						)
					end
				end
			end
		end
		if #roleIssues > 0 then
			return nil, roleIssues
		end
	end
	return {
		pack = loadedPack,
		seats = seats,
		packs = allPacks,
	},
		{}
end

function load.target(file: string): (types.Target?, Issues, string?)
	local issues: Issues = {}
	local ok, decoded, sha = readJson(file, `{file}:`, issues)
	if not ok then
		return nil, issues, nil
	end
	local target, problems = validate.target(decoded)
	for _, problem in problems do
		table.insert(issues, `{file}: {problem}`)
	end
	if not target then
		return nil, issues, nil
	end
	if locate.isSeat(file) then
		local seatRoot = locate.seatRoot(file)
		if (target :: any).path == nil then
			target.path = seatRoot
		else
			target.path = locate.join(seatRoot, target.path)
		end
	elseif (target :: any).path == nil then
		table.insert(issues, `{file}: target.path: is required`)
		return nil, issues, nil
	end
	if target.bin then
		local checkout = locate.checkout(target, file, ".")
		for index, entry in target.bin do
			local dir = locate.join(checkout, entry)
			if not runtime.isDir(dir) then
				local why = if runtime.isFile(dir) then "is a file, not a directory" else "does not exist"
				table.insert(issues, `{file}: target.bin[{index}]: {entry} ({dir}) {why}`)
			end
		end
		if #issues > 0 then
			return nil, issues, nil
		end
	end
	return target, issues, sha
end

-- Reads and validates schemas/glossary.json under `dir` (the schemas directory).
function load.glossary(dir: string): ({ [string]: any }?, Issues)
	local issues: Issues = {}
	local file = `{dir}/glossary.json`
	local ok, decoded = readJson(file, "schemas/glossary.json", issues)
	if not ok then
		return nil, issues
	end
	local errors = checker.validateGlossary(decoded)
	if #errors > 0 then
		return nil, errors
	end
	return decoded :: { [string]: any }, issues
end

-- Reads and validates every published schema under `dir` against the glossary
-- and schema conventions. Returns a map of relative path -> decoded schema.
function load.schemas(dir: string): ({ [string]: { [string]: any } }?, Issues)
	local glossary, issues = load.glossary(dir)
	if not glossary then
		return nil, issues
	end
	local found: { [string]: { [string]: any } } = { ["glossary.json"] = glossary }
	local files: { string } = {}
	local function walk(prefix: string)
		local at = if prefix == "" then dir else `{dir}/{prefix}`
		for _, name in runtime.listDir(at) do
			local rel = if prefix == "" then name else `{prefix}/{name}`
			if runtime.isDir(`{dir}/{rel}`) then
				walk(rel)
			elseif string.match(name, "%.json$") and rel ~= "glossary.json" then
				table.insert(files, rel)
			end
		end
	end
	walk("")
	table.sort(files)
	local decoded: { { rel: string, value: unknown } } = {}
	local allSchemas: { [string]: { [string]: any } } = { ["glossary.json"] = glossary }
	for _, rel in files do
		local ok, value = readJson(`{dir}/{rel}`, `schemas/{rel}`, issues)
		if ok then
			table.insert(decoded, { rel = rel, value = value })
			if typeof(value) == "table" then
				allSchemas[rel] = value :: { [string]: any }
			end
		end
	end
	for _, entry in decoded do
		local errors = checker.validatePublished(entry.value, glossary, entry.rel, allSchemas)
		for _, problem in errors do
			table.insert(issues, problem)
		end
		if #errors == 0 then
			found[entry.rel] = entry.value :: { [string]: any }
		end
	end
	if #issues > 0 then
		return nil, issues
	end
	return found, issues
end

return table.freeze(load)
