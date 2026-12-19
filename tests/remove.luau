--!strict
-- `jig work remove`, the one way a client deletes: a writing node's packet
-- offers it, and it deletes only inside the workspace of the attempt that is
-- open, refusing a path that leaves it, an absolute one, git's own folder
-- and a path to nothing.
--
-- Run from tests/run. No client is started.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function child(f: fixtures.Fixture, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "work" }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "", JIG_TEST_WORKFLOW = fixtures.SPRINT } })
end

local function only(f: fixtures.Fixture): string
	local id = ""
	for _, name in runtime.listDir(`{f.base}/runs`) do
		id = name
	end
	return `{f.base}/runs/{id}`
end

local function said(result: runtime.RunResult): string
	return (string.gsub(result.stdout .. result.stderr, "%s+$", ""))
end

return function(report: Report)
	local f = fixtures.new(nil)
	child(f, { "start", f.brief })
	local dir = only(f)
	local view = workflow.read(dir)
	local at = (view.awaiting and view.awaiting.workspace or "") :: string
	local packet = runtime.jsonDecode(runtime.readFile(`{dir}/packets/implement-1.json`)) :: any
	report(
		typeof(packet.remove) == "string" and string.find(packet.remove, "work remove", 1, true) ~= nil,
		"a writing node's packet offers work remove",
		tostring(packet.remove)
	)
	local text = runtime.readFile(`{dir}/packets/implement-1.md`)
	report(string.find(text, "work remove", 1, true) ~= nil, "and its instructions say what it is for", "")

	local file = child(f, { "remove", dir, "README.md" })
	report(file.ok and not runtime.isFile(`{at}/README.md`), "it removes a file in the workspace", said(file))
	local folder = child(f, { "remove", dir, "docs" })
	report(folder.ok and not runtime.isDir(`{at}/docs`), "and a folder", said(folder))

	local escape = child(f, { "remove", dir, "src/../../outside" })
	report(not escape.ok and string.find(said(escape), "may not leave", 1, true) ~= nil, "a path that leaves the workspace is refused", said(escape))
	local absolute = child(f, { "remove", dir, `{at}/src/hello.txt` })
	report(
		not absolute.ok and runtime.isFile(`{at}/src/hello.txt`),
		"an absolute path is refused and removes nothing",
		said(absolute)
	)
	local git = child(f, { "remove", dir, ".git" })
	report(not git.ok and string.find(said(git), "not yours", 1, true) ~= nil, "git's own folder is refused", said(git))
	local own = child(f, { "remove", dir, ".jig" })
	local ownRun = child(f, { "remove", dir, ".jig/local/run" })
	report(
		not own.ok and string.find(said(own), "not yours", 1, true) ~= nil and not ownRun.ok and string.find(said(ownRun), "not yours", 1, true) ~= nil,
		"jig's own folder is refused, whole or nested",
		`{said(own)}; {said(ownRun)}`
	)
	local nothing = child(f, { "remove", dir, "no/such/file" })
	report(not nothing.ok and string.find(said(nothing), "nothing is there", 1, true) ~= nil, "a path to nothing is refused", said(nothing))

	workspace.remove(runtime, f.base)
end
