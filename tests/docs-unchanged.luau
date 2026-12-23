--!strict
-- An agent node whose workflow marks `allowNoChange = true` (the sprint's
-- `document` node) may close with no changed files and either no commit plan
-- or an empty plan (`{"commits": []}`), passing with a summary saying it
-- changed nothing while `commit-docs` passes with no commit. Closing with
-- changes and no plan, or with an empty plan, is refused naming the changed
-- files. Nodes without `allowNoChange` (such as `implement`) still fail when
-- they close with no changes and no plan.
--
-- Run from tests/run or tests/only docs-unchanged.

local fixtures = require("./fixtures/sprint/fixture")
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
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/limen/{workflow.read(dir).run.id}`
	if runtime.isDir(temp) then
		pcall(workspace.remove, runtime, temp)
	end
	workspace.remove(runtime, f.base)
end

return function(report: Report)
	local impl = shared.registry()

	-- 1. workflows/sprint.json marks document with allowNoChange and leaves implement unmarked.
	do
		local loaded, issues = workflow.load(fixtures.SPRINT, impl, fixtures.ROOT)
		local byId: { [string]: workflow.Node } = {}
		for _, node in if loaded then loaded.nodes else {} do
			byId[node.id] = node
		end
		local docNode: workflow.Node? = byId.document
		local implNode: workflow.Node? = byId.implement
		report(
			loaded ~= nil
				and docNode ~= nil
				and docNode.allowNoChange == true
				and implNode ~= nil
				and implNode.allowNoChange == nil,
			"workflows/sprint.json marks document with allowNoChange = true and leaves implement unmarked",
			if loaded then `document={tostring(docNode and docNode.allowNoChange)}, implement={tostring(implNode and implNode.allowNoChange)}` else table.concat(issues, "; ")
		)
	end

	-- 2. Document changes nothing and writes no commit plan: passes and commit-docs makes no commit.
	do
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f)
		local dir = shared.start(f, "interactive", wf, impl).dir
		shared.driveNode(dir, "good", impl)
		shared.driveNode(dir, "good", impl)

		local tree = workflow.read(dir).checkpoint.state.worktree
		local headBefore = trim(fixtures.git(tree.dir, { "rev-parse", "HEAD" }).stdout)
		shared.driveNode(dir, "unchanged-writer", impl)

		local docVisit = visit(dir, "document")
		local docPlan = checkOf(docVisit, "document-plan")
		local commitDocs = visit(dir, "commit-docs")
		local commitRules = visit(dir, "commit-rules")
		local headAfter = trim(fixtures.git(tree.dir, { "rev-parse", "HEAD" }).stdout)
		report(
			docVisit ~= nil
				and docVisit.status == "passed"
				and string.find(docVisit.summary, "changed nothing", 1, true) ~= nil
				and docPlan ~= nil
				and docPlan.ok == true
				and commitDocs ~= nil
				and commitDocs.status == "passed"
				and string.find(commitDocs.summary, "nothing committed", 1, true) ~= nil
				and headAfter == headBefore
				and commitRules ~= nil
				and commitRules.status == "passed"
				and waitsOn(dir) == "review",
			"document closing with no changed files and no commit plan passes saying it changed nothing, and commit-docs makes no commit",
			`doc={if docVisit then `{docVisit.status}: {docVisit.summary}` else "none"}; plan={if docPlan then `{tostring(docPlan.ok)}: {docPlan.summary}` else "none"}; commit-docs={if commitDocs then `{commitDocs.status}: {commitDocs.summary}` else "none"}; headSame={tostring(headAfter == headBefore)}; waits={waitsOn(dir)}`
		)

		local accepted, acceptErr = workflow.resume({ dir = dir, answer = "accept", implementations = impl })
		report(
			accepted ~= nil and workflow.read(dir).checkpoint.status == "finished",
			"accepting the unchanged-docs run finishes cleanly",
			if accepted then workflow.read(dir).checkpoint.status else tostring(acceptErr)
		)
		cleanup(f, dir)
	end

	-- 3. Document changes nothing and writes an empty plan (`{"commits": []}`): passes and commit-docs makes no commit.
	do
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f)
		local dir = shared.start(f, "interactive", wf, impl).dir
		shared.driveNode(dir, "good", impl)
		shared.driveNode(dir, "good", impl)

		local tree = workflow.read(dir).checkpoint.state.worktree
		local headBefore = trim(fixtures.git(tree.dir, { "rev-parse", "HEAD" }).stdout)
		shared.driveNode(dir, "empty-plan-writer", impl)

		local docVisit = visit(dir, "document")
		local docPlan = checkOf(docVisit, "document-plan")
		local commitDocs = visit(dir, "commit-docs")
		local headAfter = trim(fixtures.git(tree.dir, { "rev-parse", "HEAD" }).stdout)
		local planRemoved = not runtime.isFile(`{tree.dir}/{workNodes.PLAN}`)
		report(
			docVisit ~= nil
				and docVisit.status == "passed"
				and string.find(docVisit.summary, "changed nothing", 1, true) ~= nil
				and docPlan ~= nil
				and docPlan.ok == true
				and commitDocs ~= nil
				and commitDocs.status == "passed"
				and headAfter == headBefore
				and planRemoved
				and waitsOn(dir) == "review",
			"document closing with no changed files and an empty plan passes, and commit-docs makes no commit and removes the plan",
			`doc={if docVisit then `{docVisit.status}: {docVisit.summary}` else "none"}; commit-docs={if commitDocs then `{commitDocs.status}: {commitDocs.summary}` else "none"}; planRemoved={tostring(planRemoved)}`
		)
		cleanup(f, dir)
	end

	-- 4. Document changes a file and writes no commit plan: refused, naming the file.
	do
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f, { document = { retries = 0 } })
		local dir = shared.start(f, "interactive", wf, impl).dir
		shared.driveNode(dir, "good", impl)
		shared.driveNode(dir, "good", impl)

		local tree = workflow.read(dir).checkpoint.state.worktree
		local headBefore = trim(fixtures.git(tree.dir, { "rev-parse", "HEAD" }).stdout)
		shared.driveNode(dir, "unplanned-writer", impl)

		local docVisit = visit(dir, "document")
		local docPlan = checkOf(docVisit, "document-plan")
		local commitDocs = visit(dir, "commit-docs")
		local headAfter = trim(fixtures.git(tree.dir, { "rev-parse", "HEAD" }).stdout)
		report(
			docVisit ~= nil
				and docVisit.status == "failed"
				and docPlan ~= nil
				and docPlan.ok == false
				and string.find(docPlan.summary, "no commit plan: write .limen/local/run/commits.json with the commits to make", 1, true) ~= nil
				and string.find(docPlan.summary, "docs/guide.md", 1, true) ~= nil
				and commitDocs == nil
				and headAfter == headBefore
				and waitsOn(dir) == "review",
			"document changing a file and writing no commit plan is refused, keeping the refusal and naming the changed file",
			if docPlan then docPlan.summary else "no document-plan check"
		)
		cleanup(f, dir)
	end

	-- 5. Document changes a file and writes an empty plan (`{"commits": []}`): refused, naming the file.
	do
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f, { document = { retries = 0 } })
		local dir = shared.start(f, "interactive", wf, impl).dir
		shared.driveNode(dir, "good", impl)
		shared.driveNode(dir, "good", impl)

		shared.driveNode(dir, "empty-dirty-writer", impl)

		local docVisit = visit(dir, "document")
		local docPlan = checkOf(docVisit, "document-plan")
		report(
			docVisit ~= nil
				and docVisit.status == "failed"
				and docPlan ~= nil
				and docPlan.ok == false
				and string.find(docPlan.summary, "docs/guide.md", 1, true) ~= nil
				and waitsOn(dir) == "review",
			"document changing a file and writing an empty plan is refused, naming the changed file",
			if docPlan then docPlan.summary else "no document-plan check"
		)
		cleanup(f, dir)
	end

	-- 6. Implement (without allowNoChange) closing with no changes and no plan still fails.
	do
		local f = fixtures.new(nil)
		local wf = shared.implementOnlyWorkflow(f)
		local dir = shared.start(f, "interactive", wf, impl).dir
		workflow.resume({ dir = dir, closing = { by = "client" }, implementations = impl })

		local implVisit = visit(dir, "implement")
		local implPlan = checkOf(implVisit, "plan")
		report(
			implVisit ~= nil
				and implVisit.status == "failed"
				and implPlan ~= nil
				and implPlan.ok == false
				and string.find(implPlan.summary, "no commit plan", 1, true) ~= nil
				and waitsOn(dir) == "review",
			"implement without allowNoChange closing with no changes and no commit plan still fails",
			if implPlan then implPlan.summary else "no plan check"
		)
		cleanup(f, dir)
	end

	-- 7. Validation rejects allowNoChange on non-agent nodes or with a non-boolean value.
	do
		local _, detIssues = workflow.validate({
			id = "bad-det",
			version = "0.1.0",
			start = "step",
			nodes = {
				{ id = "step", kind = "deterministic", run = "step", allowNoChange = true },
			},
		})
		local _, gateIssues = workflow.validate({
			id = "bad-gate",
			version = "0.1.0",
			start = "check",
			nodes = {
				{ id = "check", kind = "gate", run = "check", allowNoChange = true },
			},
		})
		local _, typeIssues = workflow.validate({
			id = "bad-type",
			version = "0.1.0",
			start = "work",
			nodes = {
				{ id = "work", kind = "agent", run = "work", allowNoChange = "yes" },
			},
		})
		local hasPath = function(issues: { string }, needle: string): boolean
			for _, issue in issues do
				if string.find(issue, needle, 1, true) then
					return true
				end
			end
			return false
		end
		report(
			hasPath(detIssues, "workflow.nodes[1].allowNoChange")
				and hasPath(gateIssues, "workflow.nodes[1].allowNoChange")
				and hasPath(typeIssues, "workflow.nodes[1].allowNoChange"),
			"workflow validation refuses allowNoChange on deterministic and gate nodes and refuses non-boolean values",
			`det={table.concat(detIssues, "; ")}; gate={table.concat(gateIssues, "; ")}; type={table.concat(typeIssues, "; ")}`
		)
	end
end
