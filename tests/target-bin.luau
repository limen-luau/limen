--!strict
-- Target `bin` directories: placed first on PATH (`Path` on Windows with `;`,
-- `PATH` elsewhere with `:`), in declared order, ahead of `target.env`'s
-- `PATH` and the inherited `PATH` limen started with.
--
--   * workspace.envFor builds the platform PATH spelling and separator, puts
--     `bin` first in order, puts `env`'s PATH next, and keeps inherited PATH;
--   * schema.load.target refuses missing or non-directory `bin` entries
--     (both standalone targets and `.limen/limen.json` seats);
--   * a fixture target whose `bin` holds a small script runs it by name in a
--     Done when command, in the worktree and in a silo, and fails without `bin`;
--   * `bin` order and `bin`-over-`env.PATH` precedence hold when tools collide,
--     while inherited PATH directories remain reachable;
--   * the paths gate reports no escape when a session calls the tool by name,
--     and reports an escape on its control calling the absolute path outside;
--   * a launched client receives the updated PATH in its environment.
--
-- Run from tests/run or tests/only target-bin.

local fixtures = require("./fixtures/sprint/fixture")
local gates = require("@gates")
local launch = require("@workflow/launch")
local runner = require("./runner")
local runtime = require("@runtime")
local schema = require("@schema")
local steps = require("@workspace/steps")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Fixture = fixtures.Fixture

local isWindows = string.match(string.lower(runtime.os), "^windows") ~= nil
local pathKey = if isWindows then "Path" else "PATH"
local pathSep = if isWindows then ";" else ":"

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function write(path: string, contents: string)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(runtime :: any, parent)
	end
	runtime.writeFile(path, contents)
end

-- Writes a small executable tool named `name` inside `dir` that prints `output`.
local function writeTool(dir: string, name: string, output: string)
	workspace.makeDirs(runtime :: any, dir)
	local shFile = `{dir}/{name}`
	runtime.writeFile(shFile, `#!/bin/sh\nprintf '%s\\n' '{output}'\n`)
	if isWindows then
		runtime.writeFile(`{dir}/{name}.cmd`, `@echo off\r\necho {output}\r\n`)
	else
		runtime.run("chmod", { "+x", shFile })
	end
end

local function fence(command: string, failToPass: boolean?): string
	return "```sh" .. (if failToPass then " fail-to-pass" else "") .. "\n" .. command .. "\n```"
end

local function briefText(role: string, done: { string }): string
	return table.concat({
		"---",
		"id: say-hello",
		"target: example",
		`role: {role}`,
		"base: main",
		"workflow: sprint",
		'budget: { "usd": 1, "turns": 20 }',
		'allow: ["say-tool"]',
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
		table.concat(done, "\n\n"),
		"",
		"## Flag",
		"",
		"Nothing.",
		"",
	}, "\n")
end

local function registry(): workflow.Implementations
	local implementations = workflow.implementations()
	work.register(implementations)
	return implementations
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

local function checkOf(entry: workflow.NodeRecord?, id: string): any
	for _, check in (entry and entry.checks) or {} do
		if check.node == id then
			return check
		end
	end
	return nil
end

local WITHOUT = { "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" }

local function startSprint(f: Fixture, implementations: workflow.Implementations): string
	local file = `{f.base}/bin-sprint.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = WITHOUT,
			patch = {
				implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
				commit = { next = "review" },
			},
		})
	)
	local created = workflow.create({
		file = file,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = f.brief },
		policy = "interactive",
		implementations = implementations,
	})
	workflow.resume({ dir = created.dir, implementations = implementations })
	return created.dir
end

-- Adds a maintainer (unrestricted, runs in worktree) and a secret owned by a
-- keeper so engineer is siloed.
local function addRolesAndSecret(f: Fixture)
	local pack = `{f.root}/packs/example`
	runtime.writeFile(
		`{pack}/roles/maintainer.json`,
		runtime.jsonEncode({
			id = "maintainer",
			label = "Maintainer",
			audience = "People maintaining the example",
			owns = { example = { "src/**" } },
			reads = { targets = { example = { "**" } }, pack = { "roles/maintainer.json" } },
			forbids = { paths = { example = { "secrets/**" } }, vocabulary = {} },
			exposes = { example = { "src/**" } },
		})
	)
	runtime.writeFile(
		`{pack}/roles/keeper.json`,
		runtime.jsonEncode({
			id = "keeper",
			label = "Keeper",
			audience = "People keeping the example's secret",
			owns = { example = { "secret.txt" } },
			reads = { targets = { example = { "secret.txt" } }, pack = { "roles/keeper.json" } },
			forbids = { paths = { example = { "secrets/**" } }, vocabulary = {} },
			exposes = { example = { "secret.txt" } },
		})
	)
	local data = runtime.jsonDecode(runtime.readFile(`{pack}/pack.json`)) :: any
	table.insert(data.roles, "roles/maintainer.json")
	table.insert(data.roles, "roles/keeper.json")
	runtime.writeFile(`{pack}/pack.json`, runtime.jsonEncode(data))
	runtime.writeFile(`{f.repo}/secret.txt`, "kept away from engineer\n")
	fixtures.git(f.repo, { "add", "." })
	fixtures.git(f.repo, { "commit", "-q", "-m", "chore: add secret for silo" })
end

local function cleanupFixtures(fs: { Fixture })
	for _, f in fs do
		local runsDir = `{f.base}/runs`
		if runtime.isDir(runsDir) then
			for _, id in runtime.listDir(runsDir) do
				local runDir = `{runsDir}/{id}`
				if runtime.isFile(`{runDir}/run.json`) then
					local view = workflow.read(runDir)
					local wt = view.checkpoint.state.worktree
					if wt then
						pcall(workspace.removeWorktree, runtime :: any, wt, true)
					end
					local temp = `{runtime.tempDir()}/limen/{view.run.id}`
					if runtime.isDir(temp) then
						pcall(workspace.remove, runtime, temp)
					end
				end
			end
		end
		workspace.remove(runtime, f.base)
	end
end

return function(report: Report)
	local made: { Fixture } = {}
	local implementations = registry()

	-- 1. Platform spelling and separator in workspace.envFor, plus bin-over-env.PATH precedence.
	do
		local winEnv = workspace.envFor(
			{ FOO = "{worktree}/foo", PATH = "C:\\env\\bin" },
			"C:/runs/wt-1",
			{
				bin = { "tools/bin", "C:/abs/bin" },
				checkout = "C:/projects/app",
				os = "windows",
				env = function(name: string): string?
					return if string.lower(name) == "path" then "C:\\Windows\\System32" else nil
				end,
			}
		)
		report(
			winEnv.Path == "C:\\projects\\app\\tools\\bin;C:\\abs\\bin;C:\\env\\bin;C:\\Windows\\System32"
				and winEnv.PATH == nil
				and winEnv.FOO == "C:/runs/wt-1/foo",
			"on Windows, workspace.envFor spells Path with ; separators, puts bin first in order, then env PATH, then inherited PATH, with no duplicate PATH key",
			`Path={tostring(winEnv.Path)}; PATH={tostring(winEnv.PATH)}`
		)

		local posixEnv = workspace.envFor(
			{ FOO = "{worktree}/foo", PATH = "/env/bin" },
			"/tmp/runs/wt-1",
			{
				bin = { "tools/bin", "/opt/abs/bin" },
				checkout = "/srv/app",
				os = "linux",
				env = function(name: string): string?
					return if name == "PATH" then "/usr/bin:/bin" else nil
				end,
			}
		)
		report(
			posixEnv.PATH == "/srv/app/tools/bin:/opt/abs/bin:/env/bin:/usr/bin:/bin"
				and posixEnv.Path == nil
				and posixEnv.FOO == "/tmp/runs/wt-1/foo",
			"on POSIX, workspace.envFor spells PATH with : separators, puts bin first in order, then env PATH, then inherited PATH",
			`PATH={tostring(posixEnv.PATH)}; Path={tostring(posixEnv.Path)}`
		)
	end

	-- 2. Missing or non-directory entries in `bin` fail schema.load.target.
	do
		local base = scratch("bin-load")
		local root = `{base}/context`
		local repo = `{base}/repo`
		local realBin = `{base}/real-bin`
		workspace.makeDirs(runtime :: any, `{root}/targets`)
		workspace.makeDirs(runtime :: any, `{repo}/tools/bin`)
		workspace.makeDirs(runtime :: any, realBin)
		write(`{repo}/not-a-dir.txt`, "just a file\n")

		local okFile = `{root}/targets/ok.json`
		write(okFile, runtime.jsonEncode({ id = "ok", path = "../repo", pack = "base@0.2.0", bin = { "tools/bin", realBin } }))
		local okTarget, okIssues = schema.load.target(okFile)
		report(
			okTarget ~= nil and okTarget.bin ~= nil and #okTarget.bin == 2,
			"schema.load.target accepts existing relative and absolute bin directories",
			if okTarget then table.concat(okTarget.bin :: { string }, ", ") else table.concat(okIssues, "; ")
		)

		local relMissingFile = `{root}/targets/missing-rel.json`
		write(relMissingFile, runtime.jsonEncode({ id = "missing-rel", path = "../repo", pack = "base@0.2.0", bin = { "tools/missing" } }))
		local relMissing, relIssues = schema.load.target(relMissingFile)
		report(
			relMissing == nil and string.find(table.concat(relIssues, "; "), "target.bin[1]", 1, true) ~= nil,
			"a missing relative directory in bin fails schema.load.target, naming target.bin[1]",
			table.concat(relIssues, "; ")
		)

		local absMissingFile = `{root}/targets/missing-abs.json`
		write(absMissingFile, runtime.jsonEncode({ id = "missing-abs", path = "../repo", pack = "base@0.2.0", bin = { `{base}/no-such-dir` } }))
		local absMissing, absIssues = schema.load.target(absMissingFile)
		report(
			absMissing == nil and string.find(table.concat(absIssues, "; "), "target.bin[1]", 1, true) ~= nil,
			"a missing absolute directory in bin fails schema.load.target, naming target.bin[1]",
			table.concat(absIssues, "; ")
		)

		local fileEntryPath = `{root}/targets/file-entry.json`
		write(fileEntryPath, runtime.jsonEncode({ id = "file-entry", path = "../repo", pack = "base@0.2.0", bin = { "not-a-dir.txt" } }))
		local fileEntry, fileIssues = schema.load.target(fileEntryPath)
		report(
			fileEntry == nil and string.find(table.concat(fileIssues, "; "), "target.bin[1]", 1, true) ~= nil,
			"a regular file named in bin fails schema.load.target, naming target.bin[1]",
			table.concat(fileIssues, "; ")
		)

		-- Seated `.limen/limen.json` resolves relative bin against the checkout holding `.limen/`.
		local seatFile = `{repo}/.limen/limen.json`
		write(seatFile, runtime.jsonEncode({ id = "seated", pack = "base@0.2.0", bin = { "tools/bin" } }))
		local seatedOk, seatedIssues = schema.load.target(seatFile)
		write(seatFile, runtime.jsonEncode({ id = "seated", pack = "base@0.2.0", bin = { "tools/absent" } }))
		local seatedBad, seatedBadIssues = schema.load.target(seatFile)
		report(
			seatedOk ~= nil and seatedBad == nil and string.find(table.concat(seatedBadIssues, "; "), "target.bin[1]", 1, true) ~= nil,
			"a seated .limen/limen.json resolves relative bin directories against the checkout holding .limen/",
			`ok={seatedOk ~= nil} ({table.concat(seatedIssues, "; ")}); missing={table.concat(seatedBadIssues, "; ")}`
		)

		workspace.remove(runtime, base)
	end

	-- 3. Fixture target with bin: works by name in worktree and silo, fails without bin,
	--    respects declared order, preserves limen's starting PATH after bin, and works for direct checks.
	do
		local originalPath = runtime.env("PATH") or ""
		local done = {
			fence('test "$(say-tool)" = "FROM-FIRST"'),
			fence('test "$(outside-tool)" = "FROM-OUTSIDE"'),
			fence("git --version"),
			fence('test "$(cat src/hello.txt)" = "hello, world"', true),
		}

		-- Control: without bin, preflight fails because say-tool is not on PATH.
		local control = fixtures.new(nil)
		table.insert(made, control)
		addRolesAndSecret(control)
		runtime.writeFile(control.brief, briefText("maintainer", done))
		local controlDir = startSprint(control, implementations)
		local controlView = workflow.read(controlDir)
		local controlPreflight = visit(controlView, "preflight")
		report(
			controlView.checkpoint.status == "stopped"
				and controlPreflight ~= nil
				and controlPreflight.status == "failed"
				and string.find(controlPreflight.summary, "say-tool", 1, true) ~= nil,
			"control: without bin, a Done when command calling the tool by name fails preflight",
			if controlPreflight then controlPreflight.summary else controlView.checkpoint.status
		)

		-- Worktree (unrestricted role: maintainer) and silo (restricted role: engineer).
		local function runWithBin(role: string): (workflow.View, string, string)
			local f = fixtures.new(nil)
			table.insert(made, f)
			addRolesAndSecret(f)
			local firstBin = `{f.repo}/tools/first`
			local outsideBin = `{f.base}/outside-bin`
			writeTool(firstBin, "say-tool", "FROM-FIRST")
			writeTool(outsideBin, "say-tool", "FROM-OUTSIDE")
			writeTool(outsideBin, "outside-tool", "FROM-OUTSIDE")
			local targetPath = `{f.root}/targets/example.json`
			local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: any
			targetData.bin = { "tools/first", outsideBin }
			runtime.writeFile(targetPath, runtime.jsonEncode(targetData))
			runtime.writeFile(f.brief, briefText(role, done))
			local dir = startSprint(f, implementations)
			local opened = workflow.read(dir)
			local at = (opened.awaiting :: any).workspace
			runtime.writeFile(`{at}/src/hello.txt`, "hello, world\n")
			workflow.resume({ dir = dir, closing = { by = "client" }, implementations = implementations })
			return workflow.read(dir), firstBin, outsideBin
		end

		local wtView, wtFirst, wtOutside = runWithBin("maintainer")
		local wtPreflight = visit(wtView, "preflight")
		local wtImpl = visit(wtView, "implement")
		local wtCmds = checkOf(wtImpl, "commands")
		local wtEnv = wtView.checkpoint.state.worktree.env
		local wtPathValue = wtEnv[pathKey] or ""
		local normFirst = if isWindows then (string.gsub(workspace.normalize(wtFirst), "/", "\\")) else workspace.normalize(wtFirst)
		local normOutside = if isWindows then (string.gsub(workspace.normalize(wtOutside), "/", "\\")) else workspace.normalize(wtOutside)
		local expectedPrefix = `{normFirst}{pathSep}{normOutside}{pathSep}`
		report(
			wtPreflight ~= nil and wtPreflight.status == "passed" and (wtPreflight.details :: any).workspace == "worktree"
				and wtCmds ~= nil and wtCmds.ok and wtCmds.details.workspace == "worktree"
				and wtImpl ~= nil and wtImpl.status == "passed",
			"a Done when command calling the bin tool by name passes in the worktree (first bin entry wins, outside absolute bin works, and git from inherited PATH works)",
			`preflight={if wtPreflight then wtPreflight.summary else "none"}; commands={if wtCmds then wtCmds.summary else "none"}`
		)
		report(
			string.sub(wtPathValue, 1, #expectedPrefix) == expectedPrefix
				and string.sub(wtPathValue, #expectedPrefix + 1) == originalPath,
			"worktree PATH puts declared bin directories first in order and keeps the PATH limen started with immediately after",
			`prefixMatch={string.sub(wtPathValue, 1, #expectedPrefix) == expectedPrefix}; tailMatch={string.sub(wtPathValue, #expectedPrefix + 1) == originalPath}`
		)

		-- Direct execution of a bin tool (not through sh -c) via steps.checks and runtime.run.
		local wtDir: string = wtView.checkpoint.state.worktree.dir
		local directResults = steps.checks(runtime :: any, wtDir, {
			{ id = "direct-bin", cwd = ".", run = { "say-tool" } },
		}, { env = wtEnv })
		local directOpts: runtime.SpawnOptions = { cwd = wtDir, env = wtEnv }
		local directOk, directRun = pcall(runtime.run, "say-tool", {}, directOpts)
		local directOut = if directOk then string.gsub((directRun :: runtime.RunResult).stdout, "%s+$", "") else tostring(directRun)
		report(
			#directResults == 1
				and directResults[1].status == "passed"
				and directOk
				and (directRun :: runtime.RunResult).ok
				and directOut == "FROM-FIRST",
			"a target check calling a bin tool directly by name passes with worktree.env",
			if directResults[1] then `{directResults[1].status}: {directOut}` else "no result"
		)

		local siloView = runWithBin("engineer")
		local siloPreflight = visit(siloView, "preflight")
		local siloImpl = visit(siloView, "implement")
		local siloCmds = checkOf(siloImpl, "commands")
		report(
			siloPreflight ~= nil and siloPreflight.status == "passed" and (siloPreflight.details :: any).workspace == "silo"
				and siloCmds ~= nil and siloCmds.ok and siloCmds.details.workspace == "silo"
				and siloImpl ~= nil and siloImpl.status == "passed",
			"a Done when command calling the bin tool by name passes in a silo at both preflight and commands gate",
			`preflight={if siloPreflight then siloPreflight.summary else "none"}; commands={if siloCmds then siloCmds.summary else "none"}`
		)
	end

	-- 4. Precedence when target.env also sets PATH: bin wins over target.env PATH,
	--    env PATH remains searchable after bin, and inherited PATH stays after both.
	do
		local f = fixtures.new(nil)
		table.insert(made, f)
		addRolesAndSecret(f)
		local binDir = `{f.base}/from-bin`
		local envDir = `{f.base}/from-env`
		writeTool(binDir, "say-tool", "BIN-WINS")
		writeTool(envDir, "say-tool", "ENV-LOSES")
		writeTool(envDir, "env-only", "FROM-ENV")
		local envDirPath = if isWindows then (string.gsub(workspace.normalize(envDir), "/", "\\")) else workspace.normalize(envDir)
		local targetPath = `{f.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: any
		targetData.bin = { binDir }
		targetData.env = { EXAMPLE_MARK = "{worktree}/mark", PATH = envDirPath }
		runtime.writeFile(targetPath, runtime.jsonEncode(targetData))
		runtime.writeFile(
			f.brief,
			briefText("maintainer", {
				fence('test "$(say-tool)" = "BIN-WINS"'),
				fence('test "$(env-only)" = "FROM-ENV"'),
				fence("git --version"),
				fence('test "$(cat src/hello.txt)" = "hello, world"', true),
			})
		)
		local dir = startSprint(f, implementations)
		local view = workflow.read(dir)
		local preflight = visit(view, "preflight")
		local wtEnv = view.checkpoint.state.worktree.env
		local dupKey = if isWindows then wtEnv.PATH else wtEnv.Path
		report(
			preflight ~= nil and preflight.status == "passed" and dupKey == nil,
			"when target.env also sets PATH, bin wins on collisions, env PATH stays available after bin, and inherited PATH stays after both",
			if preflight then preflight.summary else view.checkpoint.status
		)
	end

	-- 5. Paths gate: calling the bin tool by name reports no escape; calling it by
	--    absolute path outside the worktree reports an escape.
	do
		local f = fixtures.new(nil)
		table.insert(made, f)
		local outsideBin = `{f.base}/outside-bin`
		writeTool(outsideBin, "say-tool", "FROM-OUTSIDE")
		local wtDir = `{f.base}/example-runs/paths-check`
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = wtDir,
			branch = "limen/paths-check",
			bin = { outsideBin },
		}) :: workspace.Worktree
		local wf = runtime.jsonDecode(runtime.readFile(fixtures.SPRINT)) :: any
		local function pathsGateWith(command: string): workflow.Result
			return gates.paths({
				state = {
					worktree = wt,
					sessions = {
						{
							node = "implement",
							attempt = 1,
							workspace = wt.dir,
							commands = {},
							events = {
								{ kind = "call", tool = "Bash", input = { command = command }, paths = {} },
							},
						},
					},
				},
				inputs = {},
				run = { id = runner.uniqueId("paths-test"), root = f.root, dir = `{f.base}/runs/paths-test`, workflow = wf, pins = {} } :: any,
				node = { id = "paths", kind = "gate" },
				tools = workflow.tools(function() end),
				handoffs = {},
				judging = { node = "implement", attempt = 1 },
			} :: any)
		end

		local byName = pathsGateWith("say-tool --check")
		local byAbsPath = pathsGateWith(`{outsideBin}/say-tool --check`)
		report(
			byName.ok and not byAbsPath.ok and string.find(byAbsPath.summary, "say-tool", 1, true) ~= nil,
			"the paths gate finds no escape when a session calls the bin tool by name, while calling its absolute path outside the worktree fails as an escape",
			`byName=({byName.ok}) {byName.summary}; byAbs=({byAbsPath.ok}) {byAbsPath.summary}`
		)
		workspace.removeWorktree(runtime :: any, wt, true)
	end

	-- 6. A launched client receives the target's bin directory first on PATH.
	if runtime.lacks.spawn then
		runtime.print(`skip  launched client receives target bin on PATH: {runtime.name} cannot spawn`)
	else
		local f = fixtures.new(nil)
		table.insert(made, f)
		addRolesAndSecret(f)
		local outsideBin = `{f.base}/client-bin`
		writeTool(outsideBin, "say-tool", "CLIENT-SAW-BIN")
		local capturedFile = `{f.base}/client-captured.txt`
		local script = string.format(
			'printf "OUT=%%s\\nWHICH=%%s\\nGIT=%%s\\n" "$(say-tool)" "$(command -v say-tool)" "$(git --version)" > "%s" && printf "hello, world\\n" > src/hello.txt',
			capturedFile
		)
		local launcher = {
			id = "bin-client",
			command = { "sh", "-c", script },
			spend = false,
		}
		fixtures.launcher(f, launcher)
		local targetPath = `{f.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: any
		targetData.bin = { outsideBin }
		runtime.writeFile(targetPath, runtime.jsonEncode(targetData))
		runtime.writeFile(
			f.brief,
			briefText("maintainer", {
				fence('test "$(say-tool)" = "CLIENT-SAW-BIN"'),
				fence('test "$(cat src/hello.txt)" = "hello, world"', true),
			})
		)
		local dir = startSprint(f, implementations)
		local outcome, err = launch.drive({
			dir = dir,
			launcher = launcher :: any,
			implementations = implementations,
		})
		local captured = if runtime.isFile(capturedFile) then runtime.readFile(capturedFile) else ""
		report(
			outcome ~= nil
				and err == nil
				and outcome.view.awaiting ~= nil
				and outcome.view.awaiting.node == "review"
				and string.find(captured, "OUT=CLIENT-SAW-BIN", 1, true) ~= nil
				and string.find(captured, "client-bin/say-tool", 1, true) ~= nil
				and string.find(captured, "GIT=git version", 1, true) ~= nil,
			"a launched client receives packet.env with target bin first on PATH and invokes the tool by name",
			if err then err else string.sub(captured, 1, 200)
		)
	end

	cleanupFixtures(made)
end
