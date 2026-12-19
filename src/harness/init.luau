--!strict
-- The harnesses the orchestrator can drive, by id, behind one interface.
-- Adding a harness is adding an implementation here; nothing that runs a
-- session changes.

local types = require("@self/types")

export type Harness = types.Harness
export type Session = types.Session
export type SessionOptions = types.SessionOptions
export type Outcome = types.Outcome
export type Event = types.Event
export type Init = types.Init
export type Identity = types.Identity
export type McpServer = types.McpServer
export type Switch = types.Switch
export type Upward = types.Upward
export type Tool = types.Tool
export type Budget = types.Budget
export type Profile = types.Profile

local antigravity = require("@self/antigravity")
local claudeCode = require("@self/claude-code")
local gemini = require("@self/gemini")

local HARNESSES: { [string]: Harness } = {
	["claude-code"] = claudeCode.harness :: any,
}

-- How a client's output is read, by the format a launcher's `reports` names:
-- a fresh reader for each session, turning each line of its standard output
-- into the events every harness reports.
local REPORTS: { [string]: () -> (line: string) -> { Event } } = {
	["claude-code"] = function()
		return claudeCode.report
	end,
	gemini = gemini.reader,
	antigravity = antigravity.reader,
}

local harness = {}

-- A reader for one session's reports in a format, or nil.
function harness.report(format: string): ((line: string) -> { Event })?
	local make = REPORTS[format]
	return if make then make() else nil
end

function harness.reports(): { string }
	local formats = {}
	for format in REPORTS do
		table.insert(formats, format)
	end
	table.sort(formats)
	return formats
end

-- The harness with this id, or nil.
function harness.get(id: string): Harness?
	return HARNESSES[id]
end

function harness.ids(): { string }
	local ids = {}
	for id in HARNESSES do
		table.insert(ids, id)
	end
	table.sort(ids)
	return ids
end

-- Every program any harness starts: what a deterministic step may never run.
function harness.programs(): { [string]: boolean }
	local programs = {}
	for _, h in HARNESSES do
		for _, program in h.programs do
			programs[string.lower(program)] = true
		end
	end
	return programs
end

return table.freeze(harness)
