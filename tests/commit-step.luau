--!strict
-- The commit deterministic node checks what it made: it fails when the run's
-- branch holds no commit since its base, fails when anything outside `.limen/`
-- is left uncommitted in the worktree, and still passes a `nothing` plan when
-- an earlier commit on the branch exists. Also checks that `commits-exist` and
-- `tree-clean` left the workflow and built-in gates, that built-in claims live
-- in `src/gates`, and that old run records naming the two gates still build
-- and render.
--
-- Run from tests/run or tests/only commit-step.

local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local record = require("@planning/record")
local runner = require("./runner")
local runtime = require("@runtime")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local SPRINT = fixtures.SPRINT

local function makeCtx(
	f: fixtures.Fixture,
	wt: any,
	runWrapper: ((program: string, args: { string }, options: { cwd: string?, env: { [string]: string }? }?) -> runtime.RunResult)?
): workflow.DeterministicContext
	local wf = runtime.jsonDecode(runtime.readFile(SPRINT)) :: any
	local baseTools = workflow.tools(function() end)
	local tools: any = baseTools
	if runWrapper then
		tools = {
			run = runWrapper,
			readFile = baseTools.readFile,
			writeFile = baseTools.writeFile,
			isFile = baseTools.isFile,
			isDir = baseTools.isDir,
			makeDir = baseTools.makeDir,
			listDir = baseTools.listDir,
			removeDir = baseTools.removeDir,
			removeFile = baseTools.removeFile,
			rename = baseTools.rename,
			sha256 = baseTools.sha256,
			jsonEncode = baseTools.jsonEncode,
			jsonDecode = baseTools.jsonDecode,
			jsonArray = baseTools.jsonArray,
			tempDir = baseTools.tempDir,
			env = baseTools.env,
			log = baseTools.log,
			executable = baseTools.executable,
		}
	end
	local runId = runner.uniqueId("commit-step-test")
	return {
		state = { worktree = wt },
		inputs = { target = "example" },
		run = { id = runId, root = f.root, dir = `{f.base}/runs/{runId}`, workflow = wf, pins = {} } :: any,
		node = { id = "commit", kind = "deterministic", run = "commit" },
		tools = tools,
		handoffs = {},
	} :: any
end

local function writePlan(wtDir: string, body: { [string]: any })
	workspace.makeDirs(runtime :: any, `{wtDir}/.limen/local/run`)
	runtime.writeFile(`{wtDir}/.limen/.gitignore`, "*\n")
	runtime.writeFile(`{wtDir}/{workNodes.PLAN}`, runtime.jsonEncode(body))
end

return function(report: Report)
	local f = fixtures.new(nil)
	local wt = workspace.addWorktree(runtime :: any, {
		checkout = f.repo,
		base = "main",
		dir = `{f.base}/example-runs/commit-step`,
		branch = "limen/commit-step",
	}) :: any
	local shortBase = string.sub(wt.commit, 1, 7)

	-- Nothing plan on a branch with no commit since its base fails.
	writePlan(wt.dir, { commits = runtime.jsonArray({}), nothing = "No changes needed." })
	local noCommits = workNodes.commit(makeCtx(f, wt))
	local expectedNoCommits = `no commit on {wt.branch} since its base {shortBase}`
	report(
		not noCommits.ok and noCommits.summary == expectedNoCommits,
		"commit fails on a branch with no commit since its base, with the same summary",
		noCommits.summary
	)

	-- A clean commit plan commits and leaves only `.limen/`, passing the post-commit checks.
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, world\n")
	writePlan(wt.dir, { commits = { { message = "feat: say hello to the world", files = { "src/hello.txt" } } } })
	local clean = workNodes.commit(makeCtx(f, wt))
	report(
		clean.ok and string.find(clean.summary, "1 commit(s):", 1, true) == 1,
		"commit passes when it commits cleanly and leaves only .limen/",
		clean.summary
	)

	-- Nothing plan when an earlier commit exists on the branch still passes.
	local headBefore = string.gsub(fixtures.git(wt.dir, { "rev-parse", "HEAD" }).stdout, "%s+$", "")
	writePlan(wt.dir, { commits = runtime.jsonArray({}), nothing = "Already documented." })
	local nothingAfterCommit = workNodes.commit(makeCtx(f, wt))
	local headAfter = string.gsub(fixtures.git(wt.dir, { "rev-parse", "HEAD" }).stdout, "%s+$", "")
	report(
		nothingAfterCommit.ok
			and nothingAfterCommit.summary == 'nothing committed: "Already documented."'
			and headAfter == headBefore,
		"commit with nothing to commit passes when an earlier commit on the branch exists",
		nothingAfterCommit.summary
	)

	-- Leaving an uncommitted file after committing fails with the uncommitted summary.
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello again, world\n")
	writePlan(wt.dir, { commits = { { message = "feat: greet again", files = { "src/hello.txt" } } } })
	local dirty = workNodes.commit(makeCtx(f, wt, function(program: string, args: { string }, options: { cwd: string?, env: { [string]: string }? }?)
		local res = runtime.run(program, args, { cwd = options and options.cwd, env = options and options.env })
		if program == "git" and table.find(args, "commit") ~= nil and res.ok then
			runtime.writeFile(`{wt.dir}/stray.txt`, "left behind\n")
		end
		return res
	end))
	local left = if typeof(dirty.details) == "table" then (dirty.details :: any).left else nil
	report(
		not dirty.ok
			and dirty.summary == "1 change(s) left uncommitted: ?? stray.txt"
			and typeof(left) == "table"
			and left[1] == "?? stray.txt",
		"commit fails when it leaves a file uncommitted, with the same summary",
		dirty.summary
	)
	runtime.removeFile(`{wt.dir}/stray.txt`)

	-- The two gates are removed from built-ins and sprint.json; built-in claims live in src/gates.
	local wf = runtime.jsonDecode(runtime.readFile(SPRINT)) :: any
	local byId: { [string]: any } = {}
	for _, node in wf.nodes do
		byId[node.id] = node
	end
	local claimsOk = record.CLAIMS == gates.CLAIMS
		and gates.CLAIMS.commands == "Every Done when command passes"
		and gates.CLAIMS.ownership == "Every changed file is the role's to change"
		and gates.CLAIMS.paths == "No tool call a client reported named a path outside its worktree or workspace"
		and gates.CLAIMS["commits-exist"] == nil
		and gates.CLAIMS["tree-clean"] == nil
	report(
		gates.NAMES["commits-exist"] == nil
			and gates.NAMES["tree-clean"] == nil
			and byId["commits-exist"] == nil
			and byId["tree-clean"] == nil
			and byId["commit-docs"].next == "commit-rules"
			and byId["commit-rules"].next == "review"
			and claimsOk,
		"commits-exist and tree-clean are gone from gates and sprint.json, and built-in claims live in src/gates",
		`commit-docs.next={tostring(byId["commit-docs"] and byId["commit-docs"].next)}, commit-rules.next={tostring(byId["commit-rules"] and byId["commit-rules"].next)}`
	)

	-- An old run record naming the two removed gates still builds and renders.
	local oldView: workflow.View = {
		dir = `{f.base}/runs/old-record`,
		run = {
			id = "old-record",
			name = "sprint@0.6.0",
			file = SPRINT,
			root = f.root,
			inputs = { brief = f.brief },
			policy = "chained",
			runtime = "lune",
			started = "2026-12-19T00:00:00Z",
			pins = { closed = "2026-12-19" },
			workflow = {
				id = "sprint",
				version = "0.6.0",
				start = "commits-exist",
				nodes = {
					{ id = "commits-exist", kind = "gate", run = "commits-exist", next = "tree-clean" },
					{ id = "tree-clean", kind = "gate", run = "tree-clean" },
				},
			},
		},
		checkpoint = {
			status = "finished",
			sequence = 2,
			visits = { ["commits-exist"] = 1, ["tree-clean"] = 1 },
			cost = 0,
			state = {
				brief = { id = "say-hello", title = "Say hello", target = "example", role = "engineer", base = "main", workflow = "sprint", text = "" },
				sessions = { { output = "All commits are clean and nothing is left uncommitted." } },
			},
			handoffs = {},
			checked = {},
		},
		records = {
			{ n = 1, id = "commits-exist", kind = "gate", status = "passed", summary = "1 commit(s) since the base: abc1234 feat: say hello", seconds = 0.1 },
			{ n = 2, id = "tree-clean", kind = "gate", status = "passed", summary = "nothing left uncommitted", seconds = 0.1 },
		},
	}
	local builtOk, built = pcall(record.build, oldView, "record")
	local source = runtime.readFile(`{fixtures.ROOT}/packs/base/templates/record.md`)
	local renderedOk, rendered = false, ""
	if builtOk then
		renderedOk, rendered = pcall(record.render, built, source)
	end
	report(
		builtOk
			and renderedOk
			and string.find(rendered, "`commits-exist`", 1, true) ~= nil
			and string.find(rendered, "`tree-clean`", 1, true) ~= nil,
		"an old run record naming commits-exist and tree-clean still builds and renders without failing",
		if renderedOk then "built and rendered" else tostring(if not builtOk then built else rendered)
	)

	workspace.removeWorktree(runtime :: any, wt, true)
	workspace.remove(runtime, f.base)
end
