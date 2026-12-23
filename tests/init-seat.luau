--!strict
-- `limen init` drafts a project seat into the repository it is given:
--
--   * writes `.limen/limen.json` (with `pack` set to `./packs/<id>` and no `path`)
--     and `.limen/packs/<id>/` extending `base`;
--   * the drafted `.limen/limen.json` and its pack validate and cover every
--     tracked file once;
--   * adds `.limen/` to `.git/info/exclude`, never `.gitignore`, so `git status`
--     stays empty;
--   * a second `limen init` on the same repository is refused;
--   * an existing `.limen/` exclude line is not repeated.
--
-- Run from tests/run or tests/only init-seat.

local runtime = require("@runtime")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/+$", ""))

local function scratch(name: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{name}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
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

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function limen(args: { string }): runtime.RunResult
	local argv = { "run", `{ROOT}/limen.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = ROOT, env = { LIMEN_PERSON = "" } })
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function countExcludeLines(text: string): number
	local count = 0
	for line in string.gmatch(text .. "\n", "([^\r\n]*)\r?\n") do
		if string.match(line, "^%s*(.-)%s*$") == ".limen/" then
			count += 1
		end
	end
	return count
end

local function makeRepo(dir: string, files: { [string]: string })
	for rel, content in files do
		write(`{dir}/{rel}`, content)
	end
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })
	git(dir, { "add", "." })
	git(dir, { "commit", "-q", "-m", "feat: initial fixture" })
end

return function(report: Report)
	local base = scratch("init-seat")

	-- 1. Fresh repository: drafts .limen/limen.json and .limen/packs/<id>/, validates,
	--    adds .limen/ to .git/info/exclude (never .gitignore), keeps git status empty,
	--    and refuses a second run.
	local repo = `{base}/sample-project`
	makeRepo(repo, {
		["src/app.luau"] = "return true\n",
		["docs/guide.md"] = "# Guide\n",
		["README.md"] = "# Sample\n",
	})
	local drafted = limen({ "init", repo })
	local seatFile = `{repo}/.limen/limen.json`
	local packFile = `{repo}/.limen/packs/sample-project/pack.json`
	local target = if runtime.isFile(seatFile) then runtime.jsonDecode(runtime.readFile(seatFile)) :: any else {}
	local pack = if runtime.isFile(packFile) then runtime.jsonDecode(runtime.readFile(packFile)) :: any else {}
	report(
		drafted.ok
			and runtime.isFile(seatFile)
			and runtime.isFile(packFile)
			and target.id == "sample-project"
			and target.path == nil
			and target.pack == "./packs/sample-project"
			and pack.id == "sample-project"
			and type(pack.extends) == "table"
			and pack.extends[1] == "base@0.2.0",
		"limen init drafts .limen/limen.json with a ./ pack path and .limen/packs/<id>/ extending base",
		trim(drafted.stdout .. drafted.stderr)
	)

	local validDir = limen({ "validate", repo })
	local validFile = limen({ "validate", seatFile })
	local validPack = limen({ "validate", `{repo}/.limen/packs/sample-project` })
	local scoped = limen({ "scope", "check", repo })
	report(
		validDir.ok
			and string.find(validDir.stdout, "target sample-project is valid", 1, true) ~= nil
			and validFile.ok
			and validPack.ok
			and scoped.ok
			and string.find(scoped.stdout, "3 tracked, 3 mapped, 0 unmapped, 0 owned by more than one role", 1, true) ~= nil,
		"the drafted .limen/limen.json and its pack validate and cover every tracked file once",
		`dir={trim(validDir.stdout)}; scope={trim(scoped.stdout)}`
	)

	local status = git(repo, { "status", "--porcelain", "--untracked-files=all" })
	local excludePath = `{repo}/.git/info/exclude`
	local excludeText = if runtime.isFile(excludePath) then runtime.readFile(excludePath) else ""
	report(
		status.ok
			and status.stdout == ""
			and countExcludeLines(excludeText) == 1
			and not runtime.isFile(`{repo}/.gitignore`),
		"limen init adds .limen/ to .git/info/exclude, never creates .gitignore, and leaves git status empty",
		`status="{trim(status.stdout)}"; excludeCount={countExcludeLines(excludeText)}; gitignore={tostring(runtime.isFile(`{repo}/.gitignore`))}`
	)

	local second = limen({ "init", repo })
	report(
		not second.ok and string.find(second.stdout .. second.stderr, "exists already", 1, true) ~= nil,
		"a second limen init on the same repository is refused",
		trim(second.stdout .. second.stderr)
	)

	-- 2. Existing .limen/ exclude line is not repeated, and an existing .gitignore is untouched.
	local repo2 = `{base}/already-excluded`
	makeRepo(repo2, {
		[".gitignore"] = "dist/\n",
		["src/lib.luau"] = "return 1\n",
		["README.md"] = "# Already excluded\n",
	})
	local exclude2Path = `{repo2}/.git/info/exclude`
	local priorExclude = if runtime.isFile(exclude2Path) then runtime.readFile(exclude2Path) else ""
	write(exclude2Path, priorExclude .. "\n.limen/\n")

	local drafted2 = limen({ "init", repo2, "--id", "custom-seat" })
	local target2 = if runtime.isFile(`{repo2}/.limen/limen.json`) then runtime.jsonDecode(runtime.readFile(`{repo2}/.limen/limen.json`)) :: any else {}
	local afterExclude2 = runtime.readFile(exclude2Path)
	local gitignore2 = string.gsub(runtime.readFile(`{repo2}/.gitignore`), "\r\n", "\n")
	local status2 = git(repo2, { "status", "--porcelain", "--untracked-files=all" })
	local valid2 = limen({ "validate", repo2 })
	report(
		drafted2.ok
			and target2.id == "custom-seat"
			and target2.pack == "./packs/custom-seat"
			and countExcludeLines(afterExclude2) == 1
			and gitignore2 == "dist/\n"
			and status2.ok
			and status2.stdout == ""
			and valid2.ok,
		"an existing .limen/ line in .git/info/exclude is not repeated, .gitignore is untouched, and git status stays empty",
		`excludeCount={countExcludeLines(afterExclude2)}; status="{trim(status2.stdout)}"; valid={tostring(valid2.ok)}`
	)

	-- 3. Existing .git/info/exclude without a trailing newline still gets .limen/ on its own line.
	local repo3 = `{base}/no-newline`
	makeRepo(repo3, {
		["src/main.luau"] = "return 0\n",
	})
	local exclude3Path = `{repo3}/.git/info/exclude`
	write(exclude3Path, "# local ignores\ntmp/")
	local drafted3 = limen({ "init", repo3 })
	local afterExclude3 = runtime.readFile(exclude3Path)
	local status3 = git(repo3, { "status", "--porcelain", "--untracked-files=all" })
	report(
		drafted3.ok
			and countExcludeLines(afterExclude3) == 1
			and string.find(afterExclude3, "tmp/\n.limen/\n", 1, true) ~= nil
			and status3.ok
			and status3.stdout == "",
		"when .git/info/exclude lacks a trailing newline, .limen/ is appended on its own line and git status stays empty",
		`status="{trim(status3.stdout)}"; excludeCount={countExcludeLines(afterExclude3)}`
	)

	workspace.remove(runtime, base)
end
