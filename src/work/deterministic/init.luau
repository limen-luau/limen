--!strict
-- The deterministic nodes around a session's work in a target: code over the
-- run's state and the tools the runner hands it, reaching no harness.
--
--   worktree    a worktree of the target at the base, on a branch for the run
--   setup       the target's setup, run in the worktree
--   preflight   the brief's Done when commands on the unchanged base, in the
--               workspace the node's role will work in, before any session
--   commit      the session's commit plan, checked and then committed
--   integrate   the run's work brought to the target's branch, once accepted,
--               by the target's strategy
--
-- The target and base are the brief's, else the run's inputs `target` and
-- `base` (HEAD when absent). The worktree is `state.worktree`.

local briefs = require("@brief")
local commandLogs = require("@workflow/logs")
local commitRules = require("@conventions/commits")
local planCheck = require("@conventions/plan")
local schema = require("@schema")
local scope = require("@scope")
local silo = require("@work/silo")
local steps = require("@workspace/steps")
local workflow = require("@workflow/types")
local workspace = require("@workspace")

type Ctx = workflow.DeterministicContext
type Result = workflow.Result

-- One Done when command's outcome from a preflight, whether reused from an
-- earlier preflight on the same base commit or freshly run.
type PreflightCommandResult = {
	command: string,
	expected: string,
	code: number,
	ok: boolean,
	count: number?,
	output: string?,
	log: string?,
	reused: boolean?,
}

-- Where a session leaves its commit plan, inside its worktree. It is never
-- committed itself.
local PLAN = planCheck.PLAN

-- limen's own folder in a worktree, which no status of it counts.
local OWN = ".limen/"

local nodes = {}

nodes.PLAN = PLAN

local function join(dir: string, path: string): string
	if string.match(path, "^%a:") or string.match(path, "^/") then
		return path
	end
	return `{dir}/{path}`
end

local function fail(summary: string, details: { [string]: unknown }?, feedback: { string }?): Result
	return { ok = false, summary = summary, details = details, feedback = feedback }
end

-- A git command's success, by its exit code alone: a warning on stderr
-- (such as git's own CRLF-conversion notice) never fails a command that
-- exited zero, and stderr is kept for the caller only when it did not.
local function git(ctx: Ctx, dir: string, args: { string }): (string?, string?)
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = ctx.tools.run("git", full)
	if result.code ~= 0 then
		return nil, (string.gsub(result.stderr .. result.stdout, "%s+$", ""))
	end
	return (string.gsub(result.stdout, "%s+$", "")), nil
end

-- The paths a `git add` refusal names as ignored by a .gitignore file, when
-- `stderr` has that shape; empty when it names none, so the error was
-- something else.
local function ignoredPathsIn(stderr: string): { string }
	local body = string.match(stderr, "ignored by one of your %.gitignore files:\n(.-)\n[^\n]-Use %-f")
	local out: { string } = {}
	if not body then
		return out
	end
	for line in string.gmatch(body, "[^\r\n]+") do
		local trimmed = string.match(line, "^%s*(.-)%s*$")
		if trimmed and trimmed ~= "" then
			table.insert(out, trimmed)
		end
	end
	return out
end

local function targetOf(ctx: Ctx): (schema.Target?, string, string?)
	local targetFile, id = schema.locate.forRun(ctx.run, ctx.state, nil, ctx.inputs)
	if not targetFile then
		return nil, `target {tostring(id)}: no target named`, nil
	end
	local target, issues = schema.load.target(targetFile)
	return target, `target {tostring(id)}: {table.concat(issues, "; ")}`, targetFile
end

local function policyOf(ctx: Ctx): (commitRules.Policy?, string?)
	local target, problem, targetFile = targetOf(ctx)
	if not target or not targetFile then
		return nil, problem
	end
	local loaded, issues = scope.packFor(target, nil, { root = ctx.run.root, targetFile = targetFile })
	if not loaded then
		return nil, `pack for {target.id}: {table.concat(issues, "; ")}`
	end
	return commitRules.policyIn(loaded)
end

-- A worktree of the target at the base, under the target's worktrees path,
-- on a branch named for the run, with nothing above it a harness would read
-- as instructions. A worktree that fails that check is removed again.
function nodes.worktree(ctx: Ctx): Result
	local run, tools = ctx.run, ctx.tools
	local target, problem, targetFile = targetOf(ctx)
	if not target or not targetFile then
		return fail(problem)
	end
	local checkout = workspace.normalize(join(run.root, target.path))
	local worktreesRoot, rootProblem = workspace.worktreesOf(checkout, target, tools.env)
	if not worktreesRoot then
		return fail(rootProblem :: string)
	end
	local dir = `{worktreesRoot}/{run.id}`
	local base = (ctx.state.brief and ctx.state.brief.base) or ctx.inputs.base or "HEAD"
	-- A target that fetches branches from its remote's commit for the base,
	-- so a checkout that is behind its remote does not decide where work starts.
	local fetched: string? = nil
	if target.fetch then
		local got = tools.run("git", { "-C", checkout, "fetch", "--quiet", target.fetch, base })
		if not got.ok then
			return fail(`git fetch {target.fetch} {base} failed: {(string.gsub(got.stderr .. got.stdout, "%s+$", ""))}`)
		end
		fetched = `{target.fetch}/{base}`
		local known = tools.run("git", { "-C", checkout, "rev-parse", "--verify", "--quiet", `refs/remotes/{fetched}` })
		if not known.ok then
			return fail(`{target.fetch} has no branch {base} to branch from; a target that fetches takes its base from the remote's branches`)
		end
		base = `refs/remotes/{fetched}`
	end
	local worktree, added = workspace.addWorktree(tools, {
		checkout = checkout,
		base = base,
		dir = dir,
		branch = `limen/{run.id}`,
		env = target.env,
		bin = target.bin,
	})
	if not worktree then
		return fail(added :: string)
	end
	-- What the run's client reads from above its directory: the pinned
	-- harness's, else whatever any client pack or the target's pack names,
	-- since any client may come.
	local pins = run.harness
	local upward, configs = {}, {}
	if pins then
		upward, configs = pins.upward, if pins.userConfig then { pins.userConfig } else {}
	else
		local launchers = schema.load.allClientLaunchers(run.root)
		local loaded = scope.packFor(target, nil, { root = run.root, targetFile = targetFile })
		if loaded then
			for id, launcher in loaded.launchers do
				launchers[id] = launcher
			end
		end
		upward, configs = workspace.upwardOf(launchers, tools.env)
	end
	local hazards = workspace.instructions(tools, dir, upward, configs)
	if #hazards > 0 then
		workspace.removeWorktree(tools, worktree, true)
		local named = {}
		for _, hazard in hazards do
			table.insert(named, `{hazard.path} ({hazard.what})`)
		end
		return fail(`the worktree is not clean: {table.concat(named, "; ")}`, { hazards = hazards })
	end
	ctx.state.worktree = worktree
	local from = if fetched then `, {fetched} as fetched` else ""
	return {
		ok = true,
		summary = `{worktree.branch} at {string.sub(worktree.commit, 1, 7)}{from}, in {dir}`,
		details = { worktree = worktree :: any },
		pins = { branch = worktree.branch, base = worktree.commit, fetched = fetched },
	}
end

local function lines(text: string): { string }
	local out = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		table.insert(out, line)
	end
	return out
end

-- What git ignores in the worktree, each path as git shows it, a folder
-- ending in "/"; and what it shows as changed or untracked.
local function statusOf(ctx: Ctx, dir: string): ({ string }, { string })
	local ignored, changed = {}, {}
	for _, entry in planCheck.status(ctx, dir, { "--ignored", "--untracked-files=normal" }) or {} do
		if string.sub(entry.path, 1, #OWN) ~= OWN then
			table.insert(if entry.code == "!!" then ignored else changed, entry.path)
		end
	end
	return ignored, changed
end

-- The node's role, in the target's composed pack, or nil and why.
local function roleOf(ctx: Ctx, target: schema.Target, targetFile: string): (schema.Role?, { schema.Role }, string?)
	local loaded, issues = scope.packFor(target, nil, { root = ctx.run.root, targetFile = targetFile })
	if not loaded then
		return nil, {}, `pack for {target.id}: {table.concat(issues, "; ")}`
	end
	for _, role in loaded.roles do
		if role.id == ctx.node.role then
			return role, loaded.roles, nil
		end
	end
	return nil, loaded.roles, `pack {loaded.pack.id} has no role {tostring(ctx.node.role)}`
end

-- The target's setup, in the run's worktree with its environment, before
-- any agent node: what the target's commands need, such as installed
-- packages. A step with `roles` runs only when the node's role is listed;
-- `paths` never skips a step at setup time and decides only whether it reruns
-- after an attempt. What setup made, each path git ignores after it and did
-- not before, is pinned, so every workspace of the run is given it. A setup
-- that leaves a change git shows is refused: every gate would count it as
-- the work's.
function nodes.setup(ctx: Ctx): Result
	local worktree = ctx.state.worktree
	if typeof(worktree) ~= "table" then
		return fail("no worktree: a worktree node runs before setup")
	end
	local target, problem, targetFile = targetOf(ctx)
	if not target or not targetFile then
		return fail(problem)
	end
	local setupSteps = target.setup or {}
	if #setupSteps == 0 then
		return { ok = true, summary = `{target.id} declares no setup`, details = { steps = {} }, pins = { setup = { outputs = {} } } }
	end
	if ctx.node.role then
		local role, _, why = roleOf(ctx, target, targetFile)
		if not role then
			return fail(why :: string)
		end
	end
	local before = statusOf(ctx, worktree.dir)
	local had: { [string]: boolean } = {}
	for _, path in before do
		had[path] = true
	end
	local attemptNumber = (ctx.judging and ctx.judging.attempt) or ctx.attempt or 1
	local writeLog: commandLogs.Writer? = if typeof(ctx.run.dir) == "string" and ctx.run.dir ~= ""
		then commandLogs.writer(ctx.tools, ctx.run.dir, ctx.node.id, attemptNumber)
		else nil
	local results, failed = steps.setup(ctx.tools, worktree.dir, setupSteps, { env = worktree.env :: { [string]: string }?, role = ctx.node.role, log = writeLog })
	local ran, skipped = 0, 0
	for _, step in results do
		if step.status == "skipped" then
			skipped += 1
		else
			ran += 1
		end
	end
	local details: { [string]: any } = { steps = results }
	if failed then
		local last = results[#results]
		local logPart = if last.log then ` (log: {last.log})` else ""
		return fail(`setup failed in the worktree: {failed}{logPart}\n{last.output or ""}`, details)
	end
	local after, changed = statusOf(ctx, worktree.dir)
	if #changed > 0 then
		details.changed = changed
		return fail(`setup left {#changed} change(s) git shows in the worktree, which every gate would count as the work's: {table.concat(changed, ", ")}`, details)
	end
	local outputs = {}
	for _, path in after do
		if not had[path] then
			table.insert(outputs, path)
		end
	end
	details.outputs = outputs
	return {
		ok = true,
		summary = `{ran} setup step(s) ran in the worktree{if skipped > 0 then `, {skipped} skipped by their roles` else ""}; {#outputs} output(s) for every workspace`,
		details = details,
		pins = { setup = { outputs = outputs } },
	}
end

-- Where a command's cached preflight result lives: beside the runs this run
-- is one of, never inside the target, so a later preflight in any run
-- against the same root can reuse it. Nil when the run has no directory of
-- its own, as in a context built only to call the node directly.
local CACHE_FILE = "preflight-cache.json"

local function cachePathFor(ctx: Ctx): string?
	if typeof(ctx.run.dir) ~= "string" or ctx.run.dir == "" then
		return nil
	end
	return `{schema.locate.parentDir(ctx.run.dir)}/{CACHE_FILE}`
end

-- The exit code a prior preflight recorded for `command` on `commit`, read
-- fresh so a cache another run just wrote is seen. Only a pass or
-- fail-to-pass command is ever looked up: a no-worse command is read for its
-- printed count, which the cache does not hold.
local function cachedCode(ctx: Ctx, path: string, commit: string, command: string): number?
	if not ctx.tools.isFile(path) then
		return nil
	end
	local ok, decoded = pcall(function()
		return ctx.tools.jsonDecode(ctx.tools.readFile(path))
	end)
	if not ok or typeof(decoded) ~= "table" or typeof(decoded.entries) ~= "table" then
		return nil
	end
	for _, entry in decoded.entries :: { any } do
		if typeof(entry) == "table" and entry.commit == commit and entry.command == command and typeof(entry.code) == "number" then
			return entry.code
		end
	end
	return nil
end

-- Records the exit code observed for `command` on `commit`, replacing any
-- entry already held for the same pair.
local function recordCode(ctx: Ctx, path: string, commit: string, command: string, code: number)
	local entries: { any } = {}
	if ctx.tools.isFile(path) then
		local ok, decoded = pcall(function()
			return ctx.tools.jsonDecode(ctx.tools.readFile(path))
		end)
		if ok and typeof(decoded) == "table" and typeof(decoded.entries) == "table" then
			for _, entry in decoded.entries :: { any } do
				if not (typeof(entry) == "table" and entry.commit == commit and entry.command == command) then
					table.insert(entries, entry)
				end
			end
		end
	end
	table.insert(entries, { commit = commit, command = command, code = code })
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(ctx.tools, parent)
	end
	ctx.tools.writeFile(path, ctx.tools.jsonEncode({ version = 1, entries = entries }) .. "\n")
end

-- The brief's Done when commands, run before any session on the unchanged
-- base, in the workspace the node's role will work in, with the run's
-- environment, so a run that could not judge its work stops before it pays
-- for any. Each command must pass, unless the brief marks it fail-to-pass,
-- when it must fail: one that passes before the change witnesses nothing.
-- One marked no-worse must print a count, whatever it exits, and the count is
-- kept in the run's state as the base's, `state.baseCounts`, by the
-- command's index, for the commands gate to hold the work to. A pass or
-- fail-to-pass command already run by an earlier preflight on the same base
-- commit, word for word, reuses the exit code it recorded instead of running
-- again; a no-worse command always runs, since holding the work to the base
-- needs its printed count, which the cache does not hold.
-- In the worktree, a command may change nothing git shows. A silo is built
-- for the preflight as the session's would be, and removed after it.
function nodes.preflight(ctx: Ctx): Result
	local worktree, brief = ctx.state.worktree, ctx.state.brief
	if typeof(worktree) ~= "table" or typeof(brief) ~= "table" then
		return fail("no worktree or brief: preflight runs a brief's Done when commands in a run's worktree")
	end
	local commands: { string } = brief.commands or {}
	if #commands == 0 then
		return fail("the brief names no Done when command, so nothing would judge the work")
	end
	local target, problem, targetFile = targetOf(ctx)
	if not target or not targetFile then
		return fail(problem)
	end
	local role, roles, why = roleOf(ctx, target, targetFile)
	if not role then
		return fail(why :: string)
	end
	local tools = ctx.tools :: any
	local plan, planProblem = silo.plan(tools, target, role, roles, worktree.dir)
	if not plan then
		return fail(planProblem :: string)
	end
	local at = worktree.dir
	if plan.siloed then
		at = `{ctx.tools.tempDir()}/limen/{ctx.run.id}/preflight/{ctx.node.id}`
		if ctx.tools.isDir(at) then
			ctx.tools.removeDir(at)
		end
		local pins: { [string]: any } = ctx.run.pins or {}
		local outputs = (pins.setup and pins.setup.outputs) or {}
		local given, buildProblem = silo.build(tools, plan, worktree.dir, at, outputs)
		if not given then
			pcall(ctx.tools.removeDir, at)
			return fail(`preflight could not build a silo of what {role.id} may read: {buildProblem}`)
		end
	end
	local _, before = statusOf(ctx, worktree.dir)
	local marked: { [number]: string } = {}
	for _, index in brief.failToPass or {} do
		marked[index] = "fail"
	end
	for _, index in brief.noWorse or {} do
		marked[index] = "count"
	end
	local ran: { PreflightCommandResult }, problems = {}, {}
	local counts: { [string]: number } = {}
	local attemptNumber = (ctx.judging and ctx.judging.attempt) or ctx.attempt or 1
	local writeLog: commandLogs.Writer? = if typeof(ctx.run.dir) == "string" and ctx.run.dir ~= ""
		then commandLogs.writer(ctx.tools, ctx.run.dir, ctx.node.id, attemptNumber)
		else nil
	local cachePath = cachePathFor(ctx)
	local shortBase = string.sub(worktree.commit, 1, 7)
	local reused = 0
	for index, command in commands do
		local expected = marked[index] or "pass"
		local cacheable = cachePath ~= nil and (expected == "pass" or expected == "fail")
		local hit = if cacheable then cachedCode(ctx, cachePath :: string, worktree.commit, command) else nil
		if hit ~= nil then
			reused += 1
			local ok = hit == 0
			table.insert(ran, { command = command, expected = expected, code = hit, ok = ok, reused = true })
			if expected == "pass" and not ok then
				table.insert(
					problems,
					`Done when command {index} exited {hit} on the unchanged base, reused from a preflight that already ran it on {shortBase}: {command}`
				)
			elseif expected == "fail" and ok then
				table.insert(
					problems,
					`Done when command {index} is marked fail-to-pass and passed on the unchanged base, reused from a preflight that already ran it on {shortBase}, so it witnesses nothing: {command}`
				)
			end
		else
			local result = ctx.tools.run("sh", { "-c", command }, { cwd = at, env = worktree.env })
			local logPath = if writeLog then writeLog(command, result.code, result.stdout, result.stderr) else nil
			local logPart = if logPath then ` (log: {logPath})` else ""
			local output = commandLogs.tailLines(result.stdout, result.stderr, 40)
			local count = if expected == "count" then briefs.count(result.stdout) else nil
			table.insert(ran, { command = command, expected = expected, code = result.code, ok = result.ok, count = count, output = output, log = logPath })
			if expected == "count" then
				if count then
					counts[tostring(index)] = count
				else
					table.insert(problems, `Done when command {index} is marked no-worse and its output's last line is no count, so nothing could hold the work to the base: {command}{logPart}\n{commandLogs.tailLines(output, "", 15)}`)
				end
			elseif expected == "pass" and not result.ok then
				table.insert(problems, `Done when command {index} exited {result.code} on the unchanged base: {command}{logPart}\n{commandLogs.tailLines(output, "", 15)}`)
			elseif expected == "fail" and result.ok then
				table.insert(problems, `Done when command {index} is marked fail-to-pass and passed on the unchanged base, so it witnesses nothing: {command}{logPart}`)
			end
			if cacheable then
				recordCode(ctx, cachePath :: string, worktree.commit, command, result.code)
			end
		end
	end
	local _, after = statusOf(ctx, worktree.dir)
	if table.concat(after, "\n") ~= table.concat(before, "\n") then
		table.insert(problems, `the Done when commands changed what git shows in the worktree, and a Done when command only judges: {table.concat(after, ", ")}`)
	end
	if plan.siloed then
		pcall(ctx.tools.removeDir, at)
	end
	local where = if plan.siloed then `a silo of what {role.id} may read` else "the worktree"
	local details = { workspace = if plan.siloed then "silo" else "worktree", commands = ran }
	if #problems > 0 then
		return fail(`preflight stopped the run before any session, in {where}: {problems[1]}`, details :: any)
	end
	ctx.state.baseCounts = counts
	local reusedPart = if reused > 0 then `, {reused} reused from a preflight that already ran them on {shortBase}` else ""
	return {
		ok = true,
		summary = `{#commands} Done when command(s) as the brief expects on the unchanged base, in {where}{reusedPart}`,
		details = details :: any,
	}
end

-- Checks that the branch holds a commit since its base and that the worktree
-- holds no uncommitted changes outside limen's own folder.
local function verifyCommitted(ctx: Ctx, worktree: any): Result?
	local log = git(ctx, worktree.dir, { "log", "--format=%h %s", `{worktree.commit}..HEAD` }) or ""
	local commits = lines(log)
	if #commits == 0 then
		return fail(`no commit on {worktree.branch} since its base {string.sub(worktree.commit, 1, 7)}`)
	end
	local left = {}
	for _, entry in planCheck.status(ctx, worktree.dir, { "--untracked-files=all" }) or {} do
		if string.sub(entry.path, 1, #OWN) ~= OWN then
			table.insert(left, `{entry.code} {entry.path}`)
		end
	end
	if #left > 0 then
		return fail(`{#left} change(s) left uncommitted: {table.concat(left, "; ")}`, { left = left })
	end
	return nil
end

-- Whether an agent node feeding this commit node allows closing with no
-- changed files, walking backward through any gate nodes on `next` edges.
local function allowsNoChange(ctx: Ctx): boolean
	local wf = ctx.run and ctx.run.workflow
	if typeof(wf) ~= "table" or typeof(wf.nodes) ~= "table" then
		return false
	end
	local prev: { [string]: { workflow.Node } } = {}
	for _, node in wf.nodes do
		if node.next then
			prev[node.next] = prev[node.next] or {}
			table.insert(prev[node.next], node)
		end
	end
	local seen: { [string]: boolean } = {}
	local queue = { ctx.node.id }
	while #queue > 0 do
		local id = table.remove(queue, 1) :: string
		for _, node in prev[id] or {} do
			if not seen[node.id] then
				seen[node.id] = true
				if node.kind == "agent" then
					if node.allowNoChange == true then
						return true
					end
				elseif node.kind == "gate" then
					table.insert(queue, node.id)
				end
			end
		end
	end
	return false
end

-- The session's commit plan, checked whole before anything is committed, then
-- committed in order from its files alone, and verified to leave at least one
-- commit on the branch since its base and a clean worktree.
function nodes.commit(ctx: Ctx): Result
	local worktree = ctx.state.worktree
	if typeof(worktree) ~= "table" then
		return fail("no worktree: a worktree node runs before the commit node")
	end
	local planFile = `{worktree.dir}/{PLAN}`
	local policy, policyProblem = policyOf(ctx)
	if not policy then
		return fail(policyProblem :: string)
	end
	local found, issues, nothing = planCheck.check(ctx, policy, nil, allowsNoChange(ctx))
	if #issues > 0 then
		return fail(`the commit plan is refused, nothing committed: {issues[1]}`, { issues = issues }, issues)
	end
	if nothing then
		-- Spent, so a later commit node reads only the plan of the session before it.
		if ctx.tools.isFile(planFile) then
			ctx.tools.removeFile(planFile)
		end
		local problem = verifyCommitted(ctx, worktree)
		if problem then
			return problem
		end
		return {
			ok = true,
			summary = `nothing committed: "{nothing}"`,
			details = { commits = ctx.tools.jsonArray({}), nothing = nothing },
		}
	end
	local plan = found :: { any }

	local made = {}
	for index, entry in plan do
		local message = `{ctx.tools.tempDir()}/limen/{ctx.run.id}-commit-{index}.txt`
		workspace.makeDirs(ctx.tools, string.match(message, "^(.*)/[^/]+$") :: string)
		ctx.tools.writeFile(message, entry.message)
		local args = { "add", "-A", "--" }
		table.move(entry.files, 1, #entry.files, #args + 1, args)
		local _, staged = git(ctx, worktree.dir, args)
		local committed: string? = nil
		if not staged then
			_, committed = git(ctx, worktree.dir, { "commit", "--quiet", "-F", message })
		end
		if staged or committed then
			return fail(`commit {index} could not be made: {staged or committed}`, { made = made })
		end
		local sha = git(ctx, worktree.dir, { "rev-parse", "HEAD" }) :: string
		table.insert(made, { sha = sha, subject = string.match(entry.message, "^[^\n]*") })
	end
	-- The commits the run made, each from work its node's checks judged, so
	-- a later attempt's ownership judges only what it changed itself.
	local committed: { string } = ctx.state.committed or {}
	for _, commit in made do
		table.insert(committed, commit.sha)
	end
	ctx.state.committed = committed
	-- Committed, the plan is spent: a later commit node reads only the plan of
	-- the session before it.
	ctx.tools.removeFile(planFile)
	local problem = verifyCommitted(ctx, worktree)
	if problem then
		return problem
	end
	local shown = {}
	for _, commit in made do
		table.insert(shown, `{string.sub(commit.sha, 1, 7)} {commit.subject}`)
	end
	return { ok = true, summary = `{#made} commit(s): {table.concat(shown, "; ")}`, details = { commits = made }, pins = { commits = made } }
end

-- Every worktree of the checkout's repository, the main one included, that
-- has `branch` checked out.
local function checkoutsOf(ctx: Ctx, checkout: string, branch: string): { string }
	local out = {}
	local path: string? = nil
	for line in string.gmatch(git(ctx, checkout, { "worktree", "list", "--porcelain" }) or "", "[^\r\n]+") do
		local at = string.match(line, "^worktree (.+)$")
		if at then
			path = at
		elseif line == `branch refs/heads/{branch}` and path then
			table.insert(out, path)
		end
	end
	return out
end

-- Builds a commit subject and message from the brief's title for changes
-- accepted with uncommitted edits in the worktree.
local function acceptCommitMessage(brief: any, runId: string): (string, string)
	local raw = if typeof(brief) == "table" and typeof(brief.title) == "string" and string.match(brief.title, "%S") ~= nil
		then brief.title
		elseif typeof(brief) == "table" and typeof(brief.id) == "string" and brief.id ~= "" then brief.id
		else runId
	local title = string.gsub(string.gsub(raw, "[\r\n%s]+", " "), "^%s*(.-)%s*$", "%1")
	local subject = if string.match(title, "^%l+: ") then title else `chore: {title}`
	if #subject > 100 then
		subject = string.gsub(string.sub(subject, 1, 100), "%s+$", "")
	end
	return subject, `{subject}\n\nAccepted after review with uncommitted changes.\n`
end

-- The run's work brought to the target's base branch, only when the run's
-- last answer was to accept, by the strategy the target declares:
--
--   branch         the run's branch is left as it is, with the command that
--                  merges it; nothing of the target moves
--   fast-forward   the base branch moves to the run's head, only as a
--                  fast-forward and only when no worktree that has it
--                  checked out holds an uncommitted change; otherwise the
--                  branch is left, and the record says why
--   pull-request   refused: publishing is an outward action, and the user's
--                  to allow
--
-- When review accepts uncommitted worktree changes (for example after an
-- implement whose last attempt failed its checks), those changes are
-- committed on the run branch before integrating, with a message drawn from
-- the brief's title. When accept finds no uncommitted change and no commit
-- ahead of base, the commit is skipped and flagged in the integration pin.
function nodes.integrate(ctx: Ctx): Result
	local answer = ctx.state.lastAnswer
	if typeof(answer) ~= "table" or answer.option ~= "accept" then
		return fail("the run was not accepted, so nothing is integrated")
	end
	local worktree = ctx.state.worktree
	if typeof(worktree) ~= "table" then
		return fail("no worktree: there is nothing to integrate")
	end
	local target, problem = targetOf(ctx)
	if not target then
		return fail(problem)
	end
	local strategy = target.integrate or "branch"
	if strategy == "pull-request" then
		return fail(`{target.id} integrates by pull request, which is not built: publishing is an outward action, behind a human node, and the user's to allow`)
	end
	local changed: { string } = {}
	for _, entry in planCheck.status(ctx, worktree.dir, { "--untracked-files=all" }) or {} do
		if entry.code ~= "!!" and string.sub(entry.path, 1, #OWN) ~= OWN then
			table.insert(changed, entry.path)
		end
	end
	local hasUncommitted = #changed > 0
	local acceptedCommit: { sha: string, subject: string }? = nil
	local allCommits: { { sha: string, subject: string } }? = nil
	local droppedIgnored: { string } = {}
	if hasUncommitted then
		-- Stage only what git reports as changed, by path: never a wildcard,
		-- which an ignored path under it can still refuse. A path git calls
		-- ignored on the add itself is dropped and retried rather than failing
		-- the run; `changed` above already excludes limen's own folder.
		local pending = table.clone(changed)
		local staged: string? = nil
		while #pending > 0 do
			local args = { "add", "-A", "--" }
			table.move(pending, 1, #pending, #args + 1, args)
			local _, err = git(ctx, worktree.dir, args)
			if not err then
				staged = nil
				break
			end
			local ignored = ignoredPathsIn(err)
			if #ignored == 0 then
				staged = err
				break
			end
			local ignoredSet: { [string]: boolean } = {}
			for _, path in ignored do
				ignoredSet[path] = true
			end
			local kept: { string } = {}
			for _, path in pending do
				if ignoredSet[path] then
					table.insert(droppedIgnored, path)
				else
					table.insert(kept, path)
				end
			end
			if #kept == #pending then
				-- Named paths that stayed pending but were not matched above;
				-- retrying the same list would loop forever.
				staged = err
				break
			end
			pending = kept
		end
		if staged then
			return fail(`accepted changes could not be staged: {staged}`)
		end
		-- Exit 0 means the index matches HEAD (nothing staged to commit).
		local nothingStaged = ctx.tools.run("git", { "-C", worktree.dir, "diff", "--cached", "--quiet" }).code == 0
		if not nothingStaged then
			local subject, body = acceptCommitMessage(ctx.state.brief, ctx.run.id)
			local messageFile = `{ctx.tools.tempDir()}/limen/{ctx.run.id}-accept-commit.txt`
			workspace.makeDirs(ctx.tools, string.match(messageFile, "^(.*)/[^/]+$") :: string)
			ctx.tools.writeFile(messageFile, body)
			local _, committedErr = git(ctx, worktree.dir, { "commit", "--quiet", "-F", messageFile })
			if committedErr then
				return fail(`accepted changes could not be committed: {committedErr}`)
			end
			local sha = git(ctx, worktree.dir, { "rev-parse", "HEAD" }) :: string
			local made = { sha = sha, subject = subject }
			acceptedCommit = made
			local existingPins: { [string]: any } = ctx.run.pins or {}
			local list: { { sha: string, subject: string } } = {}
			if typeof(existingPins.commits) == "table" then
				for _, entry in existingPins.commits do
					table.insert(list, entry)
				end
			end
			table.insert(list, made)
			allCommits = list
			local committedState: { string } = ctx.state.committed or {}
			table.insert(committedState, sha)
			ctx.state.committed = committedState
		end
	end
	local branch = (ctx.state.brief and ctx.state.brief.base) or ctx.inputs.base or "HEAD"
	local checkout = worktree.checkout
	local new = git(ctx, worktree.dir, { "rev-parse", "HEAD" }) :: string
	local aheadLog = if typeof(worktree.commit) == "string" and worktree.commit ~= ""
		then git(ctx, worktree.dir, { "log", "--format=%H", `{worktree.commit}..HEAD` }) or ""
		else ""
	local noChange = acceptedCommit == nil and #lines(aheadLog) == 0
	local how = `git -C {checkout} merge --ff-only {worktree.branch}`
	local droppedNote = if #droppedIgnored > 0 then `dropped {#droppedIgnored} ignored path(s) ({table.concat(droppedIgnored, ", ")}); ` else ""
	local commitNote = droppedNote
		.. (if acceptedCommit
			then `committed {string.sub(acceptedCommit.sha, 1, 7)} {acceptedCommit.subject}; `
			elseif noChange then "no changes to commit; skipped commit; "
			else "")

	local function withPins(integrated: { [string]: any }): { [string]: unknown }
		if noChange then
			integrated.noChange = true
		end
		if #droppedIgnored > 0 then
			integrated.droppedIgnored = droppedIgnored
		end
		local pins: { [string]: unknown } = { integrated = integrated }
		if allCommits then
			pins.commits = allCommits
		end
		return pins
	end

	-- The branch left for a person to merge, with why it was not moved, if it was to be.
	local function leave(reason: string?): Result
		local summary = if noChange
			then `{commitNote}{worktree.branch} has no changes since {branch}{if reason then ". " .. reason else ""}`
			else `{commitNote}{worktree.branch} left for {branch}; merge it with: {how}{if reason then ". " .. reason else ""}`
		return {
			ok = true,
			summary = summary,
			pins = withPins({ strategy = "branch", branch = worktree.branch, base = branch, head = new, how = how, reason = reason }),
		}
	end
	if strategy == "branch" then
		return leave(nil)
	end

	if not git(ctx, checkout, { "show-ref", "--verify", "--quiet", `refs/heads/{branch}` }) then
		return leave(`Not fast-forwarded: the base {branch} is not a branch of the target.`)
	end
	local old = git(ctx, checkout, { "rev-parse", `refs/heads/{branch}` }) :: string
	if not git(ctx, checkout, { "merge-base", "--is-ancestor", old, new }) then
		return leave(`Not fast-forwarded: {branch} has moved past the run's base.`)
	end
	local holders = checkoutsOf(ctx, checkout, branch)
	local dirty = {}
	for _, dir in holders do
		-- A change to a tracked file would ride along; git itself refuses to
		-- overwrite an untracked one.
		local status = git(ctx, dir, { "status", "--porcelain", "--untracked-files=no" })
		if status == nil or status ~= "" then
			table.insert(dirty, dir)
		end
	end
	if #dirty > 0 then
		return leave(`Not fast-forwarded: {branch} is checked out with uncommitted changes in {table.concat(dirty, ", ")}, and moving it would move that working tree.`)
	end
	local moved: string?
	if #holders > 0 then
		-- A clean working tree on the branch moves with it.
		moved = select(2, git(ctx, holders[1], { "merge", "--ff-only", "--quiet", new }))
	else
		moved = select(2, git(ctx, checkout, { "update-ref", `refs/heads/{branch}`, new, old }))
	end
	if moved then
		return fail(`{branch} could not be moved forward: {moved}`)
	end
	return {
		ok = true,
		summary = `{commitNote}{branch} fast-forwarded from {string.sub(old, 1, 7)} to {string.sub(new, 1, 7)}`,
		pins = withPins({ strategy = "fast-forward", branch = branch, from = old, to = new }),
	}
end

return table.freeze(nodes)
