--!strict
-- Typed Markdown documents declared by pack kinds: discovery under a target's
-- document root, kind resolution (including specialization inheritance and
-- bare-id disambiguation), validation against each kind's front matter schema,
-- ordered sections, key uniqueness, cross-document references, and body links,
-- derived status via status plugs, and the `jig docs` commands.
--
--   lune run jig docs list <target> [--kind <id>] [--format text | json]
--   lune run jig docs show <target> <path> [--format text | json]
--   lune run jig docs check <target> [--kind <id>] [--format text | json]
--   lune run jig docs import <target> <dir> --as <pack>/<kind> [--to <seat key>] [--dry-run]

local docsImport = require("@self/import")
local docsIndex = require("@self/index")
local frontmatter = require("@self/frontmatter")
local plug = require("@self/plug")
local runtime = require("@runtime")
local schema = require("@schema")

local docs = {}

docs.USAGE = {
	"lune run jig docs list <target> [--kind <id>] [--format text | json]",
	"lune run jig docs show <target> <path> [--format text | json]",
	"lune run jig docs check <target> [--kind <id>] [--format text | json]",
	"lune run jig docs import <target> <dir> --as <pack>/<kind> [--to <seat key>] [--dry-run]",
}

export type Section = frontmatter.Section
export type Link = frontmatter.Link
export type Document = docsIndex.Document
export type KindRegistry = docsIndex.KindRegistry
export type Analysis = docsIndex.Analysis
export type Index = docsIndex.Index
export type IndexDocument = docsIndex.IndexDocument
export type IndexRun = docsIndex.IndexRun
export type ImportReport = docsImport.Report

export type CommandOptions = {
	cliRoot: string?,
	person: (string | false)?,
	runs: string?,
	write: ((line: string) -> ())?,
}

local function sortedKeys(map: { [string]: any }): { string }
	local keys: { string } = {}
	for key in map do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
end

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "/+$", "") :: string
	return out
end

-- Where a target's documents live inside its checkout by default.
function docs.planningRoot(checkout: string, target: schema.Target): string
	local planning: schema.Planning = target.planning or {}
	local root = planning.root or ".artifacts"
	return `{normalizePath(checkout)}/{root}`
end

-- Where a target's seat folders live: `<dir-of-jig.json>/seats` for a project
-- target, or `<checkout>/.jig/seats` for a target file elsewhere.
function docs.seatsRoot(checkout: string, targetFile: string): string
	if schema.locate.isSeat(targetFile) then
		return `{normalizePath(schema.locate.parentDir(schema.locate.absolute(targetFile)))}/seats`
	end
	return `{normalizePath(schema.locate.absolute(checkout))}/.jig/seats`
end

-- Builds a kind registry across one or more loaded packs (for example a
-- target's pack and its seated packs). Identical definitions shared through
-- common dependencies are deduplicated; conflicting definitions for one
-- qualified `<pack>/<kind>` name are reported as issues.
function docs.registry(packs: { schema.LoadedPack }): (KindRegistry?, { string })
	local byQualified: { [string]: schema.LoadedKind } = {}
	local byBare: { [string]: { schema.LoadedKind } } = {}
	local activePacks: { [string]: boolean } = {}
	local issues: { string } = {}

	for _, loaded in packs do
		for _, layer in loaded.layers do
			activePacks[layer.id] = true
		end
		for _, id in sortedKeys(loaded.kinds) do
			local entry = loaded.kinds[id]
			activePacks[entry.pack] = true
			local existing = byQualified[entry.qualified]
			if existing then
				if existing.version ~= entry.version or existing.origin.sha256 ~= entry.origin.sha256 then
					table.insert(
						issues,
						`conflicting definitions for kind {entry.qualified}: {existing.version} vs {entry.version}`
					)
				end
			else
				byQualified[entry.qualified] = entry
				local bucket = byBare[entry.id]
				if not bucket then
					bucket = {}
					byBare[entry.id] = bucket
				end
				table.insert(bucket, entry)
			end
		end
	end

	if #issues > 0 then
		return nil, issues
	end

	local all: { schema.LoadedKind } = {}
	for _, entry in byQualified do
		table.insert(all, entry)
	end
	table.sort(all, function(a: schema.LoadedKind, b: schema.LoadedKind): boolean
		return a.qualified < b.qualified
	end)
	for _, bucket in byBare do
		table.sort(bucket, function(a: schema.LoadedKind, b: schema.LoadedKind): boolean
			return a.qualified < b.qualified
		end)
	end

	local packsByBare: { [string]: { string } } = {}
	for _, packId in sortedKeys(activePacks) do
		local bare = schema.packid.bareName(packId)
		local bucket = packsByBare[bare]
		if not bucket then
			bucket = {}
			packsByBare[bare] = bucket
		end
		table.insert(bucket, packId)
	end

	return {
		byQualified = byQualified,
		byBare = byBare,
		packsByBare = packsByBare,
		all = all,
	},
		{}
end

-- Resolves a qualified (`@<library>/<pack>/<kind>` or `<pack>/<kind>`),
-- bare-pack (`<pack>/<kind>`), or bare (`<kind>`) identifier. Bare pack and
-- kind names succeed when unambiguous across active packs and error listing
-- every qualified candidate otherwise.
function docs.resolveKind(reg: KindRegistry, ref: string): (schema.LoadedKind?, string?)
	if string.sub(ref, 1, 1) == "@" then
		local found = reg.byQualified[ref]
		if found then
			return found, nil
		end
		return nil, `unknown kind "{ref}"`
	end
	if string.find(ref, "/", 1, true) then
		local barePack, kindId = string.match(ref, "^([^/]+)/([^/]+)$")
		if not barePack or not kindId then
			local found = reg.byQualified[ref]
			if found then
				return found, nil
			end
			return nil, `unknown kind "{ref}"`
		end
		local matches: { schema.LoadedKind } = {}
		for _, entry in reg.all do
			if schema.packid.bareName(entry.pack) == barePack and entry.id == kindId then
				table.insert(matches, entry)
			end
		end
		local activeByBare = if reg.packsByBare then reg.packsByBare[barePack] else nil
		if #matches > 1 then
			local candidates: { string } = {}
			for _, entry in matches do
				table.insert(candidates, entry.qualified)
			end
			return nil, `kind "{ref}" is ambiguous; candidates: {table.concat(candidates, ", ")}`
		end
		if activeByBare and #activeByBare > 1 then
			return nil, `pack "{barePack}" in kind "{ref}" is ambiguous; candidates: {table.concat(activeByBare, ", ")}`
		end
		if #matches == 1 then
			return matches[1], nil
		end
		return nil, `unknown kind "{ref}"`
	end
	local matches = reg.byBare[ref]
	if not matches or #matches == 0 then
		return nil, `unknown kind "{ref}"`
	end
	if #matches == 1 then
		return matches[1], nil
	end
	local candidates: { string } = {}
	for _, entry in matches do
		table.insert(candidates, entry.qualified)
	end
	return nil, `kind "{ref}" is ambiguous; candidates: {table.concat(candidates, ", ")}`
end

-- Returns whether a document of kind `docKind` matches `targetKind`, directly
-- or because `docKind` specializes `targetKind`.
function docs.isKind(reg: KindRegistry, docKind: string?, targetKind: schema.LoadedKind): boolean
	if not docKind then
		return false
	end
	if docKind == targetKind.qualified then
		return true
	end
	local entry = reg.byQualified[docKind]
	if not entry then
		return false
	end
	for _, ancestor in entry.ancestors do
		if ancestor == targetKind.qualified then
			return true
		end
	end
	return false
end

-- Parses one Markdown text as a document. Files without a `kind` front matter
-- key are not documents and return nil so untyped files stay untouched.
function docs.parse(
	source: string,
	relPath: string,
	fullPath: string?,
	seatKey: string?,
	rootDir: string?
): Document?
	local parsed = frontmatter.parseDocument(source)
	if not parsed.hasFrontmatter or not parsed.hasKindKey then
		return nil
	end
	local fm = parsed.frontmatter or {}
	local normRel = normalizePath(relPath)
	local displayPath = if seatKey and seatKey ~= "" then `{seatKey}/{normRel}` else normRel
	return {
		path = displayPath,
		file = fullPath or normRel,
		seat = if seatKey and seatKey ~= "" then seatKey else nil,
		root = if rootDir then normalizePath(rootDir) else nil,
		relPath = normRel,
		kind = if typeof(fm.kind) == "string" then fm.kind :: string else nil,
		version = if typeof(fm.version) == "string" then fm.version :: string else nil,
		title = parsed.title,
		frontmatter = fm,
		frontmatterError = parsed.frontmatterError,
		hasStatusKey = parsed.hasStatusKey,
		sections = parsed.sections,
		links = parsed.links,
	}
end

-- Recursively discovers every document (`.md` file with a `kind` front matter
-- field) under `rootDir`, sorted by relative path. When `seatKey` is supplied,
-- each document's path is prefixed with `<seatKey>/`.
function docs.discover(rootDir: string, seatKey: string?): { Document }
	local out: { Document } = {}
	if not runtime.isDir(rootDir) then
		return out
	end
	local relPaths: { string } = {}
	local function walk(at: string, prefix: string)
		local entries = runtime.listDir(at)
		table.sort(entries)
		for _, name in entries do
			if name == ".git" then
				continue
			end
			local full = `{at}/{name}`
			local rel = if prefix == "" then name else `{prefix}/{name}`
			if runtime.isDir(full) then
				walk(full, rel)
			elseif runtime.isFile(full) and string.match(string.lower(name), "%.md$") then
				table.insert(relPaths, rel)
			end
		end
	end
	walk(rootDir, "")
	table.sort(relPaths)
	for _, rel in relPaths do
		local full = `{rootDir}/{rel}`
		local doc = docs.parse(runtime.readFile(full), rel, full, seatKey, rootDir)
		if doc then
			table.insert(out, doc)
		end
	end
	return out
end

-- Discovers documents beneath `rootDir` and beneath each active seat folder
-- under `seatsDir`, sorted by logical path.
function docs.discoverAll(
	rootDir: string,
	seatsDir: string?,
	seats: { schema.LoadedSeat }?
): { Document }
	local out: { Document } = docs.discover(rootDir)
	if seatsDir and seats then
		for _, seat in seats do
			local seatFolder = `{seatsDir}/{seat.key}`
			for _, doc in docs.discover(seatFolder, seat.key) do
				table.insert(out, doc)
			end
		end
	end
	table.sort(out, function(a: Document, b: Document): boolean
		if a.path ~= b.path then
			return a.path < b.path
		end
		return a.file < b.file
	end)
	return out
end

-- Audits `seatsDir` against active seats: folders matching no seat key are
-- returned as problems; seated packs declaring kinds with no folder are
-- returned as notices.
function docs.auditSeats(seatsDir: string, seats: { schema.LoadedSeat }): ({ string }, { string })
	local problems: { string } = {}
	local notices: { string } = {}

	local seatByKey: { [string]: schema.LoadedSeat } = {}
	local scopePrefixes: { [string]: boolean } = { jig = true }
	for _, seat in seats do
		seatByKey[seat.key] = seat
		local prefix = string.match(seat.key, "^([^/]+)/")
		if prefix then
			scopePrefixes[prefix] = true
		end
	end

	if runtime.isDir(seatsDir) then
		local entries = runtime.listDir(seatsDir)
		table.sort(entries)
		for _, name in entries do
			if name == ".git" then
				continue
			end
			local full = `{seatsDir}/{name}`
			if not runtime.isDir(full) then
				continue
			end
			if seatByKey[name] then
				continue
			elseif scopePrefixes[name] then
				local subEntries = runtime.listDir(full)
				table.sort(subEntries)
				local subDirs: { string } = {}
				for _, sub in subEntries do
					if sub ~= ".git" and runtime.isDir(`{full}/{sub}`) then
						table.insert(subDirs, sub)
					end
				end
				if #subDirs == 0 then
					table.insert(problems, `seat folder ".jig/seats/{name}" matches no seat key`)
				else
					for _, sub in subDirs do
						local candidate = `{name}/{sub}`
						if not seatByKey[candidate] then
							table.insert(problems, `seat folder ".jig/seats/{candidate}" matches no seat key`)
						end
					end
				end
			else
				table.insert(problems, `seat folder ".jig/seats/{name}" matches no seat key`)
			end
		end
	end

	for _, seat in seats do
		if next(seat.pack.kinds) ~= nil then
			local seatFolder = `{seatsDir}/{seat.key}`
			if not runtime.isDir(seatFolder) then
				table.insert(
					notices,
					`seat "{seat.key}" declares kinds but has no seat folder (.jig/seats/{seat.key})`
				)
			end
		end
	end

	return problems, notices
end

local function seatAllowsKind(seat: schema.LoadedSeat, loaded: schema.LoadedKind): boolean
	local declared: { [string]: boolean } = {}
	for _, entry in seat.pack.kinds do
		declared[entry.qualified] = true
	end
	if declared[loaded.qualified] then
		return true
	end
	for _, ancestor in loaded.ancestors do
		if declared[ancestor] then
			return true
		end
	end
	return false
end

-- Validates one document's front matter, seat kind ownership, and ordered
-- sections against its kind. Every returned line starts with the document path.
function docs.checkDocument(
	doc: Document,
	reg: KindRegistry,
	seatsByKey: { [string]: schema.LoadedSeat }?
): { string }
	local problems: { string } = {}
	if doc.frontmatterError then
		table.insert(problems, `{doc.path}: {doc.frontmatterError}`)
		return problems
	end

	local rawKind = doc.frontmatter.kind
	if typeof(rawKind) ~= "string" then
		table.insert(problems, `{doc.path}: frontmatter.kind: expected a qualified <pack>/<kind> string, got {typeof(rawKind)}`)
		return problems
	end
	local packId, kindId = schema.kind.parseQualified(rawKind)
	if not packId or not kindId then
		table.insert(problems, `{doc.path}: frontmatter.kind: "{rawKind}" must be qualified as <pack>/<kind>`)
		return problems
	end

	local loaded = reg.byQualified[rawKind]
	if not loaded then
		table.insert(problems, `{doc.path}: unknown kind "{rawKind}"`)
		return problems
	end

	if doc.seat and seatsByKey then
		local seat = seatsByKey[doc.seat]
		if seat and not seatAllowsKind(seat, loaded) then
			if next(seat.pack.kinds) == nil then
				table.insert(
					problems,
					`{doc.path}: kind "{loaded.qualified}" does not belong to seat "{doc.seat}" (pack {seat.pack.pack.id} declares no kinds)`
				)
			else
				table.insert(
					problems,
					`{doc.path}: kind "{loaded.qualified}" does not belong to seat "{doc.seat}" (must be a kind declared by pack {seat.pack.pack.id} or a specialization of one)`
				)
			end
		end
	end

	local rawVersion = doc.frontmatter.version
	if rawVersion == nil then
		table.insert(problems, `{doc.path}: frontmatter.version: is required`)
	elseif typeof(rawVersion) ~= "string" then
		table.insert(problems, `{doc.path}: frontmatter.version: expected a version string, got {typeof(rawVersion)}`)
	elseif rawVersion ~= loaded.version then
		table.insert(
			problems,
			`{doc.path}: frontmatter.version: "{rawVersion}" does not match {loaded.qualified}@{loaded.version}`
		)
	end

	local checkedFm: { [string]: unknown } = table.clone(doc.frontmatter)
	if loaded.status and (doc.hasStatusKey or doc.frontmatter.status ~= nil) then
		local plugLabel = `{loaded.status.pack} ({table.concat(loaded.status.run, " ")})`
		table.insert(
			problems,
			`{doc.path}: frontmatter.status: status is derived by plug {plugLabel} and must not be written in front matter`
		)
		checkedFm.status = nil
	end
	if not schema.kind.schemaDeclaresField(loaded.kind.schema, "kind") then
		checkedFm.kind = nil
	end
	if not schema.kind.schemaDeclaresField(loaded.kind.schema, "version") then
		checkedFm.version = nil
	end
	local valIssues, schemaErrs = schema.checker.check(loaded.kind.schema, checkedFm, { root = "frontmatter" })
	for _, err in schemaErrs do
		table.insert(problems, `{doc.path}: {err}`)
	end
	for _, issue in valIssues or {} do
		table.insert(problems, `{doc.path}: {issue}`)
	end

	local declIndex: { [string]: number } = {}
	for index, decl in loaded.kind.sections do
		declIndex[decl.heading] = index
	end

	local seen: { [string]: boolean } = {}
	local lastDeclIndex = 0
	local lastDeclHeading = ""
	for _, sec in doc.sections do
		local idx = declIndex[sec.heading]
		if idx ~= nil then
			if seen[sec.heading] then
				table.insert(problems, `{doc.path}: duplicate section "{sec.heading}" (line {sec.line})`)
			else
				seen[sec.heading] = true
				if idx < lastDeclIndex then
					table.insert(
						problems,
						`{doc.path}: section "{sec.heading}" (line {sec.line}) appears out of order after "{lastDeclHeading}"`
					)
				else
					lastDeclIndex = idx
					lastDeclHeading = sec.heading
				end
			end
		end
	end

	for _, decl in loaded.kind.sections do
		if decl.required and not seen[decl.heading] then
			table.insert(problems, `{doc.path}: missing required section "{decl.heading}"`)
		end
	end

	return problems
end

local function formatScalar(value: unknown): string
	if value == nil then
		return "null"
	end
	local t = typeof(value)
	if t == "string" or t == "number" or t == "boolean" then
		return tostring(value)
	elseif t == "table" then
		return runtime.jsonEncode(value)
	end
	return tostring(value)
end

-- Returns the first ancestor kind declared by a pack other than `loaded.pack`,
-- or nil when `loaded` does not specialize a kind from another pack.
local function baseKindFromOtherPack(loaded: schema.LoadedKind?): string?
	if not loaded then
		return nil
	end
	for _, ancestor in loaded.ancestors do
		local ancPack = schema.kind.parseQualified(ancestor)
		if ancPack and ancPack ~= loaded.pack then
			return ancestor
		end
	end
	return nil
end

-- Analyzes keys, cross-document references, and body links across all documents.
docs.analyze = docsIndex.analyze
docs.buildIndex = docsIndex.build

-- Formats documents for `jig docs list`.
function docs.renderList(
	items: { Document },
	statuses: { [string]: schema.DocumentStatus }?,
	reg: KindRegistry?
): { string }
	local lines: { string } = {}
	for _, doc in items do
		local kindText = doc.kind or formatScalar(doc.frontmatter.kind)
		local loaded = if reg and doc.kind then reg.byQualified[doc.kind] else nil
		local baseKind = baseKindFromOtherPack(loaded)
		if baseKind then
			kindText = `{kindText} (extends {baseKind})`
		end
		local verText = doc.version or (if doc.frontmatter.version ~= nil then formatScalar(doc.frontmatter.version) else "-")
		local titleText = doc.title or ""
		local st = if statuses then statuses[doc.path] else nil
		local parts: { string } = { doc.path, kindText, verText }
		if st then
			table.insert(parts, st.status)
		end
		if titleText ~= "" then
			table.insert(parts, titleText)
		end
		table.insert(lines, table.concat(parts, "\t"))
	end
	return lines
end

-- Formats one document for `jig docs show`.
function docs.renderShow(
	doc: Document,
	status: schema.DocumentStatus?,
	key: schema.DocumentKey?,
	references: { [string]: schema.DocumentReferenceTarget }?,
	loaded: schema.LoadedKind?
): { string }
	local lines: { string } = {}
	table.insert(lines, `path: {doc.path}`)
	table.insert(lines, `kind: {doc.kind or formatScalar(doc.frontmatter.kind)}`)
	local baseKind = baseKindFromOtherPack(loaded)
	if baseKind then
		table.insert(lines, `base: {baseKind}`)
	end
	table.insert(lines, `version: {doc.version or (if doc.frontmatter.version ~= nil then formatScalar(doc.frontmatter.version) else "-")}`)
	if doc.title then
		table.insert(lines, `title: {doc.title}`)
	end
	if key ~= nil then
		table.insert(lines, `key: {formatScalar(key)}`)
	end
	if status then
		if status.detail then
			table.insert(lines, `status: {status.status} ({status.detail})`)
		else
			table.insert(lines, `status: {status.status}`)
		end
	end
	table.insert(lines, "fields:")
	local keys = sortedKeys(doc.frontmatter)
	if #keys == 0 then
		table.insert(lines, "  (none)")
	else
		for _, fieldKey in keys do
			table.insert(lines, `  {fieldKey}: {formatScalar(doc.frontmatter[fieldKey])}`)
		end
	end
	if references and next(references) ~= nil then
		table.insert(lines, "references:")
		for _, fieldKey in sortedKeys(references) do
			table.insert(lines, `  {fieldKey}: {formatScalar(references[fieldKey])}`)
		end
	end
	table.insert(lines, "sections:")
	if #doc.sections == 0 then
		table.insert(lines, "  (none)")
	else
		for _, sec in doc.sections do
			table.insert(lines, `  - {sec.heading} (line {sec.line})`)
		end
	end
	return lines
end

-- Builds a `schemas/documents.json` payload for `list`, `show`, or `check`.
function docs.buildJson(
	targetId: string,
	items: { Document },
	analysis: Analysis,
	statuses: { [string]: schema.DocumentStatus },
	problems: { all: { string }, byDoc: { [string]: { string } } }?,
	reg: KindRegistry?,
	notices: { string }?
): schema.DocumentsOutput
	local records: { schema.DocumentRecord } = {}
	for _, doc in items do
		local secEntries: { schema.DocumentSection } = {}
		for _, sec in doc.sections do
			table.insert(secEntries, { heading = sec.heading, line = sec.line })
		end
		local loaded = if reg and doc.kind then reg.byQualified[doc.kind] else nil
		local record: schema.DocumentRecord = {
			path = doc.path,
			kind = if doc.kind and doc.kind ~= "" then doc.kind else nil,
			baseKind = baseKindFromOtherPack(loaded),
			version = if doc.version and doc.version ~= "" then doc.version else nil,
			title = if doc.title and doc.title ~= "" then doc.title else nil,
			key = analysis.keysByDoc[doc.path],
			fields = doc.frontmatter,
			references = analysis.referencesByDoc[doc.path] or {},
			sections = runtime.jsonArray(secEntries),
			status = statuses[doc.path],
			problems = if problems then runtime.jsonArray(problems.byDoc[doc.path] or {}) else nil,
		}
		table.insert(records, record)
	end
	return {
		version = 1,
		target = targetId,
		documents = runtime.jsonArray(records),
		problems = if problems then runtime.jsonArray(problems.all) else nil,
		notices = if notices and #notices > 0 then runtime.jsonArray(notices) else nil,
	}
end

-- Encodes a `schemas/documents.json` payload as one JSON line.
function docs.renderJson(payload: schema.DocumentsOutput): string
	return runtime.jsonEncode(payload)
end

type TargetContext = {
	target: schema.Target,
	targetFile: string,
	checkout: string,
	planningDir: string,
	seatsDir: string,
	seats: { schema.LoadedSeat },
	seatsByKey: { [string]: schema.LoadedSeat },
	registry: KindRegistry,
}

local function packOptionsFor(targetFile: string, root: string, cliRoot: string, person: (string | false)?): schema.PackForOptions
	if schema.locate.isSeat(targetFile) then
		return { root = root, targetFile = targetFile, packs = `{root}/packs`, person = person }
	end
	local normFile = schema.locate.absolute(targetFile)
	local base = string.match(normFile, "^(.*)/targets/[^/]+$") or cliRoot
	return { root = base, targetFile = targetFile, packs = `{root}/packs`, person = person }
end

local function loadTargetContext(
	subject: string,
	root: string,
	cliRoot: string,
	person: (string | false)?
): (TargetContext?, { string })
	local targetFile = schema.locate.target(cliRoot, subject)
	local target, targetIssues = schema.load.target(targetFile)
	if not target then
		return nil, targetIssues
	end
	local opts = packOptionsFor(targetFile, root, cliRoot, person)
	local active, activeIssues = schema.load.activePacks(target, opts)
	if not active then
		return nil, activeIssues
	end
	local reg, regIssues = docs.registry(active.packs)
	if not reg then
		return nil, regIssues
	end
	local checkout = schema.locate.checkout(target, targetFile, cliRoot)
	local planningDir = docs.planningRoot(checkout, target)
	local seatsDir = docs.seatsRoot(checkout, targetFile)
	local seatsByKey: { [string]: schema.LoadedSeat } = {}
	for _, seat in active.seats do
		seatsByKey[seat.key] = seat
	end
	return {
		target = target,
		targetFile = targetFile,
		checkout = checkout,
		planningDir = planningDir,
		seatsDir = seatsDir,
		seats = active.seats,
		seatsByKey = seatsByKey,
		registry = reg,
	},
		{}
end

local function relativeUnder(fullPath: string, baseDir: string): string?
	local absFull = normalizePath(schema.locate.absolute(fullPath))
	local absBase = normalizePath(schema.locate.absolute(baseDir))
	local prefix = string.lower(absBase) .. "/"
	if string.sub(string.lower(absFull), 1, #prefix) == prefix then
		return string.sub(absFull, #absBase + 2)
	end
	return nil
end

local function classifyFile(
	ctx: TargetContext,
	orderedSeats: { schema.LoadedSeat },
	fullPath: string,
	fallbackRel: string
): (string, string, string?, string?)
	for _, seat in orderedSeats do
		local seatDir = `{ctx.seatsDir}/{seat.key}`
		local underSeat = relativeUnder(fullPath, seatDir)
		if underSeat then
			return underSeat, fullPath, seat.key, seatDir
		end
	end
	local underPlan = relativeUnder(fullPath, ctx.planningDir)
	if underPlan then
		return underPlan, fullPath, nil, ctx.planningDir
	end
	return fallbackRel, fullPath, nil, nil
end

local function resolveDocumentFile(
	ctx: TargetContext,
	argPath: string
): (string?, string?, string?, string?, string?)
	local normArg = normalizePath(argPath)
	local orderedSeats = table.clone(ctx.seats)
	table.sort(orderedSeats, function(a: schema.LoadedSeat, b: schema.LoadedSeat): boolean
		if #a.key ~= #b.key then
			return #a.key > #b.key
		end
		return a.key < b.key
	end)

	for _, seat in orderedSeats do
		local seatPrefix = seat.key .. "/"
		if string.sub(normArg, 1, #seatPrefix) == seatPrefix then
			local rel = string.sub(normArg, #seatPrefix + 1)
			local seatDir = `{ctx.seatsDir}/{seat.key}`
			local candidate = `{seatDir}/{rel}`
			if runtime.isFile(candidate) then
				return rel, candidate, seat.key, seatDir, nil
			end
		end
	end

	local underPlanning = `{ctx.planningDir}/{normArg}`
	if runtime.isFile(underPlanning) then
		return normArg, underPlanning, nil, ctx.planningDir, nil
	end

	local underCheckout = `{normalizePath(ctx.checkout)}/{normArg}`
	if runtime.isFile(underCheckout) then
		local rel, full, seatKey, rootDir = classifyFile(ctx, orderedSeats, underCheckout, normArg)
		return rel, full, seatKey, rootDir, nil
	end

	local jigDir = normalizePath(schema.locate.parentDir(ctx.seatsDir))
	local underJig = `{jigDir}/{normArg}`
	if runtime.isFile(underJig) then
		local rel, full, seatKey, rootDir = classifyFile(ctx, orderedSeats, underJig, normArg)
		return rel, full, seatKey, rootDir, nil
	end

	if runtime.isFile(normArg) then
		local rel, full, seatKey, rootDir = classifyFile(ctx, orderedSeats, normArg, normArg)
		return rel, full, seatKey, rootDir, nil
	end

	-- Fall back to resolving a bare seat pack name prefix (e.g. `a/note.md` for `@lib/a`).
	local barePrefix, bareRel = string.match(normArg, "^([^/@]+)/(.+)$")
	if barePrefix and bareRel then
		local matchedSeats: { { seat: schema.LoadedSeat, full: string, dir: string } } = {}
		local sameBareSeats: { string } = {}
		for _, seat in ctx.seats do
			if schema.packid.bareName(seat.pack.pack.id) == barePrefix then
				table.insert(sameBareSeats, seat.key)
				local seatDir = `{ctx.seatsDir}/{seat.key}`
				local candidate = `{seatDir}/{bareRel}`
				if runtime.isFile(candidate) then
					table.insert(matchedSeats, { seat = seat, full = candidate, dir = seatDir })
				end
			end
		end
		if #sameBareSeats > 1 and #matchedSeats > 0 then
			table.sort(sameBareSeats)
			return nil, nil, nil, nil, `seat "{barePrefix}" in "{argPath}" is ambiguous; candidates: {table.concat(sameBareSeats, ", ")}`
		elseif #matchedSeats == 1 then
			local hit = matchedSeats[1]
			return bareRel, hit.full, hit.seat.key, hit.dir, nil
		end
	end

	return nil, nil, nil, nil, nil
end

local function printUsage(): number
	for index, line in docs.USAGE do
		local prefix = if index == 1 then "usage: " else "       "
		runtime.eprint(`{prefix}{line}`)
	end
	return 2
end

-- Entry point for `lune run jig docs ...`.
function docs.command(args: { string }, root: string, options: CommandOptions?): number
	local opts = options or ({} :: CommandOptions)
	local cliRoot = opts.cliRoot or root
	local writeLine = opts.write or runtime.print
	local verb = args[1]
	if verb ~= "list" and verb ~= "show" and verb ~= "check" and verb ~= "import" then
		return printUsage()
	end

	local positional: { string } = {}
	local kindFilter: string? = nil
	local formatArg: string? = nil
	local asKind: string? = nil
	local toSeat: string? = nil
	local dryRun = false
	local index = 2
	while index <= #args do
		local arg = args[index]
		if arg == "--kind" then
			if (verb ~= "list" and verb ~= "check") or kindFilter ~= nil or args[index + 1] == nil or args[index + 1] == "" then
				return printUsage()
			end
			kindFilter = args[index + 1]
			index += 2
		elseif arg == "--format" then
			local value = args[index + 1]
			if verb == "import" or formatArg ~= nil or (value ~= "text" and value ~= "json") then
				return printUsage()
			end
			formatArg = value
			index += 2
		elseif arg == "--as" then
			if verb ~= "import" or asKind ~= nil or args[index + 1] == nil or args[index + 1] == "" then
				return printUsage()
			end
			asKind = args[index + 1]
			index += 2
		elseif arg == "--to" then
			if verb ~= "import" or toSeat ~= nil or args[index + 1] == nil or args[index + 1] == "" then
				return printUsage()
			end
			toSeat = args[index + 1]
			index += 2
		elseif arg == "--dry-run" then
			if verb ~= "import" or dryRun then
				return printUsage()
			end
			dryRun = true
			index += 1
		elseif string.sub(arg, 1, 2) == "--" then
			return printUsage()
		else
			table.insert(positional, arg)
			index += 1
		end
	end
	local format = formatArg or "text"

	if (verb == "list" or verb == "check") and #positional ~= 1 then
		return printUsage()
	elseif verb == "show" and #positional ~= 2 then
		return printUsage()
	elseif verb == "import" and (#positional ~= 2 or asKind == nil) then
		return printUsage()
	end

	local ctx, loadIssues = loadTargetContext(positional[1], root, cliRoot, opts.person)
	if not ctx then
		for _, issue in loadIssues do
			writeLine(issue)
		end
		return 1
	end
	local target = ctx.target
	local reg = ctx.registry

	if verb == "import" then
		local resolvedKind, kindErr = docs.resolveKind(reg, asKind :: string)
		if not resolvedKind then
			writeLine(kindErr or `unknown kind "{asKind}"`)
			return 1
		end
		local rep, importErr = docsImport.run(ctx, {
			sourceDir = positional[2],
			targetKind = resolvedKind,
			toSeat = toSeat,
			dryRun = dryRun,
		}, {
			parse = docs.parse,
			checkDocument = docs.checkDocument,
			isKind = docs.isKind,
			discoverAll = docs.discoverAll,
		})
		if not rep then
			writeLine(importErr or "import failed")
			return 1
		end
		for _, line in docsImport.renderReport(rep) do
			writeLine(line)
		end
		return if #rep.failed > 0 then 1 else 0
	end

	local filterEntry: schema.LoadedKind? = nil
	if kindFilter then
		local resolved, err = docs.resolveKind(reg, kindFilter)
		if not resolved then
			writeLine(err or `unknown kind "{kindFilter}"`)
			return 1
		end
		filterEntry = resolved
	end

	local runDirs = docsIndex.runsDirs(root, opts.runs)
	local function deriveStatuses(
		items: { Document },
		allDocs: { Document },
		analysis: Analysis
	): { [string]: schema.DocumentStatus }
		local statuses: { [string]: schema.DocumentStatus } = {}
		local runner = plug.new({
			target = target,
			targetFile = ctx.targetFile,
			checkout = ctx.checkout,
			buildIndex = function(): Index
				return docsIndex.build(target, ctx.targetFile, ctx.checkout, ctx.planningDir, allDocs, analysis, runDirs)
			end,
		})
		local ok, err = pcall(function()
			for _, doc in items do
				if not doc.frontmatterError and doc.kind then
					local loaded = reg.byQualified[doc.kind]
					if loaded and loaded.status then
						statuses[doc.path] = runner.derive(doc, loaded.status)
					end
				end
			end
		end)
		runner.cleanup()
		if not ok then
			error(err, 0)
		end
		return statuses
	end

	if verb == "list" then
		local allDocs = docs.discoverAll(ctx.planningDir, ctx.seatsDir, ctx.seats)
		local analysis = docsIndex.analyze(allDocs, reg, ctx.planningDir)
		local matching: { Document } = {}
		for _, doc in allDocs do
			if not filterEntry or docs.isKind(reg, doc.kind, filterEntry) then
				table.insert(matching, doc)
			end
		end
		local statuses = deriveStatuses(matching, allDocs, analysis)
		if format == "json" then
			writeLine(docs.renderJson(docs.buildJson(target.id, matching, analysis, statuses, nil, reg)))
		else
			for _, line in docs.renderList(matching, statuses, reg) do
				writeLine(line)
			end
		end
		return 0
	elseif verb == "show" then
		local rel, full, seatKey, rootDir, resolveErr = resolveDocumentFile(ctx, positional[2])
		if resolveErr then
			writeLine(resolveErr)
			return 1
		end
		if not rel or not full then
			writeLine(`document does not exist: {positional[2]}`)
			return 1
		end
		local doc = docs.parse(runtime.readFile(full), rel, full, seatKey, rootDir)
		if not doc then
			local display = if seatKey then `{seatKey}/{rel}` else rel
			writeLine(`{display}: not a document (front matter names no kind)`)
			return 1
		end
		local allDocs = docs.discoverAll(ctx.planningDir, ctx.seatsDir, ctx.seats)
		local seenDoc = false
		for _, existing in allDocs do
			if existing.path == doc.path then
				seenDoc = true
				break
			end
		end
		if not seenDoc then
			table.insert(allDocs, doc)
			table.sort(allDocs, function(a: Document, b: Document): boolean
				if a.path ~= b.path then
					return a.path < b.path
				end
				return a.file < b.file
			end)
		end
		local analysis = docsIndex.analyze(allDocs, reg, ctx.planningDir)
		local statuses = deriveStatuses({ doc }, allDocs, analysis)
		if format == "json" then
			writeLine(docs.renderJson(docs.buildJson(target.id, { doc }, analysis, statuses, nil, reg)))
		else
			local loadedKind = if doc.kind then reg.byQualified[doc.kind] else nil
			for _, line in docs.renderShow(doc, statuses[doc.path], analysis.keysByDoc[doc.path], analysis.referencesByDoc[doc.path], loadedKind) do
				writeLine(line)
			end
		end
		return 0
	else
		local allDocs = docs.discoverAll(ctx.planningDir, ctx.seatsDir, ctx.seats)
		local analysis = docsIndex.analyze(allDocs, reg, ctx.planningDir)
		local matching: { Document } = {}
		local allProblems: { string } = {}
		local problemsByDoc: { [string]: { string } } = {}
		for _, doc in allDocs do
			if not filterEntry or docs.isKind(reg, doc.kind, filterEntry) then
				table.insert(matching, doc)
				local docProblems = docs.checkDocument(doc, reg, ctx.seatsByKey)
				for _, extra in analysis.problemsByDoc[doc.path] or {} do
					table.insert(docProblems, extra)
				end
				problemsByDoc[doc.path] = docProblems
				for _, problem in docProblems do
					table.insert(allProblems, problem)
				end
			end
		end
		local seatProblems, seatNotices = docs.auditSeats(ctx.seatsDir, ctx.seats)
		for _, problem in seatProblems do
			table.insert(allProblems, problem)
		end
		if format == "json" then
			local statuses = deriveStatuses(matching, allDocs, analysis)
			writeLine(
				docs.renderJson(
					docs.buildJson(
						target.id,
						matching,
						analysis,
						statuses,
						{ all = allProblems, byDoc = problemsByDoc },
						reg,
						seatNotices
					)
				)
			)
			return if #allProblems > 0 then 1 else 0
		end
		if #allProblems > 0 then
			for _, problem in allProblems do
				writeLine(problem)
			end
			for _, notice in seatNotices do
				writeLine(`notice: {notice}`)
			end
			return 1
		end
		for _, notice in seatNotices do
			writeLine(`notice: {notice}`)
		end
		writeLine(`{#matching} document(s) checked for {target.id}, 0 problem(s)`)
		return 0
	end
end

return table.freeze(docs)
