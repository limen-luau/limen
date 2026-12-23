--!strict
-- A session reads its packet from a file in its workspace:
--
-- - launch.prompt asks the client to read .limen/local/run/packet.md in its
--   workspace with its file reading tool, and still names limen work show as
--   the fallback if the file cannot be read;
-- - when a node opens an attempt, .limen/local/run/packet.md is written in its
--   workspace with the exact text limen work show prints, in a worktree, in a
--   handoff folder, and in a silo;
-- - a retried attempt updates the file to that attempt's packet, carrying
--   the earlier attempt's feedback;
-- - .limen/local/run/packet.md is outside git and every gate's view, and the
--   ownership and paths gates pass a session that read it, both in-process
--   and through a launched client.
--
-- Run from tests/run or tests/only packet-is-a-file.

local act = require("./fixtures/pull/act")
local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local launch = require("@workflow/launch")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local PACKET_PATH = ".limen/local/run/packet.md"
local PACKET_CLIENT = `{fixtures.ROOT}/tests/fixtures/pull/packet-client.luau`

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function normalize(text: string): string
	return (string.gsub(text, "\r\n", "\n"))
end

local function workChild(f: fixtures.Fixture, verb: string, args: { string }, wfFile: string?): runtime.RunResult
	local argv = { "run", `{fixtures.ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, verb }
	table.move(args, 1, #args, #argv + 1, argv)
	local env: { [string]: string } = { LIMEN_PERSON = "" }
	if wfFile then
		env.LIMEN_TEST_WORKFLOW = wfFile
	end
	return runtime.run(runtime.executable, argv, { env = env })
end

local function cleanupFixture(f: fixtures.Fixture, dir: string)
	if runtime.isFile(`{dir}/run.json`) then
		local view = workflow.read(dir)
		local tree = view.checkpoint.state.worktree
		if tree then
			pcall(workspace.removeWorktree, runtime :: any, tree, true)
		end
		local temp = `{runtime.tempDir()}/limen/{view.run.id}`
		if runtime.isDir(temp) then
			pcall(workspace.remove, runtime, temp)
		end
	end
	pcall(workspace.remove, runtime, f.base)
end

local function visit(view: workflow.View, id: string): workflow.NodeRecord?
	local found = nil
	for _, entry in view.records do
		if entry.id == id then
			found = entry
		end
	end
	return found
end

local function checkOf(entry: workflow.NodeRecord?, id: string): workflow.CheckRecord?
	local found = nil
	for _, check in (entry and entry.checks) or {} do
		if check.node == id then
			found = check
		end
	end
	return found
end

-- Decodes the JSON payload placed in the `done` event's `output` of a
-- packet-client session transcript.
local function transcriptOutput(dir: string, transcript: string?): { [string]: any }
	if typeof(transcript) ~= "string" then
		return {}
	end
	local path = `{dir}/{transcript}`
	if not runtime.isFile(path) then
		return {}
	end
	local out: { [string]: any } = {}
	for line in string.gmatch(runtime.readFile(path), "[^\r\n]+") do
		local ok, event = pcall(runtime.jsonDecode, line)
		if ok and typeof(event) == "table" and (event :: any).kind == "done" and typeof((event :: any).output) == "string" then
			local outOk, decoded = pcall(runtime.jsonDecode, (event :: any).output)
			if outOk and typeof(decoded) == "table" then
				out = decoded :: { [string]: any }
			end
		end
	end
	return out
end

return function(report: Report)
	local impl = shared.registry()

	-- 1. The prompt names .limen/local/run/packet.md and keeps limen work show as fallback.
	do
		local sampleShow = "lune run /limen/limen.luau work show /runs/demo"
		local prompt = launch.prompt(sampleShow)
		local namesFile = string.find(prompt, PACKET_PATH, 1, true) ~= nil
		local namesTool = string.find(string.lower(prompt), "file reading tool", 1, true) ~= nil
		local namesFallback = string.find(prompt, sampleShow, 1, true) ~= nil
		local fileBeforeShow = (string.find(prompt, PACKET_PATH, 1, true) or 99999) < (string.find(prompt, sampleShow, 1, true) or 0)
		report(
			workflow.PACKET == PACKET_PATH and launch.PACKET == PACKET_PATH and namesFile and namesTool and namesFallback and fileBeforeShow,
			"launch.prompt asks the client to read .limen/local/run/packet.md with its file reading tool and keeps limen work show as fallback",
			trim(prompt)
		)
	end

	-- 2. Worktree, handoff folder, and silo each hold .limen/local/run/packet.md
	--    matching limen work show, ignored by git and outside every gate's view.
	do
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f)
		local started = shared.start(f, "interactive", wf, impl)
		local dir = started.dir

		-- Worktree session (implement).
		local atWorktree = (started.awaiting :: workflow.Awaiting).workspace :: string
		local wtPacketFile = `{atWorktree}/{PACKET_PATH}`
		local wtShown = workChild(f, "work", { "show", dir }, wf)
		local wtRecorded = runtime.readFile(`{dir}/packets/implement-1.md`)
		local wtFileText = if runtime.isFile(wtPacketFile) then runtime.readFile(wtPacketFile) else ""
		local wtGitStatus = trim(fixtures.git(atWorktree, { "status", "--porcelain", "--untracked-files=all" }).stdout)
		report(
			runtime.isFile(wtPacketFile)
				and wtFileText == wtRecorded
				and wtShown.ok
				and trim(normalize(wtShown.stdout)) == trim(normalize(wtFileText)),
			"a worktree session's workspace holds .limen/local/run/packet.md with the same text limen work show prints",
			`exists={tostring(runtime.isFile(wtPacketFile))}; file={#wtFileText} bytes; show={#wtShown.stdout} bytes`
		)

		-- .limen/local/run/packet.md is ignored by git and outside ownership and paths gates.
		local gateCtx: workflow.DeterministicContext = {
			state = {
				worktree = started.checkpoint.state.worktree,
				brief = started.checkpoint.state.brief,
				sessions = {
					{
						node = "implement",
						attempt = 1,
						workspace = atWorktree,
						events = {
							{ kind = "call", tool = "Read", input = { file_path = PACKET_PATH }, paths = { PACKET_PATH } },
							{ kind = "call", tool = "Read", input = { file_path = wtPacketFile }, paths = { wtPacketFile } },
						},
					},
				},
			},
			inputs = {},
			run = {
				id = started.run.id,
				root = f.root,
				dir = dir,
				workflow = started.run.workflow,
				pins = started.run.pins,
			} :: any,
			node = { id = "ownership", kind = "gate", role = "engineer" },
			tools = workflow.tools(function() end),
			handoffs = {},
			judging = { node = "implement", attempt = 1 },
		} :: any
		local ownershipResult = gates.ownership(gateCtx)
		local pathsResult = gates.paths(gateCtx)
		local changed = if ownershipResult.details then (ownershipResult.details :: any).changed else nil
		report(
			wtGitStatus == ""
				and ownershipResult.ok
				and typeof(changed) == "table"
				and #changed == 0
				and pathsResult.ok
				and string.find(pathsResult.summary, "2 tool call(s), none reaching a path outside", 1, true) ~= nil,
			"writing .limen/local/run/packet.md leaves git clean and passes ownership (0 changed) and paths on a session that read it",
			`git="{wtGitStatus}"; ownership={ownershipResult.summary}; paths={pathsResult.summary}`
		)

		-- Advance to condense (handoff folder) and document (silo).
		shared.driveNode(dir, "good", impl)
		local atCondense = workflow.read(dir)
		local condenseWs = (atCondense.awaiting :: workflow.Awaiting).workspace :: string
		local condenseFile = `{condenseWs}/{PACKET_PATH}`
		local condenseRecorded = runtime.readFile(`{dir}/packets/condense-1.md`)
		report(
			runtime.isFile(condenseFile) and runtime.readFile(condenseFile) == condenseRecorded,
			"a handoff session's workspace holds .limen/local/run/packet.md matching packets/condense-1.md",
			`exists={tostring(runtime.isFile(condenseFile))}`
		)

		shared.driveNode(dir, "good", impl)
		local atDoc = workflow.read(dir)
		local docData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/document-1.json`)) :: any
		local siloWs = (atDoc.awaiting :: workflow.Awaiting).workspace :: string
		local siloPacketFile = `{siloWs}/{PACKET_PATH}`
		local siloShown = workChild(f, "work", { "show", dir }, wf)
		local siloRecorded = runtime.readFile(`{dir}/packets/document-1.md`)
		local siloFileText = if runtime.isFile(siloPacketFile) then runtime.readFile(siloPacketFile) else ""
		local siloGitStatus = trim(fixtures.git(siloWs, { "status", "--porcelain", "--untracked-files=all" }).stdout)
		report(
			docData.siloed == true
				and runtime.isFile(siloPacketFile)
				and siloFileText == siloRecorded
				and siloShown.ok
				and trim(normalize(siloShown.stdout)) == trim(normalize(siloFileText))
				and siloGitStatus == "",
			"a siloed session's workspace holds .limen/local/run/packet.md with the same text limen work show prints, ignored by the silo's git",
			`siloed={tostring(docData.siloed)}; file={#siloFileText} bytes; git="{siloGitStatus}"`
		)

		cleanupFixture(f, dir)
	end

	-- 3. A retried attempt updates .limen/local/run/packet.md to that attempt's
	--    packet, both in a worktree (same directory) and in a silo.
	do
		local f = fixtures.new(nil)
		local wf = shared.noPreflightWorkflow(f, {
			implement = { retries = 1, checks = { "ownership", "paths" } },
			document = { retries = 1 },
		})
		local started = shared.start(f, "interactive", wf, impl)
		local dir = started.dir

		-- Attempt 1 in the worktree fails ownership; attempt 2 rewrites the file.
		local wtDir = (started.awaiting :: workflow.Awaiting).workspace :: string
		local attempt1Text = runtime.readFile(`{wtDir}/{PACKET_PATH}`)
		local acted = act.act(attempt1Text, "outside-owns")
		workflow.resume({ dir = dir, closing = { by = "client", note = acted.note }, implementations = impl })
		local afterRetry = workflow.read(dir)
		local attempt2Text = runtime.readFile(`{wtDir}/{PACKET_PATH}`)
		local recorded2 = runtime.readFile(`{dir}/packets/implement-2.md`)
		report(
			afterRetry.awaiting ~= nil
				and afterRetry.awaiting.node == "implement"
				and afterRetry.awaiting.attempt == 2
				and attempt2Text == recorded2
				and attempt2Text ~= attempt1Text
				and string.find(attempt2Text, "attempt 2, of the run", 1, true) ~= nil
				and string.find(attempt2Text, "## An earlier attempt was not accepted", 1, true) ~= nil,
			"a retried worktree attempt overwrites .limen/local/run/packet.md with attempt 2's packet and feedback",
			`attempt={tostring(afterRetry.awaiting and afterRetry.awaiting.attempt)}; changed={tostring(attempt2Text ~= attempt1Text)}`
		)

		-- Undo the unowned file, pass implement and condense, then fail document attempt 1.
		fixtures.git(wtDir, { "checkout", "--quiet", "--", "docs/guide.md" })
		shared.driveNode(dir, "good", impl)
		shared.driveNode(dir, "good", impl)
		local doc1View = workflow.read(dir)
		local silo1 = (doc1View.awaiting :: workflow.Awaiting).workspace :: string
		local doc1Text = runtime.readFile(`{silo1}/{PACKET_PATH}`)
		runtime.writeFile(`{silo1}/docs/guide.md`, "# Guide\n\nChanged without a commit plan.\n")
		workflow.resume({ dir = dir, closing = { by = "runner" }, implementations = impl })
		local doc2View = workflow.read(dir)
		local silo2 = (doc2View.awaiting :: workflow.Awaiting).workspace :: string
		local doc2Text = runtime.readFile(`{silo2}/{PACKET_PATH}`)
		local doc2Recorded = runtime.readFile(`{dir}/packets/document-2.md`)
		report(
			doc2View.awaiting ~= nil
				and doc2View.awaiting.node == "document"
				and doc2View.awaiting.attempt == 2
				and silo2 ~= silo1
				and doc2Text == doc2Recorded
				and doc2Text ~= doc1Text
				and string.find(doc2Text, "## An earlier attempt was not accepted", 1, true) ~= nil,
			"a retried silo attempt writes attempt 2's packet with feedback into attempt 2's workspace",
			`attempt={tostring(doc2View.awaiting and doc2View.awaiting.attempt)}; sameSilo={tostring(silo2 == silo1)}`
		)

		cleanupFixture(f, dir)
	end

	-- 4. End-to-end launched run (worktree + silo) reading .limen/local/run/packet.md
	--    through a launcher and reader, judged by ownership and paths gates.
	if runtime.lacks.spawn then
		runtime.print(`skip  launched client reading .limen/local/run/packet.md: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	do
		local f = fixtures.new(nil)
		fixtures.launcher(f, {
			id = "packet-reader",
			command = { runtime.executable, "run", PACKET_CLIENT, "good", "{prompt}" },
			spend = false,
			reader = runs.READER,
		})
		local wf = shared.noPreflightWorkflow(f)
		local ran = workChild(f, "run", { wf, "--input", `brief={f.brief}`, "--policy", "chained", "--launcher", "packet-reader" }, wf)
		local dir = runs.only(f)
		local view = workflow.read(dir)

		local implVisit = visit(view, "implement")
		local docVisit = visit(view, "document")
		local implSessions = if implVisit and typeof(implVisit.details) == "table" then ((implVisit.details :: any).sessions or {}) else {}
		local docSessions = if docVisit and typeof(docVisit.details) == "table" then ((docVisit.details :: any).sessions or {}) else {}
		local implOut = transcriptOutput(dir, implSessions[1] and implSessions[1].transcript)
		local docOut = transcriptOutput(dir, docSessions[1] and docSessions[1].transcript)
		local implRecorded = runtime.readFile(`{dir}/packets/implement-1.md`)
		local docRecorded = runtime.readFile(`{dir}/packets/document-1.md`)
		local implData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/implement-1.json`)) :: any
		local docData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/document-1.json`)) :: any

		report(
			ran.ok
				and view.checkpoint.status == "finished"
				and implOut.exists == true
				and implOut.packet == implRecorded
				and string.find(implOut.prompt or "", PACKET_PATH, 1, true) ~= nil
				and string.find(implOut.prompt or "", implData.show, 1, true) ~= nil,
			"a launched worktree client receives a prompt naming .limen/local/run/packet.md and reads the exact packet from that file",
			`status={view.checkpoint.status}; exists={tostring(implOut.exists)}; match={tostring(implOut.packet == implRecorded)}`
		)
		report(
			docData.siloed == true
				and docOut.exists == true
				and docOut.packet == docRecorded
				and string.find(docOut.prompt or "", PACKET_PATH, 1, true) ~= nil
				and string.find(docOut.prompt or "", docData.show, 1, true) ~= nil,
			"a launched siloed client receives a prompt naming .limen/local/run/packet.md and reads the exact packet from that file",
			`siloed={tostring(docData.siloed)}; exists={tostring(docOut.exists)}; match={tostring(docOut.packet == docRecorded)}`
		)

		local ownershipCheck = checkOf(implVisit, "ownership")
		local pathsCheck = checkOf(implVisit, "paths")
		local docPathsCheck = checkOf(docVisit, "document-paths")
		report(
			ownershipCheck ~= nil
				and ownershipCheck.ok
				and pathsCheck ~= nil
				and pathsCheck.ok
				and string.find(pathsCheck.summary, "2 tool call(s), none reaching a path outside", 1, true) ~= nil
				and docPathsCheck ~= nil
				and docPathsCheck.ok
				and string.find(docPathsCheck.summary, "2 tool call(s), none reaching a path outside", 1, true) ~= nil,
			"ownership and paths gates pass both the worktree and siloed launched sessions that read .limen/local/run/packet.md",
			`ownership={if ownershipCheck then ownershipCheck.summary else "none"}; paths={if pathsCheck then pathsCheck.summary else "none"}; document-paths={if docPathsCheck then docPathsCheck.summary else "none"}`
		)

		cleanupFixture(f, dir)
	end
end
