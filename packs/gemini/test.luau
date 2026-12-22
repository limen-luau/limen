--!strict
-- The Gemini CLI client pack: its launcher template (hardened and bare), its
-- upward instruction files, its program refusal in deterministic tools, and
-- its reader process on a stream-json session and unstarted vs after-reply
-- errors.
--
-- Run from tests/run. No client is started.

local harness = require("@harness")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local FIXTURES = `{ROOT}/packs/gemini/fixtures`

local function doneOf(readerCommand: { string }, lines: { string }): any
	local reader, openErr = harness.openReader(readerCommand)
	if not reader then
		error(openErr :: string)
	end
	local done: any = nil
	for _, line in lines do
		local found, readErr = reader:read(line)
		if readErr then
			reader:close()
			error(readErr)
		end
		for _, event in found :: { harness.Event } do
			if event.kind == "done" then
				done = event
			end
		end
	end
	reader:close()
	return done
end

return function(report: Report)
	local pack = schema.load.pack(`{ROOT}/packs/gemini`, { person = false })
	local gemini = pack and pack.launchers.gemini
	local readerExpanded = gemini ~= nil
		and gemini.reader ~= nil
		and gemini.reader[1] == "lune"
		and gemini.reader[2] == "run"
		and string.find(gemini.reader[3] or "", "/packs/gemini/reader.luau", 1, true) ~= nil
		and string.find(gemini.reader[3] or "", "{pack}", 1, true) == nil
	report(
		gemini ~= nil and gemini.spend == false and readerExpanded,
		"the gemini client pack holds a Gemini CLI launcher that reports no spend and names its reader with {pack} expanded",
		if gemini then `{gemini.id} ({table.concat(gemini.reader or {}, " ")})` else "missing"
	)
	if not gemini then
		return
	end

	-- Forbidden program: deterministic tools refuse gemini.
	do
		local programs = harness.programs()
		local tools = workflow.tools(function(_line: string) end)
		local ok, err = pcall(tools.run, "gemini", { "--version" }, nil)
		report(
			programs.gemini == true and not ok and string.find(tostring(err), "may not start", 1, true) ~= nil,
			"harness.programs() includes gemini and deterministic tools refuse it",
			tostring(err)
		)
	end

	local values: launch.Values = { prompt = "PROMPT", workspace = "/w", run = "/r", allow = { "lune run build.luau" }, model = "gemini-2.5-flash" }
	local program, hardened = launch.argv(gemini, values)
	local _, bare = launch.argv(gemini, values, true)
	local joined = table.concat(hardened, " ")
	report(
		program == "gemini"
			and joined == "-p PROMPT -m gemini-2.5-flash --output-format stream-json --approval-mode yolo -e none --allowed-mcp-server-names no-server-is-allowed"
			and table.concat(bare, " ") == "-p PROMPT -m gemini-2.5-flash --output-format stream-json --approval-mode yolo",
		"its template runs headless with the model and stream-json, approving every call, and its hardening loads no extension and allows no MCP server",
		joined
	)
	local upward = {}
	for _, entry in gemini.upward or {} do
		table.insert(upward, entry.name)
	end
	report(
		table.concat(upward, " ") == "GEMINI.md AGENTS.md .gemini" and gemini.config == "~/.gemini",
		"what it reads from above its workspace is named, so a workspace under any of them is refused",
		table.concat(upward, " ")
	)
	report(
		string.find(gemini.description or "", "not what confines it", 1, true) ~= nil and string.find(gemini.description or "", "gates are the boundary", 1, true) ~= nil,
		"its description says approval mode yolo is the mechanism and the gates the boundary",
		gemini.description or ""
	)

	if runtime.lacks.spawn then
		runtime.print(`skip  the Gemini reader process: {runtime.name} cannot run a reader process, so this runs on Lune`)
		return
	end

	local readerCmd = gemini.reader :: { string }
	local reader = harness.openReader(readerCmd) :: harness.Reader
	local again = harness.openReader(readerCmd) :: harness.Reader
	local events: { harness.Event } = {}
	for line in string.gmatch(runtime.readFile(`{FIXTURES}/stream.jsonl`), "[^\r\n]+") do
		local produced, readErr = reader:read(line)
		if readErr then
			reader:close()
			again:close()
			error(readErr)
		end
		for _, event in produced :: { harness.Event } do
			table.insert(events, event)
		end
	end
	reader:close()
	local init, done, calls = nil, nil, {}
	for _, event in events do
		if event.kind == "init" then
			init = event.init
		elseif event.kind == "done" then
			done = event
		elseif event.kind == "call" then
			table.insert(calls, `{event.tool}:{table.concat(event.paths, ",")}`)
		end
	end
	report(
		init ~= nil and init.model == "gemini-2.5-flash" and init.mcpServers == nil,
		"the reader takes the session's model from its init, and leaves its MCP servers unreported, as the stream does not name them",
		if init then init.model else "no init"
	)
	report(
		table.concat(calls, " ") == "run_shell_command: read_file:src/hello.txt glob:.,src/**/*.txt",
		"each tool call is read with the paths in its input, a shell command's left for the paths gate to split",
		table.concat(calls, " ")
	)
	local finished = done :: any
	report(
		finished ~= nil and finished.ok and finished.turns == 3 and finished.output == "Done." and finished.cost == 0,
		"the end is read as a success of three turns, each a reply of the model, with its last reply as the output and no spend",
		if finished then `{finished.turns} turns, output {finished.output}` else "no result"
	)
	local fresh, freshErr = again:read('{"type":"init","session_id":"no-model"}')
	local freshDone, freshDoneErr = again:read('{"type":"result","status":"success","stats":{}}')
	again:close()
	report(
		freshErr == nil
			and fresh ~= nil
			and #fresh == 1
			and (fresh[1] :: any).kind == "init"
			and (fresh[1] :: any).init.model == nil
			and freshDoneErr == nil
			and freshDone ~= nil
			and #freshDone == 1
			and (freshDone[1] :: any).turns == 0,
		"each session gets a reader of its own, so turns never carry from one to the next, and init omits model when absent",
		if freshDone then `{#freshDone} event(s)` else tostring(freshErr or freshDoneErr)
	)

	-- Unstarted vs after-reply errors.
	local geminiUnstarted = doneOf(readerCmd, { '{"type":"error","severity":"error","message":"no such model: x"}', '{"type":"result","status":"error"}' })
	local geminiLater = doneOf(readerCmd, {
		'{"type":"message","role":"assistant","content":"Looking."}',
		'{"type":"error","severity":"error","message":"quota"}',
		'{"type":"result","status":"error"}',
	})
	report(
		geminiUnstarted ~= nil
			and geminiUnstarted.unstarted == true
			and geminiUnstarted.interrupted == nil
			and geminiUnstarted.reason == "no such model: x"
			and geminiLater ~= nil
			and geminiLater.unstarted == nil
			and geminiLater.interrupted == nil,
		"the Gemini CLI reader says an error before the model's first reply never started; not one after a reply",
		`{tostring(geminiUnstarted and geminiUnstarted.unstarted)}: {tostring(geminiUnstarted and geminiUnstarted.reason)}; after a reply {tostring(geminiLater and geminiLater.unstarted)}`
	)

	-- Interrupted vs refused stream fixtures.
	local function fileLines(file: string): { string }
		local out = {}
		for line in string.gmatch(runtime.readFile(`{FIXTURES}/{file}`), "[^\r\n]+") do
			table.insert(out, line)
		end
		return out
	end
	local interruptedDone = doneOf(readerCmd, fileLines("interrupted.jsonl"))
	local refusedDone = doneOf(readerCmd, fileLines("refused.jsonl"))
	local unavailableDone = doneOf(readerCmd, {
		'{"type":"message","role":"assistant","content":"Working."}',
		'{"type":"error","severity":"error","message":"503 Service Unavailable"}',
		'{"type":"result","status":"error"}',
	})
	report(
		interruptedDone ~= nil
			and not interruptedDone.ok
			and interruptedDone.interrupted == true
			and interruptedDone.unstarted == nil
			and string.find(interruptedDone.reason or "", "Connection reset", 1, true) ~= nil
			and unavailableDone ~= nil
			and unavailableDone.interrupted == true
			and refusedDone ~= nil
			and not refusedDone.ok
			and refusedDone.interrupted == nil,
		"the Gemini CLI reader marks an interrupted or unavailable stream with its reason, and does not mark a refused one",
		`interrupted={tostring(interruptedDone and interruptedDone.interrupted)} ({tostring(interruptedDone and interruptedDone.reason)}); refused={tostring(refusedDone and refusedDone.interrupted)}`
	)
end
