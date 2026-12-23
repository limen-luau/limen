--!strict
-- Neutrality across the repository: projects and clients are never named
-- outside where they belong, with an empty baseline for both groups. Every
-- project and client name planted below is read from packs/limen's settings
-- rather than spelled here.
--
-- Run from tests/run or tests/only neutral-everywhere.

local runtime = require("@runtime")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/+$", ""))
local SETTINGS_REL = "packs/limen/settings/neutrality.json"

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function write(path: string, value: unknown)
	local dir = string.match(path, "^(.*)/[^/]+$")
	if dir then
		workspace.makeDirs(runtime :: any, dir)
	end
	runtime.writeFile(path, if typeof(value) == "string" then value else runtime.jsonEncode(value) .. "\n")
end

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function initRepo(dir: string)
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "add", "." })
	git(dir, { "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "chore: initial fixture" })
end

local function runPlug(args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/plugs/neutrality.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = ROOT, env = { LIMEN_PERSON = "" } })
end

local function trim(res: runtime.RunResult): string
	return (string.gsub(res.stdout .. res.stderr, "%s+$", ""))
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

return function(report: Report)
	local base = scratch("neutral-everywhere")
	local settingsText = runtime.readFile(`{ROOT}/{SETTINGS_REL}`)
	local settings = runtime.jsonDecode(settingsText) :: { [string]: any }

	-- 1. limen's settings declare projects, clients and toolchains groups, and
	--    hold an empty baseline for projects and clients.
	local byId: { [string]: any } = {}
	for _, group in settings.groups or {} do
		if typeof(group.id) == "string" then
			byId[group.id] = group
		end
	end
	local projectsGroup: any = byId.projects
	local clientsGroup: any = byId.clients
	local toolchainsGroup: any = byId.toolchains
	local projects: { string } = if projectsGroup then projectsGroup.names or {} else {}
	local clients: { string } = if clientsGroup then clientsGroup.names or {} else {}
	local toolchains: { string } = if toolchainsGroup then toolchainsGroup.names or {} else {}
	report(
		#projects > 0 and #clients > 0 and #toolchains > 0,
		"packs/limen/settings/neutrality.json defines non-empty projects, clients and toolchains groups",
		`projects={#projects}, clients={#clients}, toolchains={#toolchains}`
	)

	local nonEmptyBaseline: { string } = {}
	local zeroGroups: { [string]: boolean } = {}
	for _, name in projects do
		zeroGroups[string.lower(name)] = true
	end
	for _, name in clients do
		zeroGroups[string.lower(name)] = true
	end
	for filePath, perFile in (settings.baseline or {}) :: { [string]: { [string]: number } } do
		for name, count in perFile do
			if zeroGroups[string.lower(name)] and count > 0 then
				table.insert(nonEmptyBaseline, `{filePath}:{name}={count}`)
			end
		end
	end
	report(
		#nonEmptyBaseline == 0,
		"limen's neutrality baseline is empty for projects and clients",
		if #nonEmptyBaseline == 0 then "0 entries" else table.concat(nonEmptyBaseline, ", ")
	)

	-- 2. The plug passes on this repository with packs/limen's settings.
	local onRepo = runPlug({ ROOT, SETTINGS_REL })
	report(
		onRepo.code == 0 and contains(onRepo.stdout, "nothing new"),
		"plugs/neutrality.luau passes on this repository with packs/limen/settings/neutrality.json",
		trim(onRepo)
	)

	-- 3. Planted project and client names against limen's settings on a fixture repo.
	local projectName = projects[1] or ""
	-- Pick two client names that own distinct packs/{name}/ directories.
	local ownClients: { string } = {}
	local allowedFor = (byId.clients and byId.clients.allowedFor) or {}
	for _, name in clients do
		if allowedFor[name] == nil and runtime.isDir(`{ROOT}/packs/{name}`) then
			table.insert(ownClients, name)
		end
	end
	local clientA = ownClients[1] or ""
	local clientB = ownClients[2] or ""

	local limenCopy = `{base}/limen-fixture`
	local copySettings = runtime.jsonDecode(settingsText) :: { [string]: any }
	copySettings.against = nil
	copySettings.baseline = {}
	write(`{limenCopy}/{SETTINGS_REL}`, copySettings)
	write(`{limenCopy}/README.md`, `Documentation may mention {clientA}.\n`)
	write(`{limenCopy}/docs/guide.md`, `Docs may mention {clientA}.\n`)
	write(`{limenCopy}/tests/clean.luau`, "return function() end\n")
	initRepo(limenCopy)

	local cleanFixture = runPlug({ limenCopy, SETTINGS_REL })
	report(
		cleanFixture.code == 0,
		"the settings file itself, and a client named in README.md and docs/, are not flagged under limen's settings",
		trim(cleanFixture)
	)

	write(`{limenCopy}/docs/guide.md`, `Docs may mention {projectName}.\n`)
	local docsProject = runPlug({ limenCopy, SETTINGS_REL })
	report(
		projectName ~= "" and docsProject.code == 1 and contains(docsProject.stdout, `docs/guide.md names "{projectName}" 1 time(s)`),
		"a project named in docs/ fails plugs/neutrality.luau under limen's settings",
		trim(docsProject)
	)
	write(`{limenCopy}/docs/guide.md`, `Docs may mention {clientA}.\n`)

	-- Planted project name in a test file fails it.
	write(`{limenCopy}/tests/planted-project.luau`, `local sample = "{projectName}"\nreturn sample\n`)
	local projectFail = runPlug({ limenCopy, SETTINGS_REL })
	report(
		projectName ~= ""
			and projectFail.code == 1
			and contains(projectFail.stdout, `tests/planted-project.luau names "{projectName}" 1 time(s), and the baseline allows 0`),
		"a planted project name in a test file fails plugs/neutrality.luau",
		trim(projectFail)
	)
	runtime.removeFile(`{limenCopy}/tests/planted-project.luau`)

	-- Planted client name outside its pack fails it.
	write(`{limenCopy}/tests/planted-client.luau`, `local client = "{clientA}"\nreturn client\n`)
	local clientOutside = runPlug({ limenCopy, SETTINGS_REL })
	report(
		clientA ~= ""
			and clientOutside.code == 1
			and contains(clientOutside.stdout, `tests/planted-client.luau names "{clientA}" 1 time(s), and the baseline allows 0`),
		"a planted client name outside its pack fails plugs/neutrality.luau",
		trim(clientOutside)
	)
	runtime.removeFile(`{limenCopy}/tests/planted-client.luau`)

	-- Planted client name inside its own pack passes.
	write(`{limenCopy}/packs/{clientA}/check.luau`, `local client = "{clientA}"\nreturn client\n`)
	local clientInside = runPlug({ limenCopy, SETTINGS_REL })
	report(
		clientA ~= "" and clientInside.code == 0,
		"a planted client name inside its own pack passes plugs/neutrality.luau",
		trim(clientInside)
	)

	-- Planted client name inside another client's pack fails.
	write(`{limenCopy}/packs/{clientB}/cross.luau`, `local other = "{clientA}"\nreturn other\n`)
	local clientCross = runPlug({ limenCopy, SETTINGS_REL })
	report(
		clientA ~= ""
			and clientB ~= ""
			and clientCross.code == 1
			and contains(clientCross.stdout, `packs/{clientB}/cross.luau names "{clientA}" 1 time(s), and the baseline allows 0`),
		"a planted client name inside another client's pack fails plugs/neutrality.luau",
		trim(clientCross)
	)

	-- 4. `{name}` allowance on a standalone neutral fixture.
	local fixtureRepo = `{base}/name-allowance`
	write(`{fixtureRepo}/settings/neutrality.json`, {
		groups = {
			{
				id = "vendors",
				names = { "alpha", "beta" },
				scope = { "**" },
				allowed = { "packs/{name}/" },
			},
		},
		baseline = {},
	})
	write(`{fixtureRepo}/packs/alpha/notes.txt`, "alpha owns this folder\n")
	write(`{fixtureRepo}/packs/beta/notes.txt`, "beta owns this folder\n")
	write(`{fixtureRepo}/src/main.luau`, "return true\n")
	initRepo(fixtureRepo)

	local fixturePass = runPlug({ fixtureRepo, "settings/neutrality.json" })
	report(
		fixturePass.code == 0,
		"a {name} allowance lets each name appear inside its own packs/{name}/ folder",
		trim(fixturePass)
	)

	write(`{fixtureRepo}/packs/alpha/cross.txt`, "beta should not be named here\n")
	local fixtureCross = runPlug({ fixtureRepo, "settings/neutrality.json" })
	report(
		fixtureCross.code == 1
			and contains(fixtureCross.stdout, 'packs/alpha/cross.txt names "beta" 1 time(s), and the baseline allows 0'),
		"a {name} allowance refuses another name inside packs/{name}/",
		trim(fixtureCross)
	)
	runtime.removeFile(`{fixtureRepo}/packs/alpha/cross.txt`)

	write(`{fixtureRepo}/tests/leak.luau`, 'local x = "alpha"\nreturn x\n')
	local fixtureOutside = runPlug({ fixtureRepo, "settings/neutrality.json" })
	report(
		fixtureOutside.code == 1
			and contains(fixtureOutside.stdout, 'tests/leak.luau names "alpha" 1 time(s), and the baseline allows 0'),
		"a {name} allowance refuses the name outside packs/{name}/",
		trim(fixtureOutside)
	)

	workspace.remove(runtime, base)
end
