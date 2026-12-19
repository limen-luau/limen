--!strict
-- A writing session may answer that it has nothing to commit by leaving an
-- empty commits list with a non-empty `nothing` reason, verified against the
-- worktree. The full run checks the routing and record for a clean nothing
-- answer; the malformed plan rejections check `plan.evaluate` directly.
--
-- Run from tests/run or tests/only nothing-to-document.

local act = require("./fixtures/pull/act")
local fixtures = require("./fixtures/sprint/fixture")
local planCheck = require("@conventions/plan")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workNodes = require("@work/deterministic")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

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

return function(report: Report)
	local impl = shared.registry()

	-- 1. A writer that answers nothing with a reason and changes no file.
	local f = fixtures.new(nil)
	local wf = shared.noPreflightWorkflow(f)
	local started = shared.start(f, "interactive", wf, impl)
	local dir = started.dir
	shared.driveNode(dir, "good", impl)
	shared.driveNode(dir, "good", impl)

	local writerPacket = runtime.readFile(`{dir}/packets/document-1.md`)
	local committing = string.match(writerPacket, "\n## Committing\n(.-)\n## ") or ""
	report(
		string.find(committing, '"nothing"', 1, true) ~= nil and string.find(committing, "worktree", 1, true) ~= nil,
		"the packet's Committing section tells the session about the nothing answer and that it is checked against the worktree",
		committing
	)

	local treeBefore = workflow.read(dir).checkpoint.state.worktree
	local headBefore = trim(fixtures.git(treeBefore.dir, { "rev-parse", "HEAD" }).stdout)
	shared.driveNode(dir, "nothing-writer", impl)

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

	local accepted, acceptProblem = workflow.resume({ dir = dir, answer = "accept", implementations = impl })
	local finished = workflow.read(dir)
	local recordPath = (finished.run.pins :: any).record
	local recordMd = if typeof(recordPath) == "string" and runtime.isFile(recordPath) then runtime.readFile(recordPath) else ""
	local recordJson = if runtime.isFile(`{dir}/record.json`) then runtime.readFile(`{dir}/record.json`) else ""
	report(
		accepted ~= nil
			and finished.checkpoint.status == "finished"
			and string.find(recordMd, act.NOTHING_REASON, 1, true) ~= nil
			and string.find(recordMd, "feat: say hello to the world", 1, true) ~= nil
			and string.find(recordJson, act.NOTHING_REASON, 1, true) ~= nil,
		"accepted, the run finishes and its record holds the reason under the step while keeping the engineer's commit",
		string.match(recordMd, "\n([^\n]*commit%-docs[^\n]*)") or tostring(acceptProblem)
	)
	cleanup(f, dir)

	-- 2. A writer that answers nothing after changing a file is refused, naming the file.
	local _, dirtyIssues = planCheck.evaluate(true, { commits = {}, nothing = act.NOTHING_REASON }, { "docs/guide.md" }, nil, nil)
	report(
		#dirtyIssues > 0 and string.find(dirtyIssues[1], "docs/guide.md", 1, true) ~= nil,
		"a writer that answers nothing after changing a file is refused, naming the changed file",
		table.concat(dirtyIssues, "; ")
	)

	-- 3. An empty plan with no reason is still refused, naming the nothing field.
	local _, emptyIssues = planCheck.evaluate(true, { commits = {} }, {}, nil, nil)
	report(
		#emptyIssues > 0 and string.find(emptyIssues[1], '"nothing"', 1, true) ~= nil,
		"an empty plan with no reason is refused, naming the nothing field",
		table.concat(emptyIssues, "; ")
	)

	-- Whitespace-only nothing is no reason.
	local _, blankIssues = planCheck.evaluate(true, { commits = {}, nothing = "   \t\n  " }, {}, nil, nil)
	report(
		#blankIssues > 0 and string.find(blankIssues[1], '"nothing"', 1, true) ~= nil,
		"an empty plan whose nothing field is only whitespace is refused",
		table.concat(blankIssues, "; ")
	)

	-- 4. A plan with both commits and a nothing field is refused.
	local _, bothIssues = planCheck.evaluate(
		true,
		{ commits = { { message = "docs: say the example greets the world", files = { "docs/guide.md" } } }, nothing = act.NOTHING_REASON },
		{ "docs/guide.md" },
		nil,
		nil
	)
	report(
		#bothIssues > 0 and string.find(bothIssues[1], "not both", 1, true) ~= nil,
		"a plan with both commits and a nothing field is refused",
		table.concat(bothIssues, "; ")
	)
end
