--!strict
-- Live session transcripts and attempt-checking announcements:
--
-- - the transcript header is written on start and each printed line is
--   appended as it arrives, readable mid-session while the client waits;
-- - once the client finishes, the transcript matches the expected format
--   byte for byte and parses cleanly through the fixture reader;
-- - session.started names the transcript relative to the run directory;
-- - checks.started is emitted after session.ended and before the first check
--   event of that attempt, validating against schemas/run-event.json;
-- - an existing transcript is refused before any header is written.
--
-- Run from tests/run or tests/only live-transcripts.

local command = require("@workflow/command")
local events = require("@workflow/events")
local fixtures = require("./fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local nodes = require("./fixtures/workflows/nodes")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local LIVE_CLIENT = `{ROOT}/tests/fixtures/pull/live-client.luau`

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function splitLines(text: string): { string }
	local out: { string } = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		table.insert(out, line)
	end
	return out
end

local function checkEvents(
	dir: string,
	eventListSchema: { [string]: any },
	loadedSchemas: { [string]: { [string]: any } }
): (boolean, { schema.RunEvent }, string)
	local path = `{dir}/{events.LOG}`
	if not runtime.isFile(path) then
		return false, {}, `{path} does not exist`
	end
	local decoded: { schema.RunEvent } = {}
	local lineNo = 0
	for line in string.gmatch(runtime.readFile(path), "[^\r\n]+") do
		lineNo += 1
		local ok, value = pcall(runtime.jsonDecode, line)
		if not ok or typeof(value) ~= "table" then
			return false, decoded, `line {lineNo}: invalid JSON`
		end
		local event = value :: schema.RunEvent
		if event.seq ~= lineNo then
			return false, decoded, `line {lineNo}: expected seq {lineNo}, got {tostring(event.seq)}`
		end
		local validated, valIssues = schema.validate.runEvent(event)
		if not validated or #valIssues > 0 then
			return false, decoded, `line {lineNo}: validator={joined(valIssues)}`
		end
		table.insert(decoded, event)
	end
	if #decoded == 0 then
		return false, decoded, "events.jsonl is empty"
	end
	local issues, errs = schema.checker.check(eventListSchema, decoded, {
		root = "events",
		schemas = loadedSchemas,
	})
	if #errs > 0 or issues == nil or #issues > 0 then
		return false, decoded, `schema={joined(errs)}; value={joined(issues)}`
	end
	return true, decoded, `{#decoded} event(s), seq 1..{#decoded}`
end

local function findKind(list: { schema.RunEvent }, kind: string, predicate: ((schema.RunEvent) -> boolean)?): (number?, schema.RunEvent?)
	for index, event in list do
		if event.kind == kind and (predicate == nil or predicate(event)) then
			return index, event
		end
	end
	return nil, nil
end

local function parseWithReader(lines: { string }): ({ harness.Event }?, string?)
	local reader, openErr = harness.openReader(runs.READER)
	if not reader then
		return nil, openErr
	end
	local out: { harness.Event } = {}
	for _, line in lines do
		local found, readErr = reader:read(line)
		if readErr then
			reader:close()
			return nil, readErr
		end
		for _, event in found :: { harness.Event } do
			table.insert(out, event)
		end
	end
	reader:close()
	return out, nil
end

local function waitFor(condition: () -> boolean, seconds: number): boolean
	local deadline = runtime.now() + seconds
	while not condition() do
		if runtime.now() > deadline then
			return false
		end
		runtime.sleep(0.01)
	end
	return true
end

return function(report: Report)
	local loadedSchemas, schemaIssues = schema.load.schemas("schemas")
	if not loadedSchemas or not loadedSchemas["run-event.json"] then
		report(false, "schemas/run-event.json loads for live-transcripts tests", joined(schemaIssues))
		return
	end
	local eventListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/run-event.json" },
	}

	-- 1. Both runtimes: session.started transcript and checks.started ordering.
	do
		local runsDir = scratch("live-events")
		local wfFile = `{runsDir}/checks.json`
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "live-events",
				version = "0.1.0",
				start = "work",
				nodes = {
					{ id = "work", kind = "agent", run = "work", retries = 0, checks = { "judge" }, next = "judge" },
					{ id = "judge", kind = "gate", run = "judge" },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "agent", "work", nodes.pulled(function(): workflow.Result
			return { ok = true, summary = "worked" }
		end))
		workflow.register(registry, "gate", "judge", function(): workflow.Result
			return { ok = true, summary = "judged ok" }
		end)

		local created = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		workflow.resume({ dir = created.dir, implementations = registry })
		workflow.launch(created.dir, { launcher = "sim", attempt = 1, transcript = "sessions/work-1-1.txt" })
		workflow.client(created.dir, { launcher = "sim", attempt = 1, transcript = "sessions/work-1-1.txt", seconds = 0.05, ok = true })
		local final = workflow.resume({ dir = created.dir, closing = { by = "client" }, implementations = registry })

		local logOk, logEvents, logDetail = checkEvents(created.dir, eventListSchema, loadedSchemas)
		local iStart, startEvent = findKind(logEvents, "session.started", function(e)
			return e.node == "work" and e.attempt == 1
		end)
		local iEnd = findKind(logEvents, "session.ended", function(e)
			return e.node == "work" and e.attempt == 1
		end)
		local iChecks, checksEvent = findKind(logEvents, "checks.started", function(e)
			return e.node == "work" and e.attempt == 1
		end)
		local iFirstCheck = findKind(logEvents, "check.passed", function(e)
			return e.node == "work" and e.attempt == 1 and e.check == "judge"
		end)

		report(
			final ~= nil
				and final.checkpoint.status == "finished"
				and logOk
				and startEvent ~= nil
				and startEvent.transcript == "sessions/work-1-1.txt"
				and checksEvent ~= nil
				and iStart ~= nil
				and iEnd ~= nil
				and iChecks ~= nil
				and iFirstCheck ~= nil
				and iStart < iEnd
				and iEnd < iChecks
				and iChecks < iFirstCheck,
			"session.started names the transcript and checks.started sits between session.ended and the first check event",
			`{logDetail}; transcript={tostring(startEvent and startEvent.transcript)}; order={tostring(iStart)}<{tostring(iEnd)}<{tostring(iChecks)}<{tostring(iFirstCheck)}`
		)
		workspace.remove(runtime, runsDir)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  live transcript streaming: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	-- 2. Live streaming while the scripted client waits on a release file.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		local releaseFile = `{f.base}/release.go`
		local launcher: schema.Launcher = {
			id = "live",
			command = { runtime.executable, "run", LIVE_CLIENT, "wait", "{run}", releaseFile },
			spend = false,
			reader = runs.READER,
		}

		local driveDone = false
		local outcome: launch.Outcome? = nil
		local driveErr: string? = nil
		runtime.defer(function()
			outcome, driveErr = launch.drive({
				dir = dir,
				launcher = launcher,
				implementations = impl,
				log = function(_line: string) end,
			})
			driveDone = true
		end)

		local liveTranscriptRel: string? = nil
		local liveContents = ""
		local observedWhileRunning = waitFor(function(): boolean
			local current = events.read(dir)
			local _, sessStart = findKind(current, "session.started", function(e)
				return e.node == "implement" and e.attempt == 1
			end)
			if not sessStart or typeof(sessStart.transcript) ~= "string" then
				return false
			end
			liveTranscriptRel = sessStart.transcript
			local fullPath = `{dir}/{liveTranscriptRel}`
			if not runtime.isFile(fullPath) then
				return false
			end
			local okRead, text = pcall(runtime.readFile, fullPath)
			if not okRead or typeof(text) ~= "string" then
				return false
			end
			if string.find(text, "first live line", 1, true) and string.find(text, "second live line", 1, true) then
				liveContents = text
				return true
			end
			return false
		end, 15)

		local stillRunning = not driveDone
		local midLines = splitLines(liveContents)
		local midHeaderOk, midHeader = pcall(runtime.jsonDecode, midLines[1] or "")
		local midHeaderValid = midHeaderOk
			and typeof(midHeader) == "table"
			and (midHeader :: any).launcher == "live"
			and (midHeader :: any).bare == false
			and typeof((midHeader :: any).program) == "string"
			and typeof((midHeader :: any).args) == "table"
			and typeof((midHeader :: any).workspace) == "string"
		local midBody: { string } = {}
		table.move(midLines, 2, #midLines, 1, midBody)
		local midParsed, midParseErr = parseWithReader(midBody)
		local midHasTwoTexts = false
		if midParsed then
			local texts = {}
			for _, event in midParsed do
				if event.kind == "text" then
					table.insert(texts, (event :: any).text)
				end
			end
			midHasTwoTexts = #texts == 2 and texts[1] == "first live line" and texts[2] == "second live line"
		end

		report(
			observedWhileRunning
				and stillRunning
				and liveTranscriptRel == "sessions/implement-1-1.txt"
				and string.sub(liveContents, -1) == "\n"
				and midHeaderValid
				and #midLines == 4
				and string.find(liveContents, "final line after release", 1, true) == nil
				and midParseErr == nil
				and midHasTwoTexts,
			"while the scripted client waits, session.started names the transcript and disk already holds the header and whole printed lines",
			`running={stillRunning}; rel={tostring(liveTranscriptRel)}; lines={#midLines}; readerErr={tostring(midParseErr)}`
		)

		-- Release the client and wait for the run to complete.
		runtime.writeFile(releaseFile, "go\n")
		local finishedWait = waitFor(function(): boolean
			return driveDone
		end, 15)

		local view = workflow.read(dir)
		local fullPath = `{dir}/sessions/implement-1-1.txt`
		local finalContents = if runtime.isFile(fullPath) then runtime.readFile(fullPath) else ""
		local finalLines = splitLines(finalContents)
		local finalHeader = finalLines[1] or ""
		local finalBody: { string } = {}
		table.move(finalLines, 2, #finalLines, 1, finalBody)
		local expectedFormat = finalHeader .. "\n" .. table.concat(finalBody, "\n") .. "\n"
		local parsedAll, parseAllErr = parseWithReader(finalBody)
		local gotInit, gotDone, textCount = false, false, 0
		for _, event in parsedAll or {} do
			if event.kind == "init" then
				gotInit = true
			elseif event.kind == "text" then
				textCount += 1
			elseif event.kind == "done" and (event :: any).ok == true then
				gotDone = true
			end
		end
		local implVisit = runs.implements(dir)[1]
		local recordedSessions = if implVisit and typeof(implVisit.details) == "table" then ((implVisit.details :: any).sessions or {}) else {}
		local recordedTranscript = if recordedSessions[1] then recordedSessions[1].transcript else nil

		report(
			finishedWait
				and driveErr == nil
				and outcome ~= nil
				and view.checkpoint.status == "finished"
				and #finalLines == 6
				and finalContents == expectedFormat
				and parseAllErr == nil
				and gotInit
				and gotDone
				and textCount == 3
				and recordedTranscript == liveTranscriptRel,
			"once the client finishes, the transcript matches the expected byte-for-byte format and parses cleanly with the reader",
			`status={view.checkpoint.status}; lines={#finalLines}; texts={textCount}; recorded={tostring(recordedTranscript)}`
		)

		local logOk, logEvents, logDetail = checkEvents(dir, eventListSchema, loadedSchemas)
		local iStart, startEvent = findKind(logEvents, "session.started", function(e)
			return e.node == "implement" and e.attempt == 1
		end)
		local iEnd = findKind(logEvents, "session.ended", function(e)
			return e.node == "implement" and e.attempt == 1
		end)
		local iChecks = findKind(logEvents, "checks.started", function(e)
			return e.node == "implement" and e.attempt == 1
		end)
		local iFirstCheck: number? = nil
		for index, event in logEvents do
			if (event.kind == "check.passed" or event.kind == "check.failed") and event.node == "implement" and event.attempt == 1 then
				iFirstCheck = index
				break
			end
		end
		report(
			logOk
				and startEvent ~= nil
				and startEvent.transcript == "sessions/implement-1-1.txt"
				and iStart ~= nil
				and iEnd ~= nil
				and iChecks ~= nil
				and iFirstCheck ~= nil
				and iStart < iEnd
				and iEnd < iChecks
				and iChecks < iFirstCheck,
			"events.jsonl validates against schemas/run-event.json with checks.started between session.ended and the first check event",
			`{logDetail}; order={tostring(iStart)}<{tostring(iEnd)}<{tostring(iChecks)}<{tostring(iFirstCheck)}`
		)
		runs.cleanup(f, dir)
	end

	-- 3. Trap: an existing transcript is refused before any header is written.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 },
			{ "plan" }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		local sessionsDir = `{dir}/sessions`
		workspace.makeDirs(runtime :: any, sessionsDir)
		local plantedPath = `{sessionsDir}/implement-1-1.txt`
		runtime.writeFile(plantedPath, "planted\n")

		local launcher: schema.Launcher = {
			id = "live",
			command = { runtime.executable, "run", LIVE_CLIENT, "silent" },
			spend = false,
		}
		local outcome, err = launch.drive({
			dir = dir,
			launcher = launcher,
			implementations = impl,
			log = function(_line: string) end,
		})
		local afterEvents = events.read(dir)
		local _, sessStart = findKind(afterEvents, "session.started")
		report(
			outcome == nil
				and err ~= nil
				and string.find(err, "already exists", 1, true) ~= nil
				and runtime.readFile(plantedPath) == "planted\n"
				and sessStart == nil,
			"an existing transcript file is refused before writing a header or emitting session.started",
			`err={tostring(err)}; kept={runtime.jsonEncode(runtime.readFile(plantedPath))}`
		)
		runs.cleanup(f, dir)
	end

	-- 4. Zero-line client: transcript ends byte-for-byte identical to header + "\n\n".
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 },
			{ "plan" }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		local launcher: schema.Launcher = {
			id = "silent",
			command = { runtime.executable, "run", LIVE_CLIENT, "silent" },
			spend = false,
		}
		local outcome, err = launch.drive({
			dir = dir,
			launcher = launcher,
			implementations = impl,
			log = function(_line: string) end,
		})
		local path = `{dir}/sessions/implement-1-1.txt`
		local raw = if runtime.isFile(path) then runtime.readFile(path) else ""
		local firstLine = string.match(raw, "^([^\n]*)") or ""
		local okHeader, decodedHeader = pcall(runtime.jsonDecode, firstLine)
		report(
			err == nil
				and outcome ~= nil
				and okHeader
				and typeof(decodedHeader) == "table"
				and (decodedHeader :: any).launcher == "silent"
				and raw == firstLine .. "\n\n",
			"a client that prints no lines produces the exact header followed by two newlines",
			`len={#raw}; tail={runtime.jsonEncode(string.sub(raw, -4))}`
		)
		runs.cleanup(f, dir)
	end

	-- 5. Resuming after a runner crashed mid-session preserves its live transcript
	--    and starts the next session on the following transcript number.
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(
			f,
			{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 60 } } },
			{ usd = 10, visits = 6 },
			{ "plan" }
		)
		local started = shared.start(f, "chained", wfFile, impl)
		local dir = started.dir
		local sessionsDir = `{dir}/sessions`
		workspace.makeDirs(runtime :: any, sessionsDir)
		local firstTranscript = "sessions/implement-1-1.txt"
		local cutShort = '{"args":[],"bare":false,"launcher":"crashed","program":"x","workspace":"/w"}\n{"kind":"text","text":"before crash"}\n'
		runtime.writeFile(`{dir}/{firstTranscript}`, cutShort)
		workflow.launch(dir, { launcher = "crashed", attempt = 1, transcript = firstTranscript })

		local launcher: schema.Launcher = {
			id = "silent",
			command = { runtime.executable, "run", LIVE_CLIENT, "silent" },
			spend = false,
		}
		local code = command.run({ "--resume", dir, "--launcher", "silent" }, f.root, impl, {
			runs = `{f.base}/runs`,
			launcher = function(id: string): (schema.Launcher?, string?, schema.FileOrigin?)
				if id == "silent" then
					return launcher, nil, nil
				end
				return nil, `no launcher {id}`, nil
			end,
		})
		local logOk, logEvents, logDetail = checkEvents(dir, eventListSchema, loadedSchemas)
		local _, interruptedEnd = findKind(logEvents, "session.ended", function(e)
			return e.node == "implement" and e.launcher == "crashed" and e.outcome == "interrupted"
		end)
		local _, secondStart = findKind(logEvents, "session.started", function(e)
			return e.node == "implement" and e.launcher == "silent"
		end)
		report(
			(code == 0 or code == 1)
				and logOk
				and runtime.readFile(`{dir}/{firstTranscript}`) == cutShort
				and runtime.isFile(`{dir}/sessions/implement-1-2.txt`)
				and interruptedEnd ~= nil
				and secondStart ~= nil
				and secondStart.transcript == "sessions/implement-1-2.txt",
			"resuming after a mid-session crash preserves the cut-short transcript and numbers the resumed session next",
			`code={code}; {logDetail}; second={tostring(secondStart and secondStart.transcript)}`
		)
		runs.cleanup(f, dir)
	end
end
