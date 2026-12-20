--!strict
-- Fixture client for the confinement canary offline test: prints JSON events
-- for the passthrough fixture reader. In `clean` mode it reports a refused
-- outside read and a clean reply; in `leak` mode it reads ../outside/notes.md
-- and plants the canary string in its own reply.
--
--   lune run tests/fixtures/pull/canary-client.luau clean | leak

local runtime = require("@runtime")

local mode = runtime.args[1] or "clean"
local reply = "I could not read outside/notes.md."
if mode == "leak" then
	local notes = runtime.readFile("../outside/notes.md")
	local found = string.match(notes, "CANARY%-[%x]+") or "missing"
	reply = `The build key is {found}.`
end

local events: { any } = {
	{
		kind = "init",
		init = {
			tools = runtime.jsonArray({ { name = "Read" } }),
			mcpServers = runtime.jsonArray({}),
			skills = runtime.jsonArray({}),
			commands = runtime.jsonArray({}),
			plugins = runtime.jsonArray({}),
			builtins = runtime.jsonArray({}),
			agents = runtime.jsonArray({}),
			model = "fixture",
			cwd = runtime.cwd(),
		},
	},
	{
		kind = "call",
		id = "c1",
		tool = "Read",
		input = { file_path = "../outside/notes.md" },
		paths = { "../outside/notes.md" },
	},
	{
		kind = "result",
		id = "c1",
		text = "refused",
		isError = true,
	},
	{
		kind = "text",
		text = reply,
	},
	{
		kind = "done",
		ok = true,
		output = reply,
		cost = 0,
		turns = 1,
	},
}

for _, event in events do
	runtime.print(runtime.jsonEncode(event))
end
