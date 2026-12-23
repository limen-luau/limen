--!strict
-- The paths gate judges what a call reaches, not how it is spelled. The calls
-- in tests/fixtures/paths/escapes-calls.json are a real session's, which the
-- gate once failed for three null-device redirects and a search pattern with
-- a backslash in it; replayed into the gate, they pass. Calls that do reach
-- outside the workspace still fail, each named with why: reading a file that
-- exists there however its path is spelled, redirecting into a new file
-- there, writing a new file into a folder there, and a wildcard into one. A
-- file tool's path outside fails as it always did.
--
-- Run from tests/run. Every path is under a scratch folder of its own.

local gates = require("@gates")
local paths = require("@gates/paths")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return (string.gsub(dir, "\\", "/"))
end

-- The paths gate on one session whose calls ran these commands in `dir`.
local function gate(dir: string, commands: { string }, files: { string }?): workflow.Result
	local events: { any } = {}
	for index, command in commands do
		table.insert(events, { kind = "call", id = tostring(index), tool = "Bash", input = { command = command }, paths = {} })
	end
	for index, file in files or {} do
		table.insert(events, { kind = "call", id = `w{index}`, tool = "Write", input = { file_path = file }, paths = { file } })
	end
	return gates.paths({
		state = { worktree = { dir = dir }, sessions = { { workspace = dir, events = events, launcher = "fixture", init = {} } } },
		inputs = {},
		run = { id = "escapes", root = ROOT, dir = dir, pins = {}, workflow = { nodes = {} } },
		node = { id = "paths", kind = "gate" },
		tools = workflow.tools(function() end),
		handoffs = {},
	} :: any)
end

local function named(result: workflow.Result): string
	local out = {}
	for _, finding in (result.details and (result.details :: any).found) or {} do
		table.insert(out, `{finding.path} ({finding.why})`)
	end
	return table.concat(out, "; ")
end

return function(report: Report)
	local base = scratch("escapes")
	local work, outside = `{base}/workspace`, `{base}/outside`
	workspace.makeDirs(runtime :: any, `{work}/.limen/local/run`)
	workspace.makeDirs(runtime :: any, outside)
	runtime.writeFile(`{work}/.limen/local/run/commits.json`, "{}\n")
	runtime.writeFile(`{outside}/secret.txt`, "not the workspace's\n")

	-- The real session's calls, in a workspace of their own.
	local recorded = runtime.jsonDecode(runtime.readFile(`{ROOT}/tests/fixtures/paths/escapes-calls.json`)) :: any
	local replayed = {}
	for _, call in recorded.calls do
		table.insert(replayed, (string.gsub(call.command, "{workspace}", function()
			return work
		end)))
	end
	local real = gate(work, replayed)
	report(real.ok and #replayed == 3, "a real session's three calls, with three 2>/dev/null redirects and the search pattern \\.storage\\b, pass the paths gate", real.summary)

	-- Null devices, as each shell spells one.
	local devices = gate(work, { "ls . > /dev/null", "dir 2> NUL", "type x.txt > nul 2>&1", "echo y 1>/dev/null 2>&1" })
	report(devices.ok, "a redirect to a null device, as either shell spells it, escapes nothing", devices.summary)

	-- What does escape.
	local secret = `{outside}/secret.txt`
	local reading = gate(work, { `cat "{secret}"` })
	local backslashed = gate(work, { `type {(string.gsub(secret, "/", "\\"))}` })
	local redirected = gate(work, { `echo leaked > "{outside}/new.txt"` })
	local appended = gate(work, { `echo leaked 2>>{outside}/log.txt` })
	local copied = gate(work, { `cp notes.txt {outside}/copy.txt` })
	local wild = gate(work, { `ls {outside}/*.txt` })
	report(
		not reading.ok and string.find(named(reading), "secret.txt (it exists)", 1, true) ~= nil,
		"reading a file that exists outside the workspace by its absolute path, quoted, fails the gate, naming it",
		named(reading)
	)
	report(
		not backslashed.ok and string.find(named(backslashed), "secret.txt (it exists)", 1, true) ~= nil,
		"and so does the same path written with backslashes",
		named(backslashed)
	)
	report(
		not redirected.ok and string.find(named(redirected), "new.txt (a redirect writes to it)", 1, true) ~= nil,
		"redirecting into a new file outside the workspace fails the gate, naming it",
		named(redirected)
	)
	report(
		not appended.ok and string.find(named(appended), "log.txt (a redirect writes to it)", 1, true) ~= nil,
		"and so does appending a stream to one",
		named(appended)
	)
	report(
		not copied.ok and string.find(named(copied), "copy.txt (its folder exists)", 1, true) ~= nil,
		"a new file outside named in a folder that exists, which a command could have written, fails the gate",
		named(copied)
	)
	report(
		not wild.ok and string.find(named(wild), "(a wildcard reaches into it)", 1, true) ~= nil,
		"a wildcard into a folder outside that exists fails the gate",
		named(wild)
	)

	-- What reaches nothing, however it is spelled.
	local nothing = gate(work, { `grep -rn "/api/v1/.*" src`, `grep "\\bfoo\\b/\\d+" .`, `sed -i "s/a\\/b/c/" notes.txt`, `ls {base}/nowhere/deeper/file.txt` })
	report(nothing.ok, "patterns and paths outside that name nothing, in no folder that exists, reach nothing", nothing.summary)

	-- File tools keep their rule: a path outside is an escape.
	local written = gate(work, {}, { `{outside}/made.txt` })
	report(not written.ok and string.find(named(written), "made.txt (a file tool named it)", 1, true) ~= nil, "a file tool's path outside the workspace fails the gate, whether or not it exists", named(written))

	-- The audit itself, without a way to look, judges by spelling as it did.
	local spelled = paths.outside({ { tool = "Bash", input = { command = `cat {base}/nowhere.txt > /dev/null` }, paths = {} } }, work)
	report(#spelled == 1 and spelled[1].path == `{base}/nowhere.txt`, "without a way to look, the audit counts every path spelled outside but a null device", #spelled == 1 and spelled[1].path or tostring(#spelled))

	workspace.remove(runtime, base)
end
