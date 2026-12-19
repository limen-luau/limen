--!strict
-- The live witness that pulling is the interface: the sprint workflow on a
-- fixture target, worked once by the scripted client through jig work and
-- once by a real client through its launcher: Claude Code with every
-- hardening argument left off, or Gemini CLI or Antigravity CLI with its
-- hardening. The two records are set side by side: both runs must visit the same
-- nodes in the same order with every gate and answer the same, and every
-- other way they differ is printed by kind, none of a kind other than the
-- launcher, spend, what transcripts hold, what each client wrote, and how many
-- attempts a node took. Two clients that write their own words never write
-- the same handoff or commit message, and a real one may need a retry.
--
--   lune run tests/pull-live.luau [--launcher claude-code | gemini | antigravity] [--model <model>]
--
-- Claude Code by default, on haiku, every budget cut small, the run's
-- ceiling $1. Without its hardening Claude Code is given the user's own
-- settings and MCP servers, so this runs on a fixture target only, and the
-- record names the MCP servers the sessions had. Gemini CLI is paid for by
-- a subscription, so it reports no spend and its record says so, and its
-- stream does not name its MCP servers, so the record says they were not
-- reported. So it is with Antigravity CLI, whose record also lists the
-- tools each session said it had; its program is found where its installer
-- puts it when it is not on PATH. Each run's record, report, packets and client output are kept
-- in scratch/pull-live/.

local compare = require("./fixtures/pull/compare")
local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

local ROOT = fixtures.ROOT

local LAUNCHER, MODEL = "claude-code", nil :: string?
for index, arg in runtime.args do
	if arg == "--launcher" then
		LAUNCHER = runtime.args[index + 1]
	elseif arg == "--model" then
		MODEL = runtime.args[index + 1]
	end
end
-- Claude Code runs without its hardening, to show the protocol needs none;
-- any other client runs as its launcher hardens it.
local BARE = LAUNCHER == "claude-code"
if LAUNCHER == "claude-code" and MODEL == nil then
	MODEL = "claude-haiku-4-5-20251001"
end

local failures = 0
local function report(ok: boolean, label: string, detail: string)
	if not ok then
		failures += 1
	end
	runtime.print(string.format("%s  %s\n      %s", if ok then "pass" else "FAIL", label, detail))
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- The sprint workflow with every budget small and a ceiling of $1, for both runs.
local function workflowFor(f: fixtures.Fixture): string
	local file = `{f.base}/sprint.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			patch = {
				implement = { budget = { usd = 0.35, turns = 25, seconds = 600 } },
				condense = { budget = { usd = 0.2, turns = 12, seconds = 300 } },
				document = { budget = { usd = 0.3, turns = 20, seconds = 450 } },
			},
			limits = { usd = 1, visits = 6 },
		})
	)
	return file
end

-- The environment every child gets: no person's layer, the workflow, and
-- for Antigravity CLI its installer's folder on PATH, which a shell started
-- before it was installed does not have.
local ENV: { [string]: string } = {}
if LAUNCHER == "antigravity" then
	local data = runtime.env("LOCALAPPDATA")
	local path = runtime.env("PATH") or ""
	if data and not string.find(string.lower(path), "agy", 1, true) then
		ENV.PATH = `{data}\\agy\\bin;{path}`
	end
end

local function child(f: fixtures.Fixture, verb: string, args: { string }, file: string): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	local env = table.clone(ENV)
	env.JIG_PERSON = ""
	env.JIG_TEST_WORKFLOW = file
	return runtime.run(runtime.executable, argv, { env = env })
end

local function only(f: fixtures.Fixture): string
	local id = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		id = name
	end
	return `{f.base}/runs/{id}`
end

-- A run's record, report, packets and client output, kept in scratch/ once
-- the fixture is gone.
local function keep(dir: string, name: string)
	local into = `{ROOT}/scratch/pull-live/{name}`
	if runtime.isDir(into) then
		workspace.remove(runtime, into)
	end
	workspace.makeDirs(runtime :: any, into)
	for _, file in { "record.json", "report.md", "state.json" } do
		if runtime.isFile(`{dir}/{file}`) then
			runtime.writeFile(`{into}/{file}`, runtime.readFile(`{dir}/{file}`))
		end
	end
	for _, folder in { "packets", "sessions" } do
		if runtime.isDir(`{dir}/{folder}`) then
			fixtures.copyTree(`{dir}/{folder}`, `{into}/{folder}`)
		end
	end
end

if runtime.lacks.spawn then
	runtime.eprint(`{runtime.name} cannot stop a client it starts; run this on Lune`)
	runtime.exit(2)
end

-- The scripted client, through jig work alone.
local scripted = fixtures.new(nil)
local scriptedFile = workflowFor(scripted)
local modelInput: { string } = if MODEL then { "--input", `model={MODEL}` } else {}
local startArgs = { "start", scripted.brief, "--policy", "chained" }
table.move(modelInput, 1, #modelInput, #startArgs + 1, startArgs)
local started = child(scripted, "work", startArgs, scriptedFile)
local scriptedDir = only(scripted)
if not runtime.isFile(`{scriptedDir}/run.json`) then
	-- Nothing is spent on a workflow that does not start.
	runtime.print(trim(started.stdout .. started.stderr))
	runtime.exit(1)
end
for _ = 1, 3 do
	local view = workflow.read(scriptedDir)
	if not (view.awaiting and view.awaiting.kind == "agent") then
		break
	end
	local data = runtime.jsonDecode(runtime.readFile(`{scriptedDir}/{((view.checkpoint.working :: any).packet).data}`)) :: any
	runtime.run(runtime.executable, { "run", `{ROOT}/tests/fixtures/pull/client.luau`, "good", launch.prompt(data.show) }, { cwd = data.workspace, env = { JIG_PERSON = "" } })
end
local scriptedView = workflow.read(scriptedDir)
report(started.ok and scriptedView.checkpoint.status == "finished", "the scripted client works the sprint through jig work to its record", `{scriptedView.checkpoint.status}`)
keep(scriptedDir, "scripted")
if scriptedView.checkpoint.status ~= "finished" then
	-- Nothing is spent on a workflow the free run could not finish.
	runtime.print(trim(started.stdout .. started.stderr))
	runtime.exit(1)
end

-- The real client, through its launcher.
local live = fixtures.new(nil)
local liveFile = workflowFor(live)
local began = os.clock()
local runArgs = { liveFile, "--input", `brief={live.brief}`, "--policy", "chained", "--launcher", LAUNCHER }
table.move(modelInput, 1, #modelInput, #runArgs + 1, runArgs)
if BARE then
	table.insert(runArgs, "--bare")
end
local ran = child(live, "run", runArgs, liveFile)
local liveDir = only(live)
local liveView = workflow.read(liveDir)
runtime.print(string.format("      %s; %.0f seconds", trim(string.sub(ran.stdout, -400) .. ran.stderr), os.clock() - began))
report(liveView.checkpoint.status == "finished", `{LAUNCHER}, launched{if BARE then " without its hardening" else ""}, works the same sprint to its record`, liveView.checkpoint.status)
report(liveView.checkpoint.cost <= 1, string.format("the run spent $%.4f, within its $1 ceiling", liveView.checkpoint.cost), string.format("$%.4f", liveView.checkpoint.cost))
keep(liveDir, if BARE then `{LAUNCHER}-bare` else LAUNCHER)

local data = if runtime.isFile(`{liveDir}/record.json`) then runtime.jsonDecode(runtime.readFile(`{liveDir}/record.json`)) :: any else {}
local servers = {}
for _, entry in data.clients or {} do
	table.insert(servers, `{entry.node}#{entry.attempt}: {entry.servers}`)
end
report(#servers > 0, "the record names the MCP servers each session had, or says the client did not report them", table.concat(servers, "; "))
if LAUNCHER == "antigravity" then
	local tooled = {}
	for _, entry in data.tooled or {} do
		table.insert(tooled, `{entry.node}#{entry.attempt}: {entry.count}`)
	end
	report(#tooled > 0 and #tooled == #servers, "the record lists the tools each session said it had when it started", table.concat(tooled, "; "))
end

if runtime.isFile(`{scriptedDir}/record.json`) and runtime.isFile(`{liveDir}/record.json`) then
	local differences = compare.records(scriptedDir, liveDir, scripted.base, live.base)
	runtime.print("      every difference, by kind:")
	for line in string.gmatch(compare.describe(differences), "[^\n]+") do
		runtime.print(`        {line}`)
	end
	local a, b = compare.shape(scriptedDir), compare.shape(liveDir)
	report(a == b, "both runs visit the same nodes in the same order, and every gate and answer comes out the same", if a == b then a else `scripted:\n{a}\n{LAUNCHER}:\n{b}`)
	local unexpected = compare.unexpected(differences, { "launcher", "spend", "transcripts", "authored", "attempts" })
	report(
		#unexpected == 0,
		"beyond that, the records differ only in the launcher, spend, what transcripts hold, what each client wrote, and how many attempts a node took",
		if #unexpected == 0 then "nothing else" else `{#unexpected} other difference(s):\n{compare.describe(unexpected)}`
	)
end

for _, f in { scripted, live } do
	local view = workflow.read(only(f))
	local worktree = view.checkpoint.state.worktree
	if worktree then
		workspace.removeWorktree(runtime :: any, worktree, true)
	end
	workspace.remove(runtime, f.base)
end
if failures > 0 then
	runtime.print(`{failures} check(s) failed`)
	runtime.exit(1)
end
runtime.exit(0)
