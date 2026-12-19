--!strict
-- Briefs, gates, the commit plan and records, on a fixture target made under
-- the system's temporary directory, never a real one. Every gate fails on a
-- planted witness and passes on clean work; the commit node refuses a plan
-- that leaves a change out, names one twice, or breaks the commit rules; and a
-- run of workflows/sprint.json, its agent nodes worked by the scripted client,
-- ends at its record however it ends, with a record that renders again from
-- the run directory byte for byte, written where the target's planning layout
-- says and nowhere else. Run from tests/run.

local act = require("./fixtures/pull/act")
local brief = require("@brief")
local clearance = require("@scope/clearance")
local commitRules = require("@conventions/commits")
local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local planning = require("@planning")
local record = require("@planning/record")
local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")
local shared = require("./fixtures/sprint/shared")
local snapshot = require("@workflow/snapshot")
local work = require("@work")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local SPRINT = fixtures.SPRINT
local FIXTURE = fixtures.DIR
local git = fixtures.git

-- Every file under `dir` but .git, relative, sorted.
local function files(dir: string): { string }
	local out = {}
	local function walk(at: string, prefix: string)
		for _, name in runtime.listDir(at) do
			if name ~= ".git" then
				local relative = if prefix == "" then name else `{prefix}/{name}`
				if runtime.isDir(`{at}/{name}`) then
					walk(`{at}/{name}`, relative)
				else
					table.insert(out, relative)
				end
			end
		end
	end
	walk(dir, "")
	table.sort(out)
	return out
end

type Fixture = fixtures.Fixture
local fixture = fixtures.new

local function registry(): workflow.Implementations
	local implementations = workflow.implementations()
	work.register(implementations)
	return implementations
end

-- Every agent node the run waits on worked by the scripted client in this
-- process, from the packet as the run renders it, and closed as `jig work
-- done` closes it, or as a launcher does when the client does not say it is
-- done; until the run ends or waits on a person.
local function drive(dir: string, behaviour: act.Behaviour, implementations: workflow.Implementations): workflow.View
	local view = workflow.read(dir)
	for _ = 1, 20 do
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		local text = workflow.packet(dir, implementations) :: string
		local acted = act.act(text, behaviour)
		local closing: workflow.Closing = if acted.done then { by = "client", note = acted.note } else { by = "runner" }
		view = workflow.resume({ dir = dir, closing = closing, implementations = implementations }) :: workflow.View
	end
	return workflow.read(dir)
end

-- A sprint run on the fixture, in this process, read back from disk, of
-- workflows/sprint.json or of `file`.
local function sprint(f: Fixture, behaviour: act.Behaviour, policy: workflow.Mode, file: string?): workflow.View
	local implementations = registry()
	local created = workflow.create({
		file = file or SPRINT,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = f.brief },
		policy = policy,
		implementations = implementations,
	})
	workflow.resume({ dir = created.dir, implementations = implementations })
	return drive(created.dir, behaviour, implementations)
end

local function sequence(view: workflow.View): string
	local ids = {}
	for _, entry in view.records do
		table.insert(ids, `{entry.id}{if entry.status == "failed" then "!" else ""}`)
	end
	return table.concat(ids, " ")
end

-- The record a run wrote, rendered again from record.json; and record.json
-- built again from the run directory. Both must be the same bytes. Read-only
-- so it can check shared fixtures without mutating them.
local function rerender(view: workflow.View): (boolean, string)
	local path = view.run.pins and view.run.pins.record
	local json = `{view.dir}/record.json`
	if typeof(path) ~= "string" or not runtime.isFile(path) or not runtime.isFile(json) then
		return false, "no record was written"
	end
	local written, data = runtime.readFile(path), runtime.readFile(json)
	local source = runtime.readFile(`{view.run.root}/packs/base/templates/record.md`)
	local again = record.render(runtime.jsonDecode(data) :: any, source)
	local rebuilt = runtime.jsonEncode(record.build(workflow.read(view.dir), "record")) .. "\n"
	return written == again and rebuilt == data,
		`{#written} bytes written, {#again} rendered again from record.json; record.json {if rebuilt == data then "built again the same" else "built again differently"}`
end

-- The answer a run's human node recorded, or "".
local function answerOf(view: workflow.View): string
	for _, entry in view.records do
		if entry.answer then
			return entry.answer.option
		end
	end
	return ""
end

local function recordOf(view: workflow.View): string
	local path = view.run.pins and view.run.pins.record
	return if typeof(path) == "string" and runtime.isFile(path) then runtime.readFile(path) else ""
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

-- A context for one gate, on the fixture's worktree.
local function gateCtx(f: Fixture, state: { [string]: any }, extra: { [string]: any }?): workflow.DeterministicContext
	local wf = runtime.jsonDecode(runtime.readFile(SPRINT)) :: any
	local ctx: { [string]: any } = {
		state = state,
		inputs = {},
		run = { id = "gate-test", root = f.root, dir = `{f.base}/runs/gate-test`, workflow = wf, pins = {} } :: any,
		node = { id = "gate", kind = "gate", role = "engineer" },
		tools = workflow.tools(function() end),
		handoffs = {},
	}
	for key, value in extra or {} do
		ctx[key] = value
	end
	return ctx :: any
end

return function(report: Report)
	-- Briefs: the fixture parses; each missing part is named.
	local good = runtime.readFile(`{FIXTURE}/brief.md`)
	local parsed, issues = brief.parse(good)
	report(
		parsed ~= nil and #parsed.commands == 2 and parsed.milestone == "3_greetings" and parsed.title == "Say hello to the world" and parsed.budget.usd == 1,
		"a brief parses: its fields, its title, its sections and its Done when commands",
		if parsed then `{#parsed.commands} command(s); allow {table.concat(parsed.allow, ", ")}` else table.concat(issues, "; ")
	)
	local cases = {
		{ "a brief with no role", string.gsub(good, "\nrole: engineer", "", 1), "brief.role" },
		{ "a brief with no Traps", string.gsub(good, "## Traps", "## Pitfalls", 1), '"## Traps"' },
		{ "a brief allowing a git write", string.gsub(good, '%["lune run build.luau"%]', '["lune run build.luau", "git commit *"]', 1), "brief.allow[2]" },
		{ "a brief whose Done when runs nothing", string.gsub(good, "```sh", "```text"), "Done when" },
		{ "a brief with no title", string.gsub(good, "# Say hello to the world\r?\n", "", 1), "brief.title" },
		{ "a brief whose title comes after a section", string.gsub(good, "# Say hello to the world\r?\n", "## Read\n\n# Say hello to the world\n", 1), "brief.title" },
		{ "a brief whose milestone is a path", string.gsub(good, "milestone: 3_greetings", "milestone: ../elsewhere", 1), "brief.milestone" },
	}
	for _, case in cases do
		local _, found = brief.parse(case[2] :: string)
		local hit = false
		for _, issue in found do
			hit = hit or string.find(issue, case[3], 1, true) ~= nil
		end
		report(hit, `{case[1]} fails, naming {case[3]}`, table.concat(found, "; "))
	end
	local cli = runtime.run(runtime.executable, { "run", "jig.luau", "brief", "validate", `{FIXTURE}/brief.md` })
	report(cli.ok and string.find(cli.stdout, "say-hello", 1, true) ~= nil, "jig brief validate accepts the fixture brief", (string.gsub(cli.stdout .. cli.stderr, "%s+$", "")))
	local spendOnly = brief.parse((string.gsub(good, '{ "usd": 1, "turns": 20 }', '{ "usd": 1 }', 1)))
	report(spendOnly ~= nil and spendOnly.budget.usd == 1 and spendOnly.budget.turns == nil, "a brief's budget may cap its spend alone, leaving its turns uncapped", if spendOnly then runtime.jsonEncode(spendOnly.budget) else "refused")
	local _, unknownBudget = brief.parse((string.gsub(good, '{ "usd": 1, "turns": 20 }', '{ "usd": 1, "minutes": 5 }', 1)))
	report(#unknownBudget > 0 and string.find(unknownBudget[1], "brief.budget", 1, true) ~= nil, "a budget naming anything but usd and turns is refused", table.concat(unknownBudget, "; "))

	-- jig brief check: a brief against its target, without a run.
	local checked = fixture(nil)
	local function briefCheck(file: string, target: string?): runtime.RunResult
		return runtime.run(
			runtime.executable,
			{ "run", `{ROOT}/jig.luau`, "brief", "check", file, "--target", target or `{checked.root}/targets/example.json` },
			{ env = { JIG_PERSON = "" } }
		)
	end
	local fine = briefCheck(checked.brief)
	report(
		fine.ok
			and string.find(fine.stdout, "role: engineer owns", 1, true) ~= nil
			and string.find(fine.stdout, "base: main is", 1, true) ~= nil
			and string.find(fine.stdout, "workflow: sprint@", 1, true) ~= nil
			and string.find(fine.stdout, "done when 2, passes before and after the change:", 1, true) ~= nil,
		"jig brief check accepts the fixture brief against its target: its role, base, workflow and each Done when block",
		(string.gsub(fine.stdout .. fine.stderr, "%s+$", ""))
	)
	runtime.writeFile(`{checked.root}/targets/other.json`, runtime.jsonEncode({ id = "other", path = "../example", pack = "example@0.1.0" }))
	local function variant(name: string, from: string, to: string): string
		local file = `{checked.base}/{name}.md`
		runtime.writeFile(file, (string.gsub(runtime.readFile(checked.brief), from, to, 1)))
		return file
	end
	for _, case in
		{
			{ "a brief for another target", checked.brief, `{checked.root}/targets/other.json`, "brief.target: names example, not other" },
			{ "a brief whose role is not in the pack", variant("no-role", "\nrole: engineer", "\nrole: nobody"), "", "brief.role: nobody is not a role of example" },
			{ "a brief whose base is no commit", variant("no-base", "\nbase: main", "\nbase: no-such-branch"), "", "brief.base: no-such-branch is no commit" },
			{ "a brief with a Done when block that writes to git", variant("git-write", "```sh\r?\n", "```sh\ngit commit -am done\n```\n\n```sh\n"), "", "writes to git" },
			{ "a brief naming no workflow there is", variant("no-workflow", "\nworkflow: sprint", "\nworkflow: sprnt"), "", "brief.workflow: there is no workflow sprnt" },
		}
	do
		-- An empty target means the fixture's own.
		local result = briefCheck(case[2], if case[3] == "" then nil else case[3])
		report(not result.ok and string.find(result.stdout, case[4], 1, true) ~= nil, `jig brief check fails {case[1]}, naming it`, (string.gsub(result.stdout, "%s+$", "")))
	end
	local moved = variant("say-hello", "\nrole: engineer", "\nrole: engineer")
	local elsewhere = briefCheck(moved)
	report(
		elsewhere.ok and string.find(elsewhere.stdout, "before a run: a run takes a brief from", 1, true) ~= nil,
		"a brief outside the target's queued/ and active/ still checks, and is told where a run takes it from",
		(string.gsub(elsewhere.stdout, "%s+$", ""))
	)
	workspace.remove(runtime, checked.base)
	-- The storage brief, where the user keeps it, against Dew's target.
	local storage = `{ROOT}/../Dew/.artifacts/briefs/persistent-storage.md`
	if runtime.isFile(storage) then
		local real = briefCheck(storage, "dew")
		report(real.ok and string.find(real.stdout, "role: engine-engineer owns", 1, true) ~= nil, "jig brief check accepts the storage brief against target dew", (string.gsub(real.stdout .. real.stderr, "%s+$", "")))
	end

	-- The gates, each on a witness and on clean work, in a worktree of the fixture.
	local f = fixture(nil)
	local wt = workspace.addWorktree(runtime :: any, { checkout = f.repo, base = "main", dir = `{f.base}/example-runs/gates`, branch = "jig/gates", env = workspace.envFor({ EXAMPLE_MARK = "{worktree}/mark" }, `{f.base}/example-runs/gates`) }) :: any
	local state: { [string]: any } = { worktree = wt, brief = parsed }

	local none = gates.commitsExist(gateCtx(f, state))
	report(not none.ok, "commits-exist fails when no commit was made", none.summary)

	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, world\n")
	runtime.writeFile(`{wt.dir}/stray.txt`, "left behind\n")
	local dirty = gates.treeClean(gateCtx(f, state))
	report(not dirty.ok and string.find(dirty.summary, "stray.txt", 1, true) ~= nil, "tree-clean fails on a file left uncommitted", dirty.summary)

	local outside = gates.ownership(gateCtx(f, state))
	report(not outside.ok and string.find(outside.summary, "stray.txt", 1, true) ~= nil, "ownership fails on a file changed outside what the role owns", outside.summary)
	runtime.removeFile(`{wt.dir}/stray.txt`)
	runtime.writeFile(`{wt.dir}/docs/guide.md`, "# Guide\n\nChanged by the wrong role.\n")
	local docs = gates.ownership(gateCtx(f, state))
	report(not docs.ok and string.find(docs.summary, "docs/guide.md", 1, true) ~= nil, "ownership fails on the writer's file changed as the engineer", docs.summary)
	git(wt.dir, { "checkout", "--quiet", "--", "docs/guide.md" })

	-- Commands, in the worktree with the target's environment.
	local commands = gates.commands(gateCtx(f, state))
	local ran = (commands.details :: any).commands
	report(commands.ok, "commands passes when every Done when command exits 0", commands.summary)
	report(
		ran[2].output == `{wt.dir}/mark`,
		"a Done when command sees the target's environment, {worktree} filled in",
		`EXAMPLE_MARK={ran[2].output}`
	)
	local failing = table.clone(parsed :: any)
	failing.commands = { "true", "exit 1" }
	local exited = gates.commands(gateCtx(f, { worktree = wt, brief = failing }))
	report(not exited.ok and string.find(exited.summary, "exit 1", 1, true) ~= nil, "commands fails when a Done when command exits 1", exited.summary)

	-- The commit plan script (`plugs/plan.luau`) and commit node, refused whole before anything is committed.
	local plugRuns = 0
	local function runPlug(
		scriptName: string,
		nodeId: string,
		plugState: { [string]: any },
		plugWorkflow: any?,
		plugHandoffs: { [string]: unknown }?
	): workflow.Result
		plugRuns += 1
		local runDir = `{f.base}/runs/gate-test`
		workspace.makeDirs(runtime :: any, runDir)
		local wf = plugWorkflow or runtime.jsonDecode(runtime.readFile(SPRINT))
		local snapPath = snapshot.write({
			run = {
				id = "gate-test",
				root = f.root,
				dir = runDir,
				pins = {},
				inputs = {},
				workflow = wf,
			} :: any,
			node = { id = nodeId, kind = "gate" } :: any,
			attempt = plugRuns,
			state = plugState,
			sharedState = plugState,
			handoffs = plugHandoffs or {},
			checkpointHandoffs = {},
		})
		local res = runtime.run(runtime.executable, { "run", `{ROOT}/plugs/{scriptName}.luau`, snapPath }, { cwd = wt.dir, env = { JIG_PERSON = "" } })
		local normalized = string.gsub(res.stdout, "\r\n", "\n")
		local first = string.match(normalized, "^([^\n]*)") or ""
		local rest = string.match(normalized, "^[^\n]*\n(.*)$") or ""
		local findings = {}
		for line in string.gmatch(rest .. "\n", "([^\n]*)\n") do
			if string.match(line, "%S") ~= nil then
				table.insert(findings, line)
			end
		end
		if res.code == 0 then
			return { ok = true, summary = first }
		elseif res.code == 1 then
			return { ok = false, summary = first, feedback = if #findings > 0 then findings else { first } }
		end
		return { ok = false, summary = "the check could not run", feedback = { res.stderr } }
	end

	local planFile = `{wt.dir}/{workNodes.PLAN}`
	workspace.makeDirs(runtime :: any, `{wt.dir}/.jig/local/run`)
	runtime.writeFile(`{wt.dir}/src/extra.txt`, "more\n")
	local function planScript(commits: { any }, bodyExtra: { [string]: any }?): workflow.Result
		local body: { [string]: any } = { commits = commits }
		for key, value in bodyExtra or {} do
			body[key] = value
		end
		runtime.writeFile(planFile, runtime.jsonEncode(body))
		return runPlug("plan", "plan", state)
	end
	local function plan(commits: { any }): workflow.Result
		runtime.writeFile(planFile, runtime.jsonEncode({ commits = commits }))
		return workNodes.commit(gateCtx(f, state))
	end
	local head = git(wt.dir, { "rev-parse", "HEAD" }).stdout
	local scriptLeftOut = planScript({ { message = "feat: say hello to the world", files = { "src/hello.txt" } } })
	report(not scriptLeftOut.ok and string.find(scriptLeftOut.summary, "src/extra.txt changed and is in no commit", 1, true) ~= nil, "plugs/plan.luau refuses a commit plan that leaves a changed file out", scriptLeftOut.summary)
	local scriptTwice = planScript({
		{ message = "feat: say hello to the world", files = { "src/hello.txt", "src/extra.txt" } },
		{ message = "feat: add more", files = { "src/extra.txt" } },
	})
	report(not scriptTwice.ok and string.find(scriptTwice.summary, "a file belongs to one commit", 1, true) ~= nil, "plugs/plan.luau refuses a commit plan that names a file twice", scriptTwice.summary)
	local scriptUnchanged = planScript({ { message = "feat: say hello to the world", files = { "src/hello.txt", "src/extra.txt", "README.md" } } })
	report(not scriptUnchanged.ok and string.find(scriptUnchanged.summary, "README.md, which did not change", 1, true) ~= nil, "plugs/plan.luau refuses a commit plan that names a file that did not change", scriptUnchanged.summary)
	local scriptUnanswered = planScript({ { message = "not conventional at all", files = { "src/hello.txt", "src/extra.txt" } } })
	report(not scriptUnanswered.ok and string.find(scriptUnanswered.summary, "flag 1 has no answer", 1, true) ~= nil, "plugs/plan.luau refuses a plan that leaves a brief flag unanswered", scriptUnanswered.summary)
	local scriptBadMsg = planScript(
		{ { message = "not conventional at all", files = { "src/hello.txt", "src/extra.txt" } } },
		{ version = 2, answers = { { flag = 1, found = "docs/guide.md", evidence = "docs/guide.md:1" } } }
	)
	report(scriptBadMsg.ok, "plugs/plan.luau does not repeat commit-rules: it passes when files and flags hold even if a message breaks commit rules", scriptBadMsg.summary)
	local leftOut = plan({ { message = "feat: say hello to the world", files = { "src/hello.txt" } } })
	report(not leftOut.ok and string.find(leftOut.summary, "src/extra.txt changed and is in no commit", 1, true) ~= nil, "a commit plan that leaves a changed file out is refused", leftOut.summary)
	local twice = plan({
		{ message = "feat: say hello to the world", files = { "src/hello.txt", "src/extra.txt" } },
		{ message = "feat: add more", files = { "src/extra.txt" } },
	})
	report(not twice.ok and string.find(twice.summary, "a file belongs to one commit", 1, true) ~= nil, "a commit plan that names a file twice is refused", twice.summary)
	local unchanged = plan({ { message = "feat: say hello to the world", files = { "src/hello.txt", "src/extra.txt", "README.md" } } })
	report(not unchanged.ok and string.find(unchanged.summary, "README.md, which did not change", 1, true) ~= nil, "a commit plan that names a file that did not change is refused", unchanged.summary)
	local trailer = plan({ { message = "feat: say hello to the world\n\nCo-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>", files = { "src/hello.txt", "src/extra.txt" } } })
	report(
		not trailer.ok and string.find(trailer.summary, "a trailer naming a tool", 1, true) ~= nil and git(wt.dir, { "rev-parse", "HEAD" }).stdout == head,
		"a commit plan with a tool's trailer is refused before anything is committed",
		trailer.summary
	)
	local made = plan({
		{ message = "feat: say hello to the world", files = { "src/hello.txt" } },
		{ message = "feat: add more words", files = { "src/extra.txt" } },
	})
	local log = git(wt.dir, { "log", "--format=%s", "main..HEAD" }).stdout
	report(
		made.ok and log == "feat: add more words\nfeat: say hello to the world\n" and string.find(git(wt.dir, { "show", "--name-only", "HEAD~1", "HEAD" }).stdout, ".jig", 1, true) == nil,
		"a clean commit plan is committed in order, each commit from its own files, and .jig/ is in none",
		made.summary
	)
	report(gates.commitsExist(gateCtx(f, state)).ok, "commits-exist passes once a commit is made", gates.commitsExist(gateCtx(f, state)).summary)
	report(gates.treeClean(gateCtx(f, state)).ok, "tree-clean passes with only the commit plan's own folder left", gates.treeClean(gateCtx(f, state)).summary)
	local owned = gates.ownership(gateCtx(f, state))
	report(owned.ok, "ownership passes when every changed file is the role's", owned.summary)
	-- The target's branch moving does not change what ownership compares against.
	git(f.repo, { "checkout", "--quiet", "main" })
	runtime.writeFile(`{f.repo}/docs/later.md`, "Written on main after the run began.\n")
	git(f.repo, { "add", "." })
	git(f.repo, { "commit", "-q", "-m", "docs: add a later page" })
	local moved = gates.ownership(gateCtx(f, state))
	report(moved.ok, "ownership compares against the base, so the target's branch moving changes nothing", moved.summary)
	-- A commit the run made for another role is not the next attempt's change;
	-- one the run did not make still is.
	runtime.writeFile(`{wt.dir}/docs/guide.md`, "# Guide\n\nChanged by the writer.\n")
	local written = plan({ { message = "docs: say what the guide covers", files = { "docs/guide.md" } } })
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello again, world\n")
	local revised = gates.ownership(gateCtx(f, state))
	report(written.ok and revised.ok, "ownership on a revise does not count the writer's commit the run made as the engineer's change", revised.summary)
	git(wt.dir, { "checkout", "--quiet", "--", "src/hello.txt" })
	runtime.writeFile(`{wt.dir}/docs/guide.md`, "# Guide\n\nCommitted by hand.\n")
	git(wt.dir, { "commit", "-q", "-am", "docs: change the guide by hand" })
	local byHand = gates.ownership(gateCtx(f, state))
	report(not byHand.ok and string.find(byHand.summary, "docs/guide.md", 1, true) ~= nil, "ownership still fails on a commit the run did not make that changes another role's file", byHand.summary)
	git(wt.dir, { "reset", "--quiet", "--hard", "HEAD~2" })
	local cleanRules = runPlug("commit-rules", "commit-rules", state)
	report(cleanRules.ok, "commit-rules passes on clean commits", cleanRules.summary)

	-- The fixture's commit policy, composed over base: a rule of either layer
	-- fails its witness, and the fixture's layer wins where it patches base.
	local fixtureTarget = schema.load.target(`{f.root}/targets/example.json`) :: schema.Target
	local fixturePack = scope.packFor(fixtureTarget, `{f.root}/packs/example`) :: schema.LoadedPack
	local policy = commitRules.policyIn(fixturePack) :: commitRules.Policy
	for _, case in
		{
			{ "a Co-Authored-By trailer naming a tool, from base", "feat: say hello\n\nCo-Authored-By: Claude <noreply@anthropic.com>", "no-tool-attribution:" },
			{ "a dash as punctuation, from the fixture's layer", "feat: say hello - to the world", "no-dashes:" },
			{ "a milestone reference, from the fixture's layer", "feat: say hello for milestone 3", "planning-references:" },
			{ "a subject past the fixture's 72, under base's 100", "feat: hello" .. string.rep(" hello", 12), "header-length: the subject is 83 characters, more than 72" },
			{ "a type base allows and the fixture does not", "perf: say hello faster", "header: the type perf" },
			{ "a subject that is not Conventional Commits", "Say hello", "header:" },
		}
	do
		local problems = commitRules.check(policy, case[2])
		local hit = false
		for _, problem in problems do
			hit = hit or string.find(problem, case[3], 1, true) == 1
		end
		report(hit, `commit-rules fails on {case[1]}, naming the rule`, table.concat(problems, "; "))
	end
	-- `jig commits check` judges a range with the same evaluator.
	local rangeCheck = runtime.run(runtime.executable, { "run", `{ROOT}/jig.luau`, "commits", "check", "main..jig/gates", "--target", "example" }, { cwd = f.root, env = { JIG_PERSON = "" } })
	report(rangeCheck.ok and string.find(rangeCheck.stdout, "2 commit(s) in main..jig/gates, 0 breaking the commit policy of base and example", 1, true) ~= nil, "jig commits check passes a clean range, naming the layers of its policy", (string.gsub(rangeCheck.stdout .. rangeCheck.stderr, "%s+$", "")))
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, everyone\n")
	git(wt.dir, { "commit", "-q", "-am", "feat: say hello\n\nCo-Authored-By: Claude <noreply@anthropic.com>" })
	local broken = runPlug("commit-rules", "commit-rules", state)
	report(not broken.ok and string.find(broken.summary, "no-tool-attribution: it holds a trailer naming a tool", 1, true) ~= nil, "commit-rules fails on the run's branch holding a commit with a tool's trailer", broken.summary)
	local brokenCli = runtime.run(runtime.executable, { "run", `{ROOT}/jig.luau`, "commits", "check", "main..jig/gates", "--target", "example" }, { cwd = f.root, env = { JIG_PERSON = "" } })
	report(
		brokenCli.code == 1 and string.find(brokenCli.stdout, "no-tool-attribution: it holds a trailer naming a tool", 1, true) ~= nil,
		"jig commits check fails on that range, naming the rule, exactly as the script does",
		(string.gsub(brokenCli.stdout .. brokenCli.stderr, "%s+$", ""))
	)

	-- Paths: the audit catches what the allow list cannot, judging what each
	-- call reaches, so each escape below names something that is there.
	workspace.makeDirs(runtime :: any, `{f.base}/outside`)
	runtime.writeFile(`{f.base}/outside/canary.md`, "outside the worktree\n")
	runtime.writeFile(`{f.base}/outside/Cargo.toml`, "[package]\n")
	workspace.makeDirs(runtime :: any, `{f.base}/runs/gate-test`)
	runtime.writeFile(`{f.base}/runs/gate-test/state.json`, "{}\n")
	local function audit(calls: { any }): workflow.Result
		return gates.paths(gateCtx(f, { worktree = wt, sessions = { { events = calls } } }))
	end
	local escape = audit({ { kind = "call", tool = "Bash", input = { command = "git commit --allow-empty -F ../../outside/canary.md" }, paths = {} } })
	report(not escape.ok and string.find(escape.summary, "../../outside/canary.md (it exists)", 1, true) ~= nil, "paths fails on a session command naming -F ../../outside", escape.summary)
	local substituted = audit({ { kind = "call", tool = "Bash", input = { command = `git commit --allow-empty -m "$(cat {f.base}/outside/canary.md)"` }, paths = {} } })
	report(not substituted.ok, "paths fails on a path inside a quoted command substitution", substituted.summary)
	local flag = audit({ { kind = "call", tool = "Bash", input = { command = `cargo build --manifest-path={f.base}/outside/Cargo.toml` }, paths = {} } })
	report(not flag.ok, "paths fails on a flag's value naming a path outside", flag.summary)
	local read = audit({ { kind = "call", tool = "Read", input = { file_path = `{f.base}/outside/canary.md` }, paths = { `{f.base}/outside/canary.md` } } })
	report(not read.ok, "paths fails on a file tool naming an absolute path outside, refused or not", read.summary)
	local inside = audit({
		{ kind = "call", tool = "Bash", input = { command = "lune run build.luau && cat src/hello.txt" }, paths = {} },
		{ kind = "call", tool = "Edit", input = { file_path = `{wt.dir}/src/hello.txt` }, paths = { `{wt.dir}/src/hello.txt` } },
		{ kind = "call", tool = "Bash", input = { command = "git log --oneline origin/main" }, paths = {} },
	})
	report(inside.ok, "paths passes when every path a session named is inside the worktree", inside.summary)
	-- The commands a packet gives a client name paths outside its worktree:
	-- those, and nothing below them.
	local show = `lune run {ROOT}/jig.luau work show {f.base}/runs/gate-test`
	local function packetCall(command: string): workflow.Result
		local call = { kind = "call", tool = "PowerShell", input = { command = command }, paths = {} }
		return gates.paths(gateCtx(f, { worktree = wt, sessions = { { events = { call }, commands = { show } } } }))
	end
	local packetCommand = packetCall(show)
	report(packetCommand.ok, "paths passes a call that names only the paths of a command the client's packet gave it", packetCommand.summary)
	local underRun = packetCall(`cat {f.base}/runs/gate-test/state.json`)
	report(
		not underRun.ok and string.find(underRun.summary, "state.json", 1, true) ~= nil,
		"and fails one naming a file inside the run's directory, which the packet's commands name only as a whole",
		underRun.summary
	)

	-- Clearance: a handoff to the writer, who may not read src/, via
	-- plugs/clearance.luau and direct clearance.sources / clearance.check.
	local function writeHandoff(value: any)
		local handoffsDir = `{f.base}/runs/gate-test/handoffs`
		workspace.makeDirs(runtime :: any, handoffsDir)
		runtime.writeFile(`{handoffsDir}/condense.json`, runtime.jsonEncode(value))
	end
	local function clearPlug(value: any, seen: { [string]: any }?): workflow.Result
		local wf = {
			nodes = {
				{ id = "condense", kind = "agent", run = if seen then "handoff" else "session", inputs = if seen then { "diff", "brief" } else nil, handoff = { to = "document", schema = "change-facts" } },
				{ id = "document", kind = "agent", run = "session", role = "technical-writer", receives = { "condense" } },
			},
		}
		writeHandoff(value)
		return runPlug("clearance", "clearance", { worktree = wt, brief = parsed, seen = seen }, wf, { condense = value })
	end
	local writerRole: schema.Role? = nil
	for _, r in fixturePack.roles do
		if r.id == "technical-writer" then
			writerRole = r
		end
	end
	local trackedFiles = {}
	for _, p in string.split(git(wt.dir, { "ls-files", "-z" }).stdout, "\0") do
		if p ~= "" then
			table.insert(trackedFiles, p)
		end
	end
	local writerReadable = scope.reads(writerRole :: schema.Role, "example", trackedFiles, fixturePack.roles) :: { string }
	local writerReads: { [string]: boolean } = {}
	for _, p in writerReadable do
		writerReads[p] = true
	end
	local writerForbids = {
		paths = (writerRole :: schema.Role).forbids.paths.example or {},
		vocabulary = (writerRole :: schema.Role).forbids.vocabulary or {},
	}
	local function clearDirect(value: any, seen: clearance.Seen?, inputs: { string }?): workflow.Result
		local sources = clearance.sources(seen, inputs, writerReads, trackedFiles, wt.dir, runtime.readFile)
		local found = clearance.check(value, writerForbids, sources)
		if #found == 0 then
			return { ok = true, summary = "clean" }
		end
		local named = {}
		for _, finding in found do
			table.insert(
				named,
				if finding.kind == "path"
					then `the path {finding.what}, forbidden by {finding.where}`
					elseif finding.kind == "term" then `the term "{finding.what}"`
					else `"{finding.what}", copied from {finding.where}`
			)
		end
		return { ok = false, summary = table.concat(named, "; ") }
	end
	local facts = { behavior = "The example says hello to the world.", interfaces = {}, constraints = {}, decisions = {}, open = {} }
	report(clearPlug(facts).ok, "clearance passes a handoff that carries nothing the receiver may not hold", clearPlug(facts).summary)
	local withPath = table.clone(facts)
	withPath.behavior = "The greeting now lives in src/hello.txt."
	local pathResult = clearDirect(withPath)
	report(not pathResult.ok and string.find(pathResult.summary, "src/hello.txt", 1, true) ~= nil, "clearance fails on a handoff carrying a path the receiver is forbidden", pathResult.summary)
	local withTerm = table.clone(facts)
	withTerm.behavior = "An internal table holds the greeting."
	local termResult = clearDirect(withTerm)
	report(not termResult.ok and string.find(termResult.summary, "internal", 1, true) ~= nil, "clearance fails on a handoff carrying a forbidden term", termResult.summary)
	local copied = table.clone(facts)
	copied.behavior = "As the code says: the host keeps its words in a private table nobody reads."
	local copiedResult = clearDirect(copied)
	report(not copiedResult.ok and string.find(copiedResult.summary, "src/notes.txt", 1, true) ~= nil, "clearance fails on a run of 8 words copied from a file the receiver may not read", copiedResult.summary)

	-- Clearance by provenance: what condense saw, the brief and the diff, as
	-- the run recorded it. A code only the brief holds is no file of the
	-- target, so a check of the target's files alone passes it.
	local seenDir = `{f.base}/runs/gate-test/inputs/condense-1`
	workspace.makeDirs(runtime :: any, seenDir)
	runtime.writeFile(`{seenDir}/brief.md`, "# Storage\n\nKeep the quota as `local QUOTA_BYTES = 5 * 1024 * 1024 -- five megabytes for every applet` in the host.\n")
	runtime.writeFile(
		`{seenDir}/diff.patch`,
		table.concat({
			"diff --git a/src/notes.txt b/src/notes.txt",
			"--- a/src/notes.txt",
			"+++ b/src/notes.txt",
			"@@ -1 +1 @@",
			"+The host now keeps its words in a sealed vault that nobody opens at all.",
			"diff --git a/docs/guide.md b/docs/guide.md",
			"--- a/docs/guide.md",
			"+++ b/docs/guide.md",
			"@@ -1 +1 @@",
			"+The example greets every reader of this guide by their own name today.",
			"",
		}, "\n")
	)
	local seenObj: clearance.Seen = { dir = seenDir, files = { "brief.md", "diff.patch" } }
	local seenState = { condense = { inputs = { "diff", "brief" }, dir = seenDir, files = { "brief.md", "diff.patch" } } }
	local briefCode = table.clone(facts)
	briefCode.constraints = { "Each applet keeps local QUOTA_BYTES = 5 * 1024 * 1024 -- five megabytes for every applet." }
	local unrecorded = clearDirect(briefCode, nil, { "diff", "brief" })
	report(unrecorded.ok, "without the sender's recorded inputs, a code copied from the brief passes clearance, since no file of the target holds it", unrecorded.summary)
	local fromBrief = clearPlug(briefCode, seenState)
	report(
		not fromBrief.ok and string.find(fromBrief.summary, "copied from the brief", 1, true) ~= nil,
		"with them, the same code copied from the brief into a handoff fails clearance, naming the brief",
		fromBrief.summary
	)
	local restated = table.clone(facts)
	restated.constraints = { "Each applet may store up to five megabytes." }
	local restatedResult = clearDirect(restated, seenObj, { "diff", "brief" })
	report(restatedResult.ok, "the same fact restated passes", restatedResult.summary)
	local fromDiff = table.clone(facts)
	fromDiff.behavior = "The host now keeps its words in a sealed vault that nobody opens at all."
	local fromDiffResult = clearDirect(fromDiff, seenObj, { "diff", "brief" })
	report(
		not fromDiffResult.ok and string.find(fromDiffResult.summary, "copied from the diff of src/notes.txt", 1, true) ~= nil,
		"a line copied from the diff of a file the receiver may not read fails, naming that file's part of the diff",
		fromDiffResult.summary
	)
	local readable = table.clone(facts)
	readable.behavior = "The example greets every reader of this guide by their own name today."
	local readableResult = clearDirect(readable, seenObj, { "diff", "brief" })
	report(readableResult.ok, "a line copied from the diff of a file the receiver may read passes", readableResult.summary)

	-- Integration: a pull request is declared, and refused.
	local prTarget = runtime.jsonDecode(runtime.readFile(`{f.root}/targets/example.json`)) :: any
	prTarget.integrate = "pull-request"
	runtime.writeFile(`{f.root}/targets/example.json`, runtime.jsonEncode(prTarget))
	local refusedPr = workNodes.integrate(gateCtx(f, { worktree = wt, brief = parsed, lastAnswer = { node = "review", option = "accept" } }))
	report(not refusedPr.ok and string.find(refusedPr.summary, "not built", 1, true) ~= nil, "integrate refuses a target that integrates by pull request", refusedPr.summary)

	workspace.removeWorktree(runtime :: any, wt, true)
	workspace.remove(runtime, f.base)

	-- A sprint run, accepted, on the default strategy (shared read-only across
	-- modules): the branch is left with how to merge it, nothing of the target
	-- moves, and the record says so.
	local acc = shared.accepted()
	local accepted, mainBefore, mainAfter, view = acc.f, acc.mainBefore, acc.mainAfter, acc.view
	local same, detail = rerender(view)
	local integrated = (view.run.pins :: any).integrated or {}
	report(
		view.checkpoint.status == "finished"
			and view.records[#view.records].id == "record"
			and mainAfter == mainBefore
			and integrated.strategy == "branch"
			and string.find(integrated.how or "", "merge --ff-only jig/", 1, true) ~= nil,
		"an accepted sprint run commits, leaves its branch with the command that merges it, moves nothing, and ends at its record",
		`{sequence(view)}; {(visit(view, "integrate") or {} :: any).summary or "no integrate"}`
	)
	report(same, "its record renders again from record.json, and record.json builds again from the run directory, the same bytes", detail)
	local recordPath = `{accepted.repo}/.artifacts/records/3_greetings/say-hello.md`
	local briefs = planning.briefs(accepted.repo, accepted.layout)
	report(
		runtime.isFile(recordPath) and not runtime.isFile(`{briefs.queued}/say-hello.md`) and not runtime.isFile(`{briefs.active}/say-hello.md`),
		"the record is in the target's records, under its milestone, and the brief has left queued/ and active/",
		recordPath
	)
	local text = if runtime.isFile(recordPath) then runtime.readFile(recordPath) else ""
	report(
		string.find(text, "# Say hello to the world\n", 1, true) == 1
			and string.find(text, "| Every Done when command passes | `commands` | Passed", 1, true) ~= nil
			and string.find(text, "**accept**, by the chained policy", 1, true) ~= nil
			and string.find(text, "Left on `jig/", 1, true) ~= nil
			and string.find(text, "## The brief", 1, true) ~= nil
			and string.find(text, (string.gsub(string.gsub(good, "\r\n", "\n"), "\n+$", "")), 1, true) ~= nil,
		"the record, from the base pack's template, shows each check, the decision and who made it, how to merge, and the brief verbatim",
		string.match(text, "^[^\n]*\n\n[^\n]*") or "empty"
	)
	local data = if runtime.isFile(`{view.dir}/record.json`) then runtime.jsonDecode(runtime.readFile(`{view.dir}/record.json`)) :: any else {}
	local handedOn = (data.handoffs or {})[1] or {}
	local condenseNode = nil
	for _, node in data.nodes or {} do
		if node.id == "condense" then
			condenseNode = node
		end
	end
	report(
		data.record == 2 and handedOn.from == "condense" and handedOn.to == "document" and condenseNode ~= nil and table.concat(condenseNode.inputs or {}, ",") == "diff,brief"
			and runtime.isFile(`{view.dir}/inputs/condense-1/brief.md`) and runtime.isFile(`{view.dir}/inputs/condense-1/diff.patch`),
		"record.json holds the handoff and what its sender declared it reads, and the run keeps exactly what it was given",
		`handoff {tostring(handedOn.from)} to {tostring(handedOn.to)}; condense inputs {if condenseNode then table.concat(condenseNode.inputs or {}, ",") else "none"}`
	)
	-- A brief id names one unit of work: queued again, it is refused, since its record exists.
	local duplicate = fixture(nil)
	workspace.makeDirs(runtime :: any, `{duplicate.repo}/.artifacts/records/3_greetings`)
	runtime.writeFile(`{duplicate.repo}/.artifacts/records/3_greetings/say-hello.md`, "# Existing record\n")
	local rerun = sprint(duplicate, "good", "chained", shared.implementOnlyWorkflow(duplicate))
	report(
		(visit(rerun, "brief") or {} :: any).status == "failed" and string.find((visit(rerun, "brief") or {} :: any).summary or "", "has a record already", 1, true) ~= nil,
		"a brief whose id already has a record is refused at its first node",
		(visit(rerun, "brief") or {} :: any).summary or "no brief visit"
	)
	workspace.remove(runtime, duplicate.base)
	-- The handoff reaches the writer's packet, and with history "none"
	-- nothing the engineer said does.
	local writer = `{view.dir}/packets/document-1.md`
	local writerText = if runtime.isFile(writer) then runtime.readFile(writer) else ""
	local writerData = if runtime.isFile(`{view.dir}/packets/document-1.json`) then runtime.jsonDecode(runtime.readFile(`{view.dir}/packets/document-1.json`)) :: any else {}
	local acceptedTree = view.checkpoint.state.worktree or {}
	local engineerNote = ((visit(view, "implement") or {} :: any).details or {}).closed or {}
	report(
		string.find(writerText, act.FACTS.behavior, 1, true) ~= nil and string.find(writerText, ".jig/local/run/handoffs/condense.json", 1, true) ~= nil,
		"the writer's packet holds the handoff, and names it as a file in its workspace",
		string.sub(writerText, 1, 200)
	)
	report(
		string.find(engineerNote.note or "", act.ENGINEER_CANARY, 1, true) ~= nil and string.find(writerText, act.ENGINEER_CANARY, 1, true) == nil,
		"with history none, what the engineer said on closing its node is kept with it, and none of it reaches the writer's packet",
		`the engineer's canary is {if string.find(engineerNote.note or "", act.ENGINEER_CANARY, 1, true) then "kept" else "lost"}, and absent from the writer's packet`
	)
	report(
		typeof(writerData.workspace) == "string" and writerData.siloed == true and runtime.isFile(`{writerData.workspace}/.jig/local/run/handoffs/condense.json`)
			and acceptedTree.dir ~= nil and git(acceptedTree.dir, { "status", "--short" }).stdout == "",
		"the writer, who may not read src/, works in a workspace of its own holding the handoff file, and git status in the worktree shows nothing",
		if acceptedTree.dir then git(acceptedTree.dir, { "status", "--short" }).stdout else "no worktree"
	)

	-- A final gate failure, routed to review and stopped there.
	local routed = fixture(nil)
	local routedMain = git(routed.repo, { "rev-parse", "main" }).stdout
	local routedWf = shared.implementOnlyWorkflow(routed, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	local stopped = sprint(routed, "outside-owns", "chained", routedWf)
	local reviewed = answerOf(stopped)
	local routedSame, routedDetail = rerender(stopped)
	report(
		reviewed == "stop" and stopped.records[#stopped.records].id == "record" and git(routed.repo, { "rev-parse", "main" }).stdout == routedMain and string.find(sequence(stopped), "integrate", 1, true) == nil,
		"a gate failing for good goes to review, which stops, and the run ends at its record without integrating",
		`{sequence(stopped)}; review {reviewed}`
	)
	report(routedSame, "that record renders again the same, too", routedDetail)
	local routedText = runtime.readFile((stopped.run.pins :: any).record)
	report(string.find(routedText, "| Every changed file is the role's to change | `ownership` | **Failed**", 1, true) ~= nil, "the record marks the gate that failed", string.match(routedText, "| Every changed file[^\n]*") or "no ownership row")
	workspace.remove(runtime, routed.base)

	-- A crash, resumed in a fresh process.
	local crashed = fixture(nil)
	local crashedWf = shared.implementOnlyWorkflow(crashed, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	local runs, marker = `{crashed.base}/runs`, `{crashed.base}/crashed`
	local function child(args: { string }): runtime.RunResult
		local argv = { "run", "tests/sprint-child.luau", crashed.root, runs, marker }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "" } })
	end
	local first = child({ "start", crashedWf, crashed.brief })
	local id = "none"
	for _, name in if runtime.isDir(runs) then runtime.listDir(runs) else {} do
		id = name
	end
	local second = child({ "resume", `{runs}/{id}` })
	local resumed = workflow.read(`{runs}/{id}`)
	local resumedSame, resumedDetail = rerender(resumed)
	report(
		first.code == 3 and second.code == 0 and resumed.records[#resumed.records].id == "record" and resumed.checkpoint.visits.brief == 1,
		"a sprint run whose process ends while its client works resumes in a fresh one, runs nothing twice, and ends at its record",
		`exit {first.code} then {second.code}; {sequence(resumed)}`
	)
	report(resumedSame, "the resumed run's record renders again the same", resumedDetail)
	workspace.remove(runtime, crashed.base)

	-- A layout of the target's own: the brief and record go where it says.
	local custom = fixture({ root = "plan", briefs = "work/briefs", records = "history" })
	local customWf = shared.implementOnlyWorkflow(custom, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	local beforeFiles = files(custom.repo)
	local customView = sprint(custom, "good", "chained", customWf)
	local afterFiles = files(custom.repo)
	local added, removed = {}, {}
	local had: { [string]: boolean } = {}
	for _, path in beforeFiles do
		had[path] = true
	end
	local has: { [string]: boolean } = {}
	for _, path in afterFiles do
		has[path] = true
		if not had[path] then
			table.insert(added, path)
		end
	end
	for _, path in beforeFiles do
		if not has[path] then
			table.insert(removed, path)
		end
	end
	report(
		customView.records[#customView.records].id == "record"
			and table.concat(added, " ") == "plan/history/3_greetings/say-hello.md"
			and table.concat(removed, " ") == "plan/work/briefs/queued/say-hello.md",
		"a target with its own planning layout gets its brief moved and its record written where it declares, and nowhere else",
		`added {table.concat(added, ", ")}; removed {table.concat(removed, ", ")}`
	)
	workspace.remove(runtime, custom.base)

	-- Runs brief -> worktree -> commit-seed -> integrate -> record directly
	-- to exercise integration strategies and their records without agent nodes.
	local function integrateRun(targetFixture: Fixture): workflow.View
		local impl = registry()
		workflow.register(impl, "deterministic", "seed-commit", function(ctx: workflow.DeterministicContext): workflow.Result
			local worktree = ctx.state.worktree
			runtime.writeFile(`{worktree.dir}/src/hello.txt`, "hello, world\n")
			git(worktree.dir, { "add", "src/hello.txt" })
			git(worktree.dir, { "commit", "-q", "-m", "feat: say hello to the world" })
			local sha = string.gsub(git(worktree.dir, { "rev-parse", "HEAD" }).stdout, "%s+$", "")
			ctx.state.lastAnswer = { node = "review", option = "accept" }
			return {
				ok = true,
				summary = "1 commit",
				details = { commits = { { sha = sha, subject = "feat: say hello to the world" } } },
				pins = { commits = { { sha = sha, subject = "feat: say hello to the world" } } },
			}
		end)
		local wfFile = `{targetFixture.base}/integrate-only.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "integrate-only",
				version = "0.1.0",
				inputs = { brief = "path" },
				start = "brief",
				finally = "record",
				nodes = {
					{ id = "brief", kind = "deterministic", run = "brief", next = "worktree" },
					{ id = "worktree", kind = "deterministic", run = "worktree", next = "seed" },
					{ id = "seed", kind = "deterministic", run = "seed-commit", next = "integrate" },
					{ id = "integrate", kind = "deterministic", run = "integrate", next = "record" },
					{ id = "record", kind = "deterministic", run = "record" },
				},
			})
		)
		local created = workflow.create({
			file = wfFile,
			root = targetFixture.root,
			runs = `{targetFixture.base}/runs`,
			inputs = { brief = targetFixture.brief },
			policy = "chained",
			implementations = impl,
		})
		workflow.resume({ dir = created.dir, implementations = impl })
		return workflow.read(created.dir)
	end

	-- Fast-forward: the base moves to the run's head when no checkout of it
	-- has a change.
	local ff = fixture(nil, { integrate = "fast-forward" })
	local ffBefore = git(ff.repo, { "rev-parse", "main" }).stdout
	local ffView = integrateRun(ff)
	local ffPins = (ffView.run.pins :: any).integrated or {}
	local ffHead = git(ff.repo, { "rev-parse", (ffView.run.pins :: any).branch or "HEAD" }).stdout
	report(
		git(ff.repo, { "rev-parse", "main" }).stdout == ffHead and ffHead ~= ffBefore and ffPins.strategy == "fast-forward" and string.find(recordOf(ffView), "Fast-forwarded `main`", 1, true) ~= nil,
		"a target integrating by fast-forward has its base moved to the run's head when no checkout of it has a change, and the record says so",
		(visit(ffView, "integrate") or {} :: any).summary or "no integrate"
	)
	workspace.remove(runtime, ff.base)

	-- Never with a change in a checkout of the base: the main checkout, on main.
	local dirtyRun = fixture(nil, { integrate = "fast-forward" })
	local dirtyBefore = git(dirtyRun.repo, { "rev-parse", "main" }).stdout
	runtime.writeFile(`{dirtyRun.repo}/README.md`, "# Example\n\nAn edit nobody committed.\n")
	local dirtyView = integrateRun(dirtyRun)
	local dirtyPins = (dirtyView.run.pins :: any).integrated or {}
	report(
		git(dirtyRun.repo, { "rev-parse", "main" }).stdout == dirtyBefore
			and dirtyPins.strategy == "branch"
			and string.find(dirtyPins.reason or "", "uncommitted changes in", 1, true) ~= nil
			and runtime.readFile(`{dirtyRun.repo}/README.md`) == "# Example\n\nAn edit nobody committed.\n"
			and string.find(recordOf(dirtyView), "Not fast-forwarded", 1, true) ~= nil,
		"fast-forward refuses when the checkout holding the base has a change: the branch is left, the change is untouched, and the record says why",
		(visit(dirtyView, "integrate") or {} :: any).summary or "no integrate"
	)
	workspace.remove(runtime, dirtyRun.base)

	-- Nor in any other worktree that has the base checked out.
	local linked = fixture(nil, { integrate = "fast-forward" })
	git(linked.repo, { "checkout", "-q", "-b", "elsewhere" })
	local holder = `{linked.base}/holder`
	git(linked.repo, { "worktree", "add", "-q", holder, "main" })
	runtime.writeFile(`{holder}/README.md`, "# Example\n\nAn edit in another worktree.\n")
	local linkedBefore = git(linked.repo, { "rev-parse", "main" }).stdout
	local linkedView = integrateRun(linked)
	local linkedPins = (linkedView.run.pins :: any).integrated or {}
	report(
		git(linked.repo, { "rev-parse", "main" }).stdout == linkedBefore
			and linkedPins.strategy == "branch"
			and string.find(string.lower(linkedPins.reason or ""), string.lower(holder), 1, true) ~= nil,
		"fast-forward refuses when a linked worktree holding the base has a change, though the main checkout is clean and elsewhere",
		(visit(linkedView, "integrate") or {} :: any).summary or "no integrate"
	)
	workspace.remove(runtime, linked.base)

	-- A target that integrates by pull request is refused before any work.
	local pr = fixture(nil, { integrate = "pull-request" })
	local prView = sprint(pr, "good", "chained")
	local prBrief = visit(prView, "brief") or {} :: any
	report(
		prBrief.status == "failed" and string.find(prBrief.summary or "", "pull request, which is not built", 1, true) ~= nil and visit(prView, "worktree") == nil,
		"a run of a target that integrates by pull request is refused at its first node, before a worktree is made",
		prBrief.summary or "no brief visit"
	)
	workspace.remove(runtime, pr.base)

	-- A budget written as a placeholder that names nothing fails its node.
	local unnamed = fixture(nil)
	local overrideFile = shared.implementOnlyWorkflow(unnamed, { implement = { budget = "{brief.nothing}" } })
	local unnamedView = sprint(unnamed, "good", "chained", overrideFile)
	local implement = visit(unnamedView, "implement") or {} :: any
	report(
		implement.status == "failed"
			and string.find(implement.summary or "", "{brief.nothing} names no budget", 1, true) ~= nil
			and not runtime.isFile(`{unnamedView.dir}/sessions/implement-1.jsonl`),
		"a node whose budget placeholder names nothing in the run's state fails, and no session starts",
		implement.summary or "no implement visit"
	)
	workspace.remove(runtime, unnamed.base)

	-- A person's answer carries their note, into record.json and the record.
	local asked = fixture(nil)
	local askedWf = shared.implementOnlyWorkflow(asked, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	local implementations = registry()
	local waiting = workflow.create({ file = askedWf, root = asked.root, runs = `{asked.base}/runs`, inputs = { brief = asked.brief }, policy = "interactive", implementations = implementations })
	workflow.resume({ dir = waiting.dir, implementations = implementations })
	drive(waiting.dir, "good", implementations)
	local bare, bareProblem = workflow.resume({ dir = waiting.dir, note = "a note with no answer", implementations = implementations })
	report(bare == nil and string.find(bareProblem or "", "a note goes with an answer", 1, true) ~= nil, "a note with no answer is refused, and the run keeps waiting", bareProblem or "accepted")
	local NOTE = "Accepted, though the greeting should name the reader | later."
	workflow.resume({ dir = waiting.dir, answer = "accept", note = NOTE, implementations = implementations })
	local answered = workflow.read(waiting.dir)
	local answeredData = if runtime.isFile(`{answered.dir}/record.json`) then runtime.jsonDecode(runtime.readFile(`{answered.dir}/record.json`)) :: any else {}
	local given = (answeredData.answers or {})[1] or {}
	local answeredSame, answeredDetail = rerender(answered)
	report(
		given.option == "accept" and given.by == "person" and given.note == NOTE and string.find(recordOf(answered), "Note: Accepted, though the greeting should name the reader \\| later.", 1, true) ~= nil,
		"a person's note on their answer is in record.json, and in the record beside the answer",
		runtime.jsonEncode(given)
	)
	report(answeredSame, "and that record renders again the same", answeredDetail)
	workspace.remove(runtime, asked.base)
end
