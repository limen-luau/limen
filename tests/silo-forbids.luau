--!strict
-- A silo holds no setup output its role is forbidden:
--
--   * folder setup outputs are copied file by file, omitting files matched by
--     the role's forbids (both directory globs like `types/secret/**` and
--     named files inside the folder), without creating empty folders for
--     fully-forbidden subtrees;
--   * single-file setup outputs matched by forbids are not copied;
--   * the files on disk in the silo agree with what `limen work files` lists.
--
-- Run from tests/run or tests/only silo-forbids.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")
local shared = require("./fixtures/sprint/shared")
local silo = require("@work/silo")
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
	table.sort(out)
	return out
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- Every file under `dir` relative to it, excluding `.git/` and `.limen/`, sorted.
local function siloFiles(dir: string): { string }
	local out: { string } = {}
	local function walk(at: string, prefix: string)
		for _, name in runtime.listDir(at) do
			if prefix == "" and (name == ".git" or name == ".limen") then
				continue
			end
			local full = `{at}/{name}`
			if runtime.isDir(full) then
				walk(full, `{prefix}{name}/`)
			elseif runtime.isFile(full) then
				table.insert(out, `{prefix}{name}`)
			end
		end
	end
	walk(dir, "")
	table.sort(out)
	return out
end

local SETUP_CMD = table.concat({
	"mkdir -p types/nested types/secret/deep hidden-dir",
	"printf 'export type Api = {}' > types/api.d.luau",
	"printf 'export type Model = {}' > types/nested/model.d.luau",
	"printf 'export type Restricted = {}' > types/restricted.d.luau",
	"printf 'export type Key = {}' > types/secret/key.d.luau",
	"printf 'export type Token = {}' > types/secret/deep/token.d.luau",
	"printf 'only' > hidden-dir/only.txt",
	"printf '{}' > manifest.json",
	"printf 'secret-root' > secret-output.txt",
	"printf 'secret-src' > src/forbidden-mark.txt",
}, " && ")

local function makeFixture(): Fixture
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
	eng.reads.targets.example = { "src/**", "build.luau", "types/**", "manifest.json" }
	eng.forbids.paths.example = {
		"types/secret/**",
		"types/restricted.d.luau",
		"secret-output.txt",
		"src/forbidden-mark.txt",
		"hidden-dir/**",
	}
	runtime.writeFile(engFile, runtime.jsonEncode(eng))

	runtime.writeFile(`{f.repo}/.gitignore`, "types/\nhidden-dir/\nmanifest.json\nsecret-output.txt\nsrc/forbidden-mark.txt\n")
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

local function cleanup(fs: { Fixture }, dirs: { string })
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
	for _, dir in dirs do
		if runtime.isDir(dir) then
			workspace.remove(runtime, dir)
		end
	end
end

return function(report: Report)
	local impl = shared.registry()
	local made: { Fixture } = {}
	local dirs: { string } = {}

	local f = makeFixture()
	table.insert(made, f)
	local wf = setupWorkflow(f)
	local dir = shared.start(f, "interactive", wf, impl).dir
	local view = workflow.read(dir)
	local at = if view.awaiting and view.awaiting.node == "implement" then view.awaiting.workspace :: string else ""

	local allowedPresent = at ~= ""
		and runtime.isFile(`{at}/types/api.d.luau`)
		and runtime.isFile(`{at}/types/nested/model.d.luau`)
		and runtime.isFile(`{at}/manifest.json`)
	local forbiddenAbsent = at ~= ""
		and not runtime.isFile(`{at}/types/secret/key.d.luau`)
		and not runtime.isFile(`{at}/types/secret/deep/token.d.luau`)
		and not runtime.isFile(`{at}/types/restricted.d.luau`)
		and not runtime.isFile(`{at}/secret-output.txt`)
		and not runtime.isFile(`{at}/src/forbidden-mark.txt`)
		and not runtime.isFile(`{at}/hidden-dir/only.txt`)
	report(
		allowedPresent and forbiddenAbsent,
		"the silo copies non-forbidden setup outputs and leaves out types/secret/**, the named file, and forbidden single-file outputs",
		`allowed={allowedPresent} forbiddenAbsent={forbiddenAbsent}`
	)

	local noEmptyForbiddenDirs = at ~= ""
		and not runtime.isDir(`{at}/types/secret`)
		and not runtime.isDir(`{at}/hidden-dir`)
	report(
		noEmptyForbiddenDirs,
		"folders whose files were all forbidden are not left behind empty in the silo",
		`types/secret={runtime.isDir(`{at}/types/secret`)} hidden-dir={runtime.isDir(`{at}/hidden-dir`)}`
	)

	local onDisk = if at ~= "" then siloFiles(at) else {}
	local filesRes = child(f, { "files", dir })
	local fromCommand = listed(filesRes)
	local diskJoined = table.concat(onDisk, "\n")
	local cmdJoined = table.concat(fromCommand, "\n")
	report(
		filesRes.ok and #onDisk > 0 and diskJoined == cmdJoined,
		"the silo's file list equals what limen work files lists for that role",
		if diskJoined == cmdJoined
			then `{#onDisk} files agree: {table.concat(onDisk, ", ")}`
			else `silo=[{table.concat(onDisk, ", ")}] vs files=[{table.concat(fromCommand, ", ")}]{filesRes.stderr}`
	)

	local status = fixtures.git(at, { "status", "--porcelain", "--untracked-files=all" })
	local exclude = if runtime.isFile(`{at}/.git/info/exclude`) then runtime.readFile(`{at}/.git/info/exclude`) else ""
	report(
		status.ok
			and trim(status.stdout) == ""
			and string.find(exclude, "secret-output.txt", 1, true) == nil
			and string.find(exclude, "forbidden-mark.txt", 1, true) == nil
			and string.find(exclude, "hidden-dir/", 1, true) == nil,
		"the silo's git status starts clean and its exclude file does not name omitted outputs",
		`status="{trim(status.stdout)}" exclude="{string.gsub(trim(exclude), "\n", ", ")}"`
	)

	-- Direct silo.build check for a nested folder output under src/generated/.
	local worktree = view.checkpoint.state.worktree
	local nestedRoot = `{worktree.dir}/src/generated`
	workspace.makeDirs(runtime :: any, `{nestedRoot}/secret/inner`)
	runtime.writeFile(`{nestedRoot}/keep.d.luau`, "export type Keep = {}\n")
	runtime.writeFile(`{nestedRoot}/named.d.luau`, "export type Named = {}\n")
	runtime.writeFile(`{nestedRoot}/secret/inner/hide.d.luau`, "export type Hide = {}\n")

	local target = schema.load.target(`{f.root}/targets/example.json`) :: schema.Target
	local loaded = scope.packFor(target, nil, { root = f.root }) :: schema.LoadedPack
	local engineer: schema.Role? = nil
	for _, role in loaded.roles do
		if role.id == "engineer" then
			engineer = role
			break
		end
	end
	local customRole = table.clone(engineer :: schema.Role)
	customRole.forbids = {
		paths = {
			example = {
				"src/generated/secret/**",
				"src/generated/named.d.luau",
				"secret-output.txt",
			},
		},
		vocabulary = {},
	}
	local unitPlan = silo.plan(runtime :: any, target, customRole, loaded.roles, worktree.dir) :: silo.Plan
	local unitDir = `{runtime.tempDir()}/limen-tests-silo-forbids-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	table.insert(dirs, unitDir)
	local copied, buildErr = silo.build(runtime :: any, unitPlan, worktree.dir, unitDir, { "src/generated/", "secret-output.txt" })
	report(
		copied ~= nil
			and #copied == 1
			and copied[1] == "src/generated/"
			and runtime.isFile(`{unitDir}/src/generated/keep.d.luau`)
			and not runtime.isFile(`{unitDir}/src/generated/named.d.luau`)
			and not runtime.isFile(`{unitDir}/src/generated/secret/inner/hide.d.luau`)
			and not runtime.isDir(`{unitDir}/src/generated/secret`)
			and not runtime.isFile(`{unitDir}/secret-output.txt`),
		"silo.build filters nested folder outputs and omits forbidden single-file outputs from copied results",
		if copied then `copied: {table.concat(copied, ", ")}` else tostring(buildErr)
	)

	cleanup(made, dirs)
end
