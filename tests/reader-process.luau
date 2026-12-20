--!strict
-- Reader processes, client packs, launcher lookup precedence, and forbidden
-- client programs:
--
-- - a fixture reader answers in lock-step, keeping state across lines,
--   handling empty arrays and multi-event lines, and exiting cleanly on EOF;
-- - a reader that exits early, prints something other than a JSON array
--   (plain text or a JSON object), or never answers fails naming the reader;
-- - through launch.drive, a failing reader fails the session naming the
--   reader, records the failed session, and leaves the node open;
-- - packs/base declares no launchers; the four client packs declare theirs;
--   lookup.launcher finds packs/<id>, overridden by a composed pack or the
--   person's layer;
-- - harness.programs() collects every client pack's program, and deterministic
--   tools refuse each of them.
--
-- Run from tests/run or tests/only reader-process.

local fixtures = require("./fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local lookup = require("@planning/lookup")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local FIXTURE_READER = `{ROOT}/tests/fixtures/pull/reader.luau`
local REPLAY = `{ROOT}/tests/fixtures/pull/replay.luau`
local PRICED = `{ROOT}/tests/fixtures/pull/claude-priced.jsonl`

local function readAll(command: { string }, lines: { string }): ({ harness.Event }?, string?)
	local reader, openErr = harness.openReader(command)
	if not reader then
		return nil, openErr
	end
	local out: { harness.Event } = {}
	for _, line in lines do
		local found, err = reader:read(line)
		if err then
			reader:close()
			return nil, err
		end
		for _, event in found :: { harness.Event } do
			table.insert(out, event)
		end
	end
	reader:close()
	return out, nil
end

return function(report: Report)
	-- 1. Client packs and packs/base.
	local base = schema.load.pack(`{ROOT}/packs/base`, { person = false })
	report(
		base ~= nil and next(base.launchers) == nil,
		"packs/base validates and declares no launchers",
		if base then `launchers: {if next(base.launchers) == nil then "none" else "present"}` else "failed to load"
	)

	local expectedPacks: { { id: string, hasReader: boolean, program: string } } = {
		{ id = "antigravity", hasReader = true, program = "agy" },
		{ id = "claude-code", hasReader = true, program = "claude" },
		{ id = "codex", hasReader = false, program = "codex" },
		{ id = "gemini", hasReader = true, program = "gemini" },
	}
	local packsOk = true
	local packSummary = {}
	for _, spec in expectedPacks do
		local loaded, issues = schema.load.pack(`{ROOT}/packs/{spec.id}`, { person = false })
		local launcher = if loaded then loaded.launchers[spec.id] else nil
		local readerOk = if spec.hasReader
			then launcher ~= nil
				and launcher.reader ~= nil
				and launcher.reader[1] == "lune"
				and launcher.reader[2] == "run"
				and string.find(launcher.reader[3] or "", `/packs/{spec.id}/reader.luau`, 1, true) ~= nil
				and string.find(launcher.reader[3] or "", "{pack}", 1, true) == nil
			else launcher ~= nil and launcher.reader == nil
		if not (loaded and launcher and readerOk) then
			packsOk = false
			table.insert(packSummary, `{spec.id}: failed ({table.concat(issues, "; ")})`)
		else
			table.insert(packSummary, `{spec.id} ({if launcher.reader then "reader" else "unread"})`)
		end
	end
	report(
		packsOk,
		"the four client packs validate, each with its launcher, and {pack} expands in reader",
		table.concat(packSummary, ", ")
	)

	-- 2. Launcher lookup precedence: packs/<id>, overridden by composed pack or person's layer.
	do
		local f = fixtures.new(nil)
		local inputs = { brief = f.brief }
		local fromClient, clientErr = lookup.launcher(f.root, "gemini", inputs)
		report(
			fromClient ~= nil and fromClient.id == "gemini" and fromClient.reader ~= nil,
			"lookup.launcher finds the launcher of client pack packs/<id> when the composed pack declares none",
			if fromClient then fromClient.id else tostring(clientErr)
		)

		-- Person's layer overrides packs/<id>.
		local personDir = `{f.base}/person`
		workspace.makeDirs(runtime :: any, `{personDir}/launchers`)
		runtime.writeFile(
			`{personDir}/pack.json`,
			runtime.jsonEncode({
				id = "person",
				version = "0.1.0",
				extends = runtime.jsonArray({}),
				roles = runtime.jsonArray({}),
				launchers = { gemini = "launchers/gemini.json" },
			})
		)
		runtime.writeFile(
			`{personDir}/launchers/gemini.json`,
			runtime.jsonEncode({
				id = "gemini",
				description = "From the person layer.",
				command = { "gemini", "-p", "{prompt}" },
				spend = false,
			})
		)
		local previousPerson = schema.person.chosen()
		schema.person.use(personDir)
		local fromPerson, personErr = lookup.launcher(f.root, "gemini", inputs)
		report(
			fromPerson ~= nil and fromPerson.description == "From the person layer.",
			"when the person's layer declares a launcher of that id, it wins over packs/<id>",
			if fromPerson then tostring(fromPerson.description) else tostring(personErr)
		)

		-- Target's pack overrides both person's layer and packs/<id>.
		fixtures.launcher(f, {
			id = "gemini",
			description = "From the target pack.",
			command = { "gemini", "-p", "{prompt}" },
			spend = false,
		})
		local fromTarget, targetErr = lookup.launcher(f.root, "gemini", inputs)
		report(
			fromTarget ~= nil and fromTarget.description == "From the target pack.",
			"when a composed pack declares a launcher of that id, it wins over packs/<id> and lower layers",
			if fromTarget then tostring(fromTarget.description) else tostring(targetErr)
		)
		schema.person.use(previousPerson)

		local missing, missingErr = lookup.launcher(f.root, "no-such-client", inputs)
		report(
			missing == nil and string.find(missingErr or "", "no launcher is called no-such-client", 1, true) ~= nil,
			"an unknown launcher id is refused, naming it",
			tostring(missingErr)
		)
		workspace.remove(runtime, f.base)
	end

	-- 3. Forbidden programs come from every client pack's launcher.
	do
		local programs = harness.programs()
		local tools = workflow.tools(function(_line: string) end)
		local allRefused = true
		local details = {}
		for _, spec in expectedPacks do
			local listed = programs[spec.program] == true
			local ok, err = pcall(tools.run, spec.program, { "--version" }, nil)
			local refused = not ok and string.find(tostring(err), "may not start", 1, true) ~= nil
			if not (listed and refused) then
				allRefused = false
			end
			table.insert(details, `{spec.program}:{if listed and refused then "refused" else "allowed"}`)
		end
		report(
			allRefused,
			"harness.programs() includes every client pack's program and deterministic tools refuse each",
			table.concat(details, ", ")
		)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  reader process tests: {runtime.name} cannot run a reader process, so these run on Lune`)
		return
	end

	-- 4. Lock-step fixture reader: state across lines, empty array, multiple events, clean close.
	do
		local reader, openErr = harness.openReader({ runtime.executable, "run", FIXTURE_READER, "lock-step" }, { name = "fixture-lock-step" })
		report(reader ~= nil, "a lock-step fixture reader starts", tostring(openErr or "started"))
		if reader then
			local r1, e1 = reader:read("hello")
			local r2, e2 = reader:read("skip")
			local r3, e3 = reader:read("two")
			local r4, e4 = reader:read("count")
			reader:close()
			report(
				e1 == nil
					and r1 ~= nil
					and #r1 == 1
					and (r1[1] :: any).text == "1:hello"
					and e2 == nil
					and r2 ~= nil
					and #r2 == 0
					and e3 == nil
					and r3 ~= nil
					and #r3 == 2
					and (r3[1] :: any).text == "first"
					and (r3[2] :: any).text == "second"
					and e4 == nil
					and r4 ~= nil
					and #r4 == 1
					and (r4[1] :: any).text == "seen 4",
				"a fixture reader answers line for line in lock-step, handles [], multi-event arrays, and keeps state across lines",
				`line1={tostring(r1 and (r1[1] :: any).text)}, line2=#{if r2 then #r2 else -1}, line3=#{if r3 then #r3 else -1}, line4={tostring(r4 and (r4[1] :: any).text)}`
			)
		end
	end

	-- 5. A reader that exits early.
	do
		local reader = harness.openReader({ runtime.executable, "run", FIXTURE_READER, "exit-early" }, { name = "early-exiter" })
		local r1: { harness.Event }?, e1: string? = nil, "failed to open"
		local r2: { harness.Event }?, e2: string? = nil, "failed to open"
		if reader then
			r1, e1 = reader:read("first")
			r2, e2 = reader:read("second")
			reader:close()
		end
		report(
			e1 == nil
				and r1 ~= nil
				and #r1 == 0
				and r2 == nil
				and e2 ~= nil
				and string.find(e2, "early-exiter", 1, true) ~= nil
				and string.find(e2, "exited", 1, true) ~= nil,
			"a reader that exits early fails naming the reader",
			tostring(e2)
		)
	end

	-- 6. A reader that prints something other than a JSON array (JSON object, and plain text).
	do
		local objReader = harness.openReader({ runtime.executable, "run", FIXTURE_READER, "not-array" }, { name = "object-printer" })
		local objEvents: { harness.Event }?, objErr: string? = nil, "failed to open"
		if objReader then
			objEvents, objErr = objReader:read("line")
			objReader:close()
		end
		local txtReader = harness.openReader({ runtime.executable, "run", FIXTURE_READER, "not-json" }, { name = "text-printer" })
		local txtEvents: { harness.Event }?, txtErr: string? = nil, "failed to open"
		if txtReader then
			txtEvents, txtErr = txtReader:read("line")
			txtReader:close()
		end
		report(
			objEvents == nil
				and objErr ~= nil
				and string.find(objErr, "object-printer", 1, true) ~= nil
				and string.find(objErr, "not a JSON array", 1, true) ~= nil
				and txtEvents == nil
				and txtErr ~= nil
				and string.find(txtErr, "text-printer", 1, true) ~= nil
				and string.find(txtErr, "not a JSON array", 1, true) ~= nil,
			"a reader that prints a JSON object or non-JSON text fails naming the reader",
			`obj: {tostring(objErr)}; text: {tostring(txtErr)}`
		)
	end

	-- 7. A reader that never answers times out within the set time limit.
	do
		local began = os.clock()
		local reader = harness.openReader({ runtime.executable, "run", FIXTURE_READER, "hang" }, { name = "silent-reader", timeout = 0.5 })
		local events: { harness.Event }?, err: string? = nil, "failed to open"
		if reader then
			events, err = reader:read("hello")
			reader:close()
		end
		local elapsed = os.clock() - began
		report(
			events == nil
				and err ~= nil
				and string.find(err, "silent-reader", 1, true) ~= nil
				and string.find(err, "did not answer", 1, true) ~= nil
				and elapsed < 5,
			"a reader that never answers times out and fails naming the reader",
			`{tostring(err)} ({string.format("%.2fs", elapsed)})`
		)
	end

	-- 8. Through launch.drive: a failing reader fails the session naming the reader
	--    and leaves the node open rather than closing it.
	for _, case in
		{
			{ mode = "exit-immediately", expect = "exited", label = "exits early" },
			{ mode = "not-array", expect = "not a JSON array", label = "prints a non-array" },
			{ mode = "hang", expect = "did not answer", label = "never answers" },
		}
	do
		local f = fixtures.new(nil)
		local impl = shared.registry()
		local wfFile = shared.implementOnlyWorkflow(f, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
		local started = shared.start(f, "chained", wfFile, impl)
		local launcher: schema.Launcher = {
			id = `bad-{case.mode}`,
			command = { runtime.executable, "run", REPLAY, PRICED, "0" },
			spend = true,
			reader = { runtime.executable, "run", FIXTURE_READER, case.mode },
		}
		local outcome, failed = launch.drive({
			dir = started.dir,
			launcher = launcher,
			readerTimeout = 0.5,
			implementations = impl,
			log = function(_line: string) end,
		})
		local after = workflow.read(started.dir)
		local working = after.checkpoint.working
		local recorded = if working then working.sessions[1] else nil
		report(
			outcome == nil
				and failed ~= nil
				and string.find(failed, `bad-{case.mode}`, 1, true) ~= nil
				and string.find(failed, case.expect, 1, true) ~= nil
				and after.checkpoint.status == "awaiting"
				and recorded ~= nil
				and recorded.ok == false
				and string.find(recorded.reason or "", `bad-{case.mode}`, 1, true) ~= nil,
			`through launch.drive, a reader that {case.label} fails the session naming the reader and leaves the node open`,
			tostring(failed)
		)
		local tree = after.checkpoint.state.worktree
		if tree then
			pcall(workspace.removeWorktree, runtime :: any, tree, true)
		end
		workspace.remove(runtime, f.base)
	end

	-- 9. Claude Code reader process: init, tool calls with paths and MCP server,
	--    tool result, text, and priced result event.
	do
		local pack = schema.load.pack(`{ROOT}/packs/claude-code`, { person = false })
		local claude = pack and pack.launchers["claude-code"]
		local lines = {
			'{"type":"system","subtype":"init","cwd":"/w","model":"claude-test","tools":["Read","mcp__srv__ping"],"mcp_servers":[{"name":"srv","status":"connected"}],"skills":["s1"],"slash_commands":["/c"],"plugins":[{"name":"p1","source":"user"},{"name":"b1","path":"builtin"}],"agents":["a1"],"memory_paths":["/m"]}',
			'{"type":"assistant","message":{"content":[{"type":"text","text":"Checking."},{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"src/a.luau"}},{"type":"tool_use","id":"t2","name":"Glob","input":{"path":"src","pattern":"**/*.luau"}},{"type":"tool_use","id":"t3","name":"mcp__srv__ping","input":{}}]}}',
			'{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"text":"ok"}],"is_error":false}]}}',
			'{"type":"result","subtype":"success","is_error":false,"num_turns":2,"total_cost_usd":0.125,"result":"All good."}',
		}
		local events: { harness.Event }?, err: string? = nil, "missing claude-code reader"
		if claude and claude.reader then
			events, err = readAll(claude.reader, lines)
		end
		local init: any, done: any = nil, nil
		local calls: { any }, results: { any }, texts: { string } = {}, {}, {}
		for _, event in events or {} do
			if event.kind == "init" then
				init = event.init
			elseif event.kind == "call" then
				table.insert(calls, event)
			elseif event.kind == "result" then
				table.insert(results, event)
			elseif event.kind == "text" then
				table.insert(texts, event.text)
			elseif event.kind == "done" then
				done = event
			end
		end
		report(
			err == nil
				and init ~= nil
				and #init.tools == 2
				and init.tools[2].server == "srv"
				and init.tools[2].name == "ping"
				and init.mcpServers ~= nil
				and #init.mcpServers == 1
				and init.plugins[1] == "user"
				and init.builtins[1] == "b1"
				and #calls == 3
				and calls[1].paths[1] == "src/a.luau"
				and table.concat(calls[2].paths, ",") == "src,**/*.luau"
				and calls[3].server == "srv"
				and #results == 1
				and results[1].text == "ok"
				and texts[1] == "Checking."
				and done ~= nil
				and done.ok
				and done.turns == 2
				and done.cost == 0.125
				and done.output == "All good.",
			"the Claude Code reader process parses init, calls, paths, MCP servers, tool results, text, and spend",
			if err then err else `calls={#calls}, turns={tostring(done and done.turns)}, cost={tostring(done and done.cost)}`
		)
	end
end
