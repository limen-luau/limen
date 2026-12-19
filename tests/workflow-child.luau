--!strict
-- `jig run` with the fixture nodes registered and the stub harness, in a
-- process of its own, so a test can see a run end its process and a fresh
-- one take it up.
--
--   lune run tests/workflow-child.luau <runs directory> <jig run arguments>...

local command = require("@workflow/command")
local nodes = require("./fixtures/workflows/nodes")
local runtime = require("@runtime")
local workflow = require("@workflow")

local root = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local implementations = workflow.implementations()
nodes.register(implementations)
local args = table.move(runtime.args, 2, #runtime.args, 1, {})
runtime.exit(command.run(args, root, implementations, { runs = runtime.args[1], harness = nodes.STUB }))
