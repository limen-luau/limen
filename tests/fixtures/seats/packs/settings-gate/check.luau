--!strict
-- Fixture check plug for tests/seats.luau: reads the run snapshot and the
-- seat's JSON settings, failing or exiting 2 when its settings ask it to.

local runtime = require("@runtime")

local function die(message: string): never
	runtime.eprint(message)
	return runtime.exit(2)
end

local snapshotPath = runtime.args[1]
local settingsPath = runtime.args[2]

if typeof(snapshotPath) ~= "string" or snapshotPath == "" or not runtime.isFile(snapshotPath) then
	die(`snapshot file missing: {tostring(snapshotPath)}`)
end
if typeof(settingsPath) ~= "string" or settingsPath == "" or not runtime.isFile(settingsPath) then
	die(`settings file missing: {tostring(settingsPath)}`)
end

local snapOk, snapDecoded = pcall(runtime.jsonDecode, runtime.readFile(snapshotPath))
if not snapOk or typeof(snapDecoded) ~= "table" then
	die(`snapshot is not valid JSON: {snapshotPath}`)
end
local snapshot = snapDecoded :: { [string]: any }
if snapshot.version ~= 1 or typeof(snapshot.worktree) ~= "string" or snapshot.worktree == "" then
	die("snapshot missing version 1 or worktree")
end

local setOk, setDecoded = pcall(runtime.jsonDecode, runtime.readFile(settingsPath))
if not setOk or typeof(setDecoded) ~= "table" then
	die(`settings is not valid JSON: {settingsPath}`)
end
local settings = setDecoded :: { [string]: any }

if typeof(settings.recordFile) == "string" and settings.recordFile ~= "" then
	local existing = if runtime.isFile(settings.recordFile) then runtime.readFile(settings.recordFile) else ""
	local entry = runtime.jsonEncode({
		label = settings.label,
		cwd = runtime.cwd(),
		snapshot = snapshotPath,
		settings = settingsPath,
		worktree = snapshot.worktree,
	})
	runtime.writeFile(settings.recordFile, existing .. entry .. "\n")
end

if settings.exitCode == 2 then
	runtime.print("ignored stdout on exit 2")
	local stderrText = if typeof(settings.stderr) == "string" and settings.stderr ~= ""
		then settings.stderr
		else "plug could not initialize\nmissing required input"
	runtime.eprint(stderrText)
	return runtime.exit(2)
end

if settings.fail == true then
	local summary = if typeof(settings.summary) == "string" and settings.summary ~= ""
		then settings.summary
		else "settings requested failure"
	runtime.print(summary)
	if typeof(settings.findings) == "table" then
		for _, finding in settings.findings do
			if typeof(finding) == "string" then
				runtime.print(finding)
			end
		end
	else
		runtime.print("default finding one")
		runtime.print("default finding two")
	end
	return runtime.exit(1)
end

local summary = if typeof(settings.summary) == "string" and settings.summary ~= ""
	then settings.summary
	else "settings check passed"
runtime.print(summary)
return runtime.exit(0)
