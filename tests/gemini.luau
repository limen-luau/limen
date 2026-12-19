--!strict
-- The Gemini CLI launcher and the reader of its reports. The launcher's
-- template is filled with its hardening, and without it for --bare; the
-- reader turns a stream-json session into the events every harness reports.
-- The stream in tests/fixtures/pull/gemini-stream.jsonl is shaped as Gemini
-- CLI 0.36's headless mode writes each event, from its source.
--
-- Run from tests/run. No client is started.

local harness = require("@harness")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local schema = require("@schema")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

return function(report: Report)
	local base = schema.load.pack(`{ROOT}/packs/base`, { person = false })
	local gemini = base and base.launchers.gemini
	report(gemini ~= nil and gemini.spend == false and gemini.reports == "gemini", "the base pack holds a Gemini CLI launcher that reports no spend and is read as gemini", if gemini then gemini.id else "missing")
	if not gemini then
		return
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

	local read = harness.report("gemini") :: (string) -> { harness.Event }
	local again = harness.report("gemini") :: (string) -> { harness.Event }
	local events: { harness.Event } = {}
	for line in string.gmatch(runtime.readFile(`{ROOT}/tests/fixtures/pull/gemini-stream.jsonl`), "[^\r\n]+") do
		for _, event in read(line) do
			table.insert(events, event)
		end
	end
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
	local fresh = again('{"type":"result","status":"success","stats":{}}')
	report(#fresh == 1 and (fresh[1] :: any).turns == 0, "each session gets a reader of its own, so turns never carry from one to the next", `{#fresh} event(s)`)
end
