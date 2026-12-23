--!strict
-- A Done when command judged no worse than the base: a fence marked
-- `no-worse` holds a command whose output ends with a count. The preflight
-- keeps the base's count, the commands gate holds the work to it whatever the
-- command exits, and a command that prints no count stops the run at
-- preflight. Plain and fail-to-pass commands keep their meaning beside it.
--
-- Run from tests/run. No harness session.

local act = require("./fixtures/pull/act")
local brief = require("@brief")
local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local runner = require("./runner")
local runtime = require("@runtime")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Fixture = fixtures.Fixture

local ROOT = fixtures.ROOT
local HELLO = 'test "$(cat src/hello.txt)" = "hello, world"'
-- Counts the lines that say "finding"; grep exits 1 when it counts none.
local COUNT = "grep -c finding src/findings.txt"
local MARK = 'printf \'%s\' "$EXAMPLE_MARK"'

local function fence(command: string, mark: string?): string
	return "```sh" .. (if mark then ` {mark}` else "") .. "\n" .. command .. "\n```"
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
		"Nothing.",
		"",
	}, "\n")
end

local function findings(count: number): string
	return string.rep("finding\n", count)
end

-- A fixture whose base holds three findings, with `text` queued.
local function fixture(text: string): Fixture
	local f = fixtures.new(nil)
	runtime.writeFile(`{f.repo}/src/findings.txt`, findings(3))
	fixtures.git(f.repo, { "add", "." })
	fixtures.git(f.repo, { "commit", "-q", "-m", "feat: add the findings" })
	runtime.writeFile(f.brief, text)
	return f
end

local WITHOUT = { "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" }

local function start(f: Fixture, implementations: workflow.Implementations): string
	local wf = `{f.base}/noworse-sprint.json`
	runtime.writeFile(
		wf,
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
		file = wf,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = f.brief },
		policy = "interactive",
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

-- The commands gate, on the run's worktree with the state its preflight left.
local function gate(f: Fixture, state: { [string]: any }): workflow.Result
	local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any
	local runId = runner.uniqueId("gate-test")
	return gates.commands({
		state = state,
		inputs = {},
		run = { id = runId, root = f.root, dir = `{f.base}/runs/{runId}`, workflow = wf, pins = {} },
		node = { id = "commands", kind = "gate" },
		tools = workflow.tools(function() end),
		handoffs = {},
	} :: any)
end

local function cleanup(fs: { Fixture })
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
end

return function(report: Report)
	local implementations = workflow.implementations()
	work.register(implementations)
	local made: { Fixture } = {}

	-- The mark parses, and is refused beside fail-to-pass.
	local usual = { fence(HELLO, "fail-to-pass"), fence(COUNT, "no-worse"), fence(MARK) }
	local parsed, issues = brief.parse(briefText(usual))
	report(
		parsed ~= nil and #parsed.noWorse == 1 and parsed.noWorse[1] == 2 and #parsed.failToPass == 1 and parsed.failToPass[1] == 1,
		"a fence marked no-worse parses beside one marked fail-to-pass and one unmarked",
		if parsed then `noWorse {table.concat(parsed.noWorse :: any, ",")}, failToPass {table.concat(parsed.failToPass :: any, ",")}` else table.concat(issues, "; ")
	)
	local _, both = brief.parse(briefText({ "```sh fail-to-pass no-worse\n" .. COUNT .. "\n```" }))
	report(
		string.find(table.concat(both, " "), "marked both fail-to-pass and no-worse", 1, true) ~= nil,
		"a fence marked both fail-to-pass and no-worse is refused",
		table.concat(both, "; ")
	)
	report(
		brief.count("3\n") == 3 and brief.count("  12  \n\n") == 12 and brief.count("errors\n7") == 7 and brief.count("7 errors") == nil and brief.count("") == nil,
		"a count is the output's last line, a whole number and nothing else",
		`{brief.count("3\n")}, {brief.count("  12  \n\n")}, {brief.count("errors\n7")}, {brief.count("7 errors")}, {brief.count("")}`
	)

	-- The preflight keeps the base's count.
	local f = fixture(briefText(usual))
	table.insert(made, f)
	local dir = start(f, implementations)
	local view = workflow.read(dir)
	local preflight = visit(view, "preflight")
	local counted = ((preflight and preflight.details or {}) :: any).commands or {}
	local state = view.checkpoint.state
	report(
		preflight ~= nil and preflight.status == "passed" and (state.baseCounts or {})["2"] == 3 and counted[2] and counted[2].count == 3
			and view.awaiting ~= nil and view.awaiting.node == "implement",
		"the preflight runs a no-worse command on the base, keeps its count, 3, in the run's state, and the run waits on its session",
		if preflight then preflight.summary else "no preflight"
	)

	-- The gate: no higher than the base passes, higher fails, naming both.
	local worktree = state.worktree.dir
	runtime.writeFile(`{worktree}/src/hello.txt`, "hello, world\n")
	local results: { [number]: workflow.Result } = {}
	for _, count in { 3, 2, 4, 0 } do
		runtime.writeFile(`{worktree}/src/findings.txt`, findings(count))
		results[count] = gate(f, state)
	end
	report(
		results[3].ok and string.find(results[3].summary, "command 2 counts 3, the base 3", 1, true) ~= nil,
		"at the base's count, 3, the commands gate passes and says both numbers",
		results[3].summary
	)
	report(
		results[2].ok and string.find(results[2].summary, "command 2 counts 2, the base 3", 1, true) ~= nil,
		"below it, at 2, the gate passes and says both numbers",
		results[2].summary
	)
	local over = table.concat(results[4].feedback or {}, " ")
	report(
		not results[4].ok and string.find(results[4].summary, "counts 4, more than the base's 3", 1, true) ~= nil and string.find(over, COUNT, 1, true) ~= nil,
		"above it, at 4, the gate fails, naming both numbers and the command",
		results[4].summary
	)
	report(
		results[0].ok and string.find(results[0].summary, "command 2 counts 0, the base 3", 1, true) ~= nil,
		"at 0 the gate passes though grep exits 1: a no-worse command is judged by its count, not its exit",
		results[0].summary
	)

	-- Plain and fail-to-pass commands, as before.
	runtime.writeFile(`{worktree}/src/findings.txt`, findings(3))
	runtime.writeFile(`{worktree}/src/hello.txt`, "hello\n")
	local plain = gate(f, state)
	report(
		not plain.ok and string.find(plain.summary, "Done when command 1 exited 1", 1, true) ~= nil,
		"the fail-to-pass command that still fails after the work fails the gate by its exit, as before",
		plain.summary
	)
	fixtures.git(worktree, { "checkout", "-q", "--", "." })

	-- Through the run: the session's work, judged at the base's count.
	for _ = 1, 10 do
		local now = workflow.read(dir)
		if not (now.checkpoint.status == "awaiting" and now.awaiting and now.awaiting.kind == "agent") then
			break
		end
		local acted = act.act(workflow.packet(dir, implementations) :: string, "good")
		workflow.resume({ dir = dir, closing = if acted.done then { by = "client", note = acted.note } else { by = "runner" }, implementations = implementations })
	end
	local driven = workflow.read(dir)
	-- The gate runs as a check of the session's node, and is kept with it.
	local commands: { ok: boolean, summary: string }? = nil
	for _, entry in driven.records do
		for _, check in (entry :: any).checks or {} do
			if check.node == "commands" then
				commands = check
			end
		end
	end
	report(
		commands ~= nil and commands.ok and string.find(commands.summary, "command 2 counts 3, the base 3", 1, true) ~= nil,
		"a run whose session leaves the count as it was passes its commands gate, and the gate's record says both numbers",
		if commands then commands.summary else `no commands gate; the run is {driven.checkpoint.status}`
	)

	-- A no-worse command that prints no count stops the run at preflight.
	local bare = fixture(briefText({ fence(HELLO, "fail-to-pass"), fence("echo none", "no-worse") }))
	table.insert(made, bare)
	local bareView = workflow.read(start(bare, implementations))
	local barePreflight = visit(bareView, "preflight")
	report(
		barePreflight ~= nil and barePreflight.status == "failed" and string.find(barePreflight.summary, "marked no-worse and its output's last line is no count", 1, true) ~= nil
			and string.find(barePreflight.summary, "echo none", 1, true) ~= nil and bareView.checkpoint.cost == 0,
		"a no-worse command that prints no count stops the run at preflight, naming the command, before any session",
		if barePreflight then barePreflight.summary else "no preflight"
	)

	-- limen brief check says how the command is judged, without running it.
	local checked = fixture(briefText(usual))
	table.insert(made, checked)
	local result = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/limen.luau`, "brief", "check", checked.brief, "--target", `{checked.root}/targets/example.json` },
		{ env = { LIMEN_PERSON = "" } }
	)
	report(
		result.ok and string.find(result.stdout, `done when 2, no worse than the base, by the count its last line prints: {COUNT}`, 1, true) ~= nil,
		"limen brief check reports a no-worse command as no worse than the base",
		(string.gsub(result.stdout .. result.stderr, "%s+$", ""))
	)

	cleanup(made)
end
