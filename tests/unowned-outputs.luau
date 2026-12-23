--!strict
-- Setup outputs a role reads by literal leading path are listed in a silo even
-- when no role owns them, while forbids still apply and scope.reads keeps its
-- ownership rule for tracked and other non-output files.
--
-- Run from tests/run or tests/only unowned-outputs.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")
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

local SETUP_CMD = "mkdir -p types/nested types/private deps/pkg && printf 'export type Api = {}' > types/api.d.luau && printf 'export type Model = {}' > types/nested/model.d.luau && printf 'export type Internal = {}' > types/private/internal.d.luau && printf dep > deps/pkg/index.txt"

-- Builds a fixture whose roles own only tracked files, with setup outputs
-- `types/` and `deps/` owned by no role.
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
			audience = "The people who keep repository metadata and private files",
			owns = { example = { ".gitignore", "secret.txt" } },
			reads = {
				targets = { example = { ".gitignore", "secret.txt" } },
				pack = { "roles/keeper.json" },
			},
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = {},
		})
	)
	local packData = runtime.jsonDecode(runtime.readFile(`{pack}/pack.json`)) :: any
	table.insert(packData.roles, "roles/keeper.json")
	runtime.writeFile(`{pack}/pack.json`, runtime.jsonEncode(packData))

	local engFile = `{pack}/roles/engineer.json`
	local eng = runtime.jsonDecode(runtime.readFile(engFile)) :: any
	eng.reads.targets.example = engineerReads
	eng.forbids.paths.example = engineerForbids
	runtime.writeFile(engFile, runtime.jsonEncode(eng))

	runtime.writeFile(`{f.repo}/.gitignore`, "types/\ndeps/\n")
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

	-- 1. Roles own only tracked folders; setup output types/ has no owner.
	local f = makeFixture({ "src/**", "types/**" }, { "types/private/**" })
	table.insert(made, f)

	local target = schema.load.target(`{f.root}/targets/example.json`)
	local loaded = if target then scope.packFor(target, nil, { root = f.root }) else nil
	local tracked = scope.tracked(f.repo) or {}
	local trackedOwnership = if loaded then scope.ownership(loaded.roles, "example", tracked) else nil
	local outputOwnership = if loaded
		then scope.ownership(loaded.roles, "example", {
			"types/api.d.luau",
			"types/nested/model.d.luau",
			"types/private/internal.d.luau",
		})
		else nil
	report(
		trackedOwnership ~= nil
			and #trackedOwnership.unmapped == 0
			and #trackedOwnership.shared == 0
			and outputOwnership ~= nil
			and outputOwnership.mapped == 0,
		"every tracked file is owned by one role and no role owns anything under types/",
		if trackedOwnership and outputOwnership
			then `tracked unmapped={#trackedOwnership.unmapped} shared={#trackedOwnership.shared}; output mapped={outputOwnership.mapped}`
			else "could not load pack"
	)

	-- scope.reads still refuses unowned paths when judged directly.
	local engineer: schema.Role? = nil
	if loaded then
		for _, role in loaded.roles do
			if role.id == "engineer" then
				engineer = role
				break
			end
		end
	end
	local directReadable: { string }? = nil
	local directIssues: { string } = {}
	if loaded and engineer then
		directReadable, directIssues = scope.reads(engineer, "example", { "src/hello.txt", "types/api.d.luau" }, loaded.roles)
	end
	local directText = table.concat(directIssues, "; ")
	report(
		directReadable == nil and string.find(directText, "owned by no role", 1, true) ~= nil,
		"scope.reads still refuses an unowned file",
		directText
	)

	local wf = setupWorkflow(f)
	local dir = shared.start(f, "interactive", wf, impl).dir
	local view = workflow.read(dir)
	local at = if view.awaiting and view.awaiting.node == "implement" then view.awaiting.workspace :: string else ""
	local siloHasOutputs = at ~= ""
		and runtime.isFile(`{at}/types/api.d.luau`)
		and not runtime.isFile(`{at}/types/private/internal.d.luau`)
		and runtime.isFile(`{at}/deps/pkg/index.txt`)

	local all = child(f, { "files", dir })
	local allList = listed(all)
	report(
		all.ok
			and siloHasOutputs
			and has(allList, "src/hello.txt")
			and has(allList, "src/notes.txt")
			and has(allList, "types/api.d.luau")
			and has(allList, "types/nested/model.d.luau")
			and not has(allList, "types/private/internal.d.luau")
			and not hasPrefix(allList, "deps/")
			and not has(allList, "secret.txt"),
		"listing the workspace includes unowned types/ files, applies forbids, and hides unreached deps/",
		`{joined(all)}{all.stderr}`
	)

	local types = child(f, { "files", dir, "types" })
	report(
		types.ok and joined(types) == "types/api.d.luau types/nested/model.d.luau",
		"listing types names the non-forbidden files under types/",
		`{joined(types)}{types.stderr}`
	)

	local hiddenPrivate = child(f, { "files", dir, "types/private" })
	report(
		hiddenPrivate.ok and string.find(hiddenPrivate.stdout, "No file you may read is under types/private", 1, true) ~= nil,
		"listing forbidden types/private reports no readable files",
		`{joined(hiddenPrivate)}{hiddenPrivate.stderr}`
	)

	local deps = child(f, { "files", dir, "deps" })
	report(
		deps.ok and string.find(deps.stdout, "No file you may read is under deps", 1, true) ~= nil,
		"listing unreached deps reports no readable files",
		`{joined(deps)}{deps.stderr}`
	)

	-- 2. Glob filtering on an unowned output and ownership refusal on a
	-- non-output unowned file inside the silo.
	local g = makeFixture({ "src/**", "types/nested/*.d.luau", "orphan/**" }, { "types/private/**" })
	table.insert(made, g)
	local gWf = setupWorkflow(g)
	local gDir = shared.start(g, "interactive", gWf, impl).dir
	local gView = workflow.read(gDir)
	local gAt = if gView.awaiting and gView.awaiting.node == "implement" then gView.awaiting.workspace :: string else ""

	local gTypes = child(g, { "files", gDir, "types" })
	report(
		gTypes.ok and joined(gTypes) == "types/nested/model.d.luau",
		"a nested read glob on an unowned output lists only matching files",
		`{joined(gTypes)}{gTypes.stderr}`
	)

	workspace.makeDirs(runtime :: any, `{gAt}/orphan`)
	runtime.writeFile(`{gAt}/orphan/note.txt`, "not a setup output\n")
	local withOrphan = child(g, { "files", gDir })
	local orphanMsg = withOrphan.stderr .. withOrphan.stdout
	report(
		not withOrphan.ok
			and string.find(orphanMsg, "orphan/note.txt", 1, true) ~= nil
			and string.find(orphanMsg, "owned by no role", 1, true) ~= nil
			and string.find(orphanMsg, "types/", 1, true) == nil,
		"an unowned non-output file in the silo is still refused by scope.reads",
		`code={withOrphan.code} {orphanMsg}`
	)

	cleanup(made)
end
