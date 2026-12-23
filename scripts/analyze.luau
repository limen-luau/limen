--!strict
-- Type-checks every Luau file in the repository with luau-lsp.
--
--   lune run scripts/analyze
--
-- The new type solver is on because Lute's type definitions are written for it:
-- under the old one they report errors of their own. `standard` because no file
-- here runs inside Roblox.

local analyzeFindings = require("./analyze-findings")
local runtime = require("@runtime")

local result = runtime.run("luau-lsp", {
	"analyze",
	"--platform=standard",
	"--flag:LuauSolverV2=true",
	"limen.luau",
	"plugs",
	"src",
	"scripts",
	"tests",
})
local summary = analyzeFindings.collect({ result.stdout, result.stderr }, result.ok)
for _, line in summary.lines do
	runtime.print(line)
end
runtime.print(analyzeFindings.formatSummary(summary))
if not summary.ok then
	runtime.exit(1)
end
