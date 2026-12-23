--!strict
-- A failed agent node is tried again from the question its failure led the
-- run to: `limen run --resume <id> --retry <node> --note <why>`. On fixture
-- runs worked by fixture launchers, whose docs writer twice edits a file
-- without a commit plan, so its plan check fails both attempts and the run
-- waits at review:
--
-- - retried, the writer opens as attempt 3, told what attempt 2 failed on;
--   a working client passes it, and the run commits the docs and reaches
--   review again; the record holds both visits, and the retry as its own
--   entry, saying who asked, why, and at which commit;
-- - a retry is refused, naming why, on a run that waits on a client rather
--   than a person, on a node whose last visit passed, and on a node another
--   node passed after, as the run went on from its failure.
--
-- Run from tests/run, on Lune: a launcher's client must be stoppable.

local fixtures = require("./fixtures/sprint/fixture")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local NOTE = "the launcher refused a quoted command, now allowed"

-- A fixture with a fast scripted launcher and a way to run `limen run` on it,
-- with `patch` laid over the no-preflight sprint workflow.
local function setup(patch: { [string]: any }?): (fixtures.Fixture, string, (args: { string }) -> runtime.RunResult)
	local f = fixtures.new(nil)
	fixtures.fastScripted(f, "scripted", "good")
	local file = shared.noPreflightWorkflow(f, patch)
	local function child(args: { string }): runtime.RunResult
		local argv = { "run", `{fixtures.ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "", LIMEN_TEST_WORKFLOW = file } })
	end
	return f, file, child
end

-- Drives implement and condense to pass and document to fail both attempts in-process.
local function toFailedDocument(f: fixtures.Fixture, file: string): string
	local impl = shared.registry()
	local dir = shared.start(f, "interactive", file, impl).dir
	shared.driveNode(dir, "good", impl)
	shared.driveNode(dir, "good", impl)
	shared.driveNode(dir, "unplanned-writer", impl)
	return dir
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

local function waitsOn(dir: string): string
	local view = workflow.read(dir)
	return if view.awaiting then `{view.awaiting.node}#{view.awaiting.attempt or 0}` else view.checkpoint.status
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

return function(report: Report)
	if runtime.lacks.spawn then
		runtime.print(`skip  a failed node tried again from a person's question: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end
	local impl = shared.registry()

	local f, file, child = setup(nil)
	local dir = toFailedDocument(f, file)
	local failed = visits(dir, "document")[1]
	report(
		failed ~= nil and failed.status == "failed" and failed.attempts == 2 and waitsOn(dir) == "review#0",
		"a writer that changes a file without a commit plan fails both its attempts, and the run waits at review",
		if failed then `{failed.status}, attempts {tostring(failed.attempts)}: {failed.summary}; waits on {waitsOn(dir)}` else "no document visit"
	)

	local passed, passedErr = workflow.resume({ dir = dir, retry = { node = "implement", note = NOTE, by = "Fixture", commit = "abc1234" }, implementations = impl })
	report(
		passed == nil and string.find(passedErr or "", "implement's last visit passed", 1, true) ~= nil and waitsOn(dir) == "review#0",
		"a retry of a node whose last visit passed is refused, and the run stays where it was",
		passedErr or "accepted"
	)
	local unnoted, unnotedErr = workflow.resume({ dir = dir, retry = { node = "document", note = "", by = "Fixture", commit = "abc1234" }, implementations = impl })
	report(unnoted == nil and string.find(unnotedErr or "", "a retry says why", 1, true) ~= nil, "a retry with no note is refused", unnotedErr or "accepted")

	local retried = child({ "--resume", dir, "--retry", "document", "--note", NOTE, "--launcher", "scripted" })
	local documents = visits(dir, "document")
	local again = documents[2]
	local asked = nil
	for _, entry in visits(dir, "review") do
		if entry.retry then
			asked = entry
		end
	end
	report(
		retried.ok and again ~= nil and again.status == "passed" and again.attempts == 3 and again.first == 3 and runtime.isFile(`{dir}/packets/document-3.md`),
		"retried, the writer opens as attempt 3, numbered after its last, and a working client passes it",
		if again then `{again.status}, attempts {tostring(again.attempts)}, first {tostring(again.first)}: {again.summary}` else trim(retried.stdout .. retried.stderr)
	)
	local packet = if runtime.isFile(`{dir}/packets/document-3.md`) then runtime.readFile(`{dir}/packets/document-3.md`) else ""
	report(
		string.find(packet, "## An earlier attempt was not accepted", 1, true) ~= nil and string.find(packet, "no commit plan", 1, true) ~= nil,
		"its packet gives it the feedback its last attempt failed on",
		string.match(packet, "## An earlier attempt was not accepted\n\n([^\n]*)") or "no feedback"
	)
	local commitDocs = visits(dir, "commit-docs")[1]
	local log = fixtures.git(f.repo, { "log", "--format=%s", "--all" }).stdout
	report(
		waitsOn(dir) == "review#0" and commitDocs ~= nil and commitDocs.status == "passed" and string.find(log, "docs: say the example greets the world", 1, true) ~= nil,
		"the run goes on from the writer, commits the docs, and reaches review again",
		`{if commitDocs then commitDocs.summary else "no commit-docs"}; waits on {waitsOn(dir)}`
	)
	local retry = asked and asked.retry
	report(
		#documents == 2
			and documents[1].status == "failed"
			and retry ~= nil
			and retry.node == "document"
			and retry.attempt == 3
			and retry.note == NOTE
			and retry.by ~= ""
			and string.match(retry.commit, "^%x+") ~= nil
			and asked ~= nil
			and asked.n > documents[1].n
			and asked.n < documents[2].n,
		"the record holds both visits, and between them the retry as its own entry: who asked, the note, the commit",
		if asked and retry then `{asked.n}: {asked.summary}; at {retry.commit}` else "no retry entry"
	)
	local report_ = runtime.readFile(`{dir}/report.md`)
	report(
		string.find(report_, "retry document as attempt 3, asked by", 1, true) ~= nil,
		"the run's report shows the retry",
		string.match(report_, "\n([^\n]*retry document[^\n]*)") or "no line"
	)
	local twice, twiceErr = workflow.resume({ dir = dir, retry = { node = "document", note = NOTE, by = "Fixture", commit = "abc1234" }, implementations = impl })
	report(
		twice == nil and string.find(twiceErr or "", "document's last visit passed", 1, true) ~= nil,
		"once it passed, the same node is not retried again",
		twiceErr or "accepted"
	)
	runs.cleanup(f, dir)

	-- A run that waits on a client, not on a person.
	local g, gFile = setup(nil)
	local gDir = shared.start(g, "interactive", gFile, impl).dir
	local waiting, waitingErr = workflow.resume({ dir = gDir, retry = { node = "implement", note = NOTE, by = "Fixture", commit = "abc1234" }, implementations = impl })
	report(
		waitsOn(gDir) == "implement#1" and waiting == nil and string.find(waitingErr or "", "not on a person", 1, true) ~= nil,
		"a retry of a run that waits on a client is refused",
		waitingErr or "accepted"
	)
	runs.cleanup(g, gDir)

	-- A node another node passed after: the writer's failed plan check sends
	-- the run on to commit-rules, which passes, before review.
	local h, hFile = setup({ document = { retries = 0 }, ["document-plan"] = { onFail = "commit-rules" } })
	local hDir = toFailedDocument(h, hFile)
	local later, laterErr = workflow.resume({ dir = hDir, retry = { node = "document", note = NOTE, by = "Fixture", commit = "abc1234" }, implementations = impl })
	local gate = visits(hDir, "commit-rules")[1]
	report(
		gate ~= nil
			and gate.status == "passed"
			and waitsOn(hDir) == "review#0"
			and later == nil
			and string.find(laterErr or "", "commit-rules passed since document failed", 1, true) ~= nil,
		"a retry of a node another passed after is refused, naming the node that passed",
		laterErr or "accepted"
	)
	runs.cleanup(h, hDir)
end
