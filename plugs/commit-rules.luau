--!strict
-- The commit rules check plug: reads the gate snapshot named by its one
-- argument and checks every non-merge commit since the base against the
-- composed commits policy in the snapshot.
--
--   lune run plugs/commit-rules.luau <snapshot.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local commitRules = require("@conventions/commits")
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
	die("usage: lune run plugs/commit-rules.luau <snapshot.json>")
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
local policy = policies.commits
if typeof(policy) ~= "table" then
	die("no commit policy in snapshot")
end
local policyIssues = commitRules.validate(policy :: commitRules.Policy)
if #policyIssues > 0 then
	die(table.concat(policyIssues, "; "))
end

local logOutput, logErr = git(worktree, commitRules.logArgs(`{base}..HEAD`))
if logOutput == nil then
	die(`git log failed: {logErr or "unknown error"}`)
end

local checked, broken = commitRules.log(policy :: commitRules.Policy, logOutput :: string)
local feedback: { string } = {}
for _, commit in broken do
	table.insert(feedback, `{string.sub(commit.sha, 1, 7)} "{commit.subject}": {table.concat(commit.problems, "; ")}`)
end

if #broken > 0 then
	runtime.print(`{#broken} of {checked} commit(s) break the commit policy: {feedback[1]}`)
	for _, line in feedback do
		runtime.print(line)
	end
	runtime.exit(1)
end

local from: { string } = {}
for _, layer in (policy :: commitRules.Policy).layers do
	table.insert(from, layer.pack)
end
runtime.print(`{checked} commit(s), each keeping the commit policy of {table.concat(from, " and ")}`)
runtime.exit(0)
