--!strict
-- What a person says in sending a node back reaches the client, and a node
-- tried again counts as its latest visit went. On a fixture run worked by the
-- scripted client, whose docs writer twice edits a file without a commit plan,
-- so its plan check fails both attempts and the run waits at review:
--
-- - the note given with `--retry` is in the retried attempt's packet, under
--   the feedback its last attempt failed on, saying who gave it;
-- - before the retry, the chained policy's rule answers as for a failed run;
--   once the retried writer passes, it answers as for one that passed, while
--   the record still holds both visits of the writer;
-- - the note given with `--answer revise` is in the packet of the node the
--   answer sends the run to, saying who gave it, and the run's report names
--   who answered.
--
-- Run from tests/run.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local validate = require("@workflow/validate")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local RETRY_NOTE = "the writer had no way to list its files, which it now has"
local REVISE_NOTE = "greet the world by name, not as everyone"

local function limen(f: fixtures.Fixture, verb: string, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { LIMEN_PERSON = "" } })
end

local function packet(dir: string, name: string): string
	local file = `{dir}/packets/{name}.md`
	return if runtime.isFile(file) then runtime.readFile(file) else ""
end

local function waitsOn(dir: string): string
	local view = workflow.read(dir)
	return if view.awaiting then view.awaiting.node else view.checkpoint.status
end

-- What the chained policy's rule at review answers on the run's record.
local function chained(dir: string): string
	local view = workflow.read(dir)
	for _, node in view.run.workflow.nodes do
		if node.id == "review" then
			local rule = (node.policy :: any).chained
			return if validate.CONDITIONS[rule.when](view.records) then rule.choose else rule["else"]
		end
	end
	return "no review"
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

return function(report: Report)
	local impl = shared.registry()
	local f = fixtures.new(nil)
	local wf = shared.noPreflightWorkflow(f)
	local dir = shared.start(f, "interactive", wf, impl).dir
	shared.driveNode(dir, "good", impl)
	shared.driveNode(dir, "good", impl)
	shared.driveNode(dir, "unplanned-writer", impl)
	report(waitsOn(dir) == "review", "a writer that changes a file without a commit plan fails both its attempts, and the run waits at review", waitsOn(dir))
	local before = chained(dir)

	local retried = limen(f, "run", { "--resume", dir, "--retry", "document", "--note", RETRY_NOTE })
	local asked = nil
	for _, entry in workflow.read(dir).records do
		if entry.retry then
			asked = entry.retry
		end
	end
	local third = packet(dir, "document-3")
	local said = if asked then `\n{asked.by}, who sent the node back to you, said: {RETRY_NOTE}\n` else "no retry"
	local feedbackAt = string.find(third, "\n- no commit plan", 1, true)
	local noteAt = string.find(third, said, 1, true)
	report(
		asked ~= nil and asked.by ~= "" and feedbackAt ~= nil and noteAt ~= nil and noteAt > feedbackAt,
		"the note given with --retry is in the retried attempt's packet, under its feedback, saying who gave it",
		string.match(third, "## An earlier attempt was not accepted\n\n(.-)\n## ") or trim(retried.stdout .. retried.stderr)
	)

	shared.driveNode(dir, "good", impl)
	local documents = {}
	for _, entry in workflow.read(dir).records do
		if entry.id == "document" and not entry.asCheck then
			table.insert(documents, entry.status)
		end
	end
	local after = chained(dir)
	report(
		before == "stop" and after == "accept" and waitsOn(dir) == "review" and table.concat(documents, " ") == "failed passed",
		"once the retried writer passes, the chained policy answers as for a run that passed, and the record holds both visits",
		`before the retry {before}, after {after}; document visits: {table.concat(documents, " ")}; waits on {waitsOn(dir)}`
	)

	local revised = limen(f, "run", { "--resume", dir, "--answer", "revise", "--note", REVISE_NOTE })
	local answer = nil
	for _, entry in workflow.read(dir).records do
		if entry.answer and entry.answer.option == "revise" then
			answer = entry.answer
		end
	end
	local name = if answer then answer.name else nil
	local implement = packet(dir, "implement-2")
	report(
		name ~= nil and name ~= "" and waitsOn(dir) == "implement" and string.find(implement, `\n{name}, who sent the work back to implement from review, said: {REVISE_NOTE}\n`, 1, true) ~= nil,
		"the note given with --answer revise is in the next packet of the node it sends the run to, saying who gave it",
		string.match(implement, "## An earlier attempt was not accepted\n\n(.-)\n## ") or trim(revised.stdout .. revised.stderr)
	)
	local runReport = runtime.readFile(`{dir}/report.md`)
	report(
		name ~= nil and string.find(runReport, `revise, answered by {name}`, 1, true) ~= nil,
		"the run's report says who answered",
		string.match(runReport, "\n([^\n]*revise, answered by[^\n]*)") or "no line"
	)
	report(
		not string.find(packet(dir, "document-4"), RETRY_NOTE, 1, true) and not string.find(implement, RETRY_NOTE, 1, true),
		"a note reaches only the node it was given for",
		"the retry note reached a later packet"
	)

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
