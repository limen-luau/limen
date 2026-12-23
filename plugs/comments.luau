--!strict
-- The comments check plug: reads the gate snapshot named by its one argument
-- and judges only comment lines added since the base commit. An added comment
-- of any kind fails when it names a milestone, a sprint, a step, an ADR, or a
-- planning-references term from the composed commits policy. Added comment
-- blocks fail when they run longer than the implementation-lines,
-- module-lines, or doc-lines rules of the composed comments policy allow.
--
--   lune run plugs/comments.luau <snapshot.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local runtime = require("@runtime")
local sourceComments = require("@notes/comments")

-- The worktree's own folder, which no check judges.
local OWN = ".limen/"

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
	die("usage: lune run plugs/comments.luau <snapshot.json>")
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

local worktree = snapshot.worktree
if typeof(worktree) ~= "string" or worktree == "" then
	die("no worktree: a worktree node runs before any gate")
end
local base = snapshot.base
if typeof(base) ~= "string" or base == "" then
	die("no base commit in snapshot")
end

local policies: { [string]: any } = if typeof(snapshot.policies) == "table" then snapshot.policies :: any else {}
local vocabulary = sourceComments.vocabulary(policies.commits)
local limits = sourceComments.limits(policies.comments)

-- Every file changed since the base: tracked changes from `git diff -z` and
-- untracked files from the snapshot's `changed` list (from `git status -z`).
local changed: { string } = {}
local untracked: { [string]: boolean } = {}
local seen: { [string]: boolean } = {}

local diffNames, diffErr = git(worktree, { "diff", "--name-only", "-z", base })
if diffNames == nil then
	die(`git diff failed: {diffErr or "unknown error"}`)
end
for _, path in string.split(diffNames :: string, "\0") do
	if path ~= "" and not seen[path] then
		seen[path] = true
		table.insert(changed, path)
	end
end

if typeof(snapshot.changed) == "table" then
	for _, entry in snapshot.changed do
		if typeof(entry) == "table" and typeof(entry.path) == "string" and entry.path ~= "" then
			local path = entry.path :: string
			if entry.code == "??" and not seen[path] then
				seen[path] = true
				untracked[path] = true
				table.insert(changed, path)
			end
		end
	end
end

local found: { string } = {}
local judged = 0
for _, path in changed do
	if string.sub(path, 1, #OWN) ~= OWN and sourceComments.language(path) and runtime.isFile(`{worktree}/{path}`) then
		judged += 1
		local text = runtime.readFile(`{worktree}/{path}`)
		local added: { [number]: boolean }
		if untracked[path] then
			added = {}
			local count = 0
			for _ in string.gmatch(text .. "\n", "([^\n]*)\n") do
				count += 1
				added[count] = true
			end
		else
			local patch, patchErr = git(worktree, { "diff", "-U0", base, "--", path })
			if patch == nil then
				die(`git diff failed for {path}: {patchErr or "unknown error"}`)
			end
			added = sourceComments.added("\n" .. (patch :: string))
		end
		for _, finding in sourceComments.findings(path, text, added, limits, vocabulary) do
			table.insert(found, finding)
		end
	end
end

if #found > 0 then
	runtime.print(`{#found} added comment(s) to change: {found[1]}`)
	for _, finding in found do
		runtime.print(finding)
	end
	runtime.exit(1)
end

local active: { string } = {}
if limits.implementation then
	table.insert(active, `implementation comment blocks stay within {limits.implementation} line(s)`)
end
if limits.module then
	table.insert(active, `module headers stay within {limits.module} line(s)`)
end
if limits.doc then
	local docScope = if limits.docPublic then "doc" else "non-public doc"
	table.insert(active, `{docScope} comment blocks stay within {limits.doc} line(s)`)
end
local limit = if #active == 0 then "the pack sets no limit on comment blocks" else table.concat(active, ", ")
runtime.print(`the comments added in {judged} file(s) name no plan, and {limit}`)
runtime.exit(0)
