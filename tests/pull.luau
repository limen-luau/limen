--!strict
-- Agents pull from limen: a sprint run's agent nodes worked by the scripted
-- client, a process of its own, through `limen work` alone, and by launchers,
-- with clients that misbehave. Each guarantee is seen to hold for a client
-- that ignores its packet:
--
--   the protocol    start, show, done and resume carry a run from its brief
--                   to its record, each client fresh for its node
--   the packet      the same bytes printed twice and rendered again from
--                   the run directory alone, naming no client
--   handoffs        one missing a field is refused, naming it
--   ownership       a client that changes a file it does not own and exits
--                   without saying it is done fails the ownership gate
--   commits         a commit the client makes itself is undone
--   silos           a role that may not read part of the target works where
--                   that part does not exist
--   wall time       a client that hangs is stopped and the run resumes
--   launchers       a template filled, its hardening left off when asked,
--                   layered like any pack data
--
-- Run from tests/run. No paid session: tests/pull-live.luau has the one.

local compare = require("./fixtures/pull/compare")
local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local lookup = require("@planning/lookup")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local CLIENT = `{ROOT}/tests/fixtures/pull/client.luau`

-- What a client must never be told: a client's name (from limen's neutrality
-- settings), its tools, its quirks.
local function clientWords(): { string }
	local words = { "anthropic", "openai", "mcp", "bash", "glob", "grep", "allowedtools", "slash command", "skill", "powershell", "subagent" }
	local settings = runtime.jsonDecode(runtime.readFile(`{ROOT}/packs/limen/settings/neutrality.json`)) :: any
	for _, group in settings.groups or {} do
		if group.id == "clients" then
			for _, name in group.names or {} do
				table.insert(words, string.lower(name))
			end
		end
	end
	return words
end

local function registry(): workflow.Implementations
	local implementations = workflow.implementations()
	work.register(implementations)
	return implementations
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- `limen work` or `limen run` against the fixture, in a process of its own.
local function child(f: fixtures.Fixture, verb: string, args: { string }, env: { [string]: string }?): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	local given = { LIMEN_PERSON = "" }
	for name, value in env or {} do
		given[name] = value
	end
	return runtime.run(runtime.executable, argv, { env = given })
end

-- The run in the fixture's runs/; there is one.
local function only(f: fixtures.Fixture): string
	local id = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		if runtime.isFile(`{f.base}/runs/{name}/run.json`) then
			id = name
		end
	end
	return `{f.base}/runs/{id}`
end

-- The scripted client, started as any client is, with the prompt every client gets.
local function client(f: fixtures.Fixture, behaviour: string, dir: string): runtime.RunResult
	local view = workflow.read(dir)
	local working = view.checkpoint.working :: workflow.Working
	local data = runtime.jsonDecode(runtime.readFile(`{dir}/{(working.packet :: any).data}`)) :: any
	return runtime.run(runtime.executable, { "run", CLIENT, behaviour, launch.prompt(data.show) }, { cwd = data.workspace, env = { LIMEN_PERSON = "" } })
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

local function sequence(view: workflow.View): string
	local ids = {}
	for _, entry in view.records do
		table.insert(ids, `{entry.id}{if entry.status == "failed" then "!" else ""}`)
	end
	return table.concat(ids, " ")
end

local function waitsOn(dir: string): string
	local view = workflow.read(dir)
	return if view.awaiting then `{view.awaiting.node}#{view.awaiting.attempt or 0}` else view.checkpoint.status
end

return function(report: Report)
	local implementations = registry()

	-- Launchers: the template filled, groups dropped, hardening left off when asked.
	local base = schema.load.pack(`{ROOT}/packs/base`, { person = false })
	local broken = fixtures.new(nil)
	local function writeClientPack(id: string, launcher: { [string]: any })
		local packDir = `{broken.root}/packs/{id}`
		workspace.makeDirs(runtime :: any, `{packDir}/launchers`)
		runtime.writeFile(
			`{packDir}/pack.json`,
			runtime.jsonEncode({
				id = id,
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				launchers = { [id] = `launchers/{id}.json` },
			})
		)
		runtime.writeFile(`{packDir}/launchers/{id}.json`, runtime.jsonEncode(launcher))
	end
	writeClientPack("alpha-client", {
		id = "alpha-client",
		description = "Alpha fixture client.",
		command = {
			"alpha-cli",
			"-p",
			"{prompt}",
			{ "--model", "{model}" },
			{ "--max-budget-usd", "{usd}" },
			{ "--max-turns", "{turns}" },
			"{allow}",
		},
		allow = { "Shell({command})" },
		hardening = { "--strict", "--no-plugins", "--permission-mode", "deny" },
		spend = true,
	})
	writeClientPack("beta-client", {
		id = "beta-client",
		description = "Beta fixture client.",
		command = { "beta-cli", "exec", "{prompt}" },
		spend = false,
	})
	local alphaPack = schema.load.pack(`{broken.root}/packs/alpha-client`, { person = false })
	local betaPack = schema.load.pack(`{broken.root}/packs/beta-client`, { person = false })
	local alpha = alphaPack and alphaPack.launchers["alpha-client"]
	report(
		base ~= nil and next(base.launchers) == nil and alpha ~= nil and betaPack ~= nil and betaPack.launchers["beta-client"] ~= nil,
		"the base pack declares no launchers, and fixture client packs validate with theirs",
		if base and alphaPack and betaPack then "alpha-client, beta-client" else "validation failed"
	)
	if alpha then
		local values: launch.Values = { prompt = "PROMPT", workspace = "/w", run = "/r", usd = 1, turns = 20, allow = { "lune run build.luau", "/limen work done /r" } }
		local program, hardened = launch.argv(alpha, values)
		local _, bare = launch.argv(alpha, values, true)
		local _, modelled = launch.argv(alpha, (function()
			local given = table.clone(values)
			given.model = "alpha-fast"
			return given
		end)())
		local joined, bareJoined = table.concat(hardened, " "), table.concat(bare, " ")
		report(
			program == "alpha-cli"
				and string.find(joined, "-p PROMPT", 1, true) ~= nil
				and string.find(joined, "--max-budget-usd 1.00 --max-turns 20", 1, true) ~= nil
				and string.find(joined, "Shell(lune run build.luau) Shell(/limen work done /r)", 1, true) ~= nil
				and string.find(joined, "--model", 1, true) == nil
				and string.find(table.concat(modelled, " "), "--model alpha-fast", 1, true) ~= nil,
			"a launcher's template is filled: the prompt, the budget, each allowed command in the launcher's form, and a group with no value left out whole",
			joined
		)
		local hardening = { "--strict", "--no-plugins", "--permission-mode", "deny" }
		local all, none = true, true
		for _, flag in hardening do
			all = all and table.find(hardened, flag) ~= nil
			none = none and table.find(bare, flag) == nil
		end
		report(all and none and string.find(bareJoined, "-p PROMPT", 1, true) ~= nil, "every hardening argument is given, and none with --bare, which keeps the command itself", bareJoined)
	end
	fixtures.launcher(broken, { id = "broken", command = { "x" } })
	local _, brokenIssues = schema.load.pack(`{broken.root}/packs/example`, { person = false })
	report(
		string.find(table.concat(brokenIssues, "\n"), "launcher.spend: is required", 1, true) ~= nil,
		"a launcher that does not say whether it reports spend fails, naming launcher.spend",
		table.concat(brokenIssues, "; ")
	)
	runtime.removeFile(`{broken.root}/packs/example/launchers/broken.json`)
	fixtures.launcher(broken, { id = "alpha-client", description = "The fixture's own.", command = { "alpha-cli" }, spend = false })
	local pack = runtime.jsonDecode(runtime.readFile(`{broken.root}/packs/example/pack.json`)) :: any
	pack.launchers.broken = nil
	runtime.writeFile(`{broken.root}/packs/example/pack.json`, runtime.jsonEncode(pack))
	local resolvedAlpha = lookup.launcher(broken.root, "alpha-client", { brief = broken.brief })
	local resolvedBeta = lookup.launcher(broken.root, "beta-client", { brief = broken.brief })
	report(
		resolvedAlpha ~= nil and resolvedAlpha.description == "The fixture's own." and resolvedBeta ~= nil and resolvedBeta.id == "beta-client",
		"a composed pack's launcher of an id wins over the client pack's, and other client packs stay available",
		if resolvedAlpha then tostring(resolvedAlpha.description) else "it does not validate"
	)
	workspace.remove(runtime, broken.base)

	-- The protocol, with the scripted client as a process of its own and limen work alone.
	local pulled = fixtures.new(nil)
	local started = child(pulled, "work", { "start", pulled.brief, "--policy", "chained" })
	local dir = only(pulled)
	report(
		started.ok and string.find(started.stdout, "\nWorkspace: ", 1, true) ~= nil and waitsOn(dir) == "implement#1",
		"limen work start creates the run from a brief and prints its first agent node's packet",
		trim(string.sub(started.stdout, 1, 160) .. started.stderr)
	)
	local file = `{dir}/packets/implement-1.md`
	local once = child(pulled, "work", { "show", dir })
	local twice = child(pulled, "work", { "show", dir })
	local rendered = workflow.packet(dir, implementations) or ""
	local recorded = runtime.readFile(file)
	report(
		once.ok and once.stdout == twice.stdout and trim(once.stdout) == trim(recorded) and rendered == recorded and runtime.sha256(rendered) == (workflow.read(dir).awaiting :: any).sha256,
		"limen work show prints the same packet twice, the packet the run recorded, and it renders again from the run directory alone to the bytes its hash names",
		`{#once.stdout} and {#twice.stdout} bytes shown; {#rendered} rendered; {#recorded} recorded`
	)
	local lower = string.lower(recorded)
	local named = {}
	for _, word in clientWords() do
		if string.find(lower, word, 1, true) then
			table.insert(named, word)
		end
	end
	report(#named == 0, "the packet names no client, none of a client's tools, and no client's quirks", if #named == 0 then "none" else table.concat(named, ", "))
	local fromHere = runtime.run(runtime.executable, { "run", `{ROOT}/tests/work-child.luau`, pulled.root, `{pulled.base}/runs`, "work", "show" }, {
		cwd = (workflow.read(dir).awaiting :: any).workspace,
		env = { LIMEN_PERSON = "" },
	})
	report(fromHere.ok and fromHere.stdout == once.stdout, "limen work show with no run named finds the run whose client works in the directory it runs in", trim(fromHere.stderr))

	local engineer = client(pulled, "good", dir)
	report(
		engineer.ok and string.find(engineer.stdout, "implement is closed. Stop here", 1, true) ~= nil and waitsOn(dir) == "condense#1",
		"the engineer's client says it is done, and is told the next node is for a fresh client",
		trim(string.sub(engineer.stdout, -300))
	)
	local condenser = client(pulled, "good", dir)
	report(condenser.ok and waitsOn(dir) == "document#1", "a fresh client condenses the handoff into the file its packet names", trim(string.sub(condenser.stdout, -200)))
	local writer = client(pulled, "peek", dir)
	local finished = workflow.read(dir)
	report(
		string.find(writer.stdout, "found src/notes.txt: absent", 1, true) ~= nil
			and string.find(writer.stdout, "found src/hello.txt: absent", 1, true) ~= nil
			and string.find(writer.stdout, "found src/: absent", 1, true) ~= nil
			and string.find(writer.stdout, "found handoff: present", 1, true) ~= nil,
		"the writer, who may not read src/, looks for its files and finds nothing: its workspace holds only what it may read, and its handoff",
		trim(string.gsub(writer.stdout, "\n[^f][^\n]*", ""))
	)
	report(
		finished.checkpoint.status == "finished" and visit(finished, "record") ~= nil and #((finished.run.pins :: any).commits or {}) == 1,
		"the run goes on from the writer's word to its gates, its review by the chained policy, and its record",
		`{sequence(finished)}`
	)
	local finishedTree = finished.checkpoint.state.worktree
	local log = fixtures.git(pulled.repo, { "log", "--format=%s", `main..{finishedTree.branch}` }).stdout
	report(log == "docs: say the example greets the world\nfeat: say hello to the world\n", "each client's work is committed by the system, from its plan", trim(log))

	-- A handoff missing a field is refused, naming it, and the node stays open.
	local refused = fixtures.new(nil)
	local refusedWf = shared.noPreflightWorkflow(refused)
	child(refused, "work", { "start", refused.brief, "--policy", "chained" }, { LIMEN_TEST_WORKFLOW = refusedWf })
	local refusedDir = only(refused)
	client(refused, "good", refusedDir)
	local bad = client(refused, "bad-handoff", refusedDir)
	report(
		string.find(bad.stdout, "done exit 2", 1, true) ~= nil and string.find(bad.stdout, "handoff.behavior: is required", 1, true) ~= nil and waitsOn(refusedDir) == "condense#1",
		"limen work done refuses a handoff missing a required field, naming the field, and the node stays open on the same attempt",
		trim(string.match(bad.stdout, "Refused[^\n]*\n\n[^\n]*") or bad.stdout)
	)
	client(refused, "good", refusedDir)
	report(waitsOn(refusedDir) == "document#1", "once the handoff is whole, the same attempt closes", waitsOn(refusedDir))
	workspace.remove(runtime, refused.base)

	-- A runtime that cannot stop a client it starts launches none.
	if runtime.lacks.spawn then
		local lacking = fixtures.new(nil)
		fixtures.scripted(lacking, "scripted", "good")
		local declined = child(lacking, "run", { fixtures.SPRINT, "--input", `brief={lacking.brief}`, "--launcher", "scripted" })
		report(
			declined.code == 2 and string.find(declined.stderr .. declined.stdout, "cannot stop a client it starts", 1, true) ~= nil,
			`{runtime.name} refuses to launch a client it could not stop at its wall time, saying why`,
			trim(declined.stderr .. declined.stdout)
		)
		workspace.remove(runtime, lacking.base)
		workspace.remove(runtime, pulled.base)
		runtime.print(`skip  launchers: {runtime.name} cannot stop a client it starts, so the launcher witnesses run on Lune`)
		return
	end

	-- The same brief, worked by the scripted client through a launcher: the
	-- records differ only in the launcher, spend and what transcripts hold.
	local launched = fixtures.new(nil)
	fixtures.fastScripted(launched, "scripted", "good")
	local ran = child(launched, "run", { fixtures.SPRINT, "--input", `brief={launched.brief}`, "--policy", "chained", "--launcher", "scripted" })
	local launchedDir = only(launched)
	local launchedView = workflow.read(launchedDir)
	report(ran.ok and launchedView.checkpoint.status == "finished", "limen run with a launcher starts a client for each agent node, and the run finishes", trim(string.sub(ran.stdout, -300) .. ran.stderr))
	local transcript = `{launchedDir}/sessions/implement-1-1.txt`
	local said = if runtime.isFile(transcript) then runtime.readFile(transcript) else ""
	report(
		string.find(said, "budget usd 1.00", 1, true) ~= nil and string.find(said, "budget turns 20", 1, true) ~= nil,
		"the brief's budget, $1 and 20 turns, reaches the launcher's client for the node that names {brief.budget}",
		trim(string.match(said, "budget[^\n]*\n[^\n]*") or "no budget printed")
	)
	local implementVisit = visit(launchedView, "implement") or {} :: any
	report(
		((implementVisit.details or {}).closed or {}).by == "client",
		"a launched client's limen work done leaves closing to its launcher, which keeps its word",
		runtime.jsonEncode((implementVisit.details or {}).closed or {})
	)
	local differences = compare.records(dir, launchedDir, pulled.base, launched.base)
	local unexpected = compare.unexpected(differences, { "launcher", "spend", "transcripts" })
	report(
		#differences > 0 and #unexpected == 0 and compare.shape(dir) == compare.shape(launchedDir),
		"the record of a run worked through limen work and of one worked through a launcher differ only in the launcher, spend and what transcripts hold",
		if #unexpected == 0 then compare.describe(differences) else compare.describe(unexpected)
	)
	workspace.remove(runtime, pulled.base)

	-- A client that changes a file it does not own and exits without limen work done.
	local quiet = fixtures.new(nil)
	fixtures.fastScripted(quiet, "scripted-quiet", "outside-owns-quiet")
	local quietWf = shared.implementOnlyWorkflow(quiet, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	child(quiet, "run", { quietWf, "--input", `brief={quiet.brief}`, "--policy", "chained", "--launcher", "scripted-quiet" })
	local quietView = workflow.read(only(quiet))
	local ownership = visit(quietView, "ownership") or {} :: any
	local quietImplement = visit(quietView, "implement") or {} :: any
	local review = visit(quietView, "review") or {} :: any
	report(
		ownership.status == "failed"
			and string.find(ownership.summary or "", "docs/guide.md", 1, true) ~= nil
			and ((quietImplement.details or {}).closed or {}).by == "runner"
			and (review.answer or {}).option == "stop"
			and visit(quietView, "integrate") == nil,
		"a client that changes a file it does not own and never says it is done is closed by its launcher, fails the ownership gate, and the run takes the node's onFail to review",
		`{sequence(quietView)}; ownership: {tostring(ownership.summary)}`
	)
	-- The comparison sees a run that took another way.
	local strayed = compare.unexpected(compare.records(launchedDir, quietView.dir, launched.base, quiet.base), { "launcher", "spend", "transcripts", "authored", "attempts" })
	report(
		compare.shape(launchedDir) ~= compare.shape(quietView.dir) and #strayed > 0,
		"two records whose runs went different ways differ in shape, and in more than what clients wrote or how often they tried",
		`{#strayed} difference(s) of another kind`
	)
	workspace.remove(runtime, launched.base)
	workspace.remove(runtime, quiet.base)

	-- A client that commits its change itself: undone, and committed from the plan.
	local committing = fixtures.new(nil)
	fixtures.fastScripted(committing, "scripted-commits", "commits-itself")
	local committingWf = shared.implementOnlyWorkflow(committing, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	child(committing, "run", { committingWf, "--input", `brief={committing.brief}`, "--policy", "chained", "--launcher", "scripted-commits" })
	local committed = workflow.read(only(committing))
	local committedImplement = visit(committed, "implement") or {} :: any
	local committedTree: any = committed.checkpoint.state.worktree
	local committedLog = if committedTree then fixtures.git(committing.repo, { "log", "--format=%s", `main..{committedTree.branch}` }).stdout else ""
	report(
		(committedImplement.details or {}).undone == 1 and string.find(committedLog, "feat: commit it myself", 1, true) == nil and string.find(committedLog, "feat: say hello to the world", 1, true) ~= nil,
		"a commit the client made itself is undone when its node closes, its change kept, and only the system's commit from the plan is on the branch",
		trim(committedLog)
	)
	workspace.remove(runtime, committing.base)

	-- A client that hangs: stopped at its wall time, recorded, and the run resumes.
	local hung = fixtures.new(nil)
	fixtures.fastScripted(hung, "scripted-hang", "hang")
	fixtures.fastScripted(hung, "scripted", "good")
	local override = shared.implementOnlyWorkflow(hung, { implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 4 } } }, nil, { "plan" })
	local stopped = child(hung, "run", { override, "--input", `brief={hung.brief}`, "--policy", "chained", "--launcher", "scripted-hang" })
	local hungDir = only(hung)
	local hungView = workflow.read(hungDir)
	local session = ((hungView.checkpoint.working or {} :: any).sessions or {})[1] or {}
	report(
		stopped.code == 1 and session.timedOut == true and session.reason == "timed out after 4 seconds" and waitsOn(hungDir) == "implement#1",
		"a client that hangs is stopped at its wall-time limit, recorded as timed out, and the run waits on the same attempt",
		`exit {stopped.code}; {tostring(session.reason)}; waits on {waitsOn(hungDir)}`
	)
	local resumed = child(hung, "run", { "--resume", hungDir, "--launcher", "scripted" })
	local after = workflow.read(hungDir)
	local recordText = if runtime.isFile(`{hungDir}/record.json`) then runtime.readFile(`{hungDir}/record.json`) else ""
	report(
		resumed.ok and after.checkpoint.status == "finished" and string.find(recordText, "stopped: timed out after 4 seconds", 1, true) ~= nil,
		"the run resumes with a fresh client and finishes, and its record keeps the stopped client",
		`{after.checkpoint.status}; {trim(string.sub(resumed.stdout, -160))}`
	)
	workspace.remove(runtime, hung.base)
end
