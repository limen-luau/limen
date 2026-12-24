--!strict
-- Setup independence from role ownership, skipped standing check summaries,
-- committing accepted work when checks failed, and URI-style path auditing:
--
--   1. Setup steps with `paths` run for every role at setup time (never skipped
--      just because the role owns no matching file); `roles` explicitly skips a
--      setup step for excluded roles and is validated against the target pack.
--   2. Target checks with `paths` are skipped when the attempt changed nothing
--      matching, and reported as skipped (not passed) in the gate summary.
--   3. Answering `accept` at review after a failing implement commits the
--      worktree's changes on the run branch with a message drawn from the
--      brief's title, before integrate, saves no uncommitted patch, keeps the
--      branch, and records both the commit and the failing gate. Accepting with
--      no changes skips the commit and says so in the record.
--   4. The paths gate normalizes URI-style `/C:/...` paths on every platform.
--
-- Run from tests/run, tests/only setup-and-landing, or directly:
--   lune run tests/setup-and-landing.luau

local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local modules = require("./modules")
local pathAudit = require("@gates/paths")
local record = require("@planning/record")
local runner = require("./runner")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local steps = require("@workspace/steps")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local git = fixtures.git

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function branchExists(repo: string, branch: string): boolean
	return git(repo, { "show-ref", "--verify", "--quiet", `refs/heads/{branch}` }).ok
end

local function checkById(results: { any }?, id: string): any
	for _, entry in results or {} do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

local function gateCtx(
	f: fixtures.Fixture,
	runId: string,
	nodeId: string,
	role: string?,
	state: { [string]: any },
	pins: { [string]: any }?
): workflow.DeterministicContext
	local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any
	local uniqueRunId = runner.uniqueId(runId)
	return {
		state = state,
		inputs = {},
		run = { id = uniqueRunId, root = f.root, dir = `{f.base}/runs/{uniqueRunId}`, workflow = wf, pins = pins or {} } :: any,
		node = { id = nodeId, kind = "gate", role = role },
		tools = workflow.tools(function() end),
		handoffs = {},
	} :: any
end

local function writeWriterFixture(setupSteps: { { [string]: any } }, checks: { { [string]: any } }?): fixtures.Fixture
	local f = fixtures.new(nil, { setup = setupSteps, checks = checks })
	runtime.writeFile(`{f.repo}/.gitignore`, "installed/\n.eng-only\n.artifacts/\n")
	runtime.writeFile(`{f.repo}/package.json`, '{"name":"example"}\n')
	runtime.writeFile(`{f.repo}/docs/guide.md`, "# Guide\n")
	git(f.repo, { "add", "." })
	git(f.repo, { "commit", "-q", "-m", "chore: add manifest and docs" })
	return f
end

local function writeBrief(f: fixtures.Fixture, id: string, title: string, role: string, done: { string }?): string
	local text = runtime.readFile(`{fixtures.DIR}/brief.md`)
	text = string.gsub(text, "id: say%-hello", `id: {id}`, 1) :: string
	text = string.gsub(text, "# Say hello to the world", `# {title}`, 1) :: string
	text = string.gsub(text, "role: engineer", `role: {role}`, 1) :: string
	if done then
		local fenced: { string } = {}
		for _, cmd in done do
			table.insert(fenced, "```sh\n" .. cmd .. "\n```")
		end
		text = string.gsub(text, "## Done when\n.-\n## Flag", `## Done when\n\n{table.concat(fenced, "\n\n")}\n\n## Flag`, 1) :: string
	end
	local dir = `{f.repo}/{f.layout.root}/{f.layout.briefs}/queued`
	workspace.makeDirs(runtime :: any, dir)
	local file = `{dir}/{id}.md`
	runtime.writeFile(file, text)
	return file
end

local function cleanupFixture(f: fixtures.Fixture, worktrees: { any }?)
	for _, wt in worktrees or {} do
		pcall(workspace.removeWorktree, runtime :: any, wt, true)
	end
	if runtime.isDir(`{f.base}/runs`) then
		for _, id in runtime.listDir(`{f.base}/runs`) do
			if runtime.isFile(`{f.base}/runs/{id}/run.json`) then
				local wt = workflow.read(`{f.base}/runs/{id}`).checkpoint.state.worktree
				if wt then
					pcall(workspace.removeWorktree, runtime :: any, wt, true)
				end
			end
		end
	end
	workspace.remove(runtime, f.base)
end

local function run(report: Report)
	-- 1. Setup a check depends on is never skipped by `paths`; `roles` skips explicitly.
	do
		local f = writeWriterFixture({
			{
				cwd = ".",
				run = { "sh", "-c", "mkdir -p installed && printf ok > installed/pkg.txt" },
				paths = { "package.json" },
			},
			{
				cwd = ".",
				run = { "sh", "-c", "printf eng > .eng-only" },
				roles = { "engineer" },
			},
		}, {
			{
				id = "needs-install",
				cwd = ".",
				run = { "sh", "-c", 'test "$(cat installed/pkg.txt)" = ok' },
			},
		})
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = `{f.base}/example-runs/writer-setup`,
			branch = "limen/writer-setup",
			env = { EXAMPLE_MARK = `{f.base}/example-runs/writer-setup/mark` },
		}) :: any

		local setupRes = workNodes.setup(gateCtx(f, "writer-setup", "setup", "technical-writer", {
			worktree = wt,
			brief = { target = "example" },
		}))
		local setupDetails: any = setupRes.details or {}
		local installedExists = runtime.isFile(`{wt.dir}/installed/pkg.txt`)
		local engOnlyExists = runtime.isFile(`{wt.dir}/.eng-only`)
		report(
			setupRes.ok
				and installedExists
				and not engOnlyExists
				and setupDetails.steps[1].status == "passed"
				and setupDetails.steps[2].status == "skipped"
				and string.find(setupRes.summary, "skipped by their roles", 1, true) ~= nil,
			"setup runs steps with paths for a writer whose role owns none of those paths, and skips steps excluded by roles",
			`ok={tostring(setupRes.ok)}, installed={tostring(installedExists)}, engOnly={tostring(engOnlyExists)}, summary={setupRes.summary}`
		)

		-- The target check in the worktree succeeds because setup ran the install step.
		runtime.writeFile(`{wt.dir}/docs/guide.md`, "# Guide\n\nUpdated.\n")
		local cmdRes = gates.commands(gateCtx(f, "writer-check", "commands", "technical-writer", {
			worktree = wt,
			brief = { target = "example", commands = { "test -f docs/guide.md" } },
		}, setupRes.pins))
		local installCheck = checkById(cmdRes.details and (cmdRes.details :: any).checks, "needs-install")
		report(
			cmdRes.ok and installCheck ~= nil and installCheck.status == "passed",
			"target check depending on setup output passes for a writer",
			cmdRes.summary
		)

		-- Rerun respects both `roles` and `paths`.
		local roleRerunSteps: { schema.Command } = {
			{ cwd = ".", run = { "sh", "-c", "printf x >> .rerun-mark" }, paths = { "package.json" }, roles = { "engineer" } },
		}
		local writerNeeds = steps.needsRerun(roleRerunSteps, { "package.json" }, "technical-writer")
		local engNeeds = steps.needsRerun(roleRerunSteps, { "package.json" }, "engineer")
		local engMiss = steps.needsRerun(roleRerunSteps, { "docs/guide.md" }, "engineer")
		local writerRerun = steps.rerun(runtime :: any, wt.dir, roleRerunSteps, { changed = { "package.json" }, role = "technical-writer" })
		report(
			not writerNeeds and engNeeds and not engMiss and #writerRerun == 0 and not runtime.isFile(`{wt.dir}/.rerun-mark`),
			"setup rerun skips steps whose roles exclude the active role even when paths match",
			`writerNeeds={tostring(writerNeeds)}, engNeeds={tostring(engNeeds)}, engMiss={tostring(engMiss)}, ran={#writerRerun}`
		)

		-- Validation accepts roles alone, paths alone, and roles + paths together; rejects bad roles and unknown role ids.
		local targetBoth, bothIssues = schema.validate.target({
			id = "example",
			pack = "example@0.1.0",
			setup = { { cwd = ".", run = { "echo" }, roles = { "engineer" }, paths = { "package.json" } } },
		})
		local targetEmptyRoles, emptyIssues = schema.validate.target({
			id = "example",
			pack = "example@0.1.0",
			setup = { { cwd = ".", run = { "echo" }, roles = {} } },
		})
		local targetBadRole, badRoleIssues = schema.validate.target({
			id = "example",
			pack = "example@0.1.0",
			setup = { { cwd = ".", run = { "echo" }, roles = { "Bad_Role" } } },
		})
		local unknownRoleTarget = runtime.jsonDecode(runtime.readFile(`{f.root}/targets/example.json`)) :: any
		unknownRoleTarget.setup = { { cwd = ".", run = { "echo" }, roles = { "nonexistent" } } }
		local _, unknownIssues = schema.load.activePacks(unknownRoleTarget, {
			root = f.root,
			targetFile = `{f.root}/targets/example.json`,
		})
		report(
			targetBoth ~= nil
				and #bothIssues == 0
				and targetEmptyRoles == nil
				and #emptyIssues > 0
				and targetBadRole == nil
				and #badRoleIssues > 0
				and #unknownIssues > 0
				and string.find(table.concat(unknownIssues, "; "), "nonexistent", 1, true) ~= nil,
			"validation accepts separate roles and paths, rejects empty or invalid roles, and rejects unknown role ids against the target pack",
			`both={#bothIssues}, empty={#emptyIssues}, bad={#badRoleIssues}, unknown={table.concat(unknownIssues, "; ")}`
		)

		cleanupFixture(f, { wt })
	end

	-- 2. Target check with `paths` is skipped when nothing matches and reported as skipped, not passed.
	do
		local f = fixtures.new(nil, {
			checks = {
				{ id = "docs-only", cwd = ".", run = { "sh", "-c", "echo should not run; exit 1" }, paths = { "docs/**" } },
			},
		})
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = `{f.base}/example-runs/skip-summary`,
			branch = "limen/skip-summary",
			env = { EXAMPLE_MARK = `{f.base}/example-runs/skip-summary/mark` },
		}) :: any
		runtime.writeFile(`{wt.dir}/src/hello.txt`, "changed code only\n")

		local allSkipped = gates.commands(gateCtx(f, "all-skipped", "commands", nil, {
			worktree = wt,
			brief = { target = "example", commands = { "test -f src/hello.txt" } },
		}))
		local docsEntry = checkById(allSkipped.details and (allSkipped.details :: any).checks, "docs-only")
		report(
			allSkipped.ok
				and docsEntry ~= nil
				and docsEntry.status == "skipped"
				and string.find(allSkipped.summary, "1 of 1 target check(s) skipped (docs-only)", 1, true) ~= nil
				and string.find(allSkipped.summary, "passed", 1, true) == nil,
			"when all target checks are skipped by paths, the gate summary reports them as skipped and not passed",
			allSkipped.summary
		)

		-- When one check runs and another is skipped, the summary distinguishes both and names the skipped id.
		local tFile = `{f.root}/targets/example.json`
		local tData = runtime.jsonDecode(runtime.readFile(tFile)) :: any
		tData.checks = {
			{ id = "docs-only", cwd = ".", run = { "sh", "-c", "exit 1" }, paths = { "docs/**" } },
			{ id = "src-only", cwd = ".", run = { "sh", "-c", "test -f src/hello.txt" }, paths = { "src/**" } },
		}
		runtime.writeFile(tFile, runtime.jsonEncode(tData))
		local mixed = gates.commands(gateCtx(f, "mixed-skip", "commands", nil, {
			worktree = wt,
			brief = { target = "example", commands = { "test -f src/hello.txt" } },
		}))
		report(
			mixed.ok
				and string.find(mixed.summary, "1 of 2 target check(s) passed, 1 skipped (docs-only)", 1, true) ~= nil,
			"when some target checks run and others are skipped, the summary names the skipped check(s)",
			mixed.summary
		)

		cleanupFixture(f, { wt })
	end

	-- 3. Accepting always produces a commit; empty accept skips the commit and says so.
	do
		local impl = shared.registry()
		local f = fixtures.new(nil, {
			checks = {
				{ id = "always-fail", cwd = ".", run = { "sh", "-c", "echo deliberate gate failure; exit 1" } },
			},
		})
		local briefTitle = "Add greeting even when check fails"
		writeBrief(f, "say-hello", briefTitle, "engineer")
		local wfFile = `{f.base}/accept-failed.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				extends = fixtures.SPRINT,
				remove = { "setup", "preflight", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
				patch = {
					worktree = { next = "implement" },
					implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
					commit = { next = "review" },
				},
			})
		)
		local started = shared.start(f, "interactive", wfFile, impl)
		local atReview = shared.drive(started.dir, "good", impl)
		local wt = atReview.checkpoint.state.worktree
		-- Leave an additional untracked file to verify untracked changes are committed too.
		runtime.writeFile(`{wt.dir}/src/extra.txt`, "extra work\n")
		local baseCommit = wt.commit :: string
		local branch = wt.branch :: string

		local finished = workflow.resume({
			dir = atReview.dir,
			answer = "accept",
			implementations = impl,
		}) :: workflow.View
		local branchHead = trim(git(f.repo, { "rev-parse", branch }).stdout)
		local ahead = trim(git(f.repo, { "rev-list", "--count", `{baseCommit}..{branch}` }).stdout)
		local subject = trim(git(f.repo, { "log", "-1", "--format=%s", branch }).stdout)
		local committedFiles = trim(git(f.repo, { "diff-tree", "--no-commit-id", "--name-only", "-r", branchHead }).stdout)
		local shortSha = string.sub(branchHead, 1, 7)
		local patchPath = `{finished.dir}/uncommitted/tracked.patch`
		local recordPath = (finished.run.pins :: any).record
		local recordMd = if typeof(recordPath) == "string" and runtime.isFile(recordPath) then runtime.readFile(recordPath) else ""
		report(
			finished.checkpoint.status == "finished"
				and branchExists(f.repo, branch)
				and ahead == "1"
				and string.find(subject, briefTitle, 1, true) ~= nil
				and string.find(committedFiles, "src/hello.txt", 1, true) ~= nil
				and string.find(committedFiles, "src/extra.txt", 1, true) ~= nil
				and not runtime.isFile(patchPath)
				and not runtime.isDir(`{finished.dir}/uncommitted`)
				and string.find(recordMd, shortSha, 1, true) ~= nil
				and string.find(recordMd, subject, 1, true) ~= nil
				and string.find(recordMd, "**Failed**", 1, true) ~= nil,
			"accepting after a failing implement commits changes with the brief title, saves no patch, keeps the branch, and records commit and failed gate",
			`status={finished.checkpoint.status}, branchExists={tostring(branchExists(f.repo, branch))}, ahead={ahead}, subject={subject}, patch={tostring(runtime.isFile(patchPath))}`
		)

		-- Same behavior for fast-forward integration: commits and advances base branch.
		local ff = fixtures.new(nil, {
			integrate = "fast-forward",
			checks = {
				{ id = "always-fail", cwd = ".", run = { "sh", "-c", "exit 1" } },
			},
		})
		local ffTitle = "Land fast-forwarded greeting"
		writeBrief(ff, "say-hello", ffTitle, "engineer")
		local ffWf = `{ff.base}/accept-ff.json`
		runtime.writeFile(
			ffWf,
			runtime.jsonEncode({
				extends = fixtures.SPRINT,
				remove = { "setup", "preflight", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
				patch = {
					worktree = { next = "implement" },
					implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
					commit = { next = "review" },
				},
			})
		)
		local ffBase = trim(git(ff.repo, { "rev-parse", "main" }).stdout)
		local ffStarted = shared.start(ff, "interactive", ffWf, impl)
		local ffReview = shared.drive(ffStarted.dir, "good", impl)
		local ffDone = workflow.resume({
			dir = ffReview.dir,
			answer = "accept",
			implementations = impl,
		}) :: workflow.View
		local ffHead = trim(git(ff.repo, { "rev-parse", "main" }).stdout)
		local ffSubject = trim(git(ff.repo, { "log", "-1", "--format=%s", "main" }).stdout)
		local ffRecord = runtime.readFile((ffDone.run.pins :: any).record)
		report(
			ffDone.checkpoint.status == "finished"
				and ffHead ~= ffBase
				and string.find(ffSubject, ffTitle, 1, true) ~= nil
				and not runtime.isDir(`{ffDone.dir}/uncommitted`)
				and string.find(ffRecord, string.sub(ffHead, 1, 7), 1, true) ~= nil
				and string.find(ffRecord, "**Failed**", 1, true) ~= nil,
			"fast-forward accept after a failing implement commits and advances main with no patch saved",
			`base={string.sub(ffBase, 1, 7)}, head={string.sub(ffHead, 1, 7)}, subject={ffSubject}`
		)
		cleanupFixture(ff)

		-- Empty accept: skips commit and says so in the record.
		local ef = fixtures.new(nil)
		local eWt = workspace.addWorktree(runtime :: any, {
			checkout = ef.repo,
			base = "main",
			dir = `{ef.base}/example-runs/empty-accept`,
			branch = "limen/empty-accept",
		}) :: any
		local eBrief = { id = "empty-brief", title = "Nothing changed here", target = "example", role = "engineer", base = "main", workflow = "sprint", text = "Nothing." }
		local eCtx = gateCtx(ef, "empty-accept", "integrate", nil, {
			worktree = eWt,
			brief = eBrief,
			lastAnswer = { node = "review", option = "accept" },
		})
		local eIntegrate = workNodes.integrate(eCtx)
		local eAhead = trim(git(ef.repo, { "rev-list", "--count", `{eWt.commit}..{eWt.branch}` }).stdout)
		local eRun = table.clone(eCtx.run) :: any
		eRun.inputs = {}
		eRun.pins = eIntegrate.pins or {}
		local eRecordData = record.build({
			run = eRun,
			dir = eRun.dir,
			checkpoint = { status = "finished", sequence = 1, visits = {}, cost = 0, state = eCtx.state, handoffs = {}, checked = {} },
			records = {},
		} :: any, "record")
		report(
			eIntegrate.ok
				and eAhead == "0"
				and string.find(eIntegrate.summary, "skipped commit", 1, true) ~= nil
				and string.find(eRecordData.integration.summary, "No changes were found to commit, so the commit was skipped.", 1, true) ~= nil,
			"accepting with no changes skips the empty commit and says so in the record",
			`ahead={eAhead}, summary={eIntegrate.summary}, record={eRecordData.integration.summary}`
		)

		cleanupFixture(ef, { eWt })
		cleanupFixture(f)
	end

	-- Git Bash on Windows writes the temporary folder as /tmp.
	do
		local temp = "C:/Users/me/AppData/Local/Temp"
		local ws = `{temp}/limen/run/workspaces/implement-1`
		local function outsideOf(path: string, look: any): number
			local calls = { { kind = "call", id = "r1", tool = "Read", input = { file_path = path }, paths = { path } } }
			return #pathAudit.outside(calls :: any, ws, look)
		end
		local exists = function(): boolean
			return true
		end
		local windows = { exists = exists, temp = temp }
		local unix = { exists = exists, temp = "/tmp" }
		local inWs = "/tmp/limen/run/workspaces/implement-1/styles.luau"
		local beside = "/tmp/diag.luau"
		report(
			outsideOf(inWs, windows) == 0 and outsideOf(beside, windows) == 1 and outsideOf(inWs, unix) == 1 and outsideOf(inWs, { exists = exists }) == 1,
			"the paths gate reads Git Bash's /tmp as the temporary folder on a drive, and nowhere else",
			`inWs={outsideOf(inWs, windows)}, beside={outsideOf(beside, windows)}, unixTemp={outsideOf(inWs, unix)}, noTemp={outsideOf(inWs, { exists = exists })}`
		)
	end

	-- 4. The paths gate reads URI-style `/C:/...` paths on every platform.
	do
		local ws = "C:/Users/me/work"
		local uriIn = "/C:/Users/me/work/src/a.luau"
		local uriLower = "/c:/Users/me/work/README.md"
		local uriRoot = "/C:/Users/me/work"
		local uriOutside = "/C:/Users/me/other/secret.txt"
		local uriEscape = "/C:/Users/me/work/../other/secret.txt"
		report(
			pathAudit.inside(uriIn, ws)
				and pathAudit.inside(uriLower, ws)
				and pathAudit.inside(uriRoot, ws)
				and not pathAudit.inside(uriOutside, ws)
				and not pathAudit.inside(uriEscape, ws),
			"paths.inside normalizes URI-style /C:/... paths inside and still rejects escapes outside",
			`in={tostring(pathAudit.inside(uriIn, ws))}, lower={tostring(pathAudit.inside(uriLower, ws))}, root={tostring(pathAudit.inside(uriRoot, ws))}, outside={tostring(pathAudit.inside(uriOutside, ws))}, escape={tostring(pathAudit.inside(uriEscape, ws))}`
		)

		local function audit(files: { string }, commands: { string }): workflow.Result
			local events: { any } = {}
			for index, file in files do
				table.insert(events, { kind = "call", id = `f{index}`, tool = "Read", input = { file_path = file }, paths = { file } })
			end
			for index, cmd in commands do
				table.insert(events, { kind = "call", id = `c{index}`, tool = "Bash", input = { command = cmd }, paths = {} })
			end
			return gates.paths({
				state = {
					worktree = { dir = ws },
					sessions = { { workspace = ws, events = events, launcher = "fixture", init = {} } },
				},
				inputs = {},
				run = { id = "uri-paths", root = ROOT, dir = ws, pins = {}, workflow = { nodes = {} } },
				node = { id = "paths", kind = "gate" },
				tools = workflow.tools(function() end),
				handoffs = {},
			} :: any)
		end

		local pass = audit({ uriIn, uriLower, uriRoot }, { `cat "{uriIn}"` })
		local fail = audit({ uriOutside }, {})
		report(
			pass.ok and not fail.ok and string.find(fail.summary, uriOutside, 1, true) ~= nil,
			"gates.paths accepts URI-style reads of the workspace and fails URI-style paths outside it",
			`pass={tostring(pass.ok)} ({pass.summary}); fail={tostring(fail.ok)} ({fail.summary})`
		)
	end
end

-- Support direct execution (`lune run tests/setup-and-landing.luau`) as well as
-- module loading from `tests/run.luau` and `tests/only.luau`.
if not modules.isLoading() then
	local tempHome = workspace.normalize(`{runtime.tempDir()}/limen-tests-home-{runner.uniqueId("setup-and-landing")}`)
	workspace.makeDirs(runtime :: any, tempHome)
	runner.redirectHome(tempHome)
	local suite = runner.new({ initialModule = "setup-and-landing" })
	suite.run("setup-and-landing", run)
	pcall(shared.cleanup)
	runner.checkHomeWorktrees(suite, tempHome)
	pcall(workspace.remove, runtime, tempHome)
	if suite.failures() > 0 then
		for _, entry in suite.failedChecks() do
			runtime.print(`  failed: {entry}`)
		end
		runtime.print(`{suite.failures()} check(s) failed`)
		runtime.exit(1)
	end
	runtime.print("all checks passed")
	runtime.exit(0)
end

return run
