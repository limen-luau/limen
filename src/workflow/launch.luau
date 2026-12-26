--!strict
-- Starting a client for each agent node a run waits on, from a launcher: a
-- command template a pack or the person's layer declares as data. The client
-- is given one prompt, the same for every client: read `.limen/local/run/packet.md`
-- in its workspace (or run `limen work show` if it cannot) and follow it. It
-- works in the node's workspace, and the runner waits for it.
--
-- Whatever the client does, the runner closes the node once it exits, so the
-- node's checks judge what it left either way: a client that ran `limen work
-- done` said so, and one that did not is closed by the runner. A client still
-- running at its wall-time limit is stopped, recorded as timed out, and the
-- node stays open, so the run resumes from it. So does one whose client ends
-- in an error before taking a turn, as a client given a model it does not
-- know does: it never worked, so its checks do not judge the workspace.
--
-- The engine knows nothing of any client. A launcher names the program and
-- its arguments; `reader`, when set, names a process that reads each line of
-- the client's output into the events every harness reports.

local harness = require("@harness")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")

local runEvents = require("./events")
local resolve = require("./resolve")

local launch = {}

-- Where an attempt's packet lives inside its workspace.
launch.PACKET = workflow.PACKET

-- The prompt every client is given.
function launch.prompt(show: string): string
	return `Read {workflow.PACKET} in your workspace with your file reading tool, and do what it says.\n\nIf you cannot read that file, run this command instead:\n\n{show}\n`
end

-- What fills a launcher's placeholders.
export type Values = {
	prompt: string,
	workspace: string,
	run: string,
	model: string?,
	usd: number?,
	turns: number?,
	-- The node's wall time in seconds, for {seconds}, when it names one.
	seconds: number?,
	-- The commands the client may run, for {allow} and {allowJson}.
	allow: { string },
}

-- What a `*` in an allowed command matches for a client that matches by
-- regular expression: any run of characters that cannot end the command,
-- chain another, or substitute one into it, so an allowed command never
-- carries a second one along.
launch.ANYTHING = "[^;&|$(){}<>`@\\r\\n]*"

-- Delimiter pairs and line breaks named as a unit when both appear in a class.
local FORBID_PAIRS: { { open: string, close: string, name: string } } = {
	{ open = "(", close = ")", name = "parentheses" },
	{ open = "{", close = "}", name = "braces" },
	{ open = "<", close = ">", name = "angle brackets" },
	{ open = "[", close = "]", name = "square brackets" },
	{ open = "\r", close = "\n", name = "line breaks" },
}

-- Plain-word names for single characters a negated class like ANYTHING forbids.
local FORBID_NAMES: { [string]: string } = {
	[";"] = "semicolons",
	["&"] = "ampersands",
	["|"] = "pipes",
	["$"] = "dollar signs",
	["("] = "opening parentheses",
	[")"] = "closing parentheses",
	["{"] = "opening braces",
	["}"] = "closing braces",
	["<"] = "opening angle brackets",
	[">"] = "closing angle brackets",
	["["] = "opening square brackets",
	["]"] = "closing square brackets",
	["`"] = "backticks",
	["@"] = "at signs",
	["\r"] = "carriage returns",
	["\n"] = "newlines",
	["\t"] = "tabs",
	["!"] = "exclamation marks",
	["#"] = "hash signs",
	["%"] = "percent signs",
	["^"] = "carets",
	["*"] = "asterisks",
	["~"] = "tildes",
	["?"] = "question marks",
	["'"] = "single quotes",
	['"'] = "double quotes",
	[":"] = "colons",
	[","] = "commas",
	["."] = "periods",
	["-"] = "hyphens",
	["_"] = "underscores",
	["+"] = "plus signs",
	["="] = "equals signs",
}

-- The characters a negated class like ANYTHING forbids, named in plain words
-- so packet text derives directly from the class and cannot drift.
function launch.forbids(pattern: string?): { string }
	local class = pattern or launch.ANYTHING
	local tokens: { string } = {}
	local present: { [string]: boolean } = {}
	if string.sub(class, 1, 2) == "[^" then
		local index = 3
		while index <= #class do
			local ch = string.sub(class, index, index)
			if ch == "]" then
				break
			elseif ch == "\\" and index < #class then
				local nextCh = string.sub(class, index + 1, index + 1)
				local token = if nextCh == "r" then "\r" elseif nextCh == "n" then "\n" elseif nextCh == "t" then "\t" else nextCh
				table.insert(tokens, token)
				present[token] = true
				index += 2
			else
				table.insert(tokens, ch)
				present[ch] = true
				index += 1
			end
		end
	end
	local pairOf: { [string]: { open: string, close: string, name: string } } = {}
	for _, pair in FORBID_PAIRS do
		if present[pair.open] and present[pair.close] then
			pairOf[pair.open] = pair
			pairOf[pair.close] = pair
		end
	end
	local out: { string } = {}
	local emitted: { [string]: boolean } = {}
	for _, token in tokens do
		if not emitted[token] then
			local pair = pairOf[token]
			if pair then
				emitted[pair.open] = true
				emitted[pair.close] = true
				table.insert(out, pair.name)
			else
				emitted[token] = true
				table.insert(out, FORBID_NAMES[token] or `"{token}"`)
			end
		end
	end
	return out
end

-- A word of an allowed command that names a path: one with a slash in it.
local function isPath(word: string): boolean
	return string.find(word, "[/\\]") ~= nil
end

-- The words of one stretch of an allowed command, between its wildcards: each
-- run of spaces, each span in double quotes, each bare word, and each double
-- quote left open, whose span a wildcard holds.
type Token = { text: string, kind: string }

local function tokens(piece: string): { Token }
	local out: { Token } = {}
	local at = 1
	while at <= #piece do
		local space = string.match(piece, "^%s+", at)
		local char = string.sub(piece, at, at)
		if space then
			table.insert(out, { text = space, kind = "space" })
			at += #space
		elseif char == '"' then
			local close = string.find(piece, '"', at + 1, true)
			if close then
				table.insert(out, { text = string.sub(piece, at + 1, close - 1), kind = "quoted" })
				at = close + 1
			else
				table.insert(out, { text = '"', kind = "open" })
				at += 1
			end
		else
			local word = string.match(piece, '^[^%s"]+', at) :: string
			table.insert(out, { text = word, kind = "word" })
			at += #word
		end
	end
	return out
end

-- The stretches of an allowed command between its wildcards, each as tokens,
-- each token marked when a wildcard holds its end or its start.
local function stretches(command: string): { { { token: Token, wild: string? } } }
	local pieces = {}
	for piece in string.gmatch(command .. "*", "([^*]*)%*") do
		table.insert(pieces, piece)
	end
	local out = {}
	for index, piece in pieces do
		local found = tokens(piece)
		local marked = {}
		for at, token in found do
			local ends = at == #found and index < #pieces
			local starts = at == 1 and index > 1
			table.insert(marked, { token = token, wild = if ends and starts then "both" elseif ends then "end" elseif starts then "start" else nil })
		end
		table.insert(out, marked)
	end
	return out
end

-- An allowed command as a regular expression: its text literal, each `*`
-- standing for ANYTHING, and each "/" either separator when the launcher says
-- the client may turn them. A path it names matches bare, or in single or
-- double quotes, as a shell reads them alike; a path a wildcard ends or
-- begins may have a quote on its other side, as the wildcard holds the rest.
-- The double quotes it holds around anything else are optional, as a client
-- may drop them. A quote never widens what ANYTHING admits, so none chains a
-- command.
local function regexOf(command: string, slashes: boolean): string
	local function literal(text: string): string
		local escaped = string.gsub(text, "[%^%$%.%[%]%(%){}%*%+%?|\\]", "\\%0") :: string
		escaped = string.gsub(escaped, '"', '"?') :: string
		if slashes then
			escaped = string.gsub(escaped, "/", "[/\\\\]") :: string
		end
		return escaped
	end
	local parts = {}
	for _, stretch in stretches(command) do
		local out = {}
		for _, item in stretch do
			local token, wild = item.token, item.wild
			local path = (token.kind == "word" or token.kind == "quoted") and isPath(token.text)
			if token.kind == "space" then
				table.insert(out, token.text)
			elseif token.kind == "open" then
				table.insert(out, '"?')
			elseif not path then
				table.insert(out, literal(if token.kind == "quoted" then `"{token.text}"` else token.text))
			elseif token.kind == "word" and wild == "both" then
				table.insert(out, literal(token.text))
			elseif token.kind == "word" and wild == "end" then
				table.insert(out, `["']?{literal(token.text)}`)
			elseif token.kind == "word" and wild == "start" then
				table.insert(out, `{literal(token.text)}["']?`)
			else
				local bare = literal(token.text)
				table.insert(out, `("{bare}"|'{bare}'|{bare})`)
			end
		end
		table.insert(parts, table.concat(out))
	end
	return table.concat(parts, launch.ANYTHING)
end

-- An allowed command for a client that matches it as written: as given, and,
-- when it names a path, with every path it names in double quotes, and in
-- single quotes. A path a wildcard ends or begins is left as written.
local function quotings(command: string): { string }
	local forms = { command }
	local seen = { [command] = true }
	for _, mark in { '"', "'" } do
		local parts = {}
		for _, stretch in stretches(command) do
			local out = {}
			for _, item in stretch do
				local token = item.token
				if token.kind == "word" and isPath(token.text) and item.wild == nil then
					table.insert(out, `{mark}{token.text}{mark}`)
				elseif token.kind == "quoted" then
					local around = if isPath(token.text) then mark else '"'
					table.insert(out, `{around}{token.text}{around}`)
				else
					table.insert(out, token.text)
				end
			end
			table.insert(parts, table.concat(out))
		end
		local form = table.concat(parts, "*")
		if not seen[form] then
			seen[form] = true
			table.insert(forms, form)
		end
	end
	return forms
end

-- Compiles a whole-command matcher for `allow` using the same regular
-- expression rules stream launchers' settings use.
function launch.commandMatcher(allow: { string }, either: boolean?): (command: string) -> boolean
	local matchers: { (text: string) -> boolean } = {}
	local allowEither = either == true
	for _, command in allow do
		local pattern = `^(& )?{regexOf(command, allowEither)}$`
		local compiled = schema.regex.compile(pattern)
		if compiled then
			table.insert(matchers, compiled)
		end
	end
	return function(command: string): boolean
		for _, matcher in matchers do
			if matcher(command) then
				return true
			end
		end
		return false
	end
end

-- Each allowed command in each of the launcher's forms.
local function allowed(launcher: schema.Launcher, given: { string }): { string }
	local either = launcher.slashes == "either"
	local commands = {}
	for _, command in given do
		if launcher.matches == "regex" then
			table.insert(commands, regexOf(command, either))
		else
			for _, form in quotings(command) do
				table.insert(commands, form)
				local turned = string.gsub(form, "/", "\\") :: string
				if either and turned ~= form then
					table.insert(commands, turned)
				end
			end
		end
	end
	local out, seen = {}, {}
	for _, form in launcher.allow or { "{command}" } do
		for _, command in commands do
			local word = string.gsub(form, "{command}", function()
				return command
			end) :: string
			if not seen[word] then
				seen[word] = true
				table.insert(out, word)
			end
		end
	end
	return out
end

local function fill(text: string, values: { [string]: string? }): string?
	local missing = false
	local filled = string.gsub(text, "{([%a]+)}", function(name: string): string
		local value = values[name]
		if value == nil then
			missing = true
			return `\{{name}\}`
		end
		return value
	end)
	return if missing then nil else filled
end

-- A launcher's program and arguments, its placeholders filled, its hardening
-- after the command unless `bare`, when its `unhardened` arguments stand in
-- its place; and what it reads on its standard input. A group of words is left
-- out whole when any placeholder in it has no value. {allow} is a word for
-- each allowed command in each form; {allowJson} is the same list as a JSON
-- array, for a client that takes its rules inside one argument.
function launch.argv(launcher: schema.Launcher, values: Values, bare: boolean?): (string, { string }, string?)
	local text: { [string]: string? } = {
		prompt = values.prompt,
		workspace = values.workspace,
		run = values.run,
		model = values.model,
		usd = if values.usd then string.format("%.2f", values.usd) else nil,
		turns = if values.turns then tostring(values.turns) else nil,
		seconds = if values.seconds then tostring(math.ceil(values.seconds)) else nil,
		allowJson = runtime.jsonEncode(runtime.jsonArray(allowed(launcher, values.allow))),
	}
	local words: { string } = {}
	local function add(arg: schema.LauncherArg)
		if typeof(arg) == "table" then
			local group = {}
			for _, item in arg do
				local filled = fill(item, text)
				if filled == nil then
					return
				end
				table.insert(group, filled)
			end
			table.move(group, 1, #group, #words + 1, words)
		elseif arg == "{allow}" then
			for _, word in allowed(launcher, values.allow) do
				table.insert(words, word)
			end
		else
			local filled = fill(arg, text)
			if filled ~= nil then
				table.insert(words, filled)
			end
		end
	end
	for _, arg in launcher.command do
		add(arg)
	end
	for _, arg in (if bare then launcher.unhardened else launcher.hardening) or {} do
		add(arg)
	end
	local program = table.remove(words, 1) :: string
	local stdin = if launcher.stdin then fill(launcher.stdin, text) else nil
	return program, words, stdin
end

-- Whether a launcher hands the client its own time limit, through {seconds}.
local function timesItself(launcher: schema.Launcher): boolean
	for _, list in { launcher.command, launcher.hardening or {}, launcher.unhardened or {} } do
		for _, arg in list do
			for _, word in if typeof(arg) == "table" then arg else { arg } do
				if string.find(word, "{seconds}", 1, true) then
					return true
				end
			end
		end
	end
	return false
end

-- Whether a launcher is capped: its command fills a {usd} placeholder, so its
-- client is told a dollar limit and stops there.
function launch.capped(launcher: schema.Launcher): boolean
	for _, arg in launcher.command do
		for _, word in if typeof(arg) == "table" then arg else { arg } do
			if string.find(word, "{usd}", 1, true) then
				return true
			end
		end
	end
	return false
end

-- How long the runner waits past a client's own time limit before it stops
-- the client itself, so a client that stops at its limit reports doing so.
launch.GRACE = 30

-- Seconds to wait after an agent runs `limen work done` for its client to exit
-- before stopping the client and judging what it left.
launch.DONE_GRACE = harness.ACP_DONE_GRACE

-- Seconds to wait before trying an interrupted session again, at most twice,
-- the second wait longer than the first.
launch.RETRY_WAITS = table.freeze({ 5, 15 })

-- The ISO 8601 UTC timestamp `waitSeconds` from now, for a client's reported
-- quota reset.
local function resetAt(waitSeconds: number): string
	return os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(runtime.now() + waitSeconds)) :: string
end

-- Reads `{workspace}/.limen/local/run/done.json` when it matches `attempt`.
local function readDoneWord(workspace: string?, attempt: number): (boolean, string?)
	if not workspace or workspace == "" then
		return false, nil
	end
	local word = `{workspace}/.limen/local/run/done.json`
	if not runtime.isFile(word) then
		return false, nil
	end
	local ok, given = pcall(runtime.jsonDecode, runtime.readFile(word))
	if not ok or typeof(given) ~= "table" then
		return false, nil
	end
	local tbl = given :: { [string]: unknown }
	if tbl.attempt ~= attempt then
		return false, nil
	end
	local note = if typeof(tbl.note) == "string" then tbl.note else nil
	return true, note
end

-- How long a client may run: its node's budget in seconds, else a minute a
-- turn with two at least, else an hour.
function launch.limit(budget: { usd: number, turns: number?, seconds: number? }?): number
	if budget and budget.seconds then
		return budget.seconds
	end
	if budget and budget.turns then
		return math.max(120, budget.turns * 60)
	end
	return 3600
end

-- The model a launcher's client is asked for, nil for its own default, and
-- why. Resolution order: resume `given`, then the run's `model` input (for
-- the launcher that started the run), then the target's `models` entry for
-- the launcher, then none (the client's default).
function launch.model(run: workflow.Run, launcher: schema.Launcher, given: string?, target: schema.Target?): (string?, string)
	if typeof(given) == "string" and given ~= "" then
		return given, `given with the resume, for {launcher.id}`
	end
	local input = run.inputs.model
	local targetModel = if target and target.models then target.models[launcher.id] else nil
	if typeof(input) == "string" and input ~= "" then
		local started = run.harness and run.harness.id
		if started == launcher.id then
			return input, `the run's model input, for {launcher.id}, which the run was started with`
		end
		if targetModel then
			return targetModel,
				`target {(target :: schema.Target).id}'s models entry for {launcher.id} (the run's model input {input} is for {started or "no launcher"})`
		end
		return nil,
			`the run's model input {input} is for {started or "no launcher"}, which the run was started with, not {launcher.id}, so the client uses its default`
	end
	if targetModel then
		return targetModel, `target {(target :: schema.Target).id}'s models entry for {launcher.id}`
	end
	return nil, "the run names no model, so the client uses its default"
end

-- Merges consecutive `text` events emitted from one transcript line.
local function mergeTexts(found: { harness.Event }): { harness.Event }
	local out: { harness.Event } = {}
	for _, event in found do
		local prev = out[#out]
		if event.kind == "text" and prev and prev.kind == "text" then
			prev.text ..= event.text
		else
			table.insert(out, if event.kind == "text" then { kind = "text", text = event.text } :: harness.Event else event)
		end
	end
	return out
end

-- Formats one reader event as a session-event record with `at`, `seq`, and
-- JSON-array markers on list fields so empty lists encode as `[]`.
local function sessionEventRecord(event: harness.Event, at: string, seq: number): { [string]: any }
	local raw = event :: any
	local record: { [string]: any } = table.clone(raw)
	record.at = at
	record.seq = seq
	if raw.kind == "init" and typeof(raw.init) == "table" then
		local initCopy = table.clone(raw.init)
		for _, field in { "tools", "skills", "commands", "plugins", "builtins", "agents" } do
			if typeof(initCopy[field]) == "table" then
				initCopy[field] = runtime.jsonArray(initCopy[field])
			end
		end
		if typeof(initCopy.mcpServers) == "table" then
			initCopy.mcpServers = runtime.jsonArray(initCopy.mcpServers)
		end
		record.init = initCopy
	elseif raw.kind == "call" and typeof(raw.paths) == "table" then
		record.paths = runtime.jsonArray(raw.paths)
	elseif raw.kind == "plan" and typeof(raw.entries) == "table" then
		record.entries = runtime.jsonArray(raw.entries)
	elseif raw.kind == "permission" and typeof(raw.paths) == "table" then
		record.paths = runtime.jsonArray(raw.paths)
	elseif raw.kind == "done" then
		if typeof(raw.refusedCommands) == "table" then
			record.refusedCommands = runtime.jsonArray(raw.refusedCommands)
		end
		if typeof(raw.refusedPaths) == "table" then
			record.refusedPaths = runtime.jsonArray(raw.refusedPaths)
		end
	end
	return record
end

local function targetOf(view: workflow.View): schema.Target?
	local targetFile = schema.locate.forRun(view.run, view.checkpoint.state, nil, view.run.inputs)
	if not targetFile or not runtime.isFile(targetFile) then
		return nil
	end
	local loaded = schema.load.target(targetFile)
	return loaded
end

export type Options = {
	dir: string,
	launcher: schema.Launcher,
	-- The model to ask the launcher's client for, given with the resume.
	model: string?,
	-- Leaves the launcher's hardening off.
	bare: boolean?,
	-- Maximum seconds to wait for a reader process to answer one line.
	readerTimeout: number?,
	-- Maximum seconds to wait for a report plug to finish after the session ends.
	reportTimeout: number?,
	-- Maximum seconds to wait for ACP initialize and session/new.
	acpStartupTimeout: number?,
	-- Grace seconds after ACP session/cancel before stopping the process.
	acpCancelGrace: number?,
	-- Grace seconds after `limen work done` before stopping a client that has not exited.
	doneGrace: number?,
	-- Environment lookup for expanding `{home}` in a report plug; defaults to `runtime.env`.
	env: ((name: string) -> string?)?,
	-- Seconds to wait before each retry of an interrupted session; defaults
	-- to launch.RETRY_WAITS.
	retryWaits: { number }?,
	implementations: workflow.Implementations,
	log: ((string) -> ())?,
}

-- One client, started for the attempt the run waits on, until it exits or
-- its time runs out; its session recorded with the attempt. Nil and why when
-- its transcript would replace another's.
local function work(options: Options, view: workflow.View, retryWait: number?): (workflow.ClientSession?, string?)
	local say = options.log or function(_line: string) end
	local cp, launcher = view.checkpoint, options.launcher
	local working = cp.working :: workflow.Working
	local awaiting = view.awaiting :: workflow.Awaiting
	local packet = runtime.jsonDecode(runtime.readFile(`{options.dir}/{(working.packet :: any).data}`)) :: any
	local declared: workflow.Node? = nil
	for _, node in view.run.workflow.nodes do
		if node.id == working.node then
			declared = node
		end
	end
	local node = resolve.node(declared, working.state or cp.state, view.run.inputs)
	local budget = if typeof(node.budget) == "table" then node.budget else nil
	-- A capped launcher given less than the node's whole budget, through
	-- openNext's ceiling check, is held to the dollars it was given.
	local usd = budget and budget.usd
	for _, entry in working.given or {} do
		if entry.attempt == working.attempt then
			usd = entry.usd
		end
	end

	local allow = {}
	for _, command in packet.commands or {} do
		table.insert(allow, command)
	end
	for _, command in { packet.show, packet.done, `{packet.done} *` } do
		table.insert(allow, command)
	end
	if packet.files then
		-- What the role may read, all of it or under one folder.
		table.insert(allow, packet.files)
		table.insert(allow, `{packet.files} *`)
	end
	if packet.notesFor then
		table.insert(allow, (string.gsub(packet.notesFor, "<path>", "*")))
	end
	if packet.remove then
		table.insert(allow, `{packet.remove} *`)
	end
	local workspace = awaiting.workspace or packet.workspace
	local model, modelWhy = launch.model(view.run, launcher, options.model, targetOf(view))
	local promptText = launch.prompt(packet.show)
	local program, args, stdin = launch.argv(launcher, {
		prompt = promptText,
		workspace = workspace,
		run = options.dir,
		model = model,
		usd = usd,
		turns = budget and budget.turns,
		seconds = budget and budget.seconds,
		allow = allow,
	}, options.bare)

	local isAcp = launcher.protocol == "acp"
	local sessions = `{options.dir}/sessions`
	if not runtime.isDir(sessions) then
		runtime.makeDir(sessions)
	end
	local count = 1
	for _, session in working.sessions do
		if session.attempt == working.attempt then
			count += 1
		end
	end
	local transcript = string.format("sessions/%s-%d-%d.txt", working.node, working.attempt, count)
	local transcriptPath = `{options.dir}/{transcript}`
	if runtime.isFile(transcriptPath) then
		return nil, `{transcriptPath} already exists, and an attempt never replaces another's files`
	end
	local eventsFile: string? = if launcher.reader or isAcp then string.format("sessions/%s-%d-%d.events.jsonl", working.node, working.attempt, count) else nil
	local eventsPath: string? = if eventsFile then `{options.dir}/{eventsFile}` else nil
	if eventsPath and runtime.isFile(eventsPath) then
		return nil, `{eventsPath} already exists, and an attempt never replaces another's files`
	end
	-- The commands the packet named, whose paths the system gave the client.
	local named = { packet.show, packet.done }
	for _, command in { packet.notesFor, packet.files } do
		table.insert(named, command)
	end
	if packet.remove then
		table.insert(named, packet.remove)
	end
	for _, command in packet.commands or {} do
		table.insert(named, command)
	end
	local doneGrace = options.doneGrace or launcher.doneGrace or launch.DONE_GRACE
	local function hasDoneWord(): boolean
		local ok = readDoneWord(workspace, working.attempt)
		return ok
	end
	local limit = launch.limit(budget)
	if isAcp then
		runtime.writeFile(
			transcriptPath,
			runtime.jsonEncode({ launcher = launcher.id, bare = options.bare == true, program = program, args = runtime.jsonArray(args), workspace = workspace })
				.. "\n"
		)
		runtime.writeFile(eventsPath :: string, "")
		workflow.launch(options.dir, { launcher = launcher.id, attempt = working.attempt, transcript = transcript, model = model }, say)
		say(`  {working.node}: attempt {working.attempt}, {launcher.id}{if options.bare then " without its hardening" else ""}, for at most {limit} seconds`)
		say(`  {working.node}: model {model or "the client's default"}: {modelWhy}`)
		local acpResult = harness.runAcp({
			program = program,
			args = args,
			workspace = workspace,
			env = packet.env,
			prompt = promptText,
			transcriptPath = transcriptPath,
			eventsPath = eventsPath :: string,
			timestamp = runEvents.timestamp,
			limit = limit,
			startupTimeout = options.acpStartupTimeout,
			cancelGrace = options.acpCancelGrace,
			doneGrace = doneGrace,
			doneCheck = hasDoneWord,
			model = model,
			bare = options.bare,
			matchCommand = launch.commandMatcher(allow, launcher.slashes == "either"),
		})
		local reported: harness.Reported? = nil
		local reportError: string? = nil
		if launcher.report then
			local foundReport, err = harness.runReport(launcher.report, acpResult.events, {
				name = launcher.id,
				timeout = options.reportTimeout,
				env = options.env,
			})
			if err then
				reportError = err
				say(`  {working.node}: report failed: {err}`)
			elseif foundReport and foundReport.models and #foundReport.models > 0 then
				reported = { models = foundReport.models } :: harness.Reported
			end
		end
		local session: workflow.ClientSession = {
			launcher = launcher.id,
			attempt = working.attempt,
			workspace = workspace,
			commands = named,
			transcript = transcript,
			cost = if launcher.spend then acpResult.cost else nil,
			free = if launcher.spend == false then true else nil,
			turns = acpResult.turns,
			init = acpResult.init,
			events = acpResult.events,
			output = acpResult.output,
			seconds = acpResult.seconds,
			ok = acpResult.ok,
			reason = acpResult.reason,
			timedOut = acpResult.timedOut,
			exhausted = acpResult.exhausted,
			unstarted = acpResult.unstarted,
			interrupted = acpResult.interrupted,
			refused = acpResult.refused,
			refusedCommands = acpResult.refusedCommands,
			refusedPaths = acpResult.refusedPaths,
			wait = if acpResult.interrupted then retryWait else nil,
			model = model,
			modelWhy = modelWhy,
			reported = reported,
			reportError = reportError,
		}
		workflow.client(options.dir, session, say)
		return session, nil
	end
	local reader: harness.Reader? = nil
	if launcher.reader then
		local opened, openErr = harness.openReader(launcher.reader, {
			name = `{launcher.id} ({table.concat(launcher.reader, " ")})`,
			timeout = options.readerTimeout,
		})
		if not opened then
			return nil, openErr
		end
		reader = opened
	end

	runtime.writeFile(
		transcriptPath,
		runtime.jsonEncode({ launcher = launcher.id, bare = options.bare == true, program = program, args = runtime.jsonArray(args), workspace = workspace })
			.. "\n"
	)
	if eventsPath then
		runtime.writeFile(eventsPath, "")
	end
	workflow.launch(options.dir, { launcher = launcher.id, attempt = working.attempt, transcript = transcript, model = model }, say)
	-- A client told its own limit is given time to stop at it and say so.
	local deadline = if budget and budget.seconds and timesItself(launcher) then limit + launch.GRACE else limit
	say(`  {working.node}: attempt {working.attempt}, {launcher.id}{if options.bare then " without its hardening" else ""}, for at most {limit} seconds`)
	say(`  {working.node}: model {model or "the client's default"}: {modelWhy}`)
	local began = os.clock()
	local child = runtime.spawn(program, args, { cwd = workspace, env = packet.env })
	if stdin then
		child:write(stdin)
	end
	child:closeStdin()
	local ended, timedOut, stoppedAfterDone = false, false, false
	local cancel = runtime.after(deadline, function()
		if not ended then
			timedOut = true
			child:kill()
		end
	end)
	local cancelDoneWatch = harness.watchDone(hasDoneWord, doneGrace, function(): boolean
		return ended
	end, function()
		stoppedAfterDone = true
		pcall(child.kill, child)
	end)
	local wroteLine = false
	local events: { harness.Event } = {}
	local eventSeq = 0
	local init: harness.Init? = nil
	local done: any = nil
	local readerFailed: string? = nil
	-- The latest cumulative token count an assistant event reported, kept so a
	-- client stopped before it reports a cost still has its spend estimated.
	local tokens: number? = nil
	local loopOk, loopErr = pcall(function(activeReader: harness.Reader?)
		while true do
			local line = child:readLine()
			if line == nil then
				break
			end
			wroteLine = true
			runtime.appendFile(transcriptPath, line .. "\n")
			if activeReader then
				local found, readErr = activeReader:read(line)
				if readErr then
					readerFailed = readErr
					break
				end
				local rawFound = found :: { harness.Event }
				local merged = mergeTexts(rawFound)
				local targetEventsPath = eventsPath
				if targetEventsPath and #merged > 0 then
					local now = runEvents.timestamp()
					local chunk: { string } = {}
					for _, event in merged do
						eventSeq += 1
						table.insert(chunk, runtime.jsonEncode(sessionEventRecord(event, now, eventSeq)) .. "\n")
					end
					runtime.appendFile(targetEventsPath, table.concat(chunk))
				end
				for _, event in rawFound do
					table.insert(events, event)
					if event.kind == "init" then
						init = event.init
					elseif event.kind == "done" then
						done = event
					elseif event.kind == "usage" and typeof((event :: any).used) == "number" then
						tokens = (event :: any).used
					end
				end
				-- A client that has reported its result may not exit by itself.
				if done then
					break
				end
			end
		end
	end, reader)
	ended = true
	cancel()
	cancelDoneWatch()
	if reader then
		reader:close()
	end
	if not loopOk then
		pcall(child.kill, child)
		pcall(child.wait, child)
		error(loopErr, 0)
	end
	local clientDoneNow = stoppedAfterDone or hasDoneWord()
	local waited = false
	local cancelExit: (() -> ())? = nil
	if done or readerFailed or stoppedAfterDone then
		-- Stopped, but not gone until it exits: on Windows a process holds its
		-- working directory, so the workspace cannot be removed before this.
		pcall(child.kill, child)
	elseif clientDoneNow then
		cancelExit = runtime.after(doneGrace, function()
			if not waited then
				pcall(child.kill, child)
			end
		end)
	end
	local status = child:wait()
	waited = true
	if cancelExit then
		cancelExit()
	end
	local seconds = os.clock() - began
	if not wroteLine then
		runtime.appendFile(transcriptPath, "\n")
	end
	local clientDone = stoppedAfterDone or hasDoneWord()
	local reason: string? = nil
	-- A client that stopped itself at the limit it was given timed out too.
	timedOut = not stoppedAfterDone and (timedOut or (done ~= nil and done.timedOut == true))
	-- A client whose only output said its account's quota was reached.
	local quotaSeconds = if done and typeof(done.quota) == "number" then done.quota :: number else nil
	-- A session whose reader marked it interrupted, whose only output said its
	-- quota was reached, or whose client exited without its reader reporting a
	-- done event, counts as interrupted, unless its agent already ran `limen
	-- work done`.
	local interrupted = not timedOut
		and not clientDone
		and readerFailed == nil
		and ((done ~= nil and (done.interrupted == true or quotaSeconds ~= nil)) or (reader ~= nil and done == nil))
	if stoppedAfterDone then
		say(`  {working.node}: client did not exit within {doneGrace}s of limen work done; stopping it and judging`)
	end
	if readerFailed then
		reason = readerFailed
	elseif timedOut then
		reason = `timed out after {limit} seconds`
	elseif interrupted then
		if done ~= nil then
			reason = done.reason or "interrupted"
		elseif not status.ok then
			reason = `exited with {status.code} without reporting a result`
		else
			reason = "exited without reporting a result"
		end
	elseif clientDone and not done then
		reason = nil
	elseif done and not done.ok then
		reason = done.reason
	elseif not done and not status.ok then
		reason = `exited with {status.code}`
	end
	local reported: harness.Reported? = nil
	local reportError: string? = nil
	if launcher.report then
		local foundReport, err = harness.runReport(launcher.report, events, {
			name = launcher.id,
			timeout = options.reportTimeout,
			env = options.env,
		})
		if err then
			reportError = err
			say(`  {working.node}: report failed: {err}`)
		elseif foundReport and foundReport.models and #foundReport.models > 0 then
			reported = { models = foundReport.models } :: harness.Reported
		end
	end
	local sessionCost = if launcher.spend and done then done.cost else nil
	-- A client stopped before it reported a cost still has what it spent: its
	-- tokens so far, estimated rather than lost as "not reported" or $0.
	local costEstimated = launcher.spend and stoppedAfterDone and sessionCost == nil and tokens ~= nil
	local quota = if quotaSeconds then { resets = resetAt(quotaSeconds), wait = quotaSeconds } else nil
	local session: workflow.ClientSession = {
		launcher = launcher.id,
		attempt = working.attempt,
		workspace = workspace,
		commands = named,
		transcript = transcript,
		cost = sessionCost,
		tokens = if costEstimated then tokens else nil,
		costEstimated = if costEstimated then true else nil,
		free = if launcher.spend == false then true else nil,
		turns = if done then done.turns else nil,
		init = init,
		events = if reader then events else nil,
		output = if done then done.output else nil,
		seconds = seconds,
		ok = not timedOut and not interrupted and readerFailed == nil and (if done then done.ok elseif clientDone then true else status.ok),
		reason = reason,
		timedOut = if timedOut then true else nil,
		exhausted = if done and done.exhausted then true else nil,
		unstarted = if done and done.unstarted and not timedOut and not interrupted and not clientDone then true else nil,
		interrupted = if interrupted then true else nil,
		refused = if done and done.refused and not timedOut and not interrupted and not done.exhausted and not done.unstarted then true else nil,
		refusedCommands = if done and typeof(done.refusedCommands) == "table" and #done.refusedCommands > 0 then done.refusedCommands else nil,
		refusedPaths = if done and typeof(done.refusedPaths) == "table" and #done.refusedPaths > 0 then done.refusedPaths else nil,
		quota = quota,
		wait = if interrupted and not quota then retryWait else nil,
		model = model,
		modelWhy = modelWhy,
		reported = reported,
		reportError = reportError,
	}
	workflow.client(options.dir, session, say)
	if readerFailed then
		say(`  {working.node}: {readerFailed}`)
		return nil, readerFailed
	end
	return session, nil
end

export type Outcome = {
	view: workflow.View,
	-- The node whose client was stopped at its wall-time limit, when one was.
	timedOut: string?,
	-- The node whose client ended in an error before taking a turn, when one did.
	unstarted: string?,
	-- The node whose client was interrupted on every try, when one was.
	interrupted: string?,
	-- The node left open because its client's quota reset would pass its
	-- remaining time, and when it resets.
	quota: { node: string, resets: string }?,
}

-- Starts a client for each agent node the run waits on, in turn, closing
-- each node once its client exits, until the run ends, waits on a person, or
-- a client runs out of time.
function launch.drive(options: Options): (Outcome?, string?)
	local say = options.log or function(_line: string) end
	if runtime.lacks.spawn then
		-- A client that cannot be stopped at its wall time is never started.
		return nil, `{runtime.name} cannot stop a client it starts ({runtime.lacks.spawn}), so it launches none: run limen run --launcher on Lune, or work the run through limen work`
	end
	local function writeReport(current: workflow.View)
		local render = options.implementations.report[current.run.workflow.report or ""] or workflow.render
		runtime.writeFile(`{options.dir}/report.md`, render(current))
	end
	local waits = options.retryWaits or launch.RETRY_WAITS
	local interrupts = 0
	local lastAttemptKey: string? = nil
	while true do
		local view = workflow.read(options.dir)
		local cp = view.checkpoint
		if cp.status ~= "awaiting" or not view.awaiting or view.awaiting.kind ~= "agent" or not (cp.working and cp.working.opened) then
			return { view = view }, nil
		end
		local working = cp.working :: workflow.Working
		local attemptKey = `{working.node}#{working.attempt}`
		if attemptKey ~= lastAttemptKey then
			lastAttemptKey = attemptKey
			interrupts = 0
		end
		local nextWait: number? = if interrupts < #waits then waits[interrupts + 1] else nil
		local session, refused = work(options, view, nextWait)
		if not session then
			return nil, refused
		end
		if session.timedOut then
			say(`  {working.node}: the client was stopped: {session.reason}`)
			return { view = workflow.read(options.dir), timedOut = working.node }, nil
		end
		if session.unstarted then
			-- It never worked, so nothing it left is judged, and no next attempt
			-- opens: the node waits on this one, for a person to resume it.
			say(`  {working.node}: the client ended before taking a turn: {session.reason or "it gave no reason"}`)
			return { view = workflow.read(options.dir), unstarted = working.node }, nil
		end
		if session.quota then
			-- A client out of quota did no work, so nothing is judged and no
			-- attempt is spent: wait for it to reset, bounded by the node's
			-- remaining time, then retry the same attempt.
			local declared: workflow.Node? = nil
			for _, candidate in view.run.workflow.nodes do
				if candidate.id == working.node then
					declared = candidate
				end
			end
			local resolved = resolve.node(declared, view.checkpoint.state, view.run.inputs)
			local budget = if typeof(resolved.budget) == "table" then resolved.budget else nil
			local remaining = if budget and budget.seconds then budget.seconds - (os.time() - working.began) else nil
			runEvents.append(options.dir, view.run.id, {
				kind = "client.quota",
				node = working.node,
				attempt = working.attempt,
				launcher = options.launcher.id,
				resets = session.quota.resets,
				wait = session.quota.wait,
			}, { say = say })
			if session.workspace then
				local stale = `{session.workspace}/.limen/local/run/done.json`
				if runtime.isFile(stale) then
					runtime.removeFile(stale)
				end
			end
			local after = workflow.read(options.dir)
			writeReport(after)
			if remaining ~= nil and session.quota.wait > remaining then
				say(`  {working.node}: quota reached; resets {session.quota.resets}, past the node's remaining time; leaving the node open`)
				return { view = after, quota = { node = working.node, resets = session.quota.resets } }, nil
			end
			say(`  {working.node}: quota reached; waiting {session.quota.wait}s for it to reset ({session.quota.resets})`)
			if session.quota.wait > 0 then
				runtime.sleep(session.quota.wait)
			end
			continue
		end
		if session.interrupted then
			-- Nothing an interrupted session left is judged, and no attempt is spent.
			if session.workspace then
				local stale = `{session.workspace}/.limen/local/run/done.json`
				if runtime.isFile(stale) then
					runtime.removeFile(stale)
				end
			end
			local after = workflow.read(options.dir)
			writeReport(after)
			if nextWait ~= nil then
				interrupts += 1
				say(`  {working.node}: session interrupted ({session.reason or "no reason"}); waiting {nextWait}s before retry {interrupts} of {#waits}`)
				if nextWait > 0 then
					runtime.sleep(nextWait)
				end
				continue
			end
			say(`  {working.node}: session interrupted ({session.reason or "no reason"}); leaving the node open after {#waits} retry(ies)`)
			return { view = after, interrupted = working.node }, nil
		end
		-- The client's word that it is done, when it gave it.
		local closing: workflow.Closing = { by = "runner" }
		local clientDone, doneNote = readDoneWord(session.workspace, working.attempt)
		if clientDone then
			closing = { by = "client", note = doneNote }
		end
		local resumed, problem = workflow.resume({
			dir = options.dir,
			closing = closing,
			spend = options.launcher.spend,
			capped = launch.capped(options.launcher),
			implementations = options.implementations,
			log = say,
		})
		if not resumed then
			return nil, problem
		end
	end
end

return table.freeze(launch)
