--!strict
-- Scripted Claude-Code-style client for tests/client-accounting.luau: it runs
-- `limen work done` mid-turn, as a tool call, then keeps generating for
-- `sleep` seconds, as a real turn does, before printing its final `result`
-- line with the session's cost.
--
--   lune run tests/fixtures/pull/claude-done-then-result.luau <run> <sleep> <cost>

local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

local dir = runtime.args[1]
local sleepSeconds = tonumber(runtime.args[2]) or 0
local cost = tonumber(runtime.args[3]) or 0.1234

local view = workflow.read(dir)
local working = view.checkpoint.working :: workflow.Working
local packet = runtime.jsonDecode(runtime.readFile(`{dir}/{(working.packet :: any).data}`)) :: any

runtime.print(runtime.jsonEncode({
	type = "system",
	subtype = "init",
	cwd = packet.workspace,
	model = "claude-test",
	tools = runtime.jsonArray({}),
	mcp_servers = runtime.jsonArray({}),
	skills = runtime.jsonArray({}),
	slash_commands = runtime.jsonArray({}),
	plugins = runtime.jsonArray({}),
	agents = runtime.jsonArray({}),
}))

runtime.print(runtime.jsonEncode({
	type = "assistant",
	message = {
		content = {
			{ type = "text", text = "Finishing up." },
			{ type = "tool_use", id = "t1", name = "Bash", input = { command = packet.done } },
		},
		usage = { input_tokens = 500, output_tokens = 20 },
	},
}))

local doneDir = `{packet.workspace}/.limen/local/run`
workspace.makeDirs(runtime :: any, doneDir)
runtime.writeFile(`{doneDir}/done.json`, runtime.jsonEncode({ attempt = working.attempt }) .. "\n")

runtime.print(runtime.jsonEncode({
	type = "user",
	message = { content = { { type = "tool_result", tool_use_id = "t1", content = { { text = "done" } }, is_error = false } } },
}))

runtime.print(runtime.jsonEncode({
	type = "assistant",
	message = {
		content = { { type = "text", text = "All set." } },
		usage = { input_tokens = 520, output_tokens = 40 },
	},
}))

if sleepSeconds > 0 then
	runtime.sleep(sleepSeconds)
end

runtime.print(runtime.jsonEncode({
	type = "result",
	subtype = "success",
	is_error = false,
	num_turns = 2,
	total_cost_usd = cost,
	result = "All done.",
}))
runtime.exit(0)
