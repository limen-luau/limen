--!strict
-- The Antigravity CLI launcher and the reader of its reports. The launcher's
-- template is filled with its hardening, an allow list the client matches by
-- prefix, and without it for --bare; the reader turns a stream-json session
-- into the events every harness reports. The streams in tests/fixtures/pull/
-- were printed by Antigravity CLI 1.5.18 on a real machine, with their paths
-- and conversation ids replaced: one session that ran a command, one refused
-- a command its allow list did not hold, and one stopped at its own time
-- limit. A client that stops itself at its limit is then seen recorded as
-- timed out, the run waiting on the same attempt, through a launcher.
--
-- Run from tests/run. No client is started but the fixture's.

local fixtures = require("./fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local PULL = `{ROOT}/tests/fixtures/pull`

local function events(readerCommand: { string }, file: string): { harness.Event }
	local reader, openErr = harness.openReader(readerCommand)
	if not reader then
		error(openErr :: string)
	end
	local found: { harness.Event } = {}
	for line in string.gmatch(runtime.readFile(`{PULL}/{file}`), "[^\r\n]+") do
		local produced, readErr = reader:read(line)
		if readErr then
			reader:close()
			error(readErr)
		end
		for _, event in produced :: { harness.Event } do
			table.insert(found, event)
		end
	end
	reader:close()
	return found
end

local function first(found: { harness.Event }, kind: string): any
	for _, event in found do
		if event.kind == kind then
			return event
		end
	end
	return nil
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

return function(report: Report)
	local agyPack = schema.load.pack(`{ROOT}/packs/antigravity`, { person = false })
	local agy = agyPack and agyPack.launchers.antigravity
	report(
		agy ~= nil and agy.spend == false and agy.reader ~= nil and agy.matches == "regex",
		"the antigravity client pack holds an Antigravity CLI launcher that reports no spend, names its reader, and matches allowed commands by regular expression",
		if agy then agy.id else "missing"
	)
	if not agy then
		return
	end

	-- The template, hardened and bare, with and without a wall time.
	local allowed = { "lune run build.luau", "lune run jig work done /r *", 'lune run jig notes for t.json "*" --checkout c' }
	local values: launch.Values = { prompt = "PROMPT", workspace = "/w", run = "/r", allow = allowed, model = "gemini-4-neon-medium", seconds = 600 }
	local program, hardened = launch.argv(agy, values)
	local _, bare = launch.argv(agy, values, true)
	local untimed = table.clone(values)
	untimed.seconds = nil
	local _, noLimit = launch.argv(agy, untimed)
	local joined = table.concat(hardened, " ")
	local settings = hardened[#hardened]
	local ok, decoded = pcall(runtime.jsonDecode, settings)
	local rules = if ok and typeof(decoded) == "table" then table.concat((decoded :: any).permissions.allow, " | ") else settings
	report(
		program == "agy"
			and string.find(joined, "-p PROMPT --model gemini-4-neon-medium --output-format stream-json --disable-slash-commands --print-timeout 600s --mode accept-edits --settings ", 1, true) == 1
			and string.find(joined, "dangerously", 1, true) == nil
			and string.find(table.concat(noLimit, " "), "print-timeout", 1, true) == nil,
		"its template runs headless in accept-edits mode with stream-json, its own time limit the node's wall time when there is one, and never skips its permissions when hardened",
		joined
	)
	local any = launch.ANYTHING
	report(
		rules
			== "command(regex:^(& )?lune run build\\.luau$)"
				.. ` | command(regex:^(& )?lune run jig work done ("[/\\\\]r"|'[/\\\\]r'|[/\\\\]r) {any}$)`
				.. ` | command(regex:^(& )?lune run jig notes for t\\.json "?{any}"? --checkout c$)`,
		"its hardening allows each allowed command whole, as a PowerShell call too, its text literal, its slashes either way, each path it names bare or in quotes, its other quotes optional, and each * a run that cannot chain another command, inside one settings object",
		rules
	)
	local chaining = 0
	for _, char in { ";", "&", "|", "$", "(", ")", "`", "\\n" } do
		if string.find(any, char, 1, true) then
			chaining += 1
		end
	end
	report(
		string.sub(any, 1, 2) == "[^" and chaining == 8,
		"a * matches no character that ends a command, chains one, or substitutes one into it",
		any
	)
	report(
		table.concat(bare, " ") == "-p PROMPT --model gemini-4-neon-medium --output-format stream-json --disable-slash-commands --print-timeout 600s --dangerously-skip-permissions",
		"without its hardening it skips every permission instead, so a bare client still works unattended",
		table.concat(bare, " ")
	)
	local claudePack = schema.load.pack(`{ROOT}/packs/claude-code`, { person = false }) :: schema.LoadedPack
	local claude = claudePack.launchers["claude-code"]
	local _, claudeArgs = launch.argv(claude, values)
	report(
		table.find(claudeArgs, "Bash(lune run jig work done /r *)") ~= nil,
		"a launcher that does not match by prefix keeps an allowed command's * as it is",
		table.concat(claudeArgs, " ")
	)
	local upward = {}
	for _, entry in agy.upward or {} do
		table.insert(upward, entry.name)
	end
	report(
		table.concat(upward, " ") == "AGENTS.md GEMINI.md .agents .agent" and agy.config == "~/.gemini",
		"what it reads from above its workspace, found by experiment, is named, so a workspace under any of them is refused",
		table.concat(upward, " ")
	)
	local description = agy.description or ""
	report(
		string.find(description, "not what confines it", 1, true) ~= nil and string.find(description, "gates are the boundary", 1, true) ~= nil,
		"its description says skipping permissions is the mechanism and the gates the boundary",
		description
	)

	if runtime.lacks.spawn then
		runtime.print(`skip  the Antigravity reader process and self-timing client: {runtime.name} cannot run a reader or stop a client it starts, so this runs on Lune`)
		return
	end

	-- The reader, run as a process, on what the client printed.
	local readerCmd = agy.reader :: { string }
	local ran = events(readerCmd, "antigravity-stream.jsonl")
	local init = first(ran, "init")
	local call = first(ran, "call")
	local done = first(ran, "done")
	report(
		init ~= nil and #init.init.tools == 60 and init.init.mcpServers == nil and init.init.cwd == "C:\\work\\example",
		"the reader takes the session's tools and directory from its init, and leaves its MCP servers unreported, as the stream does not name them",
		if init then `{#init.init.tools} tools in {init.init.cwd}` else "no init"
	)
	-- Each conversation's own folder is reported once, beside the events.
	local scratches: { string } = {}
	local others = 0
	for _, event in ran do
		if event.kind == "scratch" then
			table.insert(scratches, event.path)
		else
			others += 1
		end
	end
	report(
		call ~= nil and call.tool == "run_command" and call.input.command == "echo hello > out.txt" and others == 6,
		"a tool call is read once, its command line under the name the paths gate reads",
		if call then `{call.tool}: {tostring(call.input.command)}; {others} event(s)` else "no call"
	)
	report(
		#scratches == 1 and string.match(scratches[1], "^~/%.gemini/antigravity%-cli/brain/[%w%-]+$") ~= nil,
		"the reader reports the conversation's own folder once",
		table.concat(scratches, ", ")
	)
	report(
		done ~= nil and done.ok and done.turns == 1 and done.cost == 0 and done.output == "done\n" and done.timedOut == nil,
		"the end is read as a success with the turns the client counted, its response as the output, and no spend",
		if done then `{done.turns} turn(s), {runtime.jsonEncode(done.output)}` else "no end"
	)
	local refused = events(readerCmd, "antigravity-refused.jsonl")
	local refusedEnd = first(refused, "done")
	local failed = nil
	for _, event in refused do
		if event.kind == "result" and event.isError then
			failed = event
		end
	end
	local readCall = first(refused, "call")
	report(
		readCall ~= nil
			and readCall.tool == "read_file"
			and readCall.paths[1] == "C:\\work\\example\\notes\\a.md"
			and failed ~= nil
			and string.find(failed.text, "denied permission", 1, true) ~= nil
			and refusedEnd ~= nil
			and not refusedEnd.ok
			and string.find(refusedEnd.reason or "", "refused a command", 1, true) ~= nil,
		"a session refused a command it was not allowed ends unsuccessful, saying so, though the client calls it a success",
		if refusedEnd then tostring(refusedEnd.reason) else "no end"
	)
	local stopped = first(events(readerCmd, "antigravity-timeout.jsonl"), "done")
	report(
		stopped ~= nil and not stopped.ok and stopped.timedOut == true and string.find(stopped.reason or "", "print timeout", 1, true) ~= nil,
		"a session that stopped at its own time limit is read as timed out",
		if stopped then tostring(stopped.reason) else "no end"
	)

	-- A client that stops itself at the limit its launcher gave it is recorded
	-- as timed out, and the run waits on the same attempt to resume.
	local f = fixtures.new(nil)
	fixtures.launcher(f, {
		id = "self-timing",
		command = { runtime.executable, "run", `{PULL}/replay.luau`, `{PULL}/antigravity-timeout.jsonl`, "3", { "--print-timeout", "{seconds}s" } },
		spend = false,
		reader = readerCmd,
	})
	fixtures.fastScripted(f, "scripted", "good")
	local override = shared.implementOnlyWorkflow(
		f,
		{ implement = { retries = 0, checks = { "ownership", "paths" }, budget = { usd = 1, turns = 20, seconds = 4 } } },
		nil,
		{ "plan" }
	)
	local function child(args: { string }): runtime.RunResult
		local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "" } })
	end
	local began = os.clock()
	local first_ = child({ override, "--input", `brief={f.brief}`, "--policy", "chained", "--launcher", "self-timing" })
	local took = os.clock() - began
	local id = ""
	for _, name in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
		id = name
	end
	local dir = `{f.base}/runs/{id}`
	local view = workflow.read(dir)
	local session = ((view.checkpoint.working or {} :: any).sessions or {})[1] or {}
	local transcript = if typeof(session.transcript) == "string" then runtime.readFile(`{dir}/{session.transcript}`) else ""
	local header = runtime.jsonDecode(string.match(transcript, "^[^\n]+") or "{}") :: any
	local args = table.concat(header.args or {}, " ")
	report(
		first_.code == 1
			and session.timedOut == true
			and session.reason == "timed out after 4 seconds"
			and view.awaiting ~= nil
			and view.awaiting.node == "implement"
			and string.find(args, "--print-timeout 4s", 1, true) ~= nil
			and took < 30,
		"a client given the node's wall time that stops itself there is recorded as timed out, before the runner would stop it, and the run waits on the same attempt",
		`exit {first_.code}; {tostring(session.reason)}; given {args}; {string.format("%.1f", took)}s`
	)
	local resumed = child({ "--resume", dir, "--launcher", "scripted" })
	local after = workflow.read(dir)
	local recordFile = `{f.repo}/{f.layout.root}/{f.layout.records}/3_greetings/say-hello.md`
	local record = if runtime.isFile(recordFile) then runtime.readFile(recordFile) else ""
	report(
		resumed.ok
			and after.checkpoint.status == "finished"
			and string.find(record, "| self-timing | not reported | not reported | 1 | stopped: timed out after 4 seconds |", 1, true) ~= nil
			and string.find(record, "- `implement`, attempt 1, 60: ask_custom_permission, ask_permission,", 1, true) ~= nil,
		"the run resumes and finishes, and its record lists the stopped session's tools from its init and says its MCP servers were not reported",
		`{after.checkpoint.status}; {trim(string.sub(resumed.stdout .. resumed.stderr, -200))}`
	)
	workspace.remove(runtime, f.base)
end
