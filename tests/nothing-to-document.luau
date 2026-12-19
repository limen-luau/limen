--!strict
-- A writing session may answer that it has nothing to commit by leaving an
-- empty commits list with a non-empty `nothing` reason, verified against the
-- worktree. On fixture runs worked by the scripted client:
--
-- - a writer that answers nothing with a reason and changes no file passes
--   document-plan and commit-docs, the run reaches review, and the record
--   holds the reason;
-- - a writer that answers nothing after changing a file is refused, naming
--   the changed file;
-- - an empty plan with no reason, or a whitespace-only reason, is refused,
--   naming the `nothing` field;
-- - a plan with both commits and a `nothing` field is refused.
--
-- Run from tests/run or tests/only nothing-to-document.

local act = require("./fixtures/pull/act")
local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local CLIENT = `{ROOT}/tests/fixtures/pull/client.luau`

local function jig(f: fixtures.Fixture, verb: string, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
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
	local working = workflow.read(dir).checkpoint.working
	if not working or not working.packet then
		return { ok = false, code = 1, stdout = "", stderr = "no attempt is open for a client" }
	end
	local data = runtime.jsonDecode(runtime.readFile(`{dir}/{(working.packet :: any).data}`)) :: any
	return runtime.run(runtime.executable, { "run", CLIENT, behaviour, launch.prompt(data.show) }, { cwd = data.workspace, env = { JIG_PERSON = "" } })
end

local function waitsOn(dir: string): string
	local view = workflow.read(dir)
	return if view.awaiting then view.awaiting.node else view.checkpoint.status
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

local function checkOf(record: workflow.NodeRecord?, name: string): workflow.CheckRecord?
	local found = nil
	for _, check in if record then record.checks or {} else {} do
		if check.node == name then
			found = check
		end
	end
	return found
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function cleanup(f: fixtures.Fixture, dir: string)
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

-- Starts a run and drives implement and condense through so it waits on document.
local function toDocument(): (fixtures.Fixture, string)
	local f = fixtures.new(nil)
	jig(f, "work", { "start", f.brief })
	local dir = only(f)
	client("good", dir)
	client("good", dir)
	return f, dir
end

return function(report: Report)
	-- 1. A writer that answers nothing with a reason and changes no file.
	local f, dir = toDocument()
	local writerPacket = runtime.readFile(`{dir}/packets/document-1.md`)
	local committing = string.match(writerPacket, "\n## Committing\n(.-)\n## ") or ""
	report(
		string.find(committing, '"nothing"', 1, true) ~= nil and string.find(committing, "worktree", 1, true) ~= nil,
		"the packet's Committing section tells the session about the nothing answer and that it is checked against the worktree",
		committing
	)

	local treeBefore = workflow.read(dir).checkpoint.state.worktree
	local headBefore = trim(fixtures.git(treeBefore.dir, { "rev-parse", "HEAD" }).stdout)
	client("nothing-writer", dir)

	local docVisit = visit(dir, "document")
	local docPlan = checkOf(docVisit, "document-plan")
	local commitDocs = visit(dir, "commit-docs")
	local headAfter = trim(fixtures.git(treeBefore.dir, { "rev-parse", "HEAD" }).stdout)
	local planRemoved = not runtime.isFile(`{treeBefore.dir}/{workNodes.PLAN}`)
	report(
		docVisit ~= nil
			and docVisit.status == "passed"
			and docPlan ~= nil
			and docPlan.ok == true
			and commitDocs ~= nil
			and commitDocs.status == "passed"
			and string.find(commitDocs.summary, "nothing committed", 1, true) ~= nil
			and string.find(commitDocs.summary, act.NOTHING_REASON, 1, true) ~= nil
			and typeof(commitDocs.details) == "table"
			and (commitDocs.details :: any).nothing == act.NOTHING_REASON
			and headAfter == headBefore
			and planRemoved,
		"a writer that answers nothing with a reason and changes no file passes document-plan and commit-docs with no commit made and the plan removed",
		if commitDocs then `{commitDocs.status}: {commitDocs.summary}; head same {tostring(headAfter == headBefore)}; plan removed {tostring(planRemoved)}` else "no commit-docs visit"
	)

	local gatesPassed = true
	local gateStates = {}
	for _, id in { "commits-exist", "commit-rules", "tree-clean" } do
		local entry = visit(dir, id)
		local ok = entry ~= nil and entry.status == "passed"
		gatesPassed = gatesPassed and ok
		table.insert(gateStates, `{id} {if entry then entry.status else "missing"}`)
	end
	report(
		gatesPassed and waitsOn(dir) == "review",
		"the post-commit gates pass and the run reaches review",
		`{table.concat(gateStates, ", ")}; waits on {waitsOn(dir)}`
	)

	local accepted = jig(f, "run", { "--resume", dir, "--answer", "accept" })
	local finished = workflow.read(dir)
	local recordPath = (finished.run.pins :: any).record
	local recordMd = if typeof(recordPath) == "string" and runtime.isFile(recordPath) then runtime.readFile(recordPath) else ""
	local recordJson = if runtime.isFile(`{dir}/record.json`) then runtime.readFile(`{dir}/record.json`) else ""
	report(
		accepted.ok
			and finished.checkpoint.status == "finished"
			and string.find(recordMd, act.NOTHING_REASON, 1, true) ~= nil
			and string.find(recordMd, "feat: say hello to the world", 1, true) ~= nil
			and string.find(recordJson, act.NOTHING_REASON, 1, true) ~= nil,
		"accepted, the run finishes and its record holds the reason under the step while keeping the engineer's commit",
		string.match(recordMd, "\n([^\n]*commit%-docs[^\n]*)") or trim(accepted.stdout .. accepted.stderr)
	)
	cleanup(f, dir)

	-- 2. A writer that answers nothing after changing a file is refused, naming the file.
	local dirtyF, dirtyDir = toDocument()
	client("nothing-dirty-writer", dirtyDir)
	local dirtyDoc = visit(dirtyDir, "document")
	local dirtyPlan = checkOf(dirtyDoc, "document-plan")
	report(
		dirtyDoc ~= nil
			and dirtyDoc.status == "failed"
			and dirtyPlan ~= nil
			and not dirtyPlan.ok
			and string.find(dirtyPlan.summary, "docs/guide.md", 1, true) ~= nil
			and visit(dirtyDir, "commit-docs") == nil
			and waitsOn(dirtyDir) == "review",
		"a writer that answers nothing after changing a file is refused, naming the changed file",
		if dirtyPlan then dirtyPlan.summary else "no document-plan check"
	)
	cleanup(dirtyF, dirtyDir)

	-- 3. An empty plan with no reason is still refused, naming the nothing field.
	local emptyF, emptyDir = toDocument()
	client("empty-plan-writer", emptyDir)
	local emptyDoc = visit(emptyDir, "document")
	local emptyPlan = checkOf(emptyDoc, "document-plan")
	report(
		emptyDoc ~= nil
			and emptyDoc.status == "failed"
			and emptyPlan ~= nil
			and not emptyPlan.ok
			and string.find(emptyPlan.summary, '"nothing"', 1, true) ~= nil
			and visit(emptyDir, "commit-docs") == nil,
		"an empty plan with no reason is refused, naming the nothing field",
		if emptyPlan then emptyPlan.summary else "no document-plan check"
	)
	cleanup(emptyF, emptyDir)

	-- Whitespace-only nothing is no reason.
	local blankF, blankDir = toDocument()
	client("blank-nothing-writer", blankDir)
	local blankDoc = visit(blankDir, "document")
	local blankPlan = checkOf(blankDoc, "document-plan")
	report(
		blankDoc ~= nil
			and blankDoc.status == "failed"
			and blankPlan ~= nil
			and not blankPlan.ok
			and string.find(blankPlan.summary, '"nothing"', 1, true) ~= nil
			and visit(blankDir, "commit-docs") == nil,
		"an empty plan whose nothing field is only whitespace is refused",
		if blankPlan then blankPlan.summary else "no document-plan check"
	)
	cleanup(blankF, blankDir)

	-- 4. A plan with both commits and a nothing field is refused.
	local bothF, bothDir = toDocument()
	client("both-plan-writer", bothDir)
	local bothDoc = visit(bothDir, "document")
	local bothPlan = checkOf(bothDoc, "document-plan")
	report(
		bothDoc ~= nil
			and bothDoc.status == "failed"
			and bothPlan ~= nil
			and not bothPlan.ok
			and string.find(bothPlan.summary, "not both", 1, true) ~= nil
			and visit(bothDir, "commit-docs") == nil,
		"a plan with both commits and a nothing field is refused",
		if bothPlan then bothPlan.summary else "no document-plan check"
	)
	cleanup(bothF, bothDir)
end
