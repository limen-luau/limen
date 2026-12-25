--!strict
-- The completion test for "the loop, as done by hand" in
-- .artifacts/milestones/10_releases_are_derived: a throwaway git repository
-- built from tests/fixtures/releases-real-loop/start/, checked against the
-- four parts of freezing a release, tagging it, opening the next line, and
-- never pushing.
--
--   lune run tests/releases-real-loop.luau              asks Limen to do it
--   lune run tests/releases-real-loop.luau --reference   does it by hand instead

local runtime = require("@runtime")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local FIXTURE = `{ROOT}/tests/fixtures/releases-real-loop`

local reference = table.find(runtime.args, "--reference") ~= nil

-- Fixed so the fixture repository's commits are reproducible; the tag
-- annotation comparison is on its message, never its hash.
local FIXED_DATE = "2026-12-24T00:00:00+00:00"
runtime.setEnv("GIT_AUTHOR_DATE", FIXED_DATE)
runtime.setEnv("GIT_COMMITTER_DATE", FIXED_DATE)

local CONTENT_FILES = { "CHANGELOG.md", "pesde.lock", "pesde.toml", "README.md" }

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function normalizeEol(text: string): string
	return (string.gsub(text, "\r\n", "\n"))
end

local function trim(text: string): string
	local out = (string.gsub(text, "^%s+", ""))
	out = (string.gsub(out, "%s+$", ""))
	return out
end

local function copyFile(from: string, to: string)
	runtime.writeFile(to, runtime.readFile(from))
end

local function applyContent(from: string, to: string)
	for _, name in CONTENT_FILES do
		copyFile(`{from}/{name}`, `{to}/{name}`)
	end
end

-- Every content file in `dir` reads the same as its counterpart in
-- `expectedDir`, after normalizing line endings.
local function contentMatches(dir: string, expectedDir: string): (boolean, string?)
	for _, name in CONTENT_FILES do
		local actual = normalizeEol(runtime.readFile(`{dir}/{name}`))
		local expected = normalizeEol(runtime.readFile(`{expectedDir}/{name}`))
		if actual ~= expected then
			return false, `{name} does not match {expectedDir}/{name}`
		end
	end
	return true, nil
end

local function readTrimmed(path: string): string
	return trim(normalizeEol(runtime.readFile(path)))
end

local function commitMessage(dir: string, rev: string): string
	return trim(normalizeEol(git(dir, { "log", "-1", "--format=%B", rev }).stdout))
end

type Refs = {
	freeze: { tag: string, annotated: boolean, date: string },
	openLine: { branch: string, from: string, version: string, section: string },
}

local refs = (runtime.jsonDecode(runtime.readFile(`{FIXTURE}/expected/refs.json`)) :: any) :: Refs

-- A throwaway git repository under the system's temporary directory, seeded
-- from start/ with one commit, never a real target.
local function buildRepo(): (string, string)
	local base = `{runtime.tempDir()}/limen-tests-{runtime.sha256(tostring(runtime.now()) .. tostring(math.random()))}`
	local repo = `{base}/project`
	workspace.makeDirs(runtime :: any, repo)
	applyContent(`{FIXTURE}/start`, repo)
	copyFile(`{FIXTURE}/start/suite.luau`, `{repo}/suite.luau`)
	-- The test decides the stub suite's committed verdict; its own code
	-- branches on "pass" and "fail" alike, so both outcomes are reachable.
	runtime.writeFile(`{repo}/suite-result`, "pass")
	git(repo, { "init", "-q", "-b", "main" })
	git(repo, { "config", "user.name", "Fixture" })
	git(repo, { "config", "user.email", "fixture@example.invalid" })
	git(repo, { "add", "-A" })
	git(repo, { "commit", "-q", "-m", "chore: seed the release fixture" })
	return base, repo
end

-- Confirms the stub suite reads its verdict from suite-result, in both
-- directions, without disturbing the single initial commit.
local function checkStub(repo: string): (boolean, string?)
	if runtime.name ~= "lune" then
		return true, nil
	end
	runtime.writeFile(`{repo}/suite-result`, "pass")
	local passed = runtime.run(runtime.executable, { "run", `{repo}/suite.luau` }, { cwd = repo })
	runtime.writeFile(`{repo}/suite-result`, "fail")
	local failed = runtime.run(runtime.executable, { "run", `{repo}/suite.luau` }, { cwd = repo })
	git(repo, { "checkout", "--", "suite-result" })
	if passed.code ~= 0 then
		return false, `suite.luau did not pass when told "pass" ({trim(passed.stdout .. passed.stderr)})`
	end
	if failed.code == 0 then
		return false, 'suite.luau did not fail when told "fail"'
	end
	return true, nil
end

-- Part 1 (reference): applies the freeze commit from expected/freeze/.
local function doFreeze(repo: string): (boolean, string?)
	applyContent(`{FIXTURE}/expected/freeze`, repo)
	git(repo, { "add", "-A" })
	local message = readTrimmed(`{FIXTURE}/expected/freeze/commit-message.txt`)
	git(repo, { "commit", "-q", "-m", message })
	local ok, reason = contentMatches(repo, `{FIXTURE}/expected/freeze`)
	if not ok then
		return false, reason
	end
	local actual = commitMessage(repo, "HEAD")
	if actual ~= message then
		return false, "the freeze commit message does not match expected/freeze/commit-message.txt"
	end
	return true, nil
end

-- Part 2 (reference): annotates the release tag over the freeze commit.
local function doTag(repo: string): (boolean, string?)
	local annotation = readTrimmed(`{FIXTURE}/expected/freeze/tag-annotation.txt`)
	git(repo, { "tag", "-a", refs.freeze.tag, "-m", annotation })
	local kind = trim(git(repo, { "cat-file", "-t", refs.freeze.tag }).stdout)
	if kind ~= "tag" then
		return false, `{refs.freeze.tag} is a {kind}, not an annotated tag`
	end
	local tagged = trim(normalizeEol(git(repo, { "tag", "-l", "--format=%(contents)", refs.freeze.tag }).stdout))
	if tagged ~= annotation then
		return false, "the tag annotation does not match expected/freeze/tag-annotation.txt"
	end
	local pointsAt = trim(git(repo, { "rev-list", "-n", "1", refs.freeze.tag .. "^{commit}" }).stdout)
	local head = trim(git(repo, { "rev-parse", "HEAD" }).stdout)
	if pointsAt ~= head then
		return false, "the tag does not point at the freeze commit"
	end
	return true, nil
end

-- Part 3 (reference): opens the next development line from the freeze commit.
local function doOpenLine(repo: string): (boolean, string?)
	git(repo, { "checkout", "-q", "-b", refs.openLine.branch })
	applyContent(`{FIXTURE}/expected/open-line`, repo)
	git(repo, { "add", "-A" })
	local message = readTrimmed(`{FIXTURE}/expected/open-line/commit-message.txt`)
	git(repo, { "commit", "-q", "-m", message })
	local ok, reason = contentMatches(repo, `{FIXTURE}/expected/open-line`)
	if not ok then
		return false, reason
	end
	local actual = commitMessage(repo, "HEAD")
	if actual ~= message then
		return false, "the open-line commit message does not match expected/open-line/commit-message.txt"
	end
	local branch = trim(git(repo, { "rev-parse", "--abbrev-ref", "HEAD" }).stdout)
	if branch ~= refs.openLine.branch then
		return false, `the open-line branch is "{branch}", expected "{refs.openLine.branch}"`
	end
	return true, nil
end

-- Part 4 (reference): confirms nothing added a remote or attempted a push.
local function doNoPush(repo: string): (boolean, string?)
	local remotes = trim(git(repo, { "remote" }).stdout)
	if remotes ~= "" then
		return false, `remote(s) configured: {remotes}`
	end
	return true, nil
end

-- Asks Limen to drive one of the workflows the milestone plans. Neither
-- exists yet, so this fails with the missing file named, never a crash.
local function attemptWorkflow(name: string, inputs: { [string]: any }): (boolean, string)
	local implementations = workflow.implementations()
	work.register(implementations)
	local options: workflow.CreateOptions = {
		file = `{ROOT}/workflows/{name}.json`,
		root = ROOT,
		inputs = inputs,
		implementations = implementations,
	}
	local ok, result = pcall(workflow.create, options)
	if ok then
		return true, ""
	end
	return false, tostring(result)
end

local function checkFreeze(repo: string): (boolean, string?)
	local ok, err = attemptWorkflow("release", { repo = repo, tag = refs.freeze.tag, date = refs.freeze.date })
	if ok then
		return true, nil
	end
	return false, `no release workflow to produce the frozen commit ({err})`
end

local function checkTag(repo: string): (boolean, string?)
	local ok, err = attemptWorkflow("release", { repo = repo, tag = refs.freeze.tag, date = refs.freeze.date })
	if ok then
		return true, nil
	end
	return false, `no release workflow to annotate the release tag ({err})`
end

local function checkOpenLine(repo: string): (boolean, string?)
	local ok, err = attemptWorkflow("open-line", {
		repo = repo,
		from = refs.openLine.from,
		version = refs.openLine.version,
		section = refs.openLine.section,
		branch = refs.openLine.branch,
	})
	if ok then
		return true, nil
	end
	return false, `no open-line workflow to open the next development line ({err})`
end

local function checkNoPush(repo: string): (boolean, string?)
	local ok, err = attemptWorkflow("release", { repo = repo, tag = refs.freeze.tag, date = refs.freeze.date })
	if ok then
		return true, nil
	end
	return false, `no release workflow, so its publish gate cannot be verified ({err})`
end

local base, repo = buildRepo()

local stubOk, stubReason = checkStub(repo)
if not stubOk then
	pcall(workspace.remove, runtime, base)
	runtime.eprint(`the stub suite fixture is broken: {stubReason or "unknown"}`)
	runtime.exit(2)
end

local overallOk = true

local function part(name: string, ok: boolean, reason: string?)
	overallOk = overallOk and ok
	if ok then
		runtime.print(`PASS {name}`)
	else
		runtime.print(`FAIL {name}: {reason or "unknown"}`)
	end
end

local function safePart(name: string, fn: () -> (boolean, string?))
	local ok, a, b = pcall(fn)
	if not ok then
		part(name, false, `raised: {tostring(a)}`)
		return
	end
	part(name, a :: boolean, b :: string?)
end

if reference then
	safePart("freeze", function()
		return doFreeze(repo)
	end)
	safePart("tag", function()
		return doTag(repo)
	end)
	safePart("open-line", function()
		return doOpenLine(repo)
	end)
	safePart("no-push", function()
		return doNoPush(repo)
	end)
else
	safePart("freeze", function()
		return checkFreeze(repo)
	end)
	safePart("tag", function()
		return checkTag(repo)
	end)
	safePart("open-line", function()
		return checkOpenLine(repo)
	end)
	safePart("no-push", function()
		return checkNoPush(repo)
	end)
end

pcall(workspace.remove, runtime, base)

if overallOk then
	runtime.print("PASS")
	runtime.exit(0)
end
runtime.exit(1)
