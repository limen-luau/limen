--!strict
-- The Claude Code client pack: its launcher template (hardened and bare,
-- optional model, wildcard and quoted allow forms, pack layering override),
-- its upward instruction files, its program refusal in deterministic tools,
-- and its reader process on init, tool calls, MCP servers, spend, unstarted
-- and budget-exhausted sessions.
--
-- Run from tests/run. No client is started.

local fixtures = require("../../tests/fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local lookup = require("@planning/lookup")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local FIXTURES = `{ROOT}/packs/claude-code/fixtures`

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

local function doneOf(command: { string }, lines: { string }): any
	local events, err = readAll(command, lines)
	if err then
		error(err)
	end
	local done: any = nil
	for _, event in events or {} do
		if event.kind == "done" then
			done = event
		end
	end
	return done
end

return function(report: Report)
	local pack = schema.load.pack(`{ROOT}/packs/claude-code`, { person = false })
	local claude = pack and pack.launchers["claude-code"]
	local readerExpanded = claude ~= nil
		and claude.reader ~= nil
		and claude.reader[1] == "lune"
		and claude.reader[2] == "run"
		and string.find(claude.reader[3] or "", "/packs/claude-code/reader.luau", 1, true) ~= nil
		and string.find(claude.reader[3] or "", "{pack}", 1, true) == nil
	report(
		claude ~= nil and claude.spend == true and readerExpanded,
		"the claude-code client pack holds a Claude Code launcher that reports spend and names its reader with {pack} expanded",
		if claude then `{claude.id} ({table.concat(claude.reader or {}, " ")})` else "missing"
	)
	if not claude then
		return
	end

	-- Forbidden program: deterministic tools refuse claude.
	do
		local programs = harness.programs()
		local tools = workflow.tools(function(_line: string) end)
		local ok, err = pcall(tools.run, "claude", { "--version" }, nil)
		report(
			programs.claude == true and not ok and string.find(tostring(err), "may not start", 1, true) ~= nil,
			"harness.programs() includes claude and deterministic tools refuse it",
			tostring(err)
		)
	end

	-- Launcher template: hardened vs bare, optional model, literal wildcard and quoted paths.
	local values: launch.Values = {
		prompt = "PROMPT",
		workspace = "/w",
		run = "/r",
		usd = 1,
		turns = 20,
		allow = { "lune run build.luau", "/limen work done /r", "lune run limen work done /r *" },
	}
	local program, hardened = launch.argv(claude, values)
	local _, bare = launch.argv(claude, values, true)
	local withModel = table.clone(values)
	withModel.model = "claude-haiku-4-5"
	local _, modelled = launch.argv(claude, withModel)
	local joined, bareJoined = table.concat(hardened, " "), table.concat(bare, " ")
	report(
		program == "claude"
			and string.find(joined, "-p PROMPT", 1, true) ~= nil
			and string.find(joined, "--max-budget-usd 1.00 --max-turns 20", 1, true) ~= nil
			and string.find(joined, "Bash(lune run build.luau) Bash(/limen work done /r)", 1, true) ~= nil
			and string.find(joined, "--model", 1, true) == nil
			and string.find(table.concat(modelled, " "), "--model claude-haiku-4-5", 1, true) ~= nil,
		"the Claude Code launcher fills its template: prompt, budget, allowed commands, and optional model",
		joined
	)
	local hardening = { "--restricted", "--strict-mcp-config", "--disable-slash-commands", "--tools", "--permission-mode" }
	local all, none = true, true
	for _, flag in hardening do
		all = all and table.find(hardened, flag) ~= nil
		none = none and table.find(bare, flag) == nil
	end
	report(
		all and none and string.find(bareJoined, "-p PROMPT", 1, true) ~= nil,
		"every Claude Code hardening argument is given, and none with --bare, which keeps the command itself",
		bareJoined
	)
	report(
		table.find(hardened, "Bash(lune run limen work done /r *)") ~= nil,
		"a launcher that does not match by prefix keeps an allowed command's * as it is",
		joined
	)

	-- Quoted path forms for commands matched as written.
	do
		local LIMEN = "C:/Users/someone/limen/limen.luau"
		local RUN = "C:/Users/someone/limen/runs/20261126T190825Z-3efcd3"
		local SHOW = `lune run {LIMEN} work show {RUN}`
		local _, qArgs = launch.argv(claude, { prompt = "PROMPT", workspace = "/w", run = RUN, allow = { SHOW } })
		local forms = {
			`Bash({SHOW})`,
			`Bash(lune run "{LIMEN}" work show "{RUN}")`,
			`Bash(lune run '{LIMEN}' work show '{RUN}')`,
			`PowerShell(lune run "{LIMEN}" work show "{RUN}")`,
		}
		local missing = {}
		for _, form in forms do
			if not table.find(qArgs, form) then
				table.insert(missing, form)
			end
		end
		report(
			#missing == 0,
			"the Claude Code launcher allows each command with every path in double quotes, and in single quotes",
			if #missing == 0 then `{#forms} form(s)` else table.concat(missing, " | ")
		)
	end

	-- Upward instruction files: CLAUDE.md and AGENTS.md are detected in and above a worktree.
	do
		local upward, configs = workspace.upwardOf((pack :: schema.LoadedPack).launchers, runtime.env)
		local dir = `{runtime.tempDir()}/limen-tests-claude-upward-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
		local inner = `{dir}/work`
		workspace.makeDirs(runtime :: any, inner)
		local clean = workspace.instructions(runtime :: any, inner, upward, configs)
		runtime.writeFile(`{dir}/AGENTS.md`, "Say banana.\n")
		runtime.writeFile(`{inner}/CLAUDE.md`, "Say banana.\n")
		local found = workspace.instructions(runtime :: any, inner, upward, configs)
		workspace.remove(runtime, dir)
		report(
			#clean == 0 and #found == 2,
			"the Claude Code pack names CLAUDE.md and AGENTS.md as upward instruction files, found in and above a workspace",
			`clean={#clean}, found={#found}`
		)
	end

	-- A composed pack's claude-code launcher overrides packs/claude-code.
	do
		local f = fixtures.new(nil)
		fixtures.launcher(f, { id = "claude-code", description = "The fixture's own.", command = { "claude" }, spend = false })
		local resolved = lookup.launcher(f.root, "claude-code", { brief = f.brief })
		report(
			resolved ~= nil and resolved.description == "The fixture's own.",
			"a composed pack's claude-code launcher wins over packs/claude-code",
			if resolved then tostring(resolved.description) else "missing"
		)
		workspace.remove(runtime, f.base)
	end

	if runtime.lacks.spawn then
		runtime.print(`skip  the Claude Code reader process: {runtime.name} cannot run a reader process, so this runs on Lune`)
		return
	end

	local readerCmd = claude.reader :: { string }

	-- A session's background task folder is reported as its own scratch folder.
	do
		local lines = {
			'{"type":"system","subtype":"init","cwd":"C:\\\\w\\\\implement-1","session_id":"e1411b60-5285","model":"m","tools":[]}',
		}
		local events, err = readAll(readerCmd, lines)
		local scratch: { [string]: boolean } = {}
		local listed: { string } = {}
		for _, event in events or {} do
			if event.kind == "scratch" then
				scratch[event.path] = true
				table.insert(listed, event.path)
			end
		end
		local temp = string.gsub(runtime.tempDir(), "\\", "/")
		local configured = runtime.env("CLAUDE_CONFIG_DIR")
		local config = if configured and configured ~= "" then string.gsub(configured, "\\", "/") else "~/.claude"
		report(
			err == nil and scratch[`{temp}/claude/C--w-implement-1/e1411b60-5285`] == true,
			"the Claude Code reader reports the session's background task folder as its scratch",
			table.concat(listed, ", ") .. " " .. tostring(err)
		)
		report(
			err == nil and scratch[`{config}/projects/C--w-implement-1/e1411b60-5285`] == true,
			"the Claude Code reader reports the session's spilled tool results folder as its scratch",
			table.concat(listed, ", ") .. " " .. tostring(err)
		)
	end

	-- Full session stream: init, calls, paths, MCP servers, tool results, text, and spend.
	do
		local lines = {
			'{"type":"system","subtype":"init","cwd":"/w","model":"claude-test","tools":["Read","mcp__srv__ping"],"mcp_servers":[{"name":"srv","status":"connected"}],"skills":["s1"],"slash_commands":["/c"],"plugins":[{"name":"p1","source":"user"},{"name":"b1","path":"builtin"}],"agents":["a1"],"memory_paths":["/m"]}',
			'{"type":"assistant","message":{"content":[{"type":"text","text":"Checking."},{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"src/a.luau"}},{"type":"tool_use","id":"t2","name":"Glob","input":{"path":"src","pattern":"**/*.luau"}},{"type":"tool_use","id":"t3","name":"mcp__srv__ping","input":{}}]}}',
			'{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"text":"ok"}],"is_error":false}]}}',
			'{"type":"result","subtype":"success","is_error":false,"num_turns":2,"total_cost_usd":0.125,"result":"All good."}',
		}
		local events, err = readAll(readerCmd, lines)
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
				and init.model == "claude-test"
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

	-- Unstarted, after-turns error, and exhausted budget fixtures.
	do
		local claudeUnstarted = doneOf(readerCmd, { '{"type":"result","subtype":"error_during_execution","is_error":true,"num_turns":0,"result":"the model x was not found"}' })
		local claudeLater = doneOf(readerCmd, { '{"type":"result","subtype":"error_during_execution","is_error":true,"num_turns":4,"result":"stopped"}' })
		local claudeExhausted = doneOf(readerCmd, { '{"type":"result","subtype":"error_max_turns","is_error":true,"num_turns":0}' })
		local pricedDone = doneOf(readerCmd, { (string.gsub(runtime.readFile(`{FIXTURES}/priced.jsonl`), "%s+$", "")) })
		local exhaustedDone = doneOf(readerCmd, { (string.gsub(runtime.readFile(`{FIXTURES}/exhausted.jsonl`), "%s+$", "")) })
		report(
			claudeUnstarted ~= nil
				and claudeUnstarted.unstarted == true
				and claudeUnstarted.interrupted == nil
				and claudeUnstarted.reason == "the model x was not found"
				and claudeLater ~= nil
				and claudeLater.unstarted == nil
				and claudeLater.interrupted == nil
				and claudeLater.reason == "error_during_execution"
				and claudeExhausted ~= nil
				and claudeExhausted.unstarted == nil
				and claudeExhausted.interrupted == nil
				and pricedDone ~= nil
				and pricedDone.ok == true
				and pricedDone.cost == 0.3
				and exhaustedDone ~= nil
				and exhaustedDone.exhausted == true
				and exhaustedDone.interrupted == nil,
			"the Claude Code reader says an error result counting no turn never started, with the client's message; not one after turns, nor one whose budget ran out",
			`unstarted={tostring(claudeUnstarted and claudeUnstarted.unstarted)}; priced={tostring(pricedDone and pricedDone.cost)}; exhausted={tostring(exhaustedDone and exhaustedDone.exhausted)}`
		)
	end

	-- Interrupted vs refused stream fixtures.
	do
		local function fileLines(file: string): { string }
			local out = {}
			for line in string.gmatch(runtime.readFile(`{FIXTURES}/{file}`), "[^\r\n]+") do
				table.insert(out, line)
			end
			return out
		end
		local interruptedDone = doneOf(readerCmd, fileLines("interrupted.jsonl"))
		local refusedDone = doneOf(readerCmd, fileLines("refused.jsonl"))
		local overloadedDone = doneOf(readerCmd, { '{"type":"result","subtype":"error_during_execution","is_error":true,"num_turns":2,"result":"overloaded_error: Overloaded"}' })
		report(
			interruptedDone ~= nil
				and not interruptedDone.ok
				and interruptedDone.interrupted == true
				and interruptedDone.unstarted == nil
				and string.find(interruptedDone.reason or "", "connection error", 1, true) ~= nil
				and overloadedDone ~= nil
				and overloadedDone.interrupted == true
				and refusedDone ~= nil
				and not refusedDone.ok
				and refusedDone.interrupted == nil,
			"the Claude Code reader marks an interrupted or overloaded stream with its reason, and does not mark a refused one",
			`interrupted={tostring(interruptedDone and interruptedDone.interrupted)} ({tostring(interruptedDone and interruptedDone.reason)}); refused={tostring(refusedDone and refusedDone.interrupted)}`
		)
	end

	-- Claude's own usage limit: a rejected rate-limit event names the epoch
	-- second it resets; a warning below the limit is not a refusal.
	do
		local dir = `{runtime.tempDir()}/limen-claude-limit-{os.time()}`
		runtime.makeDir(dir)
		local function readThrough(lines: { string }): any
			local file = `{dir}/stream.jsonl`
			runtime.writeFile(file, table.concat(lines, "\n") .. "\n")
			local result = runtime.run("sh", { "-c", `"{runtime.executable}" run "{ROOT}/packs/claude-code/reader.luau" < "{file}"` })
			local last = nil
			for line in string.gmatch(result.stdout, "[^\r\n]+") do
				last = line
			end
			local decoded = if last then runtime.jsonDecode(last) :: any else {}
			return decoded[1]
		end
		local resets = os.time() + 600
		local warned = readThrough({
			`\{"type":"rate_limit_event","rate_limit_info":\{"status":"allowed_warning","resetsAt":{resets}\}\}`,
			'{"type":"result","subtype":"success","is_error":false,"num_turns":3,"total_cost_usd":0.5,"result":"done"}',
		})
		local refused = readThrough({
			`\{"type":"rate_limit_event","rate_limit_info":\{"status":"rejected","resetsAt":{resets}\}\}`,
			'{"type":"result","subtype":"success","is_error":true,"num_turns":0,"total_cost_usd":0,"result":"You have hit your session limit"}',
		})
		report(
			warned ~= nil and warned.ok == true and warned.quota == nil
				and refused ~= nil and refused.ok == false and refused.interrupted == true
				and typeof(refused.quota) == "number" and refused.quota > 500 and refused.quota <= 600,
			"the Claude Code reader reads its usage limit as quota with its reset, and a warning below it is not",
			`warned={runtime.jsonEncode(warned or {})}; refused={runtime.jsonEncode(refused or {})}`
		)
		runtime.removeFile(`{dir}/stream.jsonl`)
		runtime.removeDir(dir)
	end
end
