--!strict
-- A project seated in its own checkout, in `.jig/jig.json` beside a local pack
-- in `.jig/packs/sample/`:
--
--   * a brief inside the project runs a sprint fixture to review with the
--     target found in `.jig/jig.json` and nothing of the project in jig's root;
--   * a resumed run reads the recorded target file (and fails naming it if
--     that file is gone, while an old run with no recorded file still finds
--     `targets/<id>.json`);
--   * a mismatched id between `.jig/jig.json` and the brief is refused,
--     naming both ids;
--   * a `./` pack path resolves from `.jig/` while its `extends` still
--     resolve to jig's packs;
--   * a brief with no `.jig/` above it still finds `targets/<id>.json`;
--   * CLI commands without a brief accept a directory holding `.jig/jig.json`.
--
-- Run from tests/run or tests/only project-seat.

local fixtures = require("./fixtures/sprint/fixture")
local lookup = require("@planning/lookup")
local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local git = fixtures.git

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/jig-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function write(path: string, contents: unknown)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(runtime :: any, parent)
	end
	local text = if typeof(contents) == "string" then contents else runtime.jsonEncode(contents) .. "\n"
	runtime.writeFile(path, text)
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function norm(path: string): string
	return string.lower(schema.locate.normalize(path))
end

local function jig(args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{ROOT}/jig.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { JIG_PERSON = "" } })
end

type SeatFixture = {
	base: string,
	jigRoot: string,
	repo: string,
	seatFile: string,
	brief: string,
}

-- Builds a temporary jig root holding only packs/base and schemas/ (nothing of
-- the project), and a temporary git repository holding `.jig/jig.json` and
-- `.jig/packs/sample/`.
local function buildSeatFixture(label: string): SeatFixture
	local base = scratch(label)
	local jigRoot = `{base}/jig-root`
	local repo = `{base}/sample-project`
	workspace.makeDirs(runtime :: any, `{jigRoot}/targets`)
	fixtures.copyTree(`{ROOT}/packs/base`, `{jigRoot}/packs/base`)
	fixtures.copyTree(`{ROOT}/schemas`, `{jigRoot}/schemas`)

	-- Tracked project files; `.jig/` and `.artifacts/` are ignored by git so
	-- worktrees hold no `.jig/jig.json`.
	write(`{repo}/.gitignore`, ".jig/\n.artifacts/\n")
	write(`{repo}/src/hello.txt`, "hello\n")
	write(`{repo}/docs/guide.md`, "# Guide\n\nThe sample says hello.\n")
	write(`{repo}/build.luau`, 'print("BUILD-OK")\n')
	write(`{repo}/README.md`, "# Sample\n")
	git(repo, { "init", "-q", "-b", "main" })
	git(repo, { "config", "user.name", "Fixture" })
	git(repo, { "config", "user.email", "fixture@example.invalid" })
	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", "feat: add the sample project" })

	-- Local pack inside `.jig/packs/sample/`, extending base@0.2.0 from jig.
	local packDir = `{repo}/.jig/packs/sample`
	write(`{packDir}/pack.json`, {
		id = "sample",
		version = "0.1.0",
		extends = { "base@0.2.0" },
		roles = { "roles/engineer.json", "roles/technical-writer.json" },
		policies = { commits = "policies/commits.json" },
		launchers = { scripted = "launchers/scripted.json" },
	})
	write(`{packDir}/roles/engineer.json`, {
		id = "engineer",
		owns = { sample = { ".gitignore", "src/**", "build.luau" } },
		reads = { targets = { sample = { ".gitignore", "src/**", "build.luau", "docs/**", "README.md" } } },
		exposes = { sample = { "build.luau" } },
	})
	write(`{packDir}/roles/technical-writer.json`, {
		id = "technical-writer",
		owns = { sample = { "docs/**", "README.md" } },
		reads = { targets = { sample = { "docs/**", "README.md" } } },
		forbids = { paths = { sample = { "src/**" } }, vocabulary = { "internal" } },
		exposes = { sample = { "docs/**", "README.md" } },
	})
	write(`{packDir}/policies/commits.json`, {
		id = "commits",
		version = "0.1.0",
		source = "the sample layer",
		rules = {
			{ id = "header-length", max = 72 },
		},
	})
	write(`{packDir}/launchers/scripted.json`, {
		id = "scripted",
		command = { runtime.executable, "run", `{ROOT}/tests/fixtures/pull/fast-client.luau`, "good", "{run}" },
		spend = false,
	})

	-- `.jig/jig.json` omits `path` (defaults to `repo`) and uses a `./` pack.
	local seatFile = `{repo}/.jig/jig.json`
	write(seatFile, {
		id = "sample",
		pack = "./packs/sample",
		worktrees = "../{id}-runs",
		env = { EXAMPLE_MARK = "{worktree}/mark" },
		checks = {
			{ id = "hello-exists", cwd = ".", run = { "sh", "-c", "test -f src/hello.txt" } },
		},
	})

	-- Note and queued brief inside the project's `.artifacts/`.
	write(`{repo}/.artifacts/notes/greeting.md`, "---\nanchors:\n  - src/hello.txt\n---\n\nThe sample greeting note. SEAT-NOTE-7a1\n")
	local briefText = (string.gsub(runtime.readFile(`{fixtures.DIR}/brief.md`), "\ntarget: example", "\ntarget: sample", 1))
	local briefFile = `{repo}/.artifacts/briefs/queued/say-hello.md`
	write(briefFile, briefText)

	return {
		base = base,
		jigRoot = jigRoot,
		repo = repo,
		seatFile = seatFile,
		brief = briefFile,
	}
end

local function cleanupWorktrees(runsDir: string)
	if not runtime.isDir(runsDir) then
		return
	end
	for _, id in runtime.listDir(runsDir) do
		local dir = `{runsDir}/{id}`
		if runtime.isFile(`{dir}/run.json`) then
			local tree = workflow.read(dir).checkpoint.state.worktree
			if tree then
				pcall(workspace.removeWorktree, runtime :: any, tree, true)
			end
			local temp = `{runtime.tempDir()}/jig/{id}`
			if runtime.isDir(temp) then
				pcall(workspace.remove, runtime, temp)
			end
		end
	end
end

local function sprintWorkflow(base: string): string
	local file = `{base}/sprint-seat.json`
	write(file, {
		extends = fixtures.SPRINT,
		remove = { "setup", "preflight", "comments", "condense", "clearance", "document", "document-paths", "document-plan", "commit-docs" },
		patch = {
			worktree = { next = "implement" },
			implement = { retries = 0, checks = { "commands", "ownership", "paths", "plan" } },
			commit = { next = "commit-rules" },
			["commit-rules"] = { next = "review", onFail = "review" },
		},
	})
	return file
end

return function(report: Report)
	local impl = shared.registry()

	-- 1. `.jig/jig.json` omits `path`, resolves `./packs/sample` from `.jig/`,
	--    composes `extends` against jig's packs, and ignores bare `.jig/` folders.
	do
		local f = buildSeatFixture("seat-pack")
		local target, targetIssues = schema.load.target(f.seatFile)
		report(
			target ~= nil and norm(target.path) == norm(f.repo),
			"schema.load.target defaults absent path in .jig/jig.json to the directory holding .jig/",
			if target then `path={target.path}` else table.concat(targetIssues, "; ")
		)
		local loaded, packIssues = if target
			then scope.packFor(target, nil, { root = f.jigRoot, targetFile = f.seatFile })
			else nil, { "no target" }
		local layerNames: { string } = {}
		for _, layer in if loaded then loaded.layers else {} do
			table.insert(layerNames, `{layer.id}@{layer.version}`)
		end
		report(
			loaded ~= nil
				and table.concat(layerNames, " ") == "base@0.2.0 sample@0.1.0"
				and loaded.launchers.scripted ~= nil,
			"a ./ pack path resolves from .jig/ and its extends still resolve to jig's packs",
			if loaded then table.concat(layerNames, " ") else table.concat(packIssues, "; ")
		)

		-- A bare `.jig/` folder (such as a worktree's run files) is skipped when walking up.
		workspace.makeDirs(runtime :: any, `{f.repo}/nested/.jig/local/run`)
		write(`{f.repo}/nested/.jig/local/run/commits.json`, { commits = {} })
		local walked = schema.locate.target(f.jigRoot, "sample", `{f.repo}/nested/file.txt`)
		report(
			norm(walked) == norm(f.seatFile),
			"walking up skips a bare .jig/ folder with no jig.json and finds the ancestor .jig/jig.json",
			walked
		)

		-- A non-seat target file without `path` is refused by load.target.
		local noPathFile = `{f.jigRoot}/targets/no-path.json`
		write(noPathFile, { id = "no-path", pack = "base@0.2.0" })
		local noPath, noPathIssues = schema.load.target(noPathFile)
		report(
			noPath == nil and string.find(table.concat(noPathIssues, "; "), "target.path", 1, true) ~= nil,
			"a target file outside .jig/jig.json still requires path",
			table.concat(noPathIssues, "; ")
		)

		-- 2. Sprint fixture runs to review with target found in `.jig/jig.json`
		--    (and nothing for `sample` under `f.jigRoot/targets/`).
		local wfFile = sprintWorkflow(f.base)
		local runsDir = `{f.base}/runs`
		local created = workflow.create({
			file = wfFile,
			root = f.jigRoot,
			runs = runsDir,
			inputs = { brief = f.brief },
			policy = "interactive",
			implementations = impl,
		})
		workflow.resume({ dir = created.dir, implementations = impl })
		local opened = workflow.read(created.dir)
		local wt = opened.checkpoint.state.worktree
		local wtHasSeat = wt ~= nil and runtime.isFile(`{wt.dir}/.jig/jig.json`)
		local packet = workflow.packet(created.dir, impl) or ""
		local atReview = shared.drive(created.dir, "good", impl)
		local recordedFile = atReview.run.pins and atReview.run.pins.targetFile
		report(
			not wtHasSeat
				and atReview.checkpoint.status == "awaiting"
				and atReview.awaiting ~= nil
				and atReview.awaiting.node == "review"
				and typeof(recordedFile) == "string"
				and norm(recordedFile) == norm(f.seatFile)
				and string.find(packet, "SEAT-NOTE-7a1", 1, true) ~= nil
				and string.find(packet, f.seatFile, 1, true) ~= nil,
			"a brief inside the project runs a sprint fixture to review with the target found in .jig/jig.json, recording it in the run",
			`status={atReview.checkpoint.status}; awaiting={if atReview.awaiting then atReview.awaiting.node else "none"}; targetFile={tostring(recordedFile)}`
		)

		-- 3a. A resumed run reads the recorded target file (both via workflow.resume
		--     to integrate & record, and via lookup.launcher with recorded pins).
		local launcher, launcherErr = lookup.launcher(f.jigRoot, "scripted", atReview.run.inputs, atReview.run.pins)
		local accepted = workflow.resume({ dir = created.dir, answer = "accept", implementations = impl }) :: workflow.View
		local recordPath = `{f.repo}/.artifacts/records/3_greetings/say-hello.md`
		report(
			launcher ~= nil
				and accepted.checkpoint.status == "finished"
				and runtime.isFile(recordPath),
			"a resumed run reads the recorded target file for launcher lookup, integration, and recording",
			`launcher={if launcher then launcher.id else tostring(launcherErr)}; status={accepted.checkpoint.status}; record={tostring(runtime.isFile(recordPath))}`
		)

		cleanupWorktrees(runsDir)
		workspace.remove(runtime, f.base)
	end

	-- 3b. A resumed run whose recorded target file is gone fails clearly naming
	--     the recorded file rather than silently falling back to targets/<id>.json.
	do
		local f = buildSeatFixture("seat-gone")
		local wfFile = sprintWorkflow(f.base)
		local runsDir = `{f.base}/runs`
		local created = workflow.create({
			file = wfFile,
			root = f.jigRoot,
			runs = runsDir,
			inputs = { brief = f.brief },
			policy = "interactive",
			implementations = impl,
		})
		workflow.resume({ dir = created.dir, implementations = impl })
		local atReview = shared.drive(created.dir, "good", impl)
		-- Even if a targets/sample.json exists in jigRoot, resume must use the recorded file.
		write(`{f.jigRoot}/targets/sample.json`, { id = "sample", path = "../sample-project", pack = "base@0.2.0" })
		runtime.removeFile(f.seatFile)
		local _, launcherMissing = lookup.launcher(f.jigRoot, "scripted", atReview.run.inputs, atReview.run.pins)
		local afterGone = workflow.resume({ dir = created.dir, answer = "accept", implementations = impl }) :: workflow.View
		local integrateRec = nil
		for _, rec in afterGone.records do
			if rec.id == "integrate" then
				integrateRec = rec
			end
		end
		report(
			afterGone.checkpoint.status == "stopped"
				and integrateRec ~= nil
				and integrateRec.status == "failed"
				and string.find(integrateRec.summary, f.seatFile, 1, true) ~= nil
				and string.find(launcherMissing or "", f.seatFile, 1, true) ~= nil,
			"a resumed run whose recorded target file is gone fails naming the missing recorded file",
			`integrate={if integrateRec then integrateRec.summary else "none"}; launcher={tostring(launcherMissing)}`
		)
		cleanupWorktrees(runsDir)
		workspace.remove(runtime, f.base)
	end

	-- 3c. Old run with no recorded targetFile still finds targets/<id>.json on resume.
	do
		local old = fixtures.new(nil)
		local wfFile = shared.implementOnlyWorkflow(old, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
		local started = shared.start(old, "interactive", wfFile, impl)
		local atReview = shared.drive(started.dir, "good", impl)
		-- Strip pins.targetFile from run.json to simulate a pre-seat run.
		local runJsonPath = `{atReview.dir}/run.json`
		local runData = runtime.jsonDecode(runtime.readFile(runJsonPath)) :: any
		runData.pins.targetFile = nil
		write(runJsonPath, runData)
		local finished = workflow.resume({ dir = atReview.dir, answer = "accept", implementations = impl }) :: workflow.View
		report(
			finished.checkpoint.status == "finished" and runtime.isFile(`{old.repo}/.artifacts/records/3_greetings/say-hello.md`),
			"resuming an old run with no recorded targetFile still finds targets/<id>.json",
			`status={finished.checkpoint.status}`
		)
		cleanupWorktrees(`{old.base}/runs`)
		workspace.remove(runtime, old.base)
	end

	-- 4. A mismatched id between `.jig/jig.json` and the brief is refused, naming both ids.
	do
		local f = buildSeatFixture("seat-mismatch")
		local wrongBrief = `{f.repo}/.artifacts/briefs/queued/wrong-target.md`
		write(wrongBrief, (string.gsub(runtime.readFile(f.brief), "\ntarget: sample", "\ntarget: other-project", 1)))
		local wfFile = sprintWorkflow(f.base)
		local created = workflow.create({
			file = wfFile,
			root = f.jigRoot,
			runs = `{f.base}/runs`,
			inputs = { brief = wrongBrief },
			policy = "interactive",
			implementations = impl,
		})
		local stopped = workflow.resume({ dir = created.dir, implementations = impl }) :: workflow.View
		local briefRec = stopped.records[1]
		local _, lookupErr = lookup.launcher(f.jigRoot, "scripted", { brief = wrongBrief })
		report(
			stopped.checkpoint.status == "stopped"
				and briefRec ~= nil
				and briefRec.status == "failed"
				and string.find(briefRec.summary, "sample", 1, true) ~= nil
				and string.find(briefRec.summary, "other-project", 1, true) ~= nil
				and string.find(lookupErr or "", "sample", 1, true) ~= nil
				and string.find(lookupErr or "", "other-project", 1, true) ~= nil,
			"a mismatched id between .jig/jig.json and the brief is refused, naming both ids",
			`brief={if briefRec then briefRec.summary else "none"}; lookup={tostring(lookupErr)}`
		)
		workspace.remove(runtime, f.base)
	end

	-- 5. A brief with no `.jig/` above it still finds `targets/<id>.json`.
	do
		local plain = fixtures.new(nil)
		local found = schema.locate.target(plain.root, "example", plain.brief)
		local wfFile = shared.implementOnlyWorkflow(plain, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
		local started = shared.start(plain, "interactive", wfFile, impl)
		local atReview = shared.drive(started.dir, "good", impl)
		local recorded = atReview.run.pins and atReview.run.pins.targetFile
		report(
			norm(found) == norm(`{plain.root}/targets/example.json`)
				and atReview.checkpoint.status == "awaiting"
				and atReview.awaiting ~= nil
				and atReview.awaiting.node == "review"
				and typeof(recorded) == "string"
				and norm(recorded) == norm(`{plain.root}/targets/example.json`),
			"a brief with no .jig/ above it still finds targets/<id>.json and runs to review",
			`found={found}; recorded={tostring(recorded)}`
		)
		cleanupWorktrees(`{plain.base}/runs`)
		workspace.remove(runtime, plain.base)
	end

	-- 6. CLI commands without a brief accept a directory holding `.jig/jig.json`.
	do
		local f = buildSeatFixture("seat-cli")
		local validateRes = jig({ "validate", f.repo })
		report(
			validateRes.ok and string.find(validateRes.stdout, "target sample is valid", 1, true) ~= nil,
			"jig validate accepts a directory holding .jig/jig.json",
			trim(validateRes.stdout .. validateRes.stderr)
		)

		local scopeRes = jig({ "scope", "check", f.repo })
		report(
			scopeRes.ok and string.find(scopeRes.stdout, "sample: 5 tracked, 5 mapped, 0 unmapped", 1, true) ~= nil,
			"jig scope check accepts a directory holding .jig/jig.json",
			trim(scopeRes.stdout .. scopeRes.stderr)
		)

		local commitsRes = jig({ "commits", "check", "HEAD", "--target", f.repo })
		report(
			commitsRes.ok and string.find(commitsRes.stdout, "1 commit(s) in HEAD, 0 breaking", 1, true) ~= nil,
			"jig commits check --target accepts a directory holding .jig/jig.json",
			trim(commitsRes.stdout .. commitsRes.stderr)
		)

		local wtDir = `{f.base}/sample-runs/cli-checks`
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = wtDir,
			branch = "jig/cli-checks",
		}) :: any
		local checksRes = jig({ "checks", f.repo, "--checkout", wt.dir })
		local checksOwn = jig({ "checks", f.repo, "--checkout", f.repo })
		report(
			checksRes.ok
				and string.find(checksRes.stdout, "hello-exists passed", 1, true) ~= nil
				and not checksOwn.ok
				and string.find(checksOwn.stdout .. checksOwn.stderr, "own checkout", 1, true) ~= nil,
			"jig checks accepts a directory holding .jig/jig.json and still refuses its own checkout",
			`pass={trim(checksRes.stdout)}; own={trim(checksOwn.stdout .. checksOwn.stderr)}`
		)
		workspace.removeWorktree(runtime :: any, wt, true)

		local notesCheckRes = jig({ "notes", "check", f.repo })
		local notesForRes = jig({ "notes", "for", f.repo, "src/hello.txt" })
		local notesBaseRes = jig({ "notes", "baseline", f.repo })
		report(
			notesCheckRes.ok
				and notesForRes.ok
				and string.find(notesForRes.stdout, "SEAT-NOTE-7a1", 1, true) ~= nil
				and notesBaseRes.ok
				and string.find(notesBaseRes.stdout, "sample:", 1, true) ~= nil,
			"jig notes check, for, and baseline accept a directory holding .jig/jig.json",
			`check={trim(notesCheckRes.stdout)}; for={trim(notesForRes.stdout)}`
		)

		local briefCheckRes = jig({ "brief", "check", f.brief, "--target", f.repo })
		report(
			briefCheckRes.ok and string.find(briefCheckRes.stdout, "brief say-hello checks against target sample", 1, true) ~= nil,
			"jig brief check --target accepts a directory holding .jig/jig.json",
			trim(briefCheckRes.stdout .. briefCheckRes.stderr)
		)

		if runtime.lacks.spawn then
			runtime.print(`skip  jig queue run --target <dir>: {runtime.name} cannot start and watch processes, so this runs on Lune`)
		else
			local wfFile = sprintWorkflow(f.base)
			local runsDir = `{f.base}/queue-runs`
			local queueRes = runtime.run(
				runtime.executable,
				{
					"run",
					`{ROOT}/tests/queue-child.luau`,
					f.jigRoot,
					runsDir,
					"run",
					"--target",
					f.repo,
					"--parallel",
					"1",
					"--launcher",
					"scripted",
					"--policy",
					"chained",
					"--min-free",
					"0",
				},
				{ env = { JIG_PERSON = "", JIG_TEST_WORKFLOW = wfFile } }
			)
			report(
				queueRes.ok and string.find(queueRes.stdout, "1 accepted, 0 stopped, 0 waiting", 1, true) ~= nil,
				"jig queue run --target accepts a directory holding .jig/jig.json",
				trim(string.sub(queueRes.stdout .. queueRes.stderr, -300))
			)
			cleanupWorktrees(runsDir)
		end

		workspace.remove(runtime, f.base)
	end
end
