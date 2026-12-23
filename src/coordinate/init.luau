--!strict
-- `jig coordinate`: read-only live state across every target in a workspace
-- (or the single target containing the working directory), read directly from
-- the machine: running runs, waiting human nodes with resume commands,
-- accepted runs not yet reachable from their base branch with merge commands,
-- queued briefs, and typed document counts by kind and derived status.
--
--   lune run jig coordinate [--workspace <dir>] [--format text | json]

local docs = require("@docs")
local docsIndex = require("@docs/index")
local docsPlug = require("@docs/plug")
local briefStore = require("@planning")
local runtime = require("@runtime")
local schema = require("@schema")
local summary = require("@queue/summary")
local workflow = require("@workflow")
local workspace = require("@workspace")
local ws = require("@self/workspace")

local coordinate = {}

coordinate.USAGE = {
	"lune run jig coordinate [--workspace <dir>] [--format text | json]",
}

coordinate.WORKSPACE_USAGE = ws.USAGE
coordinate.workspaceCommand = ws.command
coordinate.workspace = ws

export type CommandOptions = {
	cliRoot: string?,
	cwd: string?,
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

local function pathKey(path: string): string
	return string.lower((string.gsub(workspace.normalize(path), "/+$", "")))
end

local function shortRef(ref: string): string
	local head = string.match(ref, "^refs/heads/(.+)$")
	if head then
		return head
	end
	local remote = string.match(ref, "^refs/remotes/(.+)$")
	if remote then
		return remote
	end
	return ref
end

local function git(checkout: string, args: { string }): runtime.RunResult
	local full = { "-c", "core.longpaths=true", "-C", checkout }
	table.move(args, 1, #args, 5, full)
	return runtime.run("git", full)
end

-- Reads a run's manifest, checkpoint, and optional awaiting file without
-- loading full node records.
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

local function collectRunViews(
	target: schema.Target,
	targetFile: string,
	checkout: string,
	runDirs: { string }
): { workflow.View }
	local views: { workflow.View } = {}
	local seen: { [string]: boolean } = {}
	for _, runsDir in runDirs do
		if not runtime.isDir(runsDir) then
			continue
		end
		for _, name in runtime.listDir(runsDir) do
			local dir = `{runsDir}/{name}`
			if runtime.isFile(`{dir}/run.json`) and runtime.isFile(`{dir}/state.json`) then
				local view = readRunView(dir)
				if view and typeof(view.run.id) == "string" and view.run.id ~= "" then
					if not seen[view.run.id] and runBelongsToTarget(view, target, targetFile, checkout) then
						seen[view.run.id] = true
						table.insert(views, view)
					end
				end
			end
		end
	end
	table.sort(views, function(a: workflow.View, b: workflow.View): boolean
		return a.run.id < b.run.id
	end)
	return views
end

-- Classifies a target's runs into running, waiting, and accepted-not-landed.
local function inspectRuns(
	target: schema.Target,
	targetFile: string,
	checkout: string,
	runDirs: { string }
): ({ schema.CoordinateRunningRun }, { schema.CoordinateWaitingRun }, { schema.CoordinateUnlandedRun })
	local running: { schema.CoordinateRunningRun } = {}
	local waiting: { schema.CoordinateWaitingRun } = {}
	local unlanded: { schema.CoordinateUnlandedRun } = {}

	local views = collectRunViews(target, targetFile, checkout, runDirs)
	for _, view in views do
		local kind = summary.standing(view)
		local id = view.run.id
		local briefId = briefIdOf(view)
		local started = if typeof(view.run.started) == "string" and view.run.started ~= "" then view.run.started else nil

		if kind == "unfinished" or kind == "client" then
			local node: string? = nil
			if kind == "client" and view.awaiting and typeof(view.awaiting.node) == "string" and view.awaiting.node ~= "" then
				node = view.awaiting.node
			elseif view.checkpoint.working and typeof(view.checkpoint.working.node) == "string" and view.checkpoint.working.node ~= "" then
				node = view.checkpoint.working.node
			elseif typeof(view.checkpoint.next) == "string" and view.checkpoint.next ~= "" then
				node = view.checkpoint.next
			end
			local rawAttempt = (view.awaiting and view.awaiting.attempt)
				or (view.checkpoint.working and view.checkpoint.working.attempt)
			local attempt = if typeof(rawAttempt) == "number" and rawAttempt >= 1 and math.floor(rawAttempt) == rawAttempt
				then rawAttempt
				else nil
			table.insert(running, {
				id = id,
				standing = kind :: schema.CoordinateRunningStanding,
				node = node,
				brief = briefId,
				attempt = attempt,
				started = started,
			})
		elseif kind == "waiting" then
			local awaiting = view.awaiting
			local node = if awaiting and typeof(awaiting.node) == "string" and awaiting.node ~= ""
				then awaiting.node
				else "unknown"
			local question = if awaiting and typeof(awaiting.question) == "string" and awaiting.question ~= ""
				then awaiting.question
				else "awaiting answer"
			local optionsList: { string }? = nil
			if awaiting and typeof(awaiting.options) == "table" then
				local cleaned: { string } = {}
				for _, opt in awaiting.options :: { unknown } do
					if typeof(opt) == "string" and opt ~= "" then
						table.insert(cleaned, opt)
					end
				end
				if #cleaned > 0 then
					optionsList = runtime.jsonArray(cleaned)
				end
			end
			table.insert(waiting, {
				id = id,
				node = node,
				question = question,
				resume = `lune run jig run --resume {id} --answer <answer>`,
				options = optionsList,
				brief = briefId,
				started = started,
			})
		elseif kind == "accepted" then
			local pins: { [string]: any } = view.run.pins or {}
			local integrated = pins.integrated
			local strategy: string? = nil
			local branch: string? = nil
			local baseName: string? = nil
			local head: string? = nil
			local how: string? = nil
			local reason: string? = nil

			if typeof(integrated) == "table" then
				if typeof(integrated.strategy) == "string" and integrated.strategy ~= "" then
					strategy = integrated.strategy
				end
				if typeof(integrated.branch) == "string" and integrated.branch ~= "" then
					branch = integrated.branch
				end
				if typeof(integrated.base) == "string" and integrated.base ~= "" then
					baseName = integrated.base
				elseif strategy == "fast-forward" and branch then
					baseName = branch
				end
				if typeof(integrated.head) == "string" and integrated.head ~= "" then
					head = integrated.head
				elseif strategy == "fast-forward" and typeof(integrated.to) == "string" and integrated.to ~= "" then
					head = integrated.to
				end
				if typeof(integrated.how) == "string" and integrated.how ~= "" then
					how = integrated.how
				end
				if typeof(integrated.reason) == "string" and integrated.reason ~= "" then
					reason = integrated.reason
				end
			end

			if not baseName then
				local stateBrief = view.checkpoint.state.brief
				local wt = view.checkpoint.state.worktree
				if typeof(stateBrief) == "table" and typeof(stateBrief.base) == "string" and stateBrief.base ~= "" then
					baseName = stateBrief.base
				elseif view.run.inputs and typeof(view.run.inputs.base) == "string" and view.run.inputs.base ~= "" then
					baseName = view.run.inputs.base
				elseif typeof(wt) == "table" and typeof(wt.base) == "string" and wt.base ~= "" then
					baseName = wt.base
				end
			end

			local baseRef = workspace.baseRef(runtime :: any, checkout, baseName)
			local baseDisplay = baseName or (if baseRef then shortRef(baseRef) else nil)
			local displayBranch = if strategy == "fast-forward" then nil else branch
			local mergeCmd: string? = how
			if not mergeCmd and displayBranch then
				mergeCmd = `git -C {checkout} merge --ff-only {displayBranch}`
			elseif not mergeCmd and head then
				mergeCmd = `git -C {checkout} merge --ff-only {head}`
			end

			if not head then
				-- Never guess ancestry when integration recorded no head commit.
				local note = if reason
					then `{reason}; accepted with no recorded head, ancestry not checked`
					else "accepted with no recorded head; ancestry not checked"
				table.insert(unlanded, {
					id = id,
					brief = briefId,
					branch = displayBranch,
					base = baseDisplay,
					merge = mergeCmd,
					note = note,
				})
			elseif baseRef then
				local anc = git(checkout, { "merge-base", "--is-ancestor", head, baseRef })
				if not anc.ok then
					local note = reason
					local exists = git(checkout, { "cat-file", "-e", `{head}^\{commit}` })
					if not exists.ok then
						local missing = "recorded head commit not found in repository"
						note = if note then `{note}; {missing}` else missing
					end
					table.insert(unlanded, {
						id = id,
						brief = briefId,
						branch = displayBranch,
						base = baseDisplay,
						head = head,
						merge = mergeCmd,
						note = note,
					})
				end
			else
				local unresolved = "base branch could not be resolved"
				local note = if reason then `{reason}; {unresolved}` else unresolved
				table.insert(unlanded, {
					id = id,
					brief = briefId,
					branch = displayBranch,
					base = baseDisplay,
					head = head,
					merge = mergeCmd,
					note = note,
				})
			end
		end
	end

	return runtime.jsonArray(running), runtime.jsonArray(waiting), runtime.jsonArray(unlanded)
end

-- Lists queued brief identifiers from the target's queued folder, sorted.
local function inspectQueued(target: schema.Target, checkout: string): { string }
	local layout = briefStore.layout(target)
	local dirs = briefStore.briefs(checkout, layout)
	local queued: { string } = {}
	if runtime.isDir(dirs.queued) then
		for _, name in runtime.listDir(dirs.queued) do
			if runtime.isFile(`{dirs.queued}/{name}`) then
				local id = string.match(name, "^(.+)%.md$")
				if id and id ~= "" then
					table.insert(queued, id)
				end
			end
		end
		table.sort(queued)
	end
	return runtime.jsonArray(queued)
end

-- Counts typed documents by kind and derived status when the target declares kinds.
local function inspectDocuments(
	entry: ws.LoadedTarget,
	runDirs: { string }
): { schema.CoordinateDocumentKind }?
	local reg = entry.registry
	if #reg.all == 0 then
		return nil
	end

	local rootDir = docs.planningRoot(entry.checkout, entry.target)
	local seatsDir = docs.seatsRoot(entry.checkout, entry.targetFile)
	local allDocs = docs.discoverAll(rootDir, seatsDir, entry.active.seats)
	if #allDocs == 0 then
		local emptyDocs: { schema.CoordinateDocumentKind } = {}
		return runtime.jsonArray(emptyDocs)
	end

	local needsStatus = false
	for _, doc in allDocs do
		if not doc.frontmatterError and doc.kind then
			local loadedKind = reg.byQualified[doc.kind]
			if loadedKind and loadedKind.status then
				needsStatus = true
				break
			end
		end
	end

	local statuses: { [string]: schema.DocumentStatus } = {}
	if needsStatus then
		local analysis = docsIndex.analyze(allDocs, reg, rootDir)
		local runner = docsPlug.new({
			target = entry.target,
			targetFile = entry.targetFile,
			checkout = entry.checkout,
			readOnly = true,
			buildIndex = function(): docsIndex.Index
				return docsIndex.build(
					entry.target,
					entry.targetFile,
					entry.checkout,
					rootDir,
					allDocs,
					analysis,
					runDirs
				)
			end,
		})
		local ok, err = pcall(function()
			for _, doc in allDocs do
				if not doc.frontmatterError and doc.kind then
					local loadedKind = reg.byQualified[doc.kind]
					if loadedKind and loadedKind.status then
						statuses[doc.path] = runner.derive(doc, loadedKind.status)
					end
				end
			end
		end)
		runner.cleanup()
		if not ok then
			error(err, 0)
		end
	end

	local byKind: { [string]: { total: number, byStatus: { [string]: number } } } = {}
	for _, doc in allDocs do
		if doc.kind and doc.kind ~= "" then
			local bucket = byKind[doc.kind]
			if not bucket then
				bucket = { total = 0, byStatus = {} }
				byKind[doc.kind] = bucket
			end
			bucket.total += 1
			local st = statuses[doc.path]
			if st and st.status ~= "" then
				bucket.byStatus[st.status] = (bucket.byStatus[st.status] or 0) + 1
			end
		end
	end

	local out: { schema.CoordinateDocumentKind } = {}
	for _, kindName in sortedKeys(byKind) do
		local bucket = byKind[kindName]
		table.insert(out, {
			kind = kindName,
			total = bucket.total,
			byStatus = if next(bucket.byStatus) ~= nil then bucket.byStatus else nil,
		})
	end
	return runtime.jsonArray(out)
end

-- Inspects one loaded target and builds its CoordinateLoadedTarget record.
local function inspectTarget(entry: ws.LoadedTarget, runDirs: { string }): schema.CoordinateLoadedTarget
	local running, waiting, unlanded = inspectRuns(entry.target, entry.targetFile, entry.checkout, runDirs)
	local queued = inspectQueued(entry.target, entry.checkout)
	local documents = inspectDocuments(entry, runDirs)
	return {
		ok = true,
		id = entry.target.id,
		path = entry.path,
		checkout = entry.checkout,
		running = running,
		waiting = waiting,
		unlanded = unlanded,
		queued = queued,
		documents = documents,
	}
end

-- Resolves the single target `cwd` belongs to (seated `.jig/jig.json` upward,
-- or a central target in `cliRoot/targets/` whose checkout contains `cwd`).
local function resolveSingleTarget(cliRoot: string, cwd: string): string?
	local seated = schema.locate.walkUp(cwd)
	if seated then
		return seated
	end
	local targetsDir = `{cliRoot}/targets`
	if not runtime.isDir(targetsDir) then
		return nil
	end
	local here = pathKey(cwd)
	local names = runtime.listDir(targetsDir)
	table.sort(names)
	for _, name in names do
		if string.match(name, "%.json$") then
			local file = `{targetsDir}/{name}`
			local target = schema.load.target(file)
			if target then
				local co = pathKey(schema.locate.checkout(target, file, cliRoot))
				if here == co or string.sub(here, 1, #co + 1) == co .. "/" then
					return file
				end
			end
		end
	end
	return nil
end

-- Builds the coordinate report for a workspace file or the single target at `cwd`.
function coordinate.build(
	workspaceArg: string?,
	root: string,
	options: CommandOptions?
): (schema.CoordinateReport?, string?, number?)
	local opts = options or ({} :: CommandOptions)
	local cliRoot = opts.cliRoot or root
	local cwd = opts.cwd or runtime.cwd()
	local runDirs = docsIndex.runsDirs(root, opts.runs)

	local wsFile: string? = nil
	local wsDir: string = schema.locate.absolute(cwd)
	local entries: { schema.WorkspaceTarget } = {}

	if workspaceArg then
		local file, dir = ws.fileFor(workspaceArg)
		local config, issues = ws.load(file)
		if not config then
			return nil, table.concat(issues, "\n"), if runtime.isFile(file) then 1 else 2
		end
		wsFile = file
		wsDir = dir
		entries = config.targets
	else
		local localFile, localDir = ws.fileFor(cwd)
		if runtime.isFile(localFile) then
			local config, issues = ws.load(localFile)
			if not config then
				return nil, table.concat(issues, "\n"), 1
			end
			wsFile = localFile
			wsDir = localDir
			entries = config.targets
		else
			local single = resolveSingleTarget(cliRoot, cwd)
			if not single then
				return nil,
					`no {ws.FILENAME} in {localDir} and no target found for {localDir}; pass --workspace <dir>`,
					2
			end
			entries = { { path = single } }
		end
	end

	local results: { schema.CoordinateTarget } = {}
	for _, entry in entries do
		local loaded, err, knownId = ws.loadEntry(wsDir, entry, root, cliRoot, opts.person)
		if not loaded then
			local failed: schema.CoordinateFailedTarget = {
				ok = false,
				id = knownId,
				path = entry.path,
				error = err or "failed to load target",
			}
			table.insert(results, failed)
		else
			table.insert(results, inspectTarget(loaded, runDirs))
		end
	end

	return {
		version = 1,
		workspace = wsFile,
		targets = runtime.jsonArray(results),
	}, nil, nil
end

-- Formats a coordinate report as plain text.
function coordinate.renderText(report: schema.CoordinateReport): { string }
	local lines: { string } = {}
	if report.workspace then
		table.insert(lines, `workspace: {report.workspace}`)
	end
	for idx, item in report.targets do
		if report.workspace or idx > 1 then
			table.insert(lines, "")
		end
		if not item.ok then
			local failed = item :: schema.CoordinateFailedTarget
			local label = if failed.id then `{failed.id} ({failed.path})` else failed.path
			table.insert(lines, `target {label}: error: {failed.error}`)
			continue
		end
		local target = item :: schema.CoordinateLoadedTarget
		table.insert(lines, `target {target.id} ({target.checkout}):`)

		if #target.running == 0 then
			table.insert(lines, "  running: none")
		else
			table.insert(lines, "  running:")
			for _, run in target.running do
				local briefPart = if run.brief then ` ({run.brief})` else ""
				local nodePart = if run.node then ` at {run.node}` else ""
				local attemptPart = if run.attempt then ` attempt {run.attempt}` else ""
				table.insert(lines, `    {run.id}{briefPart} [{run.standing}]{nodePart}{attemptPart}`)
			end
		end

		if #target.waiting == 0 then
			table.insert(lines, "  waiting: none")
		else
			table.insert(lines, "  waiting:")
			for _, run in target.waiting do
				local briefPart = if run.brief then ` ({run.brief})` else ""
				table.insert(lines, `    {run.id}{briefPart} at {run.node}: {run.question}`)
				table.insert(lines, `      resume: {run.resume}`)
			end
		end

		if #target.unlanded == 0 then
			table.insert(lines, "  accepted, not landed: none")
		else
			table.insert(lines, "  accepted, not landed:")
			for _, run in target.unlanded do
				local briefPart = if run.brief then ` ({run.brief})` else ""
				local detailParts: { string } = {}
				if run.branch then
					table.insert(detailParts, `branch {run.branch}`)
				end
				if run.base then
					table.insert(detailParts, `base {run.base}`)
				end
				if run.head then
					table.insert(detailParts, `head {string.sub(run.head, 1, 7)}`)
				end
				local detailSuffix = if #detailParts > 0 then ` ({table.concat(detailParts, ", ")})` else ""
				local noteSuffix = if run.note then `: {run.note}` else ""
				table.insert(lines, `    {run.id}{briefPart}{detailSuffix}{noteSuffix}`)
				if run.merge then
					table.insert(lines, `      merge: {run.merge}`)
				end
			end
		end

		if #target.queued == 0 then
			table.insert(lines, "  queued: none")
		else
			table.insert(lines, "  queued:")
			for _, briefId in target.queued do
				table.insert(lines, `    {briefId}`)
			end
		end

		if target.documents ~= nil then
			if #target.documents == 0 then
				table.insert(lines, "  documents: none")
			else
				table.insert(lines, "  documents:")
				for _, docKind in target.documents do
					if docKind.byStatus and next(docKind.byStatus) ~= nil then
						local parts: { string } = {}
						for _, st in sortedKeys(docKind.byStatus) do
							table.insert(parts, `{st}: {docKind.byStatus[st]}`)
						end
						table.insert(lines, `    {docKind.kind}: {docKind.total} ({table.concat(parts, ", ")})`)
					else
						table.insert(lines, `    {docKind.kind}: {docKind.total}`)
					end
				end
			end
		end
	end
	return lines
end

-- Encodes a coordinate report as one JSON line.
function coordinate.renderJson(report: schema.CoordinateReport): string
	return runtime.jsonEncode(report)
end

local function printUsage(): number
	for index, line in coordinate.USAGE do
		local prefix = if index == 1 then "usage: " else "       "
		runtime.eprint(`{prefix}{line}`)
	end
	return 2
end

-- Entry point for `lune run jig coordinate [--workspace <dir>] [--format text | json]`.
function coordinate.command(args: { string }, root: string, options: CommandOptions?): number
	local opts = options or ({} :: CommandOptions)
	local writeLine = opts.write or runtime.print

	local workspaceArg: string? = nil
	local formatArg: string? = nil
	local index = 1
	while index <= #args do
		local arg = args[index]
		if arg == "--workspace" then
			local value = args[index + 1]
			if workspaceArg ~= nil or value == nil or value == "" then
				return printUsage()
			end
			workspaceArg = value
			index += 2
		elseif arg == "--format" then
			local value = args[index + 1]
			if formatArg ~= nil or (value ~= "text" and value ~= "json") then
				return printUsage()
			end
			formatArg = value
			index += 2
		else
			return printUsage()
		end
	end
	local format = formatArg or "text"

	local report, err, code = coordinate.build(workspaceArg, root, opts)
	if not report then
		runtime.eprint(`jig coordinate: {err}`)
		return code or 2
	end

	if format == "json" then
		writeLine(coordinate.renderJson(report))
	else
		for _, line in coordinate.renderText(report) do
			writeLine(line)
		end
	end
	return 0
end

return table.freeze(coordinate)
