--!strict
-- Checks for the implement node's check step and the preflight step:
--
--   * gates.commands (the implement node's "commands" check) runs the
--     brief's Done when commands in order and stops at the first one that
--     fails: the target's standing checks and every seated check never run,
--     so the attempt is reported with that one failure alone;
--   * the preflight node records, per base commit and exact command, the
--     exit code it observed, and reuses it (saying so in its summary)
--     instead of running the command again on a later preflight against the
--     same base commit; a different base commit always runs it fresh;
--   * the integrate node stages only the paths git reports as changed and
--     not ignored: a path git still calls ignored when staging is dropped
--     and noted, never fatal, and the rest of the accepted changes commit.
--
-- Run from tests/run, tests/only fast-checks, or directly:
--   lune run tests/fast-checks.luau

local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local modules = require("./modules")
local runner = require("./runner")
local runtime = require("@runtime")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local FIXTURE_SEAT = `{ROOT}/tests/fixtures/seats/packs/settings-gate`

local function write(path: string, contents: unknown)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(runtime :: any, parent)
	end
	local text = if typeof(contents) == "string" then contents else runtime.jsonEncode(contents) .. "\n"
	runtime.writeFile(path, text)
end

-- A seated check pack, duplicated from tests/command-logs.luau's helper of
-- the same name: a third use is the line to extract it to a shared place.
local function installSeatPack(rootDir: string, packId: string)
	local dest = `{rootDir}/packs/{packId}`
	fixtures.copyTree(FIXTURE_SEAT, dest)
	local manifest = runtime.jsonDecode(runtime.readFile(`{dest}/pack.json`)) :: { [string]: any }
	manifest.id = packId
	write(`{dest}/pack.json`, manifest)
	if not runtime.isFile(`{rootDir}/.luaurc`) then
		write(`{rootDir}/.luaurc`, { aliases = { runtime = `{ROOT}/src/runtime` } })
	end
end

local function gateCtx(f: fixtures.Fixture, state: { [string]: any }): workflow.DeterministicContext
	local runId = runner.uniqueId("fast-checks")
	return {
		state = state,
		inputs = {},
		run = { id = runId, root = f.root, dir = `{f.base}/runs/{runId}`, pins = {} } :: any,
		node = { id = "commands", kind = "gate" },
		tools = workflow.tools(function() end),
		handoffs = {},
	} :: any
end

local function run(report: Report)
	-- 1. Fail fast: a failing first Done when command stops the rest, and the
	-- target's standing check and seated check never run.
	do
		local secondRan = `{runtime.tempDir()}/limen-tests-fast-checks-{runner.uniqueId("second")}`
		local standingRan = `{runtime.tempDir()}/limen-tests-fast-checks-{runner.uniqueId("standing")}`
		local f = fixtures.new(nil, {
			checks = {
				{ id = "standing", cwd = ".", run = { "sh", "-c", `printf standing > "{standingRan}"` } },
			},
		})
		installSeatPack(f.root, "settings-gate")
		local targetPath = `{f.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["limen/settings-gate"] = { version = "0.1.0", settings = { fail = false, summary = "should never run" } },
		}
		write(targetPath, targetData)

		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = `{f.base}/example-runs/fail-fast`,
			branch = "limen/fail-fast",
		}) :: any
		local brief = { target = "example", commands = { "exit 1", `printf ran > "{secondRan}"` } }

		local result = gates.commands(gateCtx(f, { worktree = wt, brief = brief }))
		local details: any = result.details or {}
		report(
			not result.ok
				and string.find(result.summary, "1 of 2 Done when command(s) failed", 1, true) ~= nil
				and string.find(result.summary, "exit 1", 1, true) ~= nil
				and typeof(details.commands) == "table"
				and #details.commands == 1
				and typeof(details.checks) == "table"
				and #details.checks == 0
				and typeof(details.seated) == "table"
				and #details.seated == 0
				and not runtime.isFile(secondRan)
				and not runtime.isFile(standingRan),
			"a failing first Done when command stops the rest, and the target's standing check and seated check never run",
			`ok={tostring(result.ok)}, ran={if typeof(details.commands) == "table" then #details.commands else -1}, summary={result.summary}`
		)

		pcall(workspace.removeWorktree, runtime :: any, wt, true)
		pcall(workspace.remove, runtime, f.base)
		pcall(runtime.removeFile, secondRan)
		pcall(runtime.removeFile, standingRan)
	end

	-- 2. Preflight reuses a known result: the same base commit and exact command
	-- skip running it again and say so; a different base commit does not.
	do
		local f = fixtures.new(nil)
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = `{f.base}/example-runs/preflight-cache`,
			branch = "limen/preflight-cache",
		}) :: any
		local marker = `{f.base}/preflight-marker.txt`
		-- Counts its own runs in a file outside the worktree, so a skipped run
		-- (reused from the cache) is told apart from one that ran again.
		local command = `c=$(cat "{marker}" 2>/dev/null || echo 0); c=$((c+1)); printf '%s' "$c" > "{marker}"`
		local brief = { target = "example", commands = { command } }

		local function preflightCtx(runId: string, commit: string): workflow.DeterministicContext
			return {
				state = {
					worktree = { dir = wt.dir, env = wt.env, checkout = wt.checkout, branch = wt.branch, commit = commit },
					brief = brief,
				},
				inputs = {},
				run = { id = runId, root = f.root, dir = `{f.base}/runs/{runId}`, pins = {} } :: any,
				node = { id = "preflight", kind = "deterministic", role = "engineer" },
				tools = workflow.tools(function() end),
				handoffs = {},
			} :: any
		end

		local function markerValue(): string
			return if runtime.isFile(marker) then (string.gsub(runtime.readFile(marker), "%s+$", "")) else ""
		end

		local first = workNodes.preflight(preflightCtx(runner.uniqueId("preflight-a"), wt.commit))
		report(
			first.ok and markerValue() == "1" and string.find(first.summary, "reused", 1, true) == nil,
			"the first preflight on a base commit runs its Done when command and keeps the exit code it observed",
			`ok={tostring(first.ok)}, marker={markerValue()}, summary={first.summary}`
		)

		local second = workNodes.preflight(preflightCtx(runner.uniqueId("preflight-b"), wt.commit))
		report(
			second.ok and markerValue() == "1" and string.find(second.summary, "reused", 1, true) ~= nil,
			"a later preflight on the same base commit and the same command reuses the exit code instead of running it again, and says so in its summary",
			`ok={tostring(second.ok)}, marker={markerValue()}, summary={second.summary}`
		)

		local third = workNodes.preflight(preflightCtx(runner.uniqueId("preflight-c"), `{wt.commit}-different`))
		report(
			third.ok and markerValue() == "2" and string.find(third.summary, "reused", 1, true) == nil,
			"a preflight on a different base commit runs the command again rather than reusing another commit's result",
			`ok={tostring(third.ok)}, marker={markerValue()}, summary={third.summary}`
		)

		pcall(workspace.removeWorktree, runtime :: any, wt, true)
		pcall(workspace.remove, runtime, f.base)
		pcall(runtime.removeFile, marker)
	end

	-- 3. Integrate never stages an ignored path: one in its list is dropped and
	-- noted, never fatal, and the rest of the accepted changes still commit.
	do
		local f = fixtures.new(nil)
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = `{f.base}/example-runs/integrate-ignored`,
			branch = "limen/integrate-ignored",
		}) :: any
		runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello, world\n")
		runtime.writeFile(`{wt.dir}/src/extra.txt`, "extra work\n")

		-- A path standing in for one git status does not report (so never a real
		-- member of what integrate means to stage), injected here to prove the
		-- path list is defended at the `git add` boundary too, never fatal.
		local ignoredPath = "build/output.bin"
		local realRun = workflow.tools(function() end).run
		local tools = table.clone(workflow.tools(function() end)) :: any
		tools.run = function(program: string, args: { string }, options: any?): runtime.RunResult
			if program == "git" and args[1] == "-C" and args[2] == wt.dir then
				if args[3] == "status" then
					local result = realRun(program, args, options)
					if result.ok then
						return {
							ok = true,
							code = result.code,
							stdout = `{result.stdout}\0?? {ignoredPath}`,
							stderr = result.stderr,
						}
					end
					return result
				elseif args[3] == "add" then
					for _, arg in args do
						if arg == ignoredPath then
							return {
								ok = false,
								code = 1,
								stdout = "",
								stderr = `The following paths are ignored by one of your .gitignore files:\n{ignoredPath}\nhint: Use -f if you really want to add them.\nhint: Turn this message off by running "git config advice.addIgnoredFile false"\n`,
							}
						end
					end
				end
			end
			return realRun(program, args, options)
		end

		local runId = runner.uniqueId("integrate-ignored")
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
		local pins: any = result.pins or {}
		local integrated: any = pins.integrated or {}
		report(
			result.ok
				and string.find(result.summary, "dropped 1 ignored path(s)", 1, true) ~= nil
				and string.find(result.summary, ignoredPath, 1, true) ~= nil
				and string.find(committedFiles, "src/hello.txt", 1, true) ~= nil
				and string.find(committedFiles, "src/extra.txt", 1, true) ~= nil
				and typeof(integrated.droppedIgnored) == "table"
				and integrated.droppedIgnored[1] == ignoredPath,
			"integrate drops a path git calls ignored when staging, notes it in its summary and pins, and still commits the rest",
			`ok={tostring(result.ok)}, summary={result.summary}`
		)

		pcall(workspace.removeWorktree, runtime :: any, wt, true)
		pcall(workspace.remove, runtime, f.base)
	end
end

-- Support direct execution (`lune run tests/fast-checks.luau`) as well as
-- module loading from `tests/run.luau` and `tests/only.luau`.
if not modules.isLoading() then
	local suite = runner.new({ initialModule = "fast-checks" })
	suite.run("fast-checks", run)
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
