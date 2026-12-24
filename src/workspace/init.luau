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

local gitStatus = require("@workflow/status")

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
	read removeDir: ((path: string) -> ())?,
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

-- The user's home folder, found from `USERPROFILE`, then `HOME`.
local function homeOf(env: ((name: string) -> string?)?): string?
	if not env then
		return nil
	end
	local home = env("USERPROFILE")
	if not home or home == "" then
		home = env("HOME")
	end
	if not home or home == "" then
		return nil
	end
	return normalize(home)
end

-- On Windows, `%TEMP%` lives under the OS user profile (`HOMEDRIVE` + `HOMEPATH`),
-- so client configuration folders there still lie above temporary workspaces
-- when `USERPROFILE` and `HOME` are redirected.
local function profileHomeOf(env: ((name: string) -> string?)?): string?
	if not env then
		return nil
	end
	local drive = env("HOMEDRIVE")
	local path = env("HOMEPATH")
	if not drive or drive == "" or not path or path == "" then
		return nil
	end
	return normalize(`{drive}{path}`)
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
		own[string.lower(normalize(folder))] = true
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
	local names, seen, configs, seenConfig = {}, {}, {}, {}
	local home = homeOf(env)
	local profileHome = profileHomeOf(env)
	local function addConfig(folder: string)
		local key = string.lower(folder)
		if not seenConfig[key] then
			seenConfig[key] = true
			table.insert(configs, folder)
		end
	end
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
			if string.sub(folder, 1, 1) == "~" then
				local suffix = string.sub(folder, 2)
				if home then
					addConfig(normalize(`{home}{suffix}`))
				end
				if profileHome then
					addConfig(normalize(`{profileHome}{suffix}`))
				end
				if not home and not profileHome then
					addConfig(folder)
				end
			else
				addConfig(folder)
			end
		end
	end
	return names, configs
end

workspace.normalize = normalize

-- Lowercased, normalized path key with trailing slashes stripped.
function workspace.pathKey(path: string): string
	return string.lower((string.gsub(normalize(path), "/+$", "")))
end

-- Strips `refs/heads/` or `refs/remotes/` from a full git ref name.
function workspace.shortRef(ref: string): string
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

-- Runs `git -c core.longpaths=true -C <dir> ...` through `tools`.
function workspace.git(
	tools: Tools,
	dir: string,
	args: { string }
): { ok: boolean, stdout: string, stderr: string }
	local full = { "-c", "core.longpaths=true", "-C", dir }
	table.move(args, 1, #args, 5, full)
	return tools.run("git", full)
end

-- Where a target's worktrees go: its `worktrees` relative to its checkout
-- (with `{id}` the target's id) when set, else `~/.limen/worktrees/<id>` under
-- the home folder (`USERPROFILE`, then `HOME`).
function workspace.worktreesOf(
	checkout: string,
	target: { id: string, worktrees: string? },
	env: ((name: string) -> string?)?
): (string?, string?)
	if target.worktrees then
		local relative = string.gsub(target.worktrees, "{id}", target.id)
		return normalize(`{checkout}/{relative}`), nil
	end
	local home = homeOf(env)
	if not home then
		return nil, `no home directory (neither USERPROFILE nor HOME is set); set one, or set worktrees on target {target.id}`
	end
	return normalize(`{home}/.limen/worktrees/{target.id}`), nil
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

local function gitOut(tools: Tools, dir: string, args: { string }): (string?, string?)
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
	local commit, problem = gitOut(tools, options.checkout, { "rev-parse", "--verify", `{options.base}^\{commit}` })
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
	local _, added = gitOut(tools, options.checkout, { "worktree", "add", "-b", options.branch, options.dir, commit :: string })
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
	local refs, problem = gitOut(tools, checkout, { "for-each-ref", "--format=%(refname)" })
	if not refs then
		return nil, problem
	end
	local args = { "rev-list", `refs/heads/{branch}`, "--not" }
	for ref in string.gmatch(refs, "[^\r\n]+") do
		if ref ~= `refs/heads/{branch}` then
			table.insert(args, ref)
		end
	end
	local listed, listProblem = gitOut(tools, checkout, args)
	if not listed then
		return nil, listProblem
	end
	local commits = {}
	for sha in string.gmatch(listed, "%x+") do
		table.insert(commits, sha)
	end
	return commits, nil
end

-- Deletes a worktree's folder, then has git forget it. Git for Windows walks
-- into a junction inside a worktree and deletes what it points to, and a path
-- pin installs junctions to a whole checkout, so git never deletes the folder.
local function deleteWorktree(tools: Tools, checkout: string, dir: string): string?
	local removeDir = tools.removeDir
	if not removeDir then
		return `no removeDir to delete {dir} with`
	end
	if tools.isDir(dir) then
		local ok, err = pcall(removeDir, dir)
		if tools.isDir(dir) then
			return `could not delete {dir}: {if ok then "it is still there" else tostring(err)}`
		end
	end
	local _, pruned = gitOut(tools, checkout, { "worktree", "prune" })
	return pruned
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
	if not force and tools.isDir(worktree.dir) then
		local changed, statusProblem = gitOut(tools, worktree.dir, { "status", "--porcelain" })
		if not changed then
			return false, statusProblem
		end
		if string.match(changed, "%S") then
			return false, `{worktree.dir} has uncommitted changes; commit them first, or remove it by force`
		end
	end
	local removed = deleteWorktree(tools, worktree.checkout, worktree.dir)
	if removed then
		return false, removed
	end
	local _, deleted = gitOut(tools, worktree.checkout, { "branch", "-D", worktree.branch })
	if deleted then
		return false, `git branch -D failed: {deleted}`
	end
	return true, nil
end

local OWN = ".limen/"

local function isOwn(path: string): boolean
	return path == ".limen" or string.sub(path, 1, #OWN) == OWN
end

local function gitLong(tools: Tools, dir: string, args: { string }): (string?, string?)
	local result = workspace.git(tools, dir, args)
	if not result.ok then
		return nil, (string.gsub(result.stderr .. result.stdout, "%s+$", ""))
	end
	return (string.gsub(result.stdout, "%s+$", "")), nil
end

export type WorktreeEntry = {
	dir: string,
	branch: string?,
}

-- Every worktree registered in `checkout`, the main checkout included.
function workspace.worktrees(tools: Tools, checkout: string): { WorktreeEntry }
	local out: { WorktreeEntry } = {}
	local listed = gitLong(tools, checkout, { "worktree", "list", "--porcelain" })
	if not listed then
		return out
	end
	local current: WorktreeEntry? = nil
	for line in string.gmatch(listed .. "\n", "([^\r\n]*)\r?\n") do
		local at = string.match(line, "^worktree (.+)$")
		if at then
			current = { dir = normalize(at) }
			table.insert(out, current :: WorktreeEntry)
		elseif current then
			local branch = string.match(line, "^branch refs/heads/(.+)$")
			if branch then
				current.branch = branch
			end
		end
	end
	return out
end

local function isWorktreeRegistered(tools: Tools, checkout: string, dir: string): boolean
	local target = string.lower(normalize(dir))
	for _, entry in workspace.worktrees(tools, checkout) do
		if string.lower(entry.dir) == target then
			return true
		end
	end
	return false
end

-- Resolves `base` (such as "main" or "refs/heads/main") to a commit-bearing
-- ref in `checkout`, falling back to the checkout's default branch.
function workspace.baseRef(tools: Tools, checkout: string, base: string?): string?
	local function resolves(ref: string): boolean
		return gitOut(tools, checkout, { "rev-parse", "--verify", "--quiet", `{ref}^\{commit}` }) ~= nil
	end
	if base and base ~= "" and base ~= "HEAD" then
		if string.sub(base, 1, 5) == "refs/" then
			if resolves(base) then
				return base
			end
		else
			local headRef = `refs/heads/{base}`
			if resolves(headRef) then
				return headRef
			end
			if resolves(base) then
				return base
			end
		end
	end
	local sym = gitOut(tools, checkout, { "symbolic-ref", "--quiet", "HEAD" })
	if sym and sym ~= "" and resolves(sym) then
		return sym
	end
	for _, fallback in { "refs/heads/main", "refs/heads/master", "HEAD" } do
		if resolves(fallback) then
			return fallback
		end
	end
	return nil
end

export type SavedUncommitted = {
	dir: string,
	patch: string?,
	untrackedDir: string?,
	untracked: { string }?,
}

-- Saves uncommitted tracked edits (as a patch) and untracked non-ignored files
-- (excluding `.limen/`) from `worktreeDir` into `<runDir>/uncommitted/`. Returns
-- nil when there is nothing to save, or nil and an error if saving fails.
function workspace.saveUncommitted(tools: Tools, worktreeDir: string, runDir: string): (SavedUncommitted?, string?)
	local entries = gitStatus.read(function(program: string, argv: { string })
		local full = { "-c", "core.longpaths=true" }
		table.move(argv, 1, #argv, 3, full)
		return tools.run(program, full)
	end, worktreeDir, { "--untracked-files=all" })
	if not entries then
		return nil, `git status failed in {worktreeDir}`
	end
	local hasTracked = false
	local untracked: { string } = {}
	for _, entry in entries do
		if not isOwn(entry.path) then
			if entry.code == "??" then
				table.insert(untracked, entry.path)
			elseif entry.code ~= "!!" then
				hasTracked = true
			end
		end
	end
	table.sort(untracked)
	if not hasTracked and #untracked == 0 then
		return nil, nil
	end
	local saveBase = `{normalize(runDir)}/uncommitted`
	local patchRel: string? = nil
	if hasTracked then
		local diff = tools.run("git", {
			"-c",
			"core.longpaths=true",
			"-C",
			worktreeDir,
			"diff",
			"--binary",
			"HEAD",
			"--",
			".",
			":(exclude).limen",
		})
		if not diff.ok then
			return nil, `git diff failed in {worktreeDir}: {(string.gsub(diff.stderr .. diff.stdout, "%s+$", ""))}`
		end
		if diff.stdout ~= "" then
			makeDirs(tools, saveBase)
			local ok, err = pcall(tools.writeFile, `{saveBase}/tracked.patch`, diff.stdout)
			if not ok then
				return nil, `could not write tracked.patch: {tostring(err)}`
			end
			patchRel = "uncommitted/tracked.patch"
		end
	end
	local untrackedDirRel: string? = nil
	if #untracked > 0 then
		local destRoot = `{saveBase}/untracked`
		for _, relPath in untracked do
			local src = `{normalize(worktreeDir)}/{relPath}`
			local dest = `{destRoot}/{relPath}`
			local parent = string.match(dest, "^(.*)/[^/]+$")
			if parent then
				local dirOk, dirErr = pcall(makeDirs, tools, parent)
				if not dirOk then
					return nil, `could not create directory for {relPath}: {tostring(dirErr)}`
				end
			end
			local readOk, contents = pcall(tools.readFile, src)
			if not readOk then
				return nil, `could not read untracked file {relPath}: {tostring(contents)}`
			end
			local writeOk, writeErr = pcall(tools.writeFile, dest, contents)
			if not writeOk then
				return nil, `could not copy untracked file {relPath}: {tostring(writeErr)}`
			end
		end
		untrackedDirRel = "uncommitted/untracked"
	end
	if not patchRel and not untrackedDirRel then
		return nil, nil
	end
	return {
		dir = "uncommitted",
		patch = patchRel,
		untrackedDir = untrackedDirRel,
		untracked = if #untracked > 0 then untracked else nil,
	}, nil
end

export type RetireResult = {
	removedWorktree: boolean,
	leftoverDir: string?,
	deletedBranch: boolean,
	branch: string,
	base: string?,
	saved: SavedUncommitted?,
	warning: string?,
}

-- Retires a run's worktree while keeping its branch: saves uncommitted changes
-- into `<runDir>/uncommitted/` before removing with force, deletes any
-- leftover directory git unregistered without removing (warning only if it
-- still exists afterwards), and deletes the branch only when its head is
-- already in the target's base branch.
function workspace.retireWorktree(
	tools: Tools & { read removeDir: (path: string) -> () },
	options: { checkout: string, dir: string, branch: string, base: string?, runDir: string }
): (RetireResult?, string?)
	local checkout = normalize(options.checkout)
	local dir = normalize(options.dir)
	local branch = options.branch
	local exists = tools.isDir(dir)
	local registered = isWorktreeRegistered(tools, checkout, dir)
	local saved: SavedUncommitted? = nil
	local removedWorktree = false
	local leftoverDir: string? = nil
	local warnings: { string } = {}

	if exists then
		local gotSaved, saveErr = workspace.saveUncommitted(tools, dir, options.runDir)
		if saveErr then
			return nil, `could not save uncommitted changes before removing worktree: {saveErr}`
		end
		saved = gotSaved
		local removeErr = deleteWorktree(tools, checkout, dir)
		local stillRegistered = isWorktreeRegistered(tools, checkout, dir)
		if tools.isDir(dir) then
			-- A folder that will not delete is left, and named, rather than
			-- handed to git, which would delete through any link inside it.
			leftoverDir = dir
			removedWorktree = not stillRegistered
			local detail = if removeErr and removeErr ~= "" then `: {removeErr}` else ""
			local listed = if stillRegistered then "; git still lists it" else ""
			table.insert(warnings, `the worktree at {dir} could not be deleted{detail}{listed}`)
		elseif stillRegistered then
			return nil, `could not remove worktree: {removeErr or "git still lists it"}`
		else
			removedWorktree = true
		end
	elseif registered then
		gitLong(tools, checkout, { "worktree", "prune" })
		removedWorktree = true
	end

	local deletedBranch = false
	local baseRef = workspace.baseRef(tools, checkout, options.base)
	local branchRef = `refs/heads/{branch}`
	if gitOut(tools, checkout, { "show-ref", "--verify", "--quiet", branchRef }) ~= nil then
		if baseRef and baseRef ~= branchRef and gitOut(tools, checkout, { "merge-base", "--is-ancestor", branchRef, baseRef }) ~= nil then
			local _, delErr = gitOut(tools, checkout, { "branch", "-D", branch })
			if delErr then
				table.insert(warnings, `branch {branch} is already in {baseRef} but could not be deleted: {delErr}`)
			else
				deletedBranch = true
			end
		end
	end

	return {
		removedWorktree = removedWorktree,
		leftoverDir = leftoverDir,
		deletedBranch = deletedBranch,
		branch = branch,
		base = baseRef,
		saved = saved,
		warning = if #warnings > 0 then table.concat(warnings, "; ") else nil,
	}, nil
end

-- Restores a worktree at `dir` on an existing `branch` of `checkout`.
function workspace.openWorktree(tools: Tools, options: { checkout: string, dir: string, branch: string }): (boolean, string?)
	local checkout = normalize(options.checkout)
	local dir = normalize(options.dir)
	local branch = options.branch
	if gitOut(tools, checkout, { "show-ref", "--verify", "--quiet", `refs/heads/{branch}` }) == nil then
		return false, `branch {branch} does not exist in {checkout}`
	end
	if tools.isDir(dir) or tools.isFile(dir) then
		return false, `{dir} already exists`
	end
	gitLong(tools, checkout, { "worktree", "prune" })
	for _, entry in workspace.worktrees(tools, checkout) do
		if entry.branch == branch then
			return false, `branch {branch} is already checked out at {entry.dir}`
		end
	end
	local parent = string.match(dir, "^(.*)/[^/]+$")
	if parent then
		makeDirs(tools, parent)
	end
	local _, added = gitLong(tools, checkout, { "worktree", "add", dir, branch })
	if added then
		return false, `git worktree add failed: {added}`
	end
	return true, nil
end

return table.freeze(workspace)
