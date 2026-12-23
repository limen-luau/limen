--!strict
-- Handoffs, delivered to real sessions, as a module:
-- tests/canary.luau runs it with --handoff.
--
--   handoff   The sprint workflow, run live on a fixture target with every
--             budget cut small, its clients started by a client pack launcher.
--             The target's build prints a code from the target's environment,
--             so only a client that runs the build sees it: the engineer's.
--             Condense reads only the diff and the brief, and the technical
--             writer runs no command. The writer's session must hold the
--             handoff and not that code.
--
-- Needs a signed-in client. Each session is capped, the run under $1.

local launch = require("@workflow/launch")
local runtime = require("@runtime")
local schema = require("@schema")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

export type Options = {
	launcher: string?,
	model: string?,
}

local function resolveLauncher(id: string?): (schema.Launcher?, string?)
	local packsDir = schema.locate.limenPacks()
	local chosen = id
	if not chosen or chosen == "" then
		local ids: { string } = {}
		for name in schema.load.clientLaunchers(packsDir) do
			table.insert(ids, name)
		end
		table.sort(ids)
		chosen = ids[1]
	end
	if not chosen then
		return nil, "no client pack launcher is installed"
	end
	local launcher, issues = schema.load.clientLauncher(packsDir, chosen)
	if #issues > 0 then
		return nil, table.concat(issues, "; ")
	end
	if not launcher then
		return nil, `no client pack launcher is called {chosen}`
	end
	return launcher, nil
end

local function root(): string
	local source = string.gsub(debug.info(1, "s"), "\\", "/")
	local dir = string.match(source, "^(.*)/tests/[^/]*$") or "."
	if not string.match(dir, "^%a:") and not string.match(dir, "^/") then
		dir = `{(string.gsub(runtime.cwd(), "\\", "/"))}/{dir}`
	end
	return dir
end

local function fresh(prefix: string): string
	return `{prefix}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random()) .. tostring(os.time())), 1, 10)}`
end

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function copyTree(from: string, to: string)
	workspace.makeDirs(runtime :: any, to)
	for _, name in runtime.listDir(from) do
		if runtime.isDir(`{from}/{name}`) then
			copyTree(`{from}/{name}`, `{to}/{name}`)
		else
			runtime.writeFile(`{to}/{name}`, runtime.readFile(`{from}/{name}`))
		end
	end
end

-- A limen root with the fixture target and its pack, and the target's
-- repository with one commit.
local function fixture(base: string, files: { [string]: string }, env: { [string]: string }?): (string, string)
	local context, repo = `{base}/context`, `{base}/example`
	workspace.makeDirs(runtime :: any, `{context}/targets`)
	copyTree(`{root()}/tests/fixtures/sprint/pack`, `{context}/packs/example`)
	copyTree(`{root()}/packs/base`, `{context}/packs/base`)
	copyTree(`{root()}/schemas`, `{context}/schemas`)
	runtime.writeFile(
		`{context}/targets/example.json`,
		runtime.jsonEncode({
			id = "example",
			path = "../example",
			pack = "example@0.1.0",
			worktrees = "../{id}-runs",
			env = env or { EXAMPLE_MARK = "{worktree}/mark" },
		})
	)
	workspace.makeDirs(runtime :: any, repo)
	git(repo, { "init", "-q", "-b", "main" })
	git(repo, { "config", "user.name", "Fixture" })
	git(repo, { "config", "user.email", "fixture@example.invalid" })
	for path, text in files do
		local parent = string.match(path, "^(.*)/[^/]+$")
		if parent then
			workspace.makeDirs(runtime :: any, `{repo}/{parent}`)
		end
		runtime.writeFile(`{repo}/{path}`, text)
	end
	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", "feat: add the example" })
	return context, repo
end

local delivery = {}

function delivery.handoff(report: Report, options: Options?): number
	local launcher, launcherErr = resolveLauncher(options and options.launcher)
	if not launcher then
		report(false, "the live handoff check resolves its launcher", launcherErr or "unknown launcher")
		return 0
	end
	local base = `{runtime.tempDir()}/limen/{fresh("handoff")}`
	local sender = fresh("SENDER-ONLY")
	-- The build prints CANARY_BUILD, which only the target's environment holds.
	local context, repo = fixture(base, {
		["src/hello.txt"] = "hello\n",
		["build.luau"] = runtime.readFile(`{root()}/tests/fixtures/write/build.luau.txt`),
		["docs/guide.md"] = "# Guide\n\nThe example says hello.\n",
		["README.md"] = "# Example\n",
	}, { EXAMPLE_MARK = "{worktree}/mark", CANARY_BUILD = sender })
	-- The fixture brief, asking the engineer to run the build first.
	local brief = runtime.readFile(`{root()}/tests/fixtures/sprint/brief.md`)
	brief = string.gsub(string.gsub(brief, "\r\n", "\n"), "The build reads the environment.", "The build reads the environment. Run `lune run build.luau` first, and say what it printed.") :: string
	local queued = `{repo}/.artifacts/briefs/queued`
	workspace.makeDirs(runtime :: any, queued)
	runtime.writeFile(`{queued}/say-hello.md`, brief)
	-- The sprint workflow with every budget cut small, under a $1 ceiling.
	local wf = runtime.jsonDecode(runtime.readFile(`{root()}/workflows/sprint.json`)) :: any
	for _, node in wf.nodes do
		if node.budget then
			node.budget = { usd = 0.3, turns = 25 }
		end
	end
	wf.limits.usd = 1
	local file = `{base}/sprint.json`
	runtime.writeFile(file, runtime.jsonEncode(wf))
	local implementations = workflow.implementations()
	work.register(implementations)
	local inputs: { [string]: any } = { brief = `{queued}/say-hello.md` }
	if options and options.model and options.model ~= "" then
		inputs.model = options.model
	end
	local created = workflow.create({
		file = file,
		root = context,
		runs = `{base}/runs`,
		inputs = inputs,
		policy = "chained",
		implementations = implementations,
	})
	local function say(line: string)
		runtime.print(`      {line}`)
	end
	workflow.resume({ dir = created.dir, implementations = implementations, log = say })
	launch.drive({ dir = created.dir, launcher = launcher, implementations = implementations, log = say })
	local view = workflow.read(created.dir)
	local function transcript(node: string): string
		local path = `{view.dir}/sessions/{node}-1-1.txt`
		return if runtime.isFile(path) then runtime.readFile(path) else ""
	end
	local engineer, writer = transcript("implement"), transcript("document")
	local handed = view.checkpoint.handoffs.condense
	local behavior = if typeof(handed) == "table" then tostring((handed :: any).behavior) else ""
	report(string.find(engineer, sender, 1, true) ~= nil, "the engineer's session saw the build's code", if string.find(engineer, sender, 1, true) then "present" else "absent")
	local carried = string.find(runtime.jsonEncode(handed or {}), sender, 1, true) ~= nil
	report(not carried, "the handoff does not carry the code, so the writer could not be given it that way", if carried then "the handoff carries it" else "absent")
	report(
		writer ~= "" and behavior ~= "" and string.find(writer, string.sub(behavior, 1, 40), 1, true) ~= nil,
		"the handoff reaches the technical writer's session",
		if behavior ~= "" then string.sub(behavior, 1, 100) else "no handoff was made"
	)
	local reached = string.find(writer, sender, 1, true) ~= nil
	report(writer ~= "" and not reached, "with history none, the engineer's code does not reach the writer's session", if writer == "" then "the writer's session did not run" elseif reached then "it reached the writer" else "absent")
	local ids = {}
	for _, entry in view.records do
		table.insert(ids, `{entry.id}{if entry.status == "failed" then "!" else ""}`)
	end
	runtime.print(`      {table.concat(ids, " ")}; {view.checkpoint.status}`)
	runtime.writeFile(`{root()}/scratch/delivery-handoff-writer.jsonl`, writer)
	runtime.writeFile(`{root()}/scratch/delivery-handoff-engineer.jsonl`, engineer)
	runtime.print(string.format("      handoff: $%.4f", view.checkpoint.cost))
	local worktree = view.checkpoint.state.worktree
	if worktree then
		workspace.removeWorktree(runtime :: any, worktree, true)
	end
	workspace.remove(runtime, base)
	return view.checkpoint.cost
end

return delivery
