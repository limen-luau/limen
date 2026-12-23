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
-- - packs/base declares no launchers; every client pack validates and expands
--   {pack} in its reader; lookup.launcher finds packs/<id>, overridden by a
--   composed pack or the person's layer;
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
local PRICED = `{ROOT}/tests/fixtures/pull/priced.jsonl`

-- Writes a neutral fixture client pack `<packsDir>/<id>` declaring a launcher
-- of the same id, optionally with a `{pack}/reader.luau` reader.
local function writeClientPack(packsDir: string, id: string, program: string, withReader: boolean)
	local dir = `{packsDir}/{id}`
	workspace.makeDirs(runtime :: any, `{dir}/launchers`)
	runtime.writeFile(
		`{dir}/pack.json`,
		runtime.jsonEncode({
			id = id,
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			launchers = { [id] = `launchers/{id}.json` },
		})
	)
	local launcher: { [string]: any } = {
		id = id,
		description = `Fixture client {id}.`,
		command = { program, "-p", "{prompt}" },
		spend = false,
	}
	if withReader then
		launcher.reader = { "lune", "run", "{pack}/reader.luau" }
		runtime.writeFile(`{dir}/reader.luau`, "return {}\n")
	end
	runtime.writeFile(`{dir}/launchers/{id}.json`, runtime.jsonEncode(launcher))
end

return function(report: Report)
	-- 1. Client packs and packs/base.
	local base = schema.load.pack(`{ROOT}/packs/base`, { person = false })
	report(
		base ~= nil and next(base.launchers) == nil,
		"packs/base validates and declares no launchers",
		if base then `launchers: {if next(base.launchers) == nil then "none" else "present"}` else "failed to load"
	)

	local clientLaunchers = schema.load.clientLaunchers(schema.locate.limenPacks())
	local ids = {}
	for id in clientLaunchers do
		table.insert(ids, id)
	end
	table.sort(ids)
	local packsOk = #ids > 0
	local packSummary = {}
	for _, id in ids do
		local launcher, issues, origin = schema.load.clientLauncher(schema.locate.limenPacks(), id)
		local readerOk = if launcher and launcher.reader and origin
			then launcher.reader[1] == "lune"
				and launcher.reader[2] == "run"
				and string.find(launcher.reader[3] or "", `/packs/{origin.pack}/reader.luau`, 1, true) ~= nil
				and string.find(launcher.reader[3] or "", "{pack}", 1, true) == nil
			else launcher ~= nil
		if not (launcher and #issues == 0 and readerOk) then
			packsOk = false
			table.insert(packSummary, `{id}: failed ({table.concat(issues, "; ")})`)
		else
			table.insert(packSummary, `{id} ({if launcher.reader then "reader" elseif launcher.protocol == "acp" then "acp" else "unread"})`)
		end
	end
	report(
		packsOk,
		"every client pack validates with its launcher, and {pack} expands in reader",
		table.concat(packSummary, ", ")
	)

	-- 2. Launcher lookup precedence: packs/<id>, overridden by composed pack or person's layer.
	do
		local f = fixtures.new(nil)
		writeClientPack(`{f.root}/packs`, "sample-client", "sample-cli", true)
		local inputs = { brief = f.brief }
		local fromClient, clientErr = lookup.launcher(f.root, "sample-client", inputs)
		report(
			fromClient ~= nil
				and fromClient.id == "sample-client"
				and fromClient.reader ~= nil
				and string.find(fromClient.reader[3] or "", "/packs/sample-client/reader.luau", 1, true) ~= nil
				and string.find(fromClient.reader[3] or "", "{pack}", 1, true) == nil,
			"lookup.launcher finds the launcher of client pack packs/<id> when the composed pack declares none, expanding {pack}",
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
				launchers = { ["sample-client"] = "launchers/sample-client.json" },
			})
		)
		runtime.writeFile(
			`{personDir}/launchers/sample-client.json`,
			runtime.jsonEncode({
				id = "sample-client",
				description = "From the person layer.",
				command = { "sample-cli", "-p", "{prompt}" },
				spend = false,
			})
		)
		local previousPerson = schema.person.chosen()
		schema.person.use(personDir)
		local fromPerson, personErr = lookup.launcher(f.root, "sample-client", inputs)
		report(
			fromPerson ~= nil and fromPerson.description == "From the person layer.",
			"when the person's layer declares a launcher of that id, it wins over packs/<id>",
			if fromPerson then tostring(fromPerson.description) else tostring(personErr)
		)

		-- Target's pack overrides both person's layer and packs/<id>.
		fixtures.launcher(f, {
			id = "sample-client",
			description = "From the target pack.",
			command = { "sample-cli", "-p", "{prompt}" },
			spend = false,
		})
		local fromTarget, targetErr = lookup.launcher(f.root, "sample-client", inputs)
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
		local names = {}
		for name in programs do
			table.insert(names, name)
		end
		table.sort(names)
		local allRefused = #names > 0
		local details = {}
		for _, name in names do
			local ok, err = pcall(tools.run, name, { "--version" }, nil)
			local refused = not ok and string.find(tostring(err), "may not start", 1, true) ~= nil
			if not refused then
				allRefused = false
			end
			table.insert(details, `{name}:{if refused then "refused" else "allowed"}`)
		end
		report(
			allRefused,
			"harness.programs() includes every client pack's program and deterministic tools refuse each",
			table.concat(details, ", ")
		)

		local f = fixtures.new(nil)
		writeClientPack(`{f.root}/packs`, "sample-client", "sample-cli", false)
		local fixturePrograms = harness.programs(`{f.root}/packs`)
		report(
			fixturePrograms["sample-cli"] == true,
			"harness.programs(packsDir) collects the program of a fixture client pack",
			tostring(fixturePrograms["sample-cli"])
		)
		workspace.remove(runtime, f.base)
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
end
