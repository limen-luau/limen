--!strict
-- `jig run --resume <id> --recheck <node> --note <why>` on a fixture run. Its
-- brief's first Done when command looks for a flag file outside the workspace,
-- which preflight expects to fail on the base, and which stays down through
-- the implement node's one attempt, so the run is failed by that check and
-- paused at review. The check is then fixed by raising the flag, with nothing
-- in the workspace changed: a recheck passes, the run goes on to the node's
-- next as though the attempt had passed, and the record holds both verdicts.
-- Refused, each naming why: a recheck with no note, after the workspace
-- changed, on a node whose attempt timed out, on one whose client ran out of
-- budget, and on a run that is not paused. A recheck that fails leaves the
-- run where it was.
--
-- Run from tests/run. No paid session.

local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local CLIENT = `{ROOT}/tests/fixtures/pull/client.luau`

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- A fixture whose brief also asks for `flag` to exist, and a sprint workflow
-- whose implement node takes one attempt.
local function flagged(fields: { [string]: any }?): (fixtures.Fixture, string, string)
	local f = fixtures.new(nil, fields)
	local flag = `{f.base}/flag`
	local text = runtime.readFile(f.brief)
	local fence = `\`\`\`sh fail-to-pass\ntest -f "{flag}"\n\`\`\`\n\n`
	runtime.writeFile(f.brief, (string.gsub(text, "## Done when\r?\n\r?\n", function(heading: string): string
		return heading .. fence
	end, 1)))
	local file = `{f.base}/sprint.json`
	runtime.writeFile(file, runtime.jsonEncode({ extends = fixtures.SPRINT, patch = { implement = { retries = 0 } } }))
	return f, flag, file
end

local function child(f: fixtures.Fixture, file: string, verb: string, args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "", JIG_TEST_WORKFLOW = file } })
end

local function only(f: fixtures.Fixture): string
	local id = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		id = name
	end
	return `{f.base}/runs/{id}`
end

-- The scripted client for each agent node the run waits on, until it waits on none.
local function work(dir: string)
	for _ = 1, 6 do
		local view = workflow.read(dir)
		if not (view.awaiting and view.awaiting.kind == "agent") then
			return
		end
		local data = runtime.jsonDecode(runtime.readFile(`{dir}/{((view.checkpoint.working :: any).packet).data}`)) :: any
		runtime.run(runtime.executable, { "run", CLIENT, "good", launch.prompt(data.show) }, { cwd = data.workspace, env = { JIG_PERSON = "" } })
	end
end

local function waitsOn(dir: string): string
	local view = workflow.read(dir)
	return if view.awaiting then view.awaiting.node else view.checkpoint.status
end

local function last(dir: string): workflow.NodeRecord
	local records = workflow.read(dir).records
	return records[#records]
end

return function(report: Report)
	local f, flag, file = flagged(nil)
	local started = child(f, file, "work", { "start", f.brief, "--policy", "interactive" })
	local dir = only(f)
	work(dir)
	local failedRecord = last(dir)
	for _, entry in workflow.read(dir).records do
		if entry.id == "implement" then
			failedRecord = entry
		end
	end
	report(
		started.ok and waitsOn(dir) == "review" and failedRecord.id == "implement" and string.find(failedRecord.summary, "the last failed commands", 1, true) ~= nil,
		"a fixture run whose implement node fails its commands check on the flag waits at review",
		`waits on {waitsOn(dir)}; {failedRecord.id} {failedRecord.status}: {failedRecord.summary}`
	)
	local function recheck(note: string?): runtime.RunResult
		local args = { "--resume", dir, "--recheck", "implement" }
		if note then
			table.insert(args, "--note")
			table.insert(args, note)
		end
		return child(f, file, "run", args)
	end

	local silent = recheck(nil)
	report(not silent.ok and string.find(silent.stdout .. silent.stderr, "give --note", 1, true) ~= nil, "a recheck with no note is refused, asking for one", trim(silent.stdout .. silent.stderr))

	-- The workspace changed since the attempt closed: a new file, then the same files with other contents.
	local worktree = workflow.read(dir).checkpoint.state.worktree
	runtime.writeFile(`{worktree.dir}/src/extra.txt`, "added after\n")
	local added = recheck("the flag check was wrong")
	runtime.removeFile(`{worktree.dir}/src/extra.txt`)
	local hello = runtime.readFile(`{worktree.dir}/src/hello.txt`)
	runtime.writeFile(`{worktree.dir}/src/hello.txt`, hello .. "and more\n")
	local edited = recheck("the flag check was wrong")
	runtime.writeFile(`{worktree.dir}/src/hello.txt`, hello)
	report(
		not added.ok and string.find(added.stdout .. added.stderr, "the workspace changed since attempt 1 closed: src/extra.txt", 1, true) ~= nil
			and not edited.ok
			and string.find(edited.stdout .. edited.stderr, "the same files, with other contents", 1, true) ~= nil
			and waitsOn(dir) == "review",
		"a recheck is refused once the workspace changed since the attempt closed, by a new file or by a file's contents",
		`{trim(added.stdout .. added.stderr)} | {trim(edited.stdout .. edited.stderr)}`
	)

	-- Still down: the recheck runs every check, fails, and leaves the run where it was.
	local before = #workflow.read(dir).records
	local down = recheck("the flag check was wrong")
	local downRecord = last(dir)
	report(
		down.code == 1
			and waitsOn(dir) == "review"
			and #workflow.read(dir).records == before + 1
			and downRecord.recheck ~= nil
			and downRecord.status == "failed"
			and string.find(downRecord.summary, "commands still fails", 1, true) ~= nil,
		"a recheck whose checks still fail is recorded as failed, and the run still waits at review",
		`exit {down.code}; {downRecord.summary}`
	)

	-- Fixed: the flag is up, nothing in the workspace changed.
	runtime.writeFile(flag, "up\n")
	local up = recheck("the flag was missing from the environment, not the work")
	local upRecord: workflow.NodeRecord? = nil
	for _, entry in workflow.read(dir).records do
		if entry.recheck and entry.status == "passed" then
			upRecord = entry
		end
	end
	local after = workflow.read(dir).records
	local following = nil
	for index, entry in after do
		if entry == upRecord or (upRecord and entry.n == upRecord.n) then
			following = after[index + 1]
		end
	end
	report(
		up.ok
			and upRecord ~= nil
			and (upRecord :: any).recheck.before.check == "commands"
			and (upRecord :: any).recheck.after.ok == true
			and (upRecord :: any).recheck.compared == "hash"
			and following ~= nil
			and following.id == "commit"
			and following.status == "passed",
		"once the check is fixed, a recheck passes and the run takes the node's next, commit, as though the attempt had passed",
		`{trim(up.stdout .. up.stderr)}`
	)
	work(dir)
	local answered = child(f, file, "run", { "--resume", dir, "--answer", "accept" })
	local recordFile = `{f.repo}/{f.layout.root}/{f.layout.records}/3_greetings/say-hello.md`
	local record = if runtime.isFile(recordFile) then runtime.readFile(recordFile) else ""
	report(
		answered.ok
			and workflow.read(dir).checkpoint.status == "finished"
			and string.find(record, "## Rechecks", 1, true) ~= nil
			and string.find(record, "the flag was missing from the environment, not the work", 1, true) ~= nil
			and string.find(record, "Before: commands failed:", 1, true) ~= nil
			and string.find(record, "Again: every check passed", 1, true) ~= nil
			and string.find(record, "Again: commands failed:", 1, true) ~= nil
			and string.find(record, "found as the attempt left it by its hash", 1, true) ~= nil,
		"the run finishes, and its record holds each recheck as its own entry: who asked, the note, the commit, and both verdicts",
		if record == "" then trim(answered.stdout .. answered.stderr) else (string.match(record, "## Rechecks.-\n\n## ") or string.match(record, "## Rechecks.*$") or "")
	)
	local finished = recheck("again")
	report(not finished.ok and string.find(finished.stdout .. finished.stderr, "the run is finished, not paused", 1, true) ~= nil, "a recheck of a run that is not paused is refused", trim(finished.stdout .. finished.stderr))
	local tree = workflow.read(dir).checkpoint.state.worktree
	if tree then
		workspace.removeWorktree(runtime :: any, tree, true)
	end
	workspace.remove(runtime, f.base)

	if runtime.lacks.spawn then
		runtime.print(`skip  rechecks after a timeout or a spent budget: {runtime.name} cannot stop a client it starts, so they run on Lune`)
		return
	end

	-- A client that timed out.
	local g, _, gFile = flagged(nil)
	fixtures.scripted(g, "scripted-hang", "hang")
	runtime.writeFile(gFile, runtime.jsonEncode({ extends = fixtures.SPRINT, patch = { implement = { retries = 0, budget = { usd = 1, turns = 20, seconds = 4 } } } }))
	child(g, gFile, "run", { gFile, "--input", `brief={g.brief}`, "--launcher", "scripted-hang" })
	local gDir = only(g)
	local timedOut = child(g, gFile, "run", { "--resume", gDir, "--recheck", "implement", "--note", "judge it again" })
	report(
		not timedOut.ok and string.find(timedOut.stdout .. timedOut.stderr, "attempt 1 timed out", 1, true) ~= nil,
		"a recheck of a node whose attempt timed out is refused, saying so",
		trim(timedOut.stdout .. timedOut.stderr)
	)
	workspace.remove(runtime, g.base)

	-- A client that ran out of budget.
	local h, _, hFile = flagged(nil)
	fixtures.launcher(h, {
		id = "exhausted",
		command = { runtime.executable, "run", `{ROOT}/tests/fixtures/pull/replay.luau`, `{ROOT}/tests/fixtures/pull/claude-exhausted.jsonl`, "0" },
		spend = true,
		reports = "claude-code",
	})
	child(h, hFile, "run", { hFile, "--input", `brief={h.brief}`, "--launcher", "exhausted" })
	local hDir = only(h)
	local spent = child(h, hFile, "run", { "--resume", hDir, "--recheck", "implement", "--note", "judge it again" })
	report(
		waitsOn(hDir) == "review" and not spent.ok and string.find(spent.stdout .. spent.stderr, "attempt 1 ran out of budget", 1, true) ~= nil,
		"a recheck of a node whose client ran out of budget is refused, saying so",
		`waits on {waitsOn(hDir)}; {trim(spent.stdout .. spent.stderr)}`
	)
	workspace.remove(runtime, h.base)
end
