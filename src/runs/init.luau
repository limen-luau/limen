--!strict
-- `limen runs`: inspects runs and `limen/*` branches for a target, prunes ended
-- runs' worktrees and merged `limen/*` branches, and reopens a finished run's
-- worktree on its branch.
--
--   lune run limen runs [--target <id | dir>]
--   lune run limen runs prune [--target <id | dir>]
--   lune run limen runs open <id>

local report = require("@self/report")
local events = require("@workflow/events")
local runtime = require("@runtime")
local schema = require("@schema")
local summary = require("@queue/summary")
local workflow = require("@workflow")
local workspace = require("@workspace")

local runs = {}

runs.report = report

runs.USAGE = {
	"lune run limen runs [--target <id | dir>]",
	"lune run limen runs prune [--target <id | dir>]",
	"lune run limen runs open <id>",
	"lune run limen runs report [--target <id>] [--since <date>] [--json]",
}

export type Outcome = "accepted" | "stopped" | "waiting" | "client" | "unfinished" | "orphan"

export type Entry = {
	id: string,
	brief: string?,
	outcome: Outcome,
	branch: string?,
	branchExists: boolean,
	base: string,
	ahead: number?,
	inBase: boolean?,
	worktree: boolean,
	worktreeDir: string?,
	runDir: string?,
}

export type Options = {
	-- Where run directories go; root/runs by default.
	runs: string?,
	-- Root for resolving central target ids; root by default.
	cliRoot: string?,
	-- Working directory for inferring the target when --target is omitted.
	cwd: string?,
}

local function refuse(message: string): number
	runtime.eprint(message)
	return 2
end

-- All local branches under `limen/*`, sorted.
local function limenBranches(checkout: string): { string }
	local out: { string } = {}
	local listed = workspace.git(runtime :: any, checkout, { "for-each-ref", "--format=%(refname:short)", "refs/heads/limen" })
	if not listed.ok then
		return out
	end
	for line in string.gmatch(listed.stdout, "[^\r\n]+") do
		if string.find(line, "limen/", 1, true) == 1 then
			table.insert(out, line)
		end
	end
	table.sort(out)
	return out
end

-- Commits ahead of `baseRef` and whether `branch` is already an ancestor of `baseRef`.
local function branchStats(checkout: string, branch: string, baseRef: string?): (number?, boolean?)
	if not baseRef or baseRef == "" then
		return nil, nil
	end
	local branchRef = `refs/heads/{branch}`
	local countRes = workspace.git(runtime :: any, checkout, { "rev-list", "--count", `{baseRef}..{branchRef}` })
	local ahead = if countRes.ok then tonumber((string.gsub(countRes.stdout, "%s+", ""))) else nil
	local ancRes = workspace.git(runtime :: any, checkout, { "merge-base", "--is-ancestor", branchRef, baseRef })
	return ahead, ancRes.ok
end

-- Resolves a target from `--target`, else via `schema.load.targetForDir`,
-- falling back to a sole central target under `cliRoot/targets/`.
local function resolveTarget(
	cliRoot: string,
	cwd: string,
	targetArg: string?
): (schema.Target?, string?, string?, string?)
	if targetArg then
		-- `--target <id>` names a seated target the same way `schema.load.targetForDir`
		-- finds one: walking up from the working directory before a central
		-- `targets/<id>.json`, so a project seated through its own
		-- `.limen/limen.json` is found by its id, not only by its directory.
		local matched, found = schema.load.targetForDir(cliRoot, cwd)
		if matched and matched.target and matched.target.id == targetArg then
			return matched.target, matched.file, matched.checkout, nil
		end
		for _, item in found do
			if item.target.id == targetArg then
				return item.target, item.file, item.checkout, nil
			end
		end
		local file = schema.locate.target(cliRoot, targetArg)
		local target, issues = schema.load.target(file)
		if not target then
			return nil, nil, nil, `target {targetArg}: {table.concat(issues, "; ")}`
		end
		return target, file, schema.locate.checkout(target, file, cliRoot), nil
	end
	local matched, found = schema.load.targetForDir(cliRoot, cwd)
	if matched then
		if not matched.target or not matched.checkout then
			return nil, nil, nil, `target {matched.file}: {table.concat(matched.issues or {}, "; ")}`
		end
		return matched.target, matched.file, matched.checkout, nil
	end
	if #found == 1 then
		return found[1].target, found[1].file, found[1].checkout, nil
	end
	if #found > 1 then
		local ids = {}
		for _, item in found do
			table.insert(ids, item.target.id)
		end
		table.sort(ids)
		return nil, nil, nil, `multiple targets found ({table.concat(ids, ", ")}); name one with --target <id | dir>`
	end
	return nil, nil, nil, "no target found here; name one with --target <id | dir>"
end

-- Reads a run's manifest, checkpoint, and optional awaiting file without
-- loading full node records.
function runs.readRunView(dir: string): workflow.View?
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

-- Resolves the runs directories to inspect for a target: explicit `runsDir`
-- when given, else `LIMEN_HOME/runs` when `LIMEN_HOME` is set, else `<home>/.limen/runs`
-- (when `USERPROFILE` or `HOME` is set) plus `<root>/runs`.
function runs.runsDirs(root: string, explicitRuns: string?): { string }
	if explicitRuns and explicitRuns ~= "" then
		return { workspace.normalize(explicitRuns) }
	end
	local limenHome = runtime.env("LIMEN_HOME")
	if limenHome and limenHome ~= "" then
		return { workspace.normalize(`{limenHome}/runs`) }
	end
	local dirs: { string } = {}
	local seen: { [string]: boolean } = {}
	local function add(dir: string)
		local norm = workspace.normalize(dir)
		local key = workspace.pathKey(norm)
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
		add(`{home}/.limen/runs`)
	end
	add(`{root}/runs`)
	return dirs
end

-- Whether `view` belongs to `target` (matched by checkout path or target file).
function runs.runBelongsToTarget(
	view: workflow.View,
	target: schema.Target,
	targetFile: string,
	checkout: string
): boolean
	local wantCheckout = workspace.pathKey(checkout)
	local wantFile = workspace.pathKey(schema.locate.absolute(targetFile))
	local wt = view.checkpoint.state.worktree
	if typeof(wt) == "table" and typeof(wt.checkout) == "string" and wt.checkout ~= "" then
		return workspace.pathKey(wt.checkout) == wantCheckout
	end
	local recordedFile = view.run.pins and view.run.pins.targetFile
	if typeof(recordedFile) == "string" and recordedFile ~= "" then
		if workspace.pathKey(schema.locate.absolute(recordedFile)) == wantFile then
			return true
		end
		if runtime.isFile(recordedFile) then
			local loaded = schema.load.target(recordedFile)
			if loaded then
				return workspace.pathKey(schema.locate.checkout(loaded, recordedFile, view.run.root)) == wantCheckout
			end
		end
		return false
	end
	local foundFile, foundId = schema.locate.forRun(view.run, view.checkpoint.state, nil, view.run.inputs)
	if foundFile then
		if workspace.pathKey(schema.locate.absolute(foundFile)) == wantFile then
			return true
		end
		if runtime.isFile(foundFile) then
			local loaded = schema.load.target(foundFile)
			if loaded then
				return workspace.pathKey(schema.locate.checkout(loaded, foundFile, view.run.root)) == wantCheckout
			end
		end
	end
	return foundId == target.id
		and workspace.pathKey(schema.locate.absolute(view.run.root))
			== workspace.pathKey(schema.locate.parentDir(schema.locate.parentDir(wantFile)))
end

function runs.briefIdOf(view: workflow.View): string?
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

-- Walks `runDirs` and returns deduplicated lightweight views belonging to
-- `target`, sorted by run id.
function runs.views(
	target: schema.Target,
	targetFile: string,
	checkout: string,
	runDirs: { string }
): { workflow.View }
	local out: { workflow.View } = {}
	local seen: { [string]: boolean } = {}
	for _, runsDir in runDirs do
		if not runtime.isDir(runsDir) then
			continue
		end
		for _, name in runtime.listDir(runsDir) do
			local dir = `{runsDir}/{name}`
			if runtime.isFile(`{dir}/run.json`) and runtime.isFile(`{dir}/state.json`) then
				local view = runs.readRunView(dir)
				if view and typeof(view.run.id) == "string" and view.run.id ~= "" then
					if not seen[view.run.id] and runs.runBelongsToTarget(view, target, targetFile, checkout) then
						seen[view.run.id] = true
						table.insert(out, view)
					end
				end
			end
		end
	end
	table.sort(out, function(a: workflow.View, b: workflow.View): boolean
		return a.run.id < b.run.id
	end)
	return out
end

-- Lists every run in `runsDir` belonging to `target`, plus every orphan
-- `limen/*` branch in `checkout` that has no run directory.
function runs.list(target: schema.Target, targetFile: string, checkout: string, runsDir: string): { Entry }
	local wtByBranch: { [string]: string } = {}
	for _, wt in workspace.worktrees(runtime :: any, checkout) do
		if wt.branch then
			wtByBranch[wt.branch] = wt.dir
		end
	end
	local branches = limenBranches(checkout)
	local branchSet: { [string]: boolean } = {}
	for _, branch in branches do
		branchSet[branch] = true
	end
	local defaultBase = workspace.baseRef(runtime :: any, checkout, nil) or "HEAD"
	local worktreesRoot = workspace.worktreesOf(checkout, target, runtime.env)
	local entries: { Entry } = {}
	local seenBranches: { [string]: boolean } = {}

	for _, view in runs.views(target, targetFile, checkout, { runsDir }) do
		local id = view.run.id
		local kind = summary.standing(view)
		local wt = view.checkpoint.state.worktree
		local branch = (view.run.pins and typeof(view.run.pins.branch) == "string" and view.run.pins.branch)
			or (typeof(wt) == "table" and typeof(wt.branch) == "string" and wt.branch)
			or `limen/{id}`
		local branchExists = branchSet[branch] == true
		seenBranches[branch] = true
		local stateBrief = view.checkpoint.state.brief
		local baseName: string? = (typeof(stateBrief) == "table" and typeof(stateBrief.base) == "string" and stateBrief.base)
			or (typeof(view.run.inputs.base) == "string" and view.run.inputs.base)
			or (typeof(wt) == "table" and typeof(wt.base) == "string" and wt.base)
			or nil
		local baseRef = workspace.baseRef(runtime :: any, checkout, baseName) or defaultBase
		local ahead: number?, inBase: boolean? = nil, nil
		if branchExists then
			ahead, inBase = branchStats(checkout, branch, baseRef)
		end
		local usualDir: string? = if typeof(wt) == "table" and typeof(wt.dir) == "string" and wt.dir ~= ""
			then workspace.normalize(wt.dir)
			elseif worktreesRoot then `{worktreesRoot}/{id}`
			else nil
		local activeWt = wtByBranch[branch]
		local wtExists = (activeWt ~= nil and runtime.isDir(activeWt)) or (usualDir ~= nil and runtime.isDir(usualDir))
		table.insert(entries, {
			id = id,
			brief = runs.briefIdOf(view),
			outcome = kind :: Outcome,
			branch = branch,
			branchExists = branchExists,
			base = baseRef,
			ahead = ahead,
			inBase = inBase,
			worktree = wtExists,
			worktreeDir = activeWt or usualDir,
			runDir = view.dir,
		})
	end

	for _, branch in branches do
		if not seenBranches[branch] then
			local orphanId = string.match(branch, "^limen/(.+)$") or branch
			local ahead, inBase = branchStats(checkout, branch, defaultBase)
			local usualDir: string? = if worktreesRoot then `{worktreesRoot}/{orphanId}` else nil
			local activeWt = wtByBranch[branch]
			local wtExists = (activeWt ~= nil and runtime.isDir(activeWt)) or (usualDir ~= nil and runtime.isDir(usualDir))
			table.insert(entries, {
				id = orphanId,
				brief = nil,
				outcome = "orphan" :: Outcome,
				branch = branch,
				branchExists = true,
				base = defaultBase,
				ahead = ahead,
				inBase = inBase,
				worktree = wtExists,
				worktreeDir = activeWt or usualDir,
				runDir = nil,
			})
		end
	end

	table.sort(entries, function(a: Entry, b: Entry): boolean
		return a.id < b.id
	end)
	return entries
end

-- Formats a target's run listing as aligned columns.
function runs.render(targetId: string, checkout: string, entries: { Entry }): string
	if #entries == 0 then
		return `target {targetId} ({checkout}): no runs`
	end
	local headers = { "ID", "BRIEF", "OUTCOME", "BRANCH", "AHEAD", "IN-BASE", "WORKTREE" }
	local rows: { { string } } = { headers }
	for _, entry in entries do
		table.insert(rows, {
			entry.id,
			entry.brief or "-",
			entry.outcome,
			if entry.branchExists and entry.branch then entry.branch else "-",
			if entry.ahead ~= nil then tostring(entry.ahead) else "-",
			if entry.inBase == true then "yes" elseif entry.inBase == false then "no" else "-",
			if entry.worktree then "yes" else "no",
		})
	end
	local widths: { number } = {}
	for col = 1, #headers do
		widths[col] = 0
	end
	for _, row in rows do
		for col, cell in row do
			if #cell > widths[col] then
				widths[col] = #cell
			end
		end
	end
	local lines: { string } = { `target {targetId} ({checkout}):` }
	for _, row in rows do
		local parts: { string } = {}
		for col, cell in row do
			if col == #row then
				table.insert(parts, cell)
			else
				table.insert(parts, cell .. string.rep(" ", widths[col] - #cell + 2))
			end
		end
		table.insert(lines, table.concat(parts))
	end
	return table.concat(lines, "\n")
end

-- Persists `pins.uncommitted` into `<runDir>/run.json` atomically.
local function recordUncommittedPin(runDir: string, saved: workspace.SavedUncommitted)
	local runFile = `{runDir}/run.json`
	if not runtime.isFile(runFile) then
		return
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(runFile))
	if not ok or typeof(decoded) ~= "table" then
		return
	end
	local data = decoded :: { [string]: any }
	data.pins = if typeof(data.pins) == "table" then data.pins else {}
	data.pins.uncommitted = saved
	local tmp = `{runFile}.tmp`
	runtime.writeFile(tmp, runtime.jsonEncode(data) .. "\n")
	runtime.rename(tmp, runFile)
end

-- Retires the worktree of every ended run whose worktree still exists and
-- deletes `limen/*` branches already in base that have no worktree. Never
-- touches a run that is still going or waiting.
function runs.prune(
	target: schema.Target,
	targetFile: string,
	checkout: string,
	runsDir: string
): ({ string }, { string })
	local entries = runs.list(target, targetFile, checkout, runsDir)
	local actions: { string } = {}
	local errors: { string } = {}
	local activeBranches: { [string]: boolean } = {}
	local handledBranches: { [string]: boolean } = {}

	for _, entry in entries do
		if entry.outcome == "waiting" or entry.outcome == "client" or entry.outcome == "unfinished" then
			if entry.branch then
				activeBranches[entry.branch] = true
			end
		end
	end

	-- Remove worktrees of ended runs (saving uncommitted changes first).
	for _, entry in entries do
		local ended = entry.outcome == "accepted" or entry.outcome == "stopped"
		if ended and entry.worktree and entry.runDir and entry.worktreeDir and entry.branch then
			local retired, retireErr = workspace.retireWorktree(runtime :: any, {
				checkout = checkout,
				dir = entry.worktreeDir,
				branch = entry.branch,
				base = entry.base,
				runDir = entry.runDir,
			})
			if retireErr then
				table.insert(errors, `{entry.id}: {retireErr}`)
			elseif retired then
				handledBranches[entry.branch] = true
				if retired.saved then
					recordUncommittedPin(entry.runDir, retired.saved)
					table.insert(actions, `saved uncommitted changes for {entry.id} in {entry.runDir}/{retired.saved.dir}`)
				end
				if retired.leftoverDir then
					table.insert(actions, `unregistered worktree for {entry.id}, but directory could not be deleted: {retired.leftoverDir}`)
				elseif retired.removedWorktree then
					table.insert(actions, `removed worktree for {entry.id}: {entry.worktreeDir}`)
				end
				if retired.deletedBranch then
					table.insert(actions, `deleted branch {entry.branch} (already in {workspace.shortRef(retired.base or entry.base)})`)
				end
				if retired.warning and not retired.leftoverDir then
					table.insert(actions, `warning for {entry.id}: {retired.warning}`)
				end
			end
		end
	end

	-- Delete limen/* branches already in base that have no worktree.
	local checkedOut: { [string]: string } = {}
	for _, wt in workspace.worktrees(runtime :: any, checkout) do
		if wt.branch then
			checkedOut[wt.branch] = wt.dir
		end
	end
	for _, entry in entries do
		if
			entry.branchExists
			and entry.branch
			and not activeBranches[entry.branch]
			and not handledBranches[entry.branch]
			and not entry.worktree
			and not checkedOut[entry.branch]
			and entry.inBase == true
		then
			local deleted = workspace.git(runtime :: any, checkout, { "branch", "-D", entry.branch })
			if deleted.ok then
				table.insert(actions, `deleted branch {entry.branch} (already in {workspace.shortRef(entry.base)})`)
			else
				table.insert(errors, `could not delete branch {entry.branch}: {(string.gsub(deleted.stderr .. deleted.stdout, "%s+$", ""))}`)
			end
		end
	end

	return actions, errors
end

-- Restores a run's worktree at its usual directory on its branch.
function runs.open(
	id: string,
	root: string,
	runsDir: string,
	options: { cliRoot: string?, cwd: string?, target: string? }?
): (string?, string?)
	local cliRoot = (options and options.cliRoot) or root
	local cwd = (options and options.cwd) or runtime.cwd()
	local runDir: string? = if runtime.isDir(id) and runtime.isFile(`{id}/run.json`)
		then workspace.normalize(id)
		elseif runtime.isFile(`{runsDir}/{id}/run.json`) then `{runsDir}/{id}`
		else nil

	if runDir then
		local view = workflow.read(runDir)
		local wt = view.checkpoint.state.worktree
		local branch = (view.run.pins and typeof(view.run.pins.branch) == "string" and view.run.pins.branch)
			or (typeof(wt) == "table" and typeof(wt.branch) == "string" and wt.branch)
			or `limen/{view.run.id}`
		local checkout: string? = if typeof(wt) == "table" and typeof(wt.checkout) == "string" and wt.checkout ~= ""
			then workspace.normalize(wt.checkout)
			else nil
		local worktreeDir: string? = if typeof(wt) == "table" and typeof(wt.dir) == "string" and wt.dir ~= ""
			then workspace.normalize(wt.dir)
			else nil
		if not checkout or not worktreeDir then
			local targetFile = schema.locate.forRun(view.run, view.checkpoint.state, nil, view.run.inputs)
			if targetFile and runtime.isFile(targetFile) then
				local target = schema.load.target(targetFile)
				if target then
					checkout = checkout or schema.locate.checkout(target, targetFile, view.run.root)
					if not worktreeDir then
						local worktreesRoot, rootErr = workspace.worktreesOf(checkout :: string, target, runtime.env)
						if not worktreesRoot then
							return nil, rootErr
						end
						worktreeDir = `{worktreesRoot}/{view.run.id}`
					end
				end
			end
		end
		if not checkout or not worktreeDir then
			return nil, `run {view.run.id} has no target checkout or worktree path`
		end
		local ok, err = workspace.openWorktree(runtime :: any, {
			checkout = checkout :: string,
			dir = worktreeDir :: string,
			branch = branch,
		})
		if not ok then
			return nil, err
		end
		return `opened {branch} in {worktreeDir}`, nil
	end

	-- Fallback: an orphan `limen/<id>` branch in the resolved target.
	local target, _, checkout, targetErr = resolveTarget(cliRoot, cwd, options and options.target)
	if target and checkout then
		local branch = `limen/{id}`
		if workspace.git(runtime :: any, checkout, { "show-ref", "--verify", "--quiet", `refs/heads/{branch}` }).ok then
			local worktreesRoot, rootErr = workspace.worktreesOf(checkout, target, runtime.env)
			if not worktreesRoot then
				return nil, rootErr
			end
			local dir = `{worktreesRoot}/{id}`
			local ok, err = workspace.openWorktree(runtime :: any, {
				checkout = checkout,
				dir = dir,
				branch = branch,
			})
			if not ok then
				return nil, err
			end
			return `opened {branch} in {dir}`, nil
		end
	elseif targetErr and options and options.target then
		return nil, targetErr
	end
	return nil, `no run {id} in {runsDir}`
end

local function parseArgs(args: { string }): ({ string }, string?, string?, boolean, string?)
	local positional: { string } = {}
	local targetArg: string? = nil
	local sinceArg: string? = nil
	local asJson = false
	local index = 1
	while index <= #args do
		local arg = args[index]
		if arg == "--target" then
			if args[index + 1] == nil then
				return positional, targetArg, sinceArg, asJson, "--target requires a value"
			end
			targetArg = args[index + 1]
			index += 2
		elseif arg == "--since" then
			if args[index + 1] == nil then
				return positional, targetArg, sinceArg, asJson, "--since requires a value"
			end
			sinceArg = args[index + 1]
			index += 2
		elseif arg == "--json" then
			asJson = true
			index += 1
		elseif string.match(arg, "^%-%-") then
			return positional, targetArg, sinceArg, asJson, `{arg} is not an option here`
		else
			table.insert(positional, arg)
			index += 1
		end
	end
	return positional, targetArg, sinceArg, asJson, nil
end

function runs.command(args: { string }, root: string, options: Options?): number
	local runsDir = workspace.normalize((options and options.runs) or `{root}/runs`)
	local cliRoot = (options and options.cliRoot) or root
	local cwd = (options and options.cwd) or runtime.cwd()
	local positional, targetArg, sinceArg, asJson, problem = parseArgs(args)
	if problem then
		return refuse(`limen runs: {problem}`)
	end

	local verb = positional[1]
	if verb ~= "report" and (sinceArg ~= nil or asJson) then
		return refuse("limen runs: --since and --json are only supported with `limen runs report`")
	end
	if verb == nil then
		local target, targetFile, checkout, err = resolveTarget(cliRoot, cwd, targetArg)
		if not target or not targetFile or not checkout then
			return refuse(`limen runs: {err}`)
		end
		events.sweep(runsDir)
		local entries = runs.list(target, targetFile, checkout, runsDir)
		runtime.print(runs.render(target.id, checkout, entries))
		return 0
	elseif verb == "report" and #positional == 1 then
		if sinceArg ~= nil and report.normalizeDate(sinceArg) == nil then
			return refuse(`limen runs report: invalid --since date "{sinceArg}" (use YYYY-MM-DD or ISO 8601)`)
		end
		local runDirs = runs.runsDirs(root, options and options.runs)
		local data = report.collect(runDirs, {
			target = targetArg,
			since = sinceArg,
		})
		if asJson then
			runtime.print(runtime.jsonEncode(data))
		else
			runtime.print(report.render(data))
		end
		return 0
	elseif verb == "prune" and #positional == 1 then
		local target, targetFile, checkout, err = resolveTarget(cliRoot, cwd, targetArg)
		if not target or not targetFile or not checkout then
			return refuse(`limen runs prune: {err}`)
		end
		local actions, errs = runs.prune(target, targetFile, checkout, runsDir)
		if #actions == 0 and #errs == 0 then
			runtime.print(`nothing to prune for {target.id}`)
		else
			for _, line in actions do
				runtime.print(line)
			end
		end
		for _, line in errs do
			runtime.eprint(line)
		end
		return if #errs > 0 then 1 else 0
	elseif verb == "open" and #positional == 2 then
		local opened, err = runs.open(positional[2], root, runsDir, {
			cliRoot = cliRoot,
			cwd = cwd,
			target = targetArg,
		})
		if not opened then
			return refuse(`limen runs open: {err}`)
		end
		runtime.print(opened)
		return 0
	end
	return refuse("usage: " .. table.concat(runs.USAGE, "\n       "))
end

return table.freeze(runs)
