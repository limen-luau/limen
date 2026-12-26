--!strict
-- Append-only per-run event log (`runs/<id>/events.jsonl`) and atomic active
-- runs index (`runs/active.json`). Every write is best-effort: a failure is
-- reported in the run's output and never blocks or stops a run.

local runtime = require("@runtime")
local schema = require("@schema")

local types = require("./types")

local events = {}

events.LOG = "events.jsonl"
events.INDEX = "active.json"
events.LOCK = "active.lock"
events.INDEX_VERSION = 1

export type Tracker = {
	seq: number,
	at: string?,
}

export type AppendOptions = {
	tracker: Tracker?,
	say: ((string) -> ())?,
}

export type IndexChange =
	{ kind: "upsert", entry: schema.ActiveRun }
	| { kind: "remove", id: string }

local nonce = 0
local PROCESS_TAG = string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random()) .. tostring(runtime.now())), 1, 10)
local LOCK_STALE_SECONDS = 2
local LOCK_ATTEMPTS = 60
local INDEX_ATTEMPTS = 32
local RENAME_ATTEMPTS = 8

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "/+$", "") :: string
	return out
end

-- ISO 8601 UTC timestamp string matching schemas/run-event.json.
function events.timestamp(): string
	return os.date("!%Y-%m-%dT%H:%M:%SZ") :: string
end

-- The runs directory holding a run directory.
function events.runsDirOf(dir: string): string
	local norm = normalizePath(dir)
	return string.match(norm, "^(.*)/[^/]+$") or "."
end

-- Highest sequence number already present in `dir/events.jsonl`, or 0.
function events.lastSeq(dir: string): number
	local path = `{dir}/{events.LOG}`
	if not runtime.isFile(path) then
		return 0
	end
	local ok, text = pcall(runtime.readFile, path)
	if not ok or typeof(text) ~= "string" then
		return 0
	end
	local highest = 0
	for line in string.gmatch(text, "[^\r\n]+") do
		if string.match(line, "%S") then
			local decodedOk, decoded = pcall(runtime.jsonDecode, line)
			if decodedOk and typeof(decoded) == "table" then
				local seq = (decoded :: any).seq
				if typeof(seq) == "number" and seq == math.floor(seq) and seq > highest then
					highest = seq
				end
			end
		end
	end
	return highest
end

-- Decodes every event line in `dir/events.jsonl`.
function events.read(dir: string): { schema.RunEvent }
	local path = `{dir}/{events.LOG}`
	local out: { schema.RunEvent } = {}
	if not runtime.isFile(path) then
		return out
	end
	local text = runtime.readFile(path)
	for line in string.gmatch(text, "[^\r\n]+") do
		if string.match(line, "%S") then
			table.insert(out, runtime.jsonDecode(line) :: schema.RunEvent)
		end
	end
	return out
end

-- Decodes `runsDir/active.json`, or nil when absent.
function events.readIndex(runsDir: string): schema.ActiveRuns?
	local path = `{normalizePath(runsDir)}/{events.INDEX}`
	if not runtime.isFile(path) then
		return nil
	end
	return runtime.jsonDecode(runtime.readFile(path)) :: schema.ActiveRuns
end

-- Maps a recorded client session to the schema's session outcome enum.
function events.sessionOutcome(session: types.ClientSession): schema.SessionOutcome
	if session.timedOut then
		return "timed-out"
	elseif session.unstarted then
		return "unstarted"
	elseif session.exhausted then
		return "exhausted"
	elseif session.interrupted then
		return "interrupted"
	elseif session.refused then
		return "refused"
	elseif
		not session.ok
		and typeof(session.reason) == "string"
		and string.find(string.lower(session.reason), "refused", 1, true) ~= nil
	then
		return "refused"
	elseif session.ok then
		return "finished"
	end
	return "failed"
end

-- Appends one whole JSON event line to `dir/events.jsonl`. Never throws.
function events.append(
	dir: string,
	runId: string,
	fields: { [string]: any },
	options: AppendOptions?
): (number?, string?)
	local say = (options and options.say) or runtime.eprint
	local tracker = options and options.tracker
	local ok, seqOrErr, at = pcall(function(): (number, string)
		local previous = if tracker then tracker.seq else events.lastSeq(dir)
		local nextSeq = previous + 1
		local now = events.timestamp()
		local record: { [string]: any } = {
			at = now,
			run = runId,
			seq = nextSeq,
		}
		for key, value in fields do
			if value ~= nil then
				record[key] = value
			end
		end
		local line = runtime.jsonEncode(record) .. "\n"
		runtime.appendFile(`{dir}/{events.LOG}`, line)
		if tracker then
			tracker.seq = nextSeq
			tracker.at = now
		end
		return nextSeq, now
	end)
	if not ok then
		pcall(say, `warning: could not write event to {dir}/{events.LOG}: {tostring(seqOrErr)}`)
		return nil, nil
	end
	return seqOrErr :: number, at :: string
end

local function nonEmptyString(value: unknown): string?
	return if typeof(value) == "string" and value ~= "" then value else nil
end

-- Builds one active-run index entry from the run's current state.
function events.activeEntry(
	dir: string,
	run: types.Run,
	cp: types.Checkpoint,
	awaiting: types.Awaiting?,
	seq: number,
	at: string,
	activeNode: string?,
	overrideState: schema.ActiveRunState?
): schema.ActiveRun
	local briefState: { [string]: any }? = if typeof(cp.state.brief) == "table" then cp.state.brief :: any else nil
	local pins: { [string]: any } = run.pins or {}
	local target = nonEmptyString(briefState and briefState.target)
		or nonEmptyString(pins.target)
		or nonEmptyString(run.inputs and run.inputs.target)
	local briefId = nonEmptyString(briefState and briefState.id) or nonEmptyString(pins.brief)
	local node = nonEmptyString(activeNode)
		or nonEmptyString(awaiting and awaiting.node)
		or nonEmptyString(cp.working and cp.working.node)
		or nonEmptyString(cp.next)
	local state: schema.ActiveRunState
	if overrideState then
		state = overrideState
	elseif cp.status == "awaiting" then
		if (awaiting and awaiting.kind == "agent") or cp.working then
			state = if cp.working and cp.working.launched then "working" else "waiting-for-client"
		else
			state = "awaiting-answer"
		end
	else
		state = "working"
	end
	return {
		id = run.id,
		workflow = run.workflow.id,
		target = target,
		brief = briefId,
		node = node,
		state = state,
		seq = seq,
		at = at,
		dir = normalizePath(dir),
	}
end

local function readRaw(path: string): (boolean, string?)
	if not runtime.isFile(path) then
		return true, nil
	end
	local ok, data = pcall(runtime.readFile, path)
	if not ok then
		return false, nil
	end
	return true, data :: string
end

local function backoff(attempt: number)
	local base = math.min(0.05, 0.004 * attempt)
	runtime.sleep(base + math.random() * 0.01)
end

-- Names this process and machine on an entry written `working` that does not
-- already name one, and clears any runner on an entry in any other state. A
-- process or machine the runtime cannot name leaves the entry with no
-- runner, as a legacy entry written before runners were named has.
local function withRunner(entry: schema.ActiveRun): schema.ActiveRun
	local named = table.clone(entry) :: any
	if entry.state == "working" then
		if named.runner == nil then
			local pid = runtime.pid()
			local host = runtime.hostname()
			named.runner = if pid and host then { pid = pid, host = host } else nil
		end
	else
		named.runner = nil
	end
	return named :: schema.ActiveRun
end

-- Acquires a short-lived advisory lock in `runsDir` to serialize concurrent
-- updates to `active.json`; breaks stale locks left by crashed processes.
local function acquireLock(runsDir: string): (boolean, string?)
	local lockPath = `{runsDir}/{events.LOCK}`
	nonce += 1
	local token = `{PROCESS_TAG}-{nonce}`
	for attempt = 1, LOCK_ATTEMPTS do
		local busy = false
		if runtime.isFile(lockPath) then
			local ok, raw = pcall(runtime.readFile, lockPath)
			local decodedOk, holder: unknown = false, nil
			if ok then
				decodedOk, holder = pcall(runtime.jsonDecode, raw :: string)
			end
			local modOk, mtime = pcall(runtime.modified, lockPath)
			local fresh = modOk and typeof(mtime) == "number" and (runtime.now() - (mtime :: number)) < LOCK_STALE_SECONDS
			if fresh then
				if not decodedOk or typeof(holder) ~= "table" or (holder :: any).token ~= token then
					busy = true
				end
			end
		end
		if busy then
			backoff(attempt)
			continue
		end
		nonce += 1
		local tmp = `{runsDir}/{events.LOCK}.{PROCESS_TAG}.{nonce}.tmp`
		local wrote = pcall(runtime.writeFile, tmp, runtime.jsonEncode({ token = token }) .. "\n")
		if not wrote then
			pcall(runtime.removeFile, tmp)
			backoff(attempt)
			continue
		end
		local moved = pcall(runtime.rename, tmp, lockPath)
		if not moved then
			pcall(runtime.removeFile, tmp)
			backoff(attempt)
			continue
		end
		local readOk, checkRaw = pcall(runtime.readFile, lockPath)
		local checkDecodedOk, check: unknown = false, nil
		if readOk then
			checkDecodedOk, check = pcall(runtime.jsonDecode, checkRaw :: string)
		end
		if checkDecodedOk and typeof(check) == "table" and (check :: any).token == token then
			return true, token
		end
		backoff(attempt)
	end
	return false, nil
end

local function releaseLock(runsDir: string, token: string?)
	if not token then
		return
	end
	local lockPath = `{runsDir}/{events.LOCK}`
	local ok, raw = pcall(runtime.readFile, lockPath)
	if not ok then
		return
	end
	local decodedOk, holder = pcall(runtime.jsonDecode, raw :: string)
	if decodedOk and typeof(holder) == "table" and (holder :: any).token == token then
		pcall(runtime.removeFile, lockPath)
	end
end

local function changeApplied(decoded: unknown, change: IndexChange): boolean
	if typeof(decoded) ~= "table" or typeof((decoded :: any).runs) ~= "table" then
		return false
	end
	local runs = (decoded :: any).runs :: { any }
	if change.kind == "remove" then
		for _, item in runs do
			if typeof(item) == "table" and item.id == change.id then
				return false
			end
		end
		return true
	end
	local target = change.entry
	for _, item in runs do
		if typeof(item) == "table" and item.id == target.id then
			if typeof(item.seq) == "number" and item.seq > target.seq then
				return true
			end
			return item.seq == target.seq and item.state == target.state and item.node == target.node
		end
	end
	return false
end

-- Renames `tmp` over `target`, retrying briefly when another process holds
-- `target` open, while aborting immediately if `target` changed concurrently.
-- Never removes `target`.
local function renameOver(tmp: string, target: string, beforeRaw: string?): (boolean, string?, boolean)
	local lastErr: string? = nil
	for attempt = 1, RENAME_ATTEMPTS do
		local cmpOk, nowRaw = readRaw(target)
		if not cmpOk or nowRaw ~= beforeRaw then
			return false, "active index changed concurrently before rename", true
		end
		local renameOk, renameErr = pcall(runtime.rename, tmp, target)
		if renameOk then
			return true, nil, false
		end
		lastErr = tostring(renameErr)
		if attempt < RENAME_ATTEMPTS then
			backoff(attempt)
		end
	end
	return false, lastErr or "could not rename active index", false
end

-- Atomically updates `runsDir/active.json` by reading, applying one run's
-- change, writing to a unique temp file, comparing before rename, renaming
-- over the index, and verifying after rename. Never throws.
function events.updateIndex(runsDir: string, change: IndexChange, say: ((string) -> ())?): boolean
	local report = say or runtime.eprint
	local base = normalizePath(runsDir)
	local activePath = `{base}/{events.INDEX}`
	local ok, err = pcall(function()
		if not runtime.isDir(base) then
			runtime.makeDir(base)
		end
		local locked, token = acquireLock(base)
		local applied = false
		local lastErr: string? = nil
		local innerOk, innerErr = pcall(function()
			for attempt = 1, INDEX_ATTEMPTS do
				local readOk, beforeRaw = readRaw(activePath)
				if not readOk then
					lastErr = "could not read active index"
					backoff(attempt)
					continue
				end
				local byId: { [string]: schema.ActiveRun } = {}
				if beforeRaw ~= nil then
					local decOk, decoded = pcall(runtime.jsonDecode, beforeRaw)
					if decOk and typeof(decoded) == "table" and typeof((decoded :: any).runs) == "table" then
						for _, item in (decoded :: any).runs :: { any } do
							if typeof(item) == "table" and typeof(item.id) == "string" and item.id ~= "" then
								byId[item.id] = item :: schema.ActiveRun
							end
						end
					end
				end
				if change.kind == "upsert" then
					local entry = withRunner((change :: { kind: "upsert", entry: schema.ActiveRun }).entry)
					local current = byId[entry.id]
					-- A sweep's "this entry's runner is gone" decision is made from a
					-- snapshot that can go stale while the OS check it waits on runs: the
					-- run it names may finish and write a newer entry before the sweep's
					-- own write lands. Never let an older `seq` overwrite a newer one.
					if current == nil or typeof(current.seq) ~= "number" or current.seq <= entry.seq then
						byId[entry.id] = entry
					end
				else
					local removedId = (change :: { kind: "remove", id: string }).id
					byId[removedId] = nil
				end
				local ids: { string } = {}
				for id in byId do
					table.insert(ids, id)
				end
				table.sort(ids)
				local list: { schema.ActiveRun } = {}
				for _, id in ids do
					table.insert(list, byId[id])
				end
				local doc: schema.ActiveRuns = {
					version = events.INDEX_VERSION,
					updated = events.timestamp(),
					runs = runtime.jsonArray(list),
				}
				local payload = runtime.jsonEncode(doc) .. "\n"
				nonce += 1
				local tmp = `{base}/{events.INDEX}.{PROCESS_TAG}.{nonce}.tmp`
				local wroteOk, writeErr = pcall(runtime.writeFile, tmp, payload)
				if not wroteOk then
					lastErr = tostring(writeErr)
					pcall(runtime.removeFile, tmp)
					backoff(attempt)
					continue
				end
				local renameOk, renameErr, changed = renameOver(tmp, activePath, beforeRaw)
				if not renameOk then
					lastErr = renameErr
					pcall(runtime.removeFile, tmp)
					if not changed then
						return
					end
					backoff(attempt)
					continue
				end
				-- Verify our change survived any concurrent rename window.
				local verifyReadOk, afterRaw = readRaw(activePath)
				if verifyReadOk and afterRaw ~= nil then
					local verifyDecOk, afterDecoded = pcall(runtime.jsonDecode, afterRaw)
					if verifyDecOk and changeApplied(afterDecoded, change) then
						applied = true
						return
					end
				end
				lastErr = "active index changed concurrently after rename"
				backoff(attempt)
			end
		end)
		if locked then
			releaseLock(base, token)
		end
		if not innerOk then
			error(innerErr, 0)
		end
		if not applied then
			error(lastErr or "could not update active index after retries", 0)
		end
	end)
	if not ok then
		pcall(report, `warning: could not update {activePath}: {tostring(err)}`)
		return false
	end
	return true
end

-- Rewrites every `working` entry in `runsDir/active.json` whose runner ran on
-- this host and has ended, and every `working` entry with no runner at all,
-- as `waiting-for-client` with `interrupted = true`, keeping its other
-- fields. Entries on another host, live ones, and entries in any other state
-- are left exactly as they are. Updates the index the same atomic way
-- `updateIndex` does. Returns how many entries it changed.
function events.sweep(runsDir: string): number
	local index = events.readIndex(runsDir)
	if not index then
		return 0
	end
	local host = runtime.hostname()
	local pid = runtime.pid()
	local changed = 0
	for _, entry in index.runs do
		if entry.state == "working" then
			-- This process's own pid is certainly running: skip the OS check.
			local self = entry.runner ~= nil and pid ~= nil and entry.runner.pid == pid and entry.runner.host == host
			local gone = entry.runner == nil
				or (not self and host ~= nil and entry.runner.host == host and not runtime.running(entry.runner.pid))
			if gone then
				local swept = table.clone(entry) :: any
				swept.state = "waiting-for-client"
				swept.interrupted = true
				swept.runner = nil
				if events.updateIndex(runsDir, { kind = "upsert", entry = swept :: schema.ActiveRun }) then
					changed += 1
				end
			end
		end
	end
	return changed
end

return table.freeze(events)
