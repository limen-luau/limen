--!strict
-- Type-checks every Luau file in the repository with luau-lsp.
--
--   lune run scripts/analyze
--
-- The new type solver is on because Lute's type definitions are written for it:
-- under the old one they report errors of their own. `standard` because no file
-- here runs inside Roblox.

local runtime = require("@runtime")

local result = runtime.run("luau-lsp", {
	"analyze",
	"--platform=standard",
	"--flag:LuauSolverV2=true",
	"jig.luau",
	"plugs",
	"src",
	"scripts",
	"tests",
})
for _, stream in { result.stdout, result.stderr } do
	for line in string.gmatch(stream, "[^\r\n]+") do
		-- luau-lsp logs its configuration loading at INFO and WARN; findings are bare lines.
		if not string.match(line, "^%[") then
			runtime.print(line)
		end
	end
end
if not result.ok then
	runtime.print("luau-lsp analyze reported errors")
	runtime.exit(1)
end
runtime.print("luau-lsp analyze: no errors")
