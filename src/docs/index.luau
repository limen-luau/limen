--!strict
-- Document corpus analysis and index builder: key uniqueness across kinds and
-- descendants, cross-document reference resolution, relative body-link
-- verification, target run collection from jig's runs home, and the `{index}`
-- JSON structure handed to status plugs.

local frontmatter = require("./frontmatter")
local runtime = require("@runtime")
local schema = require("@schema")
local summary = require("@queue/summary")
local workflow = require("@workflow")
local workspace = require("@workspace")

export type Document = {
	-- Logical path (`/`-separated): relative to its root folder, prefixed by
	-- the seat key for documents discovered inside a seat folder.
	path: string,
	-- Full path on disk.
	file: string,
	-- Seat key when discovered inside a seat folder, nil otherwise.
	seat: string?,
	-- Root folder the document was discovered under, for relative body links.
	root: string?,
	-- Path relative to `root`, `/`-separated (without any seat key prefix).
	relPath: string?,
	kind: string?,
	version: string?,
	title: string?,
	frontmatter: { [string]: unknown },
	frontmatterError: string?,
	hasStatusKey: boolean,
	sections: { frontmatter.Section },
	links: { frontmatter.Link },
}

export type KindRegistry = {
	byQualified: { [string]: schema.LoadedKind },
	byBare: { [string]: { schema.LoadedKind } },
	packsByBare: { [string]: { string } }?,
	all: { schema.LoadedKind },
}

export type Analysis = {
	keysByDoc: { [string]: schema.DocumentKey },
	referencesByDoc: { [string]: { [string]: schema.DocumentReferenceTarget } },
	problemsByDoc: { [string]: { string } },
	unresolvedRefsByDoc: { [string]: { string } },
}

export type RunIntegration = {
	strategy: string,
	done: boolean,
	branch: string?,
	base: string?,
	from: string?,
	to: string?,
	head: string?,
	reason: string?,
}

export type IndexRun = {
	id: string,
	briefId: string?,
	briefPath: string?,
	brief: { [string]: unknown }?,
	started: string?,
	outcome: string,
	integration: RunIntegration,
	closed: string?,
}

export type IndexDocument = {
	path: string,
	file: string,
	kind: string?,
	version: string?,
	title: string?,
	key: schema.DocumentKey?,
	fields: { [string]: unknown },
	references: { [string]: schema.DocumentReferenceTarget },
}

export type Index = {
	version: number,
	target: string,
	root: string,
	documents: { IndexDocument },
	runs: { IndexRun },
}

local index = {}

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

local function pathKey(path: string): string
	return string.lower((string.gsub(workspace.normalize(path), "/+$", "")))
end

local function isScalarKey(value: unknown): boolean
	if typeof(value) == "string" then
		return value ~= ""
	end
	if typeof(value) == "number" then
		return value == value and value ~= math.huge and value ~= -math.huge
	end
	return false
end

local function keyTag(value: schema.DocumentKey): string
	if typeof(value) == "number" then
		return "n:" .. string.format("%.17g", value)
	end
	return "s:" .. (value :: string)
end

local function formatKey(value: unknown): string
	if typeof(value) == "string" then
		return string.format("%q", value :: string)
	end
	return tostring(value)
end

local function isArrayTable(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end
	local tbl = value :: { [unknown]: unknown }
	if next(tbl) == nil then
		return true
	end
	local count = 0
	for k in tbl do
		if typeof(k) ~= "number" or k < 1 or math.floor(k) ~= k then
			return false
		end
		count += 1
	end
	return count == #tbl
end

-- Highest ancestor of `loaded` (or `loaded` itself) that declares a key field,
-- defining the uniqueness scope shared by a kind and all of its descendants.
local function keyScopeKind(reg: KindRegistry, loaded: schema.LoadedKind): string?
	if not loaded.key then
		return nil
	end
	for i = #loaded.ancestors, 1, -1 do
		local anc = reg.byQualified[loaded.ancestors[i]]
		if anc and anc.key ~= nil then
			return anc.qualified
		end
	end
	return loaded.qualified
end

local function addProblem(map: { [string]: { string } }, docPath: string, message: string)
	local bucket = map[docPath]
	if not bucket then
		bucket = {}
		map[docPath] = bucket
	end
	table.insert(bucket, message)
end

-- Resolves a relative Markdown link target against `docPath` within `docRoot`.
-- Returns nil for external URLs, fragment-only links, absolute paths, or links
-- that step above `docRoot`.
local function resolveBodyLink(docPath: string, rawTarget: string): string?
	local target = string.match(rawTarget, "^%s*(.-)%s*$") or ""
	if target == "" then
		return nil
	end
	if string.sub(target, 1, 1) == "#" or string.sub(target, 1, 1) == "/" then
		return nil
	end
	if string.match(target, "^[A-Za-z][A-Za-z0-9+%.%-]*:") then
		return nil
	end
	local clean = string.match(target, "^([^#?]*)") or ""
	if clean == "" then
		return nil
	end
	clean = string.gsub(clean, "\\", "/")
	local stack: { string } = {}
	local docDir = string.match(docPath, "^(.*)/[^/]+$")
	if docDir and docDir ~= "" then
		for part in string.gmatch(docDir, "[^/]+") do
			table.insert(stack, part)
		end
	end
	for part in string.gmatch(clean, "[^/]+") do
		if part == "." then
			continue
		elseif part == ".." then
			if #stack == 0 then
				return nil
			end
			table.remove(stack)
		else
			table.insert(stack, part)
		end
	end
	if #stack == 0 then
		return nil
	end
	return table.concat(stack, "/")
end

local function decodePercent(path: string): string
	return (string.gsub(path, "%%(%x%x)", function(hex: string): string
		local code = tonumber(hex, 16)
		return if code then string.char(code) else "%" .. hex
	end))
end

-- Analyzes the full discovered document set for keys, duplicate keys,
-- cross-document references (through specialization across all active packs),
-- and relative Markdown body links pointing under `docRoot`. Optional
-- `virtualFiles` (keyed by lowercased normalized full path) lets callers
-- validate pending documents not yet written to disk.
function index.analyze(
	allDocs: { Document },
	reg: KindRegistry,
	docRoot: string,
	virtualFiles: { [string]: boolean }?
): Analysis
	local keysByDoc: { [string]: schema.DocumentKey } = {}
	local referencesByDoc: { [string]: { [string]: schema.DocumentReferenceTarget } } = {}
	local problemsByDoc: { [string]: { string } } = {}
	local unresolvedRefsByDoc: { [string]: { string } } = {}

	local keyspaces: { [string]: { [string]: { Document } } } = {}
	local byKindKey: { [string]: { [string]: { Document } } } = {}

	local function registerKindKey(kindName: string, tag: string, doc: Document)
		local perKind = byKindKey[kindName]
		if not perKind then
			perKind = {}
			byKindKey[kindName] = perKind
		end
		local list = perKind[tag]
		if not list then
			list = {}
			perKind[tag] = list
		end
		table.insert(list, doc)
	end

	for _, doc in allDocs do
		if doc.frontmatterError or not doc.kind then
			continue
		end
		local loaded = reg.byQualified[doc.kind]
		if not loaded or not loaded.key then
			continue
		end
		local rawKey = doc.frontmatter[loaded.key]
		if not isScalarKey(rawKey) then
			continue
		end
		local keyVal = rawKey :: schema.DocumentKey
		local tag = keyTag(keyVal)
		keysByDoc[doc.path] = keyVal

		local scope = keyScopeKind(reg, loaded)
		if scope then
			local space = keyspaces[scope]
			if not space then
				space = {}
				keyspaces[scope] = space
			end
			local bucket = space[tag]
			if not bucket then
				bucket = {}
				space[tag] = bucket
			end
			table.insert(bucket, doc)
		end

		registerKindKey(loaded.qualified, tag, doc)
		for _, anc in loaded.ancestors do
			registerKindKey(anc, tag, doc)
		end
	end

	-- Report duplicate keys within each kind keyspace (including descendants).
	for _, scope in sortedKeys(keyspaces) do
		local space = keyspaces[scope]
		for _, tag in sortedKeys(space) do
			local bucket = space[tag]
			if #bucket > 1 then
				for _, doc in bucket do
					local others: { string } = {}
					for _, other in bucket do
						if other.path ~= doc.path then
							table.insert(others, other.path)
						end
					end
					table.sort(others)
					local keyVal = keysByDoc[doc.path]
					addProblem(
						problemsByDoc,
						doc.path,
						`{doc.path}: duplicate key {formatKey(keyVal)} for {scope} (also in {table.concat(others, ", ")})`
					)
				end
			end
		end
	end

	-- Resolve declared references and report missing or ambiguous targets.
	for _, doc in allDocs do
		local resolved: { [string]: schema.DocumentReferenceTarget } = {}
		referencesByDoc[doc.path] = resolved
		if doc.frontmatterError or not doc.kind then
			continue
		end
		local loaded = reg.byQualified[doc.kind]
		if not loaded then
			continue
		end
		for _, fieldName in sortedKeys(loaded.references) do
			local refSpec = loaded.references[fieldName]
			local rawVal = doc.frontmatter[fieldName]
			if rawVal == nil then
				continue
			end
			local targetKind = reg.byQualified[refSpec.kind]
			if not targetKind then
				addProblem(
					problemsByDoc,
					doc.path,
					`{doc.path}: frontmatter.{fieldName}: references unknown kind "{refSpec.kind}"`
				)
				continue
			end
			if not targetKind.key then
				addProblem(
					problemsByDoc,
					doc.path,
					`{doc.path}: frontmatter.{fieldName}: target kind "{refSpec.kind}" declares no key`
				)
				continue
			end
			local lookup: { [string]: { Document } } = byKindKey[targetKind.qualified] or {}
			if refSpec.many == true then
				if not isArrayTable(rawVal) then
					addProblem(
						problemsByDoc,
						doc.path,
						`{doc.path}: frontmatter.{fieldName}: expected a list of keys referencing "{refSpec.kind}"`
					)
					continue
				end
				local emptyPaths: { string } = {}
				local paths = runtime.jsonArray(emptyPaths)
				for idx, item in rawVal :: { unknown } do
					if not isScalarKey(item) then
						addProblem(
							problemsByDoc,
							doc.path,
							`{doc.path}: frontmatter.{fieldName}[{idx}]: expected a key referencing "{refSpec.kind}"`
						)
					else
						local matches = lookup[keyTag(item :: schema.DocumentKey)]
						if not matches or #matches == 0 then
							local msg = `{doc.path}: frontmatter.{fieldName}[{idx}]: unresolved reference {formatKey(item)} (no {refSpec.kind} document has {targetKind.key} = {formatKey(item)})`
							addProblem(problemsByDoc, doc.path, msg)
							addProblem(unresolvedRefsByDoc, doc.path, msg)
						elseif #matches > 1 then
							addProblem(
								problemsByDoc,
								doc.path,
								`{doc.path}: frontmatter.{fieldName}[{idx}]: ambiguous reference {formatKey(item)} matches multiple {refSpec.kind} documents`
							)
						else
							table.insert(paths, matches[1].path)
						end
					end
				end
				resolved[fieldName] = paths
			else
				if not isScalarKey(rawVal) then
					addProblem(
						problemsByDoc,
						doc.path,
						`{doc.path}: frontmatter.{fieldName}: expected a key referencing "{refSpec.kind}"`
					)
				else
					local matches = lookup[keyTag(rawVal :: schema.DocumentKey)]
					if not matches or #matches == 0 then
						local msg = `{doc.path}: frontmatter.{fieldName}: unresolved reference {formatKey(rawVal)} (no {refSpec.kind} document has {targetKind.key} = {formatKey(rawVal)})`
						addProblem(problemsByDoc, doc.path, msg)
						addProblem(unresolvedRefsByDoc, doc.path, msg)
					elseif #matches > 1 then
						addProblem(
							problemsByDoc,
							doc.path,
							`{doc.path}: frontmatter.{fieldName}: ambiguous reference {formatKey(rawVal)} matches multiple {refSpec.kind} documents`
						)
					else
						resolved[fieldName] = matches[1].path
					end
				end
			end
		end
	end

	-- Verify relative Markdown body links within each document's own root.
	local defaultRoot = normalizePath(docRoot)
	local function fileExists(full: string): boolean
		if runtime.isFile(full) or runtime.isDir(full) then
			return true
		end
		return virtualFiles ~= nil and virtualFiles[pathKey(full)] == true
	end
	for _, doc in allDocs do
		local baseRoot = if doc.root then normalizePath(doc.root) else defaultRoot
		local baseRel = doc.relPath or doc.path
		for _, link in doc.links do
			local resolvedRel = resolveBodyLink(baseRel, link.target)
			if resolvedRel then
				local full = `{baseRoot}/{resolvedRel}`
				local exists = fileExists(full)
				if not exists then
					local decodedRel = decodePercent(resolvedRel)
					if decodedRel ~= resolvedRel then
						local decodedFull = `{baseRoot}/{decodedRel}`
						exists = fileExists(decodedFull)
					end
				end
				if not exists then
					local displayTarget = if doc.seat then `{doc.seat}/{resolvedRel}` else resolvedRel
					addProblem(
						problemsByDoc,
						doc.path,
						`{doc.path}: broken link "{link.target}" (line {link.line}): {displayTarget} does not exist`
					)
				end
			end
		end
	end

	return {
		keysByDoc = keysByDoc,
		referencesByDoc = referencesByDoc,
		problemsByDoc = problemsByDoc,
		unresolvedRefsByDoc = unresolvedRefsByDoc,
	}
end

-- Whether `view` belongs to `target` (matched by checkout path or target file).
local function runBelongsToTarget(
	view: workflow.View,
	target: schema.Target,
	targetFile: string,
	checkout: string
): boolean
	local wantCheckout = pathKey(checkout)
	local wantFile = pathKey(schema.locate.absolute(targetFile))
	local wt = view.checkpoint.state.worktree
	if typeof(wt) == "table" and typeof(wt.checkout) == "string" and wt.checkout ~= "" then
		return pathKey(wt.checkout) == wantCheckout
	end
	local recordedFile = view.run.pins and view.run.pins.targetFile
	if typeof(recordedFile) == "string" and recordedFile ~= "" then
		if pathKey(schema.locate.absolute(recordedFile)) == wantFile then
			return true
		end
		if runtime.isFile(recordedFile) then
			local loaded = schema.load.target(recordedFile)
			if loaded then
				return pathKey(schema.locate.checkout(loaded, recordedFile, view.run.root)) == wantCheckout
			end
		end
		return false
	end
	local foundFile, foundId = schema.locate.forRun(view.run, view.checkpoint.state, nil, view.run.inputs)
	if foundFile then
		if pathKey(schema.locate.absolute(foundFile)) == wantFile then
			return true
		end
		if runtime.isFile(foundFile) then
			local loaded = schema.load.target(foundFile)
			if loaded then
				return pathKey(schema.locate.checkout(loaded, foundFile, view.run.root)) == wantCheckout
			end
		end
	end
	return foundId == target.id
		and pathKey(schema.locate.absolute(view.run.root))
			== pathKey(schema.locate.parentDir(schema.locate.parentDir(wantFile)))
end

local function briefIdOf(view: workflow.View): string?
	local pinned = view.run.pins and view.run.pins.brief
	if typeof(pinned) == "string" and pinned ~= "" then
		return pinned
	end
	local stateBrief = view.checkpoint.state.brief
	if typeof(stateBrief) == "table" and typeof(stateBrief.id) == "string" and stateBrief.id ~= "" then
		return stateBrief.id
	end
	local inputBrief = view.run.inputs and view.run.inputs.brief
	if typeof(inputBrief) == "string" and inputBrief ~= "" then
		local stem = string.match((string.gsub(inputBrief, "\\", "/")), "([^/]+)%.md$")
		if stem then
			return stem
		end
	end
	return nil
end

local function relativeTo(fullPath: string, baseDir: string): string?
	local normFull = workspace.normalize(fullPath)
	local normBase = string.gsub(workspace.normalize(baseDir), "/+$", "")
	local prefix = string.lower(normBase) .. "/"
	if string.sub(string.lower(normFull), 1, #prefix) == prefix then
		return string.sub(normFull, #normBase + 2)
	end
	return nil
end

local function briefPathOf(view: workflow.View, docRoot: string, checkout: string): string?
	local stateBrief = view.checkpoint.state.brief
	local raw: string? = nil
	if typeof(stateBrief) == "table" and typeof(stateBrief.path) == "string" and stateBrief.path ~= "" then
		raw = stateBrief.path
	elseif view.run.inputs and typeof(view.run.inputs.brief) == "string" and view.run.inputs.brief ~= "" then
		raw = view.run.inputs.brief
	end
	if not raw then
		return nil
	end
	local norm = workspace.normalize(raw)
	return relativeTo(norm, docRoot) or relativeTo(norm, checkout) or norm
end

local INTERNAL_BRIEF_KEYS: { [string]: boolean } = {
	sections = true,
	commands = true,
	failToPass = true,
	noWorse = true,
	flags = true,
	text = true,
	task = true,
	path = true,
	frontmatter = true,
	extra = true,
}

local function briefFrontmatterOf(view: workflow.View): { [string]: unknown }?
	local stateBrief = view.checkpoint.state.brief
	if typeof(stateBrief) == "table" then
		if typeof(stateBrief.text) == "string" and stateBrief.text ~= "" then
			local parsed = frontmatter.parseDocument(stateBrief.text)
			if parsed.frontmatter then
				return parsed.frontmatter
			end
		end
		if typeof(stateBrief.frontmatter) == "table" then
			return stateBrief.frontmatter :: { [string]: unknown }
		end
	end
	local candidateFiles: { string } = {}
	if typeof(stateBrief) == "table" and typeof(stateBrief.path) == "string" and stateBrief.path ~= "" then
		table.insert(candidateFiles, stateBrief.path)
	end
	if view.run.inputs and typeof(view.run.inputs.brief) == "string" and view.run.inputs.brief ~= "" then
		table.insert(candidateFiles, view.run.inputs.brief)
	end
	for _, file in candidateFiles do
		if runtime.isFile(file) then
			local ok, text = pcall(runtime.readFile, file)
			if ok and typeof(text) == "string" then
				local parsed = frontmatter.parseDocument(text)
				if parsed.frontmatter then
					return parsed.frontmatter
				end
			end
		end
	end
	if typeof(stateBrief) == "table" then
		local extracted: { [string]: unknown } = {}
		local anyField = false
		for key, value in stateBrief :: { [string]: unknown } do
			if typeof(key) == "string" and not INTERNAL_BRIEF_KEYS[key] then
				extracted[key] = value
				anyField = true
			end
		end
		if typeof(stateBrief.extra) == "table" then
			for key, value in stateBrief.extra :: { [string]: unknown } do
				if typeof(key) == "string" and extracted[key] == nil then
					extracted[key] = value
					anyField = true
				end
			end
		end
		if anyField then
			return extracted
		end
	end
	return nil
end

local function integrationOf(pins: { [string]: any }): RunIntegration
	local done = pins.integrated
	if typeof(done) ~= "table" then
		return { strategy = "none", done = false }
	end
	local strategy = if typeof(done.strategy) == "string" and done.strategy ~= "" then done.strategy else "none"
	return {
		strategy = strategy,
		done = done.done == true or strategy == "fast-forward",
		branch = if typeof(done.branch) == "string" and done.branch ~= "" then done.branch else nil,
		base = if typeof(done.base) == "string" and done.base ~= "" then done.base else nil,
		from = if typeof(done.from) == "string" and done.from ~= "" then done.from else nil,
		to = if typeof(done.to) == "string" and done.to ~= "" then done.to else nil,
		head = if typeof(done.head) == "string" and done.head ~= "" then done.head else nil,
		reason = if typeof(done.reason) == "string" and done.reason ~= "" then done.reason else nil,
	}
end

local function closedTimeOf(view: workflow.View): string?
	local eventsFile = `{view.dir}/events.jsonl`
	if runtime.isFile(eventsFile) then
		local ok, text = pcall(runtime.readFile, eventsFile)
		if ok and typeof(text) == "string" then
			local closedAt: string? = nil
			for line in string.gmatch(text, "[^\r\n]+") do
				if string.match(line, "%S") then
					local decOk, ev = pcall(runtime.jsonDecode, line)
					if decOk and typeof(ev) == "table" then
						local row = ev :: { [string]: unknown }
						if (row.kind == "run.finished" or row.kind == "run.stopped") and typeof(row.at) == "string" and row.at ~= "" then
							closedAt = row.at :: string
						end
					end
				end
			end
			if closedAt then
				return closedAt
			end
		end
	end
	local pins = view.run.pins
	if pins and typeof(pins.closed) == "string" and pins.closed ~= "" then
		return pins.closed
	end
	return nil
end

-- Resolves the runs directories to inspect for a target: explicit `runsDir`
-- when given, else `JIG_HOME/runs` when `JIG_HOME` is set, else `<root>/runs`
-- plus `<home>/.jig/runs` when `USERPROFILE` or `HOME` is set.
function index.runsDirs(root: string, explicitRuns: string?): { string }
	if explicitRuns and explicitRuns ~= "" then
		return { workspace.normalize(explicitRuns) }
	end
	local jigHome = runtime.env("JIG_HOME")
	if jigHome and jigHome ~= "" then
		return { workspace.normalize(`{jigHome}/runs`) }
	end
	local dirs: { string } = {}
	local seen: { [string]: boolean } = {}
	local function add(dir: string)
		local norm = workspace.normalize(dir)
		local key = pathKey(norm)
		if not seen[key] then
			seen[key] = true
			table.insert(dirs, norm)
		end
	end
	local home = runtime.env("USERPROFILE")
	if not home or home == "" then
		home = runtime.env("HOME")
	end
	if home and home ~= "" then
		add(`{home}/.jig/runs`)
	end
	add(`{root}/runs`)
	return dirs
end

local function readRunView(dir: string): workflow.View?
	local okRun, runVal = pcall(function()
		return runtime.jsonDecode(runtime.readFile(`{dir}/run.json`))
	end)
	local okState, stateVal = pcall(function()
		return runtime.jsonDecode(runtime.readFile(`{dir}/state.json`))
	end)
	if not okRun or typeof(runVal) ~= "table" or not okState or typeof(stateVal) ~= "table" then
		return nil
	end
	local run = runVal :: workflow.Run
	run.pins = run.pins or {}
	local cp = stateVal :: workflow.Checkpoint
	if typeof(cp.state) ~= "table" then
		cp.state = {}
	end
	local awaiting: workflow.Awaiting? = nil
	if runtime.isFile(`{dir}/awaiting.json`) then
		local okAwait, awaitVal = pcall(function()
			return runtime.jsonDecode(runtime.readFile(`{dir}/awaiting.json`))
		end)
		if okAwait and typeof(awaitVal) == "table" then
			awaiting = awaitVal :: workflow.Awaiting
		end
	end
	return {
		dir = dir,
		run = run,
		checkpoint = cp,
		records = {},
		awaiting = awaiting,
	}
end

-- Collects every run belonging to `target` from `runDirs`, sorted by run id.
function index.collectRuns(
	target: schema.Target,
	targetFile: string,
	checkout: string,
	docRoot: string,
	runDirs: { string }
): { IndexRun }
	local out: { IndexRun } = {}
	local seenIds: { [string]: boolean } = {}
	for _, runsDir in runDirs do
		if not runtime.isDir(runsDir) then
			continue
		end
		for _, name in runtime.listDir(runsDir) do
			local dir = `{runsDir}/{name}`
			if runtime.isFile(`{dir}/run.json`) and runtime.isFile(`{dir}/state.json`) then
				local view = readRunView(dir)
				if view then
					if not seenIds[view.run.id] and runBelongsToTarget(view, target, targetFile, checkout) then
						seenIds[view.run.id] = true
						local outcome = select(1, summary.standing(view))
						local pins: { [string]: any } = view.run.pins or {}
						table.insert(out, {
							id = view.run.id,
							briefId = briefIdOf(view),
							briefPath = briefPathOf(view, docRoot, checkout),
							brief = briefFrontmatterOf(view),
							started = if typeof(view.run.started) == "string" and view.run.started ~= "" then view.run.started else nil,
							outcome = outcome,
							integration = integrationOf(pins),
							closed = closedTimeOf(view),
						})
					end
				end
			end
		end
	end
	table.sort(out, function(a: IndexRun, b: IndexRun): boolean
		return a.id < b.id
	end)
	return runtime.jsonArray(out)
end

-- Builds the `{index}` JSON structure once per command for status plugs.
function index.build(
	target: schema.Target,
	targetFile: string,
	checkout: string,
	docRoot: string,
	allDocs: { Document },
	analysis: Analysis,
	runDirs: { string }
): Index
	local docEntries: { IndexDocument } = {}
	for _, doc in allDocs do
		table.insert(docEntries, {
			path = doc.path,
			file = workspace.normalize(doc.file),
			kind = doc.kind,
			version = doc.version,
			title = doc.title,
			key = analysis.keysByDoc[doc.path],
			fields = doc.frontmatter,
			references = analysis.referencesByDoc[doc.path] or {},
		})
	end
	return {
		version = 1,
		target = target.id,
		root = workspace.normalize(docRoot),
		documents = runtime.jsonArray(docEntries),
		runs = index.collectRuns(target, targetFile, checkout, docRoot, runDirs),
	}
end

return table.freeze(index)
