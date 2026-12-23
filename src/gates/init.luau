--!strict
-- The gate library: nodes that measure a run's work and change nothing. Each
-- reads the run's state (the brief, the worktree, the sessions) and the
-- target, judges one thing, and passes or fails with findings. None reaches a
-- harness: scripts/check-imports fails this directory if one ever does.
--
--   commands        reruns in the worktree any target setup step whose paths
--                   match a file the attempt changed, then runs every `Done
--                   when` command where the preflight ran it (or, marked
--                   no-worse, counts no more than on the base), and every
--                   standing check of the target whose paths match the
--                   attempt's changes in the worktree
--   ownership       every file the attempt changed is the node's role's
--   paths           no tool call of a session named a path outside the worktree

local briefs = require("@brief")
local commandLogs = require("@workflow/logs")
local planCheck = require("@conventions/plan")
local pathAudit = require("@self/paths")
local schema = require("@schema")
local scope = require("@scope")
local silo = require("@work/silo")
local steps = require("@workspace/steps")
local workflow = require("@workflow/types")

type Ctx = workflow.DeterministicContext
type Result = workflow.Result

type SeatedResult = {
	seat: string,
	id: string,
	claim: string,
	ok: boolean,
	status: string,
	code: number?,
	command: string?,
	summary: string,
	findings: { any },
	findingsFile: string?,
	settings: string,
	log: string?,
}

-- What the commit node leaves in the worktree, and no commit or gate counts.
local OWN = ".jig/"

local gates = {}

local function fail(summary: string, details: { [string]: unknown }?, feedback: { string }?, pins: { [string]: unknown }?): Result
	return { ok = false, summary = summary, details = details, feedback = feedback or { summary }, pins = pins }
end

local function git(ctx: Ctx, dir: string, args: { string }): (string?, string?)
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = ctx.tools.run("git", full)
	if not result.ok then
		return nil, (string.gsub(result.stderr, "%s+$", ""))
	end
	return (string.gsub(result.stdout, "%s+$", "")), nil
end

local function lines(text: string): { string }
	local out = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		table.insert(out, line)
	end
	return out
end

local function nonEmptyLines(text: string): { string }
	local out: { string } = {}
	local normalized = string.gsub(text, "\r\n", "\n")
	for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
		if string.match(line, "%S") ~= nil then
			table.insert(out, line)
		end
	end
	return out
end

local function parseStdout(stdout: string): (string, { string })
	local normalized = string.gsub(stdout, "\r\n", "\n")
	local first = string.match(normalized, "^([^\n]*)") or ""
	local rest = string.match(normalized, "^[^\n]*\n(.*)$") or ""
	return first, nonEmptyLines(rest)
end

local function makeDirs(tools: workflow.Tools, dir: string)
	local norm = string.gsub(string.gsub(dir, "\\", "/"), "/+$", "")
	if norm == "" or tools.isDir(norm) then
		return
	end
	local parent = string.match(norm, "^(.*)/[^/]+$")
	if parent and parent ~= "" and not string.match(parent, "^%a:$") then
		makeDirs(tools, parent)
	end
	if not tools.isDir(norm) then
		tools.makeDir(norm)
	end
end

local function copyPackTree(tools: workflow.Tools, from: string, to: string)
	makeDirs(tools, to)
	for _, name in tools.listDir(from) do
		if name == ".git" then
			continue
		end
		local src = `{from}/{name}`
		local dst = `{to}/{name}`
		if tools.isDir(src) then
			copyPackTree(tools, src, dst)
		elseif tools.isFile(src) then
			tools.writeFile(dst, tools.readFile(src))
		end
	end
end

local function ancestorLuaurc(tools: workflow.Tools, dir: string): string?
	local current = string.gsub(schema.locate.absolute(dir), "/+$", "")
	while current ~= "" do
		local candidate = `{current}/.luaurc`
		if tools.isFile(candidate) then
			return candidate
		end
		local parent = string.match(current, "^(.*)/[^/]+$")
		if not parent or parent == current then
			break
		end
		current = parent
	end
	return nil
end

local function luaurcHasJig(tools: workflow.Tools, file: string): boolean
	local ok, decoded = pcall(tools.jsonDecode, tools.readFile(file))
	if not ok or typeof(decoded) ~= "table" then
		return false
	end
	local aliases = (decoded :: { [string]: unknown }).aliases
	return typeof(aliases) == "table" and typeof((aliases :: { [string]: unknown }).jig) == "string"
end

local function packMentionsJigAlias(tools: workflow.Tools, dir: string): boolean
	local function scan(at: string): boolean
		for _, name in tools.listDir(at) do
			if name == ".git" then
				continue
			end
			local full = `{at}/{name}`
			if tools.isDir(full) then
				if scan(full) then
					return true
				end
			elseif (string.sub(name, -5) == ".luau" or string.sub(name, -4) == ".lua") and tools.isFile(full) then
				if string.find(tools.readFile(full), "@jig", 1, true) ~= nil then
					return true
				end
			end
		end
		return false
	end
	return tools.isDir(dir) and scan(dir)
end

-- Ensures `@jig` resolves via `.luaurc` to an isolated copy of the published
-- API outside jig's tree without writing into the pack or authored project
-- folders: provisions `.jig/local/api/` for installed packs, and stages
-- bundled and other external packs into `stageRoot` beside `stageRoot/api/`.
local function packDirForCheck(
	tools: workflow.Tools,
	targetFile: string,
	seatSlug: string,
	check: schema.LoadedCheck,
	stageRoot: string,
	staged: { [string]: string }
): string
	local jigDir = schema.install.jigDirFor(targetFile)
	if schema.install.isInsideLocal(check.dir, jigDir) then
		local localDir = `{jigDir}/{schema.install.LOCAL}`
		schema.locate.provisionApi(localDir, tools)
		return check.dir
	end
	if not schema.locate.isInside(check.dir, schema.locate.jigRoot()) then
		local existingRc = ancestorLuaurc(tools, check.dir)
		if existingRc and not luaurcHasJig(tools, existingRc) and not packMentionsJigAlias(tools, check.dir) then
			return check.dir
		end
	end
	local cacheKey = `{seatSlug}|{string.lower(schema.locate.absolute(check.dir))}`
	if staged[cacheKey] then
		return staged[cacheKey]
	end
	schema.locate.provisionApi(stageRoot, tools)
	local packSlug = string.gsub(check.pack, "/", "-")
	local dest = `{stageRoot}/{seatSlug}-{packSlug}`
	if tools.isDir(dest) then
		tools.removeDir(dest)
	end
	copyPackTree(tools, check.dir, dest)
	staged[cacheKey] = dest
	return dest
end

-- Validates a seated check's findings file when written; keeps valid documents
-- beside the check's log and returns a one-line problem message when invalid.
local function collectFindings(
	tools: workflow.Tools,
	stagePath: string,
	runDir: string,
	nodeId: string,
	attemptNumber: number,
	seatSlug: string,
	checkId: string
): (string?, string?)
	if not tools.isFile(stagePath) then
		return nil, nil
	end
	local raw = tools.readFile(stagePath)
	pcall(tools.removeFile, stagePath)
	local decOk, decoded = pcall(tools.jsonDecode, raw)
	if not decOk then
		local firstLine = string.match(tostring(decoded), "^([^\r\n]+)") or tostring(decoded)
		return nil, `invalid findings document: not valid JSON ({firstLine})`
	end
	local doc, issues = schema.validate.finding(decoded, "findings")
	if not doc or #issues > 0 then
		return nil, `invalid findings document: {table.concat(issues, "; ")}`
	end
	local normRun = string.gsub(string.gsub(runDir, "\\", "/"), "/+$", "")
	makeDirs(tools, `{normRun}/logs`)
	local rel = `logs/{nodeId}-{attemptNumber}-{checkId}.findings.json`
	if tools.isFile(`{normRun}/{rel}`) then
		rel = `logs/{nodeId}-{attemptNumber}-{seatSlug}-{checkId}.findings.json`
	end
	tools.writeFile(`{normRun}/{rel}`, raw)
	return rel, nil
end

-- Returns an absolute snapshot path for seated checks, writing a minimal
-- snapshot beside the run's snapshots when called outside the workflow runner.
local function snapshotFor(ctx: Ctx, worktree: any): string
	if typeof(ctx.snapshot) == "string" and ctx.snapshot ~= "" then
		return schema.locate.absolute(ctx.snapshot)
	end
	local attempt = if ctx.judging then ctx.judging.attempt else 1
	local snapDir = schema.locate.absolute(`{ctx.run.dir}/snapshots`)
	makeDirs(ctx.tools, snapDir)
	local path = `{snapDir}/{ctx.node.id}-{attempt}.json`
	if not ctx.tools.isFile(path) then
		local data = {
			version = 1,
			run = ctx.run.id,
			node = ctx.node.id,
			attempt = attempt,
			worktree = worktree.dir,
			base = worktree.commit,
			changed = ctx.tools.jsonArray({}),
			paths = ctx.tools.jsonArray({}),
			policies = {},
		}
		ctx.tools.writeFile(path, ctx.tools.jsonEncode(data) .. "\n")
	end
	return path
end

local function worktreeOf(ctx: Ctx): any
	local worktree = ctx.state.worktree
	if typeof(worktree) ~= "table" then
		error("no worktree: a worktree node runs before any gate", 0)
	end
	return worktree
end

-- The run's target: the recorded target file, else located by id.
local function targetOf(ctx: Ctx): (schema.Target, string)
	local targetFile, id = schema.locate.forRun(ctx.run, ctx.state, nil, ctx.inputs)
	if not targetFile then
		error(`target {tostring(id)}: no target named`, 0)
	end
	local target, issues = schema.load.target(targetFile)
	if not target then
		error(`target {tostring(id)}: {table.concat(issues, "; ")}`, 0)
	end
	return target, targetFile
end

local function packOf(ctx: Ctx, target: schema.Target, targetFile: string): schema.LoadedPack
	local loaded, issues = scope.packFor(target, nil, { root = ctx.run.root, targetFile = targetFile })
	if not loaded then
		error(`pack for {target.id}: {table.concat(issues, "; ")}`, 0)
	end
	return loaded
end

local function roleOf(loaded: schema.LoadedPack, id: string?): schema.Role
	for _, role in loaded.roles do
		if role.id == id then
			return role
		end
	end
	error(`pack {loaded.pack.id} has no role {tostring(id)}`, 0)
end

-- Every file changed since the base: committed on the branch, or still in the
-- worktree. Never against the target's branch, which may have moved.
function gates.changed(ctx: Ctx, worktree: any): { string }
	local seen: { [string]: boolean } = {}
	local out: { string } = {}
	local function add(path: string)
		if string.sub(path, 1, #OWN) ~= OWN and not seen[path] then
			seen[path] = true
			table.insert(out, path)
		end
	end
	for _, path in lines(git(ctx, worktree.dir, { "diff", "--name-only", worktree.commit, "HEAD" }) or "") do
		add(path)
	end
	for _, entry in planCheck.status(ctx, worktree.dir, { "--untracked-files=all" }) or {} do
		add(entry.path)
	end
	table.sort(out)
	return out
end

-- What git ignores in `dir`, each path as git shows it, a folder ending in "/".
local function ignoredOf(ctx: Ctx, dir: string): { string }
	local ignored: { string } = {}
	for _, entry in planCheck.status(ctx, dir, { "--ignored", "--untracked-files=normal" }) or {} do
		if entry.code == "!!" and string.sub(entry.path, 1, #OWN) ~= OWN then
			table.insert(ignored, entry.path)
		end
	end
	return ignored
end

-- Non-ignored changes git shows in `dir`, keyed by path with status code and
-- content hash ("gone" when absent), excluding jig's own folder.
local function worktreeState(ctx: Ctx, dir: string): { [string]: { code: string, hash: string } }
	local state: { [string]: { code: string, hash: string } } = {}
	for _, entry in planCheck.status(ctx, dir, { "--untracked-files=all" }) or {} do
		if string.sub(entry.path, 1, #OWN) ~= OWN then
			local full = `{dir}/{entry.path}`
			local hash = if ctx.tools.isFile(full) then ctx.tools.sha256(ctx.tools.readFile(full)) else "gone"
			state[entry.path] = { code = entry.code, hash = hash }
		end
	end
	return state
end

-- Paths whose non-ignored git status or file content changed since `before`.
local function changedSince(ctx: Ctx, dir: string, before: { [string]: { code: string, hash: string } }): { string }
	local after = worktreeState(ctx, dir)
	local diff: { string } = {}
	for path, now in after do
		local prev = before[path]
		if not prev or prev.code ~= now.code or prev.hash ~= now.hash then
			table.insert(diff, path)
		end
	end
	for path in before do
		if not after[path] then
			table.insert(diff, path)
		end
	end
	table.sort(diff)
	return diff
end

local function stepIds(results: { steps.StepResult }): { string }
	local ids: { string } = {}
	for _, item in results do
		table.insert(ids, item.id)
	end
	return ids
end

local SHELL_META: { [string]: boolean } = {
	[";"] = true,
	["&"] = true,
	["|"] = true,
	[">"] = true,
	["<"] = true,
	["("] = true,
	[")"] = true,
	["`"] = true,
	["$"] = true,
	["*"] = true,
	["?"] = true,
	["["] = true,
	["]"] = true,
	["\n"] = true,
	["\r"] = true,
}

-- Splits a simple shell command into argv when it uses no shell operators,
-- variable expansions, globs, or leading assignments; returns nil otherwise.
local function parseSimpleCommand(command: string): { string }?
	local argv: { string } = {}
	local len = #command
	local i = 1
	while i <= len do
		while i <= len and (string.sub(command, i, i) == " " or string.sub(command, i, i) == "\t") do
			i += 1
		end
		if i > len then
			break
		end
		local first = string.sub(command, i, i)
		if first == "#" or first == "~" then
			return nil
		end
		local parts: { string } = {}
		local sawQuoted = false
		while i <= len do
			local ch = string.sub(command, i, i)
			if ch == " " or ch == "\t" then
				break
			elseif SHELL_META[ch] then
				return nil
			elseif ch == "'" then
				sawQuoted = true
				local close = string.find(command, "'", i + 1, true)
				if not close then
					return nil
				end
				table.insert(parts, string.sub(command, i + 1, close - 1))
				i = close + 1
			elseif ch == '"' then
				sawQuoted = true
				i += 1
				local closed = false
				while i <= len do
					local q = string.sub(command, i, i)
					if q == '"' then
						closed = true
						i += 1
						break
					elseif q == "$" or q == "`" then
						return nil
					elseif q == "\\" then
						if i + 1 > len then
							return nil
						end
						local nextCh = string.sub(command, i + 1, i + 1)
						if nextCh == '"' or nextCh == "\\" then
							table.insert(parts, nextCh)
							i += 2
						else
							return nil
						end
					else
						table.insert(parts, q)
						i += 1
					end
				end
				if not closed then
					return nil
				end
			elseif ch == "\\" then
				if i + 1 > len then
					return nil
				end
				table.insert(parts, string.sub(command, i + 1, i + 1))
				i += 2
			else
				table.insert(parts, ch)
				i += 1
			end
		end
		local word = table.concat(parts)
		if #argv == 0 and not sawQuoted and string.find(word, "=", 1, true) ~= nil then
			return nil
		end
		table.insert(argv, word)
	end
	if #argv == 0 then
		return nil
	end
	return argv
end

local function normDir(dir: string, isWindows: boolean): string
	local norm = string.gsub(dir, "\\", "/")
	norm = string.gsub(norm, "/%./", "/") :: string
	norm = string.gsub(norm, "/%.$", "") :: string
	norm = string.gsub(norm, "/+$", "") :: string
	if isWindows then
		return string.lower(norm)
	end
	return norm
end

local function commandKey(dir: string, argv: { string }, isWindows: boolean): string
	local parts = { normDir(dir, isWindows) }
	for _, arg in argv do
		table.insert(parts, arg)
	end
	return table.concat(parts, "\0")
end

-- Where the Done when commands run: the worktree, unless the gate has a role
-- that may not read every tracked file, as the preflight found it; then a silo
-- built as the preflight built its own, from the worktree's files as they
-- stand, the work's included. Returns the directory, whether it is a silo to
-- remove after, or nil and why.
local function workspaceOf(ctx: Ctx, worktree: any, target: schema.Target, targetFile: string, outputs: { string }): (string?, boolean, string?)
	if not ctx.node.role then
		return worktree.dir, false, nil
	end
	local loaded = packOf(ctx, target, targetFile)
	local role = roleOf(loaded, ctx.node.role)
	local tools = ctx.tools :: any
	local base, baseProblem = silo.plan(tools, target, role, loaded.roles, worktree.dir)
	if not base then
		return nil, false, baseProblem
	end
	if not base.siloed then
		return worktree.dir, false, nil
	end
	local plan, problem = silo.plan(tools, target, role, loaded.roles, worktree.dir, silo.current(tools, worktree.dir))
	if not plan then
		return nil, false, problem
	end
	local at = `{ctx.tools.tempDir()}/jig/{ctx.run.id}/commands/{ctx.node.id}`
	if ctx.tools.isDir(at) then
		ctx.tools.removeDir(at)
	end
	local given, buildProblem = silo.build(tools, plan, worktree.dir, at, outputs)
	if not given then
		pcall(ctx.tools.removeDir, at)
		return nil, false, buildProblem
	end
	return at, true, nil
end

-- Every Done when command, preceded by rerunning any target setup step whose
-- paths match a file the attempt changed, and followed by the target's
-- standing checks and every seated pack's checks: Done when runs where
-- preflight ran (in a silo when the role is siloed), while setup reruns,
-- target checks and seated checks run from the worktree with the worktree's
-- environment, seated checks in key order with settings written beside the
-- snapshot.
function gates.commands(ctx: Ctx): Result
	local worktree = worktreeOf(ctx)
	local commands = (ctx.state.brief and ctx.state.brief.commands) or {}
	if #commands == 0 then
		return fail("the brief names no Done when command, so nothing was run")
	end
	local target, targetFile = targetOf(ctx)
	local loadedSeats: { schema.LoadedSeat } = {}
	if target.seats and next(target.seats) ~= nil then
		local active, activeIssues = schema.load.activePacks(target, {
			root = ctx.run.root,
			packs = if ctx.tools.isDir(`{ctx.run.root}/packs`) then nil else schema.locate.jigPacks(),
			targetFile = targetFile,
		})
		if not active then
			return fail(
				table.concat(activeIssues, "; "),
				{ issues = activeIssues, seated = ctx.tools.jsonArray({}) } :: any,
				activeIssues
			)
		end
		loadedSeats = active.seats
	end
	local setupSteps = target.setup or {}
	local hasChecks = target.checks ~= nil and #target.checks > 0
	local attempted: { string } = if #setupSteps > 0 or hasChecks then gates.attempted(ctx, worktree) else {}
	local attemptNumber = (ctx.judging and ctx.judging.attempt) or ctx.attempt or 1
	local writeLog: commandLogs.Writer? = if typeof(ctx.run.dir) == "string" and ctx.run.dir ~= ""
		then commandLogs.writer(ctx.tools, ctx.run.dir, ctx.node.id, attemptNumber)
		else nil
	local pins: { [string]: any } = ctx.run.pins or {}
	local existingOutputs: { string } = (pins.setup and pins.setup.outputs) or {}
	local outputs: { string } = table.clone(existingOutputs)
	local rerunResults: { steps.StepResult } = {}
	local addedOutputs: { string } = {}
	local updatedPins: { [string]: unknown }? = nil
	if #setupSteps > 0 and steps.needsRerun(setupSteps, attempted) then
		local beforeIgnored = ignoredOf(ctx, worktree.dir)
		local hadIgnored: { [string]: boolean } = {}
		for _, path in beforeIgnored do
			hadIgnored[path] = true
		end
		local beforeWork = worktreeState(ctx, worktree.dir)
		local results, failed = steps.rerun(ctx.tools, worktree.dir, setupSteps, { env = worktree.env, changed = attempted, log = writeLog })
		rerunResults = results
		if failed then
			local last = results[#results]
			local output = last.output or ""
			local logPart = if last.log then ` (log: {last.log})` else ""
			local body = if output ~= "" then `\n{output}` else ""
			return fail(
				`setup rerun failed in the worktree ({last.id}): {failed}{logPart}{body}`,
				{
					setup = ctx.tools.jsonArray(results),
					commands = ctx.tools.jsonArray({}),
					checks = ctx.tools.jsonArray({}),
					seated = ctx.tools.jsonArray({}),
				} :: any
			)
		end
		local leftChanged = changedSince(ctx, worktree.dir, beforeWork)
		if #leftChanged > 0 then
			local ids = stepIds(results)
			return fail(
				`setup rerun ({table.concat(ids, ", ")}) left {#leftChanged} change(s) git shows in the worktree, which every gate would count as the work's: {table.concat(leftChanged, ", ")}`,
				{
					setup = ctx.tools.jsonArray(results),
					changed = leftChanged,
					commands = ctx.tools.jsonArray({}),
					checks = ctx.tools.jsonArray({}),
					seated = ctx.tools.jsonArray({}),
				} :: any
			)
		end
		local afterIgnored = ignoredOf(ctx, worktree.dir)
		local known: { [string]: boolean } = {}
		for _, path in outputs do
			known[path] = true
		end
		for _, path in afterIgnored do
			if not hadIgnored[path] then
				table.insert(addedOutputs, path)
				if not known[path] then
					known[path] = true
					table.insert(outputs, path)
				end
			end
		end
		if #addedOutputs > 0 then
			local nextSetup = if typeof(pins.setup) == "table" then table.clone(pins.setup) else {}
			nextSetup.outputs = outputs
			updatedPins = { setup = nextSetup }
		end
	end
	local at, siloed, problem = workspaceOf(ctx, worktree, target, targetFile, outputs)
	if not at then
		return fail(`the Done when commands could not be given a silo of what {tostring(ctx.node.role)} may read: {problem}`, nil, nil, updatedPins)
	end
	local where = if siloed then "silo" else "worktree"
	local counted: { [number]: boolean } = {}
	for _, index in (ctx.state.brief and ctx.state.brief.noWorse) or {} do
		counted[index] = true
	end
	local bases: { [string]: number } = ctx.state.baseCounts or {}
	local isWindows = ctx.tools.os == "windows"
	local doneByKey: { [string]: { status: string, seconds: number, code: number, output: string?, log: string? } } = {}
	local ran, doneFeedback, compared = {}, {}, {}
	for index, command in commands do
		local began = os.clock()
		local result = ctx.tools.run("sh", { "-c", command }, { cwd = at, env = worktree.env })
		local seconds = os.clock() - began
		local logPath = if writeLog then writeLog(command, result.code, result.stdout, result.stderr) else nil
		local logPart = if logPath then ` (log: {logPath})` else ""
		local output = commandLogs.tailBytes(result.stdout, result.stderr, 2000)
		local entry: { [string]: any } = { command = command, code = result.code, ok = result.ok, output = output, log = logPath }
		table.insert(ran, entry)
		local parsedArgv = parseSimpleCommand(command)
		if parsedArgv then
			local key = commandKey(at, parsedArgv, isWindows)
			if not doneByKey[key] then
				doneByKey[key] = {
					status = if result.ok then "passed" else "failed",
					seconds = seconds,
					code = result.code,
					output = if result.ok then nil else commandLogs.tailLines(result.stdout, result.stderr, 40),
					log = logPath,
				}
			end
		end
		if counted[index] then
			local count, base = briefs.count(result.stdout), bases[tostring(index)]
			entry.count, entry.base = count, base
			entry.ok = count ~= nil and base ~= nil and count <= base
			if base == nil then
				table.insert(doneFeedback, `Done when command {index} is marked no-worse and the run holds no count from the base, which its preflight keeps: {command}{logPart}`)
			elseif count == nil then
				table.insert(doneFeedback, `Done when command {index} printed no count on its last line, where the base counted {base}: {command}{logPart}\n{output}`)
			elseif count > base then
				table.insert(doneFeedback, `Done when command {index} counts {count}, more than the base's {base}: {command}{logPart}\n{output}`)
			else
				table.insert(compared, `command {index} counts {count}, the base {base}`)
			end
		elseif not result.ok then
			table.insert(doneFeedback, `Done when command {index} exited {result.code}: {command}{logPart}\n{output}`)
		end
	end
	if siloed then
		pcall(ctx.tools.removeDir, at)
	end
	local checkDir: string = worktree.dir
	local checkRun: workflow.RunOptions = { cwd = checkDir, env = worktree.env }
	local checkResults: { steps.StepResult } = {}
	local checkFeedback: { string } = {}
	local failedIds: { string } = {}
	local checksPassed, checksFailed, checksSkipped = 0, 0, 0
	if hasChecks then
		local reusedChecks: { [string]: steps.StepResult } = {}
		for _, item in target.checks :: { schema.Check } do
			local itemCwd = if item.cwd == "." then checkDir else `{checkDir}/{item.cwd}`
			local prev = doneByKey[commandKey(itemCwd, item.run, isWindows)]
			if prev then
				reusedChecks[item.id] = {
					id = item.id,
					status = prev.status,
					command = table.concat(item.run, " "),
					seconds = prev.seconds,
					code = prev.code,
					output = prev.output,
					log = prev.log,
				}
			end
		end
		checkResults = steps.checks(ctx.tools, checkDir, target.checks :: { schema.Check }, {
			env = checkRun.env,
			changed = attempted,
			log = writeLog,
			reused = reusedChecks,
		})
		for _, item in checkResults do
			if item.status == "passed" then
				checksPassed += 1
			elseif item.status == "skipped" then
				checksSkipped += 1
			else
				checksFailed += 1
				table.insert(failedIds, item.id)
				local logPart = if item.log then ` (log: {item.log})` else ""
				local body = if item.output and item.output ~= "" then `\n{item.output}` else ""
				table.insert(checkFeedback, `target check {item.id} failed: {item.command}{logPart}{body}`)
			end
		end
	end
	local seatedResults: { SeatedResult } = {}
	local seatedFeedback: { string } = {}
	local seatedFailedNames: { string } = {}
	local seatedFailed = 0
	local seatedOffTotal = 0
	local seatedOffBySeat: { string } = {}
	local seatedOffDetails: { { seat: string, ids: { string } } } = {}
	local hasSeatedChecks = false
	for _, loadedSeat in loadedSeats do
		if #loadedSeat.pack.checks > 0 then
			hasSeatedChecks = true
		end
		if #loadedSeat.off.checks > 0 then
			seatedOffTotal += #loadedSeat.off.checks
			table.insert(seatedOffBySeat, `{loadedSeat.key}: {#loadedSeat.off.checks}`)
			table.insert(seatedOffDetails, {
				seat = loadedSeat.key,
				ids = ctx.tools.jsonArray(loadedSeat.off.checks),
			})
		end
	end
	if hasSeatedChecks then
		local snapshotPath = snapshotFor(ctx, worktree)
		local snapDir = schema.locate.parentDir(snapshotPath)
		local snapName = string.match(snapshotPath, "([^/]+)$") or `{ctx.node.id}.json`
		local snapStem = string.gsub(snapName, "%.json$", "")
		local findingsRunDir = if typeof(ctx.run.dir) == "string" and ctx.run.dir ~= ""
			then schema.locate.absolute(ctx.run.dir)
			else schema.locate.parentDir(snapDir)
		local runPacksDir = `{schema.locate.parentDir(snapDir)}/packs`
		local stageRoot = if schema.locate.isInside(runPacksDir, schema.locate.jigRoot())
			then `{ctx.tools.tempDir()}/jig/{ctx.run.id}/packs`
			else runPacksDir
		local stagedPacks: { [string]: string } = {}
		makeDirs(ctx.tools, snapDir)
		for _, loadedSeat in loadedSeats do
			local seatSlug = string.gsub(loadedSeat.key, "/", "-")
			for _, check in loadedSeat.pack.checks do
				local settingsPath = `{snapDir}/{snapStem}-{seatSlug}-{check.id}.settings.json`
				local findingsStagePath = `{snapDir}/{snapStem}-{seatSlug}-{check.id}.findings.json`
				ctx.tools.writeFile(settingsPath, ctx.tools.jsonEncode(loadedSeat.seat.settings) .. "\n")
				if ctx.tools.isFile(findingsStagePath) then
					pcall(ctx.tools.removeFile, findingsStagePath)
				end
				local packDir = packDirForCheck(ctx.tools, targetFile, seatSlug, check, stageRoot, stagedPacks)
				local usesFindings = false
				local argv: { string } = {}
				for _, part in check.run do
					if string.find(part, "{findings}", 1, true) ~= nil then
						usesFindings = true
					end
					local expanded = string.gsub(part, "{pack}", function()
						return packDir
					end)
					expanded = string.gsub(expanded, "{snapshot}", function()
						return snapshotPath
					end)
					expanded = string.gsub(expanded, "{settings}", function()
						return settingsPath
					end)
					expanded = string.gsub(expanded, "{findings}", function()
						return findingsStagePath
					end)
					table.insert(argv, expanded)
				end
				local program = argv[1]
				local args: { string } = {}
				table.move(argv, 2, #argv, 1, args)
				local commandLine = table.concat(argv, " ")
				local runOk, ranResult = pcall(ctx.tools.run, program, args, checkRun)
				if not runOk then
					if usesFindings and ctx.tools.isFile(findingsStagePath) then
						pcall(ctx.tools.removeFile, findingsStagePath)
					end
					local why = tostring(ranResult)
					local logPath = if writeLog then writeLog(commandLine, nil, "", why) else nil
					local logPart = if logPath then ` (log: {logPath})` else ""
					local summary = "the check could not run"
					seatedFailed += 1
					table.insert(seatedFailedNames, `{loadedSeat.key}:{check.id}`)
					table.insert(seatedResults, {
						seat = loadedSeat.key,
						id = check.id,
						claim = check.claim,
						ok = false,
						status = "error",
						command = commandLine,
						summary = summary,
						findings = ctx.tools.jsonArray({ why }),
						settings = settingsPath,
						log = logPath,
					})
					table.insert(seatedFeedback, `seated check {loadedSeat.key} {check.id}: {summary}: {why}{logPart}`)
				else
					local outcome = ranResult :: { ok: boolean, code: number, stdout: string, stderr: string }
					local logPath = if writeLog then writeLog(commandLine, outcome.code, outcome.stdout, outcome.stderr) else nil
					local logPart = if logPath then ` (log: {logPath})` else ""
					local findingsFile: string? = nil
					local findingsError: string? = nil
					if usesFindings then
						findingsFile, findingsError = collectFindings(
							ctx.tools,
							findingsStagePath,
							findingsRunDir,
							ctx.node.id,
							attemptNumber,
							seatSlug,
							check.id
						)
					end
					if outcome.code == 0 then
						local first, findings = parseStdout(outcome.stdout)
						if findingsError then
							table.insert(findings, findingsError)
							seatedFailed += 1
							table.insert(seatedFailedNames, `{loadedSeat.key}:{check.id}`)
							table.insert(seatedResults, {
								seat = loadedSeat.key,
								id = check.id,
								claim = check.claim,
								ok = false,
								status = "failed",
								code = 0,
								command = commandLine,
								summary = findingsError,
								findings = ctx.tools.jsonArray(findings),
								settings = settingsPath,
								log = logPath,
							})
							local body = if #findings > 0 then `\n{table.concat(findings, "\n")}` else ""
							table.insert(seatedFeedback, `seated check {loadedSeat.key} {check.id} failed: {findingsError}{logPart}{body}`)
						else
							local summary = if first ~= "" then first else `{check.id} passed`
							table.insert(seatedResults, {
								seat = loadedSeat.key,
								id = check.id,
								claim = check.claim,
								ok = true,
								status = "passed",
								code = 0,
								command = commandLine,
								summary = summary,
								findings = ctx.tools.jsonArray(findings),
								findingsFile = findingsFile,
								settings = settingsPath,
								log = logPath,
							})
						end
					elseif outcome.code == 1 then
						local first, findings = parseStdout(outcome.stdout)
						if findingsError then
							table.insert(findings, findingsError)
						end
						local summary = if first ~= "" then first elseif findingsError then findingsError else `{check.id} failed`
						seatedFailed += 1
						table.insert(seatedFailedNames, `{loadedSeat.key}:{check.id}`)
						table.insert(seatedResults, {
							seat = loadedSeat.key,
							id = check.id,
							claim = check.claim,
							ok = false,
							status = "failed",
							code = 1,
							command = commandLine,
							summary = summary,
							findings = ctx.tools.jsonArray(findings),
							findingsFile = findingsFile,
							settings = settingsPath,
							log = logPath,
						})
						local body = if #findings > 0 then `\n{table.concat(findings, "\n")}` else ""
						table.insert(seatedFeedback, `seated check {loadedSeat.key} {check.id} failed: {summary}{logPart}{body}`)
					else
						local stderrLines = nonEmptyLines(outcome.stderr)
						if findingsError then
							table.insert(stderrLines, findingsError)
						end
						local summary = "the check could not run"
						seatedFailed += 1
						table.insert(seatedFailedNames, `{loadedSeat.key}:{check.id}`)
						table.insert(seatedResults, {
							seat = loadedSeat.key,
							id = check.id,
							claim = check.claim,
							ok = false,
							status = "error",
							code = outcome.code,
							command = commandLine,
							summary = summary,
							findings = ctx.tools.jsonArray(stderrLines),
							findingsFile = findingsFile,
							settings = settingsPath,
							log = logPath,
						})
						local body = if #stderrLines > 0 then `\n{table.concat(stderrLines, "\n")}` else ""
						table.insert(seatedFeedback, `seated check {loadedSeat.key} {check.id}: {summary} (exit {outcome.code}){logPart}{body}`)
					end
				end
			end
		end
	end
	local details: { [string]: any } = {
		workspace = where,
		checksWorkspace = "worktree",
		setup = ctx.tools.jsonArray(rerunResults),
		commands = ran,
		checks = ctx.tools.jsonArray(checkResults),
		seated = ctx.tools.jsonArray(seatedResults),
	}
	if #seatedOffDetails > 0 then
		details.seatedOff = ctx.tools.jsonArray(seatedOffDetails)
	end
	if #addedOutputs > 0 then
		details.setupOutputs = addedOutputs
	end
	local feedback: { string } = {}
	table.move(doneFeedback, 1, #doneFeedback, 1, feedback)
	table.move(checkFeedback, 1, #checkFeedback, #feedback + 1, feedback)
	table.move(seatedFeedback, 1, #seatedFeedback, #feedback + 1, feedback)
	local said = if siloed then `, in a silo of what {ctx.node.role} may read` else ""
	local checkWhere = if siloed then ", in the worktree" else ""
	local function setupSummary(): string
		return `{#rerunResults} setup step(s) ran again ({table.concat(stepIds(rerunResults), ", ")})`
	end
	local function checksSummary(): string
		local skipped = if checksSkipped > 0 then `, {checksSkipped} skipped` else ""
		if checksFailed > 0 then
			return `{checksFailed} of {#checkResults} target check(s) failed ({table.concat(failedIds, ", ")}){skipped}{checkWhere}`
		end
		if checksSkipped > 0 then
			return `{checksPassed} of {#checkResults} target check(s) passed{skipped}{checkWhere}`
		end
		return `{#checkResults} target check(s) passed{checkWhere}`
	end
	local function seatedSummary(): string
		local offPart = if seatedOffTotal > 0 then `, {seatedOffTotal} left off ({table.concat(seatedOffBySeat, ", ")})` else ""
		if seatedFailed > 0 then
			return `{seatedFailed} of {#seatedResults} seated check(s) failed ({table.concat(seatedFailedNames, ", ")}){offPart}{checkWhere}`
		end
		if #seatedResults == 0 then
			return `0 seated check(s) ran{offPart}{checkWhere}`
		end
		return `{#seatedResults} seated check(s) passed{offPart}{checkWhere}`
	end
	local hasSeatedSummary = #seatedResults > 0 or seatedOffTotal > 0
	if #feedback > 0 then
		local first = string.match(feedback[1], "^[^\n]*") :: string
		if #checkResults == 0 and not hasSeatedSummary then
			local rerunPart = if #rerunResults > 0 then `; {setupSummary()}` else ""
			return fail(`{#doneFeedback} of {#commands} Done when command(s) failed{said}{rerunPart}: {first}`, details, feedback, updatedPins)
		end
		local donePart = if #doneFeedback > 0
			then `{#doneFeedback} of {#commands} Done when command(s) failed{said}`
			else `{#commands} Done when command(s) passed{said}`
		local parts = { donePart }
		if #rerunResults > 0 then
			table.insert(parts, setupSummary())
		end
		if #checkResults > 0 then
			table.insert(parts, checksSummary())
		end
		if hasSeatedSummary then
			table.insert(parts, seatedSummary())
		end
		local sep = if siloed then "; " else ", "
		return fail(`{table.concat(parts, sep)}: {first}`, details, feedback, updatedPins)
	end
	local extraParts = {}
	if #rerunResults > 0 then
		table.insert(extraParts, setupSummary())
	end
	if #checkResults > 0 then
		table.insert(extraParts, checksSummary())
	end
	if hasSeatedSummary then
		table.insert(extraParts, seatedSummary())
	end
	local extraSuffix = if #extraParts > 0 then `; {table.concat(extraParts, "; ")}` else ""
	if #compared > 0 then
		return {
			ok = true,
			summary = `{#commands} Done when command(s) passed{said}, {#commands - #compared} exiting 0 and {#compared} no worse than the base: {table.concat(compared, "; ")}{extraSuffix}`,
			details = details,
			pins = updatedPins,
		}
	end
	return { ok = true, summary = `{#commands} Done when command(s){said}, each exited 0{extraSuffix}`, details = details, pins = updatedPins }
end

-- The files an attempt changed: those still in the worktree, and those in
-- any commit since the base the run did not make. A commit the run made holds
-- work its own node's checks judged, such as the writer's docs after a revise.
function gates.attempted(ctx: Ctx, worktree: any): { string }
	local made: { [string]: boolean } = {}
	for _, sha in ctx.state.committed or {} do
		made[sha] = true
	end
	local seen: { [string]: boolean } = {}
	local out: { string } = {}
	local function add(path: string)
		if string.sub(path, 1, #OWN) ~= OWN and not seen[path] then
			seen[path] = true
			table.insert(out, path)
		end
	end
	for _, sha in lines(git(ctx, worktree.dir, { "rev-list", `{worktree.commit}..HEAD` }) or "") do
		if not made[sha] then
			for _, path in lines(git(ctx, worktree.dir, { "diff-tree", "--no-commit-id", "--name-only", "-r", sha }) or "") do
				add(path)
			end
		end
	end
	for _, entry in planCheck.status(ctx, worktree.dir, { "--untracked-files=all" }) or {} do
		add(entry.path)
	end
	table.sort(out)
	return out
end

function gates.ownership(ctx: Ctx): Result
	local worktree = worktreeOf(ctx)
	local target, targetFile = targetOf(ctx)
	local loaded = packOf(ctx, target, targetFile)
	local role = roleOf(loaded, ctx.node.role)
	local owns = role.owns[target.id] or {}
	local outside = {}
	local changed = gates.attempted(ctx, worktree)
	for _, path in changed do
		local mine = false
		for _, glob in owns do
			mine = mine or scope.glob.match(glob, path)
		end
		if not mine then
			table.insert(outside, path)
		end
	end
	if #outside > 0 then
		return fail(`{#outside} changed file(s) outside what {role.id} owns: {table.concat(outside, ", ")}`, { outside = outside, owns = owns })
	end
	return { ok = true, summary = `{#changed} changed file(s), each owned by {role.id}`, details = { changed = changed } }
end

-- Every tool call a client reported, each against the directory it worked
-- in: the worktree, or the workspace it was given. A client whose launcher
-- reads no reports, or that nobody launched, reports no calls, so nothing of
-- it is audited, and the summary says so. A check judges only the sessions of
-- the attempt it judges; an earlier attempt's calls were judged in their turn.
-- A folder the client reported keeping the session's own working files in is
-- the session's, as its workspace is.
function gates.paths(ctx: Ctx): Result
	local worktree = worktreeOf(ctx)
	local found: { pathAudit.Finding } = {}
	local calls, sessions, unreported = 0, 0, 0
	local judging = ctx.judging
	local home = ctx.tools.env("USERPROFILE") or ctx.tools.env("HOME")
	for _, session in ctx.state.sessions or {} do
		if judging and (session.node ~= judging.node or session.attempt ~= judging.attempt) then
			continue
		end
		sessions += 1
		local dir = if typeof(session.workspace) == "string" then session.workspace else worktree.dir
		local own: { pathAudit.Call } = {}
		local scratch: { string } = {}
		for _, event in session.events or {} do
			if event.kind == "call" and event.server == nil then
				table.insert(own, { tool = event.tool, input = event.input or {}, paths = event.paths or {} })
			elseif event.kind == "scratch" and typeof(event.path) == "string" then
				local path = event.path :: string
				if string.sub(path, 1, 2) == "~/" then
					if not home then
						continue
					end
					path = home .. string.sub(path, 2)
				end
				table.insert(scratch, path)
			end
		end
		if session.launcher ~= nil and session.init == nil then
			unreported += 1
		end
		calls += #own
		-- The paths the system named in the commands it gave the client, such
		-- as this repository's jig and the run's directory, and nothing below them.
		local named: { string } = {}
		for _, command in session.commands or {} do
			for _, path in pathAudit.named(command) do
				table.insert(named, path)
			end
		end
		local look: pathAudit.Look = {
			exists = function(path: string): boolean
				return ctx.tools.isFile(path) or ctx.tools.isDir(path)
			end,
			home = home,
		}
		for _, finding in pathAudit.outside(own, dir, look) do
			local given = false
			for _, path in named do
				given = given or (pathAudit.inside(finding.path, path) and pathAudit.inside(path, finding.path))
			end
			for _, path in scratch do
				given = given or pathAudit.inside(finding.path, path)
			end
			if not given then
				table.insert(found, finding)
			end
		end
	end
	if #found > 0 then
		local named = {}
		for _, finding in found do
			table.insert(named, `{finding.tool} named {finding.path}{if finding.why then ` ({finding.why})` else ""}`)
		end
		return fail(`{#found} path(s) outside the worktree or workspace that a call reached, in {calls} call(s): {table.concat(named, "; ")}`, { found = found :: any })
	end
	if sessions == 0 then
		return { ok = true, summary = "no client reported its calls, so none was audited", details = { audited = 0 } }
	end
	local unaudited = if unreported > 0 then `; {unreported} session(s) reported nothing, so were not audited` else ""
	return { ok = true, summary = `{calls} tool call(s), none reaching a path outside the worktree or workspace{unaudited}`, details = { audited = sessions - unreported } }
end

local CLAIMS: { [string]: string } = {
	commands = "Every Done when command passes",
	ownership = "Every changed file is the role's to change",
	paths = "No tool call a client reported named a path outside its worktree or workspace",
}

gates.CLAIMS = table.freeze(CLAIMS)

local NAMES: { [string]: (ctx: Ctx) -> Result } = {
	commands = gates.commands,
	ownership = gates.ownership,
	paths = gates.paths,
}

gates.NAMES = NAMES

-- Adds every gate to a registry, by name. A gate module reaches no harness,
-- so this writes the registry itself rather than through the engine's.
function gates.register(implementations: workflow.Implementations)
	for name, fn in NAMES do
		if implementations.gate[name] ~= nil then
			error(`a gate implementation called {name} is registered already`, 2)
		end
		implementations.gate[name] = fn
	end
end

return table.freeze(gates)
