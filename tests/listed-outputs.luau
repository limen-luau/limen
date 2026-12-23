--!strict
-- In a silo, `limen work files` lists files inside a setup output when one of
-- the role's read patterns names that output by its literal leading path, and
-- hides outputs whose literal prefix stops above them (such as `**`), still
-- passing every candidate through `scope.reads`.
--
-- Run from tests/run or tests/only listed-outputs.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Fixture = fixtures.Fixture

local ROOT = fixtures.ROOT

local function child(f: Fixture, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "work" }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "" } })
end

local function listed(result: runtime.RunResult): { string }
	local out = {}
	for line in string.gmatch(result.stdout, "[^\r\n]+") do
		table.insert(out, line)
	end
	return out
end

local function joined(result: runtime.RunResult): string
	return table.concat(listed(result), " ")
end

local function has(items: { string }, target: string): boolean
	return table.find(items, target) ~= nil
end

local function hasPrefix(items: { string }, prefix: string): boolean
	for _, item in items do
		if string.sub(item, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end

local SETUP_CMD = "mkdir -p types/nested types/internal deps/pkg && printf '{}' > types/api.json && printf '{}' > types/nested/schema.json && printf '{}' > types/internal/hidden.json && printf dep > deps/pkg/index.txt && printf '{}' > manifest.json"

-- Builds a fixture whose setup creates ignored `types/`, `deps/`, and
-- `manifest.json`, with a keeper owning and exposing them plus a secret so
-- roles forbidding the secret work in silos.
local function makeFixture(engineerReads: { string }, engineerForbids: { string }): Fixture
	local f = fixtures.new(nil, {
		setup = { { cwd = ".", run = { "sh", "-c", SETUP_CMD } } },
	})
	local pack = `{f.root}/packs/example`
	runtime.writeFile(
		`{pack}/roles/keeper.json`,
		runtime.jsonEncode({
			id = "keeper",
			label = "Keeper",
			audience = "The people who keep the example's generated files and secrets",
			owns = { example = { ".gitignore", "secret.txt", "types/**", "deps/**", "manifest.json", "typesetting/**" } },
			reads = {
				targets = { example = { ".gitignore", "secret.txt", "types/**", "deps/**", "manifest.json", "typesetting/**" } },
				pack = { "roles/keeper.json" },
			},
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = { example = { ".gitignore", "secret.txt", "types/**", "deps/**", "manifest.json", "typesetting/**" } },
		})
	)
	local packData = runtime.jsonDecode(runtime.readFile(`{pack}/pack.json`)) :: any
	table.insert(packData.roles, "roles/keeper.json")
	runtime.writeFile(`{pack}/pack.json`, runtime.jsonEncode(packData))

	local engFile = `{pack}/roles/engineer.json`
	local eng = runtime.jsonDecode(runtime.readFile(engFile)) :: any
	eng.reads.targets.example = engineerReads
	eng.forbids.paths.example = engineerForbids
	eng.exposes.example = { "src/**", "build.luau" }
	runtime.writeFile(engFile, runtime.jsonEncode(eng))

	local writerFile = `{pack}/roles/technical-writer.json`
	local writer = runtime.jsonDecode(runtime.readFile(writerFile)) :: any
	writer.reads.targets.example = { "typesetting/**", "**" }
	writer.forbids.paths.example = { "src/**", "secret.txt" }
	runtime.writeFile(writerFile, runtime.jsonEncode(writer))

	runtime.writeFile(`{f.repo}/.gitignore`, "types/\ndeps/\nmanifest.json\n")
	runtime.writeFile(`{f.repo}/secret.txt`, "kept-out-of-silos\n")
	fixtures.git(f.repo, { "add", "." })
	fixtures.git(f.repo, { "commit", "-q", "-m", "chore: add ignore rules and secret" })
	return f
end

local function setupWorkflow(f: Fixture): string
	local file = `{f.base}/sprint-setup.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = { "preflight", "commands", "comments", "plan" },
			patch = {
				setup = { next = "implement" },
				implement = { checks = { "ownership", "paths" } },
				clearance = { run = "paths" },
			},
		})
	)
	return file
end

local function cleanup(fs: { Fixture })
	for _, f in fs do
		for _, id in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
			if runtime.isFile(`{f.base}/runs/{id}/run.json`) then
				local view = workflow.read(`{f.base}/runs/{id}`)
				local worktree = view.checkpoint.state.worktree
				if worktree then
					pcall(workspace.removeWorktree, runtime :: any, worktree, true)
				end
				local temp = `{runtime.tempDir()}/limen/{view.run.id}`
				if runtime.isDir(temp) then
					pcall(workspace.remove, runtime, temp)
				end
			end
		end
		workspace.remove(runtime, f.base)
	end
end

return function(report: Report)
	local impl = shared.registry()
	local made: { Fixture } = {}

	-- 1. Role reading `types/**`, `manifest.json`, and `**` in a silo.
	local f = makeFixture({ "types/**", "manifest.json", "**" }, { "secret.txt", "types/internal/**" })
	table.insert(made, f)
	local wf = setupWorkflow(f)
	local dir = shared.start(f, "interactive", wf, impl).dir
	local view = workflow.read(dir)
	local at = if view.awaiting and view.awaiting.node == "implement" then view.awaiting.workspace :: string else ""
	local siloHasBoth = at ~= ""
		and runtime.isFile(`{at}/types/api.json`)
		and runtime.isFile(`{at}/deps/pkg/index.txt`)
		and runtime.isFile(`{at}/manifest.json`)

	local all = child(f, { "files", dir })
	local allList = listed(all)
	report(
		all.ok
			and siloHasBoth
			and has(allList, "types/api.json")
			and has(allList, "types/nested/schema.json")
			and has(allList, "manifest.json")
			and not has(allList, "types/internal/hidden.json")
			and not hasPrefix(allList, "deps/")
			and not has(allList, "secret.txt"),
		"listing the workspace names files under types/ and a named file output, respects forbids, and hides deps/",
		`{joined(all)}{all.stderr}`
	)

	local types = child(f, { "files", dir, "types" })
	report(
		types.ok and joined(types) == "types/api.json types/nested/schema.json",
		"listing the folder types names the readable files under types/",
		`{joined(types)}{types.stderr}`
	)

	local deps = child(f, { "files", dir, "deps" })
	report(
		deps.ok and string.find(deps.stdout, "No file you may read is under deps", 1, true) ~= nil,
		"listing the folder deps says no file may be read there",
		`{joined(deps)}{deps.stderr}`
	)

	local manifest = child(f, { "files", dir, "manifest.json" })
	report(
		manifest.ok and joined(manifest) == "manifest.json",
		"listing an exact file output named in reads shows it",
		`{joined(manifest)}{manifest.stderr}`
	)

	-- 2. A role whose reads (`typesetting/**`, `**`) do not name `types/` or `manifest.json`.
	shared.driveNode(dir, "good", impl)
	shared.driveNode(dir, "good", impl)
	local docView = workflow.read(dir)
	local docAt = if docView.awaiting and docView.awaiting.node == "document" then docView.awaiting.workspace :: string else ""
	local docHasOutputs = docAt ~= ""
		and runtime.isFile(`{docAt}/types/api.json`)
		and runtime.isFile(`{docAt}/deps/pkg/index.txt`)
		and runtime.isFile(`{docAt}/manifest.json`)

	local docAll = child(f, { "files", dir })
	local docAllList = listed(docAll)
	local docTypes = child(f, { "files", dir, "types" })
	report(
		docAll.ok
			and docHasOutputs
			and not hasPrefix(docAllList, "types/")
			and not hasPrefix(docAllList, "deps/")
			and not has(docAllList, "manifest.json")
			and docTypes.ok
			and string.find(docTypes.stdout, "No file you may read is under types", 1, true) ~= nil,
		"a role whose reads do not name types/ (even with ** and typesetting/**) is not shown types/, deps/, or manifest.json",
		`all={joined(docAll)}; types={joined(docTypes)}{docAll.stderr}{docTypes.stderr}`
	)

	-- 3. A pattern whose literal prefix reaches inside types/ (`types/nested/*.json`)
	-- still filters through scope.reads so siblings outside the pattern stay out.
	local g = makeFixture({ "types/nested/*.json", "src/**", "build.luau" }, { "secret.txt" })
	table.insert(made, g)
	local gWf = setupWorkflow(g)
	local gDir = shared.start(g, "interactive", gWf, impl).dir
	local gTypes = child(g, { "files", gDir, "types" })
	local gAll = child(g, { "files", gDir })
	local gAllList = listed(gAll)
	report(
		gTypes.ok
			and joined(gTypes) == "types/nested/schema.json"
			and gAll.ok
			and has(gAllList, "types/nested/schema.json")
			and not has(gAllList, "types/api.json")
			and not has(gAllList, "manifest.json")
			and not hasPrefix(gAllList, "deps/"),
		"a nested read pattern brings in its output and still filters files through scope.reads",
		`types={joined(gTypes)}; all={joined(gAll)}{gTypes.stderr}{gAll.stderr}`
	)

	cleanup(made)
end
