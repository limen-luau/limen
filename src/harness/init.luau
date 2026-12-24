--!strict
-- Event and session types, reader process runner, and the client programs
-- read from client packs.

local acp = require("@self/acp")
local reader = require("@self/reader")
local report = require("@self/report")
local schema = require("@schema")
local types = require("@self/types")

export type Event = types.Event
export type Init = types.Init
export type PlanEntry = types.PlanEntry
export type UsageCost = types.UsageCost
export type PermissionDecision = types.PermissionDecision
export type Reported = types.Reported
export type Upward = types.Upward
export type Tool = types.Tool
export type Budget = types.Budget
export type AcpOptions = acp.AcpOptions
export type AcpResult = acp.AcpResult
export type Reader = reader.Reader
export type ReaderOptions = reader.ReaderOptions
export type ReportOptions = report.ReportOptions

local harness = {}

harness.ACP_STARTUP_TIMEOUT = acp.DEFAULT_STARTUP_TIMEOUT
harness.ACP_CANCEL_GRACE = acp.DEFAULT_CANCEL_GRACE
harness.ACP_DONE_GRACE = acp.DEFAULT_DONE_GRACE
harness.watchDone = acp.watchDone
harness.runAcp = acp.run
harness.READER_TIMEOUT = reader.DEFAULT_TIMEOUT
harness.openReader = reader.open
harness.REPORT_TIMEOUT = report.DEFAULT_TIMEOUT
harness.runReport = report.run

local function programName(command: { schema.LauncherArg }): string?
	local first = command[1]
	local word = if typeof(first) == "table" then first[1] else first
	if typeof(word) ~= "string" or word == "" then
		return nil
	end
	local name = string.lower((string.match(word, "([^/\\]+)$") or word))
	return (string.gsub(name, "%.exe$", ""))
end

local cachedPrograms: { [string]: boolean }? = nil

-- Every program any client pack's launcher starts: what a deterministic step
-- may never run.
function harness.programs(packsDir: string?): { [string]: boolean }
	if packsDir == nil and cachedPrograms ~= nil then
		return table.clone(cachedPrograms)
	end
	local programs: { [string]: boolean } = {}
	local dir = packsDir or schema.locate.limenPacks()
	for _, launcher in schema.load.clientLaunchers(dir) do
		local name = programName(launcher.command)
		if name then
			programs[name] = true
		end
	end
	if packsDir == nil then
		cachedPrograms = programs
	end
	return table.clone(programs)
end

return table.freeze(harness)
