--!strict
-- The handoff clearance check plug: reads the gate snapshot named by its one
-- argument and verifies that the handoff carries no forbidden path, no
-- forbidden vocabulary term, and no verbatim run of words copied from
-- anything its sender saw that its receiver may not read.
--
--   lune run plugs/clearance.luau <snapshot.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")
local clearance = require("@scope/clearance")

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

local function asRole(scoped: schema.SnapshotRole, targetId: string): schema.Role
	return {
		id = scoped.id,
		label = scoped.id,
		audience = "",
		owns = { [targetId] = scoped.owns },
		reads = { targets = { [targetId] = scoped.reads.targets }, pack = scoped.reads.pack },
		forbids = { paths = { [targetId] = scoped.forbids.paths }, vocabulary = scoped.forbids.vocabulary },
		exposes = { [targetId] = scoped.exposes },
	}
end

local snapshotPath = runtime.args[1]
if typeof(snapshotPath) ~= "string" or snapshotPath == "" then
	die("usage: lune run plugs/clearance.luau <snapshot.json>")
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
	runtime.print("no handoff to clear: clearance checks the agent that hands one on")
	runtime.exit(1)
end

local receiver = snapshot.receiver
if typeof(receiver) ~= "table" or typeof(receiver.node) ~= "string" or typeof(receiver.role) ~= "table" then
	runtime.print("the handoff's sender hands its value to no node with a role")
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
if not handoffOk then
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

local targetId: string = if typeof(receiver.target) == "string" and receiver.target ~= "" then receiver.target else "target"
local receiverRole = asRole(receiver.role :: schema.SnapshotRole, targetId)
local roles: { schema.Role } = {}
for _, entry in if typeof(receiver.roles) == "table" then receiver.roles else {} do
	table.insert(roles, asRole(entry :: schema.SnapshotRole, targetId))
end

local readable, issues = scope.reads(receiverRole, targetId, files, roles)
if not readable then
	runtime.print(`{receiverRole.id}'s reads in {targetId}: {table.concat(issues, "; ")}`)
	return runtime.exit(1)
end

local reads: { [string]: boolean } = {}
for _, path in readable :: { string } do
	reads[path] = true
end

local seen: clearance.Seen? = nil
if typeof(snapshot.seen) == "table" and typeof(snapshot.seen.dir) == "string" and typeof(snapshot.seen.files) == "table" then
	seen = { dir = snapshot.seen.dir, files = snapshot.seen.files }
end

local sources = clearance.sources(seen, receiver.inputs, reads, files, worktree, runtime.readFile)
local found = clearance.check(
	handoff,
	{ paths = receiver.role.forbids.paths or {}, vocabulary = receiver.role.forbids.vocabulary or {} },
	sources
)

if #found > 0 then
	local named: { string } = {}
	for _, finding in found do
		table.insert(
			named,
			if finding.kind == "path"
				then `the path {finding.what}, forbidden by {finding.where}`
				elseif finding.kind == "term" then `the term "{finding.what}"`
				else `"{finding.what}", copied from {finding.where}`
		)
	end
	runtime.print(`the handoff to {receiver.node} carries what {receiverRole.id} may not hold: {table.concat(named, "; ")}`)
	for _, line in named do
		runtime.print(line)
	end
	runtime.exit(1)
end

runtime.print(`the handoff to {receiver.node} carries nothing {receiverRole.id} may not hold`)
runtime.exit(0)
