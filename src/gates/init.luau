--!strict
-- The gate library: nodes that measure a run's work and change nothing. Each
-- reads the run's state (the brief, the worktree, the sessions) and the
-- target, judges one thing, and passes or fails with findings. None reaches a
-- harness: scripts/check-imports fails this directory if one ever does.
--
--   commands        every `Done when` command exits 0 where the preflight ran
--                   it, or, marked no-worse, counts no more than on the base,
--                   and every standing check of the target whose paths match
--                   the attempt's changes exits 0
--   ownership       every file the attempt changed is the node's role's
--   paths           no tool call of a session named a path outside the worktree

local briefs = require("@brief")
local planCheck = require("@conventions/plan")
local pathAudit = require("@self/paths")
local schema = require("@schema")
local scope = require("@scope")
local silo = require("@work/silo")
local steps = require("@workspace/steps")
local workflow = require("@workflow/types")

type Ctx = workflow.DeterministicContext
type Result = workflow.Result

-- What the commit node leaves in the worktree, and no commit or gate counts.
local OWN = ".jig/"

local gates = {}

local function fail(summary: string, details: { [string]: unknown }?, feedback: { string }?): Result
	return { ok = false, summary = summary, details = details, feedback = feedback or { summary } }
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

-- Where the commands run: the worktree, unless the gate has a role that may
-- not read every tracked file, as the preflight found it; then a silo built as
-- the preflight built its own, from the worktree's files as they stand, the
-- work's included. Returns the directory, whether it is a silo to remove
-- after, or nil and why.
local function workspaceOf(ctx: Ctx, worktree: any, target: schema.Target, targetFile: string): (string?, boolean, string?)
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
	local pins: { [string]: any } = ctx.run.pins or {}
	local given, buildProblem = silo.build(tools, plan, worktree.dir, at, (pins.setup and pins.setup.outputs) or {})
	if not given then
		pcall(ctx.tools.removeDir, at)
		return nil, false, buildProblem
	end
	return at, true, nil
end

-- Every Done when command, followed by the target's standing checks, where the
-- preflight ran: in the worktree, or for a role that may not read all of it,
-- in a silo of what it may read as the work left it. A Done when command
-- marked no-worse is judged by the count its output ends with; each target
-- check exits 0 and runs only when its paths match the attempt's changes.
function gates.commands(ctx: Ctx): Result
	local worktree = worktreeOf(ctx)
	local commands = (ctx.state.brief and ctx.state.brief.commands) or {}
	if #commands == 0 then
		return fail("the brief names no Done when command, so nothing was run")
	end
	local target, targetFile = targetOf(ctx)
	local at, siloed, problem = workspaceOf(ctx, worktree, target, targetFile)
	if not at then
		return fail(`the Done when commands could not be given a silo of what {tostring(ctx.node.role)} may read: {problem}`)
	end
	local where = if siloed then "silo" else "worktree"
	local counted: { [number]: boolean } = {}
	for _, index in (ctx.state.brief and ctx.state.brief.noWorse) or {} do
		counted[index] = true
	end
	local bases: { [string]: number } = ctx.state.baseCounts or {}
	local ran, doneFeedback, compared = {}, {}, {}
	for index, command in commands do
		local result = ctx.tools.run("sh", { "-c", command }, { cwd = at, env = worktree.env })
		local output = string.sub(string.gsub(result.stdout .. result.stderr, "%s+$", ""), -2000)
		local entry: { [string]: any } = { command = command, code = result.code, ok = result.ok, output = output }
		table.insert(ran, entry)
		if counted[index] then
			local count, base = briefs.count(result.stdout), bases[tostring(index)]
			entry.count, entry.base = count, base
			entry.ok = count ~= nil and base ~= nil and count <= base
			if base == nil then
				table.insert(doneFeedback, `Done when command {index} is marked no-worse and the run holds no count from the base, which its preflight keeps: {command}`)
			elseif count == nil then
				table.insert(doneFeedback, `Done when command {index} printed no count on its last line, where the base counted {base}: {command}\n{output}`)
			elseif count > base then
				table.insert(doneFeedback, `Done when command {index} counts {count}, more than the base's {base}: {command}\n{output}`)
			else
				table.insert(compared, `command {index} counts {count}, the base {base}`)
			end
		elseif not result.ok then
			table.insert(doneFeedback, `Done when command {index} exited {result.code}: {command}\n{output}`)
		end
	end
	local checkResults: { steps.StepResult } = {}
	local checkFeedback: { string } = {}
	local failedIds: { string } = {}
	local checksPassed, checksFailed, checksSkipped = 0, 0, 0
	if target.checks and #target.checks > 0 then
		local changed = gates.attempted(ctx, worktree)
		checkResults = steps.checks(ctx.tools, at, target.checks, { env = worktree.env, changed = changed })
		for _, item in checkResults do
			if item.status == "passed" then
				checksPassed += 1
			elseif item.status == "skipped" then
				checksSkipped += 1
			else
				checksFailed += 1
				table.insert(failedIds, item.id)
				local body = if item.output and item.output ~= "" then `\n{item.output}` else ""
				table.insert(checkFeedback, `target check {item.id} failed: {item.command}{body}`)
			end
		end
	end
	if siloed then
		pcall(ctx.tools.removeDir, at)
	end
	local details = { workspace = where, commands = ran, checks = ctx.tools.jsonArray(checkResults) }
	local feedback: { string } = {}
	table.move(doneFeedback, 1, #doneFeedback, 1, feedback)
	table.move(checkFeedback, 1, #checkFeedback, #feedback + 1, feedback)
	local said = if siloed then `, in a silo of what {ctx.node.role} may read` else ""
	local function checksSummary(): string
		local skipped = if checksSkipped > 0 then `, {checksSkipped} skipped` else ""
		if checksFailed > 0 then
			return `{checksFailed} of {#checkResults} target check(s) failed ({table.concat(failedIds, ", ")}){skipped}`
		end
		if checksSkipped > 0 then
			return `{checksPassed} of {#checkResults} target check(s) passed{skipped}`
		end
		return `{#checkResults} target check(s) passed`
	end
	if #feedback > 0 then
		local first = string.match(feedback[1], "^[^\n]*") :: string
		if #checkResults == 0 then
			return fail(`{#doneFeedback} of {#commands} Done when command(s) failed{said}: {first}`, details :: any, feedback)
		end
		local donePart = if #doneFeedback > 0
			then `{#doneFeedback} of {#commands} Done when command(s) failed`
			else `{#commands} Done when command(s) passed`
		return fail(`{donePart}, {checksSummary()}{said}: {first}`, details :: any, feedback)
	end
	local checksPart = if #checkResults > 0 then `; {checksSummary()}` else ""
	if #compared > 0 then
		return {
			ok = true,
			summary = `{#commands} Done when command(s) passed{said}, {#commands - #compared} exiting 0 and {#compared} no worse than the base: {table.concat(compared, "; ")}{checksPart}`,
			details = details :: any,
		}
	end
	return { ok = true, summary = `{#commands} Done when command(s){said}, each exited 0{checksPart}`, details = details :: any }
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
