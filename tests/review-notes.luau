--!strict
-- A reviewer's send-back note reaches the target node and every agent node
-- that runs after it in the same pass back to the review, across deterministic
-- and gate nodes in between; each packet names the review and target node; the
-- next review clears the note, a fresh revise replaces it, post-review nodes
-- never receive it, and legacy checkpoints with only a `to` field still load.
--
-- Run from tests/run or tests/only review-notes.

local agent = require("@work/agent")
local nodes = require("./fixtures/workflows/nodes")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local NOTE_1 = "keep the helper pure and document the error path"
local NOTE_2 = "tighten the handoff summary before updating docs"
local LEGACY_NOTE = "old checkpoint note for implement"

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

-- Stub agent that writes packet.told from ctx.told and renders via agent.render.
local function stubAgent(handoff: unknown?): workflow.Pulled
	return {
		open = function(ctx: workflow.AgentContext): workflow.Opened
			local told = if ctx.told
				then { by = ctx.told.by, note = ctx.told.note, to = ctx.told.to, from = ctx.told.from }
				else nil
			return {
				ok = true,
				workspace = ctx.run.dir,
				packet = {
					packet = agent.PACKET,
					run = ctx.run.id,
					node = ctx.node.id,
					attempt = ctx.attempt,
					role = ctx.node.role,
					workspace = ctx.run.dir,
					branch = "main",
					show = `show {ctx.node.id} {ctx.attempt}`,
					done = `done {ctx.node.id} {ctx.attempt}`,
					told = told,
				},
			}
		end,
		render = agent.render,
		close = function(_ctx: workflow.AgentContext, _closing: workflow.Closing, _packet: { [string]: any }): workflow.Result
			return { ok = true, summary = "done", handoff = handoff }
		end,
	}
end

local function registry(): workflow.Implementations
	local impl = workflow.implementations()
	workflow.register(impl, "agent", "stub-implement", stubAgent(nil))
	workflow.register(impl, "agent", "stub-condense", stubAgent(nodes.FACTS))
	workflow.register(impl, "agent", "stub-document", stubAgent(nil))
	workflow.register(impl, "agent", "stub-publish", stubAgent(nil))
	workflow.register(impl, "deterministic", "noop", function(ctx: workflow.DeterministicContext): workflow.Result
		ctx.state.detVisits = (ctx.state.detVisits or 0) + 1
		return { ok = true, summary = "ok" }
	end)
	workflow.register(impl, "gate", "pass-gate", function(_ctx: workflow.DeterministicContext): workflow.Result
		return { ok = true, summary = "passed" }
	end)
	return impl
end

local function reviewWorkflow(): { [string]: any }
	return {
		id = "review-notes-test",
		version = "0.1.0",
		start = "implement",
		nodes = {
			{ id = "implement", kind = "agent", run = "stub-implement", role = "engineer", budget = { usd = 1 }, next = "commit" },
			{ id = "commit", kind = "deterministic", run = "noop", next = "condense" },
			{
				id = "condense",
				kind = "agent",
				run = "stub-condense",
				role = "engineer",
				budget = { usd = 1 },
				handoff = { to = "document", schema = "change-facts" },
				next = "document",
			},
			{
				id = "document",
				kind = "agent",
				run = "stub-document",
				role = "technical-writer",
				budget = { usd = 1 },
				receives = { "condense" },
				history = "none",
				next = "commit-docs",
			},
			{ id = "commit-docs", kind = "deterministic", run = "noop", next = "commit-rules" },
			{ id = "commit-rules", kind = "gate", run = "pass-gate", next = "review" },
			{
				id = "review",
				kind = "human",
				question = "Accept the change and its docs?",
				options = { "accept", "revise", "stop" },
				on = { accept = "publish", revise = "implement", stop = "finish" },
				policy = { chained = { when = "all-gates-passed", choose = "accept", ["else"] = "stop" } },
			},
			{ id = "publish", kind = "agent", run = "stub-publish", role = "engineer", budget = { usd = 1 }, next = "finish" },
			{ id = "finish", kind = "deterministic", run = "noop" },
		},
		limits = { visits = 8 },
	}
end

local function twoReviewWorkflow(): { [string]: any }
	return {
		id = "two-review-notes-test",
		version = "0.1.0",
		start = "implement",
		nodes = {
			{ id = "implement", kind = "agent", run = "stub-implement", role = "engineer", budget = { usd = 1 }, next = "commit" },
			{ id = "commit", kind = "deterministic", run = "noop", next = "condense" },
			{
				id = "condense",
				kind = "agent",
				run = "stub-condense",
				role = "engineer",
				budget = { usd = 1 },
				handoff = { to = "document", schema = "change-facts" },
				next = "document",
			},
			{
				id = "document",
				kind = "agent",
				run = "stub-document",
				role = "technical-writer",
				budget = { usd = 1 },
				receives = { "condense" },
				history = "none",
				next = "review",
			},
			{
				id = "review",
				kind = "human",
				question = "First review?",
				options = { "accept", "revise" },
				on = { accept = "publish", revise = "implement" },
				policy = { chained = { when = "always", choose = "accept", ["else"] = "revise" } },
			},
			{ id = "publish", kind = "agent", run = "stub-publish", role = "engineer", budget = { usd = 1 }, next = "final-review" },
			{
				id = "final-review",
				kind = "human",
				question = "Final review?",
				options = { "accept", "revise" },
				on = { accept = "finish", revise = "implement" },
				policy = { chained = { when = "always", choose = "accept", ["else"] = "revise" } },
			},
			{ id = "finish", kind = "deterministic", run = "noop" },
		},
		limits = { visits = 8 },
	}
end

local function startRun(base: string, wf: { [string]: any }, impl: workflow.Implementations): string
	local wfFile = `{base}/workflow.json`
	runtime.writeFile(wfFile, runtime.jsonEncode(wf) .. "\n")
	local created = workflow.create({
		file = wfFile,
		root = ROOT,
		runs = `{base}/runs`,
		inputs = {},
		policy = "interactive",
		implementations = impl,
	})
	return created.dir
end

-- Drives agent nodes until the run waits on a human node or ends.
local function driveToPause(dir: string, impl: workflow.Implementations): workflow.View
	local view = workflow.read(dir)
	if view.checkpoint.status == "running" then
		view = workflow.resume({ dir = dir, implementations = impl }) :: workflow.View
	end
	for _ = 1, 20 do
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		view = workflow.resume({ dir = dir, closing = { by = "client" }, implementations = impl }) :: workflow.View
	end
	return view
end

local function packetText(dir: string, name: string): string
	local file = `{dir}/packets/{name}.md`
	return if runtime.isFile(file) then runtime.readFile(file) else ""
end

local function packetData(dir: string, name: string): { [string]: any }
	local file = `{dir}/packets/{name}.json`
	return if runtime.isFile(file) then runtime.jsonDecode(runtime.readFile(file)) :: any else {}
end

local function hasReviewNote(dir: string, name: string, by: string, to: string, from: string, note: string): boolean
	local data = packetData(dir, name)
	local text = packetText(dir, name)
	local told = data.told
	local line = `\n{by}, who sent the work back to {to} from {from}, said: {note}\n`
	return typeof(told) == "table"
		and told.by == by
		and told.note == note
		and told.to == to
		and told.from == from
		and string.find(text, line, 1, true) ~= nil
end

local function hasNoNote(dir: string, name: string, notes: { string }): boolean
	local data = packetData(dir, name)
	local text = packetText(dir, name)
	if data.told ~= nil then
		return false
	end
	for _, note in notes do
		if string.find(text, note, 1, true) ~= nil then
			return false
		end
	end
	return text ~= ""
end

return function(report: Report)
	local impl = registry()

	-- Primary pass: revise --to implement carries the note to implement,
	-- condense and document across deterministic nodes, then clears at review
	-- and is absent after accept.
	do
		local base = scratch("review-notes-main")
		local dir = startRun(base, reviewWorkflow(), impl)
		local atReview1 = driveToPause(dir, impl)
		report(
			atReview1.awaiting ~= nil
				and atReview1.awaiting.node == "review"
				and hasNoNote(dir, "implement-1", { NOTE_1 })
				and hasNoNote(dir, "condense-1", { NOTE_1 })
				and hasNoNote(dir, "document-1", { NOTE_1 }),
			"initial pass reaches review with no review note in implement, condense or document",
			`awaiting={if atReview1.awaiting then atReview1.awaiting.node else atReview1.checkpoint.status}`
		)

		local _, reviseErr = workflow.resume({
			dir = dir,
			answer = "revise",
			to = "implement",
			note = NOTE_1,
			by = "Reviewer",
			implementations = impl,
		})
		local atReview2 = driveToPause(dir, impl)
		local gotImplement = hasReviewNote(dir, "implement-2", "Reviewer", "implement", "review", NOTE_1)
		local gotCondense = hasReviewNote(dir, "condense-2", "Reviewer", "implement", "review", NOTE_1)
		local gotDocument = hasReviewNote(dir, "document-2", "Reviewer", "implement", "review", NOTE_1)
		report(
			reviseErr == nil and gotImplement and gotCondense and gotDocument,
			"revise --to implement carries the note to implement, condense and document across commit, naming review and implement",
			`implement={tostring(gotImplement)}, condense={tostring(gotCondense)}, document={tostring(gotDocument)}; err={tostring(reviseErr)}`
		)
		report(
			atReview2.awaiting ~= nil and atReview2.awaiting.node == "review" and atReview2.checkpoint.told == nil,
			"arriving at the next review clears cp.told",
			`awaiting={if atReview2.awaiting then atReview2.awaiting.node else atReview2.checkpoint.status}; told={tostring(atReview2.checkpoint.told ~= nil)}`
		)

		local _, acceptErr = workflow.resume({
			dir = dir,
			answer = "accept",
			by = "Reviewer",
			implementations = impl,
		})
		local done = driveToPause(dir, impl)
		report(
			acceptErr == nil and done.checkpoint.status == "finished" and hasNoNote(dir, "publish-1", { NOTE_1 }),
			"after a second review answers accept, a post-review agent node receives no review note",
			`status={done.checkpoint.status}; publishTold={tostring(packetData(dir, "publish-1").told ~= nil)}; err={tostring(acceptErr)}`
		)

		pcall(workspace.remove, runtime, base)
	end

	-- Fresh revise replaces an earlier note, targeting condense reaches only
	-- condense and document, and a later pass without a note carries none.
	do
		local base = scratch("review-notes-replace")
		local dir = startRun(base, reviewWorkflow(), impl)
		driveToPause(dir, impl)

		workflow.resume({
			dir = dir,
			answer = "revise",
			to = "implement",
			note = NOTE_1,
			by = "Reviewer",
			implementations = impl,
		})
		driveToPause(dir, impl)

		workflow.resume({
			dir = dir,
			answer = "revise",
			to = "condense",
			note = NOTE_2,
			by = "Second Reviewer",
			implementations = impl,
		})
		local afterSecond = driveToPause(dir, impl)
		local replacedCondense = hasReviewNote(dir, "condense-3", "Second Reviewer", "condense", "review", NOTE_2)
			and string.find(packetText(dir, "condense-3"), NOTE_1, 1, true) == nil
		local replacedDocument = hasReviewNote(dir, "document-3", "Second Reviewer", "condense", "review", NOTE_2)
			and string.find(packetText(dir, "document-3"), NOTE_1, 1, true) == nil
		report(
			afterSecond.checkpoint.visits.implement == 2 and replacedCondense and replacedDocument and afterSecond.checkpoint.told == nil,
			"a fresh revise --to condense replaces the note for condense and document without reopening implement",
			`implementVisits={tostring(afterSecond.checkpoint.visits.implement)}, condense={tostring(replacedCondense)}, document={tostring(replacedDocument)}`
		)

		workflow.resume({
			dir = dir,
			answer = "revise",
			to = "implement",
			by = "Reviewer",
			implementations = impl,
		})
		driveToPause(dir, impl)
		report(
			hasNoNote(dir, "implement-3", { NOTE_1, NOTE_2 })
				and hasNoNote(dir, "condense-4", { NOTE_1, NOTE_2 })
				and hasNoNote(dir, "document-4", { NOTE_1, NOTE_2 }),
			"a later revise pass with no note carries no stale note to implement, condense or document",
			`implement3={tostring(packetData(dir, "implement-3").told ~= nil)}, condense4={tostring(packetData(dir, "condense-4").told ~= nil)}, document4={tostring(packetData(dir, "document-4").told ~= nil)}`
		)

		workflow.resume({
			dir = dir,
			answer = "accept",
			note = "looks good to ship",
			by = "Reviewer",
			implementations = impl,
		})
		local accepted = driveToPause(dir, impl)
		report(
			accepted.checkpoint.status == "finished" and hasNoNote(dir, "publish-1", { NOTE_1, NOTE_2, "looks good to ship" }),
			"an accept note does not populate told for a post-review agent node",
			`status={accepted.checkpoint.status}; publishTold={tostring(packetData(dir, "publish-1").told ~= nil)}`
		)

		pcall(workspace.remove, runtime, base)
	end

	-- A node that ran after the first review in an earlier pass does not
	-- receive a revise note once the review in front of it clears it.
	do
		local base = scratch("review-notes-post")
		local dir = startRun(base, twoReviewWorkflow(), impl)
		driveToPause(dir, impl)
		workflow.resume({ dir = dir, answer = "accept", by = "Reviewer", implementations = impl })
		local atFinal = driveToPause(dir, impl)
		local ranPublishOnce = atFinal.awaiting ~= nil and atFinal.awaiting.node == "final-review" and atFinal.checkpoint.visits.publish == 1

		workflow.resume({
			dir = dir,
			answer = "revise",
			to = "implement",
			note = NOTE_1,
			by = "Final Reviewer",
			implementations = impl,
		})
		local backAtFirst = driveToPause(dir, impl)
		local reopenedGotNote = hasReviewNote(dir, "implement-2", "Final Reviewer", "implement", "final-review", NOTE_1)
			and hasReviewNote(dir, "condense-2", "Final Reviewer", "implement", "final-review", NOTE_1)
			and hasReviewNote(dir, "document-2", "Final Reviewer", "implement", "final-review", NOTE_1)
		workflow.resume({ dir = dir, answer = "accept", by = "Reviewer", implementations = impl })
		driveToPause(dir, impl)
		report(
			ranPublishOnce
				and reopenedGotNote
				and backAtFirst.awaiting ~= nil
				and backAtFirst.awaiting.node == "review"
				and backAtFirst.checkpoint.told == nil
				and hasNoNote(dir, "publish-2", { NOTE_1 }),
			"a node after an earlier review receives no revise note once that review clears it",
			`publish1={tostring(ranPublishOnce)}, reopened={tostring(reopenedGotNote)}, publish2Told={tostring(packetData(dir, "publish-2").told ~= nil)}`
		)

		pcall(workspace.remove, runtime, base)
	end

	-- Legacy checkpoint on disk with `told` holding only `by`, `note`, `to`
	-- (no `from`) still loads cleanly, and legacy packet data still renders.
	do
		local base = scratch("review-notes-legacy")
		local dir = startRun(base, reviewWorkflow(), impl)
		local stateFile = `{dir}/state.json`
		local cp = runtime.jsonDecode(runtime.readFile(stateFile)) :: any
		cp.told = { by = "Legacy", note = LEGACY_NOTE, to = "implement" }
		runtime.writeFile(stateFile, runtime.jsonEncode(cp) .. "\n")

		local loaded = workflow.read(dir)
		local atReview = driveToPause(dir, impl)
		local legacyLine = `\nLegacy, who sent the node back to you, said: {LEGACY_NOTE}\n`
		local implText = packetText(dir, "implement-1")
		local renderedLegacy = agent.render({
			packet = 3,
			run = "legacy-run",
			node = "implement",
			attempt = 1,
			workspace = "/tmp/ws",
			branch = "main",
			show = "show",
			done = "done",
			told = { by = "Legacy", note = LEGACY_NOTE },
		})
		report(
			loaded.checkpoint.told ~= nil
				and loaded.checkpoint.told.to == "implement"
				and atReview.awaiting ~= nil
				and atReview.awaiting.node == "review"
				and string.find(implText, legacyLine, 1, true) ~= nil
				and hasNoNote(dir, "condense-1", { LEGACY_NOTE })
				and hasNoNote(dir, "document-1", { LEGACY_NOTE })
				and string.find(renderedLegacy, legacyLine, 1, true) ~= nil,
			"legacy checkpoints with told.to and legacy packets without from/to load and render cleanly",
			`implementHasLegacy={tostring(string.find(implText, legacyLine, 1, true) ~= nil)}; condenseTold={tostring(packetData(dir, "condense-1").told ~= nil)}`
		)

		pcall(workspace.remove, runtime, base)
	end
end
