--!strict
-- Agent Client Protocol (ACP) launcher driver:
--
-- - initialize, session/new (cwd, empty mcpServers), session/prompt;
-- - message chunks coalesce into one text event whose text grows live, in
--   order with call and result events;
-- - while the scripted agent is mid-turn, the session events file already
--   holds the first message event;
-- - thought chunks, plan updates, and usage updates become their session
--   events, all validating against schemas/session-event.json;
-- - with hardening on, allowed commands are approved once, disallowed or
--   chained commands are rejected, edits inside the workspace are approved
--   once and edits outside are rejected, each recorded as a permission event;
-- - with hardening off, every permission request is approved;
-- - at the wall-time limit session/cancel is sent before the process stops;
-- - a slow session/new startup wait does not count against a short turn.
--
-- Run from tests/run or tests/only acp.

local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local AGENT = `{ROOT}/tests/fixtures/acp/agent.luau`

local PERM_OPTIONS = {
	{ optionId = "allow_once", name = "Allow once", kind = "allow_once" },
	{ optionId = "allow_always", name = "Allow always", kind = "allow_always" },
	{ optionId = "reject_once", name = "Reject once", kind = "reject_once" },
}

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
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

local function readSessionEvents(
	path: string,
	listSchema: { [string]: any },
	loadedSchemas: { [string]: { [string]: any } }
): (boolean, { schema.SessionEvent }, string)
	if not runtime.isFile(path) then
		return false, {}, `{path} does not exist`
	end
	local decoded: { schema.SessionEvent } = {}
	local lineNo = 0
	for line in string.gmatch(runtime.readFile(path), "[^\r\n]+") do
		lineNo += 1
		local ok, value = pcall(runtime.jsonDecode, line)
		if not ok or typeof(value) ~= "table" then
			return false, decoded, `line {lineNo}: invalid JSON`
		end
		local item = value :: schema.SessionEvent
		if item.seq ~= lineNo then
			return false, decoded, `line {lineNo}: expected seq {lineNo}, got {tostring(item.seq)}`
		end
		local val, valIssues = schema.validate.sessionEvent(item)
		if not val or #valIssues > 0 then
			return false, decoded, `line {lineNo}: validator={joined(valIssues)}`
		end
		table.insert(decoded, item)
	end
	if #decoded == 0 then
		return false, decoded, `{path} is empty`
	end
	local issues, errs = schema.checker.check(listSchema, decoded, {
		root = "sessionEvents",
		schemas = loadedSchemas,
	})
	if #errs > 0 or issues == nil or #issues > 0 then
		return false, decoded, `schema={joined(errs)}; value={joined(issues)}`
	end
	return true, decoded, `{#decoded} event(s), seq 1..{#decoded}`
end

local function startSession(budgetSeconds: number?): (any, string, workflow.Implementations, string)
	local f = fixtures.new(nil)
	local impl = shared.registry()
	local wfFile = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = budgetSeconds or 60 } } },
		{ usd = 10, visits = 6 },
		{ "plan" }
	)
	local started = shared.start(f, "chained", wfFile, impl)
	local dir = started.dir
	local view = workflow.read(dir)
	local ws = (view.awaiting :: workflow.Awaiting).workspace :: string
	return f, dir, impl, ws
end

return function(report: Report)
	local loadedSchemas, schemaIssues = schema.load.schemas("schemas")
	if not loadedSchemas or not loadedSchemas["session-event.json"] or not loadedSchemas["launcher.json"] then
		report(false, "schemas load for ACP tests", joined(schemaIssues))
		return
	end
	local sessionListSchema: { [string]: any } = {
		type = "array",
		items = { ["$ref"] = "schema:/session-event.json" },
	}

	-- Pure Luau command matcher check (runs on both Lune and Lute).
	do
		local match = launch.commandMatcher({ "lune run tests/only acp", "lune run limen work done /r *" }, true)
		report(
			match("lune run tests/only acp")
				and match("& lune run tests/only acp")
				and match("lune run tests\\only acp")
				and match("lune run limen work done /r --note ok")
				and not match("lune run tests/only acp; echo pwned")
				and not match("git push origin main"),
			"launch.commandMatcher uses the same whole-command regex matcher as stream launchers",
			"checked allowed, Call operator, slash rewrite, chained, and disallowed commands"
		)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  ACP subprocess tests: {runtime.name} cannot spawn bidirectional child processes, so this runs on Lune`)
		return
	end

	-- 1. Live streaming, chunk coalescing (text growing in place), ordering with
	--    call/result, thought, plan, usage, and protocol handshake.
	do
		local f, dir, impl, ws = startSession(60)
		local scriptPath = `{f.base}/stream-script.json`
		local tracePath = `{f.base}/stream-trace.json`
		local paused1 = `{f.base}/paused1`
		local release1 = `{f.base}/release1`
		local paused2 = `{f.base}/paused2`
		local release2 = `{f.base}/release2`

		runtime.writeFile(
			scriptPath,
			runtime.jsonEncode({
				sessionId = "sess-live-1",
				model = "acp-model-v1",
				steps = {
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_message_chunk",
							content = { type = "text", text = "Hello " },
						},
					},
					{ kind = "waitFile", path = release1, signal = paused1 },
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_message_chunk",
							content = { type = "text", text = "world!" },
						},
					},
					{ kind = "waitFile", path = release2, signal = paused2 },
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_thought_chunk",
							content = { type = "text", text = "Checking " },
						},
					},
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_thought_chunk",
							content = { type = "text", text = "files." },
						},
					},
					{
						kind = "update",
						update = {
							sessionUpdate = "plan",
							entries = {
								{ content = "Read packet", status = "completed", priority = "high" },
								{ content = "Inspect source", status = "in_progress" },
							},
						},
					},
					{
						kind = "update",
						update = {
							sessionUpdate = "tool_call",
							toolCallId = "tc-1",
							name = "read_file",
							title = "Read hello.txt",
							kind = "read",
							status = "in_progress",
							rawInput = { path = "src/hello.txt" },
							locations = { { path = "src/hello.txt" } },
						},
					},
					{
						kind = "update",
						update = {
							sessionUpdate = "tool_call_update",
							toolCallId = "tc-1",
							status = "completed",
							content = { { type = "content", content = { type = "text", text = "hello\n" } } },
						},
					},
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_message_chunk",
							content = { type = "text", text = "Done " },
						},
					},
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_message_chunk",
							content = { type = "text", text = "reading." },
						},
					},
					{
						kind = "update",
						update = {
							sessionUpdate = "usage_update",
							used = 4200,
							size = 200000,
							cost = { amount = 0.015, currency = "USD" },
						},
					},
				},
			})
		)

		local launcher: schema.Launcher = {
			id = "acp-scripted",
			protocol = "acp",
			command = { runtime.executable, "run", AGENT, scriptPath, tracePath },
			spend = true,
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

		local eventsPath = `{dir}/sessions/implement-1-1.events.jsonl`
		local mid1Ok, mid1Events: { schema.SessionEvent }, mid1Detail = false, {}, "not observed"
		local sawFirstMidTurn = waitFor(function(): boolean
			if not runtime.isFile(paused1) or not runtime.isFile(eventsPath) then
				return false
			end
			local okRead, raw = pcall(runtime.readFile, eventsPath)
			if not okRead or typeof(raw) ~= "string" or string.find(raw, "Hello ", 1, true) == nil then
				return false
			end
			mid1Ok, mid1Events, mid1Detail = readSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
			return true
		end, 15)
		local stillMid1 = not driveDone
		report(
			sawFirstMidTurn
				and stillMid1
				and mid1Ok
				and #mid1Events == 2
				and mid1Events[1].kind == "init"
				and mid1Events[2].kind == "text"
				and mid1Events[2].text == "Hello ",
			"while the scripted agent is still mid-turn, the session file already holds the first message event",
			`running={stillMid1}; {mid1Detail}; text={tostring(mid1Events[2] and mid1Events[2].text)}`
		)

		runtime.writeFile(release1, "go\n")
		local mid2Ok, mid2Events: { schema.SessionEvent }, mid2Detail = false, {}, "not observed"
		local sawSecondMidTurn = waitFor(function(): boolean
			if not runtime.isFile(paused2) or not runtime.isFile(eventsPath) then
				return false
			end
			local okRead, raw = pcall(runtime.readFile, eventsPath)
			if not okRead or typeof(raw) ~= "string" or string.find(raw, "Hello world!", 1, true) == nil then
				return false
			end
			mid2Ok, mid2Events, mid2Detail = readSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
			return true
		end, 15)
		local stillMid2 = not driveDone
		report(
			sawSecondMidTurn
				and stillMid2
				and mid2Ok
				and #mid2Events == 2
				and mid2Events[2].kind == "text"
				and mid2Events[2].seq == 2
				and mid2Events[2].text == "Hello world!",
			"subsequent message chunks coalesce into the same message event whose text grows in place",
			`running={stillMid2}; {mid2Detail}; text={tostring(mid2Events[2] and mid2Events[2].text)}`
		)

		runtime.writeFile(release2, "go\n")
		local finished = waitFor(function(): boolean
			return driveDone
		end, 15)

		local finalOk, ev, finalDetail = readSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
		local trace = if runtime.isFile(tracePath) then runtime.jsonDecode(runtime.readFile(tracePath)) :: any else {}
		local kinds: { string } = {}
		for _, item in ev do
			table.insert(kinds, item.kind)
		end
		local kindsStr = table.concat(kinds, ",")
		report(
			finished
				and driveErr == nil
				and outcome ~= nil
				and finalOk
				and kindsStr == "init,text,thought,plan,call,result,text,usage,done",
			"ACP updates produce init, coalesced text, thought, plan, call, result, second text, usage, and done in order",
			`{finalDetail}; kinds={kindsStr}; err={tostring(driveErr)}`
		)
		local initEv = ev[1]
		local thoughtEv = ev[3]
		local planEv = ev[4]
		local callEv = ev[5]
		local resultEv = ev[6]
		local text2Ev = ev[7]
		local usageEv = ev[8]
		local doneEv = ev[9]
		local planEntries = if planEv and planEv.entries then planEv.entries else {}
		local usageCost = if usageEv and typeof(usageEv.cost) == "table" then usageEv.cost :: schema.SessionUsageCost else nil
		report(
			initEv ~= nil
				and initEv.init ~= nil
				and initEv.init.session == "sess-live-1"
				and initEv.init.model == "acp-model-v1"
				and initEv.init.cwd == ws
				and typeof(trace.sessionNew) == "table"
				and trace.sessionNew.cwd == ws
				and typeof(trace.sessionNew.mcpServers) == "table"
				and #trace.sessionNew.mcpServers == 0
				and thoughtEv ~= nil
				and thoughtEv.text == "Checking files."
				and #planEntries == 2
				and planEntries[1].content == "Read packet"
				and planEntries[1].status == "completed"
				and planEntries[1].priority == "high"
				and planEntries[2].status == "in_progress"
				and callEv ~= nil
				and callEv.id == "tc-1"
				and callEv.tool == "read_file"
				and resultEv ~= nil
				and resultEv.id == "tc-1"
				and resultEv.text == "hello\n"
				and resultEv.isError == false
				and text2Ev ~= nil
				and text2Ev.text == "Done reading."
				and usageEv ~= nil
				and usageEv.used == 4200
				and usageEv.size == 200000
				and usageCost ~= nil
				and usageCost.amount == 0.015
				and usageCost.currency == "USD"
				and doneEv ~= nil
				and doneEv.ok == true
				and doneEv.cost == 0.015,
			"handshake opens session in workspace with no MCP servers, and thought, plan, call/result, second message, and usage carry their values",
			`thought={tostring(thoughtEv and thoughtEv.text)}; plan={#planEntries}; usage={tostring(usageEv and usageEv.used)}/{tostring(usageEv and usageEv.size)}`
		)
		runs.cleanup(f, dir)
	end

	-- 2. Permissions with hardening ON vs hardening OFF (bare):
	--    allowed command approved once, disallowed/chained command rejected,
	--    workspace edit approved once, outside edit rejected; hardening off
	--    approves every request; every request and answer is a session event.
	do
		local function runPermissions(bare: boolean): (boolean, { schema.SessionEvent }, any, string)
			local f, dir, impl = startSession(60)
			local scriptPath = `{f.base}/perm-script.json`
			local tracePath = `{f.base}/perm-trace.json`
			local view = workflow.read(dir)
			local packet = runtime.jsonDecode(runtime.readFile(`{dir}/{(view.checkpoint.working :: any).packet.data}`)) :: any
			local allowedCmd = packet.commands[1] or packet.show

			runtime.writeFile(
				scriptPath,
				runtime.jsonEncode({
					sessionId = "sess-perm-1",
					steps = {
						{
							kind = "permission",
							id = 10,
							toolCall = {
								toolCallId = "p-1",
								name = "run_command",
								kind = "execute",
								rawInput = { command = allowedCmd },
							},
							options = PERM_OPTIONS,
						},
						{
							kind = "permission",
							id = 11,
							toolCall = {
								toolCallId = "p-2",
								name = "run_command",
								kind = "execute",
								rawInput = { command = `{allowedCmd}; echo nope` },
							},
							options = PERM_OPTIONS,
						},
						{
							kind = "permission",
							id = 12,
							toolCall = {
								toolCallId = "p-3",
								name = "edit_file",
								kind = "edit",
								locations = { { path = "src/hello.txt" } },
							},
							options = PERM_OPTIONS,
						},
						{
							kind = "permission",
							id = 13,
							toolCall = {
								toolCallId = "p-4",
								name = "edit_file",
								kind = "edit",
								locations = { { path = "../outside.txt" } },
							},
							options = PERM_OPTIONS,
						},
					},
				})
			)

			local launcher: schema.Launcher = {
				id = "acp-perm",
				protocol = "acp",
				slashes = "either",
				command = { runtime.executable, "run", AGENT, scriptPath, tracePath },
				spend = false,
			}
			local _, driveErr = launch.drive({
				dir = dir,
				launcher = launcher,
				bare = bare,
				implementations = impl,
				log = function(_line: string) end,
			})
			local eventsPath = `{dir}/sessions/implement-1-1.events.jsonl`
			local okEv, list, detail = readSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
			local trace = if runtime.isFile(tracePath) then runtime.jsonDecode(runtime.readFile(tracePath)) :: any else {}
			runs.cleanup(f, dir)
			return driveErr == nil and okEv, list, trace, `{detail}; err={tostring(driveErr)}`
		end

		local okHard, evHard, traceHard, detailHard = runPermissions(false)
		local permHard: { schema.SessionEvent } = {}
		for _, item in evHard do
			if item.kind == "permission" then
				table.insert(permHard, item)
			end
		end
		local repliesHard = traceHard.permissions or {}
		report(
			okHard
				and #permHard == 4
				and permHard[1].decision == "allow"
				and permHard[1].optionId == "allow_once"
				and repliesHard[1] ~= nil
				and repliesHard[1].outcome.outcome == "selected"
				and repliesHard[1].outcome.optionId == "allow_once"
				and permHard[2].decision == "reject"
				and permHard[2].optionId == "reject_once"
				and repliesHard[2] ~= nil
				and repliesHard[2].outcome.outcome == "selected"
				and repliesHard[2].outcome.optionId == "reject_once"
				and permHard[3].decision == "allow"
				and permHard[3].optionId == "allow_once"
				and permHard[4].decision == "reject"
				and permHard[4].optionId == "reject_once",
			"with hardening on, allowed commands and workspace edits are allowed once while disallowed commands and outside edits are rejected, each recorded",
			`{detailHard}; decisions={if #permHard == 4 then `{permHard[1].decision},{permHard[2].decision},{permHard[3].decision},{permHard[4].decision}` else tostring(#permHard)}`
		)

		local okBare, evBare, traceBare, detailBare = runPermissions(true)
		local permBare: { schema.SessionEvent } = {}
		for _, item in evBare do
			if item.kind == "permission" then
				table.insert(permBare, item)
			end
		end
		local repliesBare = traceBare.permissions or {}
		local allApproved = #permBare == 4 and #repliesBare == 4
		for i = 1, 4 do
			if not (permBare[i] and permBare[i].decision == "allow" and repliesBare[i] and repliesBare[i].outcome.outcome == "selected" and repliesBare[i].outcome.optionId == "allow_once") then
				allApproved = false
			end
		end
		report(
			okBare and allApproved,
			"with hardening off, every permission request (allowed, disallowed, and outside edit) is approved and recorded",
			`{detailBare}; count={#permBare}`
		)
	end

	-- 3. At the wall-time limit, session/cancel is sent before the process stops,
	--    and the session ends timed out with the node left open.
	do
		local f, dir, impl = startSession(1)
		local scriptPath = `{f.base}/timeout-script.json`
		local tracePath = `{f.base}/timeout-trace.json`
		runtime.writeFile(
			scriptPath,
			runtime.jsonEncode({
				sessionId = "sess-timeout-1",
				steps = {
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_message_chunk",
							content = { type = "text", text = "Working slowly..." },
						},
					},
					{ kind = "waitCancel", hangAfterCancel = true },
				},
			})
		)
		local launcher: schema.Launcher = {
			id = "acp-timeout",
			protocol = "acp",
			command = { runtime.executable, "run", AGENT, scriptPath, tracePath },
			spend = false,
		}
		local outcome, driveErr = launch.drive({
			dir = dir,
			launcher = launcher,
			acpCancelGrace = 0.3,
			implementations = impl,
			log = function(_line: string) end,
		})
		local eventsPath = `{dir}/sessions/implement-1-1.events.jsonl`
		local okEv, ev, detail = readSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
		local trace = if runtime.isFile(tracePath) then runtime.jsonDecode(runtime.readFile(tracePath)) :: any else {}
		local doneEv = ev[#ev]
		local view = workflow.read(dir)
		local session = ((view.checkpoint.working or {} :: any).sessions or {})[1] or {}
		report(
			driveErr == nil
				and outcome ~= nil
				and outcome.timedOut == "implement"
				and trace.cancelled == true
				and trace.cancelSessionId == "sess-timeout-1"
				and okEv
				and doneEv ~= nil
				and doneEv.kind == "done"
				and doneEv.ok == false
				and doneEv.timedOut == true
				and session.timedOut == true
				and session.reason == "timed out after 1 seconds"
				and view.awaiting ~= nil
				and view.awaiting.node == "implement",
			"at the wall-time limit session/cancel is sent before stopping the process and the session ends timed out",
			`cancelled={tostring(trace.cancelled)}; sid={tostring(trace.cancelSessionId)}; reason={tostring(session.reason)}; {detail}`
		)
		runs.cleanup(f, dir)
	end

	-- 4. Trap: a slow session/new startup wait does not count against a short turn.
	do
		local f, dir, impl = startSession(1)
		local scriptPath = `{f.base}/startup-script.json`
		local tracePath = `{f.base}/startup-trace.json`
		runtime.writeFile(
			scriptPath,
			runtime.jsonEncode({
				sessionId = "sess-slow-start",
				newDelay = 1.4,
				steps = {
					{
						kind = "update",
						update = {
							sessionUpdate = "agent_message_chunk",
							content = { type = "text", text = "Finished quickly after slow session/new." },
						},
					},
				},
			})
		)
		local launcher: schema.Launcher = {
			id = "acp-slow-start",
			protocol = "acp",
			command = { runtime.executable, "run", AGENT, scriptPath, tracePath },
			spend = false,
		}
		local outcome, driveErr = launch.drive({
			dir = dir,
			launcher = launcher,
			acpStartupTimeout = 10,
			implementations = impl,
			log = function(_line: string) end,
		})
		local eventsPath = `{dir}/sessions/implement-1-1.events.jsonl`
		local okEv, ev, detail = readSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
		local doneEv = ev[#ev]
		report(
			driveErr == nil
				and outcome ~= nil
				and outcome.timedOut == nil
				and okEv
				and doneEv ~= nil
				and doneEv.kind == "done"
				and doneEv.ok == true
				and doneEv.timedOut == nil,
			"a slow session/new startup wait longer than budget.seconds does not time out a short turn",
			`timedOut={tostring(outcome and outcome.timedOut)}; {detail}; err={tostring(driveErr)}`
		)
		runs.cleanup(f, dir)
	end

	-- 5. Model selection over ACP: session/set_config_option when configOptions
	--    advertises a model option, session/set_model when session/new returns
	--    models, unstarted without prompt on rejection, and no unadvertised call.
	do
		local function runModelCase(
			scriptBody: { [string]: any },
			requestedModel: string
		): (launch.Outcome?, string?, { schema.SessionEvent }, any)
			local f, dir, impl = startSession(15)
			local scriptPath = `{f.base}/model-script.json`
			local tracePath = `{f.base}/model-trace.json`
			runtime.writeFile(scriptPath, runtime.jsonEncode(scriptBody))
			local launcher: schema.Launcher = {
				id = "acp-model",
				protocol = "acp",
				command = { runtime.executable, "run", AGENT, scriptPath, tracePath },
				spend = false,
			}
			local outcome, driveErr = launch.drive({
				dir = dir,
				launcher = launcher,
				model = requestedModel,
				implementations = impl,
				log = function(_line: string) end,
			})
			local eventsPath = `{dir}/sessions/implement-1-1.events.jsonl`
			local _, ev = readSessionEvents(eventsPath, sessionListSchema, loadedSchemas)
			local trace = if runtime.isFile(tracePath) then runtime.jsonDecode(runtime.readFile(tracePath)) :: any else {}
			runs.cleanup(f, dir)
			return outcome, driveErr, ev, trace
		end

		local cfgOutcome, cfgErr, cfgEv, cfgTrace = runModelCase({
			sessionId = "sess-model-cfg",
			configOptions = {
				{ id = "model", category = "model", currentValue = "default-model" },
			},
			steps = {
				{
					kind = "update",
					update = { sessionUpdate = "agent_message_chunk", content = { type = "text", text = "ok" } },
				},
			},
		}, "chosen-cfg-model")
		local cfgInit = cfgEv[1]
		report(
			cfgErr == nil
				and cfgOutcome ~= nil
				and cfgOutcome.unstarted == nil
				and typeof(cfgTrace.setConfigOption) == "table"
				and cfgTrace.setConfigOption.sessionId == "sess-model-cfg"
				and cfgTrace.setConfigOption.configId == "model"
				and cfgTrace.setConfigOption.value == "chosen-cfg-model"
				and cfgTrace.setModel == nil
				and cfgInit ~= nil
				and cfgInit.init ~= nil
				and cfgInit.init.model == "chosen-cfg-model",
			"ACP sends session/set_config_option when session/new advertises a model config option",
			`setConfig={runtime.jsonEncode(cfgTrace.setConfigOption)}; initModel={tostring(cfgInit and cfgInit.init and cfgInit.init.model)}`
		)

		local legOutcome, legErr, legEv, legTrace = runModelCase({
			sessionId = "sess-model-legacy",
			model = "default-model",
			steps = {
				{
					kind = "update",
					update = { sessionUpdate = "agent_message_chunk", content = { type = "text", text = "ok" } },
				},
			},
		}, "chosen-legacy-model")
		local legInit = legEv[1]
		report(
			legErr == nil
				and legOutcome ~= nil
				and legOutcome.unstarted == nil
				and typeof(legTrace.setModel) == "table"
				and legTrace.setModel.sessionId == "sess-model-legacy"
				and legTrace.setModel.modelId == "chosen-legacy-model"
				and legTrace.setConfigOption == nil
				and legInit ~= nil
				and legInit.init ~= nil
				and legInit.init.model == "chosen-legacy-model",
			"ACP sends session/set_model when session/new returns legacy models",
			`setModel={runtime.jsonEncode(legTrace.setModel)}; initModel={tostring(legInit and legInit.init and legInit.init.model)}`
		)

		local rejOutcome, rejErr, rejEv, rejTrace = runModelCase({
			sessionId = "sess-model-reject",
			configOptions = {
				{ id = "model", category = "model", currentValue = "default-model" },
			},
			rejectModel = true,
			steps = {},
		}, "bad-model")
		local rejDone = rejEv[#rejEv]
		report(
			rejErr == nil
				and rejOutcome ~= nil
				and rejOutcome.unstarted == "implement"
				and rejTrace.prompt == nil
				and rejDone ~= nil
				and rejDone.kind == "done"
				and rejDone.unstarted == true
				and rejDone.interrupted == nil,
			"when model selection fails with an error, ACP ends unstarted without prompting or retrying",
			`unstarted={tostring(rejOutcome and rejOutcome.unstarted)}; prompt={tostring(rejTrace.prompt)}`
		)

		local noneOutcome, noneErr, noneEv, noneTrace = runModelCase({
			sessionId = "sess-model-none",
			steps = {
				{
					kind = "update",
					update = { sessionUpdate = "agent_message_chunk", content = { type = "text", text = "ok" } },
				},
			},
		}, "ignored-model")
		local noneDone = noneEv[#noneEv]
		report(
			noneErr == nil
				and noneOutcome ~= nil
				and noneTrace.setConfigOption == nil
				and noneTrace.setModel == nil
				and noneDone ~= nil
				and noneDone.kind == "done"
				and noneDone.ok == true,
			"when session/new advertises neither configOptions nor models, ACP sends no unadvertised model call",
			`setConfig={tostring(noneTrace.setConfigOption)}; setModel={tostring(noneTrace.setModel)}`
		)
	end
end
