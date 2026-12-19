--!strict
-- Shared read-only sprint fixture run and in-process sprint helpers.
-- Built once per suite and cleaned up on exit; tests that mutate a run's
-- state must build their own fixture instead.

local act = require("../pull/act")
local fixtures = require("./fixture")
local runtime = require("@runtime")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

local shared = {}

export type Accepted = {
	f: fixtures.Fixture,
	view: workflow.View,
	dir: string,
	mainBefore: string,
	mainAfter: string,
}

-- Nodes removed for fast implement-only sprint runs (brief -> worktree ->
-- implement -> commit -> review -> integrate -> record).
shared.IMPLEMENT_ONLY_REMOVE = table.freeze({
	"setup",
	"preflight",
	"commands",
	"comments",
	"condense",
	"clearance",
	"document",
	"document-paths",
	"document-plan",
	"commit-docs",
	"commits-exist",
	"commit-rules",
	"tree-clean",
})

-- Nodes removed when preflight and implement commands/comments/plan are not
-- under test, while keeping the full implement -> commit -> condense ->
-- document -> commit-docs -> review flow (with clearance patched to paths).
shared.NO_PREFLIGHT_REMOVE = table.freeze({
	"setup",
	"preflight",
	"commands",
	"comments",
	"plan",
})

local cachedRegistry: workflow.Implementations? = nil

function shared.registry(): workflow.Implementations
	if not cachedRegistry then
		local implementations = workflow.implementations()
		work.register(implementations)
		cachedRegistry = implementations
	end
	return cachedRegistry :: workflow.Implementations
end

-- Drives every agent node the run waits on in-process with `behaviour`.
function shared.drive(dir: string, behaviour: act.Behaviour, implementations: workflow.Implementations?): workflow.View
	local impl = implementations or shared.registry()
	local view = workflow.read(dir)
	for _ = 1, 20 do
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		local text = workflow.packet(dir, impl) :: string
		local acted = act.act(text, behaviour)
		local closing: workflow.Closing = if acted.done then { by = "client", note = acted.note } else { by = "runner" }
		view = workflow.resume({ dir = dir, closing = closing, implementations = impl }) :: workflow.View
	end
	return workflow.read(dir)
end

-- Drives a single open agent node in-process with `behaviour` (all attempts of
-- that node until it moves on, stops, or waits on a person).
function shared.driveNode(dir: string, behaviour: act.Behaviour, implementations: workflow.Implementations?): workflow.View
	local impl = implementations or shared.registry()
	local view = workflow.read(dir)
	if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
		return view
	end
	local targetNode = view.awaiting.node
	for _ = 1, 6 do
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent" and view.awaiting.node == targetNode) then
			break
		end
		local text = workflow.packet(dir, impl) :: string
		local acted = act.act(text, behaviour)
		local closing: workflow.Closing = if acted.done then { by = "client", note = acted.note } else { by = "runner" }
		view = workflow.resume({ dir = dir, closing = closing, implementations = impl }) :: workflow.View
	end
	return workflow.read(dir)
end

-- Starts a sprint run on `f` in-process and advances it until it awaits or ends.
function shared.start(f: fixtures.Fixture, policy: workflow.Mode?, file: string?, implementations: workflow.Implementations?): workflow.View
	local impl = implementations or shared.registry()
	local created = workflow.create({
		file = file or fixtures.SPRINT,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = f.brief },
		policy = policy or "interactive",
		implementations = impl,
	})
	workflow.resume({ dir = created.dir, implementations = impl })
	return workflow.read(created.dir)
end

-- Writes a workflow override that skips setup, preflight, commands, comments,
-- and implement's plan plug (and replaces condense's clearance plug with the
-- in-process paths gate) while keeping the full implement -> document -> review flow.
function shared.noPreflightWorkflow(f: fixtures.Fixture, patch: { [string]: any }?): string
	local merged: { [string]: any } = {
		worktree = { next = "implement" },
		implement = { checks = { "ownership", "paths" } },
		clearance = { run = "paths" },
	}
	for key, value in patch or {} do
		if typeof(merged[key]) == "table" and typeof(value) == "table" then
			local combined = table.clone(merged[key])
			for k, v in value do
				combined[k] = v
			end
			merged[key] = combined
		else
			merged[key] = value
		end
	end
	local file = `{f.base}/sprint-fast.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = shared.NO_PREFLIGHT_REMOVE,
			patch = merged,
		})
	)
	return file
end

-- Writes a workflow override for implement-only tests:
-- brief -> worktree -> implement -> commit -> review -> integrate -> record.
-- Pass `extraRemove` to drop additional nodes such as `plan` when omitted from checks.
function shared.implementOnlyWorkflow(f: fixtures.Fixture, patch: { [string]: any }?, limits: { [string]: any }?, extraRemove: { string }?): string
	local merged: { [string]: any } = {
		worktree = { next = "implement" },
		implement = { retries = 0, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = 120 } },
		commit = { next = "review" },
	}
	for key, value in patch or {} do
		if typeof(merged[key]) == "table" and typeof(value) == "table" then
			local combined = table.clone(merged[key])
			for k, v in value do
				combined[k] = v
			end
			merged[key] = combined
		else
			merged[key] = value
		end
	end
	local removed = table.clone(shared.IMPLEMENT_ONLY_REMOVE :: { string })
	for _, id in extraRemove or {} do
		table.insert(removed, id)
	end
	local body: { [string]: any } = {
		extends = fixtures.SPRINT,
		remove = removed,
		patch = merged,
	}
	if limits then
		body.limits = limits
	end
	local file = `{f.base}/sprint-implement.json`
	runtime.writeFile(file, runtime.jsonEncode(body))
	return file
end

local cachedAccepted: Accepted? = nil

-- The default accepted sprint run, built once per suite for read-only inspection.
function shared.accepted(): Accepted
	if cachedAccepted then
		return cachedAccepted
	end
	local f = fixtures.new(nil)
	local mainBefore = fixtures.git(f.repo, { "rev-parse", "main" }).stdout
	local started = shared.start(f, "chained")
	local view = shared.drive(started.dir, "good")
	local mainAfter = fixtures.git(f.repo, { "rev-parse", "main" }).stdout
	local created: Accepted = { f = f, view = view, dir = view.dir, mainBefore = mainBefore, mainAfter = mainAfter }
	cachedAccepted = created
	return created
end

function shared.cleanup()
	if cachedAccepted then
		local acc = cachedAccepted
		cachedAccepted = nil
		local tree = acc.view.checkpoint.state.worktree
		if tree then
			pcall(workspace.removeWorktree, runtime :: any, tree, true)
		end
		local temp = `{runtime.tempDir()}/jig/{acc.view.run.id}`
		if runtime.isDir(temp) then
			pcall(workspace.remove, runtime, temp)
		end
		pcall(workspace.remove, runtime, acc.f.base)
	end
	fixtures.cleanup()
end

return table.freeze(shared)
