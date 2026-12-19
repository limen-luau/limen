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
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local CLIENT = `{ROOT}/tests/fixtures/pull/client.luau`
local NOTE = "remove embellishing language from the guide"
local GATES = { "commit-docs", "commits-exist", "commit-rules", "tree-clean" }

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

local function refusedWith(result: runtime.RunResult, says: string): boolean
	return result.code == 2 and string.find(result.stderr .. result.stdout, says, 1, true) ~= nil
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
	local f = fixtures.new(nil)
	jig(f, "work", { "start", f.brief })
	local dir = only(f)
	client("good", dir)
	client("good", dir)
	client("good", dir)
	local firstDocs = visits(dir, "commit-docs")[1]
	local docsCommit = if firstDocs then ((firstDocs.details :: any).commits[1].sha :: string) else ""
	report(
		waitsOn(dir) == "review" and docsCommit ~= "",
		"the run waits at review with the change and its docs committed",
		`waits on {waitsOn(dir)}; docs commit {docsCommit}`
	)

	-- Refused, each naming why, and the run waits where it did.
	local cases = {
		{ args = { "--answer", "revise", "--to", "commits-exist", "--note", NOTE }, says = "commits-exist is a gate node, and only an agent node's work is sent back", label = "a gate" },
		{ args = { "--answer", "revise", "--to", "integrate", "--note", NOTE }, says = "integrate comes after review", label = "a node after the question" },
		{ args = { "--answer", "accept", "--to", "document", "--note", NOTE }, says = "accept does not send the run back, so it takes no --to; review sends the run back with revise", label = "accept" },
		{ args = { "--to", "document", "--note", NOTE }, says = "--to says where a send-back answer sends the run", label = "no answer" },
	}
	for _, case in cases do
		local args = { "--resume", dir }
		table.move(case.args, 1, #case.args, #args + 1, args)
		local result = jig(f, "run", args)
		report(refusedWith(result, case.says) and waitsOn(dir) == "review", `sending back is refused with --to and {case.label}, saying why`, trim(result.stderr .. result.stdout))
	end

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

	client("revising-writer", dir)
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

	local plain = jig(f, "run", { "--resume", dir, "--answer", "revise", "--note", NOTE })
	report(waitsOn(dir) == "implement", "revise with no --to goes where the workflow says, to implement", `waits on {waitsOn(dir)}; {trim(plain.stderr)}`)
	cleanup(f, dir)

	-- A run whose engineer failed, so the writer never ran.
	local g = fixtures.new(nil)
	jig(g, "work", { "start", g.brief })
	local gDir = only(g)
	local waiting = jig(g, "run", { "--resume", gDir, "--answer", "revise", "--to", "implement", "--note", NOTE })
	report(
		refusedWith(waiting, "waits on a client") and waitsOn(gDir) == "implement",
		"sending back is refused on a run that waits on a client",
		trim(waiting.stderr .. waiting.stdout)
	)
	client("outside-owns", gDir)
	local unrun = jig(g, "run", { "--resume", gDir, "--answer", "revise", "--to", "document", "--note", NOTE })
	report(
		waitsOn(gDir) == "review" and refusedWith(unrun, "document has not run, so there is nothing to send back to"),
		"sending back is refused to a node that did not run",
		trim(unrun.stderr .. unrun.stdout)
	)
	cleanup(g, gDir)
end
