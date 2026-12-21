--!strict
-- The room a role's session works in: a fresh directory holding exactly the
-- files the role may read, outside any repository, with nothing above it that
-- a harness would read as instructions or as project state.
--
-- A harness's own file tools can open anything in its working directory, so
-- what is not copied here cannot be read from here. A harness also looks
-- upward: it hands a session the git state of the repository its directory is
-- in, and reads instruction files from every parent. So every directory from
-- the workspace up to the root of its drive is checked, and any of those makes
-- the workspace unusable. A workspace may be a repository of its own whose
-- history holds only what it was given; then its own `.git` is no hazard, and
-- a repository above it still is.
--
-- A session that writes works in a git worktree of the target instead, on a
-- branch of its own, so it is inside a repository by design. There, every
-- directory from the worktree to the root is checked for instruction files
-- only.

local workspace = {}

-- What any harness picks up from above its working directory. A harness
-- adds its own instruction files and folders through `upward`.
local REPOSITORY = { name = ".git", what = "a repository, whose branch, status and commits a session is handed" }

export type Tools = {
	read isFile: (path: string) -> boolean,
	read isDir: (path: string) -> boolean,
	read makeDir: (path: string) -> (),
	read readFile: (path: string) -> string,
	read writeFile: (path: string, contents: string) -> (),
	read run: (program: string, args: { string }, options: { cwd: string?, env: { [string]: string }? }?) -> { ok: boolean, stdout: string, stderr: string },
	read env: ((name: string) -> string?)?,
	read os: string?,
}

export type Hazard = {
	path: string,
	what: string,
}

-- A file or folder name a harness reads from its directory and every parent.
export type Upward = {
	name: string,
	what: string,
}

local function slashes(path: string): string
	return (string.gsub(path, "\\", "/"))
end

-- `dir` and every directory above it, nearest first, ending at the root.
function workspace.ancestors(dir: string): { string }
	local path = string.gsub(slashes(dir), "/+$", "") :: string
	local found: { string } = {}
	while path ~= "" do
		table.insert(found, path)
		local parent = string.match(path, "^(.*)/[^/]*$")
		if parent == nil or parent == path then
			break
		end
		if string.match(parent, "^%a:$") then
			-- A drive's root is "C:/", not "C:".
			table.insert(found, parent .. "/")
			break
		end
		path = parent
	end
	return found
end

-- A harness's or client's configuration folder, or several clients' folders.
export type Config = string | { string }

-- Everything in `dir` or above it that a harness would pick up: a repository,
-- or any of the harness's `upward` names. The harness's own configuration
-- folder, `config`, is closed by the harness's switches rather than by where
-- the workspace is, so when it lies above `dir` it is returned apart.
local function scan(tools: Tools, dir: string, names: { Upward }, config: Config?, repository: boolean?): ({ Hazard }, string?)
	local found: { Hazard } = {}
	local top = string.lower((string.gsub(slashes(dir), "/+$", "")))
	local own: { [string]: boolean } = {}
	for _, folder in if typeof(config) == "table" then config elseif config then { config } else {} do
		own[string.lower(slashes(folder))] = true
	end
	local noted: string? = nil
	for _, at in workspace.ancestors(dir) do
		local base = if string.sub(at, -1) == "/" then string.sub(at, 1, -2) else at
		for _, hazard in names do
			local path = `{base}/{hazard.name}`
			if repository and hazard == REPOSITORY and string.lower(base) == top then
				continue
			elseif tools.isFile(path) or tools.isDir(path) then
				if own[string.lower(path)] then
					noted = path
				else
					table.insert(found, { path = path, what = hazard.what })
				end
			end
		end
	end
	return found, noted
end

-- With `repository`, `dir` is a repository of its own by design, a silo: its own
-- `.git` is no hazard, but any repository above it still is.
function workspace.hazards(tools: Tools, dir: string, upward: { Upward }, config: Config?, repository: boolean?): ({ Hazard }, string?)
	local names = { REPOSITORY }
	table.move(upward, 1, #upward, 2, names)
	local found, noted = scan(tools, dir, names, config, repository)
	-- What git itself says, which also catches GIT_DIR and a worktree's .git
	-- file; asked from above a repository of its own, which git would name.
	local from = if repository then string.match((string.gsub(slashes(dir), "/+$", "")), "^(.*)/[^/]+$") or dir else dir
	local inside = tools.run("git", { "-C", from, "rev-parse", "--show-toplevel" })
	if inside.ok then
		table.insert(found, { path = (string.gsub(inside.stdout, "%s+$", "")), what = "a repository git finds from the workspace" })
	end
	return found, noted
end

local function makeDirs(tools: Tools, path: string)
	local built = ""
	for part in string.gmatch(path, "[^/]+") do
		built = if built == "" then (if string.match(path, "^/") then "/" .. part else part) else `{built}/{part}`
		if not tools.isDir(built) then
			tools.makeDir(built)
		end
	end
end

workspace.makeDirs = makeDirs

-- Copies each of `files`, relative paths, from `from` into `to`, which must
-- not exist yet. Returns the bytes copied.
function workspace.materialize(tools: Tools, from: string, files: { string }, to: string): number
	if tools.isDir(to) or tools.isFile(to) then
		error(`{to} already exists; a workspace starts empty`)
	end
	makeDirs(tools, slashes(to))
	local bytes = 0
	for _, path in files do
		local parent = string.match(path, "^(.*)/[^/]*$")
		if parent then
			makeDirs(tools, `{slashes(to)}/{parent}`)
		end
		local contents = tools.readFile(`{from}/{path}`)
		tools.writeFile(`{to}/{path}`, contents)
		bytes += #contents
	end
	return bytes
end

-- Every file under `dir`, relative to it, sorted.
function workspace.list(tools: Tools & { read listDir: (path: string) -> { string } }, dir: string): { string }
	local found = {}
	local function walk(at: string, prefix: string)
		for _, name in tools.listDir(at) do
			local path = `{at}/{name}`
			local relative = if prefix == "" then name else `{prefix}/{name}`
			if tools.isDir(path) then
				walk(path, relative)
			else
				table.insert(found, relative)
			end
		end
	end
	walk(dir, "")
	table.sort(found)
	return found
end

-- Removes `dir` and everything in it, retrying for a few seconds: on Windows
-- a directory cannot go while a process has it as its working directory, and
-- a session's MCP server outlives the session by a moment.
function workspace.remove(
	io: { read removeDir: (path: string) -> (), read isDir: (path: string) -> boolean, read sleep: (seconds: number) -> () },
	dir: string
): (boolean, string?)
	local problem: string? = nil
	for _ = 1, 20 do
		local ok, err = pcall(io.removeDir, dir)
		if not io.isDir(dir) then
			return true, nil
		end
		problem = if ok then "it is still there" else tostring(err)
		io.sleep(0.5)
	end
	return false, problem
end

-- Everything in `dir` or above it that a harness would read as instructions:
-- its `upward` names, without the repository a worktree is in by design. The
-- harness's own configuration folder is returned apart, as `hazards` does.
function workspace.instructions(tools: Tools, dir: string, upward: { Upward }, config: Config?): ({ Hazard }, string?)
	return scan(tools, dir, upward, config)
end

-- What any of these launchers' clients reads from above its directory, each
-- name once, and each client's configuration folder, `~` filled in from the
-- environment: what a workspace is checked against when no one client is known.
function workspace.upwardOf(launchers: { [string]: any }, env: (name: string) -> string?): ({ Upward }, { string })
	local ids = {}
	for id in launchers do
		table.insert(ids, id)
	end
	table.sort(ids)
	local names, seen, configs = {}, {}, {}
	local home = env("USERPROFILE") or env("HOME")
	for _, id in ids do
		local launcher = launchers[id]
		for _, upward in launcher.upward or {} do
			if not seen[upward.name] then
				seen[upward.name] = true
				table.insert(names, upward)
			end
		end
		if launcher.config then
			local folder = launcher.config
			if string.sub(folder, 1, 1) == "~" and home then
				folder = slashes(home) .. string.sub(folder, 2)
			end
			table.insert(configs, folder)
		end
	end
	return names, configs
end

-- `path` with `.` and `..` segments resolved, `/`-separated.
local function normalize(path: string): string
	local prefix = string.match(slashes(path), "^(%a:)") or ""
	local rooted = string.match(slashes(path), "^%a?:?/") ~= nil
	local parts = {}
	for part in string.gmatch(string.sub(slashes(path), #prefix + 1), "[^/]+") do
		if part == ".." then
			table.remove(parts)
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	return prefix .. (if rooted then "/" else "") .. table.concat(parts, "/")
end

workspace.normalize = normalize

-- Where a target's worktrees go: its `worktrees`, "../{id}-runs" by default,
-- relative to its checkout, with `{id}` the target's id.
function workspace.worktreesOf(checkout: string, target: { id: string, worktrees: string? }): string
	local relative = string.gsub(target.worktrees or "../{id}-runs", "{id}", target.id)
	return normalize(`{checkout}/{relative}`)
end

export type EnvOptions = {
	bin: { string }?,
	checkout: string?,
	os: string?,
	env: ((name: string) -> string?)?,
}

local function isAbsolute(path: string): boolean
	return string.match(path, "^%a:") ~= nil or string.match(path, "^/") ~= nil
end

-- `env` with `{worktree}` in each value replaced by `dir`, and optional `bin`
-- directories placed first on `Path` (Windows, `;`) or `PATH` (elsewhere, `:`)
-- ahead of any `PATH` in `env` and the inherited `PATH`.
function workspace.envFor(env: { [string]: string }?, dir: string, options: EnvOptions?): { [string]: string }
	local out: { [string]: string } = {}
	local bin = options and options.bin
	local hasBin = bin ~= nil and #bin > 0
	local isWindows = if options and options.os then string.match(string.lower(options.os), "^windows") ~= nil else false
	local envPath: string? = nil
	local names: { string } = {}
	for name in env or {} do
		table.insert(names, name)
	end
	table.sort(names)
	for _, name in names do
		local value = (env :: { [string]: string })[name]
		local expanded = (string.gsub(value, "{worktree}", function()
			return dir
		end))
		if hasBin and (name == "PATH" or (isWindows and string.lower(name) == "path")) then
			envPath = expanded
		else
			out[name] = expanded
		end
	end
	if hasBin then
		local pathKey = if isWindows then "Path" else "PATH"
		local pathSep = if isWindows then ";" else ":"
		local checkout = (options and options.checkout) or dir
		local parts: { string } = {}
		for _, entry in bin :: { string } do
			local resolved = if isAbsolute(entry) then normalize(entry) else normalize(`{checkout}/{entry}`)
			table.insert(parts, if isWindows then (string.gsub(resolved, "/", "\\")) else resolved)
		end
		if envPath and envPath ~= "" then
			table.insert(parts, envPath)
		end
		local inherited = if options and options.env then options.env("PATH") else nil
		if inherited and inherited ~= "" then
			table.insert(parts, inherited)
		end
		out[pathKey] = table.concat(parts, pathSep)
	end
	return out
end

export type Worktree = {
	-- The worktree, absolute.
	dir: string,
	-- The target's checkout it belongs to.
	checkout: string,
	branch: string,
	-- The commit it starts from, and the name it was asked for by.
	base: string,
	commit: string,
	-- The environment for every command and session in it.
	env: { [string]: string },
}

local function git(tools: Tools, dir: string, args: { string }): (string?, string?)
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = tools.run("git", full)
	if not result.ok then
		return nil, (string.gsub(result.stderr, "%s+$", ""))
	end
	return (string.gsub(result.stdout, "%s+$", "")), nil
end

-- A new worktree of `checkout` at `base`, in `dir`, on a new branch.
function workspace.addWorktree(
	tools: Tools,
	options: { checkout: string, base: string, dir: string, branch: string, env: { [string]: string }?, bin: { string }? }
): (Worktree?, string?)
	local commit, problem = git(tools, options.checkout, { "rev-parse", "--verify", `{options.base}^\{commit}` })
	if not commit then
		return nil, `{options.checkout} has no commit {options.base}: {problem}`
	end
	if tools.isDir(options.dir) or tools.isFile(options.dir) then
		return nil, `{options.dir} already exists; a worktree starts empty`
	end
	local parent = string.match(slashes(options.dir), "^(.*)/[^/]+$")
	if parent then
		makeDirs(tools, parent)
	end
	local _, added = git(tools, options.checkout, { "worktree", "add", "-b", options.branch, options.dir, commit :: string })
	if added then
		return nil, `git worktree add failed: {added}`
	end
	return {
		dir = options.dir,
		checkout = options.checkout,
		branch = options.branch,
		base = options.base,
		commit = commit :: string,
		env = workspace.envFor(options.env, options.dir, {
			bin = options.bin,
			checkout = options.checkout,
			os = tools.os,
			env = tools.env,
		}),
	}, nil
end

-- The commits on `branch` that no other ref holds: what removing it would lose.
function workspace.unique(tools: Tools, checkout: string, branch: string): ({ string }?, string?)
	local refs, problem = git(tools, checkout, { "for-each-ref", "--format=%(refname)" })
	if not refs then
		return nil, problem
	end
	local args = { "rev-list", `refs/heads/{branch}`, "--not" }
	for ref in string.gmatch(refs, "[^\r\n]+") do
		if ref ~= `refs/heads/{branch}` then
			table.insert(args, ref)
		end
	end
	local listed, listProblem = git(tools, checkout, args)
	if not listed then
		return nil, listProblem
	end
	local commits = {}
	for sha in string.gmatch(listed, "%x+") do
		table.insert(commits, sha)
	end
	return commits, nil
end

-- Removes a worktree and its branch. Refused while the branch holds commits
-- no other ref does, unless `force`, so a run's work is never lost by accident.
function workspace.removeWorktree(tools: Tools, worktree: { checkout: string, dir: string, branch: string }, force: boolean?): (boolean, string?)
	if not force then
		local commits, problem = workspace.unique(tools, worktree.checkout, worktree.branch)
		if not commits then
			return false, problem
		end
		if #commits > 0 then
			return false, `{worktree.branch} has {#commits} commit(s) on no other ref; integrate them first, or remove it by force`
		end
	end
	local args = { "worktree", "remove", worktree.dir }
	if force then
		table.insert(args, "--force")
	end
	local _, removed = git(tools, worktree.checkout, args)
	if removed then
		return false, `git worktree remove failed: {removed}`
	end
	local _, deleted = git(tools, worktree.checkout, { "branch", "-D", worktree.branch })
	if deleted then
		return false, `git branch -D failed: {deleted}`
	end
	return true, nil
end

return table.freeze(workspace)
