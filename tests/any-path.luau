--!strict
-- A brief named by any path, and a base fetched before branching, on fixture
-- targets:
--
--   relative paths  `limen brief check`, `limen work start` and `limen run` given a
--                   brief relative to the working directory resolve it there,
--                   as they do an absolute one; a path to nothing still fails,
--                   naming it
--   fetch           a target that fetches from a remote ahead of its local
--                   branch starts its worktree at the remote's commit, and
--                   one that does not, at the local one
--
-- Run from tests/run. No client is started but the scripted one.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local git = fixtures.git

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- `limen work` or `limen run` against a fixture, from `cwd`.
local function child(f: fixtures.Fixture, wf: string, verb: string, args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd, env = { LIMEN_PERSON = "", LIMEN_TEST_WORKFLOW = wf } })
end

-- The run a fixture gained since this was last asked. Run ids begin with a
-- timestamp in whole seconds, so two runs started within one second sort by
-- their random suffix: the newest is the one not seen before, not the largest.
local seenRuns: { [string]: boolean } = {}
local function latestRun(f: fixtures.Fixture): string
	local latest = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		local path = `{f.base}/runs/{name}`
		if runtime.isFile(`{path}/run.json`) and not seenRuns[path] then
			seenRuns[path] = true
			latest = name
		end
	end
	return `{f.base}/runs/{latest}`
end

local function head(dir: string, ref: string): string
	return trim(git(dir, { "rev-parse", ref }).stdout)
end

-- A fixture whose repository has a bare remote, `origin`, one commit ahead of
-- its local main.
local function behind(fields: { [string]: any }?): (fixtures.Fixture, string, string)
	local f = fixtures.new(nil, fields)
	local remote, other = `{f.base}/remote.git`, `{f.base}/other`
	git(f.base, { "clone", "--quiet", "--bare", f.repo, remote })
	git(f.repo, { "remote", "add", "origin", remote })
	git(f.repo, { "fetch", "--quiet", "origin" })
	git(f.base, { "clone", "--quiet", remote, other })
	git(other, { "config", "user.name", "Fixture" })
	git(other, { "config", "user.email", "fixture@example.invalid" })
	runtime.writeFile(`{other}/docs/later.md`, "# Later\n")
	git(other, { "add", "." })
	git(other, { "commit", "-q", "-m", "docs: add a later page" })
	git(other, { "push", "--quiet", "origin", "main" })
	return f, head(f.repo, "main"), head(other, "HEAD")
end

return function(report: Report)
	-- limen brief check, from the folder that holds queued/.
	local f = fixtures.new(nil)
	local fWf = shared.implementOnlyWorkflow(f)
	local briefs = string.match(f.brief, "^(.*)/queued/[^/]+$") :: string
	local function check(path: string): runtime.RunResult
		return runtime.run(
			runtime.executable,
			{ "run", `{ROOT}/limen.luau`, "brief", "check", path, "--target", `{f.root}/targets/example.json` },
			{ cwd = briefs, env = { LIMEN_PERSON = "" } }
		)
	end
	local relative, absolute = check("queued/say-hello.md"), check(f.brief)
	report(
		relative.ok and relative.stdout == absolute.stdout and string.find(relative.stdout, "move it", 1, true) == nil,
		"limen brief check given queued/x.md from the planning folder reads it as the brief in queued/, as the absolute path is",
		trim(relative.stdout .. relative.stderr)
	)
	local nothing = check("queued/nothing.md")
	report(
		not nothing.ok and string.find(nothing.stdout .. nothing.stderr, "queued/nothing.md does not exist", 1, true) ~= nil,
		"and a relative path to nothing still fails, naming it",
		trim(nothing.stdout .. nothing.stderr)
	)

	-- limen work start and limen run, from the same folder.
	local started = child(f, fWf, "work", { "start", "queued/say-hello.md" }, briefs)
	local startedView = workflow.read(latestRun(f))
	report(
		started.ok and startedView.run.inputs.brief == `{briefs}/queued/say-hello.md` and startedView.awaiting ~= nil and startedView.awaiting.node == "implement",
		"limen work start given a relative brief records it absolute, and its brief node takes it from queued/",
		`{tostring(startedView.run.inputs.brief)}; {trim(started.stdout .. started.stderr)}`
	)
	workspace.remove(runtime, f.base)
	local g = fixtures.new(nil)
	local gWf = shared.implementOnlyWorkflow(g)
	local gBriefs = string.match(g.brief, "^(.*)/queued/[^/]+$") :: string
	local ran = child(g, gWf, "run", { gWf, "--input", "brief=queued/say-hello.md", "--policy", "chained" }, gBriefs)
	local ranView = workflow.read(latestRun(g))
	report(
		ran.ok and ranView.run.inputs.brief == `{gBriefs}/queued/say-hello.md` and ranView.awaiting ~= nil and ranView.awaiting.node == "implement",
		"limen run given a relative brief records it absolute, and its brief node takes it from queued/",
		`{tostring(ranView.run.inputs.brief)}; {ranView.checkpoint.status}`
	)
	workspace.remove(runtime, g.base)

	-- Fetch before branching, against a single remote ahead of the local branch.
	local repoFixture, localHead, remoteHead = behind(nil)
	local repoWf = shared.implementOnlyWorkflow(repoFixture)
	local briefContent = runtime.readFile(repoFixture.brief)
	local function setFetch(remoteName: string?)
		local target = runtime.jsonDecode(runtime.readFile(`{repoFixture.root}/targets/example.json`)) :: any
		target.fetch = remoteName
		runtime.writeFile(`{repoFixture.root}/targets/example.json`, runtime.jsonEncode(target))
		local active = (string.gsub(repoFixture.brief, "/queued/", "/active/"))
		if runtime.isFile(active) then
			runtime.removeFile(active)
		end
		runtime.writeFile(repoFixture.brief, briefContent)
	end

	-- 1. Without fetch, starts at local main.
	local unfetched = child(repoFixture, repoWf, "work", { "start", repoFixture.brief })
	local plainDir = latestRun(repoFixture)
	local plainTree = workflow.read(plainDir).checkpoint.state.worktree
	report(
		unfetched.ok and localHead ~= remoteHead and plainTree ~= nil and plainTree.commit == localHead,
		"without fetch, the same target starts its worktree at the local branch's commit",
		`worktree {if plainTree then string.sub(plainTree.commit, 1, 7) else "none"}, local {string.sub(localHead, 1, 7)}`
	)
	if plainTree then
		workspace.removeWorktree(runtime :: any, plainTree, true)
	end

	-- 2. Missing remote stops at worktree, naming the remote.
	setFetch("nowhere")
	local refused = child(repoFixture, repoWf, "work", { "start", repoFixture.brief })
	local refusedView = workflow.read(latestRun(repoFixture))
	local why = ""
	for _, entry in refusedView.records do
		if entry.id == "worktree" and entry.status == "failed" then
			why = entry.summary
		end
	end
	report(
		string.find(refused.stdout, "stopped at worktree", 1, true) ~= nil and string.find(why, "git fetch nowhere main failed", 1, true) ~= nil,
		"a fetch from a remote the checkout does not have stops the run at its worktree, naming the remote",
		why
	)

	-- 3. With fetch = origin, starts at remoteHead.
	setFetch("origin")
	local fetched = child(repoFixture, repoWf, "work", { "start", repoFixture.brief })
	local fetchedView = workflow.read(latestRun(repoFixture))
	local fetchedTree = fetchedView.checkpoint.state.worktree
	local fetchedEntry = nil
	for _, entry in fetchedView.records do
		if entry.id == "worktree" then
			fetchedEntry = entry
		end
	end
	report(
		fetched.ok
			and localHead ~= remoteHead
			and fetchedTree ~= nil
			and fetchedTree.commit == remoteHead
			and ((fetchedView.run.pins or {}) :: any).base == remoteHead
			and ((fetchedView.run.pins or {}) :: any).fetched == "origin/main"
			and fetchedEntry ~= nil
			and string.find(fetchedEntry.summary, "origin/main as fetched", 1, true) ~= nil,
		"a target that fetches from origin starts its worktree at the remote's commit, ahead of the local branch, and the run pins it",
		`local {string.sub(localHead, 1, 7)}, remote {string.sub(remoteHead, 1, 7)}, worktree {if fetchedTree then string.sub(fetchedTree.commit, 1, 7) else "none"}; {if fetchedEntry then fetchedEntry.summary else trim(fetched.stderr)}`
	)
	if fetchedTree then
		workspace.removeWorktree(runtime :: any, fetchedTree, true)
	end
	workspace.remove(runtime, repoFixture.base)
end
