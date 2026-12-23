--!strict
-- Accepted sprints turn anchored condense decisions into notes beside the code:
--
--   * the condense packet asks for anchors on every decision explaining code;
--   * clearance strips decision anchors so the technical writer never sees code
--     paths while still checking decision and reason text;
--   * the anchors gate resolves every decision anchor against the worktree and
--     fails naming both the decision and the anchor when one matches nothing;
--   * an accepted and integrated run writes one note per anchored decision into
--     the target's notes folder with anchors, run id, brief id, decision and
--     reason, leaves unanchored decisions in the handoff only, lists written
--     notes in the record, and passes `limen notes check`;
--   * a stopped run writes no notes;
--   * an existing note name gets a numbered suffix and is never overwritten;
--   * a target with no planning folder configured writes no notes and says so
--     in the record;
--   * schemas/handoffs/change-facts.json agrees with schema.validate.changeFacts
--     and workflow/handoff.check.
--
-- Run from tests/run or tests/only notes-from-reasons.

local act = require("./fixtures/pull/act")
local fixtures = require("./fixtures/sprint/fixture")
local handoffCheck = require("@workflow/handoff")
local notes = require("@notes")
local planningNodes = require("@planning/deterministic")
local record = require("@planning/record")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function cleanupView(f: fixtures.Fixture, view: workflow.View?)
	if view then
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

-- Runs a sprint on `f` where implement adds `src/greet.luau` alongside
-- `src/hello.txt`, condense writes `facts`, and document updates `docs/guide.md`.
local function driveWithFacts(
	f: fixtures.Fixture,
	facts: { [string]: any },
	policy: workflow.Mode,
	wfFile: string?
): workflow.View
	local impl = shared.registry()
	local started = shared.start(f, policy, wfFile, impl)
	local dir = started.dir
	local view = workflow.read(dir)
	for _ = 1, 20 do
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		local text = workflow.packet(dir, impl) :: string
		local packet = act.read(text)
		local closing: workflow.Closing
		if packet.kind == "engineer" then
			runtime.writeFile(`{packet.workspace}/src/hello.txt`, "hello, world\n")
			runtime.writeFile(
				`{packet.workspace}/src/greet.luau`,
				"--!strict\nlocal greet = {}\n\nfunction greet.say(): string\n\treturn \"hello, world\"\nend\n\nreturn greet\n"
			)
			local body: { [string]: any } = {
				commits = {
					{
						message = "feat: add greeting module and update greeting text",
						files = { "src/hello.txt", "src/greet.luau" },
					},
				},
			}
			if #packet.flags > 0 then
				local answers = {}
				for _, number in packet.flags do
					table.insert(answers, {
						flag = number,
						found = "docs/guide.md says hello; the writer updates it.",
						evidence = act.FLAG_EVIDENCE,
					})
				end
				body.version = 2
				body.answers = answers
			end
			local planDir = string.match(packet.plan :: string, "^(.*)/[^/]+$") :: string
			workspace.makeDirs(runtime :: any, planDir)
			runtime.writeFile(packet.plan :: string, runtime.jsonEncode(body))
			closing = { by = "client", note = "Updated greeting text and added greet module." } :: workflow.Closing
		elseif packet.kind == "handoff" then
			runtime.writeFile(packet.handoff :: string, runtime.jsonEncode(facts))
			closing = { by = "client" } :: workflow.Closing
		else
			local acted = act.act(text, "good")
			closing = (if acted.done then { by = "client", note = acted.note } else { by = "runner" }) :: workflow.Closing
		end
		view = workflow.resume({ dir = dir, closing = closing, implementations = impl }) :: workflow.View
	end
	return workflow.read(dir)
end

-- Fast sprint override: skips setup/preflight/comments while keeping full
-- implement -> commit -> condense (clearance + anchors) -> document -> review -> integrate -> record.
local function sprintWithAnchors(f: fixtures.Fixture): string
	local file = `{f.base}/sprint-anchors.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = { "setup", "preflight", "commands", "comments" },
			patch = {
				worktree = { next = "implement" },
				implement = { retries = 0, checks = { "ownership", "paths", "plan" } },
				condense = { retries = 0 },
				document = { retries = 0 },
			},
		})
	)
	return file
end

-- Fast sprint override without the anchors gate, matching a run started before
-- the anchors gate existed.
local function sprintWithoutAnchors(f: fixtures.Fixture): string
	local file = `{f.base}/sprint-no-anchors.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = { "setup", "preflight", "commands", "comments", "anchors" },
			patch = {
				worktree = { next = "implement" },
				implement = { retries = 0, checks = { "ownership", "paths", "plan" } },
				condense = { retries = 0, checks = { "clearance" } },
				document = { retries = 0 },
			},
		})
	)
	return file
end

local function checkRecordOf(view: workflow.View, nodeId: string, checkId: string): workflow.CheckRecord?
	for _, entry in view.records do
		if entry.id == nodeId and not entry.asCheck then
			for _, check in entry.checks or {} do
				if check.node == checkId then
					return check
				end
			end
		end
	end
	return nil
end

return function(report: Report)
	-- 1. Accepted and integrated run writes one note per anchored decision,
	--    keeps unanchored decisions in the handoff only, lists written notes in
	--    the record, withholds anchors from the technical writer, and passes
	--    `limen notes check` on the landed checkout.
	do
		local f = fixtures.new(nil, { integrate = "fast-forward" })
		local wf = sprintWithAnchors(f)
		local facts = {
			behavior = "The example greets the whole world and exposes a greeting helper.",
			interfaces = { { name = "greet.say", signature = "() -> string" } },
			constraints = { "The greeting stays on one line." },
			decisions = {
				{
					decision = "Keep the greeting in a plain text file",
					reason = "Callers read the greeting directly without running a build step.",
					anchors = { "src/hello.txt" },
				},
				{
					decision = "Expose say as a module function",
					reason = "Callers import one function instead of duplicating the greeting literal.",
					anchors = { "src/greet.luau#say", "src/*.luau" },
				},
				{
					decision = "Leave guide prose to the writer",
					reason = "Documentation voice belongs in the documentation pass.",
				},
			},
			open = runtime.jsonArray({}),
		}

		local view = driveWithFacts(f, facts, "chained", wf)
		local condenseMd = runtime.readFile(`{view.dir}/packets/condense-1.md`)
		local docMd = runtime.readFile(`{view.dir}/packets/document-1.md`)
		local docData = runtime.jsonDecode(runtime.readFile(`{view.dir}/packets/document-1.json`)) :: any
		local docHandoffFile = `{docData.workspace}/.limen/local/run/handoffs/condense.json`
		local docHandoffText = if runtime.isFile(docHandoffFile) then runtime.readFile(docHandoffFile) else ""

		report(
			contains(condenseMd, "For every decision that explains code, include `anchors`")
				and contains(condenseMd, "(`path`, glob, or `path#Symbol`)")
				and contains(condenseMd, "Name no file path outside `decisions[].anchors`"),
			"the condense packet asks for anchors on every decision that explains code in notes format",
			string.match(condenseMd, "For every decision[^\n]*") or "missing anchors prompt"
		)

		report(
			view.checkpoint.status == "finished"
				and not contains(docMd, "src/hello.txt")
				and not contains(docMd, "src/greet.luau#say")
				and not contains(docHandoffText, "src/hello.txt")
				and not contains(docHandoffText, "src/greet.luau#say")
				and contains(docHandoffText, "Keep the greeting in a plain text file"),
			"clearance passes on anchored decisions and the technical writer receives the handoff without code anchors",
			`status={view.checkpoint.status}; docHasPath={tostring(contains(docMd, "src/hello.txt"))}`
		)

		local notesDir = `{f.repo}/.artifacts/notes`
		local loadedNotes, parseIssues = notes.load(runtime, notesDir)
		local byId: { [string]: notes.Note } = {}
		for _, item in loadedNotes do
			byId[item.id] = item
		end
		local plainNote = byId["keep-the-greeting-in-a-plain-text-file"]
		local moduleNote = byId["expose-say-as-a-module-function"]
		local unanchoredNote = byId["leave-guide-prose-to-the-writer"]

		report(
			#parseIssues == 0
				and #loadedNotes == 2
				and plainNote ~= nil
				and table.concat(plainNote.anchors, ",") == "src/hello.txt"
				and plainNote.run == view.run.id
				and plainNote.brief == "say-hello"
				and contains(plainNote.body, "# Keep the greeting in a plain text file")
				and contains(plainNote.body, "Callers read the greeting directly without running a build step.")
				and moduleNote ~= nil
				and table.concat(moduleNote.anchors, ",") == "src/greet.luau#say,src/*.luau"
				and moduleNote.run == view.run.id
				and moduleNote.brief == "say-hello"
				and contains(moduleNote.body, "# Expose say as a module function")
				and unanchoredNote == nil,
			"an accepted run writes one note per anchored decision with anchors, run id, brief id, decision and reason, and skips unanchored decisions",
			`count={#loadedNotes}; issues={table.concat(parseIssues, "; ")}`
		)

		-- `limen notes check` passes on the target checkout against the landed code.
		local checked = runtime.run(
			runtime.executable,
			{ "run", `{ROOT}/limen.luau`, "notes", "check", `{f.root}/targets/example.json` },
			{ env = { LIMEN_PERSON = "" } }
		)
		report(
			checked.ok and contains(checked.stdout, "2 note(s) for example, 3 anchor(s), each naming something"),
			"limen notes check passes on the written notes against the landed code",
			(string.gsub(checked.stdout .. checked.stderr, "%s+$", ""))
		)

		-- The record lists the notes it wrote, and re-renders identically from the run directory.
		local recordPath = (view.run.pins :: any).record :: string
		local recordMd = runtime.readFile(recordPath)
		local recordJsonText = runtime.readFile(`{view.dir}/record.json`)
		local recordData = runtime.jsonDecode(recordJsonText) :: any
		local source = runtime.readFile(`{f.root}/packs/base/templates/record.md`)
		local rebuilt = runtime.jsonEncode(record.build(workflow.read(view.dir), "record")) .. "\n"
		local rerendered = record.render(recordData, source)
		report(
			typeof(recordData.notes) == "table"
				and #recordData.notes == 2
				and contains(recordMd, "## Notes")
				and contains(recordMd, ".artifacts/notes/keep-the-greeting-in-a-plain-text-file.md")
				and contains(recordMd, ".artifacts/notes/expose-say-as-a-module-function.md")
				and rebuilt == recordJsonText
				and rerendered == recordMd,
			"the record lists the written notes and rebuilds and re-renders identically from the run directory",
			`notes={if typeof(recordData.notes) == "table" then #recordData.notes else 0}; rebuiltSame={tostring(rebuilt == recordJsonText)}`
		)

		cleanupView(f, view)
	end

	-- 2. A decision with an anchor matching nothing fails the anchors gate
	--    naming both the decision and the anchor, and writes no notes.
	do
		local f = fixtures.new(nil, { integrate = "fast-forward" })
		local wf = sprintWithAnchors(f)
		local badFacts = {
			behavior = "The example greets the whole world.",
			interfaces = runtime.jsonArray({}),
			constraints = runtime.jsonArray({}),
			decisions = {
				{
					decision = "Keep the greeting isolated",
					reason = "Isolation makes testing straightforward.",
					anchors = { "src/missing-file.luau", "src/greet.luau#no_such_symbol" },
				},
			},
			open = runtime.jsonArray({}),
		}
		local view = driveWithFacts(f, badFacts, "chained", wf)
		local anchorCheck = checkRecordOf(view, "condense", "anchors")
		local notesDir = `{f.repo}/.artifacts/notes`
		local hasNotes = runtime.isDir(notesDir) and #runtime.listDir(notesDir) > 0

		report(
			anchorCheck ~= nil
				and not anchorCheck.ok
				and contains(anchorCheck.summary, "Keep the greeting isolated")
				and contains(anchorCheck.summary, "src/missing-file.luau")
				and contains(anchorCheck.summary, "src/greet.luau#no_such_symbol")
				and not hasNotes,
			"a decision with an anchor matching nothing fails the anchors gate naming both the decision and the anchor, and writes no notes",
			if anchorCheck then anchorCheck.summary else "no anchors check record"
		)

		cleanupView(f, view)
	end

	-- 3. A stopped run (even with valid anchored decisions) writes no notes.
	do
		local f = fixtures.new(nil, { integrate = "fast-forward" })
		local wf = sprintWithAnchors(f)
		local goodFacts = {
			behavior = "The example greets the whole world.",
			interfaces = runtime.jsonArray({}),
			constraints = runtime.jsonArray({}),
			decisions = {
				{
					decision = "Keep the greeting in a plain text file",
					reason = "Callers read it directly.",
					anchors = { "src/hello.txt" },
				},
			},
			open = runtime.jsonArray({}),
		}
		local awaitingReview = driveWithFacts(f, goodFacts, "interactive", wf)
		local impl = shared.registry()
		local stopped = workflow.resume({
			dir = awaitingReview.dir,
			answer = "stop",
			implementations = impl,
		}) :: workflow.View
		local notesDir = `{f.repo}/.artifacts/notes`
		local hasNotes = runtime.isDir(notesDir) and #runtime.listDir(notesDir) > 0
		local recordData = runtime.jsonDecode(runtime.readFile(`{stopped.dir}/record.json`)) :: any

		report(
			awaitingReview.awaiting ~= nil
				and awaitingReview.awaiting.node == "review"
				and stopped.checkpoint.status == "finished"
				and not hasNotes
				and typeof(recordData.notes) == "table"
				and #recordData.notes == 0,
			"a stopped run writes no notes even when condense produced valid anchored decisions",
			`awaiting={tostring(awaitingReview.awaiting and awaitingReview.awaiting.node)}; hasNotes={tostring(hasNotes)}`
		)

		cleanupView(f, stopped)
	end

	-- 4. An existing note name gets a numbered suffix and is never overwritten.
	do
		local f = fixtures.new(nil, { integrate = "fast-forward" })
		local wf = sprintWithAnchors(f)
		local notesDir = `{f.repo}/.artifacts/notes`
		workspace.makeDirs(runtime :: any, notesDir)
		local original = "---\nanchors:\n  - src/hello.txt\n---\n\nORIGINAL-NOTE-SENTINEL\n"
		runtime.writeFile(`{notesDir}/keep-the-greeting-in-a-plain-text-file.md`, original)

		local facts = {
			behavior = "The example greets the whole world.",
			interfaces = runtime.jsonArray({}),
			constraints = runtime.jsonArray({}),
			decisions = {
				{
					decision = "Keep the greeting in a plain text file",
					reason = "First decision with a colliding slug.",
					anchors = { "src/hello.txt" },
				},
				{
					decision = "Keep the greeting in a plain text file!",
					reason = "Second decision with the same slug.",
					anchors = { "src/greet.luau#say" },
				},
			},
			open = runtime.jsonArray({}),
		}
		local view = driveWithFacts(f, facts, "chained", wf)
		local firstStillOriginal = runtime.readFile(`{notesDir}/keep-the-greeting-in-a-plain-text-file.md`) == original
		local secondPath = `{notesDir}/keep-the-greeting-in-a-plain-text-file-2.md`
		local thirdPath = `{notesDir}/keep-the-greeting-in-a-plain-text-file-3.md`
		local secondNote = if runtime.isFile(secondPath) then notes.parse(runtime.readFile(secondPath), "second") else nil
		local thirdNote = if runtime.isFile(thirdPath) then notes.parse(runtime.readFile(thirdPath), "third") else nil
		local recordMd = runtime.readFile((view.run.pins :: any).record :: string)

		report(
			view.checkpoint.status == "finished"
				and firstStillOriginal
				and secondNote ~= nil
				and contains((secondNote :: notes.Note).body, "First decision with a colliding slug.")
				and thirdNote ~= nil
				and contains((thirdNote :: notes.Note).body, "Second decision with the same slug.")
				and contains(recordMd, "keep-the-greeting-in-a-plain-text-file-2.md")
				and contains(recordMd, "keep-the-greeting-in-a-plain-text-file-3.md"),
			"an existing note name is never overwritten and collisions receive numbered suffixes (-2, -3)",
			`originalIntact={tostring(firstStillOriginal)}; has2={tostring(secondNote ~= nil)}; has3={tostring(thirdNote ~= nil)}`
		)

		cleanupView(f, view)
	end

	-- 5. A target with no planning folder configured writes no notes and says so
	--    in the record.
	do
		local f = fixtures.new(nil, { integrate = "fast-forward" })
		-- Remove the default .artifacts folder so the target has neither
		-- target.planning configured nor an existing planning directory.
		workspace.remove(runtime, `{f.repo}/.artifacts`)

		local runDir = `{f.base}/runs/no-planning`
		workspace.makeDirs(runtime :: any, `{runDir}/nodes`)
		local runId = "20261223T000000Z-noplan"
		local runObj = {
			id = runId,
			workflow = { id = "sprint", version = "0.6.0", start = "record", nodes = { { id = "record", kind = "deterministic", run = "record" } } },
			name = "sprint@0.6.0",
			file = fixtures.SPRINT,
			root = f.root,
			inputs = { brief = "synthetic" },
			policy = "chained",
			runtime = "lune",
			started = "2026-12-23T00:00:00Z",
			pins = {
				target = "example",
				targetFile = `{f.root}/targets/example.json`,
				integrated = { strategy = "fast-forward", branch = "main", from = "0000000", to = "1111111" },
			},
		}
		local stateObj = {
			status = "running",
			next = "record",
			sequence = 0,
			visits = {},
			cost = 0,
			state = {
				brief = {
					id = "no-plan-brief",
					title = "No planning folder",
					target = "example",
					role = "engineer",
					base = "main",
					workflow = "sprint",
					text = "# No planning folder\n",
				},
			},
			handoffs = {
				condense = {
					behavior = "Updates greeting.",
					interfaces = runtime.jsonArray({}),
					constraints = runtime.jsonArray({}),
					decisions = {
						{
							decision = "Keep greeting plain",
							reason = "Simple to read.",
							anchors = { "src/hello.txt" },
						},
					},
					open = runtime.jsonArray({}),
				},
			},
			checked = {},
		}
		runtime.writeFile(`{runDir}/run.json`, runtime.jsonEncode(runObj) .. "\n")
		runtime.writeFile(`{runDir}/state.json`, runtime.jsonEncode(stateObj) .. "\n")

		local res = planningNodes.record({
			state = stateObj.state,
			inputs = runObj.inputs,
			run = {
				id = runId,
				workflow = runObj.workflow,
				name = runObj.name,
				file = runObj.file,
				root = f.root,
				inputs = runObj.inputs,
				policy = "chained",
				runtime = "lune",
				started = runObj.started,
				pins = runObj.pins,
				dir = runDir,
			},
			node = { id = "record", kind = "deterministic", run = "record" },
			tools = workflow.tools(function() end),
			handoffs = {},
		} :: any)

		local recordData = runtime.jsonDecode(runtime.readFile(`{runDir}/record.json`)) :: any
		local recordPath = if res.pins and typeof(res.pins.record) == "string" then res.pins.record else ""
		local recordMd = if recordPath ~= "" and runtime.isFile(recordPath) then runtime.readFile(recordPath) else ""
		local notesDirExists = runtime.isDir(`{f.repo}/.artifacts/notes`)

		report(
			res.ok
				and not notesDirExists
				and recordData.notesSkipped == "no planning folder configured"
				and contains(recordMd, "No notes were written: no planning folder configured."),
			"a target with no planning folder configured writes no notes and says so in the record",
			`ok={tostring(res.ok)}; notesDir={tostring(notesDirExists)}; skipped={tostring(recordData.notesSkipped)}`
		)

		cleanupView(f, nil)
	end

	-- 6. Schema agrees with its validator (both schema.validate.changeFacts
	--    and workflow/handoff.check).
	do
		local glossary = schema.load.glossary("schemas")
		local changeFactsSchema = runtime.jsonDecode(runtime.readFile("schemas/handoffs/change-facts.json")) :: { [string]: any }
		report(
			changeFactsSchema.version == "0.2.0",
			"schemas/handoffs/change-facts.json is bumped to version 0.2.0",
			`version={tostring(changeFactsSchema.version)}`
		)

		local cases: { { label: string, value: any, expectOk: boolean } } = {
			{
				label = "anchored decision",
				expectOk = true,
				value = {
					behavior = "Greets everyone.",
					interfaces = {},
					constraints = {},
					decisions = {
						{ decision = "Keep plain text", reason = "Easy to read.", anchors = { "src/hello.txt", "src/greet.luau#say", "src/**/*.luau" } },
					},
					open = {},
				},
			},
			{
				label = "unanchored decision",
				expectOk = true,
				value = {
					behavior = "Greets everyone.",
					interfaces = {},
					constraints = {},
					decisions = { { decision = "Keep plain text", reason = "Easy to read." } },
					open = {},
				},
			},
			{
				label = "empty anchors list",
				expectOk = false,
				value = {
					behavior = "Greets everyone.",
					interfaces = {},
					constraints = {},
					decisions = { { decision = "Keep plain text", reason = "Easy to read.", anchors = {} } },
					open = {},
				},
			},
			{
				label = "escape anchor",
				expectOk = false,
				value = {
					behavior = "Greets everyone.",
					interfaces = {},
					constraints = {},
					decisions = { { decision = "Escape", reason = "Bad.", anchors = { "../outside.luau" } } },
					open = {},
				},
			},
			{
				label = "trailing hash anchor",
				expectOk = false,
				value = {
					behavior = "Greets everyone.",
					interfaces = {},
					constraints = {},
					decisions = { { decision = "Empty symbol", reason = "Bad.", anchors = { "src/greet.luau#" } } },
					open = {},
				},
			},
		}

		local mismatches: { string } = {}
		for _, case in cases do
			local handoffIssues = handoffCheck.check(changeFactsSchema, case.value, glossary)
			local val, luauIssues = schema.validate.changeFacts(case.value, "handoff")
			local schemaOk = #handoffIssues == 0
			local luauOk = val ~= nil and #luauIssues == 0
			if schemaOk ~= case.expectOk or luauOk ~= case.expectOk then
				table.insert(
					mismatches,
					`{case.label}: expected {case.expectOk}, schema={schemaOk} ({table.concat(handoffIssues, "; ")}), luau={luauOk} ({table.concat(luauIssues, "; ")})`
				)
			end
		end
		report(
			#mismatches == 0,
			"schemas/handoffs/change-facts.json, workflow/handoff.check, and schema.validate.changeFacts agree on every anchor case",
			if #mismatches == 0 then `{#cases} case(s) agreed` else table.concat(mismatches, " | ")
		)
	end

	-- 7. A scripted handoff that reaches record without the anchors gate writes
	--    only resolving anchors, lists dropped anchors under the note with
	--    reasons, skips a decision with no resolving anchor, and passes
	--    `limen notes check` on every note written.
	do
		local f = fixtures.new(nil, { integrate = "fast-forward" })
		local wf = sprintWithoutAnchors(f)
		local facts = {
			behavior = "The example greets the whole world and exposes a greeting helper.",
			interfaces = { { name = "greet.say", signature = "() -> string" } },
			constraints = { "The greeting stays on one line." },
			decisions = {
				{
					decision = "Keep the greeting in a plain text file",
					reason = "Callers read the greeting directly without running a build step.",
					anchors = { "src/hello.txt", "docs import", "src/greet.luau#missing" },
				},
				{
					decision = "Skip dry-run prose",
					reason = "Flags without matching files never become notes.",
					anchors = { "--dry-run", "src/*.luau#say" },
				},
			},
			open = runtime.jsonArray({}),
		}

		local view = driveWithFacts(f, facts, "chained", wf)
		local notesDir = `{f.repo}/.artifacts/notes`
		local loadedNotes, parseIssues = notes.load(runtime, notesDir)
		local keptNote = if #loadedNotes == 1 then loadedNotes[1] else nil
		local recordPath = (view.run.pins :: any).record :: string
		local recordMd = runtime.readFile(recordPath)
		local recordJsonText = runtime.readFile(`{view.dir}/record.json`)
		local recordData = runtime.jsonDecode(recordJsonText) :: any
		local source = runtime.readFile(`{f.root}/packs/base/templates/record.md`)
		local rebuilt = runtime.jsonEncode(record.build(workflow.read(view.dir), "record")) .. "\n"
		local rerendered = record.render(recordData, source)

		report(
			view.checkpoint.status == "finished"
				and #parseIssues == 0
				and #loadedNotes == 1
				and keptNote ~= nil
				and keptNote.id == "keep-the-greeting-in-a-plain-text-file"
				and table.concat(keptNote.anchors, ",") == "src/hello.txt"
				and not runtime.isFile(`{notesDir}/skip-dry-run-prose.md`),
			"without the anchors gate, record keeps only resolving anchors on written notes and writes no note for a decision with no resolving anchor",
			`count={#loadedNotes}; anchors={if keptNote then table.concat(keptNote.anchors, ",") else "none"}`
		)

		report(
			typeof(recordData.notes) == "table"
				and #recordData.notes == 1
				and typeof(recordData.notes[1].dropped) == "table"
				and #recordData.notes[1].dropped == 2
				and contains(recordMd, "  - Dropped anchor `docs import`: names no file")
				and contains(recordMd, "  - Dropped anchor `src/greet.luau#missing`: src/greet.luau declares no missing")
				and typeof(recordData.skippedNotes) == "table"
				and #recordData.skippedNotes == 1
				and contains(recordMd, "- Skipped: Skip dry-run prose (`--dry-run, src/*.luau#say`)")
				and contains(recordMd, "  - Dropped anchor `--dry-run`: names no file")
				and contains(recordMd, "  - Dropped anchor `src/*.luau#say`: names a symbol in a glob; name one file")
				and rebuilt == recordJsonText
				and rerendered == recordMd,
			"the record lists dropped anchors with reasons under the note, lists skipped decisions with their anchors, and rebuilds identically",
			`dropped={if recordData.notes[1] and recordData.notes[1].dropped then #recordData.notes[1].dropped else 0}; skipped={if recordData.skippedNotes then #recordData.skippedNotes else 0}`
		)

		local checked = runtime.run(
			runtime.executable,
			{ "run", `{ROOT}/limen.luau`, "notes", "check", `{f.root}/targets/example.json` },
			{ env = { LIMEN_PERSON = "" } }
		)
		report(
			checked.ok and contains(checked.stdout, "1 note(s) for example, 1 anchor(s), each naming something"),
			"limen notes check passes on every note written after record drops unresolvable anchors",
			(string.gsub(checked.stdout .. checked.stderr, "%s+$", ""))
		)

		cleanupView(f, view)
	end

	-- 8. When no anchored decision has any resolving anchor, record writes no
	--    notes directory and still renders one Notes section listing skipped
	--    decisions.
	do
		local f = fixtures.new(nil, { integrate = "fast-forward" })
		local wf = sprintWithoutAnchors(f)
		local facts = {
			behavior = "The example greets the whole world.",
			interfaces = runtime.jsonArray({}),
			constraints = runtime.jsonArray({}),
			decisions = {
				{
					decision = "Explain missing flag",
					reason = "No file matches this anchor.",
					anchors = { "--dry-run" },
				},
			},
			open = runtime.jsonArray({}),
		}

		local view = driveWithFacts(f, facts, "chained", wf)
		local notesDirExists = runtime.isDir(`{f.repo}/.artifacts/notes`)
		local recordPath = (view.run.pins :: any).record :: string
		local recordMd = runtime.readFile(recordPath)
		local _, notesHeadingCount = string.gsub(recordMd, "\n## Notes\n", "")

		report(
			view.checkpoint.status == "finished"
				and not notesDirExists
				and notesHeadingCount == 1
				and contains(recordMd, "- Skipped: Explain missing flag (`--dry-run`)")
				and contains(recordMd, "  - Dropped anchor `--dry-run`: names no file"),
			"when every anchored decision is skipped, record creates no notes folder and renders one Notes section",
			`notesDir={tostring(notesDirExists)}; headings={notesHeadingCount}`
		)

		cleanupView(f, view)
	end

	-- 9. Anchor resolution inspects the integrated head commit, not the
	--    checkout's current working tree (which may hold other work or sit on
	--    the unmerged base branch).
	do
		local f = fixtures.new(nil, { integrate = "branch" })
		local wf = sprintWithoutAnchors(f)
		-- Place an unrelated file in the checkout's working tree that is not
		-- part of the run's branch; under `integrate = "branch"`, `main` also
		-- lacks `src/greet.luau` while the integrated head commit has it.
		runtime.writeFile(`{f.repo}/src/other-work.luau`, "return 1\n")

		local facts = {
			behavior = "The example greets the whole world and exposes a greeting helper.",
			interfaces = { { name = "greet.say", signature = "() -> string" } },
			constraints = runtime.jsonArray({}),
			decisions = {
				{
					decision = "Expose say as a module function",
					reason = "Callers import one function instead of duplicating the greeting literal.",
					anchors = { "src/greet.luau#say", "src/other-work.luau" },
				},
			},
			open = runtime.jsonArray({}),
		}

		local view = driveWithFacts(f, facts, "chained", wf)
		local notesDir = `{f.repo}/.artifacts/notes`
		local loadedNotes, parseIssues = notes.load(runtime, notesDir)
		local written = if #loadedNotes == 1 then loadedNotes[1] else nil
		local recordPath = (view.run.pins :: any).record :: string
		local recordMd = runtime.readFile(recordPath)

		report(
			view.checkpoint.status == "finished"
				and #parseIssues == 0
				and written ~= nil
				and table.concat(written.anchors, ",") == "src/greet.luau#say"
				and not runtime.isFile(`{f.repo}/src/greet.luau`)
				and contains(recordMd, "  - Dropped anchor `src/other-work.luau`: names no file"),
			"record resolves anchors against the integrated head rather than the checkout's current working tree",
			`anchors={if written then table.concat(written.anchors, ",") else "none"}`
		)

		cleanupView(f, view)
	end
end
