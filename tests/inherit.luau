--!strict
-- An attempt that opens on what an earlier attempt of its node left
-- uncommitted is told so: its packet lists each such file and the attempt
-- that left it, says they are its to keep, revise or undo, and that its plan
-- commits whatever it leaves changed. On fixture runs worked by the scripted
-- client:
--
-- - a docs writer whose first attempt changes a file it owns and adds one it
--   does not is refused, and only the owned file reaches the worktree; its
--   second attempt's packet names that file as left by attempt 1 and never
--   the refused one, and a client that commits exactly what the packet lists
--   passes the plan check, and the docs are committed;
-- - a first attempt's packet has no such section, though the worktree holds
--   what the engineer committed before it;
-- - an engineer in the worktree whose attempts change files it does not own
--   is told, on each attempt after the first, what attempt 1 left, the same
--   files written again by attempt 2 still counted as attempt 1's.
--
-- Run from tests/run.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local SECTION = "## What earlier attempts left"

local function packet(dir: string, name: string): string
	local file = `{dir}/packets/{name}.md`
	return if runtime.isFile(file) then runtime.readFile(file) else ""
end

-- The section a packet says what earlier attempts left in, or "".
local function section(text: string): string
	return string.match(text, "\n## What earlier attempts left\n(.-)\n## ") or ""
end

local function visit(dir: string, id: string): workflow.NodeRecord?
	local found = nil
	for _, entry in workflow.read(dir).records do
		if entry.id == id and not entry.asCheck then
			found = entry
		end
	end
	return found
end

local function cleanup(f: fixtures.Fixture, dir: string)
	local tree = workflow.read(dir).checkpoint.state.worktree
	if tree then
		workspace.removeWorktree(runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/limen/{workflow.read(dir).run.id}`
	if runtime.isDir(temp) then
		workspace.remove(runtime, temp)
	end
	workspace.remove(runtime, f.base)
end

return function(report: Report)
	local impl = shared.registry()

	-- A docs writer, in a workspace holding only what it may read.
	local f = fixtures.new(nil)
	local wf = shared.noPreflightWorkflow(f)
	local dir = shared.start(f, "interactive", wf, impl).dir
	shared.driveNode(dir, "good", impl)
	shared.driveNode(dir, "good", impl)
	local opened = workflow.read(dir).awaiting
	report(opened ~= nil and opened.node == "document", "the run reaches its docs writer", if opened then opened.node else "nothing awaited")
	shared.driveNode(dir, "overreach-writer", impl)

	local first, second = packet(dir, "document-1"), packet(dir, "document-2")
	local implement = packet(dir, "implement-1")
	report(
		first ~= "" and implement ~= "" and not string.find(first, SECTION, 1, true) and not string.find(implement, SECTION, 1, true),
		"a first attempt's packet says nothing was left, though the worktree holds what the engineer committed",
		if string.find(first, SECTION, 1, true) then section(first) else "no section in document-1 or implement-1"
	)
	local refused = visit(dir, "document")
	local said = section(second)
	report(
		string.find(said, "\n- docs/guide.md, left by attempt 1\n", 1, true) ~= nil and string.find(said, "CHANGES.md", 1, true) == nil,
		"attempt 2's packet names the owned file attempt 1 left, and not the one it was refused",
		if said ~= "" then said else `no section; document-2 {if second ~= "" then "exists" else "is missing"}`
	)
	report(
		string.find(said, "They are yours to keep, revise or undo.", 1, true) ~= nil
			and string.find(said, "Your commit plan commits whatever you leave changed", 1, true) ~= nil,
		"it says they are the session's to keep, revise or undo, and that its plan commits whatever it leaves changed",
		said
	)
	local log = fixtures.git(f.repo, { "log", "--format=%s", "--all" }).stdout
	local commitDocs = visit(dir, "commit-docs")
	report(
		refused ~= nil
			and refused.status == "passed"
			and refused.attempts == 2
			and commitDocs ~= nil
			and commitDocs.status == "passed"
			and string.find(log, "docs: say the example greets the world", 1, true) ~= nil,
		"a client that commits exactly what the packet lists passes the plan check, and the docs are committed",
		if refused then `{refused.status}, attempts {tostring(refused.attempts)}: {refused.summary}` else "no document visit"
	)
	local data = runtime.jsonDecode(runtime.readFile(`{dir}/packets/document-2.json`)) :: any
	report(data.packet >= 3 and typeof(data.held) == "table", "a packet that says what it inherits is of version 3 or later", `version {tostring(data.packet)}`)
	cleanup(f, dir)

	-- An engineer, in the worktree, whose attempts change a file it does not own.
	local g = fixtures.new(nil)
	local gWf = shared.implementOnlyWorkflow(g, { implement = { retries = 2, checks = { "ownership", "paths" } } }, nil, { "plan" })
	local gDir = shared.start(g, "interactive", gWf, impl).dir
	shared.driveNode(gDir, "outside-owns", impl)
	local engineer = visit(gDir, "implement")
	local two, three = section(packet(gDir, "implement-2")), section(packet(gDir, "implement-3"))
	local expected = "\n- docs/guide.md, left by attempt 1\n- src/hello.txt, left by attempt 1\n"
	report(
		engineer ~= nil and engineer.status == "failed" and string.find(two, expected, 1, true) ~= nil and string.find(three, expected, 1, true) ~= nil,
		"an engineer in the worktree is told on each later attempt what attempt 1 left, the same files written again still attempt 1's",
		`implement-2: {two}; implement-3: {three}`
	)
	cleanup(g, gDir)
end
