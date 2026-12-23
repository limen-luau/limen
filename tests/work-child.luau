--!strict
-- `limen work` or `limen run` with the work nodes, against a fixture's root
-- rather than this repository's, in a process of its own: launchers come from
-- the layers of the pack of the run's brief's target, found as limen finds them,
-- and a workflow named by id from the file LIMEN_TEST_WORKFLOW names,
-- else the target's override, else this repository's workflows/.
--
--   lune run tests/work-child.luau <root> <runs> work <limen work arguments>...
--   lune run tests/work-child.luau <root> <runs> run <limen run arguments>...

local brief = require("@brief")
local command = require("@workflow/command")
local lookup = require("@planning/lookup")
local queue = require("@queue")
local runtime = require("@runtime")
local schema = require("@schema")
local work = require("@work")
local workflow = require("@workflow")

local HERE = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local root, runs, verb = runtime.args[1], runtime.args[2], runtime.args[3]
-- The person's layer, found as limen finds it.
schema.person.use(schema.person.locate())
local implementations = workflow.implementations()
work.register(implementations)

local options: command.Options = {
	runs = runs,
	framework = HERE,
	resolve = function(name: string, inputs: { [string]: string }): string?
		return runtime.env("LIMEN_TEST_WORKFLOW") or lookup.override(root, name, inputs) or `{HERE}/workflows/{name}.json`
	end,
	workflowOf = function(file: string): string?
		local parsed = brief.parse(runtime.readFile(file))
		return if parsed then parsed.workflow else nil
	end,
	launcher = function(id: string, inputs: { [string]: any }, pins: { [string]: any }?): (schema.Launcher?, string?, schema.FileOrigin?)
		return lookup.launcher(root, id, inputs, pins)
	end,
	held = queue.held,
}
local args = table.move(runtime.args, 4, #runtime.args, 1, {})
if verb == "work" then
	runtime.exit(command.work(args, root, implementations, options))
end
runtime.exit(command.run(args, root, implementations, options))
