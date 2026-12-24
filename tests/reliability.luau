--!strict
-- Reliability tests for misbehaving clients, stuck runs, allowed outside
-- checker paths, and atomic runs-index updates:
--
-- 1. A session whose agent already ran `limen work done` is judged on what it
--    left and never retried as interrupted, even if the client hangs or exits
--    without reporting a result; a crash before `work done` is still retried.
-- 2. A run waiting on a client can be stopped even when no client is running,
--    its last launcher no longer loads, and its workflow snapshot no longer
--    validates; it records `run.stopped` with a reason and leaves active.json.
-- 3. The paths check allows exact paths named in the node's allowed commands,
--    never sibling files, subdirectories, or parent directories.
-- 4. The runs index is written atomically via temp file and rename, retries
--    transient rename failures, and never leaves the index partial or missing.
--
-- Run from tests/run or tests/only reliability.

local events = require("@workflow/events")
local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local launch = require("@workflow/launch")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local command = require("@workflow/command")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local ACP_AGENT = `{ROOT}/tests/fixtures/acp/agent.luau`

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-reliability-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return (string.gsub(dir, "\\", "/"))
end

local function startsOf(stateFile: string): number
	if not runtime.isFile(stateFile) then
		return 0
	end
	return tonumber((string.gsub(runtime.readFile(stateFile), "%s+", ""))) or 0
end

local function setupRun(budgetSeconds: number?): (fixtures.Fixture, workflow.View, workflow.Implementations)
	local f = fixtures.new(nil)
	local impl = shared.registry()
	local wfFile = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths", "plan" }, budget = { usd = 1, turns = 20, seconds = budgetSeconds or 30 } } },
		{ usd = 10, visits = 6 }
	)
	local started = shared.start(f, "chained", wfFile, impl)
	return f, started, impl
end

local function writeStreamScript(path: string)
	local dir = string.match(path, "^(.*)/[^/]+$") or "."
	runtime.writeFile(
		`{dir}/.luaurc`,
		runtime.jsonEncode({
			aliases = {
				runtime = `{ROOT}/src/runtime`,
			},
		}) .. "\n"
	)
	runtime.writeFile(
		path,
		[[
local runtime = require("@runtime")

local stateFile = runtime.args[1]
local mode = runtime.args[2]
local attempt = tonumber(runtime.args[3]) or 1
local count = 0
if runtime.isFile(stateFile) then
	count = tonumber((string.gsub(runtime.readFile(stateFile), "%s+", ""))) or 0
end
count += 1
runtime.writeFile(stateFile, tostring(count) .. "\n")

local function emit(value: unknown)
	runtime.print(runtime.jsonEncode(value))
end

local function writeWork()
	if not runtime.isDir("src") then
		runtime.makeDir("src")
	end
	runtime.writeFile("src/hello.txt", "hello, world")
	if not runtime.isDir(".limen/local/run") then
		runtime.makeDir(".limen/local/run")
	end
	runtime.writeFile(
		".limen/local/run/commits.json",
		runtime.jsonEncode({
			version = 2,
			commits = { { message = "feat: add hello", files = { "src/hello.txt" } } },
			answers = { { flag = 1, found = "nothing", evidence = "checked docs/" } },
		}) .. "\n"
	)
end

local function writeDone(forAttempt: number, note: string?)
	if not runtime.isDir(".limen/local/run") then
		runtime.makeDir(".limen/local/run")
	end
	runtime.writeFile(".limen/local/run/done.json", runtime.jsonEncode({ attempt = forAttempt, note = note }) .. "\n")
end

emit({ kind = "init", cwd = runtime.cwd() })
if mode == "done-then-hang" then
	writeWork()
	writeDone(attempt, "finished before hang")
	while true do
		runtime.sleep(1)
	end
elseif mode == "done-then-crash" then
	writeWork()
	writeDone(attempt, "finished before crash")
	runtime.exit(1)
elseif mode == "done-then-interrupted" then
	writeWork()
	writeDone(attempt, "finished before interrupt")
	emit({ kind = "done", ok = false, interrupted = true, reason = "connection dropped" })
	runtime.exit(0)
elseif mode == "stale-done-then-crash" then
	writeDone(attempt - 1, "stale")
	runtime.exit(1)
elseif mode == "crash-before-done" then
	if count == 1 then
		runtime.exit(1)
	end
	writeWork()
	writeDone(attempt, "worked on retry")
	emit({ kind = "done", ok = true, output = "ok", turns = 1 })
	runtime.exit(0)
end
]]
	)
end

local function makeStreamLauncher(id: string, scriptPath: string, stateFile: string, mode: string, attempt: number): schema.Launcher
	return {
		id = id,
		command = { runtime.executable, "run", scriptPath, stateFile, mode, tostring(attempt) },
		spend = false,
		reader = runs.READER,
	}
end

local function findActive(index: schema.ActiveRuns?, id: string): schema.ActiveRun?
	if not index then
		return nil
	end
	for _, entry in index.runs do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

local function hasEvent(dir: string, kind: string, reason: string?): boolean
	for _, entry in events.read(dir) do
		if entry.kind == kind and (reason == nil or entry.reason == reason) then
			return true
		end
	end
	return false
end

return function(report: Report)
	-- 3. Paths check: exact paths in allowed commands pass; siblings, children,
	--    and parent directories still fail.
	do
		local base = scratch("paths")
		local work = `{base}/workspace`
		local outside = `{base}/outside`
		workspace.makeDirs(runtime :: any, work)
		workspace.makeDirs(runtime :: any, `{outside}/checker.luau`)
		local checker = `{outside}/checker.luau`
		local other = `{outside}/other.luau`
		local child = `{checker}/nested.luau`
		runtime.writeFile(other, "other\n")
		runtime.writeFile(child, "nested\n")

		local function checkPaths(
			cmd: string,
			sessionCommands: { string }?,
			briefAllow: { string }?
		): workflow.Result
			return gates.paths({
				state = {
					worktree = { dir = work },
					brief = if briefAllow then { allow = briefAllow } else nil,
					sessions = {
						{
							workspace = work,
							commands = sessionCommands,
							events = {
								{ kind = "call", id = "1", tool = "run_command", input = { command = cmd }, paths = {} },
							},
							launcher = "fixture",
							init = {},
						},
					},
				},
				inputs = {},
				run = { id = "paths-rel", root = ROOT, dir = work, pins = {}, workflow = { nodes = {} } },
				node = { id = "paths", kind = "gate" },
				tools = workflow.tools(function() end),
				handoffs = {},
			} :: any)
		end

		local allowedCmd = `lune run {checker}`
		local passFromSession = checkPaths(allowedCmd, { allowedCmd }, nil)
		local passFromBrief = checkPaths(allowedCmd, nil, { allowedCmd })
		local failSibling = checkPaths(`lune run {other}`, { allowedCmd }, { allowedCmd })
		local failChild = checkPaths(`lune run {child}`, { allowedCmd }, { allowedCmd })
		local failParent = checkPaths(`ls {outside}`, { allowedCmd }, { allowedCmd })
		report(
			passFromSession.ok and passFromBrief.ok,
			"the paths check allows exact paths named in allowed commands from session.commands or brief.allow",
			`session={passFromSession.summary}; brief={passFromBrief.summary}`
		)
		report(
			not failSibling.ok and not failChild.ok and not failParent.ok,
			"the paths check still rejects sibling files, child paths, and parent directories beside an allowed outside path",
			`sibling={failSibling.ok}; child={failChild.ok}; parent={failParent.ok}`
		)
		workspace.remove(runtime, base)
	end

	-- 2. Stopping a run waiting on a client: no client running, missing launcher,
	--    and invalid workflow snapshot.
	do
		local base = scratch("stop")
		local runsDir = `{base}/runs`
		local wfFile = `{runsDir}/stop-wf.json`
		workspace.makeDirs(runtime :: any, runsDir)
		runtime.writeFile(
			wfFile,
			runtime.jsonEncode({
				id = "stop-test",
				version = "0.1.0",
				start = "work",
				nodes = {
					{ id = "work", kind = "agent", run = "work" },
				},
			})
		)
		local registry = workflow.implementations()
		workflow.register(registry, "agent", "work", {
			open = function(_ctx: workflow.AgentContext): workflow.Opened
				return { ok = true, packet = { ok = true }, workspace = base }
			end,
			render = function(_packet: { [string]: any }): string
				return "work\n"
			end,
			close = function(_ctx: workflow.AgentContext): workflow.Result
				return { ok = true, summary = "done" }
			end,
		})

		-- 2a. Waiting on a client whose last launcher no longer loads.
		local created = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		workflow.resume({ dir = created.dir, implementations = registry })
		workflow.launch(created.dir, { launcher = "vanished-launcher", attempt = 1 })
		local beforeIdx = events.readIndex(runsDir)
		local code = command.run(
			{ "--resume", created.dir, "--stop", "--note", "client vanished" },
			ROOT,
			registry,
			{
				runs = runsDir,
				launcher = function(_id: string)
					return nil, "launcher vanished", nil
				end,
			}
		)
		local afterView = workflow.read(created.dir)
		local afterIdx = events.readIndex(runsDir)
		report(
			code == 1
				and afterView.checkpoint.status == "stopped"
				and afterView.checkpoint.stopped ~= nil
				and afterView.checkpoint.stopped.reason == "client vanished"
				and not runtime.isFile(`{created.dir}/awaiting.json`)
				and findActive(beforeIdx, created.run.id) ~= nil
				and findActive(afterIdx, created.run.id) == nil
				and hasEvent(created.dir, "run.stopped", "client vanished"),
			"a stuck run waiting on a vanished launcher stops with run.stopped and leaves active.json",
			`code={code}; status={afterView.checkpoint.status}; reason={tostring(afterView.checkpoint.stopped and afterView.checkpoint.stopped.reason)}`
		)

		-- 2b. Workflow snapshot from an older version that no longer validates.
		local legacy = workflow.create({ file = wfFile, root = ROOT, runs = runsDir, inputs = {}, implementations = registry })
		workflow.resume({ dir = legacy.dir, implementations = registry })
		workflow.launch(legacy.dir, { launcher = "old-launcher", attempt = 1 })
		local legacyRun = runtime.jsonDecode(runtime.readFile(`{legacy.dir}/run.json`)) :: any
		legacyRun.workflow.nodes[1].run = "removed-node-impl"
		legacyRun.workflow.finally = "nonexistent-finally"
		runtime.writeFile(`{legacy.dir}/run.json`, runtime.jsonEncode(legacyRun) .. "\n")

		local legacyCode = command.run(
			{ "--resume", legacy.dir, "--stop", "--note", "old snapshot" },
			ROOT,
			registry,
			{
				runs = runsDir,
				launcher = function(_id: string)
					return nil, "old launcher missing", nil
				end,
			}
		)
		local legacyAfter = workflow.read(legacy.dir)
		local legacyIdx = events.readIndex(runsDir)
		report(
			legacyCode == 1
				and legacyAfter.checkpoint.status == "stopped"
				and legacyAfter.checkpoint.stopped ~= nil
				and legacyAfter.checkpoint.stopped.reason == "old snapshot"
				and not runtime.isFile(`{legacy.dir}/awaiting.json`)
				and findActive(legacyIdx, legacy.run.id) == nil
				and hasEvent(legacy.dir, "run.stopped", "old snapshot"),
			"a stuck run whose workflow snapshot no longer validates still stops with run.stopped and leaves active.json",
			`code={legacyCode}; status={legacyAfter.checkpoint.status}; reason={tostring(legacyAfter.checkpoint.stopped and legacyAfter.checkpoint.stopped.reason)}`
		)
		workspace.remove(runtime, base)
	end

	-- 5. Runs index atomicity: transient rename retry and never leaving missing.
	do
		local base = scratch("index")
		local runsDir = `{base}/runs`
		workspace.makeDirs(runtime :: any, runsDir)
		local activePath = `{runsDir}/{events.INDEX}`
		local initial: schema.ActiveRun = {
			id = "run-initial",
			workflow = "sprint",
			node = "implement",
			state = "waiting-for-client",
			seq = 1,
			at = events.timestamp(),
			dir = `{runsDir}/run-initial`,
		}
		local okInitial = events.updateIndex(runsDir, { kind = "upsert", entry = initial }, function() end)

		local realRename = runtime.rename
		local remainingFailures = 2
		local attempts = 0
		local sawMissingDuringFail = false
		local sawBadDuringFail = false
		local rt = runtime :: any
		rt.rename = function(from: string, to: string)
			if string.gsub(to, "\\", "/") == activePath and remainingFailures > 0 then
				attempts += 1
				remainingFailures -= 1
				if not runtime.isFile(activePath) then
					sawMissingDuringFail = true
				else
					local okDec = pcall(runtime.jsonDecode, runtime.readFile(activePath))
					if not okDec then
						sawBadDuringFail = true
					end
				end
				error("sharing violation")
			end
			return realRename(from, to)
		end
		local updated: schema.ActiveRun = {
			id = "run-second",
			workflow = "sprint",
			node = "review",
			state = "awaiting-answer",
			seq = 2,
			at = events.timestamp(),
			dir = `{runsDir}/run-second`,
		}
		local retryOk, retryResult = pcall(events.updateIndex, runsDir, { kind = "upsert", entry = updated }, function() end)
		rt.rename = realRename
		local afterRetry = events.readIndex(runsDir)
		report(
			okInitial
				and retryOk
				and retryResult == true
				and attempts == 2
				and not sawMissingDuringFail
				and not sawBadDuringFail
				and findActive(afterRetry, "run-initial") ~= nil
				and findActive(afterRetry, "run-second") ~= nil,
			"events.updateIndex retries transient rename failures while keeping the previous index whole and present",
			`ok={tostring(retryResult)}; failedAttempts={attempts}; missing={sawMissingDuringFail}; bad={sawBadDuringFail}`
		)

		-- Persistent rename failure leaves previous index intact and cleans up tmp files.
		rt.rename = function(from: string, to: string)
			if string.gsub(to, "\\", "/") == activePath then
				error("locked permanently")
			end
			return realRename(from, to)
		end
		local doomed: schema.ActiveRun = {
			id = "run-doomed",
			workflow = "sprint",
			node = "implement",
			state = "working",
			seq = 3,
			at = events.timestamp(),
			dir = `{runsDir}/run-doomed`,
		}
		local failCallOk, failResult = pcall(events.updateIndex, runsDir, { kind = "upsert", entry = doomed }, function() end)
		rt.rename = realRename
		local afterFail = events.readIndex(runsDir)
		local strayTmp = 0
		for _, name in runtime.listDir(runsDir) do
			if string.sub(name, -4) == ".tmp" then
				strayTmp += 1
			end
		end
		report(
			failCallOk
				and failResult == false
				and findActive(afterFail, "run-initial") ~= nil
				and findActive(afterFail, "run-second") ~= nil
				and findActive(afterFail, "run-doomed") == nil
				and strayTmp == 0,
			"when rename keeps failing, events.updateIndex leaves the existing index intact and removes its temp file",
			`result={tostring(failResult)}; strayTmp={strayTmp}`
		)
		workspace.remove(runtime, base)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  reliability subprocess tests: {runtime.name} cannot spawn bidirectional child processes, so this runs on Lune`)
		return
	end

	-- 1. Done-then-hung / done-then-crash / crash-before-done / stale done.json / ACP done-then-hung.
	do
		-- 1a. Stream client runs work done then hangs -> ended after grace, judged without retry.
		local f, started, impl = setupRun(30)
		local scriptPath = `{f.base}/stream-client.luau`
		local stateFile = `{f.base}/done-hang.count`
		writeStreamScript(scriptPath)
		local began = os.clock()
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = makeStreamLauncher("done-hang", scriptPath, stateFile, "done-then-hang", 1),
			doneGrace = 0.25,
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local elapsed = os.clock() - began
		local view = workflow.read(started.dir)
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		report(
			err == nil
				and outcome ~= nil
				and outcome.interrupted == nil
				and outcome.timedOut == nil
				and view.checkpoint.status == "finished"
				and startsOf(stateFile) == 1
				and record ~= nil
				and record.status == "passed"
				and details.interruptions == nil
				and elapsed < 10,
			"a stream client that runs limen work done and then hangs is stopped after grace and judged without retry",
			`status={view.checkpoint.status}; starts={startsOf(stateFile)}; elapsed={string.format("%.2f", elapsed)}s; err={tostring(err)}`
		)
		runs.cleanup(f, started.dir)
	end

	do
		-- 1b. Stream client runs work done then crashes without done event -> judged without retry.
		local f, started, impl = setupRun(30)
		local scriptPath = `{f.base}/stream-client.luau`
		local stateFile = `{f.base}/done-crash.count`
		writeStreamScript(scriptPath)
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = makeStreamLauncher("done-crash", scriptPath, stateFile, "done-then-crash", 1),
			doneGrace = 0.25,
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		report(
			err == nil
				and outcome ~= nil
				and outcome.interrupted == nil
				and view.checkpoint.status == "finished"
				and startsOf(stateFile) == 1
				and record ~= nil
				and record.status == "passed"
				and details.interruptions == nil,
			"a stream client that runs limen work done and crashes without reporting a result is judged without retry",
			`status={view.checkpoint.status}; starts={startsOf(stateFile)}; err={tostring(err)}`
		)
		runs.cleanup(f, started.dir)
	end

	do
		-- 1c. Stream client runs work done then reports interrupted -> judged without retry.
		local f, started, impl = setupRun(30)
		local scriptPath = `{f.base}/stream-client.luau`
		local stateFile = `{f.base}/done-int.count`
		writeStreamScript(scriptPath)
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = makeStreamLauncher("done-int", scriptPath, stateFile, "done-then-interrupted", 1),
			doneGrace = 0.25,
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		report(
			err == nil
				and outcome ~= nil
				and outcome.interrupted == nil
				and view.checkpoint.status == "finished"
				and startsOf(stateFile) == 1
				and record ~= nil
				and record.status == "passed"
				and details.interruptions == nil,
			"a stream client that runs limen work done and reports interrupted is judged without retry",
			`status={view.checkpoint.status}; starts={startsOf(stateFile)}; err={tostring(err)}`
		)
		runs.cleanup(f, started.dir)
	end

	do
		-- 1d. Trap: crash BEFORE work done is still an interruption and is retried.
		local f, started, impl = setupRun(30)
		local scriptPath = `{f.base}/stream-client.luau`
		local stateFile = `{f.base}/crash-before.count`
		writeStreamScript(scriptPath)
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = makeStreamLauncher("crash-before", scriptPath, stateFile, "crash-before-done", 1),
			doneGrace = 0.25,
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		report(
			err == nil
				and outcome ~= nil
				and view.checkpoint.status == "finished"
				and startsOf(stateFile) == 2
				and record ~= nil
				and record.status == "passed"
				and #(details.interruptions or {}) == 1,
			"a crash before limen work done is still treated as interrupted and retried",
			`status={view.checkpoint.status}; starts={startsOf(stateFile)}; interruptions={#(details.interruptions or {})}`
		)
		runs.cleanup(f, started.dir)
	end

	do
		-- 1e. Trap: a stale done.json from an earlier attempt does not prevent retry.
		local f, started, impl = setupRun(30)
		local scriptPath = `{f.base}/stream-client.luau`
		local stateFile = `{f.base}/stale-done.count`
		writeStreamScript(scriptPath)
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = makeStreamLauncher("stale-done", scriptPath, stateFile, "stale-done-then-crash", 1),
			doneGrace = 0.25,
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local view = workflow.read(started.dir)
		report(
			err == nil
				and outcome ~= nil
				and outcome.interrupted == "implement"
				and startsOf(stateFile) == 3
				and view.checkpoint.status == "awaiting",
			"a stale done.json from an earlier attempt is ignored, so crashes before done are still retried",
			`interrupted={tostring(outcome and outcome.interrupted)}; starts={startsOf(stateFile)}; status={view.checkpoint.status}`
		)
		runs.cleanup(f, started.dir)
	end

	do
		-- 1f. ACP agent writes done.json for attempt 1 and then hangs -> stopped after grace and judged.
		local f, started, impl = setupRun(30)
		local viewBefore = workflow.read(started.dir)
		local ws = (viewBefore.awaiting :: workflow.Awaiting).workspace :: string
		if not runtime.isDir(`{ws}/src`) then
			runtime.makeDir(`{ws}/src`)
		end
		runtime.writeFile(`{ws}/src/hello.txt`, "hello, world")
		workspace.makeDirs(runtime :: any, `{ws}/.limen/local/run`)
		runtime.writeFile(
			`{ws}/.limen/local/run/commits.json`,
			runtime.jsonEncode({
				version = 2,
				commits = { { message = "feat: add hello via acp", files = { "src/hello.txt" } } },
				answers = { { flag = 1, found = "nothing", evidence = "checked docs/" } },
			}) .. "\n"
		)
		local scriptPath = `{f.base}/acp-done-hang.json`
		local tracePath = `{f.base}/acp-done-hang-trace.json`
		runtime.writeFile(
			scriptPath,
			runtime.jsonEncode({
				sessionId = "sess-done-hang",
				steps = {
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_message_chunk",
							content = { type = "text", text = "Work done, hanging now." },
						},
					},
					{ kind = "waitCancel", hangAfterCancel = true },
				},
			})
		)
		local acpLauncher: schema.Launcher = {
			id = "acp-done-hang",
			protocol = "acp",
			command = { runtime.executable, "run", ACP_AGENT, scriptPath, tracePath },
			spend = false,
		}
		-- Write done.json shortly after launch so watchDone detects it mid-turn.
		runtime.after(0.15, function()
			runtime.writeFile(`{ws}/.limen/local/run/done.json`, runtime.jsonEncode({ attempt = 1, note = "acp done" }) .. "\n")
		end)
		local began = os.clock()
		local outcome, err = launch.drive({
			dir = started.dir,
			launcher = acpLauncher,
			doneGrace = 0.25,
			retryWaits = { 0, 0 },
			implementations = impl,
			log = function(_line: string) end,
		})
		local elapsed = os.clock() - began
		local view = workflow.read(started.dir)
		local record = runs.implements(started.dir)[1]
		local details: any = if record then record.details else {}
		report(
			err == nil
				and outcome ~= nil
				and outcome.interrupted == nil
				and outcome.timedOut == nil
				and view.checkpoint.status == "finished"
				and record ~= nil
				and record.status == "passed"
				and details.interruptions == nil
				and elapsed < 10,
			"an ACP client that finishes limen work done and then hangs is stopped after grace and judged without retry",
			`status={view.checkpoint.status}; record={tostring(record and record.status)}; int={tostring(outcome and outcome.interrupted)}; to={tostring(outcome and outcome.timedOut)}; detInt={tostring(details.interruptions)}; elapsed={string.format("%.2f", elapsed)}s; err={tostring(err)}`
		)
		runs.cleanup(f, started.dir)
	end

	-- 5b. Concurrent multi-process active.json hammering never yields partial or missing reads.
	do
		local runsDir = scratch("index-concurrent")
		local childScript = `{ROOT}/tests/run-events-child.luau`
		local activePath = `{runsDir}/{events.INDEX}`
		local procA = runtime.spawn(runtime.executable, { "run", childScript, runsDir, "rel-alpha", "15" })
		local procB = runtime.spawn(runtime.executable, { "run", childScript, runsDir, "rel-beta", "15" })
		procA:closeStdin()
		procB:closeStdin()

		local doneA, doneB = false, false
		local codeA, codeB = -1, -1
		runtime.defer(function()
			while procA:readLine() ~= nil do end
			codeA = procA:wait().code
			doneA = true
		end)
		runtime.defer(function()
			while procB:readLine() ~= nil do end
			codeB = procB:wait().code
			doneB = true
		end)

		local sawFile = false
		local missingAfterSeen = 0
		local badReads = 0
		local goodReads = 0
		local deadline = runtime.now() + 60
		while (not doneA or not doneB) and runtime.now() < deadline do
			if runtime.isFile(activePath) then
				sawFile = true
				local readOk, raw = pcall(runtime.readFile, activePath)
				if readOk and typeof(raw) == "string" and raw ~= "" then
					local decOk, decoded = pcall(runtime.jsonDecode, raw)
					if decOk and typeof(decoded) == "table" and typeof((decoded :: any).runs) == "table" then
						goodReads += 1
					else
						badReads += 1
					end
				end
			elseif sawFile then
				missingAfterSeen += 1
			end
			runtime.sleep(0.005)
		end

		local finalIdx = events.readIndex(runsDir)
		report(
			doneA
				and doneB
				and codeA == 0
				and codeB == 0
				and badReads == 0
				and missingAfterSeen == 0
				and findActive(finalIdx, "rel-alpha") ~= nil
				and findActive(finalIdx, "rel-beta") ~= nil,
			"under concurrent multi-process updates, active.json is never read partially and never goes missing",
			`codes=({codeA},{codeB}); good={goodReads}; bad={badReads}; missing={missingAfterSeen}`
		)
		workspace.remove(runtime, runsDir)
	end
end
