--!strict
-- A person at a question sends the run back to a step they name: `jig run
-- --resume <id> --answer revise --to <node> --note <why>`. On fixture runs
-- worked by the scripted client:
--
-- - a run waiting at review with both its steps passed, sent back to the docs
--   writer with a note, opens the writer's next attempt with the note in its
--   packet, and that packet names the docs commit already on the branch; a
--   writer that edits the guide passes; the run commits it after the earlier
--   docs commit, judges every gate after the writer again, and waits at review
--   again, its record holding both visits of the writer and naming who sent
--   it back where;
-- - sending back is refused, naming why, to a node that did not run, to a
--   gate, to a node after the question, with an answer that does not send the
--   run back, with no answer, and on a run that waits on a client;
-- - revise with no --to goes where the workflow says.
--
-- Run from tests/run.

local act = require("./fixtures/pull/act")
local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local NOTE = "remove embellishing language from the guide"
local GATES = { "commit-docs", "commits-exist", "commit-rules", "tree-clean" }

local function jig(f: fixtures.Fixture, verb: string, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "" } })
end

local function packet(dir: string, name: string): string
	local file = `{dir}/packets/{name}.md`
	return if runtime.isFile(file) then runtime.readFile(file) else ""
end

local function waitsOn(dir: string): string
	local view = workflow.read(dir)
	return if view.awaiting then view.awaiting.node else view.checkpoint.status
end

local function visits(dir: string, id: string): { workflow.NodeRecord }
	local out = {}
	for _, entry in workflow.read(dir).records do
		if entry.id == id and not entry.asCheck then
			table.insert(out, entry)
		end
	end
	return out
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
	local f = fixtures.new(nil)
	local wf = shared.noPreflightWorkflow(f)
	local dir = shared.start(f, "interactive", wf, impl).dir
	shared.drive(dir, "good", impl)
	local firstDocs = visits(dir, "commit-docs")[1]
	local docsCommit = if firstDocs then ((firstDocs.details :: any).commits[1].sha :: string) else ""
	report(
		waitsOn(dir) == "review" and docsCommit ~= "",
		"the run waits at review with the change and its docs committed",
		`waits on {waitsOn(dir)}; docs commit {docsCommit}`
	)

	-- Refused, each naming why, and the run waits where it did.
	local engineCases: { { answer: string, to: string, says: string, label: string } } = {
		{ answer = "revise", to = "commits-exist", says = "commits-exist is a gate node, and only an agent node's work is sent back", label = "a gate" },
		{ answer = "revise", to = "integrate", says = "integrate comes after review", label = "a node after the question" },
		{ answer = "accept", to = "document", says = "accept does not send the run back, so it takes no --to; review sends the run back with revise", label = "accept" },
	}
	for _, case in engineCases do
		local ok, why = workflow.resume({ dir = dir, answer = case.answer, to = case.to, note = NOTE, by = "Fixture", implementations = impl })
		report(
			ok == nil and string.find(why or "", case.says, 1, true) ~= nil and waitsOn(dir) == "review",
			`sending back is refused with --to and {case.label}, saying why`,
			why or "accepted"
		)
	end
	local noAnswer = jig(f, "run", { "--resume", dir, "--to", "document", "--note", NOTE })
	report(
		noAnswer.code == 2 and string.find(noAnswer.stderr .. noAnswer.stdout, "--to says where a send-back answer sends the run", 1, true) ~= nil and waitsOn(dir) == "review",
		"sending back is refused with --to and no answer, saying why",
		trim(noAnswer.stderr .. noAnswer.stdout)
	)

	local sent = jig(f, "run", { "--resume", dir, "--answer", "revise", "--to", "document", "--note", NOTE })
	local view = workflow.read(dir)
	local awaiting = view.awaiting
	local asked = nil
	for _, entry in view.records do
		if entry.answer and entry.answer.to then
			asked = entry
		end
	end
	local name = if asked and asked.answer then asked.answer.name else nil
	local second = packet(dir, "document-2")
	report(
		awaiting ~= nil and awaiting.node == "document" and awaiting.attempt == 2 and name ~= nil and string.find(second, `\n{name}, who sent the node back to you, said: {NOTE}\n`, 1, true) ~= nil,
		"revise --to document opens the writer's next attempt, numbered after its last, with the note in its packet",
		if awaiting then `{awaiting.node}#{tostring(awaiting.attempt)}; {string.match(second, "## An earlier attempt was not accepted\n\n(.-)\n## ") or "no note"}` else trim(sent.stderr .. sent.stdout)
	)
	local already = string.match(second, "\n## Already committed\n(.-)\n## ") or ""
	report(
		string.find(already, `\n- {string.sub(docsCommit, 1, 7)} docs: say the example greets the world\n`, 1, true) ~= nil
			and string.find(already, "Your commit plan commits only what you change now", 1, true) ~= nil
			and string.find(already, "A plan with no commits is refused", 1, true) ~= nil
			and not string.find(packet(dir, "document-1"), "## Already committed", 1, true),
		"its packet names the docs commit already on the branch, says its plan commits only what it changes now, and that an empty plan fails",
		if already ~= "" then already else "no section"
	)

	shared.driveNode(dir, "revising-writer", impl)
	local documents = visits(dir, "document")
	local log = trim(fixtures.git(f.repo, { "log", "--format=%H %s", "--all", "-3" }).stdout)
	local newest = string.match(log, "^(%x+) docs: say plainly whom the example greets")
	local parent = if newest then trim(fixtures.git(f.repo, { "rev-parse", `{newest}^` }).stdout) else ""
	local tree = workflow.read(dir).checkpoint.state.worktree
	local guide = if tree then runtime.readFile(`{tree.dir}/docs/guide.md`) else ""
	report(
		#documents == 2 and documents[2].status == "passed" and newest ~= nil and parent == docsCommit and guide == act.REVISED,
		"a writer that edits the guide passes, and the run commits it as a new commit after the earlier docs commit",
		`document visits {#documents}; log: {log}; parent {parent}`
	)
	local judged = {}
	local again = true
	for _, id in GATES do
		local count = 0
		for _, entry in workflow.read(dir).records do
			if entry.id == id and not entry.asCheck and entry.status == "passed" then
				count += 1
			end
		end
		table.insert(judged, `{id} {count}`)
		again = again and count == 2
	end
	report(
		again and waitsOn(dir) == "review",
		"every gate after the writer judges again, and the run waits at review",
		`{table.concat(judged, ", ")}; waits on {waitsOn(dir)}`
	)
	local answer = if asked then asked.answer else nil
	local runReport = runtime.readFile(`{dir}/report.md`)
	report(
		answer ~= nil
			and answer.option == "revise"
			and answer.to == "document"
			and answer.note == NOTE
			and string.find(runReport, `revise to document, answered by {name}`, 1, true) ~= nil,
		"the question's entry names the answer, the node it sent the run to, who asked and the note, and the report reads revise to document",
		string.match(runReport, "\n([^\n]*revise to document[^\n]*)") or "no line"
	)

	local _, plainErr = workflow.resume({ dir = dir, answer = "revise", note = NOTE, by = "Fixture", implementations = impl })
	report(waitsOn(dir) == "implement", "revise with no --to goes where the workflow says, to implement", `waits on {waitsOn(dir)}; {plainErr or ""}`)
	cleanup(f, dir)

	-- A run whose engineer failed, so the writer never ran.
	local g = fixtures.new(nil)
	local gWf = shared.noPreflightWorkflow(g, { implement = { retries = 0 } })
	local gDir = shared.start(g, "interactive", gWf, impl).dir
	local waiting, waitingErr = workflow.resume({ dir = gDir, answer = "revise", to = "implement", note = NOTE, by = "Fixture", implementations = impl })
	report(
		waiting == nil and string.find(waitingErr or "", "waits on a client", 1, true) ~= nil and waitsOn(gDir) == "implement",
		"sending back is refused on a run that waits on a client",
		waitingErr or "accepted"
	)
	shared.driveNode(gDir, "outside-owns", impl)
	local unrun, unrunErr = workflow.resume({ dir = gDir, answer = "revise", to = "document", note = NOTE, by = "Fixture", implementations = impl })
	report(
		waitsOn(gDir) == "review" and unrun == nil and string.find(unrunErr or "", "document has not run, so there is nothing to send back to", 1, true) ~= nil,
		"sending back is refused to a node that did not run",
		unrunErr or "accepted"
	)
	cleanup(g, gDir)
end
