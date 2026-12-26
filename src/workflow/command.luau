--!strict
-- `limen run` and `limen work`. Kept apart from limen so a test can drive the same
-- commands with its own registry. Each returns the exit code.
--
-- `limen run` starts a workflow, resumes one, stops one where it waits, shows a
-- run, or sets two runs side by side: 0 when a run finished or waits on a
-- person or a client, 1 when it stopped or a client ran out of time, 2 when
-- the command was refused. With `--launcher`, it starts a client for each
-- agent node the run reaches and waits for it. A resume without one drives
-- the run on the launcher it last ran, as the run recorded it, saying so;
-- `--launcher none` waits for a client instead.
--
-- `limen work` is how any client works a run, through a shell: it prints plain
-- text meant to be read by an agent, and the same for every client. `start`
-- creates a run from a brief and prints its first packet; `show` prints the
-- packet the run waits on again; `done` closes that node, judges it, and says
-- what comes next; `resume` continues a run that waits on a person or
-- stopped mid-way.

local runtime = require("@runtime")
local schema = require("@schema")

local workflow = require("@workflow")
local launch = require("./launch")

local command = {}

export type Options = {
	-- Where run directories go; root/runs by default.
	runs: string?,
	-- The file of a workflow named by id, given the run's inputs as written,
	-- in place of workflows/<id>.json: an override a target's pack holds.
	resolve: ((name: string, inputs: { [string]: string }) -> string?)?,
	-- The launcher of an id, for a run with these inputs (and recorded pins on
	-- resume), from the layers of its target's pack; or nil and why.
	launcher: ((id: string, inputs: { [string]: any }, pins: { [string]: any }?) -> (schema.Launcher?, string?, schema.FileOrigin?))?,
	-- The workflow a brief names.
	workflowOf: ((brief: string) -> string?)?,
	-- The directory `limen work` was run from, for a client that names no run.
	cwd: string?,
	-- The framework's own checkout, whose commit a recheck records; `root`
	-- when absent.
	framework: string?,
	-- The process, other than this one, that a queue started to work the run
	-- of an id in a runs folder and that still lives, and the queue's name.
	held: ((runs: string, id: string) -> (number?, string?))?,
}

command.USAGE = {
	"lune run limen run <workflow> [--input <name>=<value>]... [--policy interactive | chained] [--launcher <id> [--bare]]",
	"lune run limen run --resume <id> [--answer <option> [--to <node>]] [--note <text>] [--launcher <id> | none] [--bare] [--input model=<name>]",
	"lune run limen run --resume <id> --stop [--note <why>]",
	"lune run limen run --resume <id> --recheck <node> --note <why> [--launcher <id> | none] [--bare]",
	"lune run limen run --resume <id> --retry <node> --note <why> [--launcher <id> | none] [--bare] [--input model=<name>]",
	"lune run limen run show <id>",
	"lune run limen run diff <id> <id>",
}

command.WORK_USAGE = {
	"lune run limen work start <brief> [--input <name>=<value>]... [--policy interactive | chained]",
	"lune run limen work show [<run>]",
	"lune run limen work done [<run>] [--note <text>]",
	"lune run limen work files <run> [<folder>]",
	"lune run limen work remove <run> <path>...",
	"lune run limen work resume <run> [--answer <option> [--note <text>]]",
}

local VALUES = { input = true, policy = true, resume = true, answer = true, note = true, launcher = true, recheck = true, retry = true, to = true, ["pid-file"] = true }
local FLAGS = { bare = true, stop = true }

-- A path as given, made absolute against the working directory, so a run
-- resumed from anywhere finds what it named.
local function absolute(path: string): string
	local normalized = string.gsub(path, "\\", "/") :: string
	if string.match(normalized, "^%a:") or string.match(normalized, "^/") then
		return normalized
	end
	local parts = {}
	for part in string.gmatch(`{(string.gsub(runtime.cwd(), "\\", "/"))}/{normalized}`, "[^/]+") do
		if part == ".." then
			table.remove(parts)
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	local joined = table.concat(parts, "/")
	return if string.match(joined, "^%a:") then joined else `/{joined}`
end

-- Who asks for something of a run: git's name for them in this repository,
-- else the name they logged in with.
local function asker(root: string): string
	local named = runtime.run("git", { "-C", root, "config", "user.name" })
	local name = if named.ok then string.match(named.stdout, "^%s*(.-)%s*$") else nil
	if name and name ~= "" then
		return name
	end
	return runtime.env("USERNAME") or runtime.env("USER") or "a person"
end

-- The commit of this repository the run's code is at, marked when its
-- tracked files differ from it.
local function commitOf(root: string): string
	local head = runtime.run("git", { "-C", root, "rev-parse", "HEAD" })
	if not head.ok then
		return "unknown"
	end
	local dirty = runtime.run("git", { "-C", root, "status", "--porcelain", "--untracked-files=no" })
	local sha = string.match(head.stdout, "%x+") or "unknown"
	return if dirty.ok and string.match(dirty.stdout, "%S") then `{sha} with changes` else sha
end

-- The launcher whose client last worked an attempt of the run, as the run
-- recorded it: one still marked as working the open attempt, else the last
-- session a launcher started, on the open node or in any visit before it.
-- Nil for a run no launcher ever worked.
function command.lastLauncher(view: workflow.View): string?
	local working = view.checkpoint.working
	if working and working.launched then
		return working.launched.launcher
	end
	local function last(sessions: { any }?): string?
		local list = sessions or {}
		for index = #list, 1, -1 do
			local named = list[index].launcher
			if typeof(named) == "string" then
				return named
			end
		end
		return nil
	end
	local found = if working then last(working.sessions) else nil
	if found then
		return found
	end
	for index = #view.records, 1, -1 do
		local details: any = view.records[index].details
		found = if typeof(details) == "table" then last(details.sessions) else nil
		if found then
			return found
		end
	end
	return nil
end

local function refuse(message: string): number
	runtime.eprint(message)
	return 2
end

-- Positional arguments, each `--name value`, every `--input`, and each flag;
-- or why the arguments are refused.
local function parse(args: { string }, flags: { [string]: boolean }): ({ string }, { [string]: string }, { { string } }, string?)
	local positional: { string }, named: { [string]: string }, inputs: { { string } } = {}, {}, {}
	local index = 1
	while index <= #args do
		local name = string.match(args[index], "^%-%-(.+)$")
		if name and flags[name] then
			named[name] = "true"
			index += 1
		elseif name then
			local value = args[index + 1]
			if not VALUES[name] or value == nil then
				return positional, named, inputs, `--{name} is not an option, or has no value`
			end
			if name == "input" then
				local key, given = string.match(value, "^([^=]+)=(.*)$")
				if not key then
					return positional, named, inputs, `--input {value} is not name=value`
				end
				table.insert(inputs, { key :: string, given :: string })
			else
				named[name] = value
			end
			index += 2
		else
			table.insert(positional, args[index])
			index += 1
		end
	end
	return positional, named, inputs, nil
end

-- What a launcher pins about the client it starts, for nodes that check what
-- a client reads from above its directory.
local function pinsOf(launcher: schema.Launcher, origin: schema.FileOrigin?): any
	local home = runtime.env("USERPROFILE") or runtime.env("HOME")
	local config = launcher.config
	if config and string.sub(config, 1, 1) == "~" and home then
		config = string.gsub(home, "\\", "/") .. string.sub(config, 2)
	end
	return {
		id = launcher.id,
		pack = if origin then origin.pack else nil,
		packVersion = if origin then origin.version else nil,
		file = if origin then origin.file else nil,
		sha256 = if origin then origin.sha256 else nil,
		source = if origin then origin.source else nil,
		commit = if origin then origin.commit else nil,
		upward = launcher.upward or {},
		userConfig = config,
		fileTools = {},
	}
end

-- The command a client runs to see the packet again, as a run's packet names it.
local function showOf(view: workflow.View): string?
	local working = view.checkpoint.working
	if not working or not working.packet then
		return nil
	end
	local data = runtime.jsonDecode(runtime.readFile(`{view.dir}/{working.packet.data}`)) :: any
	return data.show
end

-- What the run waits on, or how it ended, for a person running `limen run`.
local function finish(view: workflow.View, timedOut: string?, unstarted: string?, interrupted: string?, quota: { node: string, resets: string }?): number
	local cp, id = view.checkpoint, view.run.id
	if cp.status == "awaiting" and view.awaiting then
		local awaiting = view.awaiting
		if awaiting.kind == "agent" then
			if timedOut then
				runtime.print(`{timedOut}: its client was stopped at its wall-time limit, and the run waits on it again`)
			end
			if unstarted then
				runtime.print(`{unstarted}: its client ended before taking a turn, so nothing was judged, and the run waits on the same attempt`)
			end
			if interrupted then
				runtime.print(`{interrupted}: its client was interrupted on every try, so nothing was judged, and the run waits on the same attempt`)
			end
			if quota then
				runtime.print(`{quota.node}: its client's quota resets {quota.resets}, past the node's remaining time, so nothing was judged, and the run waits on the same attempt`)
			end
			runtime.print(`awaiting {awaiting.node}: attempt {awaiting.attempt} waits for a client, working in {awaiting.workspace}`)
			runtime.print(`a client starts with the prompt: {launch.prompt(showOf(view) or "")}`)
			runtime.print(`or launch one:  lune run limen run --resume {id} --launcher <id>`)
			return if timedOut or unstarted or interrupted or quota then 1 else 0
		end
		runtime.print(`awaiting {awaiting.node}: {awaiting.question}`)
		runtime.print(`answers: {table.concat(awaiting.options :: { string }, ", ")}`)
		runtime.print(`resume:  lune run limen run --resume {id} --answer <answer>`)
		return 0
	end
	local ended = if cp.stopped then `stopped at {cp.stopped.at}{if cp.stopped.reason == "failed" then "" else ": " .. cp.stopped.reason}` else cp.status
	runtime.print(string.format("%s; report: %s/report.md; cost $%.4f", ended, view.dir, cp.cost))
	return if cp.status == "finished" then 0 else 1
end

function command.run(args: { string }, root: string, implementations: workflow.Implementations, options: Options?): number
	local runs = (options and options.runs) or `{root}/runs`
	local positional, named, inputs, problem = parse(args, FLAGS)
	if problem then
		return refuse(`limen run: {problem}`)
	end
	local none = named.launcher == "none"
	if named.bare and (none or (not named.launcher and not named.resume)) then
		return refuse("limen run: --bare leaves a launcher's hardening off, so it goes with --launcher")
	end
	if named.launcher and not none and runtime.lacks.spawn then
		return refuse(`limen run: {runtime.name} cannot stop a client it starts ({runtime.lacks.spawn}), so it launches none: run limen run --launcher on Lune, or work the run through limen work`)
	end
	if named["pid-file"] then
		-- For a runner that started this process and watches whether it lives.
		runtime.writeFile(named["pid-file"], `{runtime.pid() or "unknown"}\n`)
	end

	local function dirOf(id: string): string?
		local dir = if runtime.isDir(id) then id else `{runs}/{id}`
		return if runtime.isFile(`{dir}/run.json`) then dir else nil
	end
	local function launcherFor(id: string?, given: { [string]: any }, pins: { [string]: any }?): (schema.Launcher?, string?, schema.FileOrigin?)
		if not id or id == "none" then
			return nil, nil, nil
		end
		local find = options and options.launcher
		if not find then
			return nil, "no launchers are known here", nil
		end
		local launcher, why, origin = find(id :: string, given, pins)
		if not launcher then
			return nil, why or `no launcher is called {id}`, nil
		end
		return launcher, nil, origin
	end
	-- The run driven on with a launcher, when one was named.
	local function carry(view: workflow.View, launcher: schema.Launcher?, model: string?): number
		if not launcher then
			return finish(view)
		end
		local outcome, failed = launch.drive({
			dir = view.dir,
			launcher = launcher,
			model = model,
			bare = named.bare == "true",
			implementations = implementations,
			log = runtime.print,
		})
		if not outcome then
			return refuse(failed :: string)
		end
		return finish(outcome.view, outcome.timedOut, outcome.unstarted, outcome.interrupted, outcome.quota)
	end

	if positional[1] == "show" and #positional == 2 then
		local dir = dirOf(positional[2])
		if not dir then
			return refuse(`no run {positional[2]} in {runs}`)
		end
		runtime.print(workflow.render(workflow.read(dir)))
		return 0
	elseif positional[1] == "diff" and #positional == 3 then
		local a, b = dirOf(positional[2]), dirOf(positional[3])
		if not a or not b then
			return refuse(`no run {if a then positional[3] else positional[2]} in {runs}`)
		end
		local text = workflow.diff(workflow.read(a), workflow.read(b))
		runtime.print(text)
		return 0
	elseif named.resume and #positional == 0 then
		local dir = dirOf(named.resume :: string)
		if not dir then
			return refuse(`no run {named.resume} in {runs}`)
		end
		local before = workflow.read(dir)
		-- With no launcher named, the one the run last ran, unless the resume
		-- only stops it.
		local id: string? = named.launcher
		local guessed: string? = nil
		if id == nil and not named.stop and not workflow.stopsAtClient(before, named.answer) then
			guessed = command.lastLauncher(before)
			if guessed and runtime.lacks.spawn then
				runtime.print(`the run last ran launcher {guessed}, which {runtime.name} cannot start ({runtime.lacks.spawn}), so it waits for a client`)
				guessed = nil
			end
			if guessed then
				local pid: number?, queueName: string? = nil, nil
				if options and options.held then
					-- The runs folder the run is in, however it was named.
					local folder = string.match((string.gsub(dir, "\\", "/")), "^(.*)/[^/]+/*$") or runs
					pid, queueName = options.held(folder, before.run.id)
				end
				if pid then
					return refuse(`limen run: process {pid}, which queue {queueName or "unknown"} started, still works run {before.run.id}, so no second client is started: resume it once that process ends, or give --launcher none`)
				end
			end
			id = guessed
		end
		if named.bare and not (id and id ~= "none") then
			return refuse("limen run: --bare leaves a launcher's hardening off, so it goes with a launcher: --launcher, or the one the run last ran")
		end
		-- A resume takes one input: the model for its launcher, which the run's
		-- own model input may not suit.
		local model: string? = nil
		local declared: { [string]: string } = before.run.workflow.inputs or {}
		for _, pair in inputs do
			if pair[1] ~= "model" then
				return refuse(`limen run: a resume takes no input but model, for its launcher; {pair[1]} was given`)
			elseif model ~= nil then
				return refuse("limen run: --input model is given twice")
			elseif not id or id == "none" then
				return refuse("limen run: --input model names the model for a launcher's client, so it goes with --launcher")
			elseif not declared.model then
				return refuse(`limen run: {before.run.workflow.id} takes no input called model`)
			end
			model = pair[2]
		end
		local launcher, why = launcherFor(id, before.run.inputs, before.run.pins)
		if id and id ~= "none" and not launcher then
			local given = if guessed then `; it is the launcher the run last ran: name another with --launcher, or give --launcher none to wait for a client` else ""
			return refuse((why :: string) .. given)
		end
		if guessed then
			runtime.print(`resuming on launcher {guessed}, the one run {before.run.id} last ran; --launcher none waits for a client instead`)
		end
		if before.checkpoint.working and before.checkpoint.working.launched then
			-- Whoever launched the client before is gone; record its interrupted session.
			local launched = before.checkpoint.working.launched
			workflow.client(dir, {
				launcher = launched.launcher,
				attempt = launched.attempt,
				workspace = before.awaiting and before.awaiting.workspace,
				transcript = launched.transcript,
				model = launched.model,
				seconds = 0,
				ok = false,
				interrupted = true,
				reason = "previous runner ended before the session finished",
			})
		end
		if named.stop and named.launcher and not none then
			return refuse("limen run: --stop ends the run, so no launcher goes with it")
		end
		if named.recheck and named.stop then
			return refuse("limen run: --recheck judges a node again and --stop ends the run; give one")
		end
		if named.retry ~= nil and (named.stop ~= nil or named.recheck ~= nil or named.answer ~= nil) then
			return refuse("limen run: --retry tries a node again from the question the run waits at, so it goes with no --stop, --recheck or --answer")
		end
		if named.to ~= nil and named.answer == nil then
			return refuse("limen run: --to says where a send-back answer sends the run, so it goes with --answer")
		end
		local framework = (options and options.framework) or root
		local view, refused = workflow.resume({
			dir = dir,
			answer = (named :: any).answer,
			note = if named.recheck or named.retry or named.stop then nil else named.note,
			reason = if named.stop then named.note else nil,
			by = if named.answer or (named.note and not named.recheck and not named.retry and not named.stop) then asker(root) else nil,
			to = (named :: any).to,
			stop = named.stop == "true",
			recheck = if named.recheck then { node = named.recheck, note = named.note or "", by = asker(root), commit = commitOf(framework) } else nil,
			retry = if named.retry then { node = named.retry, note = named.note or "", by = asker(root), commit = commitOf(framework) } else nil,
			spend = if launcher then launcher.spend else nil,
			capped = if launcher then launch.capped(launcher) else nil,
			implementations = implementations,
			log = runtime.print,
		})
		if not view then
			return refuse(refused :: string)
		end
		local latest = view.records[#view.records]
		if named.recheck and latest and latest.recheck and latest.status == "failed" then
			runtime.print(`{latest.id} still fails; the run stays where it was`)
			return 1
		end
		return carry(view, launcher, model)
	elseif #positional == 1 and not named.resume and not named.answer and not named.note and not named.stop then
		local file = positional[1]
		local given: { [string]: string } = {}
		for _, pair in inputs do
			given[pair[1]] = given[pair[1]] or pair[2]
		end
		if not runtime.isFile(file) then
			local resolved = options and options.resolve and options.resolve(positional[1], given)
			file = resolved or `{root}/workflows/{positional[1]}.json`
		end
		local wf, issues = workflow.load(file, implementations, root)
		if not wf then
			return refuse(table.concat(issues, "\n"))
		end
		local values: { [string]: any } = {}
		for _, pair in inputs do
			local kind = (wf.inputs or {})[pair[1]] or ""
			if string.match(kind, "^list") then
				values[pair[1]] = values[pair[1]] or {}
				table.insert(values[pair[1]], pair[2])
			elseif values[pair[1]] ~= nil then
				return refuse(`limen run: --input {pair[1]} is given twice`)
			elseif string.match(kind, "^path") then
				values[pair[1]] = absolute(pair[2])
			else
				values[pair[1]] = pair[2]
			end
		end
		local launcher, why, launcherOrigin = launcherFor(named.launcher, values)
		if named.launcher and not none and not launcher then
			return refuse(why :: string)
		end
		local createOptions: workflow.CreateOptions = {
			file = file,
			root = root,
			runs = runs,
			inputs = values,
			policy = named.policy :: any,
			client = if launcher then pinsOf(launcher, launcherOrigin) else nil,
			implementations = implementations,
		}
		local ok, created = pcall(workflow.create, createOptions)
		if not ok then
			return refuse(tostring(created))
		end
		local view = created :: workflow.View
		runtime.print(`run {view.run.id}: {view.run.name}, {view.run.policy}`)
		local resumed, refused = workflow.resume({
			dir = view.dir,
			spend = if launcher then launcher.spend else nil,
			capped = if launcher then launch.capped(launcher) else nil,
			implementations = implementations,
			log = runtime.print,
		})
		if not resumed then
			return refuse(refused :: string)
		end
		return carry(resumed, launcher)
	end
	return refuse("usage: " .. table.concat(command.USAGE, "\n       "))
end

-- `path`, `/`-separated and lowercase, for comparing directories.
local function key(path: string): string
	return string.lower((string.gsub(string.gsub(path, "\\", "/"), "/+$", "")))
end

-- What a run waits on or how it ended, as an agent reads it. `closed`, the
-- node the client just closed, decides whether a packet that follows is for
-- the same client: a retry of that node is, and any other node is not.
local function next_(view: workflow.View, implementations: workflow.Implementations, closed: string?): (string, number)
	local cp, awaiting = view.checkpoint, view.awaiting
	if cp.status == "awaiting" and awaiting and awaiting.kind == "agent" then
		local text, problem = workflow.packet(view.dir, implementations)
		if not text then
			return `The run waits on {awaiting.node}, and its packet cannot be shown: {problem}`, 1
		end
		if closed == nil then
			return text :: string, 0
		end
		local working = cp.working :: workflow.Working
		if closed == awaiting.node then
			local lines = { `{closed} was not accepted, so it opens again as attempt {awaiting.attempt}:`, "" }
			for _, item in working.feedback do
				table.insert(lines, `- {item}`)
			end
			table.insert(lines, "")
			table.insert(lines, "Its packet follows. Work it as before, then finish it again.")
			table.insert(lines, "")
			return table.concat(lines, "\n") .. "\n" .. (text :: string), 0
		end
		return table.concat({
			`{closed} is closed. Stop here: the next part, {awaiting.node}, is for a client of its own, which starts fresh.`,
			"",
			`It starts in {awaiting.workspace}, with the prompt:`,
			"",
			launch.prompt(showOf(view) or ""),
		}, "\n"), 0
	elseif cp.status == "awaiting" and awaiting then
		local done = if closed then `{closed} is closed. ` else ""
		return table.concat({
			`{done}The run waits on a person, at {awaiting.node}: {awaiting.question}`,
			`The answers are {table.concat(awaiting.options :: { string }, ", ")}. Stop here: answering is for a person.`,
		}, "\n") .. "\n", 0
	end
	local done = if closed then `{closed} is closed. ` else ""
	local ended = if cp.stopped then `stopped at {cp.stopped.at}{if cp.stopped.reason == "failed" then "" else ": " .. cp.stopped.reason}` else "finished"
	return `{done}The run {ended}. Its report is {view.dir}/report.md. Stop here.\n`, if cp.status == "finished" then 0 else 1
end

function command.work(args: { string }, root: string, implementations: workflow.Implementations, options: Options?): number
	local runs = (options and options.runs) or `{root}/runs`
	local positional, named, inputs, problem = parse(args, {})
	if problem then
		return refuse(`limen work: {problem}`)
	end
	local verb = positional[1]

	local function dirOf(id: string): string?
		local dir = if runtime.isDir(id) then id else `{runs}/{id}`
		return if runtime.isFile(`{dir}/run.json`) then dir else nil
	end
	-- The run a client named, else the one whose waiting workspace holds the
	-- directory it runs in, else the only run waiting on a client.
	local function find(given: string?): (string?, string?)
		if given then
			local dir = dirOf(given)
			return dir, if dir then nil else `no run {given} in {runs}`
		end
		local here = key((options and options.cwd) or runtime.cwd())
		local waiting: { string } = {}
		for _, id in if runtime.isDir(runs) then runtime.listDir(runs) else {} do
			local file = `{runs}/{id}/awaiting.json`
			if runtime.isFile(file) then
				local awaiting = runtime.jsonDecode(runtime.readFile(file)) :: any
				if awaiting.kind == "agent" then
					local at = key(awaiting.workspace or "")
					if at ~= "" and (here == at or string.sub(here, 1, #at + 1) == at .. "/") then
						return `{runs}/{id}`, nil
					end
					table.insert(waiting, id)
				end
			end
		end
		if #waiting == 1 then
			return `{runs}/{waiting[1]}`, nil
		end
		return nil, if #waiting == 0 then `no run in {runs} waits on a client` else `{#waiting} runs wait on a client; name one: {table.concat(waiting, ", ")}`
	end
	local function say(text: string, code: number): number
		runtime.print((string.gsub(text, "\n+$", "")))
		return code
	end
	local quiet = function(_line: string) end

	if verb == "start" and #positional == 2 and not named.answer and not named.note then
		local brief = positional[2]
		if not runtime.isFile(brief) then
			return refuse(`limen work start: {brief} is not a file`)
		end
		brief = absolute(brief)
		local name = options and options.workflowOf and options.workflowOf(brief)
		if not name then
			return refuse(`limen work start: {brief} names no workflow`)
		end
		local values: { [string]: any } = { brief = brief }
		for _, pair in inputs do
			if values[pair[1]] ~= nil then
				return refuse(`limen work start: --input {pair[1]} is given twice`)
			end
			values[pair[1]] = pair[2]
		end
		local resolved: string? = options and options.resolve and options.resolve(name, values)
		local createOptions: workflow.CreateOptions = {
			file = resolved or `{root}/workflows/{name}.json`,
			root = root,
			runs = runs,
			inputs = values,
			policy = named.policy :: any,
			implementations = implementations,
		}
		local ok, created = pcall(workflow.create, createOptions)
		if not ok then
			return refuse(tostring(created))
		end
		local view, refused = workflow.resume({ dir = (created :: workflow.View).dir, implementations = implementations, log = quiet })
		if not view then
			return refuse(refused :: string)
		end
		return say(next_(view, implementations, nil))
	elseif verb == "show" and #positional <= 2 then
		local dir, missing = find(positional[2])
		if not dir then
			return refuse(missing :: string)
		end
		return say(next_(workflow.read(dir), implementations, nil))
	elseif verb == "files" and (#positional == 2 or #positional == 3) and not named.answer and not named.note then
		local dir, missing = find(positional[2])
		if not dir then
			return refuse(missing :: string)
		end
		local folder = positional[3]
		local found, why = workflow.files(dir, implementations, folder)
		if not found then
			return refuse(why :: string)
		end
		if #found == 0 then
			local where = if folder then "under " .. folder else "in your workspace"
			return say(`No file you may read is {where}.`, 0)
		end
		return say(table.concat(found, string.char(10)), 0)
	elseif verb == "done" and #positional <= 2 and not named.answer then
		local dir, missing = find(positional[2])
		if not dir then
			return refuse(missing :: string)
		end
		local view = workflow.read(dir)
		local working = view.checkpoint.working
		if not (working and working.opened and view.awaiting and view.awaiting.kind == "agent") then
			return refuse(`the run is {view.checkpoint.status}, and no agent node waits for a client`)
		end
		local issues = workflow.ready(dir, implementations)
		if #issues > 0 then
			local lines = { `Refused: {working.node} is not done.`, "" }
			for _, issue in issues do
				table.insert(lines, `- {issue}`)
			end
			table.insert(lines, "")
			table.insert(lines, "Fix that, then finish it again.")
			runtime.print(table.concat(lines, "\n"))
			return 2
		end
		if working.launched then
			-- The client's launcher closes the node once the client exits, with
			-- what it reports of the session; this keeps the client's word.
			local word = `{view.awaiting.workspace}/.limen/local/run/done.json`
			runtime.writeFile(word, runtime.jsonEncode({ attempt = working.attempt, note = named.note }) .. "\n")
			return say(`Your part of {working.node} is done: it is judged once you exit. Stop here.`, 0)
		end
		local closed = working.node
		local resumed, refused = workflow.resume({ dir = dir, closing = { by = "client", note = named.note }, implementations = implementations, log = quiet })
		if not resumed then
			return refuse(refused :: string)
		end
		return say(next_(resumed, implementations, closed))
	elseif verb == "remove" and #positional >= 3 and not named.answer and not named.note then
		-- A client's file tools may write but not delete, and a hardened one
		-- runs no command of its own choosing, so deleting goes through here.
		-- Only a writing node's open attempt may delete, only inside its
		-- workspace; whether the role owns what it deleted is the ownership
		-- check's to judge, as it is for a file the client edits.
		local dir, missing = find(positional[2])
		if not dir then
			return refuse(missing :: string)
		end
		local view = workflow.read(dir)
		local working = view.checkpoint.working
		if not (working and working.opened and view.awaiting and view.awaiting.kind == "agent") then
			return refuse(`the run is {view.checkpoint.status}, and no agent node waits for a client`)
		end
		local packetFile = `{dir}/packets/{working.node}-{working.attempt}.json`
		local packet = if runtime.isFile(packetFile) then runtime.jsonDecode(runtime.readFile(packetFile)) :: any else nil
		if not (packet and packet.profile == "write") then
			return refuse(`{working.node} may not change files, so it may not remove them`)
		end
		local workspace = string.gsub(view.awaiting.workspace :: string, "\\", "/")
		local removed: { string } = {}
		for index = 3, #positional do
			local path = (string.gsub(positional[index], "\\", "/"))
			path = (string.gsub(string.gsub(path, "^%./", ""), "/$", ""))
			local first = string.match(path, "^[^/]+") or ""
			if path == "" or path == "." or string.find(path, "^/") or string.find(path, "^%a:") then
				return refuse(`{positional[index]}: give a path relative to your workspace`)
			end
			if string.find("/" .. path .. "/", "/%.%./") then
				return refuse(`{positional[index]}: a path may not leave your workspace`)
			end
			if first == ".git" or first == ".limen" then
				return refuse(`{positional[index]}: {first} is not yours to remove`)
			end
			local full = `{workspace}/{path}`
			if runtime.isFile(full) then
				runtime.removeFile(full)
			elseif runtime.isDir(full) then
				runtime.removeDir(full)
			else
				return refuse(`{positional[index]}: nothing is there to remove`)
			end
			table.insert(removed, path)
		end
		return say(`Removed {table.concat(removed, ", ")}.`, 0)
	elseif verb == "resume" and #positional == 2 then
		local dir = dirOf(positional[2])
		if not dir then
			return refuse(`no run {positional[2]} in {runs}`)
		end
		local before = workflow.read(dir)
		if before.checkpoint.working and before.checkpoint.working.launched then
			local launched = before.checkpoint.working.launched
			workflow.client(dir, {
				launcher = launched.launcher,
				attempt = launched.attempt,
				workspace = before.awaiting and before.awaiting.workspace,
				transcript = launched.transcript,
				model = launched.model,
				seconds = 0,
				ok = false,
				interrupted = true,
				reason = "previous runner ended before the session finished",
			})
		end
		local view, refused = workflow.resume({
			dir = dir,
			answer = named.answer,
			note = named.note,
			by = if named.answer or named.note then asker(root) else nil,
			implementations = implementations,
			log = quiet,
		})
		if not view then
			return refuse(refused :: string)
		end
		return say(next_(view, implementations, nil))
	end
	return refuse("usage: " .. table.concat(command.WORK_USAGE, "\n       "))
end

return table.freeze(command)
