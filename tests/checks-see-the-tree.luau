--!strict
-- Target standing checks judge the whole worktree, whatever a role may read:
--
--   * for a role that may read only docs/, Done when commands run in the
--     role's silo while target checks run from the worktree with its env;
--   * a target check reading a file outside docs/ passes when that file is
--     right and fails when it is wrong, while Done when passes in the silo;
--   * the silo is removed before target checks run and stays gone after;
--   * the gate reports the silo for Done when and the worktree for checks;
--   * a role that may read everything runs both from the worktree.
--
-- Run from tests/run or tests/only checks-see-the-tree.

local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local runner = require("./runner")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local function checkById(results: { any }?, id: string): any
	for _, entry in results or {} do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

local function gateCtx(f: fixtures.Fixture, runId: string, role: string, state: { [string]: any }): workflow.DeterministicContext
	local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any
	return {
		state = state,
		inputs = {},
		run = { id = runId, root = f.root, dir = `{f.base}/runs/{runId}`, workflow = wf, pins = {} } :: any,
		node = { id = "commands", kind = "gate", role = role },
		tools = workflow.tools(function() end),
		handoffs = {},
	} :: any
end

return function(report: Report)
	local runId = runner.uniqueId("checks-see-the-tree")
	local siloDir = `{string.gsub(runtime.tempDir(), "\\", "/")}/limen/{runId}/commands/commands`

	local f = fixtures.new(nil, {
		checks = {
			{
				id = "outside-docs",
				cwd = ".",
				run = { "sh", "-c", 'test "$(cat src/hello.txt)" = "hello" && test -n "$EXAMPLE_MARK"' },
			},
			{
				id = "silo-already-removed",
				cwd = ".",
				run = { "sh", "-c", `test ! -d "{siloDir}"` },
			},
		},
	})

	-- Configure the fixture's pack so docs-writer reads only docs/ and
	-- engineer reads every tracked file in the tree.
	local packDir = `{f.root}/packs/example`
	runtime.writeFile(
		`{packDir}/roles/engineer.json`,
		runtime.jsonEncode({
			id = "engineer",
			label = "Engineer",
			audience = "The people who build the example",
			owns = { example = { "src/**", "build.luau", "README.md" } },
			reads = { targets = { example = { "**" } }, pack = { "roles/engineer.json" } },
			forbids = { paths = { example = { "secrets/**" } }, vocabulary = {} },
			exposes = { example = { "build.luau" } },
		})
	)
	runtime.writeFile(
		`{packDir}/roles/docs-writer.json`,
		runtime.jsonEncode({
			id = "docs-writer",
			label = "Docs writer",
			audience = "The people who document the example",
			owns = { example = { "docs/**" } },
			reads = { targets = { example = { "docs/**" } }, pack = { "roles/docs-writer.json" } },
			forbids = { paths = { example = { "src/**", "build.luau", "README.md" } }, vocabulary = {} },
			exposes = { example = { "docs/**" } },
		})
	)
	local packData = runtime.jsonDecode(runtime.readFile(`{packDir}/pack.json`)) :: any
	packData.roles = { "roles/engineer.json", "roles/docs-writer.json" }
	runtime.writeFile(`{packDir}/pack.json`, runtime.jsonEncode(packData))

	local wtDir = `{f.base}/example-runs/checks-see-the-tree`
	local wt = workspace.addWorktree(runtime :: any, {
		checkout = f.repo,
		base = "main",
		dir = wtDir,
		branch = "limen/checks-see-the-tree",
		env = { EXAMPLE_MARK = "{worktree}/mark" },
	}) :: any

	-- Edit docs/guide.md as the docs-writer would.
	runtime.writeFile(`{wt.dir}/docs/guide.md`, "# Guide\n\nUpdated for readers.\n")

	local docsBrief = {
		target = "example",
		commands = {
			'grep -q "Updated for readers." docs/guide.md',
			"test ! -f src/hello.txt",
		},
	}

	-- 1. Siloed role: Done when passes in the silo, target check reads outside docs/
	--    from the worktree with its env, and the silo is already removed.
	local passRes = gates.commands(gateCtx(f, runId, "docs-writer", { worktree = wt, brief = docsBrief }))
	local passDetails: any = passRes.details or {}
	local passOutside = checkById(passDetails.checks, "outside-docs")
	local passNoSilo = checkById(passDetails.checks, "silo-already-removed")
	report(
		passRes.ok
			and passDetails.workspace == "silo"
			and passDetails.checksWorkspace == "worktree"
			and passOutside ~= nil and passOutside.status == "passed"
			and passNoSilo ~= nil and passNoSilo.status == "passed"
			and string.find(passRes.summary, "in a silo of what docs-writer may read", 1, true) ~= nil
			and string.find(passRes.summary, "in the worktree", 1, true) ~= nil
			and not runtime.isDir(siloDir),
		"for a role that reads only docs/, Done when runs in the silo while target checks run in the worktree after the silo is removed",
		passRes.summary
	)

	-- 2. Same siloed role, but the file outside docs/ is wrong: Done when still
	--    passes in the silo while the target check fails in the worktree.
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "wrong\n")
	local failRes = gates.commands(gateCtx(f, runId, "docs-writer", { worktree = wt, brief = docsBrief }))
	runtime.writeFile(`{wt.dir}/src/hello.txt`, "hello\n")
	local failDetails: any = failRes.details or {}
	local failOutside = checkById(failDetails.checks, "outside-docs")
	local failFeedback = table.concat(failRes.feedback or {}, "\n")
	report(
		not failRes.ok
			and failDetails.workspace == "silo"
			and failDetails.checksWorkspace == "worktree"
			and failOutside ~= nil and failOutside.status == "failed"
			and string.find(failRes.summary, "2 Done when command(s) passed, in a silo of what docs-writer may read", 1, true) ~= nil
			and string.find(failRes.summary, "1 of 2 target check(s) failed (outside-docs), in the worktree", 1, true) ~= nil
			and string.find(failFeedback, "target check outside-docs failed", 1, true) ~= nil
			and not runtime.isDir(siloDir),
		"when a file outside docs/ is wrong, the target check fails in the worktree while Done when still passes in the silo",
		failRes.summary
	)

	-- 3. Role reading everything: both Done when and target checks run from the worktree.
	local fullBrief = {
		target = "example",
		commands = {
			'test "$(cat src/hello.txt)" = "hello"',
			'grep -q "Updated for readers." docs/guide.md',
		},
	}
	local fullRes = gates.commands(gateCtx(f, runId, "engineer", { worktree = wt, brief = fullBrief }))
	local fullDetails: any = fullRes.details or {}
	local fullOutside = checkById(fullDetails.checks, "outside-docs")
	report(
		fullRes.ok
			and fullDetails.workspace == "worktree"
			and fullDetails.checksWorkspace == "worktree"
			and fullOutside ~= nil and fullOutside.status == "passed"
			and string.find(fullRes.summary, "silo", 1, true) == nil
			and not runtime.isDir(siloDir),
		"a role that may read everything still runs both Done when and target checks from the worktree",
		fullRes.summary
	)

	workspace.removeWorktree(runtime :: any, wt, true)
	workspace.remove(runtime, f.base)
end
