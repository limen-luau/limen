--!strict
-- The paths gate judges the attempt it is checking, and a client's own
-- working folder is the session's. An earlier attempt's call outside the
-- workspace, judged when that attempt was, does not fail a later one. A
-- client that saves a long tool output in a folder of its own and reads it
-- back has not left its workspace; a folder of another session's has.
--
-- Run from tests/run. Nothing here is read or written: the calls are records.

local gates = require("@gates")
local runtime = require("@runtime")
local workflow = require("@workflow")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local WORK = "C:/nowhere/workspace"
local OWN = "C:/nowhere/client/brain/aaaa-1111"
local OTHER = "C:/nowhere/client/brain/bbbb-2222"

local function read(id: string, file: string): any
	return { kind = "call", id = id, tool = "read_file", input = { AbsolutePath = file }, paths = { file } }
end

local function session(attempt: number, events: { any }): any
	return { node = "implement", attempt = attempt, workspace = WORK, events = events, launcher = "fixture", init = {} }
end

local function gate(sessions: { any }, judging: any): workflow.Result
	return gates.paths({
		state = { worktree = { dir = WORK }, sessions = sessions },
		inputs = {},
		run = { id = "scratch", root = ROOT, dir = WORK, pins = {}, workflow = { nodes = {} } },
		node = { id = "paths", kind = "gate" },
		tools = workflow.tools(function() end),
		handoffs = {},
		judging = judging,
	} :: any)
end

return function(report: Report)
	-- Attempt 1 read outside; attempt 2 did not.
	local earlier = session(1, { read("1", `{OTHER}/steps/2/output.txt`) })
	local later = session(2, { read("2", `{WORK}/src/a.luau`) })
	local second = gate({ earlier, later }, { node = "implement", attempt = 2 })
	report(second.ok, "a later attempt is not failed by an earlier attempt's call outside the workspace", second.summary)
	local first = gate({ earlier, later }, { node = "implement", attempt = 1 })
	report(not first.ok, "the attempt that made the call outside is still failed for it", first.summary)
	local unjudged = gate({ earlier, later }, nil)
	report(not unjudged.ok, "a paths node that judges no attempt audits every session, as before", unjudged.summary)

	-- A client reading back an output it saved in its own folder.
	local own = gate({
		session(1, { { kind = "scratch", path = OWN }, read("1", `{OWN}/.system_generated/steps/2/output.txt`) }),
	}, { node = "implement", attempt = 1 })
	report(own.ok, "a read inside the folder the client reported as the session's own passes", own.summary)
	local other = gate({
		session(1, { { kind = "scratch", path = OWN }, read("1", `{OTHER}/.system_generated/steps/2/output.txt`) }),
	}, { node = "implement", attempt = 1 })
	report(not other.ok, "a read inside another session's folder still fails", other.summary)
	local unreported = gate({
		session(1, { read("1", `{OWN}/.system_generated/steps/2/output.txt`) }),
	}, { node = "implement", attempt = 1 })
	report(not unreported.ok, "a folder the client did not report is outside, as any other", unreported.summary)
end
