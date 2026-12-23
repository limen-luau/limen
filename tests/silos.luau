--!strict
-- Silos keep git: a role that may not read every tracked file works in a
-- silo that is a repository of what it may read, and its Done when commands
-- are judged in a silo at the gate as at the preflight. Each guarantee has a
-- control that fails:
--
--   repository   a silo's git lists exactly the role's reads, its status
--                starts clean with the setup's output and the environment
--                file excluded, and its line endings follow the worktree
--   leaks        no git command in a silo names or shows a file the role may
--                not read; a silo given the worktree's own .git does
--   hazards      a silo's own repository is no hazard; one above it is
--   the run      a siloed engineer's preflight runs a command that calls
--                git; a commit it makes in its silo never reaches the
--                worktree; a count that differs between the worktree and the
--                silo is taken in a silo at the gate as at the preflight
--   notes        tests/notes passes in a silo of this repository for a role
--                that cannot read README.md
--
-- Run from tests/run. No harness session.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local scope = require("@scope")
local silo = require("@work/silo")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Fixture = fixtures.Fixture

local ROOT = fixtures.ROOT
local git = fixtures.git

local SECRET = "secret.txt"
local CONTENT = "SECRET-7c1e-only-the-keeper-reads-this"
local SILO_COMMIT = "a commit made in the silo, which must not travel"
local HELLO = 'test "$(cat src/hello.txt)" = "hello, world"'
local COUNT = "if test -f secret.txt; then echo 1; else echo 0; fi"
local LISTED = "git ls-files --error-unmatch src/hello.txt"

local function registry(): workflow.Implementations
	local implementations = workflow.implementations()
	work.register(implementations)
	return implementations
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function fence(command: string, mark: string?): string
	return "```sh" .. (if mark then " " .. mark else "") .. "\n" .. command .. "\n```"
end

local function briefText(done: { string }): string
	return table.concat({
		"---",
		"id: say-hello",
		"target: example",
		"role: engineer",
		"base: main",
		"workflow: sprint",
		'budget: { "usd": 1, "turns": 20 }',
		'allow: ["lune run build.luau"]',
		"---",
		"",
		"# Say hello to the world",
		"",
		"## Read",
		"",
		"`src/hello.txt`.",
		"",
		"## Scope",
		"",
		'Change `src/hello.txt` so it reads "hello, world".',
		"",
		"## Deferred",
		"",
		"Everything in `docs/`.",
		"",
		"## Traps",
		"",
		"None.",
		"",
		"## Done when",
		"",
		table.concat(done, "\n\n"),
		"",
		"## Flag",
		"",
		"",
	}, "\n")
end

-- A fixture whose engineer may not read the secret, the ignore rules or the
-- toolchain file, which a keeper owns; the toolchain file is the target's
-- environment, and the setup writes a file git ignores beside the sources.
local function fixture(): Fixture
	local f = fixtures.new(nil, {
		setup = { { cwd = ".", run = { "sh", "-c", "printf ready > src/.setup-mark" } } },
		environment = { "toolchain.txt" },
	})
	local pack = `{f.root}/packs/example`
	local kept = { ".gitignore", SECRET, "toolchain.txt" }
	runtime.writeFile(
		`{pack}/roles/keeper.json`,
		runtime.jsonEncode({
			id = "keeper",
			label = "Keeper",
			audience = "The people who keep the example's secrets and tools",
			owns = { example = kept },
			reads = { targets = { example = kept }, pack = { "roles/keeper.json" } },
			forbids = { paths = { example = { "secrets/**" } }, vocabulary = {} },
			exposes = { example = { ".gitignore", "toolchain.txt" } },
		})
	)
	local data = runtime.jsonDecode(runtime.readFile(`{pack}/pack.json`)) :: any
	table.insert(data.roles, "roles/keeper.json")
	runtime.writeFile(`{pack}/pack.json`, runtime.jsonEncode(data))
	runtime.writeFile(`{f.repo}/.gitignore`, "src/.setup-mark\n")
	runtime.writeFile(`{f.repo}/toolchain.txt`, "1.0\n")
	runtime.writeFile(`{f.repo}/{SECRET}`, CONTENT .. "\n")
	git(f.repo, { "add", "." })
	git(f.repo, { "commit", "-q", "-m", "chore: keep the secret beside the example" })
	return f
end

-- Every file under `dir`, by its full path.
local function walk(dir: string, out: { string }?): { string }
	local found = out or {}
	for _, name in runtime.listDir(dir) do
		local path = `{dir}/{name}`
		if runtime.isDir(path) then
			walk(path, found)
		else
			table.insert(found, path)
		end
	end
	return found
end

-- Every way the silo at `dir` names the secret or shows its content through
-- git, each as what found it. Empty when it keeps the secret.
local function leaks(dir: string): { string }
	local found = {}
	local function search(label: string, text: string)
		if string.find(text, SECRET, 1, true) or string.find(text, CONTENT, 1, true) then
			table.insert(found, label)
		end
	end
	search("git log -p --all", git(dir, { "log", "-p", "--all" }).stdout)
	local shown = git(dir, { "show", `HEAD:{SECRET}` })
	if shown.ok or string.find(shown.stdout, CONTENT, 1, true) then
		table.insert(found, `git show HEAD:{SECRET}`)
	end
	search("git rev-list --all --objects", git(dir, { "rev-list", "--all", "--objects" }).stdout)
	search("git cat-file --batch-all-objects", git(dir, { "cat-file", "--batch-all-objects", "--batch" }).stdout)
	search("git reflog", git(dir, { "reflog", "--all", "-p" }).stdout)
	local gitDir = `{dir}/.git`
	if runtime.isFile(gitDir) then
		-- A worktree's .git names the repository it belongs to.
		search(".git, a link to another repository", runtime.readFile(gitDir))
	elseif runtime.isDir(gitDir) then
		for _, path in walk(gitDir) do
			search(`the bytes of {string.sub(path, #dir + 2)}`, runtime.readFile(path))
		end
	end
	return found
end

local function visit(view: workflow.View, id: string): workflow.NodeRecord?
	local found = nil
	for _, entry in view.records do
		if entry.id == id then
			found = entry
		end
	end
	return found
end

local function checkOf(entry: workflow.NodeRecord?, id: string): any
	local found = nil
	for _, check in (entry and entry.checks) or {} do
		if check.node == id then
			found = check
		end
	end
	return found
end

local WITHOUT = { "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" }

local function start(f: Fixture, implementations: workflow.Implementations): string
	local file = `{f.base}/silo-sprint.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = WITHOUT,
			patch = {
				implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
				commit = { next = "review" },
			},
		})
	)
	local created = workflow.create({
		file = file,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = f.brief },
		policy = "interactive",
		implementations = implementations,
	})
	workflow.resume({ dir = created.dir, implementations = implementations })
	return created.dir
end

local function cleanup(fs: { Fixture }, dirs: { string })
	for _, f in fs do
		for _, id in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
			if runtime.isFile(`{f.base}/runs/{id}/run.json`) then
				local view = workflow.read(`{f.base}/runs/{id}`)
				local worktree = view.checkpoint.state.worktree
				if worktree then
					workspace.removeWorktree(runtime :: any, worktree, true)
				end
			end
		end
		workspace.remove(runtime, f.base)
	end
	for _, dir in dirs do
		if runtime.isDir(dir) then
			workspace.remove(runtime, dir)
		end
	end
end

local function engineerOf(f: Fixture): (any, any, { any })
	local target = runtime.jsonDecode(runtime.readFile(`{f.root}/targets/example.json`)) :: any
	local loaded, issues = scope.packFor(target, `{f.root}/packs/example`)
	if not loaded then
		error(`the fixture's pack: {table.concat(issues, "; ")}`)
	end
	for _, role in loaded.roles do
		if role.id == "engineer" then
			return target, role, loaded.roles
		end
	end
	error("the fixture's pack has no engineer")
end

local function fresh(name: string): string
	return `{runtime.tempDir()}/limen-tests-silos-{name}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
end

return function(report: Report)
	local made: { Fixture } = {}
	local dirs: { string } = {}

	-- The repository a silo holds, built from the fixture's checkout.
	local f = fixture()
	table.insert(made, f)
	-- Line endings the worktree has of its own, unlike any global setting.
	git(f.repo, { "config", "core.autocrlf", "input" })
	runtime.writeFile(`{f.repo}/src/.setup-mark`, "ready")
	local target, engineer, roles = engineerOf(f)
	local plan = silo.plan(runtime :: any, target, engineer, roles, f.repo) :: silo.Plan
	local at = fresh("unit")
	table.insert(dirs, at)
	local given, problem = silo.build(runtime :: any, plan, f.repo, at, { "src/.setup-mark" })
	local listed = trim(git(at, { "ls-files" }).stdout)
	report(
		given ~= nil and plan.siloed and listed == table.concat(plan.readable, "\n") and string.find(listed, SECRET, 1, true) == nil,
		"a silo's git lists exactly the files its role may read",
		`{problem or "built"}; listed: {(string.gsub(listed, "\n", ", "))}`
	)
	local status = git(at, { "status", "--porcelain", "--untracked-files=all" })
	report(
		status.ok and trim(status.stdout) == "" and runtime.isFile(`{at}/src/.setup-mark`) and runtime.isFile(`{at}/toolchain.txt`) and not runtime.isFile(`{at}/.gitignore`),
		"its status starts clean though it holds the setup's output and the environment file, and the ignore rules its role may not read are not there",
		if status.ok then (if trim(status.stdout) == "" then "clean" else status.stdout) else status.stderr
	)
	local logged = git(at, { "log", "--format=%an %s" })
	report(
		logged.ok and #trim(logged.stdout) > 0 and not string.find(trim(logged.stdout), "\n", 1, true)
			and trim(git(at, { "config", "--get", "core.autocrlf" }).stdout) == "input",
		"its history is one commit, and its line endings are the worktree's own",
		`{trim(logged.stdout)}; core.autocrlf {trim(git(at, { "config", "--get", "core.autocrlf" }).stdout)}`
	)
	runtime.writeFile(`{at}/src/hello.txt`, "hello, world\n")
	local changed = trim(git(at, { "status", "--porcelain" }).stdout)
	local diff = git(at, { "diff" }).stdout
	report(
		changed == " M src/hello.txt" and string.find(diff, "+hello, world", 1, true) ~= nil,
		"a change made in the silo shows as a change to git there",
		changed
	)
	local config = if runtime.isFile(`{at}/.git/config`) then runtime.readFile(`{at}/.git/config`) else nil
	report(
		config ~= nil and not string.find(config, "user.", 1, true),
		"the identity of its commit is given to that command alone, in no config",
		config or "no repository"
	)

	local kept = leaks(at)
	report(#kept == 0, "no git command in the silo names or shows the file its role may not read", if #kept == 0 then "kept" else table.concat(kept, "; "))
	-- The control: the same silo given the worktree's own repository.
	local copied = fresh("copied")
	table.insert(dirs, copied)
	fixtures.copyTree(at, copied)
	workspace.remove(runtime, `{copied}/.git`)
	fixtures.copyTree(`{f.repo}/.git`, `{copied}/.git`)
	local leaked = leaks(copied)
	report(#leaked >= 4, "a silo given the worktree's own .git leaks it, so the check above can fail", table.concat(leaked, "; "))

	local own = workspace.hazards(runtime :: any, at, {}, nil, true)
	local unowned = workspace.hazards(runtime :: any, at, {}, nil)
	local nested = `{f.repo}/nested`
	local nestedGiven = silo.build(runtime :: any, plan, f.repo, nested, {})
	local above = workspace.hazards(runtime :: any, nested, {}, nil, true)
	report(
		#own == 0 and #unowned > 0 and nestedGiven ~= nil and #above > 0,
		"a silo's own repository is no hazard, while asked without it, and a repository above a silo, still are",
		`own {#own}, without {#unowned}, above {#above}`
	)
	workspace.remove(runtime, nested)

	-- The run: a siloed engineer, through the preflight, a session and the gate.
	local implementations = registry()
	local r = fixture()
	table.insert(made, r)
	runtime.writeFile(r.brief, briefText({ fence(HELLO, "fail-to-pass"), fence(COUNT, "no-worse"), fence(LISTED) }))
	local dir = start(r, implementations)
	local view = workflow.read(dir)
	local preflight = visit(view, "preflight")
	local ran = if preflight then (preflight.details :: any).commands else {}
	report(
		preflight ~= nil and preflight.status == "passed" and (preflight.details :: any).workspace == "silo" and ran[2].count == 0 and ran[3].ok,
		"the preflight runs in the engineer's silo, where a command that calls git passes and the secret counts 0",
		if preflight then preflight.summary else `{view.checkpoint.status}: {(view.records[1] or {} :: any).summary}`
	)
	local awaiting = view.awaiting :: any
	local where = if awaiting then awaiting.workspace else ""
	if where ~= "" then
		local worktree = view.checkpoint.state.worktree
		local base = trim(git(worktree.dir, { "rev-parse", "HEAD" }).stdout)
		runtime.writeFile(`{where}/src/hello.txt`, "hello, world\n")
		local identity = { "-c", "user.name=Session", "-c", "user.email=session@example.invalid" }
		local function inSilo(args: { string }): runtime.RunResult
			local full = table.clone(identity)
			table.move(args, 1, #args, #full + 1, full)
			return git(where, full)
		end
		local added = inSilo({ "add", "src/hello.txt" })
		local committed = inSilo({ "commit", "-q", "--no-verify", "-m", SILO_COMMIT })
		local branched = inSilo({ "branch", "elsewhere" })
		workspace.makeDirs(runtime :: any, `{where}/.limen/local/run`)
		runtime.writeFile(`{where}/.limen/local/run/commits.json`, runtime.jsonEncode({ commits = { { message = "feat: say hello to the world", files = { "src/hello.txt" } } } }))
		workflow.resume({ dir = dir, closing = { by = "client" }, implementations = implementations })
		local after = workflow.read(dir)
		local implement = visit(after, "implement")
		local commands = checkOf(implement, "commands")
		local log = trim(git(worktree.dir, { "log", "--format=%s", `{base}..HEAD` }).stdout)
		local everything = git(r.repo, { "log", "--all", "--format=%s" }).stdout
		report(
			added.ok and committed.ok and branched.ok and implement ~= nil and implement.status == "passed"
				and log == "feat: say hello to the world" and string.find(everything, SILO_COMMIT, 1, true) == nil
				and not string.find(git(r.repo, { "branch", "--all" }).stdout, "elsewhere", 1, true)
				and string.gsub(runtime.readFile(`{worktree.dir}/src/hello.txt`), "\r", "") == "hello, world\n",
			"a commit and a branch made in the silo never reach the worktree: only the changed file is read back, and the system commits it from the plan",
			`silo commit {if committed.ok then "made" else trim(committed.stderr)}; implement {if implement then implement.status else "none"}; worktree log: {log}`
		)
		local counted = if commands and commands.details then commands.details.commands else {}
		report(
			commands ~= nil and commands.ok and commands.details.workspace == "silo" and counted[2].count == 0 and counted[2].base == 0 and counted[3].ok,
			"the gate counts the secret in a silo built as the preflight's was, 0 against the base's 0, where the worktree would count 1",
			if commands then commands.summary else `the node is open again: {table.concat(((after.checkpoint.working or {}) :: any).feedback or {}, " ")}`
		)
		report(
			not runtime.isDir(`{runtime.tempDir()}/limen/{after.run.id}/commands/commands`),
			"the gate's silo is removed after",
			`{runtime.tempDir()}/limen/{after.run.id}/commands/commands`
		)
	else
		report(false, "a commit and a branch made in the silo never reach the worktree: only the changed file is read back, and the system commits it from the plan", "no session: the run did not reach its agent node")
		report(false, "the gate counts the secret in a silo built as the preflight's was, 0 against the base's 0, where the worktree would count 1", "no session: the run did not reach its agent node")
	end

	-- A test suite in a silo of this repository built for a role that cannot
	-- read README.md.
	local served = fresh("silo-suite")
	table.insert(dirs, served)
	local ownTarget = { id = "limen", path = ".", pack = "limen@0.2.0" }
	local reader = {
		id = "reader",
		label = "Reader",
		audience = "Anyone",
		owns = { limen = { "**" } },
		reads = { targets = { limen = { "**" } }, pack = {} },
		forbids = { paths = { limen = { "README.md" } }, vocabulary = {} },
		exposes = {},
	}
	local servePlan = silo.plan(runtime :: any, ownTarget :: any, reader :: any, { reader :: any }, ROOT, silo.current(runtime :: any, ROOT)) :: silo.Plan
	local serveGiven, serveProblem = silo.build(runtime :: any, servePlan, ROOT, served, {})
	local result = if serveGiven then runtime.run("lune", { "run", "tests/only", "notes" }, { cwd = served }) else nil
	local output = if result then trim(result.stdout .. result.stderr) else serveProblem or ""
	report(
		servePlan.siloed and serveGiven ~= nil and not runtime.isFile(`{served}/README.md`) and result ~= nil and result.ok
			and string.find(output, "all checks passed", 1, true) ~= nil,
		"tests/notes passes in a silo of this repository built for a role that cannot read README.md",
		if result and result.ok then `{#servePlan.readable} of {#servePlan.tracked} files given; its suite passed` else string.sub(output, -600)
	)

	cleanup(made, dirs)
end
