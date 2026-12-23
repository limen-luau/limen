--!strict
-- Setup follows the work:
--
--   * steps.rerun runs only setup steps whose paths match the attempt's
--     changed files, skips steps without paths, keeps setup-<index> ids, and
--     stops on the first failure with output;
--   * in a fixture target whose setup copies a tracked manifest into an
--     ignored folder (with paths naming the manifest), an attempt changing the
--     manifest passes Done when only because the step ran again, while a step
--     without paths does not run again, and the gate reports what ran again;
--   * an attempt changing another file does not run the setup step again;
--   * a failing rerun fails the gate with the step's output, and a rerun that
--     leaves a non-ignored change fails the gate naming that change;
--   * in a siloed sprint run, the gate's silo receives the refreshed and newly
--     ignored outputs, run.pins.setup.outputs is updated on disk, and a later
--     siloed node receives the newly pinned output.
--
-- Run from tests/run or tests/only setup-follows-the-work.

local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local runner = require("./runner")
local runtime = require("@runtime")
local schema = require("@schema")
local steps = require("@workspace/steps")
local work = require("@work")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Fixture = fixtures.Fixture

local git = fixtures.git

local INSTALL_CMD = "ver=$(tr -d '\\r\\n' < src/manifest.txt) && mkdir -p installed \"installed-$ver\" && printf '%s\\n' \"$ver\" > installed/manifest.txt && printf '%s\\n' \"$ver\" > \"installed-$ver/mark.txt\" && printf x >> .manifest-runs"
local ONCE_CMD = "printf x >> .once-runs"
local DONE_V2 = 'test "$(tr -d "\\r\\n" < installed/manifest.txt)" = "v2"'
local DONE_NEW_OUT = 'test "$(tr -d "\\r\\n" < installed-v2/mark.txt)" = "v2"'

local function registry(): workflow.Implementations
	local implementations = workflow.implementations()
	work.register(implementations)
	return implementations
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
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

local function briefText(done: { string }): string
	local fenced = {}
	for _, cmd in done do
		table.insert(fenced, "```sh fail-to-pass\n" .. cmd .. "\n```")
	end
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
		"# Update the manifest",
		"",
		"## Read",
		"",
		"`src/manifest.txt`.",
		"",
		"## Scope",
		"",
		'Change `src/manifest.txt` to "v2".',
		"",
		"## Deferred",
		"",
		"Everything else.",
		"",
		"## Traps",
		"",
		"None.",
		"",
		"## Done when",
		"",
		table.concat(fenced, "\n\n"),
		"",
		"## Flag",
		"",
		"",
	}, "\n")
end

-- Fixture whose engineer owns src/ (including src/manifest.txt) and cannot
-- read secret.txt or .gitignore, so both engineer and technical-writer work
-- in silos. Setup copies src/manifest.txt into ignored folders.
local function makeFixture(setupSteps: { { [string]: any } }): Fixture
	local f = fixtures.new(nil, { setup = setupSteps })
	local pack = `{f.root}/packs/example`
	runtime.writeFile(
		`{pack}/roles/keeper.json`,
		runtime.jsonEncode({
			id = "keeper",
			label = "Keeper",
			audience = "The people who keep the example's private files",
			owns = { example = { ".gitignore", "secret.txt" } },
			reads = { targets = { example = { ".gitignore", "secret.txt" } }, pack = { "roles/keeper.json" } },
			forbids = { paths = { example = { "secrets/**" } }, vocabulary = {} },
			exposes = { example = { ".gitignore" } },
		})
	)
	local packData = runtime.jsonDecode(runtime.readFile(`{pack}/pack.json`)) :: any
	table.insert(packData.roles, "roles/keeper.json")
	runtime.writeFile(`{pack}/pack.json`, runtime.jsonEncode(packData))
	runtime.writeFile(`{f.repo}/.gitignore`, "installed/\ninstalled-*/\n.manifest-runs\n.once-runs\n")
	runtime.writeFile(`{f.repo}/secret.txt`, "kept-away-from-silos\n")
	runtime.writeFile(`{f.repo}/src/manifest.txt`, "v1\n")
	git(f.repo, { "add", "." })
	git(f.repo, { "commit", "-q", "-m", "chore: add manifest and ignore rules" })
	return f
end

local function cleanup(fs: { Fixture }, worktrees: { any })
	for _, wt in worktrees do
		pcall(workspace.removeWorktree, runtime :: any, wt, true)
	end
	for _, f in fs do
		for _, id in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
			if runtime.isFile(`{f.base}/runs/{id}/run.json`) then
				local view = workflow.read(`{f.base}/runs/{id}`)
				local wt = view.checkpoint.state.worktree
				if wt then
					pcall(workspace.removeWorktree, runtime :: any, wt, true)
				end
			end
		end
		workspace.remove(runtime, f.base)
	end
end

local function gateCtx(f: Fixture, runId: string, role: string?, state: { [string]: any }, pins: { [string]: any }?): workflow.DeterministicContext
	local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any
	local uniqueRunId = runner.uniqueId(runId)
	return {
		state = state,
		inputs = {},
		run = { id = uniqueRunId, root = f.root, dir = `{f.base}/runs/{uniqueRunId}`, workflow = wf, pins = pins or {} } :: any,
		node = { id = "commands", kind = "gate", role = role },
		tools = workflow.tools(function() end),
		handoffs = {},
	} :: any
end

return function(report: Report)
	local made: { Fixture } = {}
	local worktrees: { any } = {}

	-- Direct check of steps.rerun vs steps.setup selection semantics.
	local unit = makeFixture({})
	table.insert(made, unit)
	local unitSteps: { schema.Command } = {
		{ cwd = ".", run = { "sh", "-c", "printf no-paths >> .once-runs" } },
		{ cwd = ".", run = { "sh", "-c", "printf matched >> .manifest-runs" }, paths = { "src/manifest.txt" } },
		{ cwd = ".", run = { "sh", "-c", "echo broken rerun output; exit 2" }, paths = { "docs/**" } },
	}
	local noneNeeded = steps.needsRerun(unitSteps, { "src/hello.txt" })
	local manifestNeeded = steps.needsRerun(unitSteps, { "src/manifest.txt" })
	local rerunRes, rerunErr = steps.rerun(runtime :: any, unit.repo, unitSteps, { changed = { "src/manifest.txt" } })
	report(
		not noneNeeded
			and manifestNeeded
			and rerunErr == nil
			and #rerunRes == 1
			and rerunRes[1].id == "setup-2"
			and rerunRes[1].status == "passed"
			and not runtime.isFile(`{unit.repo}/.once-runs`)
			and runtime.readFile(`{unit.repo}/.manifest-runs`) == "matched",
		"steps.rerun runs only steps with matching paths, skips steps without paths, and keeps setup-<index> ids",
		`noneNeeded={noneNeeded}, manifestNeeded={manifestNeeded}, ran={#rerunRes}, id={rerunRes[1] and rerunRes[1].id or "none"}`
	)
	local failRes, failErr = steps.rerun(runtime :: any, unit.repo, unitSteps, { changed = { "docs/guide.md" } })
	report(
		failErr ~= nil
			and #failRes == 1
			and failRes[1].id == "setup-3"
			and failRes[1].status == "failed"
			and string.find(failRes[1].output or "", "broken rerun output", 1, true) ~= nil,
		"steps.rerun stops on a failing step and returns its output",
		`err={tostring(failErr)}, id={failRes[1] and failRes[1].id or "none"}`
	)

	-- Gate rerun in a worktree: manifest change reruns setup, other file change does not.
	local f = makeFixture({
		{ cwd = ".", run = { "sh", "-c", INSTALL_CMD }, paths = { "src/manifest.txt" } },
		{ cwd = ".", run = { "sh", "-c", ONCE_CMD } },
	})
	table.insert(made, f)
	local wt = workspace.addWorktree(runtime :: any, {
		checkout = f.repo,
		base = "main",
		dir = `{f.base}/example-runs/worktree-rerun`,
		branch = "limen/worktree-rerun",
		env = { EXAMPLE_MARK = `{f.base}/example-runs/worktree-rerun/mark` },
	}) :: any
	table.insert(worktrees, wt)

	local initialSetup = workNodes.setup(gateCtx(f, "setup-initial", "engineer", { worktree = wt, brief = { target = "example" } }))
	local initialPins: { [string]: any } = initialSetup.pins or {}
	local beforeInstalled = if runtime.isFile(`{wt.dir}/installed/manifest.txt`) then trim(runtime.readFile(`{wt.dir}/installed/manifest.txt`)) else "missing"
	local beforeOnce = if runtime.isFile(`{wt.dir}/.once-runs`) then runtime.readFile(`{wt.dir}/.once-runs`) else "missing"
	report(
		initialSetup.ok and beforeInstalled == "v1" and beforeOnce == "x",
		"initial setup populates the ignored manifest copy and runs the step without paths once",
		`ok={initialSetup.ok}, summary={initialSetup.summary}, installed={beforeInstalled}, once={beforeOnce}`
	)

	-- Changing another file does not rerun the manifest setup step.
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, world\n")
	local otherBrief = { target = "example", commands = { 'test "$(tr -d "\\r\\n" < installed/manifest.txt)" = "v1"' } }
	local otherRes = gates.commands(gateCtx(f, "other-change", nil, { worktree = wt, brief = otherBrief }, initialPins))
	local otherDetails: any = otherRes.details or {}
	report(
		otherRes.ok
			and #(otherDetails.setup or {}) == 0
			and string.find(otherRes.summary, "ran again", 1, true) == nil
			and runtime.readFile(`{wt.dir}/.manifest-runs`) == "x"
			and runtime.readFile(`{wt.dir}/.once-runs`) == "x",
		"an attempt changing another file does not run the manifest setup step again",
		`summary={otherRes.summary}, manifestRuns={runtime.readFile(`{wt.dir}/.manifest-runs`)}`
	)

	-- Changing the manifest reruns setup-1 (not setup-2), passes Done when, and reports setup-1.
	runtime.writeFile(`{wt.dir}/src/manifest.txt`, "v2\n")
	local stillOldBeforeGate = trim(runtime.readFile(`{wt.dir}/installed/manifest.txt`)) == "v1"
	local manifestBrief = { target = "example", commands = { DONE_V2, DONE_NEW_OUT } }
	local rerunGate = gates.commands(gateCtx(f, "manifest-change", nil, { worktree = wt, brief = manifestBrief }, initialPins))
	local rerunDetails: any = rerunGate.details or {}
	local pinnedAfter: { string } = (rerunGate.pins and (rerunGate.pins :: any).setup and (rerunGate.pins :: any).setup.outputs) or {}
	report(
		stillOldBeforeGate
			and rerunGate.ok
			and #(rerunDetails.setup or {}) == 1
			and rerunDetails.setup[1].id == "setup-1"
			and rerunDetails.setup[1].status == "passed"
			and string.find(rerunGate.summary, "setup-1", 1, true) ~= nil
			and runtime.readFile(`{wt.dir}/.manifest-runs`) == "xx"
			and runtime.readFile(`{wt.dir}/.once-runs`) == "x"
			and table.find(pinnedAfter, "installed-v2/") ~= nil,
		"an attempt changing the manifest passes Done when because setup-1 ran again, setup-2 did not, and new ignored outputs are pinned",
		`summary={rerunGate.summary}, onceRuns={runtime.readFile(`{wt.dir}/.once-runs`)}, pins={table.concat(pinnedAfter, ",")}`
	)

	-- A failing rerun fails the gate with the step's output before running Done when.
	local failingTarget = runtime.jsonDecode(runtime.readFile(`{f.root}/targets/example.json`)) :: any
	failingTarget.setup = {
		{ cwd = ".", run = { "sh", "-c", "echo manifest install failed: missing pkg; exit 1" }, paths = { "src/manifest.txt" } },
	}
	runtime.writeFile(`{f.root}/targets/example.json`, runtime.jsonEncode(failingTarget))
	local failedRerun = gates.commands(gateCtx(f, "failing-rerun", nil, { worktree = wt, brief = manifestBrief }, initialPins))
	local failedDetails: any = failedRerun.details or {}
	local failedFeedback = table.concat(failedRerun.feedback or {}, "\n")
	report(
		not failedRerun.ok
			and string.find(failedRerun.summary, "setup-1", 1, true) ~= nil
			and string.find(failedRerun.summary, "missing pkg", 1, true) ~= nil
			and string.find(failedFeedback, "missing pkg", 1, true) ~= nil
			and #(failedDetails.commands or {}) == 0
			and #(failedDetails.setup or {}) == 1
			and failedDetails.setup[1].status == "failed",
		"a failing rerun fails the gate with the step's output and skips Done when",
		failedRerun.summary
	)

	-- A rerun that leaves a non-ignored change in the worktree fails the gate naming it.
	failingTarget.setup = {
		{ cwd = ".", run = { "sh", "-c", "printf stray > stray.txt" }, paths = { "src/manifest.txt" } },
	}
	runtime.writeFile(`{f.root}/targets/example.json`, runtime.jsonEncode(failingTarget))
	local dirtyRerun = gates.commands(gateCtx(f, "dirty-rerun", nil, { worktree = wt, brief = manifestBrief }, initialPins))
	if runtime.isFile(`{wt.dir}/stray.txt`) then
		runtime.removeFile(`{wt.dir}/stray.txt`)
	end
	local dirtyDetails: any = dirtyRerun.details or {}
	report(
		not dirtyRerun.ok
			and string.find(dirtyRerun.summary, "stray.txt", 1, true) ~= nil
			and #(dirtyDetails.commands or {}) == 0
			and table.find(dirtyDetails.changed or {}, "stray.txt") ~= nil,
		"a rerun that leaves a change git shows fails the gate naming the changed path",
		dirtyRerun.summary
	)

	-- Full siloed sprint: engineer changes manifest in silo, commands gate reruns setup
	-- in worktree, gives new outputs to gate silo, updates run.pins.setup.outputs, and
	-- the later siloed document node receives the newly pinned output.
	local sf = makeFixture({
		{ cwd = ".", run = { "sh", "-c", INSTALL_CMD }, paths = { "src/manifest.txt" } },
		{ cwd = ".", run = { "sh", "-c", ONCE_CMD } },
	})
	table.insert(made, sf)
	runtime.writeFile(sf.brief, briefText({ DONE_V2, DONE_NEW_OUT }))
	local wfFile = `{sf.base}/silo-setup-sprint.json`
	runtime.writeFile(
		wfFile,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = { "comments", "plan", "document-plan", "commit-docs", "commit-rules" },
			patch = {
				implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
				condense = { retries = 0 },
				document = { retries = 0, checks = { "document-paths" }, next = "review" },
			},
		})
	)
	local impl = registry()
	local created = workflow.create({
		file = wfFile,
		root = sf.root,
		runs = `{sf.base}/runs`,
		inputs = { brief = sf.brief },
		policy = "interactive",
		implementations = impl,
	})
	workflow.resume({ dir = created.dir, implementations = impl })
	local atImplement = workflow.read(created.dir)
	local implWorkspace = atImplement.awaiting and atImplement.awaiting.workspace
	local initialRunOutputs: { string } = (atImplement.run.pins and (atImplement.run.pins :: any).setup and (atImplement.run.pins :: any).setup.outputs) or {}
	report(
		atImplement.awaiting ~= nil
			and atImplement.awaiting.node == "implement"
			and typeof(implWorkspace) == "string"
			and runtime.isFile(`{implWorkspace}/installed/manifest.txt`)
			and trim(runtime.readFile(`{implWorkspace}/installed/manifest.txt`)) == "v1"
			and not runtime.isDir(`{implWorkspace}/installed-v2`)
			and table.find(initialRunOutputs, "installed/") ~= nil
			and table.find(initialRunOutputs, "installed-v2/") == nil,
		"the siloed engineer starts with the initial setup outputs before editing the manifest",
		`node={atImplement.awaiting and atImplement.awaiting.node or "none"}, outputs={table.concat(initialRunOutputs, ",")}`
	)

	-- Engineer edits src/manifest.txt in its silo and closes implement.
	runtime.writeFile(`{implWorkspace}/src/manifest.txt`, "v2\n")
	workspace.makeDirs(runtime :: any, `{implWorkspace}/.limen/local/run`)
	runtime.writeFile(
		`{implWorkspace}/.limen/local/run/commits.json`,
		runtime.jsonEncode({
			commits = { { message = "feat: update manifest to v2", files = { "src/manifest.txt" } } },
		})
	)
	workflow.resume({ dir = created.dir, closing = { by = "client" }, implementations = impl })
	local atCondense = workflow.read(created.dir)
	local implRecord = visit(atCondense, "implement")
	local cmdCheck = checkOf(implRecord, "commands")
	local updatedRunOutputs: { string } = (atCondense.run.pins and (atCondense.run.pins :: any).setup and (atCondense.run.pins :: any).setup.outputs) or {}
	report(
		implRecord ~= nil
			and implRecord.status == "passed"
			and cmdCheck ~= nil
			and cmdCheck.ok
			and cmdCheck.details.workspace == "silo"
			and #(cmdCheck.details.setup or {}) == 1
			and cmdCheck.details.setup[1].id == "setup-1"
			and string.find(cmdCheck.summary, "setup-1", 1, true) ~= nil
			and table.find(updatedRunOutputs, "installed-v2/") ~= nil,
		"a siloed role's commands gate reruns setup, gives the gate's silo the new output, and pins it on the run",
		`status={implRecord and implRecord.status or "none"}, check={cmdCheck and cmdCheck.summary or "none"}, outputs={table.concat(updatedRunOutputs, ",")}`
	)

	-- Close condense with a valid change-facts handoff so the run opens the siloed document node.
	local condenseWorkspace = atCondense.awaiting and atCondense.awaiting.workspace
	if atCondense.awaiting and atCondense.awaiting.node == "condense" and typeof(condenseWorkspace) == "string" then
		workspace.makeDirs(runtime :: any, `{condenseWorkspace}/.limen/local/run`)
		runtime.writeFile(
			`{condenseWorkspace}/.limen/local/run/handoff.json`,
			runtime.jsonEncode({
				behavior = "The manifest now selects version v2.",
				interfaces = runtime.jsonArray({}),
				constraints = runtime.jsonArray({}),
				decisions = runtime.jsonArray({}),
				open = runtime.jsonArray({}),
			})
		)
		workflow.resume({ dir = created.dir, closing = { by = "client" }, implementations = impl })
	end
	local atDocument = workflow.read(created.dir)
	local docWorkspace = atDocument.awaiting and atDocument.awaiting.workspace
	local docFiles = if atDocument.awaiting and atDocument.awaiting.node == "document"
		then workflow.files(created.dir, impl)
		else nil
	local docHasNewOutput = typeof(docWorkspace) == "string"
		and runtime.isFile(`{docWorkspace}/installed/manifest.txt`)
		and trim(runtime.readFile(`{docWorkspace}/installed/manifest.txt`)) == "v2"
		and runtime.isFile(`{docWorkspace}/installed-v2/mark.txt`)
		and trim(runtime.readFile(`{docWorkspace}/installed-v2/mark.txt`)) == "v2"
	local filesHideOutputs = docFiles ~= nil
		and table.find(docFiles, "installed/manifest.txt") == nil
		and table.find(docFiles, "installed-v2/mark.txt") == nil
	report(
		atDocument.awaiting ~= nil
			and atDocument.awaiting.node == "document"
			and docHasNewOutput
			and filesHideOutputs,
		"a later siloed node receives the newly pinned setup output and excludes it from readable files",
		`node={atDocument.awaiting and atDocument.awaiting.node or "none"}, hasNew={docHasNewOutput}, hidden={filesHideOutputs}`
	)

	-- Closing the later siloed node does not treat the newly pinned output as an unowned change.
	if atDocument.awaiting and atDocument.awaiting.node == "document" then
		workflow.resume({ dir = created.dir, closing = { by = "client" }, implementations = impl })
		local afterDoc = workflow.read(created.dir)
		local docRecord = visit(afterDoc, "document")
		report(
			docRecord ~= nil and docRecord.status == "passed" and afterDoc.awaiting ~= nil and afterDoc.awaiting.node == "review",
			"closing the later siloed node ignores the newly pinned setup output during copy-back",
			`doc={docRecord and docRecord.status or "none"}, awaiting={afterDoc.awaiting and afterDoc.awaiting.node or afterDoc.checkpoint.status}`
		)
	else
		report(false, "closing the later siloed node ignores the newly pinned setup output during copy-back", "run did not reach document")
	end

	cleanup(made, worktrees)
end
