--!strict
-- Fails when the framework's code or data names a project, language or
-- toolchain more often than its baseline allows, when the baseline allows
-- more than is there, or when it allows more than the baseline on the main
-- branch. See scripts/neutrality.luau for the list and the rules.
--
--   lune run scripts/check-neutrality [root] [--against <ref>] [--prune]
--
-- `root` is the repository, this one by default. `--against` names the ref
-- whose baseline this one may only shrink from, `main` by default; a ref
-- without one is skipped. `--prune` lowers the baseline to what is there.

local neutrality = require("./neutrality")
local runtime = require("@runtime")

local root, against, prune = ".", "main", false
local index = 1
while index <= #runtime.args do
	local arg = runtime.args[index]
	if arg == "--against" then
		against = runtime.args[index + 1]
		index += 2
	elseif arg == "--prune" then
		prune = true
		index += 1
	else
		root = arg
		index += 1
	end
end

local file = `{root}/{neutrality.BASELINE}`
local baseline, problem = neutrality.decode(if runtime.isFile(file) then runtime.readFile(file) else nil)
if not baseline then
	runtime.eprint(`{file}: {problem}`)
	runtime.exit(2)
end
local shown = runtime.run("git", { "-C", root, "show", `{against}:{neutrality.BASELINE}` })
local reference: neutrality.Counts? = nil
if shown.ok then
	reference = neutrality.decode(shown.stdout)
else
	runtime.print(`no baseline on {against} to compare with, so its growth is not checked`)
end

local hits = neutrality.scan(neutrality.files(root))
local counts = neutrality.count(hits)
if prune then
	baseline = neutrality.prune(counts, baseline :: neutrality.Counts)
	runtime.writeFile(file, neutrality.encode(baseline :: neutrality.Counts))
	runtime.print(`pruned {file}`)
end
local problems = neutrality.compare(counts, baseline :: neutrality.Counts, reference)
for _, line in problems do
	runtime.print(line)
end
if #problems > 0 then
	-- Where each name beyond the baseline is.
	for _, hit in hits do
		local allowed = ((baseline :: neutrality.Counts)[hit.path] or {})[hit.name] or 0
		if (counts[hit.path] or {})[hit.name] > allowed then
			runtime.print(`  {hit.path}:{hit.line}: {hit.name}: {string.match(hit.text, "^%s*(.-)%s*$")}`)
		end
	end
	runtime.exit(1)
end
local named = 0
for _, names in baseline :: neutrality.Counts do
	for _ in names do
		named += 1
	end
end
runtime.print(`{#hits} name(s) of a project, language or toolchain, each in the baseline ({named} entries); nothing new`)
runtime.exit(0)
