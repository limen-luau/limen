--!strict
-- Runs whose runner has gone: every working entry in `runs/active.json`
-- names the process that wrote it, and a sweep turns a working entry whose
-- process on this host has ended into a run waiting for a client, marked
-- interrupted, so a person can resume or stop it instead of seeing it work
-- forever.
--
-- Run from tests/run or tests/only run-liveness.

local events = require("@workflow/events")
local runtime = require("@runtime")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function entryOf(runsDir: string, id: string): any
	local index = events.readIndex(runsDir)
	for _, entry in (index and index.runs) or {} do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

local function shown(value: any): string
	return if value == nil then "nil" else runtime.jsonEncode(value)
end

local function upsert(runsDir: string, entry: { [string]: any })
	events.updateIndex(runsDir, { kind = "upsert", entry = entry :: any })
end

local function base(id: string, state: string, runsDir: string): { [string]: any }
	return {
		id = id,
		workflow = "sprint",
		target = "example",
		brief = id,
		node = "implement",
		state = state,
		seq = 1,
		at = events.timestamp(),
		dir = `{runsDir}/{id}`,
	}
end

return function(report: Report)
	local runsDir = scratch("liveness")

	-- A child process writes a working entry and exits.
	local child = runtime.run(runtime.executable, { "run", "tests/run-liveness-child.luau", runsDir, "orphan" }, { cwd = runtime.cwd() })
	local orphan = entryOf(runsDir, "orphan")
	local runner = orphan and orphan.runner
	report(
		child.ok and orphan ~= nil and type(runner) == "table" and type(runner.pid) == "number"
			and runner.pid ~= runtime.pid() and type(runner.host) == "string" and runner.host ~= "",
		"a working entry names the process that wrote it, by pid and host",
		`child {child.code} {child.stderr}; entry {shown(orphan)}`
	)

	-- This process's own working entry, alive.
	upsert(runsDir, base("alive", "working", runsDir))
	local alive = entryOf(runsDir, "alive")
	report(
		alive ~= nil and alive.runner ~= nil and alive.runner.pid == runtime.pid(),
		"an entry this process writes names this process",
		shown(alive)
	)

	-- Entries a sweep must leave alone, and one it must catch.
	local elsewhere = base("elsewhere", "working", runsDir)
	elsewhere.runner = { pid = 999999, host = "another-machine.invalid" }
	upsert(runsDir, elsewhere)
	upsert(runsDir, base("waiting", "waiting-for-client", runsDir))
	upsert(runsDir, base("answering", "awaiting-answer", runsDir))

	-- An entry written before runners were named: working, and no runner.
	do
		local path = `{runsDir}/{events.INDEX}`
		local index: any = runtime.jsonDecode(runtime.readFile(path))
		local legacy = base("legacy", "working", runsDir)
		table.insert(index.runs, legacy)
		runtime.writeFile(path, runtime.jsonEncode(index))
	end

	local sweep: ((string) -> number)? = (events :: any).sweep
	local function sweepOnce(): number
		return if sweep then sweep(runsDir) else -1
	end
	local swept = sweepOnce()

	local after = entryOf(runsDir, "orphan")
	report(
		after ~= nil and after.state == "waiting-for-client" and after.interrupted == true,
		"a sweep turns a working entry whose runner has ended into a run waiting for a client, marked interrupted",
		shown(after)
	)
	local legacy = entryOf(runsDir, "legacy")
	report(
		legacy ~= nil and legacy.state == "waiting-for-client" and legacy.interrupted == true,
		"a working entry that names no runner is treated as interrupted",
		shown(legacy)
	)
	local stillAlive = entryOf(runsDir, "alive")
	report(
		swept >= 0 and stillAlive ~= nil and stillAlive.state == "working" and stillAlive.interrupted == nil,
		"a working entry whose runner is alive is left alone",
		shown(stillAlive)
	)
	local other = entryOf(runsDir, "elsewhere")
	report(
		swept >= 0 and other ~= nil and other.state == "working" and other.interrupted == nil,
		"a working entry whose runner is on another host is left alone",
		shown(other)
	)
	local waiting = entryOf(runsDir, "waiting")
	local answering = entryOf(runsDir, "answering")
	report(
		swept >= 0 and waiting ~= nil and waiting.state == "waiting-for-client" and waiting.interrupted == nil
			and answering ~= nil and answering.state == "awaiting-answer" and answering.interrupted == nil,
		"entries waiting for a client or an answer are left alone",
		`{shown(waiting)} {shown(answering)}`
	)
	report(swept == 2, "a sweep returns how many entries it marked interrupted", tostring(swept))
	report(sweepOnce() == 0, "a second sweep finds nothing more to mark", "")

	-- Resuming the run writes it working again, without the mark.
	do
		upsert(runsDir, base("orphan", "working", runsDir))
		local resumed = entryOf(runsDir, "orphan")
		report(
			resumed ~= nil and resumed.state == "working" and resumed.interrupted == nil
				and resumed.runner ~= nil and resumed.runner.pid == runtime.pid(),
			"a run written working again loses the interrupted mark and names its new runner",
			shown(resumed)
		)
	end
end
