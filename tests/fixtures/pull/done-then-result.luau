--!strict
-- Scripted client for tests/client-accounting.luau: it runs `limen work
-- done` mid-turn, reports its usage as it goes, then keeps generating for
-- `sleep` seconds, as a real turn does, before printing its final `done`
-- event with the session's cost. Speaks harness events directly, read back
-- through tests/fixtures/pull/reader.luau in passthrough mode.
--
--   lune run tests/fixtures/pull/done-then-result.luau <run> <sleep> <cost>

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
	kind = "init",
	init = {
		tools = runtime.jsonArray({}),
		skills = runtime.jsonArray({}),
		commands = runtime.jsonArray({}),
		plugins = runtime.jsonArray({}),
		builtins = runtime.jsonArray({}),
		agents = runtime.jsonArray({}),
		cwd = packet.workspace,
	},
}))

runtime.print(runtime.jsonEncode({ kind = "usage", used = 520, size = 520 }))

local doneDir = `{packet.workspace}/.limen/local/run`
workspace.makeDirs(runtime :: any, doneDir)
runtime.writeFile(`{doneDir}/done.json`, runtime.jsonEncode({ attempt = working.attempt }) .. "\n")

runtime.print(runtime.jsonEncode({ kind = "usage", used = 1080, size = 560 }))

if sleepSeconds > 0 then
	runtime.sleep(sleepSeconds)
end

runtime.print(runtime.jsonEncode({
	kind = "done",
	ok = true,
	output = "All done.",
	cost = cost,
	turns = 2,
}))
runtime.exit(0)
