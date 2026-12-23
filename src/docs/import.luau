--!strict
-- Legacy document importer (`jig docs import`): discovers Markdown files under
-- a source directory, runs each kind's optional import plug (or injects `kind`
-- and `version` into front matter while keeping existing fields and body),
-- validates converted documents against existing target documents plus the
-- current batch, writes valid non-colliding results into the target seat folder
-- unless `--dry-run`, and renders a deterministic report distinguishing
-- missing-reference-only failures.

local docsIndex = require("./index")
local plug = require("./plug")
local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

export type WrittenEntry = {
	source: string,
	dest: string,
	destFull: string,
	content: string,
}

export type SkippedEntry = {
	source: string,
	dest: string,
	reason: string,
}

export type FailedEntry = {
	source: string,
	dest: string,
	reasons: { string },
	missingReferenceOnly: boolean,
}

export type Report = {
	kind: string,
	seat: string,
	dryRun: boolean,
	written: { WrittenEntry },
	failed: { FailedEntry },
	skipped: { SkippedEntry },
}

export type Context = {
	target: schema.Target,
	targetFile: string,
	checkout: string,
	planningDir: string,
	seatsDir: string,
	seats: { schema.LoadedSeat },
	seatsByKey: { [string]: schema.LoadedSeat },
	registry: docsIndex.KindRegistry,
}

export type Hooks = {
	parse: (
		source: string,
		relPath: string,
		fullPath: string?,
		seatKey: string?,
		rootDir: string?
	) -> docsIndex.Document?,
	checkDocument: (
		doc: docsIndex.Document,
		reg: docsIndex.KindRegistry,
		seatsByKey: { [string]: schema.LoadedSeat }?
	) -> { string },
	isKind: (reg: docsIndex.KindRegistry, docKind: string?, targetKind: schema.LoadedKind) -> boolean,
	discoverAll: (
		rootDir: string,
		seatsDir: string?,
		seats: { schema.LoadedSeat }?
	) -> { docsIndex.Document },
}

export type Request = {
	sourceDir: string,
	targetKind: schema.LoadedKind,
	toSeat: string?,
	dryRun: boolean,
}

local importer = {}

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "/+$", "") :: string
	return out
end

local function pathKey(path: string): string
	return string.lower((string.gsub(workspace.normalize(path), "/+$", "")))
end

local function resolveSourceDir(raw: string, checkout: string): (string?, string?)
	local norm = normalizePath(raw)
	if runtime.isDir(norm) then
		return workspace.normalize(schema.locate.absolute(norm)), nil
	end
	if runtime.isFile(norm) then
		return nil, `{raw}: is a file, not a directory`
	end
	local isAbs = string.sub(norm, 1, 1) == "/" or string.match(norm, "^%a:") ~= nil
	if not isAbs then
		local underCheckout = `{normalizePath(checkout)}/{norm}`
		if runtime.isDir(underCheckout) then
			return workspace.normalize(schema.locate.absolute(underCheckout)), nil
		end
		if runtime.isFile(underCheckout) then
			return nil, `{raw}: is a file, not a directory`
		end
	end
	return nil, `source directory does not exist: {raw}`
end

local function collectMarkdownFiles(rootDir: string): { string }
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
	return relPaths
end

-- Resolves the destination seat: `--to` when given, else the unique active
-- seat whose pack declares `targetKind` (falling back to a unique seat whose
-- kind `targetKind` specializes).
local function resolveTargetSeat(
	seats: { schema.LoadedSeat },
	seatsByKey: { [string]: schema.LoadedSeat },
	targetKind: schema.LoadedKind,
	toSeat: string?
): (schema.LoadedSeat?, string?)
	if toSeat then
		if string.find(toSeat, "/", 1, true) then
			local found = seatsByKey[toSeat]
			if not found then
				return nil, `unknown seat "{toSeat}"`
			end
			return found, nil
		end
		local matches: { schema.LoadedSeat } = {}
		for _, seat in seats do
			if seat.key == toSeat or schema.packid.bareName(seat.pack.pack.id) == toSeat then
				table.insert(matches, seat)
			end
		end
		if #matches == 1 then
			return matches[1], nil
		elseif #matches > 1 then
			local keys: { string } = {}
			for _, seat in matches do
				table.insert(keys, seat.key)
			end
			table.sort(keys)
			return nil, `seat "{toSeat}" is ambiguous; candidates: {table.concat(keys, ", ")}`
		end
		return nil, `unknown seat "{toSeat}"`
	end

	local direct: { schema.LoadedSeat } = {}
	for _, seat in seats do
		for _, entry in seat.pack.kinds do
			if entry.qualified == targetKind.qualified then
				table.insert(direct, seat)
				break
			end
		end
	end
	if #direct == 1 then
		return direct[1], nil
	elseif #direct > 1 then
		local keys: { string } = {}
		for _, seat in direct do
			table.insert(keys, seat.key)
		end
		return nil, `multiple seats declare kind "{targetKind.qualified}" ({table.concat(keys, ", ")}); specify --to <seat key>`
	end

	local viaAncestor: { schema.LoadedSeat } = {}
	for _, seat in seats do
		local declared: { [string]: boolean } = {}
		for _, entry in seat.pack.kinds do
			declared[entry.qualified] = true
		end
		for _, ancestor in targetKind.ancestors do
			if declared[ancestor] then
				table.insert(viaAncestor, seat)
				break
			end
		end
	end
	if #viaAncestor == 1 then
		return viaAncestor[1], nil
	elseif #viaAncestor > 1 then
		local keys: { string } = {}
		for _, seat in viaAncestor do
			table.insert(keys, seat.key)
		end
		return nil, `multiple seats accept kind "{targetKind.qualified}" ({table.concat(keys, ", ")}); specify --to <seat key>`
	end

	return nil, `no active seat declares kind "{targetKind.qualified}"; seat its pack or specify --to <seat key>`
end

-- Keeps existing front matter and body verbatim while setting `kind` and
-- `version` for kinds without an import plug.
function importer.injectEnvelope(source: string, qualifiedKind: string, version: string): string
	local nl = if string.find(source, "\r\n", 1, true) then "\r\n" else "\n"
	local normalized = string.gsub(source, "\r\n", "\n")
	local lines = string.split(normalized, "\n")

	local closeAt: number? = nil
	if lines[1] and string.match(lines[1], "^%-%-%-%s*$") then
		for idx = 2, #lines do
			if string.match(lines[idx], "^%-%-%-%s*$") then
				closeAt = idx
				break
			end
		end
	end

	if closeAt then
		local outLines: { string } = { lines[1] }
		local keptLines: { string } = {}
		local hasKind = false
		local hasVersion = false
		for idx = 2, closeAt - 1 do
			local line = lines[idx]
			if string.match(line, "^kind%s*:") then
				if not hasKind then
					table.insert(keptLines, `kind: {qualifiedKind}`)
					hasKind = true
				end
			elseif string.match(line, "^version%s*:") then
				if not hasVersion then
					table.insert(keptLines, `version: {version}`)
					hasVersion = true
				end
			else
				table.insert(keptLines, line)
			end
		end
		if not hasKind then
			table.insert(outLines, `kind: {qualifiedKind}`)
		end
		if not hasVersion then
			table.insert(outLines, `version: {version}`)
		end
		for _, line in keptLines do
			table.insert(outLines, line)
		end
		for idx = closeAt, #lines do
			table.insert(outLines, lines[idx])
		end
		return table.concat(outLines, nl)
	end

	local prefix = `---{nl}kind: {qualifiedKind}{nl}version: {version}{nl}---{nl}`
	if source == "" then
		return prefix
	end
	if string.sub(normalized, 1, 1) == "\n" then
		return prefix .. source
	end
	return prefix .. nl .. source
end

type Candidate = {
	source: string,
	dest: string,
	destFull: string,
	content: string,
	doc: docsIndex.Document,
}

-- Runs the import workflow for `request` against `ctx`, writing valid results
-- into the resolved seat folder unless `request.dryRun` is true.
function importer.run(ctx: Context, request: Request, hooks: Hooks): (Report?, string?)
	local sourceDir, srcErr = resolveSourceDir(request.sourceDir, ctx.checkout)
	if not sourceDir then
		return nil, srcErr
	end

	local targetSeat, seatErr = resolveTargetSeat(ctx.seats, ctx.seatsByKey, request.targetKind, request.toSeat)
	if not targetSeat then
		return nil, seatErr
	end

	local seatFolder = `{normalizePath(ctx.seatsDir)}/{targetSeat.key}`
	local relFiles = collectMarkdownFiles(sourceDir)

	local skipped: { SkippedEntry } = {}
	local failed: { FailedEntry } = {}
	local activeCandidates: { Candidate } = {}

	local plugRunner = plug.newImporter({
		target = ctx.target,
		targetFile = ctx.targetFile,
		checkout = ctx.checkout,
	})

	local okConvert, convertErr = pcall(function()
		for _, relPath in relFiles do
			local sourceFull = `{sourceDir}/{relPath}`
			local destFull = `{seatFolder}/{relPath}`
			local displayPath = `{targetSeat.key}/{relPath}`

			if runtime.isFile(destFull) or runtime.isDir(destFull) then
				table.insert(skipped, {
					source = relPath,
					dest = displayPath,
					reason = "destination already exists",
				})
				continue
			end

			local converted: string? = nil
			local importPlug = request.targetKind.import
			if importPlug then
				local res = plugRunner.run(sourceFull, relPath, importPlug)
				if not res.ok or not res.content then
					table.insert(failed, {
						source = relPath,
						dest = displayPath,
						reasons = res.reasons,
						missingReferenceOnly = false,
					})
					continue
				end
				converted = res.content
			else
				converted = importer.injectEnvelope(
					runtime.readFile(sourceFull),
					request.targetKind.qualified,
					request.targetKind.version
				)
			end

			local doc = hooks.parse(converted :: string, relPath, destFull, targetSeat.key, seatFolder)
			if not doc then
				table.insert(failed, {
					source = relPath,
					dest = displayPath,
					reasons = { `{displayPath}: converted document has no front matter "kind" field` },
					missingReferenceOnly = false,
				})
				continue
			end

			local docProblems = hooks.checkDocument(doc, ctx.registry, ctx.seatsByKey)
			if
				not doc.frontmatterError
				and doc.kind
				and ctx.registry.byQualified[doc.kind]
				and not hooks.isKind(ctx.registry, doc.kind, request.targetKind)
			then
				table.insert(
					docProblems,
					`{displayPath}: frontmatter.kind: "{doc.kind}" does not match requested kind "{request.targetKind.qualified}"`
				)
			end

			if #docProblems > 0 then
				table.insert(failed, {
					source = relPath,
					dest = displayPath,
					reasons = docProblems,
					missingReferenceOnly = false,
				})
				continue
			end

			table.insert(activeCandidates, {
				source = relPath,
				dest = displayPath,
				destFull = destFull,
				content = converted :: string,
				doc = doc,
			})
		end
	end)
	plugRunner.cleanup()
	if not okConvert then
		error(convertErr, 0)
	end

	-- Validate keys, cross-document references, and body links against existing
	-- target documents plus the still-valid candidates until the set stabilizes.
	local existingDocs = hooks.discoverAll(ctx.planningDir, ctx.seatsDir, ctx.seats)
	while #activeCandidates > 0 do
		local corpus: { docsIndex.Document } = table.clone(existingDocs)
		local virtualFiles: { [string]: boolean } = {}
		for _, cand in activeCandidates do
			table.insert(corpus, cand.doc)
			virtualFiles[pathKey(cand.destFull)] = true
		end
		local analysis = docsIndex.analyze(corpus, ctx.registry, ctx.planningDir, virtualFiles)
		local nextActive: { Candidate } = {}
		local removedAny = false
		for _, cand in activeCandidates do
			local problems = analysis.problemsByDoc[cand.doc.path]
			if problems and #problems > 0 then
				local unresolved = analysis.unresolvedRefsByDoc[cand.doc.path] or {}
				table.insert(failed, {
					source = cand.source,
					dest = cand.dest,
					reasons = problems,
					missingReferenceOnly = #unresolved == #problems,
				})
				removedAny = true
			else
				table.insert(nextActive, cand)
			end
		end
		activeCandidates = nextActive
		if not removedAny then
			break
		end
	end

	local written: { WrittenEntry } = {}
	for _, cand in activeCandidates do
		if not request.dryRun then
			local parent = string.match(cand.destFull, "^(.*)/[^/]+$")
			if parent then
				workspace.makeDirs(runtime :: any, parent)
			end
			runtime.writeFile(cand.destFull, cand.content)
		end
		table.insert(written, {
			source = cand.source,
			dest = cand.dest,
			destFull = cand.destFull,
			content = cand.content,
		})
	end

	table.sort(written, function(a: WrittenEntry, b: WrittenEntry): boolean
		return a.source < b.source
	end)
	table.sort(failed, function(a: FailedEntry, b: FailedEntry): boolean
		return a.source < b.source
	end)
	table.sort(skipped, function(a: SkippedEntry, b: SkippedEntry): boolean
		return a.source < b.source
	end)

	return {
		kind = request.targetKind.qualified,
		seat = targetSeat.key,
		dryRun = request.dryRun,
		written = written,
		failed = failed,
		skipped = skipped,
	},
		nil
end

-- Formats the import report lines identically for real runs and `--dry-run`.
function importer.renderReport(rep: Report): { string }
	local lines: { string } = {}
	for _, entry in rep.written do
		table.insert(lines, `written: {entry.source} -> {entry.dest}`)
	end
	for _, entry in rep.skipped do
		table.insert(lines, `skipped: {entry.source} -> {entry.dest} ({entry.reason})`)
	end
	local missingRefOnlyCount = 0
	for _, entry in rep.failed do
		if entry.missingReferenceOnly then
			missingRefOnlyCount += 1
			table.insert(lines, `failed: {entry.source} (only missing reference)`)
		else
			table.insert(lines, `failed: {entry.source}`)
		end
		for _, reason in entry.reasons do
			table.insert(lines, `  {reason}`)
		end
	end
	local failedSummary = if missingRefOnlyCount > 0
		then `{#rep.failed} failed ({missingRefOnlyCount} only missing reference)`
		else `{#rep.failed} failed`
	table.insert(
		lines,
		`import {rep.kind} into {rep.seat}: {#rep.written} written, {failedSummary}, {#rep.skipped} skipped`
	)
	return lines
end

return table.freeze(importer)
