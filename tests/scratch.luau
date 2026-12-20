--!strict
-- The paths gate judges the attempt it is checking, and a client's own
-- working folder is the session's. An earlier attempt's call outside the
-- workspace, judged when that attempt was, does not fail a later one. A
-- client that saves a long tool output in a folder of its own and reads it
-- back has not left its workspace; a folder of another session's has.
--
-- Run from tests/run. Nothing here is read or written: the calls are records.

local gates = require("@gates")
local harness = require("@harness")
local runtime = require("@runtime")
local schema = require("@schema")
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

	-- The reader reports each conversation's folder once, under the home folder.
	if runtime.lacks.spawn then
		runtime.print(`skip  the agy reader process: {runtime.name} cannot run a reader process, so this runs on Lune`)
		return
	end
	local pack = schema.load.pack(`{ROOT}/packs/antigravity`, { person = false }) :: schema.LoadedPack
	local reader = harness.openReader(pack.launchers.antigravity.reader :: { string }) :: harness.Reader
	local scratches: { string } = {}
	local lines = {
		'{"event":"step_update","step_update":{"conversation_id":"aaaa-1111","step_index":1,"step_type":"agent_response","text_delta":"hi"}}',
		'{"event":"step_update","step_update":{"conversation_id":"aaaa-1111","step_index":2,"step_type":"agent_response","text_delta":"again"}}',
		'{"event":"step_update","step_update":{"conversation_id":"../../etc","step_index":1,"step_type":"agent_response","text_delta":"x"}}',
	}
	for _, line in lines do
		local produced, err = reader:read(line)
		if err then
			reader:close()
			error(err)
		end
		for _, event in produced :: { harness.Event } do
			if event.kind == "scratch" then
				table.insert(scratches, (event :: any).path)
			end
		end
	end
	reader:close()
	local want = "~/.gemini/antigravity-cli/brain/aaaa-1111"
	report(
		#scratches == 1 and scratches[1] == want,
		"the agy reader reports a conversation's own folder once, and no folder for an id that is not a plain name",
		table.concat(scratches, ", ")
	)
end
