--!strict
-- Integrate decides a git command's success by its exit code alone, never by
-- stderr content, so a warning (such as git's own CRLF-conversion notice)
-- never stops a run; `stop` is accepted as an answer at a client wait,
-- stopping the run exactly as `--stop` does and never opening a client; and
-- `runs prune --target <id>` finds a target seated through its own
-- `.limen/limen.json` the way `schema.load.targetForDir` does, not only
-- `targets/<id>.json`.
--
-- Run from tests/run. No real client is ever started.

local fixtures = require("./fixtures/sprint/fixture")
local runs = require("@runs")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

return function(report: Report)
	-- 1. A git command's success is decided by its exit code alone: a warning
	-- on stderr, with exit 0, never fails the stage, and never a commit.
	do
		local f = fixtures.new(nil)
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = `{f.base}/example-runs/integrate-warning`,
			branch = "limen/integrate-warning",
		}) :: any
		runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, world\n")

		local realRun = workflow.tools(function() end).run
		local tools = table.clone(workflow.tools(function() end)) :: any
		tools.run = function(program: string, args: { string }, options: any?): runtime.RunResult
			if program == "git" and args[1] == "-C" and args[2] == wt.dir and args[3] == "add" then
				-- Stages the file for real, so integrate has something to commit,
				-- and reports the warning git itself prints on stderr with exit 0,
				-- which `ok` alone (false here) would wrongly read as failure.
				realRun(program, args, options)
				return {
					ok = false,
					code = 0,
					stdout = "",
					stderr = "warning: in the working copy of 'src/hello.txt', LF will be replaced by CRLF the next time Git touches it\n",
				}
			end
			return realRun(program, args, options)
		end

		local runId = "integrate-warning"
		local ctx = {
			state = {
				worktree = wt,
				brief = { target = "example", title = "Add greeting" },
				lastAnswer = { node = "review", option = "accept" },
			},
			inputs = {},
			run = { id = runId, root = f.root, dir = `{f.base}/runs/{runId}`, pins = {} } :: any,
			node = { id = "integrate", kind = "deterministic" },
			tools = tools,
			handoffs = {},
		} :: any

		local result = workNodes.integrate(ctx)
		local committedFiles = fixtures.git(wt.dir, { "diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD" }).stdout
		report(
			result.ok and string.find(committedFiles, "src/hello.txt", 1, true) ~= nil,
			"a git command's success is decided by its exit code alone, so a warning on stderr with exit 0 never fails the stage",
			`ok={tostring(result.ok)}, summary={result.summary}`
		)

		pcall(workspace.removeWorktree, runtime :: any, wt, true)
		pcall(workspace.remove, runtime, f.base)
	end

	-- 2. `stop` is accepted as an answer at a client wait: no session opens,
	-- and the run records `stopped`.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wf = shared.implementOnlyWorkflow(f)
		local started = shared.start(f, "interactive", wf, impl)
		local dir = started.dir

		local view, refused = workflow.resume({
			dir = dir,
			answer = "stop",
			implementations = impl,
			log = function(_line: string) end,
		})
		report(
			view ~= nil and view.checkpoint.status == "stopped" and refused == nil,
			"`stop` is accepted as an answer at a client wait, stopping the run as `--stop` does, with no session opened",
			`view={tostring(view ~= nil)}, status={if view then view.checkpoint.status else "nil"}, refused={tostring(refused)}`
		)

		local tree = view and view.checkpoint.state.worktree
		if tree then
			pcall(workspace.removeWorktree, runtime :: any, tree :: any, true)
		end
		pcall(workspace.remove, runtime, f.base)
	end

	-- 3. `runs prune --target <id>` finds a target seated through its own
	-- `.limen/limen.json`, not only `targets/<id>.json`.
	do
		local f = fixtures.new(nil)
		local seatDir = `{f.base}/seated-project`
		workspace.makeDirs(runtime :: any, `{seatDir}/.limen`)
		local sourceTarget = runtime.jsonDecode(runtime.readFile(`{f.root}/targets/example.json`)) :: any
		sourceTarget.id = "seated-example"
		sourceTarget.path = "."
		runtime.writeFile(`{seatDir}/.limen/limen.json`, runtime.jsonEncode(sourceTarget))

		local code = runs.command({ "prune", "--target", "seated-example" }, f.root, {
			cliRoot = f.root,
			cwd = seatDir,
			runs = `{f.base}/pruned-runs`,
		})
		report(
			code ~= 2,
			"`runs prune --target <id>` finds a target seated through its own `.limen/limen.json`, the way `schema.load.targetForDir` does",
			`code={code}`
		)

		pcall(workspace.remove, runtime, f.base)
	end
end
