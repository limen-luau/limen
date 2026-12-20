--!strict
-- The harness interface, event and session types, reader process runner, and
-- the in-process harness registry.

local reader = require("@self/reader")
local schema = require("@schema")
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
export type Reader = reader.Reader
export type ReaderOptions = reader.ReaderOptions

local claudeCode = require("@self/claude-code")

local HARNESSES: { [string]: Harness } = {
	[claudeCode.harness.id] = claudeCode.harness :: any,
}

local harness = {}

harness.READER_TIMEOUT = reader.DEFAULT_TIMEOUT
harness.openReader = reader.open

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

-- Every program any client pack's launcher or registered harness starts: what
-- a deterministic step may never run.
function harness.programs(packsDir: string?): { [string]: boolean }
	if packsDir == nil and cachedPrograms ~= nil then
		return table.clone(cachedPrograms)
	end
	local programs: { [string]: boolean } = {}
	for _, h in HARNESSES do
		for _, program in h.programs do
			programs[string.lower(program)] = true
		end
	end
	local dir = packsDir or schema.locate.jigPacks()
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
