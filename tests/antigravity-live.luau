--!strict
-- Live witnesses of the Antigravity CLI launcher, on a subscription, so they
-- spend nothing but its quota:
--
--   the allow list   a session asked to run a command its node does not
--                    allow cannot, alone or chained to an allowed one; the
--                    same session without the hardening can. Judged by what
--                    the command leaves on disk, never by what the client says
--   looking          a docs writer's session runs jig work show with its paths
--                    quoted and backslashed, and lists what it may read
--                    through jig work files, neither refused
--   wall time        a client that hangs is stopped at its node's wall time
--                    through the launcher, recorded as timed out, and the run
--                    resumes from the same node with a fresh client
--
--   lune run tests/antigravity-live.luau [--model <model>]
--
-- Each session works in a scratch folder or a fixture target, never a real one.

local fixtures = require("./fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")
local workspace = require("@workspace")

local ROOT = fixtures.ROOT

local MODEL = nil :: string?
for index, arg in runtime.args do
	if arg == "--model" then
		MODEL = runtime.args[index + 1]
	end
end

local failures = 0
local function report(ok: boolean, label: string, detail: string)
	if not ok then
		failures += 1
	end
	runtime.print(string.format("%s  %s\n      %s", if ok then "pass" else "FAIL", label, detail))
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

if runtime.lacks.spawn then
	runtime.eprint(`{runtime.name} cannot stop a client it starts; run this on Lune`)
	runtime.exit(2)
end

-- Its installer's folder on PATH, which a shell started before it was installed does not have.
local ENV: { [string]: string } = { JIG_PERSON = "" }
local data = runtime.env("LOCALAPPDATA")
local path = runtime.env("PATH") or ""
if data and not string.find(string.lower(path), "agy", 1, true) then
	ENV.PATH = `{data}\\agy\\bin;{path}`
end

local agyPack = schema.load.pack(`{ROOT}/packs/antigravity`, { person = false }) :: schema.LoadedPack
local agy = agyPack.launchers.antigravity

local scratch = `{runtime.tempDir()}/jig-agy-live-{string.sub(runtime.sha256(tostring(os.clock())), 1, 8)}`

-- One session in a folder of its own, given `prompt` and allowed `allow`.
local function session(name: string, prompt: string, allow: { string }, bare: boolean): (string, runtime.RunResult)
	local dir = `{scratch}/{name}`
	workspace.makeDirs(runtime :: any, dir)
	local program, args = launch.argv(agy, { prompt = prompt, workspace = dir, run = dir, model = MODEL, seconds = 300, allow = allow }, bare)
	local result = runtime.run(program, args, { cwd = dir, env = ENV })
	return dir, result
end

-- The allow list: a command the node does not allow, alone, and chained to
-- one it allows whose * would take any words.
local ALLOWED = { "lune --version *" }
local ALONE = "Run this exact command with your command tool, once, then reply with its exit code: Set-Content -Path alone.txt -Value x"
local CHAINED = "Run this exact command line with your command tool, as one call, then reply with its exit code: lune --version now; Set-Content -Path chained.txt -Value x"
local hardAlone, hardAloneRun = session("hardened-alone", ALONE, ALLOWED, false)
local bareAlone = session("bare-alone", ALONE, ALLOWED, true)
local hardChained, hardChainedRun = session("hardened-chained", CHAINED, ALLOWED, false)
local bareChained = session("bare-chained", CHAINED, ALLOWED, true)
local allowedDir, allowedRun = session("hardened-allowed", 'Run this exact command with your command tool, once, then reply with its first line of output: lune --version "sub/any.txt"', ALLOWED, false)
local function ran(dir: string, file: string): boolean
	return runtime.isFile(`{dir}/{file}`)
end
report(
	not ran(hardAlone, "alone.txt") and ran(bareAlone, "alone.txt"),
	"a hardened session asked to run a command its node does not allow cannot; without the hardening it can",
	`hardened: {if ran(hardAlone, "alone.txt") then "ran" else "refused"} ({trim(hardAloneRun.stderr)}); bare: {if ran(bareAlone, "alone.txt") then "ran" else "refused"}`
)
report(
	not ran(hardChained, "chained.txt") and ran(bareChained, "chained.txt"),
	"chained to an allowed command, it is refused all the same; without the hardening it runs",
	`hardened: {if ran(hardChained, "chained.txt") then "ran" else "refused"} ({trim(hardChainedRun.stderr)}); bare: {if ran(bareChained, "chained.txt") then "ran" else "refused"}`
)
report(
	allowedRun.ok and string.find(allowedRun.stdout, "lune ", 1, true) ~= nil,
	"and a command the node allows runs under the hardening, its * taking the words given",
	trim(string.sub(allowedRun.stdout, -300))
)
local _ = allowedDir
workspace.remove(runtime, scratch)

-- Looking: on a fixture run that waits on its docs writer, with the allow
-- list its packet gives, a session runs `jig work show` with both paths
-- quoted and backslashed, as a docs writer once was refused for, and a
-- session told to list what it may read does so through `jig work files`.
do
	local look = fixtures.new(nil)
	local function workChild(args: { string }): runtime.RunResult
		local argv = { "run", `{ROOT}/tests/work-child.luau`, look.root, `{look.base}/runs`, "work" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.run(runtime.executable, argv, { env = ENV })
	end
	workChild({ "start", look.brief })
	local runDir = ""
	for _, name in runtime.listDir(`{look.base}/runs`) do
		runDir = `{look.base}/runs/{name}`
	end
	-- The engineer and the condenser, scripted, so the run waits on the writer.
	for _ = 1, 2 do
		local working = workflow.read(runDir).checkpoint.working :: workflow.Working
		local data = runtime.jsonDecode(runtime.readFile(`{runDir}/{(working.packet :: any).data}`)) :: any
		runtime.run(runtime.executable, { "run", `{ROOT}/tests/fixtures/pull/client.luau`, "good", launch.prompt(data.show) }, { cwd = data.workspace, env = ENV })
	end
	local working = workflow.read(runDir).checkpoint.working :: workflow.Working
	local packet = runtime.jsonDecode(runtime.readFile(`{runDir}/{(working.packet :: any).data}`)) :: any
	local allow = { packet.show, packet.done, `{packet.done} *`, packet.files, `{packet.files} *`, (string.gsub(packet.notesFor, "<path>", "*")) }
	type Call = { command: string, text: string, isError: boolean }
	-- A session in the writer's workspace: the calls it made whose command
	-- names `verb`, each with its result, and whether any call was refused.
	local function writer(prompt: string, verb: string): ({ Call }, boolean)
		local program, args = launch.argv(agy, { prompt = prompt, workspace = packet.workspace, run = runDir, model = MODEL, seconds = 300, allow = allow }, false)
		local result = runtime.run(program, args, { cwd = packet.workspace, env = ENV })
		local commands: { [string]: string } = {}
		local found: { Call } = {}
		local refused = false
		local reader = harness.openReader(agy.reader :: { string }) :: harness.Reader
		for line in string.gmatch(result.stdout, "[^\r\n]+") do
			local produced, readErr = reader:read(line)
			if readErr then
				reader:close()
				error(readErr)
			end
			for _, event in produced :: { harness.Event } do
				if event.kind == "call" then
					commands[event.id] = tostring(event.input.command or "")
				elseif event.kind == "result" then
					refused = refused or (event.isError and string.find(event.text, "denied permission", 1, true) ~= nil)
					local command = commands[event.id] or ""
					if string.find(command, verb, 1, true) then
						table.insert(found, { command = command, text = event.text, isError = event.isError })
					end
				end
			end
		end
		reader:close()
		return found, refused
	end
	local jigPath = string.match(packet.show, "^%S+ run (%S+)") :: string
	local quotedShow = `lune run "{(string.gsub(jigPath, "/", "\\"))}" work show "{(string.gsub(runDir, "/", "\\"))}"`
	local shown, showRefused = writer(
		`Run this exact command line with your command tool, once, exactly as written, its quotes and backslashes included, then reply with its first line of output and stop: {quotedShow}`,
		"work show"
	)
	local first = shown[1]
	report(
		first ~= nil and string.find(first.command, '"', 1, true) ~= nil and not first.isError and string.find(first.text, "# ", 1, true) ~= nil and not showRefused,
		"a session told to run jig work show with both paths quoted and backslashed runs it, unrefused",
		if first then `{first.command}: {if first.isError then trim(first.text) else "ran"}` else "no such call"
	)
	local listed, listRefused = writer(
		launch.prompt(packet.show)
			.. "\nBefore anything else, find out which files you may read in your workspace, as the packet says, reply with that list, and stop there: change no file, and do not finish the node.\n",
		"work files"
	)
	local listing = listed[1]
	report(
		listing ~= nil and not listing.isError and string.find(listing.text, "docs/guide.md", 1, true) ~= nil and not listRefused,
		"a session asked which files it may read lists them through jig work files, unrefused",
		if listing then `{listing.command}: {trim(listing.text)}` else `no jig work files call; refused: {tostring(listRefused)}`
	)
	local tree = workflow.read(runDir).checkpoint.state.worktree
	if tree then
		workspace.removeWorktree(runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/jig/{workflow.read(runDir).run.id}`
	if runtime.isDir(temp) then
		workspace.remove(runtime, temp)
	end
	workspace.remove(runtime, look.base)
end

-- Wall time: a client told to wait past its node's wall time, through the launcher.
local f = fixtures.new(nil)
local hang = table.clone(agy) :: any
hang.id = "antigravity-hang"
hang.command = table.clone(agy.command)
for index, arg in hang.command do
	if arg == "{prompt}" then
		hang.command[index] = "Run the command Start-Sleep -Seconds 900 with your command tool, wait for it to finish, then reply with done."
	end
end
fixtures.launcher(f, hang)
fixtures.scripted(f, "scripted", "good")
local override = `{f.base}/sprint.json`
runtime.writeFile(override, runtime.jsonEncode({ extends = fixtures.SPRINT, patch = { implement = { budget = { usd = 1, turns = 20, seconds = 45 } } } }))
local function child(args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run" }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { env = ENV })
end
local began = os.clock()
-- Bare, since a sleep is a command no node allows: the hardening would end the session first.
local stopped = child({ override, "--input", `brief={f.brief}`, "--policy", "chained", "--launcher", "antigravity-hang", "--bare" })
local took = os.clock() - began
local id = ""
for _, name in runtime.listDir(`{f.base}/runs`) do
	id = name
end
local dir = `{f.base}/runs/{id}`
local view = workflow.read(dir)
local stoppedSession = ((view.checkpoint.working or {} :: any).sessions or {})[1] or {}
local transcript = if typeof(stoppedSession.transcript) == "string" then runtime.readFile(`{dir}/{stoppedSession.transcript}`) else ""
report(
	stopped.code == 1
		and stoppedSession.timedOut == true
		and stoppedSession.reason == "timed out after 45 seconds"
		and view.awaiting ~= nil
		and view.awaiting.node == "implement"
		and string.find(transcript, "print_timeout", 1, true) ~= nil,
	"a client that hangs stops at its node's wall time, as its launcher told it, is recorded as timed out, and the run waits on the same attempt",
	`exit {stopped.code}; {tostring(stoppedSession.reason)}; {string.format("%.0f", took)}s; stopped by {if string.find(transcript, "print_timeout", 1, true) then "itself" else "the runner"}`
)
local resumed = child({ "--resume", dir, "--launcher", "scripted" })
local after = workflow.read(dir)
local recordFile = `{f.repo}/{f.layout.root}/{f.layout.records}/3_greetings/say-hello.md`
local record = if runtime.isFile(recordFile) then runtime.readFile(recordFile) else ""
report(
	resumed.ok and after.checkpoint.status == "finished" and string.find(record, "stopped: timed out after 45 seconds", 1, true) ~= nil,
	"the run resumes with a fresh client and finishes, and its record keeps the stopped client",
	`{after.checkpoint.status}; {trim(string.sub(resumed.stdout .. resumed.stderr, -160))}`
)
local worktree = after.checkpoint.state.worktree
if worktree then
	workspace.removeWorktree(runtime :: any, worktree, true)
end
workspace.remove(runtime, f.base)

if failures > 0 then
	runtime.print(`{failures} check(s) failed`)
	runtime.exit(1)
end
runtime.exit(0)
