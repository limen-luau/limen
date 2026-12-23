--!strict
-- `limen run` (and `limen work`) with the fixture nodes registered and a fixture
-- launcher backed by a fixture reader, in a process of its own, so a test can
-- see a run end its process and a fresh one take it up.
--
--   lune run tests/workflow-child.luau <runs directory> <limen run arguments>...
--   lune run tests/workflow-child.luau <runs directory> work <limen work arguments>...

local command = require("@workflow/command")
local nodes = require("./fixtures/workflows/nodes")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")

local root = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local implementations = workflow.implementations()
nodes.register(implementations)

local FIXTURE_LAUNCHER: schema.Launcher = {
	id = "fixture",
	command = {
		runtime.executable,
		"run",
		`{root}/tests/fixtures/pull/replay.luau`,
		`{root}/tests/fixtures/pull/priced.jsonl`,
		"0",
	},
	spend = false,
	reader = {
		runtime.executable,
		"run",
		`{root}/tests/fixtures/pull/reader.luau`,
		"passthrough",
	},
}

local options: command.Options = {
	runs = runtime.args[1],
	launcher = function(id: string): (schema.Launcher?, string?, schema.FileOrigin?)
		if id == "fixture" then
			return FIXTURE_LAUNCHER, nil, nil
		end
		return nil, `no launcher is called {id}`, nil
	end,
}

if runtime.args[2] == "work" then
	local args = table.move(runtime.args, 3, #runtime.args, 1, {})
	runtime.exit(command.work(args, root, implementations, options))
end
local args = table.move(runtime.args, 2, #runtime.args, 1, {})
runtime.exit(command.run(args, root, implementations, options))
