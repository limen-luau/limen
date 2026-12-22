--!strict
-- A sprint fixture under the system's temporary directory, never a real
-- target: a jig root with one target and its pack, layered over this
-- repository's base, a target repository with one commit, and the brief
-- queued in the target's planning.

local planning = require("@planning")
local runtime = require("@runtime")
local workspace = require("@workspace")

local fixture = {}

fixture.ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
fixture.SPRINT = `{fixture.ROOT}/workflows/sprint.json`
fixture.DIR = `{fixture.ROOT}/tests/fixtures/sprint`

function fixture.git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

function fixture.copyTree(from: string, to: string)
	workspace.makeDirs(runtime :: any, to)
	for _, name in runtime.listDir(from) do
		if runtime.isDir(`{from}/{name}`) then
			fixture.copyTree(`{from}/{name}`, `{to}/{name}`)
		else
			runtime.writeFile(`{to}/{name}`, runtime.readFile(`{from}/{name}`))
		end
	end
end

export type Fixture = { base: string, root: string, repo: string, brief: string, layout: planning.Layout }

local templateBase: string? = nil

-- Builds a reusable template fixture once per process so each `fixture.new`
-- copies it instead of running five git processes.
local function ensureTemplate(): string
	if templateBase and runtime.isDir(templateBase) then
		return templateBase
	end
	local base = `{runtime.tempDir()}/jig-tests-sprint-tpl-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	local root, repo = `{base}/context`, `{base}/example`
	workspace.makeDirs(runtime :: any, `{root}/targets`)
	fixture.copyTree(`{fixture.DIR}/pack`, `{root}/packs/example`)
	fixture.copyTree(`{fixture.ROOT}/packs/base`, `{root}/packs/base`)
	fixture.copyTree(`{fixture.ROOT}/schemas`, `{root}/schemas`)
	workspace.makeDirs(runtime :: any, `{repo}/src`)
	workspace.makeDirs(runtime :: any, `{repo}/docs`)
	local git = fixture.git
	git(repo, { "init", "-q", "-b", "main" })
	git(repo, { "config", "user.name", "Fixture" })
	git(repo, { "config", "user.email", "fixture@example.invalid" })
	runtime.writeFile(`{repo}/src/hello.txt`, "hello\n")
	runtime.writeFile(
		`{repo}/src/notes.txt`,
		"The secret behind the greeting is that the host keeps its words in a private table nobody reads.\n"
	)
	runtime.writeFile(`{repo}/docs/guide.md`, "# Guide\n\nThe example says hello.\n")
	runtime.writeFile(`{repo}/build.luau`, 'print("BUILD-OK")\n')
	runtime.writeFile(`{repo}/README.md`, "# Example\n")
	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", "feat: add the example" })
	templateBase = base
	return base
end

-- Removes the cached template directory at the end of a test run.
function fixture.cleanup()
	if templateBase and runtime.isDir(templateBase) then
		pcall(workspace.remove, runtime, templateBase)
	end
	templateBase = nil
end

-- A new fixture. `layout` is the target's planning; `fields` adds to the target file.
function fixture.new(layout: { [string]: string }?, fields: { [string]: any }?): Fixture
	local base = `{runtime.tempDir()}/jig-tests-sprint-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	fixture.copyTree(ensureTemplate(), base)
	local root, repo = `{base}/context`, `{base}/example`
	local target: { [string]: any } = {
		id = "example",
		path = "../example",
		pack = "example@0.1.0",
		worktrees = "../{id}-runs",
		env = { EXAMPLE_MARK = "{worktree}/mark" },
		planning = layout,
	}
	for key, value in fields or {} do
		target[key] = value
	end
	runtime.writeFile(`{root}/targets/example.json`, runtime.jsonEncode(target))
	local resolved = planning.layout(target :: any)
	-- Exclude the target's planning root locally so `git add .` in tests does
	-- not depend on a user's global git excludes to keep briefs untracked.
	if resolved.root ~= "" then
		local excludeFile = `{repo}/.git/info/exclude`
		workspace.makeDirs(runtime :: any, `{repo}/.git/info`)
		local existing = if runtime.isFile(excludeFile) then runtime.readFile(excludeFile) else ""
		local entry = `{resolved.root}/`
		if string.find(existing, entry, 1, true) == nil then
			local sep = if existing ~= "" and string.sub(existing, -1) ~= "\n" then "\n" else ""
			runtime.writeFile(excludeFile, `{existing}{sep}{entry}\n`)
		end
	end
	local queued = planning.briefs(repo, resolved).queued
	workspace.makeDirs(runtime :: any, queued)
	runtime.writeFile(`{queued}/say-hello.md`, runtime.readFile(`{fixture.DIR}/brief.md`))
	return { base = base, root = root, repo = repo, brief = `{queued}/say-hello.md`, layout = resolved }
end

-- Adds a launcher to the fixture's pack, as a file of its own.
function fixture.launcher(f: Fixture, launcher: { [string]: any })
	local dir = `{f.root}/packs/example`
	workspace.makeDirs(runtime :: any, `{dir}/launchers`)
	runtime.writeFile(`{dir}/launchers/{launcher.id}.json`, runtime.jsonEncode(launcher))
	local pack = runtime.jsonDecode(runtime.readFile(`{dir}/pack.json`)) :: any
	pack.launchers = pack.launchers or {}
	pack.launchers[launcher.id] = `launchers/{launcher.id}.json`
	runtime.writeFile(`{dir}/pack.json`, runtime.jsonEncode(pack))
end

-- A launcher that starts the scripted client with `behaviour`, giving it the
-- node's budget so it can print it back.
function fixture.scripted(f: Fixture, id: string, behaviour: string)
	fixture.launcher(f, {
		id = id,
		command = { runtime.executable, "run", `{fixture.ROOT}/tests/fixtures/pull/client.luau`, behaviour, { "--usd", "{usd}" }, { "--turns", "{turns}" }, "{prompt}" },
		spend = false,
	})
end

-- A faster scripted launcher that reads the open packet and records done.json
-- directly without spawning shell subcommands for `jig work show` and `done`.
function fixture.fastScripted(f: Fixture, id: string, behaviour: string)
	fixture.launcher(f, {
		id = id,
		command = { runtime.executable, "run", `{fixture.ROOT}/tests/fixtures/pull/fast-client.luau`, behaviour, "{run}", { "--usd", "{usd}" }, { "--turns", "{turns}" } },
		spend = false,
	})
end

return table.freeze(fixture)
