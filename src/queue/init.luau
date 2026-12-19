--!strict
-- `jig queue run`: works the briefs queued on targets, a few at a time, with
-- no one watching. Each run is a `jig run` process of its own, so a crash
-- takes down one run and not the queue.
--
-- Nothing here is a second source of truth. A brief's move from queued/ to
-- active/ is its claim, made by the run's own first node, and the run's
-- checkpoint is its state. On start the runner finds every active brief of
-- its targets and the run that names it, and resumes each run that has not
-- ended and does not wait on a person, so a runner killed and started again
-- goes on and never starts a brief twice.
--
-- Two files sit in the runs folder beside the runs:
--
--   queue.lock           the runner's process id, and each child's, by the
--                        brief it works. A second runner is refused while
--                        the first lives; a lock whose runner is gone is
--                        taken over, and a child of it still alive keeps its
--                        run, which the new runner leaves to it
--   queues/<name>.json   each brief the queue took and the run ids it got,
--                        so a summary finds them; a brief that ran and came
--                        back to queued/ is not started again by its queue
--
-- A run whose client never started is resumed after a backoff that doubles,
-- up to a number of retries, then stopped with the reason in its record. Any
-- other way a run ends is the workflow's to judge, and is not retried. Before
-- each start or resume, the free space on the drive of the target's checkout
-- and of the runs folder is checked against a floor; under it nothing starts,
-- and it is checked again after as long as a first retry waits.
--
-- `jig queue summary [<queue>]` says what a queue did, the latest when none
-- is named, from the run records its file names (see summary.luau).

local planning = require("@planning")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")
local workspace = require("@workspace")

local summary = require("@self/summary")

local queue = {}

queue.USAGE = {
	"lune run jig queue run --target <id | file>... --parallel <n> --launcher <id> [--policy interactive | chained]",
	"                       [--retries <n>] [--min-free <GB>] [--queue <name>]",
	"lune run jig queue summary [<queue>]",
}

-- The lock's file, in the runs folder.
queue.LOCK = "queue.lock"

-- How often the runner looks at its children, in seconds.
local TICK = 0.25

export type Options = {
	-- Where run directories go; root/runs by default.
	runs: string?,
	-- `jig run` with these arguments, as a program and its arguments.
	child: (args: { string }) -> (string, { string }),
	-- The workflow a brief names.
	workflowOf: (brief: string) -> string?,
}

-- What the queue's file holds of one brief.
type Entry = {
	target: string,
	id: string,
	-- The brief's path in queued/, which its runs name.
	brief: string,
	runs: { string },
	-- How many times its client did not start.
	tries: number,
	-- When a run whose client did not start is resumed, in seconds since the epoch.
	retryAt: number?,
	-- How its run ended, when the runner saw it end in a way the checkpoint
	-- alone does not settle.
	ended: string?,
}

type Book = {
	name: string,
	started: string,
	launcher: string,
	policy: string?,
	targets: { string },
	briefs: { Entry },
}

type Held = { brief: string, target: string, run: string?, pidFile: string }

type Lock = { pid: number, queue: string, started: string, children: { [string]: Held } }

type Item = {
	key: string,
	entry: Entry,
	-- pending: to start or resume; running: a child works it; done: nothing
	-- more to do; left: an earlier runner's child still works it.
	state: "pending" | "running" | "done" | "left",
	run: string?,
	pid: number?,
	exited: number?,
	output: { string },
}

type Place = { target: schema.Target, checkout: string, queued: string, active: string }

local function refuse(message: string): number
	runtime.eprint(message)
	return 2
end

local function join(dir: string, path: string): string
	if string.match(path, "^%a:") or string.match(path, "^/") then
		return path
	end
	return `{dir}/{path}`
end

-- A path as a key: `/`-separated, lowercase, so two spellings of one file match.
local function keyOf(path: string): string
	return string.lower(workspace.normalize(path))
end

local written = 0

-- A JSON file written whole, through a file beside it, so a reader never
-- sees half of one.
local function save(path: string, value: any)
	written += 1
	local temporary = `{path}.{written}.tmp`
	runtime.writeFile(temporary, runtime.jsonEncode(value) .. "\n")
	runtime.rename(temporary, path)
end

local function load(path: string): any
	if not runtime.isFile(path) then
		return nil
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(path))
	return if ok and typeof(decoded) == "table" then decoded else nil
end

local function makeDirs(path: string)
	workspace.makeDirs(runtime :: any, path)
end

-- The arguments, as values by name and the targets given.
local VALUES = { parallel = true, launcher = true, policy = true, retries = true, ["min-free"] = true, queue = true, backoff = true }

local function parse(args: { string }): ({ [string]: string }, { string }, string?)
	local named: { [string]: string }, targets: { string } = {}, {}
	local index = 1
	while index <= #args do
		local name = string.match(args[index], "^%-%-(.+)$")
		if name == "target" then
			index += 1
			while args[index] ~= nil and not string.match(args[index], "^%-%-") do
				table.insert(targets, args[index])
				index += 1
			end
		elseif name and VALUES[name] and args[index + 1] ~= nil then
			named[name] = args[index + 1]
			index += 2
		else
			return named, targets, `{args[index]} is not an option here, or has no value`
		end
	end
	return named, targets, nil
end

local function whole(text: string?, least: number): number?
	local value = tonumber(text or "")
	return if value and value >= least and value == math.floor(value) then value else nil
end

-- How a run stands, in a few words, and whether it is over for the queue.
local standing = summary.standing

-- Whether the last session of the node the run waits on never started, and why.
local function unstarted(view: workflow.View): (boolean, string?)
	local working = view.checkpoint.working
	local last = if working then working.sessions[#working.sessions] else nil
	if last and last.unstarted and last.attempt == (working :: workflow.Working).attempt then
		return true, last.reason
	end
	return false, nil
end

-- The process a queue started to work the run `id` in `runs` that still
-- lives, other than this one, and the queue's name; nil when no queue's
-- child works it.
function queue.held(runs: string, id: string): (number?, string?)
	local lock: Lock? = load(`{runs}/{queue.LOCK}`)
	if not lock then
		return nil, nil
	end
	local me = runtime.pid()
	for _, held in lock.children or {} do
		if held.run == id and typeof(held.pidFile) == "string" and runtime.isFile(held.pidFile) then
			local pid = tonumber(string.match(runtime.readFile(held.pidFile), "%d+") or "")
			if pid and pid ~= me and runtime.alive(pid) ~= false then
				return pid, lock.queue
			end
		end
	end
	return nil, nil
end

-- `jig queue summary [<queue>]`: the queue named, else the one started last.
local function summarize(args: { string }, runs: string): number
	if #args > 1 then
		return refuse("usage: " .. queue.USAGE[3])
	end
	local folder = `{runs}/queues`
	local name = args[1]
	if not name then
		local latest: { name: string, started: string }? = nil
		for _, file in if runtime.isDir(folder) then runtime.listDir(folder) else {} do
			local found = string.match(file, "^(.+)%.json$")
			local book = if found then load(`{folder}/{file}`) else nil
			if found and book then
				local started = if typeof(book.started) == "string" then book.started else ""
				if not latest or started > latest.started or (started == latest.started and found > latest.name) then
					latest = { name = found, started = started }
				end
			end
		end
		if not latest then
			return refuse(`jig queue summary: no queue has run here: {folder} holds no queue file`)
		end
		name = latest.name
	end
	local file = `{folder}/{name}.json`
	local book = load(file)
	if not book or typeof(book.briefs) ~= "table" then
		return refuse(`jig queue summary: no queue {name}: {file} is not a queue file`)
	end
	runtime.print(summary.render(name :: string, file, summary.of(book, runs)))
	return 0
end

function queue.command(args: { string }, root: string, options: Options): number
	local runs = workspace.normalize(options.runs or `{root}/runs`)
	if args[1] == "summary" then
		return summarize(table.move(args, 2, #args, 1, {}), runs)
	end
	if args[1] ~= "run" then
		return refuse("usage: " .. table.concat(queue.USAGE, "\n"))
	end
	local named, given, problem = parse(table.move(args, 2, #args, 1, {}))
	if problem then
		return refuse(`jig queue run: {problem}`)
	end
	if #given == 0 or not named.launcher or not named.parallel then
		return refuse("usage: " .. table.concat(queue.USAGE, "\n"))
	end
	local parallel = whole(named.parallel :: string, 1)
	local retries = whole(named.retries or "3", 0)
	local minFree = tonumber(named["min-free"] or "10")
	local backoff = tonumber(named.backoff or "30")
	if not parallel then
		return refuse(`jig queue run: --parallel takes a whole number from 1, not {named.parallel}`)
	elseif not retries then
		return refuse(`jig queue run: --retries takes a whole number from 0, not {named.retries}`)
	elseif not minFree or minFree < 0 then
		return refuse(`jig queue run: --min-free takes a number of gigabytes from 0, not {named["min-free"]}`)
	elseif not backoff or backoff <= 0 then
		return refuse("jig queue run: --backoff takes a number of seconds above 0")
	elseif named.policy and named.policy ~= "interactive" and named.policy ~= "chained" then
		return refuse(`jig queue run: --policy is interactive or chained, not {named.policy}`)
	elseif named.queue and not string.match(named.queue, "^[%w][%w%-_.]*$") then
		return refuse(`jig queue run: --queue {named.queue} is not a name of letters, digits, '-', '_' and '.'`)
	elseif runtime.lacks.spawn then
		return refuse(`jig queue run: {runtime.name} cannot start a process and watch it ({runtime.lacks.spawn}): run it on Lune`)
	end
	local launcher = named.launcher :: string
	local floor = (minFree :: number) * 1e9

	-- The targets, each with its checkout and planning folders.
	local places: { Place } = {}
	for _, item in given do
		local file = if runtime.isFile(item) then item else `{root}/targets/{item}.json`
		local target, issues = schema.load.target(file)
		if not target then
			return refuse(`jig queue run: target {item}: {table.concat(issues, "; ")}`)
		end
		local checkout = workspace.normalize(join(root, target.path))
		local dirs = planning.briefs(checkout, planning.layout(target))
		table.insert(places, { target = target, checkout = checkout, queued = dirs.queued, active = dirs.active })
	end

	-- The lock: refused while another runner lives, taken over once it is gone.
	local me = runtime.pid()
	if not me then
		return refuse("jig queue run: this process's id cannot be found, so no lock can name it")
	end
	makeDirs(`{runs}/queues/pids`)
	local lockFile = `{runs}/{queue.LOCK}`
	local previous: Lock? = load(lockFile)
	if previous and typeof(previous.pid) == "number" and previous.pid ~= me then
		local alive = runtime.alive(previous.pid)
		if alive ~= false then
			local how = if alive then "is running" else "may be running: the system cannot say"
			return refuse(`jig queue run: another runner holds {lockFile}: process {previous.pid}, which {how}, working queue {previous.queue}`)
		end
		runtime.print(`taking over {lockFile} from process {previous.pid}, which is gone`)
	end
	local name = named.queue or (previous and previous.queue) or os.date("!%Y%m%dT%H%M%SZ")
	local lock: Lock = { pid = me, queue = name, started = os.date("!%Y-%m-%dT%H:%M:%SZ"), children = {} }
	-- An earlier runner's children still alive keep their runs.
	local others: { [string]: number } = {}
	for key, held in if previous then previous.children or {} else {} do
		local text = if runtime.isFile(held.pidFile) then runtime.readFile(held.pidFile) else ""
		local pid = tonumber(string.match(text, "%d+") or "")
		if pid and runtime.alive(pid) ~= false then
			others[key] = pid
			lock.children[key] = held
		elseif runtime.isFile(held.pidFile) then
			runtime.removeFile(held.pidFile)
		end
	end
	save(lockFile, lock)
	local check: Lock? = load(lockFile)
	if not check or check.pid ~= me then
		return refuse(`jig queue run: another runner took {lockFile} at the same moment: process {check and check.pid or "unknown"}`)
	end

	-- The queue's file.
	local bookFile = `{runs}/queues/{name}.json`
	local book: Book = load(bookFile)
		or { name = name, started = lock.started, launcher = launcher, policy = named.policy :: string?, targets = given, briefs = {} }
	local entries: { [string]: Entry } = {}
	for _, entry in book.briefs do
		entries[keyOf(entry.brief)] = entry
	end
	local function entryFor(place: Place, id: string): Entry
		local brief = `{place.queued}/{id}.md`
		local key = keyOf(brief)
		local entry = entries[key]
		if not entry then
			local fresh: Entry = { target = place.target.id, id = id, brief = brief, runs = {}, tries = 0 }
			entries[key] = fresh
			table.insert(book.briefs, fresh)
			return fresh
		end
		return entry
	end
	local function record(entry: Entry, run: string)
		if not table.find(entry.runs, run) then
			table.insert(entry.runs, run)
		end
	end

	-- The latest run that names each brief, by the brief's queued path.
	local latest: { [string]: string } = {}
	for _, id in if runtime.isDir(runs) then runtime.listDir(runs) else {} do
		local run = load(`{runs}/{id}/run.json`)
		local brief = run and run.inputs and run.inputs.brief
		if typeof(brief) == "string" then
			local key = keyOf(brief)
			if not latest[key] or latest[key] < id then
				latest[key] = id
			end
		end
	end

	local items: { Item } = {}
	local byKey: { [string]: Item } = {}
	local function add(key: string, entry: Entry, state: "pending" | "done" | "left", run: string?): Item
		local item: Item = { key = key, entry = entry, state = state, run = run, output = {} }
		if state == "left" then
			item.pid = others[key]
		end
		table.insert(items, item)
		byKey[key] = item
		return item
	end
	local function say(item: Item, text: string)
		runtime.print(`{item.entry.target} {item.entry.id}: {text}`)
	end

	-- Every active brief, and the run that has it.
	for _, place in places do
		for _, file in if runtime.isDir(place.active) then runtime.listDir(place.active) else {} do
			local id = string.match(file, "^(.+)%.md$")
			if id then
				local key = keyOf(`{place.queued}/{file}`)
				local run = latest[key]
				if others[key] then
					add(key, entryFor(place, id), "left", run)
				elseif not run then
					runtime.print(`{place.target.id} {id}: in {place.active} with no run that names it, so it is left as it is`)
				else
					local entry = entryFor(place, id)
					record(entry, run)
					local kind = standing(workflow.read(`{runs}/{run}`))
					local over = entry.ended ~= nil or kind == "accepted" or kind == "stopped" or kind == "waiting"
					local item = add(key, entry, if over then "done" else "pending", run)
					if not over then
						say(item, `run {run} has not ended, so it is resumed`)
					end
				end
			end
		end
	end

	-- The briefs waiting in queued/, oldest first, that this queue has not run.
	local function scan()
		for _, place in places do
			if runtime.isDir(place.queued) then
				local found: { { id: string, file: string, at: number } } = {}
				for _, file in runtime.listDir(place.queued) do
					local id = string.match(file, "^(.+)%.md$")
					if id and not byKey[keyOf(`{place.queued}/{file}`)] then
						table.insert(found, { id = id, file = file, at = runtime.modified(`{place.queued}/{file}`) })
					end
				end
				table.sort(found, function(a: { id: string, file: string, at: number }, b: { id: string, file: string, at: number }): boolean
					return if a.at ~= b.at then a.at < b.at else a.file < b.file
				end)
				for _, brief in found do
					local key = keyOf(`{place.queued}/{brief.file}`)
					local entry = entryFor(place, brief.id)
					if others[key] then
						add(key, entry, "left", nil)
					elseif #entry.runs > 0 then
						-- It ran in this queue and came back to queued/.
						add(key, entry, "done", entry.runs[#entry.runs])
					else
						add(key, entry, "pending", nil)
					end
				end
			end
		end
	end
	scan()
	for _, item in items do
		if item.state == "left" then
			say(item, `process {item.pid}, which an earlier runner started, still works it, so it is left to it`)
		end
	end

	local placeOf: { [string]: Place } = {}
	for _, place in places do
		placeOf[place.target.id] = place
	end
	local function persist()
		save(bookFile, book)
		save(lockFile, lock)
	end
	persist()

	-- Whether the drives a run would use have room, and why not.
	local function room(item: Item): (boolean, string?)
		if floor == 0 then
			return true, nil
		end
		for _, path in { placeOf[item.entry.target].checkout, runs } do
			local free = runtime.freeSpace(path)
			if free == nil then
				return false, `the free space on the drive of {path} cannot be measured, so nothing starts unless --min-free 0`
			elseif free < floor then
				return false, string.format("the drive of %s has %.1f GB free, under the floor of %g GB, so nothing starts until it has more", path, free / 1e9, minFree :: number)
			end
		end
		return true, nil
	end

	local counter = 0
	local function launch(item: Item)
		local entry = item.entry
		local args: { string }
		if item.run then
			args = { "--resume", item.run, "--launcher", launcher }
			say(item, `resuming run {item.run}`)
		else
			local wf = options.workflowOf(entry.brief)
			if not wf then
				entry.ended = "the brief names no workflow"
				item.state = "done"
				return
			end
			args = { wf, "--input", `brief={entry.brief}`, "--launcher", launcher }
			if named.policy then
				table.insert(args, "--policy")
				table.insert(args, named.policy)
			end
			say(item, "starting")
		end
		counter += 1
		local pidFile = `{runs}/queues/pids/{me}-{counter}.pid`
		table.insert(args, "--pid-file")
		table.insert(args, pidFile)
		entry.retryAt = nil
		lock.children[item.key] = { brief = entry.brief, target = entry.target, run = item.run, pidFile = pidFile }
		persist()
		local program, argv = options.child(args)
		local child = runtime.spawn(program, argv, { cwd = root })
		child:closeStdin()
		item.state, item.exited, item.output = "running", nil, {}
		runtime.defer(function()
			while true do
				local line = child:readLine()
				if line == nil then
					break
				end
				table.insert(item.output, line)
				if #item.output > 5 then
					table.remove(item.output, 1)
				end
				local id = string.match(line, "^run (%S+):")
				if id and not item.run then
					item.run = id
				end
			end
			item.exited = child:wait().code
		end)
	end

	-- A child has exited: what its run came to, and whether it goes again.
	local function settle(item: Item)
		local entry = item.entry
		local held = lock.children[item.key]
		lock.children[item.key] = nil
		if held and runtime.isFile(held.pidFile) then
			runtime.removeFile(held.pidFile)
		end
		item.state = "done"
		if not item.run or not runtime.isFile(`{runs}/{item.run}/run.json`) then
			entry.ended = `jig run made no run: {item.output[#item.output] or `it exited with {item.exited}`}`
			say(item, entry.ended :: string)
			return
		end
		local run = item.run :: string
		record(entry, run)
		local view = workflow.read(`{runs}/{run}`)
		local kind, text = standing(view)
		local never, why = unstarted(view)
		if kind == "client" and never then
			entry.tries += 1
			if entry.tries <= (retries :: number) then
				local delay = (backoff :: number) * 2 ^ (entry.tries - 1)
				entry.retryAt = runtime.now() + delay
				item.state = "pending"
				say(item, `its client did not start ({why or "no reason given"}); resuming run {run} after {string.format("%g", delay)}s, retry {entry.tries} of {retries}`)
				return
			end
			local reason = `its client did not start, {entry.tries} time(s): {why or "no reason given"}`
			local program, argv = options.child({ "--resume", run, "--stop", "--note", reason })
			runtime.run(program, argv, { cwd = root })
			say(item, `stopped run {run}: {reason}`)
			return
		elseif kind == "client" or kind == "unfinished" then
			-- Ended some other way: the workflow's to judge, never retried here.
			entry.ended = `{text}, after its process exited with {item.exited}`
		end
		say(item, `{text}; run {run}`)
	end

	local saidRoom = false
	local roomAt = 0
	while true do
		scan()
		for _, item in items do
			if item.state == "running" and item.run and lock.children[item.key] and not lock.children[item.key].run then
				lock.children[item.key].run = item.run
				record(item.entry, item.run :: string)
				persist()
			end
			if item.state == "running" and item.exited ~= nil then
				settle(item)
				persist()
			end
		end
		local now = runtime.now()
		local running, waiting = 0, false
		for _, item in items do
			if item.state == "running" then
				running += 1
			elseif item.state == "pending" then
				waiting = true
			end
		end
		for _, item in items do
			if running >= (parallel :: number) or now < roomAt then
				break
			end
			if item.state == "pending" and (item.entry.retryAt == nil or now >= (item.entry.retryAt :: number)) then
				local ok, why = room(item)
				if not ok then
					if not saidRoom then
						runtime.print(why :: string)
						saidRoom = true
					end
					-- Looked at again as often as a first retry waits.
					roomAt = now + (backoff :: number)
					break
				end
				saidRoom = false
				launch(item)
				if item.state == "running" then
					running += 1
				end
			end
		end
		if running == 0 and not waiting then
			break
		end
		runtime.sleep(TICK)
	end

	-- One line per brief, and the counts, as the summary reads them.
	local counts: { [string]: number } = { accepted = 0, stopped = 0, waiting = 0, otherwise = 0 }
	runtime.print(`queue {name}: {bookFile}`)
	for _, entry in book.briefs do
		local item = byKey[keyOf(entry.brief)]
		local line: string
		local bucket = "otherwise"
		if item and item.state == "left" then
			line = `left to process {item.pid}`
		else
			local brief = summary.brief(entry, runs)
			line, bucket = brief.line, brief.bucket
		end
		counts[bucket] += 1
		runtime.print(`  {entry.target} {entry.id}: {line}`)
	end
	runtime.print(`{counts.accepted} accepted, {counts.stopped} stopped, {counts.waiting} waiting, {counts.otherwise} otherwise`)
	runtime.print(`for what each run cost and which flags went unanswered: lune run jig queue summary {name}`)

	-- The lock goes, unless an earlier runner's children still work: the next
	-- runner takes it over and leaves their runs to them.
	if next(lock.children) == nil then
		runtime.removeFile(lockFile)
	else
		save(lockFile, lock)
	end
	return 0
end

return table.freeze(queue)
