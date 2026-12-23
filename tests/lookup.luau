--!strict
-- A run names its brief by the path it started from, in queued/, and the
-- brief moves to active/ when the run starts. What the brief leads to must
-- still be found once the run is resumed: on a fixture target whose pack
-- overrides the sprint workflow, a run started through limen work and paused
-- at its first agent node resumes with a launcher, and its inputs, as a
-- resumed run holds them, still lead to the target's workflow override.
--
-- Run from tests/run. The launcher part runs on Lune.

local fixtures = require("./fixtures/sprint/fixture")
local lookup = require("@planning/lookup")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

return function(report: Report)
	local f = fixtures.new(nil)
	fixtures.fastScripted(f, "scripted", "good")
	-- The fixture's pack overrides the sprint workflow.
	local packDir = `{f.root}/packs/example`
	workspace.makeDirs(runtime :: any, `{packDir}/workflows`)
	local removed = table.clone(shared.IMPLEMENT_ONLY_REMOVE :: { string })
	table.insert(removed, "plan")
	runtime.writeFile(
		`{packDir}/workflows/sprint.json`,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = removed,
			patch = {
				worktree = { next = "implement" },
				implement = { retries = 0, checks = { "ownership", "paths" } },
				commit = { next = "review" },
			},
		})
	)
	local pack = runtime.jsonDecode(runtime.readFile(`{packDir}/pack.json`)) :: any
	pack.workflows = { sprint = "workflows/sprint.json" }
	runtime.writeFile(`{packDir}/pack.json`, runtime.jsonEncode(pack))
	local override = `{packDir}/workflows/sprint.json`

	local function child(verb: string, args: { string }): runtime.RunResult
		local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "" } })
	end
	local started = child("work", { "start", f.brief, "--policy", "chained" })
	local id = ""
	for _, name in runtime.listDir(`{f.base}/runs`) do
		if runtime.isFile(`{f.base}/runs/{name}/run.json`) then
			id = name
		end
	end
	local dir = `{f.base}/runs/{id}`
	local view = workflow.read(dir)
	local active = (string.gsub(f.brief, "/queued/", "/active/"))
	report(
		started.ok
			and view.awaiting ~= nil
			and view.awaiting.node == "implement"
			and not runtime.isFile(f.brief)
			and runtime.isFile(active)
			and view.run.inputs.brief == f.brief,
		"a run started on a queued brief pauses at its first agent node, its brief moved to active/ while the run still names it in queued/",
		`{trim(started.stdout .. started.stderr)}`
	)

	-- The run's inputs, as a resumed run holds them, lead to the brief and the override.
	local found = lookup.brief(view.run.inputs.brief)
	local overridden = lookup.override(f.root, "sprint", view.run.inputs)
	report(
		found == active and overridden == override and (string.gsub(view.run.file, "\\", "/")) == override,
		"the resumed run's brief is found in active/, and its inputs still lead to the target's workflow override",
		`brief {tostring(found)}; override {tostring(overridden)}; started from {view.run.file}`
	)

	if runtime.lacks.spawn then
		runtime.print(`skip  a paused run resumed with a launcher: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
	else
		local resumed = child("run", { "--resume", dir, "--launcher", "scripted" })
		local after = workflow.read(dir)
		report(
			resumed.ok and after.checkpoint.status == "finished",
			"the paused run resumes with a launcher from its target's pack, found through the brief in active/, and runs to its end",
			`{after.checkpoint.status}; {trim(string.sub(resumed.stdout .. resumed.stderr, -240))}`
		)
	end
	local tree = workflow.read(dir).checkpoint.state.worktree
	if tree then
		workspace.removeWorktree(runtime :: any, tree, true)
	end
	workspace.remove(runtime, f.base)
end
