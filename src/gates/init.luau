--!strict
-- The gate library: nodes that measure a run's work and change nothing. Each
-- reads the run's state (the brief, the worktree, the sessions) and the
-- target, judges one thing, and passes or fails with findings. None reaches a
-- harness: scripts/check-imports fails this directory if one ever does.
--
--   commands        every `Done when` command exits 0 where the preflight ran
--                   it, or, marked no-worse, counts no more than on the base
--   commits-exist   the run's branch holds a commit since its base
--   tree-clean      nothing in the worktree is left uncommitted
--   ownership       every file the attempt changed is the node's role's
--   commit-rules    every commit since the base keeps the target's commit rules
--   paths           no tool call of a session named a path outside the worktree
--   clearance       a handoff carries nothing its receiver may not hold
--   comments        no comment the work adds names a plan or runs too long
--   plan            the session's commit plan would be committed as it stands

local briefs = require("@brief")
local clearanceCheck = require("@self/clearance")
local commentsGate = require("@self/comments")
local planCheck = require("@self/plan")
local commitRules = require("@self/commits")
local pathAudit = require("@self/paths")
local resolve = require("@workflow/resolve")
local schema = require("@schema")
local scope = require("@scope")
local silo = require("@work/silo")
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

-- The run's target: the brief's, else the run's input.
local function targetOf(ctx: Ctx): schema.Target
	-- A node that receives handoffs has no brief in its state; the run pinned its target.
	local id = (ctx.state.brief and ctx.state.brief.target) or (ctx.run.pins and ctx.run.pins.target) or ctx.inputs.target
	local target, issues = schema.load.target(`{ctx.run.root}/targets/{id}.json`)
	if not target then
		error(`target {id}: {table.concat(issues, "; ")}`, 0)
	end
	return target
end

local function packOf(ctx: Ctx, target: schema.Target): (schema.LoadedPack, string)
	local id = string.match(target.pack, "^([^@]+)@") :: string
	local dir = `{ctx.run.root}/packs/{id}`
	local loaded, issues = scope.packFor(target, dir)
	if not loaded then
		error(`pack for {target.id}: {table.concat(issues, "; ")}`, 0)
	end
	return loaded, dir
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

-- Where the Done when commands run: the worktree, unless the gate has a role
-- that may not read every tracked file, as the preflight found it; then a
-- silo built as the preflight built its own, from the worktree's files as
-- they stand, the work's included. Returns the directory, whether it is a
-- silo to remove after, or nil and why.
local function workspaceOf(ctx: Ctx, worktree: any): (string?, boolean, string?)
	if not ctx.node.role then
		return worktree.dir, false, nil
	end
	local target = targetOf(ctx)
	local loaded = packOf(ctx, target)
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

-- Every Done when command, where the preflight ran it: in the worktree, or
-- for a role that may not read all of it, in a silo of what it may read as
-- the work left it. One the brief marks no-worse is judged by the count its
-- output ends with, which may not be higher than the count the preflight
-- kept from the base, whatever the command exits.
function gates.commands(ctx: Ctx): Result
	local worktree = worktreeOf(ctx)
	local commands = (ctx.state.brief and ctx.state.brief.commands) or {}
	if #commands == 0 then
		return fail("the brief names no Done when command, so nothing was run")
	end
	local at, siloed, problem = workspaceOf(ctx, worktree)
	if not at then
		return fail(`the Done when commands could not be given a silo of what {tostring(ctx.node.role)} may read: {problem}`)
	end
	local where = if siloed then "silo" else "worktree"
	local counted: { [number]: boolean } = {}
	for _, index in (ctx.state.brief and ctx.state.brief.noWorse) or {} do
		counted[index] = true
	end
	local bases: { [string]: number } = ctx.state.baseCounts or {}
	local ran, feedback, compared = {}, {}, {}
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
				table.insert(feedback, `Done when command {index} is marked no-worse and the run holds no count from the base, which its preflight keeps: {command}`)
			elseif count == nil then
				table.insert(feedback, `Done when command {index} printed no count on its last line, where the base counted {base}: {command}\n{output}`)
			elseif count > base then
				table.insert(feedback, `Done when command {index} counts {count}, more than the base's {base}: {command}\n{output}`)
			else
				table.insert(compared, `command {index} counts {count}, the base {base}`)
			end
		elseif not result.ok then
			table.insert(feedback, `Done when command {index} exited {result.code}: {command}\n{output}`)
		end
	end
	if siloed then
		pcall(ctx.tools.removeDir, at)
	end
	local details = { workspace = where, commands = ran }
	local said = if siloed then `, in a silo of what {ctx.node.role} may read` else ""
	if #feedback > 0 then
		local first = string.match(feedback[1], "^[^\n]*") :: string
		return fail(`{#feedback} of {#commands} Done when command(s) failed{said}: {first}`, details :: any, feedback)
	end
	if #compared > 0 then
		return {
			ok = true,
			summary = `{#commands} Done when command(s) passed{said}, {#commands - #compared} exiting 0 and {#compared} no worse than the base: {table.concat(compared, "; ")}`,
			details = details :: any,
		}
	end
	return { ok = true, summary = `{#commands} Done when command(s){said}, each exited 0`, details = details :: any }
end

function gates.commitsExist(ctx: Ctx): Result
	local worktree = worktreeOf(ctx)
	local log = git(ctx, worktree.dir, { "log", "--format=%h %s", `{worktree.commit}..HEAD` }) or ""
	local commits = lines(log)
	if #commits == 0 then
		return fail(`no commit on {worktree.branch} since its base {string.sub(worktree.commit, 1, 7)}`)
	end
	return { ok = true, summary = `{#commits} commit(s) since the base: {table.concat(commits, "; ")}`, details = { commits = commits } }
end

function gates.treeClean(ctx: Ctx): Result
	local worktree = worktreeOf(ctx)
	local left = {}
	for _, entry in planCheck.status(ctx, worktree.dir, { "--untracked-files=all" }) or {} do
		if string.sub(entry.path, 1, #OWN) ~= OWN then
			table.insert(left, `{entry.code} {entry.path}`)
		end
	end
	if #left > 0 then
		return fail(`{#left} change(s) left uncommitted: {table.concat(left, "; ")}`, { left = left })
	end
	return { ok = true, summary = "nothing left uncommitted" }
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
	local target = targetOf(ctx)
	local loaded = packOf(ctx, target)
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

-- A composed pack's commit policy, refused when any of its rules is not one
-- the evaluator can judge.
function gates.policyIn(loaded: schema.LoadedPack): (commitRules.Policy?, string?)
	local policy = loaded.policies.commits
	if not policy then
		return nil, `pack {loaded.pack.id} has no commit policy in any of its layers`
	end
	local issues = commitRules.validate(policy)
	if #issues > 0 then
		return nil, table.concat(issues, "; ")
	end
	return policy, nil
end

-- The target's commit policy, composed from every layer of its pack.
function gates.policyOf(ctx: Ctx): commitRules.Policy
	local target = targetOf(ctx)
	local policy, problem = gates.policyIn((packOf(ctx, target)))
	if not policy then
		error(problem, 0)
	end
	return policy
end

function gates.commitRules(ctx: Ctx): Result
	local worktree = worktreeOf(ctx)
	local policy = gates.policyOf(ctx)
	local checked, broken = commitRules.log(policy, git(ctx, worktree.dir, commitRules.logArgs(`{worktree.commit}..HEAD`)) or "")
	local feedback = {}
	for _, commit in broken do
		table.insert(feedback, `{string.sub(commit.sha, 1, 7)} "{commit.subject}": {table.concat(commit.problems, "; ")}`)
	end
	if #broken > 0 then
		return fail(`{#broken} of {checked} commit(s) break the commit policy: {feedback[1]}`, { broken = broken :: any }, feedback)
	end
	local from = {}
	for _, layer in policy.layers do
		table.insert(from, layer.pack)
	end
	return { ok = true, summary = `{checked} commit(s), each keeping the commit policy of {table.concat(from, " and ")}` }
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

-- Everything `sender` saw that `receiver` may not read, by where it came
-- from: from the inputs the sender's node recorded in the run, a brief or a
-- transcript the receiver does not declare as its own input, each file's
-- part of a diff, and each file, outside the receiver's reads. A sender
-- that recorded no inputs could have seen anything, so then every file of
-- the target outside the receiver's reads is a source.
function gates.sources(ctx: Ctx, sender: string, receiver: any, reads: { [string]: boolean }, files: { string }): { clearanceCheck.Source }
	local worktree = worktreeOf(ctx)
	local sources: { clearanceCheck.Source } = {}
	local seen = ctx.state.seen and ctx.state.seen[sender]
	if typeof(seen) ~= "table" then
		for _, path in files do
			if not reads[path] then
				table.insert(sources, { where = path, text = ctx.tools.readFile(`{worktree.dir}/{path}`) })
			end
		end
		return sources
	end
	local own: { [string]: boolean } = {}
	for _, input in receiver.inputs or {} do
		own[input] = true
	end
	for _, path in seen.files do
		local text = ctx.tools.readFile(`{seen.dir}/{path}`)
		if path == "brief.md" then
			if not own.brief then
				table.insert(sources, { where = "the brief", text = text })
			end
		elseif path == "diff.patch" then
			for _, part in clearanceCheck.diffFiles(text) do
				if not reads[part.path] then
					table.insert(sources, { where = `the diff of {part.path}`, text = part.text })
				end
			end
		elseif string.sub(path, 1, 12) == "transcripts/" then
			if not own.transcripts then
				table.insert(sources, { where = `the transcript {string.sub(path, 13)}`, text = text })
			end
		elseif string.sub(path, 1, 6) == "files/" and not reads[string.sub(path, 7)] then
			table.insert(sources, { where = string.sub(path, 7), text = text })
		end
	end
	return sources
end

function gates.clearance(ctx: Ctx): Result
	local sender, handoff = next(ctx.handoffs)
	if sender == nil then
		return fail("no handoff to clear: clearance checks the agent that hands one on")
	end
	local from: any = nil
	for _, node in ctx.run.workflow.nodes do
		if node.id == sender then
			from = node
		end
	end
	local receiver: any = nil
	for _, node in ctx.run.workflow.nodes do
		if from and from.handoff and node.id == from.handoff.to then
			receiver = resolve.node(node, ctx.state, ctx.inputs)
		end
	end
	if not receiver or not receiver.role then
		return fail(`{sender} hands its value to no node with a role`)
	end
	local worktree = worktreeOf(ctx)
	local target = targetOf(ctx)
	local loaded = packOf(ctx, target)
	local role = roleOf(loaded, receiver.role)
	local files = lines(git(ctx, worktree.dir, { "ls-files" }) or "")
	local readable, issues = scope.reads(role, target.id, files, loaded.roles)
	if not readable then
		return fail(`{role.id}'s reads in {target.id}: {table.concat(issues, "; ")}`)
	end
	local reads: { [string]: boolean } = {}
	for _, path in readable do
		reads[path] = true
	end
	local found = clearanceCheck.check(
		handoff,
		{ paths = role.forbids.paths[target.id] or {}, vocabulary = role.forbids.vocabulary },
		gates.sources(ctx, sender, receiver, reads, files)
	)
	if #found > 0 then
		local named = {}
		for _, finding in found do
			table.insert(named, if finding.kind == "path"
				then `the path {finding.what}, forbidden by {finding.where}`
				elseif finding.kind == "term" then `the term "{finding.what}"`
				else `"{finding.what}", copied from {finding.where}`)
		end
		return fail(`the handoff to {receiver.id} carries what {role.id} may not hold: {table.concat(named, "; ")}`, { found = found :: any })
	end
	return { ok = true, summary = `the handoff to {receiver.id} carries nothing {role.id} may not hold` }
end

local NAMES: { [string]: (ctx: Ctx) -> Result } = {
	commands = gates.commands,
	["commits-exist"] = gates.commitsExist,
	["tree-clean"] = gates.treeClean,
	ownership = gates.ownership,
	["commit-rules"] = gates.commitRules,
	paths = gates.paths,
	clearance = gates.clearance,
	comments = commentsGate.gate,
	plan = function(ctx: Ctx): Result
		return planCheck.gate(ctx, gates.policyOf(ctx))
	end,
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
