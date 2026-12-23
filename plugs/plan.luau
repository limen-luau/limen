--!strict
-- The commit plan check plug: reads the gate snapshot named by its one
-- argument and verifies that every changed file is in exactly one commit of
-- the plan (or that an empty plan carries a reason against a clean worktree),
-- and that every flag raised by the brief is answered. Commit message rules
-- are checked by commit-rules once the commits exist.
--
--   lune run plugs/plan.luau <snapshot.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local planCheck = require("@conventions/plan")
local runtime = require("@runtime")

-- The worktree's own folder, which no check judges.
local OWN = ".limen/"

local function die(message: string): never
	runtime.eprint(message)
	return runtime.exit(2)
end

local snapshotPath = runtime.args[1]
if typeof(snapshotPath) ~= "string" or snapshotPath == "" then
	die("usage: lune run plugs/plan.luau <snapshot.json>")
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

local planFile = snapshot.plan
if typeof(planFile) ~= "string" or planFile == "" then
	die("no commit plan path in snapshot")
end

local changed: { string } = {}
if typeof(snapshot.changed) == "table" then
	for _, entry in snapshot.changed do
		if typeof(entry) == "table" and typeof(entry.path) == "string" and entry.path ~= "" then
			local path = entry.path :: string
			if string.sub(path, 1, #OWN) ~= OWN then
				table.insert(changed, path)
			end
		end
	end
end
table.sort(changed)

local flags: { string }? = nil
if typeof(snapshot.flags) == "table" and #snapshot.flags > 0 then
	local list: { string } = {}
	for _, item in snapshot.flags do
		if typeof(item) == "string" and item ~= "" then
			table.insert(list, item)
		end
	end
	if #list > 0 then
		flags = list
	end
end

local exists = runtime.isFile(planFile)
local planBody: unknown = nil
if exists then
	local ok, value = pcall(runtime.jsonDecode, runtime.readFile(planFile))
	if ok then
		planBody = value
	end
end

local allowNoChange = snapshot.allowNoChange == true
local commits, issues, nothing = planCheck.evaluate(exists, planBody, changed, nil, flags, allowNoChange)
local answered = if flags and #flags > 0 then `, and its {#flags} flag(s) answered` else ""

if #issues > 0 then
	runtime.print(`the commit plan would be refused: {issues[1]}`)
	for _, issue in issues do
		runtime.print(issue)
	end
	runtime.exit(1)
end

if nothing then
	if not exists then
		runtime.print(`changed nothing, no commit plan needed{answered}`)
	else
		runtime.print(`nothing to commit, verified against a clean worktree: "{nothing}"{answered}`)
	end
	runtime.exit(0)
end

runtime.print(`a commit plan of {#(commits :: { any })} commit(s), every change in one{answered}`)
runtime.exit(0)
