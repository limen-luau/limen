--!strict
-- `limen queue` against a fixture's root rather than this repository's, in a
-- process of its own, each run a `limen run` through tests/work-child.luau, so
-- a test can kill the runner and start it again.
--
--   lune run tests/queue-child.luau <root> <runs> <limen queue arguments>...

local brief = require("@brief")
local queue = require("@queue")
local runtime = require("@runtime")

local HERE = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local root, runs = runtime.args[1], runtime.args[2]

runtime.exit(queue.command(table.move(runtime.args, 3, #runtime.args, 1, {}), root, {
	runs = runs,
	child = function(args: { string }): (string, { string })
		local argv = { "run", `{HERE}/tests/work-child.luau`, root, runs, "run" }
		table.move(args, 1, #args, #argv + 1, argv)
		return runtime.executable, argv
	end,
	workflowOf = function(file: string): string?
		local parsed = brief.parse(runtime.readFile(file))
		return if parsed then parsed.workflow else nil
	end,
}))
