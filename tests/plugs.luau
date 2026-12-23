--!strict
-- Scripted gate checks (plugs) and gate snapshots: a gate node whose `run` is
-- a list of strings gets a snapshot written outside the worktree, has `{limen}`
-- and `{snapshot}` replaced, runs from the worktree, and is judged by exit
-- code (0 passes, 1 fails with stdout line 1 as summary and remaining
-- non-empty lines as feedback, any other code fails as "the check could not
-- run" with stderr lines as findings); the written snapshot matches
-- schemas/snapshot.json. Run from tests/run or tests/only plugs.

local fixtures = require("./fixtures/sprint/fixture")
local nodes = require("./fixtures/workflows/nodes")
local record = require("@planning/record")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	runtime.makeDir(dir)
	return dir
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function recordOf(view: workflow.View, id: string): workflow.NodeRecord?
	for _, entry in view.records do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

return function(report: Report)
	local base = scratch("plugs")
	local scriptsDir = `{base}/scripts`
	runtime.makeDir(scriptsDir)
	-- Point @runtime at this repository's src/runtime so throwaway scripts stay
	-- runtime-neutral and never import runtime-specific modules directly.
	runtime.writeFile(`{base}/.luaurc`, runtime.jsonEncode({ aliases = { runtime = `{ROOT}/src/runtime` } }))

	-- Throwaway scripts covering pass, fail with findings, exit 2, and placeholder/cwd echo.
	local passScript = `{scriptsDir}/pass.luau`
	runtime.writeFile(passScript, 'local runtime = require("@runtime")\nruntime.print("all checks passed cleanly")\n')

	local failScript = `{scriptsDir}/fail.luau`
	runtime.writeFile(
		failScript,
		table.concat({
			'local runtime = require("@runtime")',
			'local marker = runtime.args[1]',
			'if marker and runtime.isFile(marker) then',
			'	runtime.print("fixed on retry")',
			'	runtime.exit(0)',
			'end',
			'runtime.print("two things need fixing\\n\\nfirst finding on line 1\\n   \\nsecond finding on line 2")',
			'runtime.exit(1)',
		}, "\n") .. "\n"
	)

	local brokenScript = `{scriptsDir}/broken.luau`
	runtime.writeFile(
		brokenScript,
		table.concat({
			'local runtime = require("@runtime")',
			'runtime.print("stdout should be ignored on exit 2")',
			'runtime.eprint("missing dependency\\n\\ncannot open input")',
			'runtime.exit(2)',
		}, "\n") .. "\n"
	)

	local echoScript = `{scriptsDir}/echo.luau`
	runtime.writeFile(
		echoScript,
		table.concat({
			'local runtime = require("@runtime")',
			'local outFile = runtime.args[1]',
			'local payload = {',
			'	limen = runtime.args[2],',
			'	snapshot = runtime.args[3],',
			'	cwd = runtime.cwd(),',
			'}',
			'runtime.writeFile(outFile, runtime.jsonEncode(payload))',
			'runtime.print("placeholders checked")',
		}, "\n") .. "\n"
	)

	local function runWorkflow(wf: { [string]: any }, registry: workflow.Implementations, root: string?): workflow.View
		local runs = `{base}/runs-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
		runtime.makeDir(runs)
		local wfFile = `{runs}/workflow.json`
		runtime.writeFile(wfFile, runtime.jsonEncode(wf))
		local created = workflow.create({
			file = wfFile,
			root = root or ROOT,
			runs = runs,
			inputs = {},
			implementations = registry,
		})
		local view = workflow.resume({ dir = created.dir, implementations = registry }) :: workflow.View
		for _ = 1, 20 do
			if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
				break
			end
			view = workflow.resume({ dir = created.dir, closing = { by = "runner" }, implementations = registry }) :: workflow.View
		end
		return view
	end

	-- 1. Validation accepts a list `run` on a gate node and refuses empty lists or non-gate list runs.
	local emptyRegistry = workflow.implementations()
	local validGate, validIssues = workflow.validate({
		id = "plug-valid",
		version = "0.1.0",
		start = "check",
		nodes = {
			{ id = "check", kind = "gate", run = { runtime.executable, "run", passScript, "{snapshot}" } },
		},
	}, emptyRegistry, ROOT)
	report(validGate ~= nil, "workflow validation accepts a gate node whose run is a list of strings without a registered built-in", joined(validIssues))

	local _, emptyListIssues = workflow.validate({
		id = "plug-empty",
		version = "0.1.0",
		start = "check",
		nodes = {
			{ id = "check", kind = "gate", run = {} },
		},
	}, emptyRegistry, ROOT)
	report(#emptyListIssues > 0, "workflow validation refuses a gate node with an empty command list", joined(emptyListIssues))

	local _, detListIssues = workflow.validate({
		id = "det-list",
		version = "0.1.0",
		start = "step",
		nodes = {
			{ id = "step", kind = "deterministic", run = { runtime.executable, "run", passScript } },
		},
	}, emptyRegistry, ROOT)
	report(#detListIssues > 0, "workflow validation refuses a command list on a deterministic node", joined(detListIssues))

	local validClaim, validClaimIssues = workflow.validate({
		id = "plug-claim",
		version = "0.1.0",
		start = "check",
		nodes = {
			{ id = "check", kind = "gate", run = { runtime.executable, "run", passScript, "{snapshot}" }, claim = "Every custom check passes" },
		},
	}, emptyRegistry, ROOT)
	report(validClaim ~= nil, "workflow validation accepts an optional claim on a gate node", joined(validClaimIssues))

	local _, detClaimIssues = workflow.validate({
		id = "det-claim",
		version = "0.1.0",
		start = "step",
		nodes = {
			{ id = "step", kind = "deterministic", run = "step", claim = "Only gates have claims" },
		},
	}, nil, ROOT)
	report(#detClaimIssues > 0, "workflow validation refuses claim on a non-gate node", joined(detClaimIssues))

	-- 2. Pass (exit 0): summary is the first line of stdout.
	local passView = runWorkflow({
		id = "plug-pass",
		version = "0.1.0",
		start = "pass-gate",
		nodes = {
			{ id = "pass-gate", kind = "gate", run = { runtime.executable, "run", passScript, "{snapshot}" } },
		},
	}, emptyRegistry)
	local passRec = recordOf(passView, "pass-gate")
	report(
		passView.checkpoint.status == "finished"
			and passRec ~= nil
			and passRec.status == "passed"
			and passRec.summary == "all checks passed cleanly",
		"exit code 0 passes the gate with the first line of stdout as its summary",
		if passRec then `{passRec.status}: {passRec.summary}` else "no record"
	)

	-- 3. Fail with findings (exit 1): line 1 is summary, remaining non-empty lines are feedback to the agent.
	local marker = `{base}/fixed.flag`
	local seenFeedback: { string } = {}
	local retryRegistry = workflow.implementations()
	workflow.register(retryRegistry, "agent", "worker", nodes.pulled(function(ctx: workflow.AgentContext): workflow.Result
		if ctx.attempt == 2 then
			seenFeedback = table.clone(ctx.feedback)
			runtime.writeFile(marker, "fixed\n")
		end
		return { ok = true, summary = `attempt {ctx.attempt}` }
	end))
	local failView = runWorkflow({
		id = "plug-fail",
		version = "0.1.0",
		start = "work",
		nodes = {
			{ id = "work", kind = "agent", run = "worker", retries = 1, checks = { "lint" }, next = "lint" },
			{ id = "lint", kind = "gate", run = { runtime.executable, "run", failScript, marker, "{snapshot}" } },
		},
	}, retryRegistry)
	local workRec = recordOf(failView, "work")
	local firstCheck = if workRec and workRec.checks then workRec.checks[1] else nil
	local secondCheck = if workRec and workRec.checks then workRec.checks[2] else nil
	report(
		failView.checkpoint.status == "finished"
			and firstCheck ~= nil
			and not firstCheck.ok
			and firstCheck.summary == "two things need fixing"
			and #seenFeedback == 2
			and seenFeedback[1] == "first finding on line 1"
			and seenFeedback[2] == "second finding on line 2"
			and secondCheck ~= nil
			and secondCheck.ok
			and secondCheck.summary == "fixed on retry",
		"exit code 1 fails with stdout line 1 as summary and every other non-empty line as agent feedback",
		`attempt1={if firstCheck then firstCheck.summary else "none"}; feedback={table.concat(seenFeedback, " | ")}; attempt2={if secondCheck then secondCheck.summary else "none"}`
	)

	-- 4. Exit code 2: summary is "the check could not run" and stderr lines are findings/feedback.
	local brokenFeedback: { string } = {}
	local brokenRegistry = workflow.implementations()
	workflow.register(brokenRegistry, "agent", "worker", nodes.pulled(function(ctx: workflow.AgentContext): workflow.Result
		if ctx.attempt == 2 then
			brokenFeedback = table.clone(ctx.feedback)
		end
		return { ok = true, summary = `attempt {ctx.attempt}` }
	end))
	local brokenView = runWorkflow({
		id = "plug-broken",
		version = "0.1.0",
		start = "work",
		nodes = {
			{ id = "work", kind = "agent", run = "worker", retries = 1, checks = { "broken" }, next = "broken" },
			-- Always run under lune: Lute 1.0.0 has no stderr writer (runtime.lacks.stderr).
			{ id = "broken", kind = "gate", run = { "lune", "run", brokenScript, "{snapshot}" } },
		},
	}, brokenRegistry)
	local brokenRec = recordOf(brokenView, "broken")
	local brokenDetails: any = if brokenRec then brokenRec.details else nil
	report(
		brokenView.checkpoint.status == "stopped"
			and brokenRec ~= nil
			and brokenRec.status == "failed"
			and brokenRec.summary == "the check could not run"
			and #brokenFeedback == 2
			and brokenFeedback[1] == "missing dependency"
			and brokenFeedback[2] == "cannot open input"
			and typeof(brokenDetails) == "table"
			and brokenDetails.code == 2,
		'exit code 2 fails with summary "the check could not run" and stderr lines as findings',
		`summary={if brokenRec then brokenRec.summary else "none"}; feedback={table.concat(brokenFeedback, " | ")}`
	)

	-- 5. Placeholders ({limen}, {snapshot}), working directory (worktree), and
	-- snapshot contents matching schemas/snapshot.json on a real fixture worktree.
	local f = fixtures.new(nil)
	local wt = workspace.addWorktree(runtime :: any, {
		checkout = f.repo,
		base = "main",
		dir = `{f.base}/example-runs/plug-snap`,
		branch = "limen/plug-snap",
	}) :: any
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, plugs\n")
	runtime.writeFile(`{wt.dir}/src/with spaces.luau`, "-- hello\nreturn 1\n")

	local echoOut = `{base}/echo.json`
	local snapRegistry = workflow.implementations()
	workflow.register(snapRegistry, "deterministic", "seed", function(ctx: workflow.DeterministicContext): workflow.Result
		ctx.state.worktree = wt
		ctx.state.brief = { target = "example", role = "engineer", path = f.brief }
		ctx.state.sessions = {
			{
				node = "work",
				attempt = 1,
				events = {
					{ kind = "call", id = "1", tool = "Read", input = {}, paths = { `{wt.dir}/src/hello.txt` } },
				},
			},
		}
		return {
			ok = true,
			summary = "seeded",
			handoff = { behavior = "Says hello.", interfaces = {}, constraints = {}, decisions = {}, open = {} },
		}
	end)
	workflow.register(snapRegistry, "agent", "worker", nodes.pulled(function(_ctx: workflow.AgentContext): workflow.Result
		return { ok = true, summary = "worked" }
	end))
	local snapView = runWorkflow({
		id = "plug-snapshot",
		version = "0.1.0",
		start = "seed",
		nodes = {
			{ id = "seed", kind = "deterministic", run = "seed", handoff = { to = "work", schema = "change-facts" }, next = "work" },
			{ id = "work", kind = "agent", run = "worker", role = "engineer", receives = { "seed" }, checks = { "inspect" }, next = "inspect" },
			{ id = "inspect", kind = "gate", run = { runtime.executable, "run", echoScript, echoOut, "{limen}", "{snapshot}" } },
		},
	}, snapRegistry, f.root)

	local echoed = if runtime.isFile(echoOut) then runtime.jsonDecode(runtime.readFile(echoOut)) :: any else {}
	local expectedSnap = `{snapView.dir}/snapshots/inspect-1.json`
	local norm = function(p: string): string
		return string.lower((string.gsub(string.gsub(p, "\\", "/"), "/+$", "")))
	end
	report(
		norm(echoed.limen or "") == norm(ROOT)
			and norm(echoed.snapshot or "") == norm(expectedSnap)
			and norm(echoed.cwd or "") == norm(wt.dir),
		"{limen} is replaced with limen's root, {snapshot} with runs/<run>/snapshots/<node>-<attempt>.json, and the command runs from the worktree",
		`limen={tostring(echoed.limen)}; snapshot={tostring(echoed.snapshot)}; cwd={tostring(echoed.cwd)}`
	)

	local snapExists = runtime.isFile(expectedSnap)
	local wtStatus = fixtures.git(wt.dir, { "status", "--short" }).stdout
	report(
		snapExists and string.find(wtStatus, "inspect-1.json", 1, true) == nil,
		"the snapshot is written outside the worktree so git status never sees it",
		`exists={tostring(snapExists)}; status={(string.gsub(wtStatus, "\n", "; "))}`
	)

	-- Validate the written snapshot against schemas/snapshot.json and schema.validate.snapshot.
	local glossary = schema.load.glossary("schemas")
	local loadedSchemas = schema.load.schemas("schemas")
	local snapshotSchema = if loadedSchemas then loadedSchemas["snapshot.json"] else nil
	local snapData = if snapExists then runtime.jsonDecode(runtime.readFile(expectedSnap)) :: any else {}
	local schemaIssues: { string }?, schemaErrs: { string }
	if snapshotSchema and glossary and loadedSchemas then
		schemaIssues, schemaErrs = schema.checker.check(snapshotSchema, snapData, { root = "snapshot", glossary = glossary, schemas = loadedSchemas })
	else
		schemaIssues, schemaErrs = nil, { "schemas/snapshot.json did not load" }
	end
	local validated, luauIssues = schema.validate.snapshot(snapData)
	report(
		#schemaErrs == 0 and schemaIssues ~= nil and #schemaIssues == 0 and validated ~= nil and #luauIssues == 0,
		"the written snapshot matches schemas/snapshot.json and schema.validate.snapshot",
		`schemaErrs={joined(schemaErrs)}; schemaIssues={joined(schemaIssues)}; luauIssues={joined(luauIssues)}`
	)

	local changedByPath: { [string]: string } = {}
	for _, entry in snapData.changed or {} do
		changedByPath[entry.path] = entry.code
	end
	local headSha = string.gsub(fixtures.git(wt.dir, { "rev-parse", "HEAD" }).stdout, "%s+$", "")
	report(
		snapData.version == 1
			and snapData.run == snapView.run.id
			and snapData.node == "inspect"
			and snapData.attempt == 1
			and norm(snapData.worktree or "") == norm(wt.dir)
			and snapData.base == wt.commit
			and snapData.head == headSha
			and changedByPath["src/hello.txt"] == " M"
			and changedByPath["src/with spaces.luau"] == "??"
			and #(snapData.paths or {}) == 1
			and snapData.paths[1] == `{wt.dir}/src/hello.txt`
			and typeof(snapData.role) == "table"
			and snapData.role.id == "engineer"
			and #(snapData.role.owns or {}) > 0
			and typeof(snapData.policies) == "table"
			and typeof(snapData.policies.commits) == "table"
			and norm(snapData.brief or "") == norm(f.brief)
			and norm(snapData.plan or "") == norm(`{wt.dir}/.limen/local/run/commits.json`)
			and norm(snapData.handoff or "") == norm(`{snapView.dir}/handoffs/seed.json`)
			and typeof(snapData.receiver) == "table"
			and snapData.receiver.node == "work"
			and typeof(snapData.receiver.role) == "table"
			and snapData.receiver.role.id == "engineer"
			and #(snapData.receiver.roles or {}) >= 1,
		"the snapshot holds version, run, node, attempt, worktree, base, head, changed (with spaces unquoted), paths, role scope, composed policies, brief, plan, handoff and receiver",
		runtime.jsonEncode({
			version = snapData.version,
			node = snapData.node,
			attempt = snapData.attempt,
			changed = snapData.changed,
			paths = snapData.paths,
			role = snapData.role and snapData.role.id,
			hasCommitsPolicy = snapData.policies and snapData.policies.commits ~= nil,
			brief = snapData.brief ~= nil,
			plan = snapData.plan ~= nil,
			handoff = snapData.handoff ~= nil,
			receiver = snapData.receiver and snapData.receiver.node,
		})
	)

	-- 6. A run's record shows a gate node's own claim when it has one, and uses
	-- BUILTIN_CLAIMS only for built-in gates (never matching a script gate by id).
	local claimRegistry = workflow.implementations()
	workflow.register(claimRegistry, "gate", "commands", function(): workflow.Result
		return { ok = true, summary = "built-in passed" }
	end)
	local claimView = runWorkflow({
		id = "plug-claims",
		version = "0.1.0",
		start = "custom-plug",
		nodes = {
			{
				id = "custom-plug",
				kind = "gate",
				run = { runtime.executable, "run", passScript, "{snapshot}" },
				claim = "Every custom invariant holds",
				next = "comments",
			},
			{
				id = "comments",
				kind = "gate",
				run = { runtime.executable, "run", passScript, "{snapshot}" },
				next = "builtin-commands",
			},
			{
				id = "builtin-commands",
				kind = "gate",
				run = "commands",
			},
		},
	}, claimRegistry)
	local built = record.build(claimView, "record")
	local claimsById: { [string]: string } = {}
	for _, row in built.gates or {} do
		claimsById[row.id] = row.claim
	end
	report(
		claimsById["custom-plug"] == "Every custom invariant holds"
			and claimsById.comments == "The gate comments passes"
			and claimsById["builtin-commands"] == record.CLAIMS.commands,
		"a run's record shows a gate node's own claim, never matches a script gate to BUILTIN_CLAIMS by id, and keeps built-in claims for built-in gates",
		runtime.jsonEncode(claimsById)
	)

	workspace.removeWorktree(runtime :: any, wt, true)
	workspace.remove(runtime, f.base)
	workspace.remove(runtime, base)
end
