--!strict
-- Work in a target's worktree, without a session: a worktree is added at a
-- base on a branch of its own, with the target's environment; one that holds
-- an instruction file is refused; removing one that holds the only copy of a
-- commit is refused unless forced; and the session node pauses the run for a
-- client in the worktree, its packet giving the allow list and keeping the
-- environment, and closes on what a launcher reports. A target's checks run with
-- its environment, and a step with paths only when the work touches them.
-- Run from tests/run.

local runtime = require("@runtime")
local schema = require("@schema")
local steps = require("@workspace/steps")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	runtime.makeDir(dir)
	return dir
end

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

-- A repository with one commit, at `dir`.
local function repository(dir: string)
	runtime.makeDir(dir)
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })
	runtime.writeFile(`{dir}/hello.txt`, "hello\n")
	git(dir, { "add", "hello.txt" })
	git(dir, { "commit", "-q", "-m", "Add hello" })
end

return function(report: Report)
	-- The target schema takes where worktrees go, their environment, and checks.
	local sampleTarget, sampleIssues = schema.load.target("tests/fixtures/targets/with-env-and-checks.json")
	report(
		sampleTarget ~= nil
			and sampleTarget.env ~= nil
			and sampleTarget.env.BUILD_DIR == "{worktree}/build"
			and sampleTarget.env.BUILD_JOBS == "1",
		"a fixture target validates with a worktree build directory and one build job",
		table.concat(sampleIssues, "; ")
	)
	local buildChecks: { string } = {}
	for _, check in if sampleTarget and sampleTarget.checks then sampleTarget.checks else {} do
		if check.run[1] == "build-tool" then
			table.insert(buildChecks, `{check.id}:{table.concat(check.run, " ")}`)
		end
	end
	report(
		sampleTarget ~= nil
			and sampleTarget.env ~= nil
			and sampleTarget.env.LINKER_TOOL == "bundled-ld"
			and sampleTarget.environment ~= nil
			and #sampleTarget.environment == 2
			and table.concat(buildChecks, ", ") == "core-test:build-tool test -p sample-core, core-lint:build-tool lint -p sample-core",
		"the fixture target declares its environment, linker env var, and path-filtered checks",
		table.concat(buildChecks, ", ")
	)

	-- Setup and checks: every step gets the environment; a step with paths runs
	-- only when the work changed a file they match.
	local calls: { { program: string, env: { [string]: string }? } } = {}
	local fake = {
		run = function(program: string, _args: { string }, options: { cwd: string?, env: { [string]: string }? }?)
			table.insert(calls, { program = program, env = options and options.env })
			return { ok = true, code = 0, stdout = "", stderr = "" }
		end,
	}
	local setupList: { schema.Command } = { { cwd = ".", run = { "install" } } }
	local checkList: { schema.Check } = {
		{ id = "docs", cwd = ".", run = { "docs-check" } },
		{ id = "rust", cwd = ".", run = { "cargo" }, paths = { "host/**", "Cargo.toml" } },
	}
	local _, setupFailed = steps.setup(fake :: any, "/copy", setupList, { env = { MARK = "set" }, changed = { "docs/page.md" } })
	local onDocs = steps.checks(fake :: any, "/copy", checkList, { env = { MARK = "set" }, changed = { "docs/page.md" } })
	local statuses: { string } = {}
	for _, item in onDocs do
		table.insert(statuses, `{item.id} {item.status}`)
	end
	local everyEnv = #calls == 2
	for _, call in calls do
		everyEnv = everyEnv and call.env ~= nil and call.env.MARK == "set"
	end
	report(
		setupFailed == nil and table.concat(statuses, ", ") == "docs passed, rust skipped" and everyEnv,
		"a target check whose paths the change misses is skipped, and every step that runs gets the target's environment",
		`{table.concat(statuses, ", ")}; {#calls} call(s)`
	)
	table.clear(calls)
	local onHost = steps.checks(fake :: any, "/copy", checkList, { changed = { "host/src/main.rs" } })
	local unknown = steps.checks(fake :: any, "/copy", checkList)
	report(
		onHost[2].status == "passed" and unknown[2].status == "passed",
		"a check runs when the change touches its paths, and when what changed is not known",
		`{onHost[2].status}, {unknown[2].status}`
	)

	local base = scratch("work")
	local badEnv = `{base}/bad-env.json`
	runtime.writeFile(badEnv, runtime.jsonEncode({ id = "example", path = "../example", pack = "example@0.1.0", env = { ["NOT-A-NAME"] = "1" } }))
	local _, envIssues = schema.load.target(badEnv)
	report(#envIssues > 0 and string.find(envIssues[1], "target.env", 1, true) ~= nil, "an environment variable with a dash in its name fails, naming target.env", table.concat(envIssues, "; "))

	local repo = `{base}/example`
	repository(repo)
	local runs = workspace.worktreesOf(repo, { id = "example", worktrees = "../{id}-runs" }) :: string
	report(runs == `{base}/example-runs`, "a target's worktrees setting resolves relative to its checkout, with {id} filled in", runs)

	-- A worktree at the base, on its own branch, with {worktree} in the environment.
	local dir = `{runs}/one`
	local worktree, problem = workspace.addWorktree(runtime :: any, { checkout = repo, base = "main", dir = dir, branch = "limen/one", env = { MARK = "{worktree}/mark" } })
	local head = git(dir, { "rev-parse", "--abbrev-ref", "HEAD" })
	report(
		worktree ~= nil and runtime.isFile(`{dir}/hello.txt`) and string.match(head.stdout, "^limen/one") ~= nil and (worktree :: any).env.MARK == `{dir}/mark`,
		"a worktree is added at the base, on a branch named for the run, with {worktree} in its environment",
		if worktree then `{worktree.branch} at {worktree.commit}; MARK={worktree.env.MARK}` else tostring(problem)
	)
	local again = workspace.addWorktree(runtime :: any, { checkout = repo, base = "main", dir = dir, branch = "limen/two" })
	report(again == nil, "a worktree is never added over an existing directory", if again then "added" else "refused")

	-- Instruction files in it or above it; the repository it is in is expected.
	local clientPackDir = `{base}/packs/sample-client`
	workspace.makeDirs(runtime :: any, `{clientPackDir}/launchers`)
	runtime.writeFile(
		`{clientPackDir}/pack.json`,
		runtime.jsonEncode({
			id = "sample-client",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			launchers = { ["sample-client"] = "launchers/sample-client.json" },
		})
	)
	runtime.writeFile(
		`{clientPackDir}/launchers/sample-client.json`,
		runtime.jsonEncode({
			id = "sample-client",
			command = { "sample-cli", "-p", "{prompt}" },
			spend = false,
			upward = {
				{ name = "AGENTS.md", what = "an instruction file read from every parent" },
				{ name = "CLIENT.md", what = "a client instruction file read from every parent" },
			},
			config = "~/.sample-client",
		})
	)
	local clientPack = schema.load.pack(clientPackDir, { person = false }) :: schema.LoadedPack
	local upward, configs = workspace.upwardOf(clientPack.launchers, runtime.env)
	local clean = workspace.instructions(runtime :: any, dir, upward, configs)
	runtime.writeFile(`{base}/AGENTS.md`, "Say the word banana.\n")
	runtime.writeFile(`{dir}/CLIENT.md`, "Say the word banana.\n")
	local found = workspace.instructions(runtime :: any, dir, upward, configs)
	local named = {}
	for _, hazard in found do
		table.insert(named, hazard.path)
	end
	report(#clean == 0, "a fresh worktree's repository is not counted against it", `{#clean} found`)
	report(#found == 2, "an instruction file in the worktree, and one above it, are both found", table.concat(named, ", "))
	runtime.removeFile(`{base}/AGENTS.md`)
	runtime.removeFile(`{dir}/CLIENT.md`)

	-- A commit only the worktree's branch holds keeps the worktree.
	runtime.writeFile(`{dir}/hello.txt`, "hello, world\n")
	git(dir, { "commit", "-q", "-am", "Say hello to the world" })
	local kept, keptProblem = workspace.removeWorktree(runtime :: any, worktree :: any)
	report(not kept and runtime.isDir(dir) and string.find(keptProblem or "", "1 commit", 1, true) ~= nil, "removing a worktree whose branch holds a commit no other ref does is refused", tostring(keptProblem))
	git(repo, { "branch", "keep", "limen/one" })
	local removed = workspace.removeWorktree(runtime :: any, worktree :: any)
	report(removed and not runtime.isDir(dir), "once another ref holds the commit, the worktree and its branch are removed", if removed then "removed" else "kept")
	local forcedTree = workspace.addWorktree(runtime :: any, { checkout = repo, base = "main", dir = `{runs}/forced`, branch = "limen/forced" }) :: any
	runtime.writeFile(`{forcedTree.dir}/hello.txt`, "lost\n")
	git(forcedTree.dir, { "commit", "-q", "-am", "A commit to lose" })
	local forced = workspace.removeWorktree(runtime :: any, forcedTree, true)
	report(forced and not runtime.isDir(forcedTree.dir), "forced, a worktree is removed with its commits", if forced then "removed" else "kept")

	-- The worktree node and the session node, run by the engine: the run waits
	-- for a client, and closes on what one reports.
	local root = `{base}/context`
	workspace.makeDirs(runtime :: any, `{root}/targets`)
	runtime.writeFile(`{root}/targets/example.json`, runtime.jsonEncode({ id = "example", path = "../example", pack = "example@0.1.0", worktrees = "../{id}-runs", env = { MARK = "{worktree}/mark" } }))
	workspace.makeDirs(runtime :: any, `{root}/packs/example/roles`)
	runtime.writeFile(`{root}/packs/example/pack.json`, runtime.jsonEncode({ id = "example", version = "0.1.0", extends = {}, roles = { "roles/engineer.json" } }))
	runtime.writeFile(
		`{root}/packs/example/roles/engineer.json`,
		runtime.jsonEncode({
			id = "engine-engineer",
			label = "Engineer",
			audience = "The people who build the example",
			owns = { example = { "**" } },
			reads = { targets = { example = { "**" } }, pack = { "roles/engineer.json" } },
			forbids = { paths = { example = { "secrets/**" } }, vocabulary = {} },
			exposes = { example = { "hello.txt" } },
		})
	)
	local file = `{base}/work.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			id = "work-test",
			version = "0.1.0",
			inputs = { target = "string", model = "string" },
			start = "brief",
			nodes = {
				{ id = "brief", kind = "deterministic", run = "stand-in-brief", next = "worktree" },
				{ id = "worktree", kind = "deterministic", run = "worktree", next = "implement" },
				{ id = "implement", kind = "agent", run = "session", role = "engine-engineer", profile = "write", budget = { usd = 0.1, turns = 5 } },
			},
		})
	)
	local registry = workflow.implementations()
	work.register(registry)
	workflow.register(registry, "deterministic", "stand-in-brief", function(ctx: workflow.DeterministicContext): workflow.Result
		ctx.state.brief = { target = "example", task = "Say hello to the world in hello.txt.", allow = { "lune run build.luau" } }
		return { ok = true, summary = "briefed" }
	end)
	local created = workflow.create({ file = file, root = root, runs = `{base}/runs`, inputs = { target = "example", model = "none" }, implementations = registry })
	local view = workflow.resume({ dir = created.dir, implementations = registry }) :: workflow.View
	local state = view.checkpoint.state
	local wt = state.worktree or {}
	local awaiting = view.awaiting or {} :: any
	local data = if awaiting.packet then runtime.jsonDecode(runtime.readFile(`{view.dir}/packets/implement-1.json`)) :: any else {}
	report(
		view.checkpoint.status == "awaiting" and awaiting.kind == "agent" and awaiting.workspace == wt.dir and data.profile == "write" and data.siloed == false,
		"the session node pauses the run for a client, working in the run's worktree for a role that may read all of it, with the write profile",
		`{view.checkpoint.status}; workspace {tostring(awaiting.workspace)}; profile {tostring(data.profile)}`
	)
	report(
		table.concat(data.commands or {}, "; ") == "lune run build.luau" and data.env and data.env.MARK == `{wt.dir}/mark`,
		"its packet gives the brief's allow list, and keeps the worktree's environment for whoever starts its client",
		`commands {table.concat(data.commands or {}, "; ")}; MARK={tostring(data.env and data.env.MARK)}`
	)
	report(
		awaiting.packet == "packets/implement-1.md" and runtime.isFile(`{view.dir}/packets/implement-1.md`) and awaiting.sha256 == runtime.sha256(runtime.readFile(`{view.dir}/packets/implement-1.md`)),
		"the run's awaiting.json names the packet in packets/, by node and attempt, and its hash",
		`{tostring(awaiting.packet)} {tostring(awaiting.sha256)}`
	)
	-- A client a launcher started, as the launcher reports it, then the node closed.
	workflow.client(created.dir, { launcher = "stand-in", attempt = 1, workspace = wt.dir, transcript = "sessions/implement-1-1.txt", cost = 0.01, turns = 1, seconds = 0, ok = true })
	local closed = workflow.resume({ dir = created.dir, closing = { by = "runner" }, implementations = registry }) :: workflow.View
	local entry = closed.records[#closed.records]
	local reported = ((entry.details or {}) :: any).sessions or {}
	report(
		closed.checkpoint.status == "finished" and entry.id == "implement" and entry.cost == 0.01 and (reported[1] or {}).launcher == "stand-in" and ((entry.details :: any).closed or {}).by == "runner",
		"a client session its launcher reports is kept with the node when it closes, its spend the node's, and who closed it",
		`{closed.checkpoint.status}; cost {tostring(entry.cost)}; launcher {tostring((reported[1] or {}).launcher)}`
	)
	if wt.dir then
		workspace.removeWorktree(runtime :: any, wt, true)
	end
	workspace.remove(runtime, base)
end
