--!strict
-- A role can see what it may read without a shell listing: `jig work files`
-- prints the files the open attempt's role may read in its workspace, by
-- their paths there, from the rule its workspace was built by. On a fixture
-- target whose docs writer reads docs/ but is forbidden docs/private/, which
-- the target names as an environment file, so the writer's workspace holds it
-- read only: the listing names what the writer may read and never the file
-- it is forbidden, though that file is there; a folder narrows it; a folder
-- outside the workspace is refused; a file the writer adds is listed; the
-- engineer, working in the worktree, is listed every file it reads; and each
-- packet names the command, saying to use it to look around.
--
-- Run from tests/run.

local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local CLIENT = `{ROOT}/tests/fixtures/pull/client.luau`
local PRIVATE = "docs/private/plan.md"

local function child(f: fixtures.Fixture, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "work" }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "" } })
end

local function only(f: fixtures.Fixture): string
	local id = ""
	for _, name in runtime.listDir(`{f.base}/runs`) do
		id = name
	end
	return `{f.base}/runs/{id}`
end

local function client(behaviour: string, dir: string): runtime.RunResult
	local working = workflow.read(dir).checkpoint.working :: workflow.Working
	local data = runtime.jsonDecode(runtime.readFile(`{dir}/{(working.packet :: any).data}`)) :: any
	return runtime.run(runtime.executable, { "run", CLIENT, behaviour, launch.prompt(data.show) }, { cwd = data.workspace, env = { JIG_PERSON = "" } })
end

local function listed(result: runtime.RunResult): string
	local out = {}
	for line in string.gmatch(result.stdout, "[^\r\n]+") do
		table.insert(out, line)
	end
	return table.concat(out, " ")
end

return function(report: Report)
	local f = fixtures.new(nil, { environment = { PRIVATE } })
	workspace.makeDirs(runtime :: any, `{f.repo}/docs/private`)
	runtime.writeFile(`{f.repo}/{PRIVATE}`, "What the writer is not to read.\n")
	fixtures.git(f.repo, { "add", "." })
	fixtures.git(f.repo, { "commit", "-q", "-m", "docs: add a private plan" })
	local roleFile = `{f.root}/packs/example/roles/technical-writer.json`
	local role = runtime.jsonDecode(runtime.readFile(roleFile)) :: any
	role.forbids.paths.example = { "src/**", "docs/private/**" }
	runtime.writeFile(roleFile, runtime.jsonEncode(role))

	child(f, { "start", f.brief })
	local dir = only(f)
	local engineerFiles = child(f, { "files", dir })
	report(
		engineerFiles.ok and listed(engineerFiles) == `README.md build.luau docs/guide.md {PRIVATE} src/hello.txt src/notes.txt`,
		"the engineer, in the worktree, is listed every file it may read, by its path there",
		listed(engineerFiles) .. engineerFiles.stderr
	)
	local implementPacket = runtime.readFile(`{dir}/packets/implement-1.md`)
	client("good", dir)
	client("good", dir)
	local view = workflow.read(dir)
	local at = if view.awaiting and view.awaiting.node == "document" then view.awaiting.workspace :: string else ""

	local all = child(f, { "files", dir })
	report(
		all.ok and listed(all) == "README.md docs/guide.md" and runtime.isFile(`{at}/{PRIVATE}`),
		"the writer is listed exactly the files it may read; the one it is forbidden is not, though its workspace holds it",
		`{listed(all)}{all.stderr}; {PRIVATE} {if runtime.isFile(`{at}/{PRIVATE}`) then "is" else "is not"} in the workspace`
	)
	local docs = child(f, { "files", dir, "docs" })
	local private = child(f, { "files", dir, "docs/private" })
	report(
		docs.ok and listed(docs) == "docs/guide.md" and private.ok and string.find(private.stdout, "No file you may read is under docs/private", 1, true) ~= nil,
		"a folder lists only what the role may read under it, and a folder of nothing it may read says so",
		`{listed(docs)}; {listed(private)}`
	)
	local climbing = child(f, { "files", dir, "../.." })
	local elsewhere = child(f, { "files", dir, f.repo })
	report(
		climbing.code == 2
			and elsewhere.code == 2
			and string.find(climbing.stdout, "README.md", 1, true) == nil
			and string.find(elsewhere.stdout, "README.md", 1, true) == nil
			and string.find(climbing.stderr .. climbing.stdout, "leads out of your workspace", 1, true) ~= nil
			and string.find(elsewhere.stderr .. elsewhere.stdout, "is outside your workspace", 1, true) ~= nil,
		"a folder outside the workspace is refused, saying so and listing nothing",
		`{climbing.stderr}{climbing.stdout} {elsewhere.stderr}{elsewhere.stdout}`
	)
	runtime.writeFile(`{at}/docs/new.md`, "# New\n")
	local added = child(f, { "files", dir })
	report(added.ok and listed(added) == "README.md docs/guide.md docs/new.md", "a file the writer adds where it may read is listed", listed(added))

	local writerPacket = runtime.readFile(`{dir}/packets/document-1.md`)
	local line = "work files " .. dir
	local said = "the files you may read, by their paths relative to the workspace; use it to look around"
	report(
		string.find(writerPacket, line, 1, true) ~= nil
			and string.find(writerPacket, said, 1, true) ~= nil
			and string.find(implementPacket, line, 1, true) ~= nil,
		"each packet names jig work files, saying to use it to look around",
		string.match(writerPacket, "\n(%- `[^\n]*work files[^\n]*)") or "no line"
	)
	local data = runtime.jsonDecode(runtime.readFile(`{dir}/packets/document-1.json`)) :: any
	local workspaceOf = view.awaiting and view.awaiting.workspace or ""
	report(
		data.files ~= nil and string.find(data.files, "work files", 1, true) ~= nil and workspaceOf ~= "",
		"the packet's data holds the command, so a launcher allows it",
		tostring(data.files)
	)

	local tree = workflow.read(dir).checkpoint.state.worktree
	if tree then
		workspace.removeWorktree(runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/jig/{workflow.read(dir).run.id}`
	if runtime.isDir(temp) then
		workspace.remove(runtime, temp)
	end
	workspace.remove(runtime, f.base)
end
