--!strict
-- The handoff decision-anchor check plug: reads the gate snapshot named by its
-- one argument and resolves every anchor carried by a decision in the handoff
-- against the tracked files in the worktree, failing with both the decision
-- and the anchor whenever one matches nothing.
--
--   lune run plugs/anchors.luau <snapshot.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local notes = require("@notes")
local runtime = require("@runtime")

local function die(message: string): never
	runtime.eprint(message)
	return runtime.exit(2)
end

local function git(dir: string, args: { string }): (string?, string?)
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = runtime.run("git", full)
	if not result.ok then
		return nil, (string.gsub(result.stderr, "%s+$", ""))
	end
	return result.stdout, nil
end

local snapshotPath = runtime.args[1]
if typeof(snapshotPath) ~= "string" or snapshotPath == "" then
	die("usage: lune run plugs/anchors.luau <snapshot.json>")
end
if not runtime.isFile(snapshotPath) then
	die(`snapshot does not exist: {snapshotPath}`)
end

local decodedOk, decoded = pcall(runtime.jsonDecode, runtime.readFile(snapshotPath))
if not decodedOk or typeof(decoded) ~= "table" then
	die(`snapshot is not valid JSON: {snapshotPath}`)
end
local snapshot = decoded :: { [string]: any }
if snapshot.version ~= 1 then
	die(`unsupported snapshot version: {tostring(snapshot.version)}`)
end

local handoffPath = snapshot.handoff
if typeof(handoffPath) ~= "string" or handoffPath == "" then
	runtime.print("no handoff to check: anchors checks the agent that hands one on")
	runtime.exit(1)
end

local worktree = snapshot.worktree
if typeof(worktree) ~= "string" or worktree == "" then
	die("no worktree: a worktree node runs before any gate")
end

if not runtime.isFile(handoffPath) then
	die(`handoff file does not exist: {handoffPath}`)
end
local handoffOk, handoff = pcall(runtime.jsonDecode, runtime.readFile(handoffPath))
if not handoffOk or typeof(handoff) ~= "table" then
	die(`handoff file is not valid JSON: {handoffPath}`)
end

local listed, listErr = git(worktree, { "ls-files", "-z" })
if listed == nil then
	die(`git ls-files failed: {listErr or "unknown error"}`)
end
local files: { string } = {}
for _, path in string.split(listed :: string, "\0") do
	if path ~= "" then
		table.insert(files, path)
	end
end

local rawDecisions = (handoff :: { [string]: any }).decisions
local decisions: { notes.Decision } = if typeof(rawDecisions) == "table" then rawDecisions else {}
local issues, checked, anchored = notes.checkDecisions(decisions, files, function(path: string): string
	return runtime.readFile(`{worktree}/{path}`)
end)

if #issues > 0 then
	runtime.print(`{#issues} decision anchor(s) match nothing: {table.concat(issues, "; ")}`)
	for _, line in issues do
		runtime.print(line)
	end
	runtime.exit(1)
end

if anchored == 0 then
	runtime.print("0 anchored decision(s) in the handoff")
else
	runtime.print(`{checked} decision anchor(s) across {anchored} decision(s), each naming something`)
end
runtime.exit(0)
