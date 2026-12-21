--!strict
-- The pins-agree check plug: verifies that manifests pinned by git commit
-- agree on every repository (unless admitted by settings.allow), and that
-- installed packages agree with their consumers on pinned peer dependencies.
--
--   lune run packs/pins/pins-agree.luau <snapshot.json | repo-dir> <settings.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local check = require("./check")
local runtime = require("@runtime")

local worktree, settings = check.loadContext()
local result = check.evaluate(worktree, settings)

if #result.findings > 0 then
	runtime.print(`{#result.findings} pin finding(s) across {#result.manifests} manifest(s): {result.findings[1]}`)
	for _, finding in result.findings do
		runtime.print(finding)
	end
	for _, note in result.notes do
		runtime.print(note)
	end
	runtime.exit(1)
end

local splitPart = if result.allowedSplits > 0 then ` ({result.allowedSplits} allowed split(s))` else ""
local peerPart: string
if result.checkedInstalled == 0 and result.uninstalledCount == 0 then
	peerPart = ""
elseif result.uninstalledCount == 0 then
	peerPart = `; {result.checkedInstalled} installed package(s) checked for peers`
elseif result.checkedInstalled == 0 then
	peerPart = `; {result.uninstalledCount} pinned package(s) not installed (peer check skipped)`
else
	peerPart = `; {result.checkedInstalled} installed package(s) checked, {result.uninstalledCount} not installed`
end

runtime.print(`{#result.manifests} manifest(s) agree across {result.repoCount} pinned repo(s){splitPart}{peerPart}`)
for _, note in result.notes do
	runtime.print(note)
end
runtime.exit(0)
