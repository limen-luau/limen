--!strict
-- Where a role's agent node works, and what is in it. A role that may read
-- every tracked file of the run's worktree works in the worktree. Any other
-- works in a fresh directory holding exactly what it may read, which is its
-- context, and beside that what its commands need to run, which is not:
--
--   environment files   the target's `environment` files the role may not
--                       read, such as a toolchain file; read only, so a
--                       change to one is refused, and never in the role's
--                       packet, notes or scope
--   setup outputs       what the target's setup made in the worktree, such
--                       as installed packages, copied where the role reads
--                       a file beside them; neither copied back nor judged,
--                       as git ignores them in the worktree too
--
-- A silo is a git repository of its own, so the role's commands that call git
-- work there: a fresh repository whose one commit holds exactly the files the
-- role may read, as they stand in the worktree. It shares no object, ref or
-- history with the worktree's repository, so no git command in it can name or
-- show a file the role may not read. Environment files and setup outputs are
-- left out of that commit and excluded from its status. It is not the
-- worktree's repository: a commit, reset or branch made in it reaches the
-- worktree only as the files it leaves, which a session's close reads back.
--
-- Setup is copied rather than run again in each workspace: a copy gives every
-- workspace the same bytes the worktree's own checks use, for the cost of one
-- setup, and a setup may need the worktree's history, which a silo lacks.
--
-- The preflight builds the same workspace a session would get, so what it
-- proves about the Done when commands holds where the session runs them; the
-- commands gate builds one again from the work, so a count it compares with
-- the preflight's is taken in the same kind of tree.

local schema = require("@schema")
local scope = require("@scope")
local workspace = require("@workspace")

export type Tools = workspace.Tools & {
	read listDir: (path: string) -> { string },
	read removeFile: (path: string) -> (),
}

-- The folder a silo's repository lives in, which no listing of the silo's
-- files includes and no read back copies.
local REPOSITORY = ".git"

-- The branch a silo's repository is on, and the message of its one commit.
local BRANCH = "work"
local MESSAGE = "The files this workspace was given"

-- Who makes a silo's one commit, given to that command alone.
local IDENTITY = { "-c", "user.name=jig", "-c", "user.email=jig@localhost" }

-- The line ending settings of the worktree a silo's commit is made with, so
-- what the worktree shows as unchanged the silo does too.
local LINE_ENDINGS = { "core.autocrlf", "core.eol" }

export type Plan = {
	-- Every file git tracks in the worktree, or the files the plan was made over.
	tracked: { string },
	-- What the role may read: its context, and all a silo holds of the target.
	readable: { string },
	-- The environment files the role may not read, which a silo gets read only.
	environment: { string },
	-- Whether the role works in a silo of its own rather than the worktree.
	siloed: boolean,
}

-- jig's own folder in a workspace, which git never shows.
local OWN = ".jig/"

local silo = {}

silo.REPOSITORY = REPOSITORY

local function lines(text: string): { string }
	local out = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		table.insert(out, line)
	end
	return out
end

local function matches(globs: { string }, path: string): boolean
	for _, glob in globs do
		if scope.glob.match(glob, path) then
			return true
		end
	end
	return false
end

-- Every file git tracks in `dir`, sorted as git lists them.
function silo.tracked(tools: Tools, dir: string): { string }
	local listed = tools.run("git", { "-C", dir, "ls-files" })
	return if listed.ok then lines(listed.stdout) else {}
end

-- Every file of the worktree at `dir` as it stands, sorted: what git tracks
-- and has not been removed, and each new file git does not ignore, but none
-- of jig's own folder. What a commit of the work so far would hold.
function silo.current(tools: Tools, dir: string): { string }
	local listed = tools.run("git", { "-C", dir, "ls-files", "--cached", "--others", "--exclude-standard" })
	local out, seen = {}, {}
	for _, path in if listed.ok then lines(listed.stdout) else {} do
		if not seen[path] and string.sub(path, 1, #OWN) ~= OWN and tools.isFile(`{dir}/{path}`) then
			seen[path] = true
			table.insert(out, path)
		end
	end
	table.sort(out)
	return out
end

-- What `role` is given in the worktree at `dir`, or nil and why: of `files`,
-- the worktree's files to give from, every file git tracks when absent.
function silo.plan(tools: Tools, target: schema.Target, role: schema.Role, roles: { schema.Role }, dir: string, files: { string }?): (Plan?, string?)
	local tracked = files or silo.tracked(tools, dir)
	local readable, issues = scope.reads(role, target.id, tracked, roles)
	if not readable then
		return nil, `{role.id}'s reads in {target.id}: {table.concat(issues, "; ")}`
	end
	local reads: { [string]: boolean } = {}
	for _, path in readable do
		reads[path] = true
	end
	local environment = {}
	for _, path in tracked do
		if not reads[path] and matches(target.environment or {}, path) then
			table.insert(environment, path)
		end
	end
	return { tracked = tracked, readable = readable, environment = environment, siloed = #readable < #tracked }, nil
end

-- The environment files of the target among `paths`: what a silo was given
-- beyond the role's reads, found again from the target and the worktree.
function silo.environmentOf(tools: Tools, target: schema.Target, dir: string, readable: { string }): { string }
	local reads: { [string]: boolean } = {}
	for _, path in readable do
		reads[path] = true
	end
	local out = {}
	for _, path in silo.tracked(tools, dir) do
		if not reads[path] and matches(target.environment or {}, path) then
			table.insert(out, path)
		end
	end
	return out
end

-- The setup outputs a silo holding `readable` is given: each that lies in a
-- folder the role reads a file of, or at the worktree's root. An output is a
-- path relative to the worktree, a folder when it ends in "/".
function silo.provided(outputs: { string }, readable: { string }): { string }
	local out = {}
	for _, output in outputs do
		local parent = string.match((string.gsub(output, "/$", "")), "^(.*)/[^/]+$")
		local given = parent == nil
		if not given then
			local prefix = `{parent}/`
			for _, path in readable do
				if string.sub(path, 1, #prefix) == prefix then
					given = true
					break
				end
			end
		end
		if given then
			table.insert(out, output)
		end
	end
	return out
end

-- Whether `path` is one of `outputs` or lies inside one.
function silo.inside(outputs: { string }, path: string): boolean
	for _, output in outputs do
		if path == output or (string.sub(output, -1) == "/" and string.sub(path, 1, #output) == output) then
			return true
		end
	end
	return false
end

local function copyTree(tools: Tools, from: string, to: string): number
	workspace.makeDirs(tools, to)
	local bytes = 0
	for _, name in tools.listDir(from) do
		if tools.isDir(`{from}/{name}`) then
			bytes += copyTree(tools, `{from}/{name}`, `{to}/{name}`)
		else
			local contents = tools.readFile(`{from}/{name}`)
			tools.writeFile(`{to}/{name}`, contents)
			bytes += #contents
		end
	end
	return bytes
end

-- `path` as a line of a git exclude file that matches it alone, from the
-- repository's root: a folder when it ends in "/".
local function excluding(path: string): string
	return "/" .. (string.gsub(path, "([%*%?%[%]\\])", "\\%1"))
end

local function git(tools: Tools, dir: string, args: { string }): (string?, string?)
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = tools.run("git", full)
	if not result.ok then
		return nil, `git {table.concat(args, " ")}: {(string.gsub(result.stderr .. result.stdout, "%s+$", ""))}`
	end
	return (string.gsub(result.stdout, "%s+$", "")), nil
end

-- The silo at `to` made a repository of its own, whose one commit holds the
-- role's reads and nothing else; the environment files, the setup outputs
-- `given` and jig's own folder are excluded, so its status starts
-- clean. Line endings follow the worktree at `from`. Nil, or why not.
local function repository(tools: Tools, plan: Plan, from: string, to: string, given: { string }): string?
	local _, initProblem = git(tools, to, { "init", "--quiet", `--initial-branch={BRANCH}` })
	if initProblem then
		return initProblem
	end
	for _, key in LINE_ENDINGS do
		local value = git(tools, from, { "config", "--get", key })
		if value and value ~= "" then
			local _, problem = git(tools, to, { "config", key, value })
			if problem then
				return problem
			end
		end
	end
	local excluded = { excluding(OWN) }
	for _, path in plan.environment do
		table.insert(excluded, excluding(path))
	end
	for _, path in given do
		table.insert(excluded, excluding(path))
	end
	workspace.makeDirs(tools, `{to}/{REPOSITORY}/info`)
	tools.writeFile(`{to}/{REPOSITORY}/info/exclude`, table.concat(excluded, "\n") .. "\n")
	if #plan.readable > 0 then
		-- Exactly the role's reads, by name, even one the silo's own ignore
		-- rules would match, as the worktree tracks it.
		local list = `{to}/{REPOSITORY}/jig-paths`
		tools.writeFile(list, table.concat(plan.readable, "\0") .. "\0")
		local _, problem = git(tools, to, { "--literal-pathspecs", "add", "--force", `--pathspec-from-file={list}`, "--pathspec-file-nul" })
		tools.removeFile(list)
		if problem then
			return problem
		end
	end
	local tree, treeProblem = git(tools, to, { "write-tree" })
	if not tree then
		return treeProblem
	end
	local args = table.clone(IDENTITY)
	table.move({ "commit-tree", "--no-gpg-sign", "-m", MESSAGE, tree }, 1, 5, #args + 1, args)
	local commit, commitProblem = git(tools, to, args)
	if not commit then
		return commitProblem
	end
	local _, refProblem = git(tools, to, { "update-ref", `refs/heads/{BRANCH}`, commit })
	return refProblem
end

-- A silo for `plan` at `to`, which must not exist: the role's reads and the
-- environment files from the worktree at `from`, the setup `outputs` the
-- silo is given, and a repository of the reads alone. Returns the outputs it
-- copied, or nil and why the repository could not be made.
function silo.build(tools: Tools, plan: Plan, from: string, to: string, outputs: { string }): ({ string }?, string?)
	local files = table.clone(plan.readable)
	table.move(plan.environment, 1, #plan.environment, #files + 1, files)
	workspace.materialize(tools, from, files, to)
	local given = silo.provided(outputs, plan.readable)
	for _, output in given do
		local path = string.gsub(output, "/$", "") :: string
		if tools.isDir(`{from}/{path}`) then
			copyTree(tools, `{from}/{path}`, `{to}/{path}`)
		elseif tools.isFile(`{from}/{path}`) then
			local parent = string.match(path, "^(.*)/[^/]+$")
			if parent then
				workspace.makeDirs(tools, `{to}/{parent}`)
			end
			tools.writeFile(`{to}/{path}`, tools.readFile(`{from}/{path}`))
		end
	end
	local problem = repository(tools, plan, from, to, given)
	if problem then
		return nil, `the workspace's repository could not be made: {problem}`
	end
	return given, nil
end

return table.freeze(silo)
