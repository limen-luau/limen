--!strict
-- Typed Markdown documents declared by pack kinds: discovery under a target's
-- planning root, kind resolution (including specialization inheritance and
-- bare-id disambiguation), validation against each kind's front matter schema
-- and ordered sections, and the `jig docs` commands.
--
--   lune run jig docs list <target> [--kind <id>]
--   lune run jig docs show <target> <path>
--   lune run jig docs check <target> [--kind <id>]

local frontmatter = require("@self/frontmatter")
local runtime = require("@runtime")
local schema = require("@schema")

local docs = {}

docs.USAGE = {
	"lune run jig docs list <target> [--kind <id>]",
	"lune run jig docs show <target> <path>",
	"lune run jig docs check <target> [--kind <id>]",
}

export type Section = frontmatter.Section

export type Document = {
	-- Path relative to the target's planning root, `/`-separated.
	path: string,
	-- Full path on disk.
	file: string,
	kind: string?,
	version: string?,
	title: string?,
	frontmatter: { [string]: unknown },
	frontmatterError: string?,
	sections: { Section },
}

export type KindRegistry = {
	byQualified: { [string]: schema.LoadedKind },
	byBare: { [string]: { schema.LoadedKind } },
	all: { schema.LoadedKind },
}

export type CommandOptions = {
	cliRoot: string?,
	person: (string | false)?,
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

-- Where a target's planning documents live inside its checkout.
function docs.planningRoot(checkout: string, target: schema.Target): string
	local planning: schema.Planning = target.planning or {}
	local root = planning.root or ".artifacts"
	return `{normalizePath(checkout)}/{root}`
end

-- Builds a kind registry across one or more loaded packs (for example a
-- target's pack and its seated packs). Identical definitions shared through
-- common dependencies are deduplicated; conflicting definitions for one
-- qualified `<pack>/<kind>` name are reported as issues.
function docs.registry(packs: { schema.LoadedPack }): (KindRegistry?, { string })
	local byQualified: { [string]: schema.LoadedKind } = {}
	local byBare: { [string]: { schema.LoadedKind } } = {}
	local issues: { string } = {}

	for _, loaded in packs do
		for _, id in sortedKeys(loaded.kinds) do
			local entry = loaded.kinds[id]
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

	return {
		byQualified = byQualified,
		byBare = byBare,
		all = all,
	},
		{}
end

-- Resolves a qualified (`<pack>/<kind>`) or bare (`<kind>`) identifier.
-- A bare id succeeds when unambiguous and errors naming every candidate otherwise.
function docs.resolveKind(reg: KindRegistry, ref: string): (schema.LoadedKind?, string?)
	if string.find(ref, "/", 1, true) then
		local found = reg.byQualified[ref]
		if found then
			return found, nil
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
-- key are not documents and return nil so existing planning files stay untouched.
function docs.parse(source: string, relPath: string, fullPath: string?): Document?
	local parsed = frontmatter.parseDocument(source)
	if not parsed.hasFrontmatter or not parsed.hasKindKey then
		return nil
	end
	local fm = parsed.frontmatter or {}
	return {
		path = normalizePath(relPath),
		file = fullPath or relPath,
		kind = if typeof(fm.kind) == "string" then fm.kind :: string else nil,
		version = if typeof(fm.version) == "string" then fm.version :: string else nil,
		title = parsed.title,
		frontmatter = fm,
		frontmatterError = parsed.frontmatterError,
		sections = parsed.sections,
	}
end

-- Recursively discovers every document (`.md` file with a `kind` front matter
-- field) under `planningDir`, sorted by relative path.
function docs.discover(planningDir: string): { Document }
	local out: { Document } = {}
	if not runtime.isDir(planningDir) then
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
	walk(planningDir, "")
	table.sort(relPaths)
	for _, rel in relPaths do
		local full = `{planningDir}/{rel}`
		local doc = docs.parse(runtime.readFile(full), rel, full)
		if doc then
			table.insert(out, doc)
		end
	end
	return out
end

-- Validates one document's front matter and ordered sections against its kind.
-- Every returned line starts with the document's relative path.
function docs.checkDocument(doc: Document, reg: KindRegistry): { string }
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

-- Formats documents for `jig docs list`.
function docs.renderList(items: { Document }): { string }
	local lines: { string } = {}
	for _, doc in items do
		local kindText = doc.kind or formatScalar(doc.frontmatter.kind)
		local verText = doc.version or (if doc.frontmatter.version ~= nil then formatScalar(doc.frontmatter.version) else "-")
		local titleText = doc.title or ""
		if titleText ~= "" then
			table.insert(lines, `{doc.path}\t{kindText}\t{verText}\t{titleText}`)
		else
			table.insert(lines, `{doc.path}\t{kindText}\t{verText}`)
		end
	end
	return lines
end

-- Formats one document for `jig docs show`.
function docs.renderShow(doc: Document): { string }
	local lines: { string } = {}
	table.insert(lines, `path: {doc.path}`)
	table.insert(lines, `kind: {doc.kind or formatScalar(doc.frontmatter.kind)}`)
	table.insert(lines, `version: {doc.version or (if doc.frontmatter.version ~= nil then formatScalar(doc.frontmatter.version) else "-")}`)
	if doc.title then
		table.insert(lines, `title: {doc.title}`)
	end
	table.insert(lines, "fields:")
	local keys = sortedKeys(doc.frontmatter)
	if #keys == 0 then
		table.insert(lines, "  (none)")
	else
		for _, key in keys do
			table.insert(lines, `  {key}: {formatScalar(doc.frontmatter[key])}`)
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
): (schema.Target?, string?, string?, KindRegistry?, { string })
	local targetFile = schema.locate.target(cliRoot, subject)
	local target, targetIssues = schema.load.target(targetFile)
	if not target then
		return nil, nil, nil, nil, targetIssues
	end
	local opts = packOptionsFor(targetFile, root, cliRoot, person)
	local loadedPack, packIssues = schema.load.packFor(target, opts)
	if not loadedPack then
		return nil, nil, nil, nil, packIssues
	end
	local seats, seatIssues = schema.load.seats(target, {
		root = opts.root,
		packs = opts.packs,
		targetFile = targetFile,
	})
	if not seats then
		return nil, nil, nil, nil, seatIssues
	end
	local allPacks: { schema.LoadedPack } = { loadedPack }
	for _, seat in seats do
		table.insert(allPacks, seat.pack)
	end
	local reg, regIssues = docs.registry(allPacks)
	if not reg then
		return nil, nil, nil, nil, regIssues
	end
	local checkout = schema.locate.checkout(target, targetFile, cliRoot)
	local planningDir = docs.planningRoot(checkout, target)
	return target, checkout, planningDir, reg, {}
end

local function resolveDocumentFile(planningDir: string, checkout: string, argPath: string): (string?, string?)
	local normArg = normalizePath(argPath)
	local underPlanning = `{planningDir}/{normArg}`
	if runtime.isFile(underPlanning) then
		return normArg, underPlanning
	end
	local underCheckout = `{normalizePath(checkout)}/{normArg}`
	if runtime.isFile(underCheckout) then
		local planPrefix = `{normalizePath(planningDir)}/`
		local rel = if string.sub(string.lower(underCheckout), 1, #planPrefix) == string.lower(planPrefix)
			then string.sub(underCheckout, #planPrefix + 1)
			else normArg
		return rel, underCheckout
	end
	if runtime.isFile(normArg) then
		local absArg = normalizePath(schema.locate.absolute(normArg))
		local absPlan = `{normalizePath(schema.locate.absolute(planningDir))}/`
		local rel = if string.sub(string.lower(absArg), 1, #absPlan) == string.lower(absPlan)
			then string.sub(absArg, #absPlan + 1)
			else normArg
		return rel, normArg
	end
	return nil, nil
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
	local verb = args[1]
	if verb ~= "list" and verb ~= "show" and verb ~= "check" then
		return printUsage()
	end

	local positional: { string } = {}
	local kindFilter: string? = nil
	local index = 2
	while index <= #args do
		local arg = args[index]
		if arg == "--kind" then
			if verb == "show" or kindFilter ~= nil or args[index + 1] == nil or args[index + 1] == "" then
				return printUsage()
			end
			kindFilter = args[index + 1]
			index += 2
		elseif string.sub(arg, 1, 2) == "--" then
			return printUsage()
		else
			table.insert(positional, arg)
			index += 1
		end
	end

	if (verb == "list" or verb == "check") and #positional ~= 1 then
		return printUsage()
	elseif verb == "show" and #positional ~= 2 then
		return printUsage()
	end

	local target, checkout, planningDir, reg, loadIssues = loadTargetContext(positional[1], root, cliRoot, opts.person)
	if not target or not checkout or not planningDir or not reg then
		for _, issue in loadIssues do
			runtime.print(issue)
		end
		return 1
	end

	local filterEntry: schema.LoadedKind? = nil
	if kindFilter then
		local resolved, err = docs.resolveKind(reg, kindFilter)
		if not resolved then
			runtime.print(err or `unknown kind "{kindFilter}"`)
			return 1
		end
		filterEntry = resolved
	end

	if verb == "list" then
		local found = docs.discover(planningDir)
		local matching: { Document } = {}
		for _, doc in found do
			if not filterEntry or docs.isKind(reg, doc.kind, filterEntry) then
				table.insert(matching, doc)
			end
		end
		for _, line in docs.renderList(matching) do
			runtime.print(line)
		end
		return 0
	elseif verb == "show" then
		local rel, full = resolveDocumentFile(planningDir, checkout, positional[2])
		if not rel or not full then
			runtime.print(`document does not exist: {positional[2]}`)
			return 1
		end
		local doc = docs.parse(runtime.readFile(full), rel, full)
		if not doc then
			runtime.print(`{rel}: not a document (front matter names no kind)`)
			return 1
		end
		for _, line in docs.renderShow(doc) do
			runtime.print(line)
		end
		return 0
	else
		local found = docs.discover(planningDir)
		local checked = 0
		local problems: { string } = {}
		for _, doc in found do
			if not filterEntry or docs.isKind(reg, doc.kind, filterEntry) then
				checked += 1
				for _, problem in docs.checkDocument(doc, reg) do
					table.insert(problems, problem)
				end
			end
		end
		if #problems > 0 then
			for _, problem in problems do
				runtime.print(problem)
			end
			return 1
		end
		runtime.print(`{checked} document(s) checked for {target.id}, 0 problem(s)`)
		return 0
	end
end

return table.freeze(docs)
