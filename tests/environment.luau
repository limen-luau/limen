--!strict
-- Runs build where they work: a sprint run on a fixture target whose setup
-- writes a file git ignores, and whose environment file only one of its
-- roles may read, each guarantee seen to fail on its control first:
--
--   setup          runs in the run's worktree, and its output reaches a
--                  silo; without it, the preflight stops the run at no cost,
--                  naming the command
--   environment    a role that may not read the file still has it for its
--                  commands, may not change it, and is never told of it
--   preflight      a command marked fail-to-pass passes it by failing; the
--                  same command unmarked stops the run, and one marked that
--                  passes witnesses nothing
--   the brief      a run that stops, is answered stop or fails a gate leaves
--                  its brief in queued/ byte for byte and no record under
--                  its id, so the brief checks again at once
--   the alias      a target's setup under its oracles still runs, and
--                  jig validate warns that it has moved
--
-- Run from tests/run. No harness session.

local act = require("./fixtures/pull/act")
local briefs = require("@brief")
local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local work = require("@work")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Fixture = fixtures.Fixture

local ROOT = fixtures.ROOT
local SETUP_MARK = 'test "$(cat src/.setup-mark)" = ready'
local TOOLCHAIN = "test -f toolchain.txt"
local HELLO = 'test "$(cat src/hello.txt)" = "hello, world"'

local function registry(): workflow.Implementations
	local implementations = workflow.implementations()
	work.register(implementations)
	return implementations
end

local function fence(command: string, failToPass: boolean?): string
	return "```sh" .. (if failToPass then " fail-to-pass" else "") .. "\n" .. command .. "\n```"
end

local function briefText(role: string, done: { string }): string
	return table.concat({
		"---",
		"id: say-hello",
		"target: example",
		`role: {role}`,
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
		"Nothing.",
		"",
	}, "\n")
end

-- The usual Done when: the setup's file, the toolchain file, and the change itself.
local USUAL = { fence(SETUP_MARK), fence(TOOLCHAIN), fence(HELLO, true) }

-- The setup every case gets unless it says otherwise: a file git ignores,
-- and a step whose paths match nothing the role may change, which would fail.
local SETUP = {
	{ cwd = ".", run = { "sh", "-c", "printf ready > src/.setup-mark" } },
	{ cwd = ".", run = { "sh", "-c", "exit 3" }, paths = { "docs/**" } },
}

-- A fixture with `fields` in its target, a maintainer who may read every
-- file, an ignored setup output, a tracked toolchain file, and `brief` queued.
local function fixture(fields: { [string]: any }, brief: string): Fixture
	local f = fixtures.new(nil, fields)
	local pack = `{f.root}/packs/example`
	runtime.writeFile(
		`{pack}/roles/maintainer.json`,
		runtime.jsonEncode({
			id = "maintainer",
			label = "Maintainer",
			audience = "The people who keep the example",
			owns = { example = { "src/**" } },
			reads = { targets = { example = { "**" } }, pack = { "roles/maintainer.json" } },
			forbids = { paths = { example = { "secrets/**" } }, vocabulary = {} },
			exposes = { example = { "src/**" } },
		})
	)
	-- Whoever keeps the toolchain file owns it, and lets the maintainer read it.
	runtime.writeFile(
		`{pack}/roles/keeper.json`,
		runtime.jsonEncode({
			id = "keeper",
			label = "Keeper",
			audience = "The people who keep the example's tools",
			owns = { example = { ".gitignore", "toolchain.txt" } },
			reads = { targets = { example = { ".gitignore", "toolchain.txt" } }, pack = { "roles/keeper.json" } },
			forbids = { paths = { example = { "secrets/**" } }, vocabulary = {} },
			exposes = { example = { ".gitignore", "toolchain.txt" } },
		})
	)
	local data = runtime.jsonDecode(runtime.readFile(`{pack}/pack.json`)) :: any
	table.insert(data.roles, "roles/maintainer.json")
	table.insert(data.roles, "roles/keeper.json")
	runtime.writeFile(`{pack}/pack.json`, runtime.jsonEncode(data))
	runtime.writeFile(`{f.repo}/.gitignore`, "src/.setup-mark\n")
	runtime.writeFile(`{f.repo}/toolchain.txt`, "1.0\n")
	fixtures.git(f.repo, { "add", "." })
	fixtures.git(f.repo, { "commit", "-q", "-m", "chore: add the toolchain file" })
	runtime.writeFile(f.brief, brief)
	return f
end

local function start(f: Fixture, implementations: workflow.Implementations, policy: workflow.Mode?, file: string?): string
	local created = workflow.create({
		file = file or fixtures.SPRINT,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = f.brief },
		policy = policy or "interactive",
		implementations = implementations,
	})
	workflow.resume({ dir = created.dir, implementations = implementations })
	return created.dir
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

-- Each agent node the run waits on worked by the scripted client, until it
-- waits on a person or ends.
local function drive(dir: string, behaviour: act.Behaviour, implementations: workflow.Implementations): workflow.View
	for _ = 1, 20 do
		local view = workflow.read(dir)
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		local acted = act.act(workflow.packet(dir, implementations) :: string, behaviour)
		workflow.resume({ dir = dir, closing = if acted.done then { by = "client", note = acted.note } else { by = "runner" }, implementations = implementations })
	end
	return workflow.read(dir)
end

-- Whether the brief is back in queued/ as it was, with no record under its id.
local function returned(f: Fixture, before: string): (boolean, string)
	local queued = f.brief
	local active = string.gsub(queued, "/queued/", "/active/") :: string
	local recorded = `{f.repo}/.artifacts/records/say-hello.md`
	local back = runtime.isFile(queued) and runtime.readFile(queued) == before
	local ok = back and not runtime.isFile(active) and not runtime.isFile(recorded) and not runtime.isDir(`{f.repo}/.artifacts/records`)
	return ok, `queued/ {if back then "holds the brief as it was" elseif runtime.isFile(queued) then "holds a changed brief" else "is empty"}; active/ {if runtime.isFile(active) then "holds it" else "is empty"}; records/ {if runtime.isDir(`{f.repo}/.artifacts/records`) then "exists" else "does not exist"}`
end

local function briefCheck(f: Fixture): runtime.RunResult
	return runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/jig.luau`, "brief", "check", f.brief, "--target", `{f.root}/targets/example.json` },
		{ env = { JIG_PERSON = "" } }
	)
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function cleanup(fs: { Fixture })
	for _, f in fs do
		for _, id in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
			local view = workflow.read(`{f.base}/runs/{id}`)
			local worktree = view.checkpoint.state.worktree
			if worktree then
				workspace.removeWorktree(runtime :: any, worktree, true)
			end
		end
		workspace.remove(runtime, f.base)
	end
end

return function(report: Report)
	local implementations = registry()
	local made: { Fixture } = {}
	local function new(fields: { [string]: any }, brief: string): Fixture
		local f = fixture(fields, brief)
		table.insert(made, f)
		return f
	end
	local full = { setup = SETUP, environment = { "toolchain.txt" } }

	-- Setup, in the worktree and in a silo, and its control.
	local inTree = new(full, briefText("maintainer", USUAL))
	local inTreeBefore = runtime.readFile(inTree.brief)
	local treeDir = start(inTree, implementations)
	local treeView = workflow.read(treeDir)
	local setupNode, preflight = visit(treeView, "setup"), visit(treeView, "preflight")
	report(
		setupNode ~= nil and setupNode.status == "passed" and string.find(setupNode.summary, "1 setup step(s) ran in the worktree, 1 skipped by their paths; 1 output", 1, true) ~= nil,
		"the run's setup runs in its worktree, skips a step whose paths match nothing the role may change, and pins what it made",
		if setupNode then setupNode.summary else "no setup node"
	)
	report(
		preflight ~= nil and preflight.status == "passed" and (preflight.details :: any).workspace == "worktree" and treeView.awaiting ~= nil and treeView.awaiting.node == "implement",
		"the preflight passes in the worktree of a role that may read it all, reading the setup's ignored file, and the run waits on its first agent node",
		if preflight then preflight.summary else "no preflight"
	)

	local siloed = new(full, briefText("engineer", USUAL))
	workspace.makeDirs(runtime :: any, `{siloed.repo}/.artifacts/notes`)
	runtime.writeFile(`{siloed.repo}/.artifacts/notes/toolchain.md`, "---\nanchors:\n  - toolchain.txt\n---\n\nThe toolchain is pinned so builds match.\n")
	runtime.writeFile(`{siloed.repo}/.artifacts/notes/hello.md`, "---\nanchors:\n  - src/hello.txt\n---\n\nThe greeting is kept short.\n")
	local siloDir = start(siloed, implementations)
	local siloView = workflow.read(siloDir)
	local siloPreflight = visit(siloView, "preflight")
	report(
		siloPreflight ~= nil and siloPreflight.status == "passed" and (siloPreflight.details :: any).workspace == "silo"
			and not runtime.isDir(`{runtime.tempDir()}/jig/{siloView.run.id}/preflight/preflight`),
		"the preflight passes in a silo of what the engineer may read, holding the setup's output and the toolchain file, and the silo is removed after",
		if siloPreflight then siloPreflight.summary else "no preflight"
	)

	local unset = new({ environment = { "toolchain.txt" } }, briefText("maintainer", USUAL))
	local unsetBefore = runtime.readFile(unset.brief)
	local unsetDir = start(unset, implementations)
	local unsetView = workflow.read(unsetDir)
	local unsetPreflight = visit(unsetView, "preflight")
	report(
		unsetView.checkpoint.status == "stopped" and unsetPreflight ~= nil and unsetPreflight.status == "failed"
			and string.find(unsetPreflight.summary, SETUP_MARK, 1, true) ~= nil and string.find(unsetPreflight.summary, "No such file", 1, true) ~= nil
			and unsetView.checkpoint.cost == 0 and visit(unsetView, "implement") == nil and not runtime.isDir(`{unsetDir}/packets`),
		"without the setup, the preflight stops the run at $0 before any client, naming the command and its output's tail",
		if unsetPreflight then unsetPreflight.summary else unsetView.checkpoint.status
	)
	local unsetBack, unsetSaid = returned(unset, unsetBefore)
	report(unsetBack, "the run the preflight stopped leaves its brief in queued/ byte for byte, and no record under its id", unsetSaid)
	local unsetRecord = (unsetView.run.pins :: any).record
	report(
		typeof(unsetRecord) == "string" and unsetRecord == `{unsetDir}/record.md` and runtime.isFile(unsetRecord),
		"its record is written into the run directory instead",
		tostring(unsetRecord)
	)
	local recheck = briefCheck(unset)
	report(recheck.ok, "jig brief check passes on the returned brief straight after", trim(recheck.stdout .. recheck.stderr))

	-- The environment file, read only and never the role's context.
	local bare = new({ setup = SETUP }, briefText("engineer", USUAL))
	local bareDir = start(bare, implementations)
	local barePreflight = visit(workflow.read(bareDir), "preflight")
	report(
		barePreflight ~= nil and barePreflight.status == "failed" and string.find(barePreflight.summary, TOOLCHAIN, 1, true) ~= nil,
		"without the target's environment, a silo lacks the toolchain file the engineer may not read, and the preflight names the command that needs it",
		if barePreflight then barePreflight.summary else "no preflight"
	)

	-- Inspect the engineer's silo packet and refuse an edit to the toolchain file.
	local noted = siloDir
	local text = workflow.packet(noted, implementations) or ""
	local view = workflow.read(noted)
	local data = runtime.jsonDecode(runtime.readFile(`{noted}/{((view.checkpoint.working :: any).packet).data}`)) :: any
	local at = (view.awaiting :: any).workspace
	local listed = table.concat(data.materialized or {}, " ")
	-- What the packet says apart from the brief, whose Done when names the file itself.
	local from = string.find(text, "\n## The brief\n", 1, true) or #text
	local to = string.find(text, "\n## [^#]", from + 1) or #text
	local besides = string.sub(text, 1, from) .. string.sub(text, to)
	report(
		runtime.isFile(`{at}/toolchain.txt`) and runtime.isFile(`{at}/src/.setup-mark`)
			and string.find(besides, "toolchain", 1, true) == nil and string.find(besides, "setup-mark", 1, true) == nil
			and string.find(listed, "toolchain", 1, true) == nil and string.find(listed, "setup-mark", 1, true) == nil
			and string.find(text, "The greeting is kept short.", 1, true) ~= nil,
		"the engineer's silo holds the toolchain file and the setup's output, and its packet names neither, in its text, its scope or its notes, while a note on a file it reads arrives",
		`workspace {at}; materialized: {listed}`
	)
	runtime.writeFile(`{at}/toolchain.txt`, "2.0\n")
	runtime.writeFile(`{at}/src/hello.txt`, "hello, world\n")
	workspace.makeDirs(runtime :: any, `{at}/.jig/local/run`)
	runtime.writeFile(`{at}/.jig/local/run/commits.json`, runtime.jsonEncode({ commits = { { message = "feat: say hello to the world", files = { "src/hello.txt" } } } }))
	workflow.resume({ dir = noted, closing = { by = "client" }, implementations = implementations })
	local after = workflow.read(noted)
	local feedback = table.concat(((after.checkpoint.working or {}) :: any).feedback or {}, " ")
	report(
		after.awaiting ~= nil and after.awaiting.node == "implement" and after.awaiting.attempt == 2 and string.find(feedback, "toolchain.txt", 1, true) ~= nil
			and string.gsub(runtime.readFile(`{after.checkpoint.state.worktree.dir}/toolchain.txt`), "\r", "") == "1.0\n",
		"a change to the toolchain file in the silo is refused, nothing of it reaches the worktree, and the node opens again",
		`attempt {if after.awaiting then after.awaiting.attempt else "none"}: {feedback}`
	)

	-- Fail to pass: tested directly via workNodes.preflight on inTree's worktree
	-- (whose setup has already run).
	local function runPreflight(text_: string): workflow.Result
		local parsedBrief = briefs.parse(text_)
		return workNodes.preflight({
			state = { worktree = treeView.checkpoint.state.worktree, brief = parsedBrief },
			inputs = {},
			run = { id = "preflight-test", root = inTree.root, dir = treeDir, workflow = treeView.run.workflow, pins = treeView.run.pins },
			node = { id = "preflight", kind = "deterministic", role = "maintainer" },
			tools = workflow.tools(function() end),
			handoffs = {},
		} :: any)
	end
	local unmarkedPreflight = runPreflight(briefText("maintainer", { fence(SETUP_MARK), fence(HELLO) }))
	report(
		not unmarkedPreflight.ok and string.find(unmarkedPreflight.summary, "Done when command 2 exited 1", 1, true) ~= nil
			and string.find(unmarkedPreflight.summary, HELLO, 1, true) ~= nil,
		"the same command unmarked stops the run at preflight, naming it, where marked fail-to-pass it passed",
		unmarkedPreflight.summary
	)
	local vacuousPreflight = runPreflight(briefText("maintainer", { fence(SETUP_MARK), fence("true", true) }))
	report(
		not vacuousPreflight.ok and string.find(vacuousPreflight.summary, "witnesses nothing", 1, true) ~= nil,
		"a command marked fail-to-pass that passes on the unchanged base stops the run, since it witnesses nothing",
		vacuousPreflight.summary
	)

	-- A stop, by a person at review and by a gate's failure, returns the brief.
	local answered = fixtures.new(nil)
	table.insert(made, answered)
	local answeredBefore = runtime.readFile(answered.brief)
	local answeredWf = shared.implementOnlyWorkflow(answered, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	local answeredDir = start(answered, implementations, "interactive", answeredWf)
	local reviewing = drive(answeredDir, "good", implementations)
	workflow.resume({ dir = answeredDir, answer = "stop", implementations = implementations })
	local stopped = workflow.read(answeredDir)
	local answeredBack, answeredSaid = returned(answered, answeredBefore)
	report(
		reviewing.awaiting ~= nil and reviewing.awaiting.node == "review" and visit(stopped, "record") ~= nil and answeredBack,
		"a run answered stop at review leaves its brief in queued/ byte for byte, and no record under its id",
		`{if reviewing.awaiting then reviewing.awaiting.node else reviewing.checkpoint.status}; {answeredSaid}`
	)
	local answeredCheck = briefCheck(answered)
	report(answeredCheck.ok, "jig brief check passes on it straight after", trim(answeredCheck.stdout .. answeredCheck.stderr))

	local failing = fixtures.new(nil)
	table.insert(made, failing)
	local failingBefore = runtime.readFile(failing.brief)
	local failingWf = shared.implementOnlyWorkflow(failing, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	local failed = drive(start(failing, implementations, "chained", failingWf), "outside-owns", implementations)
	local failingBack, failingSaid = returned(failing, failingBefore)
	local gate = visit(failed, "ownership")
	report(
		visit(failed, "integrate") == nil and gate ~= nil and gate.status == "failed" and failingBack,
		"a run whose ownership gate fails, answered stop by the chained policy, leaves its brief in queued/ byte for byte, and no record under its id",
		`{failed.checkpoint.status}; {if gate then gate.summary else "no ownership gate"}; {failingSaid}`
	)
	local failingCheck = briefCheck(failing)
	report(failingCheck.ok, "jig brief check passes on it straight after", trim(failingCheck.stdout .. failingCheck.stderr))

	-- Reuse inTree (already waiting on implement after setup + preflight) to test stopping.
	local _, refused = workflow.resume({ dir = treeDir, stop = true, answer = "stop", implementations = implementations })
	local ended = workflow.resume({ dir = treeDir, stop = true, implementations = implementations })
	local heldBack, heldSaid = returned(inTree, inTreeBefore)
	report(
		refused ~= nil and ended ~= nil and ended.checkpoint.status == "stopped" and (ended.checkpoint.stopped :: any).at == "implement" and heldBack,
		"a run stopped by a person while it waits on a client ends through its record, and returns its brief",
		`{if ended then ended.checkpoint.status else "refused"}; {heldSaid}`
	)
	local data2 = runtime.jsonDecode(runtime.readFile(`{treeDir}/record.json`)) :: any
	local steps: { string }, commands: { string } = {}, {}
	for _, step in data2.setup or {} do
		table.insert(steps, `{step.command}: {step.status}`)
	end
	for _, command in data2.preflight or {} do
		table.insert(commands, `{command.index} {command.expected} {command.result} in {command.workspace}`)
	end
	report(
		#steps == 2 and string.find(steps[2], "skipped", 1, true) ~= nil and table.concat(commands, "; ") == "1 passes passed in worktree; 2 passes passed in worktree; 3 fails before the change exited 1 in worktree"
			and string.find(runtime.readFile(`{treeDir}/record.md`), "## Preflight", 1, true) ~= nil,
		"the record holds each setup step and each preflight command with its result",
		`{table.concat(steps, "; ")} | {table.concat(commands, "; ")}`
	)

	-- A setup that leaves a change git shows is refused.
	local dirty = new({ setup = { { cwd = ".", run = { "sh", "-c", "printf x > stray.txt" } } }, environment = { "toolchain.txt" } }, briefText("maintainer", USUAL))
	local dirtySetup = visit(workflow.read(start(dirty, implementations)), "setup")
	report(
		dirtySetup ~= nil and dirtySetup.status == "failed" and string.find(dirtySetup.summary, "stray.txt", 1, true) ~= nil,
		"a setup that leaves a file git does not ignore stops the run, since every gate would count it as the work's",
		if dirtySetup then dirtySetup.summary else "no setup node"
	)

	-- The deprecated alias still runs, and is warned about.
	-- Reuse inTree (whose brief was returned to queued/) with oracles.setup.
	local aliasTarget = runtime.jsonDecode(runtime.readFile(`{inTree.root}/targets/example.json`)) :: any
	aliasTarget.setup = nil
	aliasTarget.oracles = { setup = SETUP, gates = { { id = "noop", cwd = ".", run = { "true" } } } }
	runtime.writeFile(`{inTree.root}/targets/example.json`, runtime.jsonEncode(aliasTarget))
	local aliasPreflight = visit(workflow.read(start(inTree, implementations)), "preflight")
	local validated = runtime.run(runtime.executable, { "run", `{ROOT}/jig.luau`, "validate", "targets/example.json" }, { cwd = inTree.root, env = { JIG_PERSON = "" } })
	report(
		aliasPreflight ~= nil and aliasPreflight.status == "passed" and validated.ok
			and string.find(validated.stdout, "warning: target.oracles.setup is deprecated: move it to target.setup", 1, true) ~= nil,
		"a target's setup under oracles.setup still runs in a run's worktree, and jig validate warns that it has moved",
		trim(validated.stdout .. validated.stderr)
	)
	local twice = runtime.jsonDecode(runtime.readFile(`{inTree.root}/targets/example.json`)) :: any
	twice.setup = SETUP
	runtime.writeFile(`{inTree.root}/targets/example.json`, runtime.jsonEncode(twice))
	local doubled = runtime.run(runtime.executable, { "run", `{ROOT}/jig.luau`, "validate", "targets/example.json" }, { cwd = inTree.root, env = { JIG_PERSON = "" } })
	report(
		not doubled.ok and string.find(doubled.stdout .. doubled.stderr, "the setup is given twice", 1, true) ~= nil,
		"a target giving its setup both ways is refused",
		trim(doubled.stdout .. doubled.stderr)
	)

	cleanup(made)
end
