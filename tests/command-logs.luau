--!strict
-- Full command output logs: every command run for a gate, preflight, setup,
-- standing check or seated check writes its complete stdout and stderr as
-- received to `runs/<id>/logs/<node>-<attempt>-<n>.log` with command line and
-- exit code at the top, named in node details, failed summaries, and reports,
-- while keeping existing short excerpts and never committing logs to worktrees.
--
-- Run from tests/run or tests/only command-logs.

local commandLogs = require("@workflow/logs")
local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local FIXTURE_SEAT = `{ROOT}/tests/fixtures/seats/packs/settings-gate`

local function write(path: string, contents: unknown)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(runtime :: any, parent)
	end
	local text = if typeof(contents) == "string" then contents else runtime.jsonEncode(contents) .. "\n"
	runtime.writeFile(path, text)
end

local function visit(view: workflow.View, id: string): workflow.NodeRecord?
	local found = nil
	for _, entry in view.records do
		if entry.id == id then
			found = entry
		end
	end
	return found
end

local function countMatches(text: string, pattern: string): number
	local count = 0
	for _ in string.gmatch(text, pattern) do
		count += 1
	end
	return count
end

local function briefText(doneBlocks: { string }): string
	return table.concat({
		"---",
		"id: say-hello",
		"target: example",
		"role: engineer",
		"base: main",
		"workflow: sprint",
		'budget: { "usd": 1, "turns": 20 }',
		'allow: ["lune run build.luau"]',
		"---",
		"",
		"# Say hello to the world",
		"",
		"## Read",
		"",
		"`src/hello.txt`.",
		"",
		"## Scope",
		"",
		'Change `src/hello.txt` so it reads "hello, world".',
		"",
		"## Deferred",
		"",
		"Everything in `docs/`.",
		"",
		"## Traps",
		"",
		"None.",
		"",
		"## Done when",
		"",
		table.concat(doneBlocks, "\n\n"),
		"",
		"## Flag",
		"",
		"Nothing.",
		"",
	}, "\n")
end

local function installSeatPack(rootDir: string, packId: string)
	local dest = `{rootDir}/packs/{packId}`
	fixtures.copyTree(FIXTURE_SEAT, dest)
	local manifest = runtime.jsonDecode(runtime.readFile(`{dest}/pack.json`)) :: { [string]: any }
	manifest.id = packId
	write(`{dest}/pack.json`, manifest)
	if not runtime.isFile(`{rootDir}/.luaurc`) then
		write(`{rootDir}/.luaurc`, { aliases = { runtime = `{ROOT}/src/runtime` } })
	end
end

local function cleanupView(view: workflow.View, base: string)
	local tree = view.checkpoint.state.worktree
	if tree then
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
	pcall(workspace.remove, runtime, base)
end

local EMIT_5000 = table.concat({
	"local out = table.create(5000)",
	"for i = 1, 5000 do",
	'\tif i == 5 then',
	'\t\tout[i] = "line-0005 FAIL early_test_name_0005"',
	"\telse",
	'\t\tout[i] = string.format("line-%04d output payload", i)',
	"\tend",
	"end",
	'print(table.concat(out, "\\n"))',
}, "\n") .. "\n"

return function(report: Report)
	local impl = shared.registry()
	local emitCmd = `"{runtime.executable}" run src/emit5000.luau; exit 3`

	-- 1. Sprint-shaped workflow: Done when command prints 5000 lines and fails.
	do
		local f = fixtures.new(nil)
		write(`{f.repo}/src/emit5000.luau`, EMIT_5000)
		fixtures.git(f.repo, { "add", "src/emit5000.luau" })
		fixtures.git(f.repo, { "commit", "-q", "-m", "test: add 5000-line emitter" })
		runtime.writeFile(f.brief, briefText({ "```sh fail-to-pass\n" .. emitCmd .. "\n```" }))

		local wfFile = `{f.base}/sprint-5000.json`
		write(wfFile, {
			extends = fixtures.SPRINT,
			remove = { "setup", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
			patch = {
				worktree = { next = "preflight" },
				implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
				commit = { next = "review" },
			},
		})

		local started = shared.start(f, "chained", wfFile, impl)
		local view = shared.drive(started.dir, "good", impl)
		local cmdNode = visit(view, "commands")
		local cmdDetails: any = if cmdNode then cmdNode.details else nil
		local cmdEntry = if cmdDetails and typeof(cmdDetails.commands) == "table" then cmdDetails.commands[1] else nil
		local logRel = if cmdEntry then cmdEntry.log else nil
		local logFull = if typeof(logRel) == "string" then `{view.dir}/{logRel}` else ""
		local logText = if logFull ~= "" and runtime.isFile(logFull) then runtime.readFile(logFull) else ""
		local lineCount = countMatches(logText, "line%-%d%d%d%d")
		local reportText = if runtime.isFile(`{view.dir}/report.md`) then runtime.readFile(`{view.dir}/report.md`) else ""
		local recordPath = (view.run.pins or {} :: any).record
		local recordText = if typeof(recordPath) == "string" and runtime.isFile(recordPath) then runtime.readFile(recordPath) else ""
		local wt = view.checkpoint.state.worktree
		local wtStatus = if wt then fixtures.git(wt.dir, { "status", "--short" }).stdout else ""

		report(
			cmdNode ~= nil
				and cmdNode.status == "failed"
				and logRel == "logs/commands-1-1.log"
				and runtime.isFile(logFull)
				and string.find(logText, `command: {emitCmd}\nexit: 3\n`, 1, true) == 1
				and lineCount == 5000
				and string.find(logText, "line-0001 output payload", 1, true) ~= nil
				and string.find(logText, "line-0005 FAIL early_test_name_0005", 1, true) ~= nil
				and string.find(logText, "line-5000 output payload", 1, true) ~= nil,
			"a failing 5000-line Done when command writes all 5000 lines, command line, and exit code to runs/<id>/logs/commands-1-1.log",
			`log={tostring(logRel)}, exists={tostring(logFull ~= "" and runtime.isFile(logFull))}, lines={lineCount}`
		)
		report(
			cmdEntry ~= nil
				and typeof(cmdEntry.output) == "string"
				and #cmdEntry.output <= 2000
				and string.find(cmdEntry.output, "line-5000 output payload", 1, true) ~= nil
				and string.find(cmdEntry.output, "line-0001", 1, true) == nil
				and cmdNode ~= nil
				and string.find(cmdNode.summary, "logs/commands-1-1.log", 1, true) ~= nil
				and string.find(reportText, "logs/commands-1-1.log", 1, true) ~= nil
				and string.find(recordText, "logs/commands-1-1.log", 1, true) ~= nil
				and string.find(wtStatus, ".log", 1, true) == nil,
			"the short excerpt stays bounded, node details, summary, report.md, and record.md name the log, and logs stay outside the worktree",
			`excerptLen={if cmdEntry and cmdEntry.output then #cmdEntry.output else -1}, inSummary={cmdNode ~= nil and string.find(cmdNode.summary, "logs/commands-1-1.log", 1, true) ~= nil}, inReport={string.find(reportText, "logs/commands-1-1.log", 1, true) ~= nil}, inRecord={string.find(recordText, "logs/commands-1-1.log", 1, true) ~= nil}`
		)

		local preNode = visit(view, "preflight")
		local preEntry = if preNode and typeof(preNode.details) == "table" and typeof((preNode.details :: any).commands) == "table"
			then (preNode.details :: any).commands[1]
			else nil
		local preLogRel = if preEntry then preEntry.log else nil
		local preLogFull = if typeof(preLogRel) == "string" then `{view.dir}/{preLogRel}` else ""
		local preLogText = if preLogFull ~= "" and runtime.isFile(preLogFull) then runtime.readFile(preLogFull) else ""
		report(
			preLogRel == "logs/preflight-1-1.log"
				and countMatches(preLogText, "line%-%d%d%d%d") == 5000
				and string.find(preLogText, "exit: 3\n", 1, true) ~= nil,
			"preflight also writes the complete 5000-line output and exit code to runs/<id>/logs/preflight-1-1.log",
			`preLog={tostring(preLogRel)}, lines={countMatches(preLogText, "line%-%d%d%d%d")}`
		)

		cleanupView(view, f.base)
	end

	-- 2. Preflight failure with 5000 lines stops the run and names the log in details, summary, and report.
	do
		local f = fixtures.new(nil)
		write(`{f.repo}/src/emit5000.luau`, EMIT_5000)
		fixtures.git(f.repo, { "add", "src/emit5000.luau" })
		fixtures.git(f.repo, { "commit", "-q", "-m", "test: add 5000-line emitter" })
		local preCmd = `"{runtime.executable}" run src/emit5000.luau; exit 7`
		runtime.writeFile(f.brief, briefText({ "```sh\n" .. preCmd .. "\n```" }))

		local wfFile = `{f.base}/sprint-preflight.json`
		write(wfFile, {
			extends = fixtures.SPRINT,
			remove = { "setup", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
			patch = {
				worktree = { next = "preflight" },
				implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
				commit = { next = "review" },
			},
		})

		local view = shared.start(f, "chained", wfFile, impl)
		local preNode = visit(view, "preflight")
		local preEntry = if preNode and typeof(preNode.details) == "table" and typeof((preNode.details :: any).commands) == "table"
			then (preNode.details :: any).commands[1]
			else nil
		local logRel = if preEntry then preEntry.log else nil
		local logText = if typeof(logRel) == "string" and runtime.isFile(`{view.dir}/{logRel}`) then runtime.readFile(`{view.dir}/{logRel}`) else ""
		local reportText = if runtime.isFile(`{view.dir}/report.md`) then runtime.readFile(`{view.dir}/report.md`) else ""
		local recordPath = (view.run.pins or {} :: any).record
		local recordText = if typeof(recordPath) == "string" and runtime.isFile(recordPath) then runtime.readFile(recordPath) else ""

		report(
			view.checkpoint.status == "stopped"
				and preNode ~= nil
				and preNode.status == "failed"
				and logRel == "logs/preflight-1-1.log"
				and string.find(logText, "exit: 7\n", 1, true) ~= nil
				and string.find(logText, "line-0005 FAIL early_test_name_0005", 1, true) ~= nil
				and countMatches(logText, "line%-%d%d%d%d") == 5000
				and string.find(preNode.summary, "logs/preflight-1-1.log", 1, true) ~= nil
				and string.find(reportText, "logs/preflight-1-1.log", 1, true) ~= nil
				and string.find(recordText, "logs/preflight-1-1.log", 1, true) ~= nil,
			"a failing 5000-line preflight command keeps all 5000 lines in logs/preflight-1-1.log and names it in details, summary, report.md, and record.md",
			`status={view.checkpoint.status}, log={tostring(logRel)}, lines={countMatches(logText, "line%-%d%d%d%d")}`
		)

		cleanupView(view, f.base)
	end

	-- 3. Standing check, seated check, and external command-list gate each write a log named in details and report.
	do
		local f = fixtures.new(nil, {
			checks = {
				{ id = "standing-fail", cwd = ".", run = { "sh", "-c", "echo standing-out; echo standing-err >&2; exit 4" } },
			},
		})
		installSeatPack(f.root, "settings-gate")
		local targetPath = `{f.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["limen/settings-gate"] = {
				version = "0.1.0",
				settings = {
					fail = true,
					summary = "seated policy failed",
					findings = { "seated detail line" },
				},
			},
		}
		write(targetPath, targetData)

		local plugScript = `{f.base}/fail-plug.luau`
		write(plugScript, 'print("plug summary line")\nprint("plug finding line")\nerror("plug abort")\n')
		local wfFile = `{f.base}/sprint-all-checks.json`
		write(wfFile, {
			extends = fixtures.SPRINT,
			remove = { "setup", "preflight", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
			patch = {
				worktree = { next = "implement" },
				implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
				commit = { next = "review" },
			},
		})

		local started = shared.start(f, "chained", wfFile, impl)
		local view = shared.drive(started.dir, "good", impl)
		local cmdNode = visit(view, "commands")
		local details: any = if cmdNode then cmdNode.details else {}
		local standing = if typeof(details.checks) == "table" then details.checks[1] else nil
		local seated = if typeof(details.seated) == "table" then details.seated[1] else nil
		local standingLog = if standing and typeof(standing.log) == "string" then runtime.readFile(`{view.dir}/{standing.log}`) else ""
		local seatedLog = if seated and typeof(seated.log) == "string" then runtime.readFile(`{view.dir}/{seated.log}`) else ""
		local reportText = if runtime.isFile(`{view.dir}/report.md`) then runtime.readFile(`{view.dir}/report.md`) else ""

		report(
			standing ~= nil
				and typeof(standing.log) == "string"
				and string.find(standingLog, "exit: 4\n", 1, true) ~= nil
				and string.find(standingLog, "standing-out", 1, true) ~= nil
				and string.find(standingLog, "standing-err", 1, true) ~= nil
				and string.find(reportText, standing.log, 1, true) ~= nil,
			"a failing standing check writes stdout, stderr, and exit code to its log and names it in details and report.md",
			`standingLog={tostring(standing and standing.log)}`
		)
		report(
			seated ~= nil
				and typeof(seated.log) == "string"
				and string.find(seatedLog, "exit: 1\n", 1, true) ~= nil
				and string.find(seatedLog, "seated policy failed", 1, true) ~= nil
				and string.find(seatedLog, "seated detail line", 1, true) ~= nil
				and string.find(reportText, seated.log, 1, true) ~= nil,
			"a failing seated check writes its full output and exit code to its log and names it in details and report.md",
			`seatedLog={tostring(seated and seated.log)}`
		)

		-- External command-list gate writes a log named in details and report.md.
		local plugWf = `{f.base}/plug-only.json`
		write(plugWf, {
			id = "plug-log",
			version = "0.1.0",
			start = "custom-gate",
			nodes = {
				{ id = "custom-gate", kind = "gate", run = { runtime.executable, "run", plugScript, "{snapshot}" } },
			},
		})
		local emptyImpl = workflow.implementations()
		local plugCreated = workflow.create({
			file = plugWf,
			root = ROOT,
			runs = `{f.base}/runs`,
			inputs = {},
			implementations = emptyImpl,
		})
		local plugView = workflow.resume({ dir = plugCreated.dir, implementations = emptyImpl }) :: workflow.View
		local plugNode = visit(plugView, "custom-gate")
		local plugLogRel = if plugNode and typeof(plugNode.details) == "table" then (plugNode.details :: any).log else nil
		local plugLogText = if typeof(plugLogRel) == "string" and runtime.isFile(`{plugView.dir}/{plugLogRel}`)
			then runtime.readFile(`{plugView.dir}/{plugLogRel}`)
			else ""
		local plugReport = if runtime.isFile(`{plugView.dir}/report.md`) then runtime.readFile(`{plugView.dir}/report.md`) else ""
		report(
			plugNode ~= nil
				and plugNode.status == "failed"
				and plugLogRel == "logs/custom-gate-1-1.log"
				and string.find(plugLogText, "plug summary line", 1, true) ~= nil
				and string.find(plugLogText, "plug finding line", 1, true) ~= nil
				and string.find(plugReport, "logs/custom-gate-1-1.log", 1, true) ~= nil,
			"an external command-list gate writes its output to runs/<id>/logs/<node>-<attempt>-<n>.log and names it in details and report.md",
			`plugLog={tostring(plugLogRel)}`
		)

		cleanupView(view, f.base)
	end

	-- 4. Raw line endings and Windows-style paths are written as received, and slots never overwrite.
	do
		local dir = `{runtime.tempDir()}/limen-tests-logs-raw-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
		workspace.makeDirs(runtime :: any, dir)
		local writer = commandLogs.writer(runtime :: any, dir, "commands", 1)
		local rawOut = "C:\\work\\src\\main.luau:12\r\nsecond line\r\n"
		local rawErr = "C:\\work\\err.txt\r\n"
		local first = writer("build --all", 2, rawOut, rawErr)
		local secondWriter = commandLogs.writer(runtime :: any, dir, "commands", 1)
		local second = secondWriter("build --again", 0, "ok\n", "")
		local firstText = runtime.readFile(`{dir}/{first}`)
		report(
			first == "logs/commands-1-1.log"
				and second == "logs/commands-1-2.log"
				and string.find(firstText, rawOut, 1, true) ~= nil
				and string.find(firstText, rawErr, 1, true) ~= nil
				and string.find(firstText, "command: build --all\nexit: 2\n\n", 1, true) == 1,
			"command logs preserve Windows paths and CRLF line endings as received and allocate the next free slot without overwriting",
			`first={first}, second={second}`
		)
		pcall(workspace.remove, runtime, dir)
	end
end
