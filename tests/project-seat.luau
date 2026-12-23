--!strict
-- A project seated in its own checkout, in `.limen/limen.json` beside a local pack
-- in `.limen/packs/sample/`:
--
--   * a brief inside the project runs a sprint fixture to review with the
--     target found in `.limen/limen.json` and nothing of the project in limen's root;
--   * a resumed run reads the recorded target file (and fails naming it if
--     that file is gone, while an old run with no recorded file still finds
--     `targets/<id>.json`);
--   * a mismatched id between `.limen/limen.json` and the brief is refused,
--     naming both ids;
--   * a `./` pack path resolves from `.limen/` while its `extends` still
--     resolve to limen's packs;
--   * a brief with no `.limen/` above it still finds `targets/<id>.json`;
--   * CLI commands without a brief accept a directory holding `.limen/limen.json`.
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
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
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

local function limen(args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{ROOT}/limen.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { LIMEN_PERSON = "" } })
end

type SeatFixture = {
	base: string,
	limenRoot: string,
	repo: string,
	seatFile: string,
	brief: string,
}

-- Builds a temporary limen root holding only packs/base and schemas/ (nothing of
-- the project), and a temporary git repository holding `.limen/limen.json` and
-- `.limen/packs/sample/`.
local function buildSeatFixture(label: string): SeatFixture
	local base = scratch(label)
	local limenRoot = `{base}/limen-root`
	local repo = `{base}/sample-project`
	workspace.makeDirs(runtime :: any, `{limenRoot}/targets`)
	fixtures.copyTree(`{ROOT}/packs/base`, `{limenRoot}/packs/base`)
	fixtures.copyTree(`{ROOT}/schemas`, `{limenRoot}/schemas`)

	-- Tracked project files; `.limen/` and `.artifacts/` are ignored by git so
	-- worktrees hold no `.limen/limen.json`.
	write(`{repo}/.gitignore`, ".limen/\n.artifacts/\n")
	write(`{repo}/src/hello.txt`, "hello\n")
	write(`{repo}/docs/guide.md`, "# Guide\n\nThe sample says hello.\n")
	write(`{repo}/build.luau`, 'print("BUILD-OK")\n')
	write(`{repo}/README.md`, "# Sample\n")
	git(repo, { "init", "-q", "-b", "main" })
	git(repo, { "config", "user.name", "Fixture" })
	git(repo, { "config", "user.email", "fixture@example.invalid" })
	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", "feat: add the sample project" })

	-- Local pack inside `.limen/packs/sample/`, extending base@0.2.0 from limen.
	local packDir = `{repo}/.limen/packs/sample`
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

	-- `.limen/limen.json` omits `path` (defaults to `repo`) and uses a `./` pack.
	local seatFile = `{repo}/.limen/limen.json`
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
		limenRoot = limenRoot,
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
			local temp = `{runtime.tempDir()}/limen/{id}`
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
		remove = { "setup", "preflight", "comments", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs" },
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

	-- 1. `.limen/limen.json` omits `path`, resolves `./packs/sample` from `.limen/`,
	--    composes `extends` against limen's packs, and ignores bare `.limen/` folders.
	do
		local f = buildSeatFixture("seat-pack")
		local target, targetIssues = schema.load.target(f.seatFile)
		report(
			target ~= nil and norm(target.path) == norm(f.repo),
			"schema.load.target defaults absent path in .limen/limen.json to the directory holding .limen/",
			if target then `path={target.path}` else table.concat(targetIssues, "; ")
		)
		local loaded, packIssues = if target
			then scope.packFor(target, nil, { root = f.limenRoot, targetFile = f.seatFile })
			else nil, { "no target" }
		local layerNames: { string } = {}
		for _, layer in if loaded then loaded.layers else {} do
			table.insert(layerNames, `{layer.id}@{layer.version}`)
		end
		report(
			loaded ~= nil
				and table.concat(layerNames, " ") == "base@0.2.0 sample@0.1.0"
				and loaded.launchers.scripted ~= nil,
			"a ./ pack path resolves from .limen/ and its extends still resolve to limen's packs",
			if loaded then table.concat(layerNames, " ") else table.concat(packIssues, "; ")
		)

		-- A bare `.limen/` folder (such as a worktree's run files) is skipped when walking up.
		workspace.makeDirs(runtime :: any, `{f.repo}/nested/.limen/local/run`)
		write(`{f.repo}/nested/.limen/local/run/commits.json`, { commits = {} })
		local walked = schema.locate.target(f.limenRoot, "sample", `{f.repo}/nested/file.txt`)
		report(
			norm(walked) == norm(f.seatFile),
			"walking up skips a bare .limen/ folder with no limen.json and finds the ancestor .limen/limen.json",
			walked
		)

		-- A non-seat target file without `path` is refused by load.target.
		local noPathFile = `{f.limenRoot}/targets/no-path.json`
		write(noPathFile, { id = "no-path", pack = "base@0.2.0" })
		local noPath, noPathIssues = schema.load.target(noPathFile)
		report(
			noPath == nil and string.find(table.concat(noPathIssues, "; "), "target.path", 1, true) ~= nil,
			"a target file outside .limen/limen.json still requires path",
			table.concat(noPathIssues, "; ")
		)

		-- 2. Sprint fixture runs to review with target found in `.limen/limen.json`
		--    (and nothing for `sample` under `f.limenRoot/targets/`).
		local wfFile = sprintWorkflow(f.base)
		local runsDir = `{f.base}/runs`
		local created = workflow.create({
			file = wfFile,
			root = f.limenRoot,
			runs = runsDir,
			inputs = { brief = f.brief },
			policy = "interactive",
			implementations = impl,
		})
		workflow.resume({ dir = created.dir, implementations = impl })
		local opened = workflow.read(created.dir)
		local wt = opened.checkpoint.state.worktree
		local wtHasSeat = wt ~= nil and runtime.isFile(`{wt.dir}/.limen/limen.json`)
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
			"a brief inside the project runs a sprint fixture to review with the target found in .limen/limen.json, recording it in the run",
			`status={atReview.checkpoint.status}; awaiting={if atReview.awaiting then atReview.awaiting.node else "none"}; targetFile={tostring(recordedFile)}`
		)

		-- 3a. A resumed run reads the recorded target file (both via workflow.resume
		--     to integrate & record, and via lookup.launcher with recorded pins).
		local launcher, launcherErr = lookup.launcher(f.limenRoot, "scripted", atReview.run.inputs, atReview.run.pins)
		local accepted = workflow.resume({ dir = created.dir, answer = "accept", implementations = impl }) :: workflow.View
		local recordPath = `{f.repo}/.artifacts/records/say-hello.md`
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
			root = f.limenRoot,
			runs = runsDir,
			inputs = { brief = f.brief },
			policy = "interactive",
			implementations = impl,
		})
		workflow.resume({ dir = created.dir, implementations = impl })
		local atReview = shared.drive(created.dir, "good", impl)
		-- Even if a targets/sample.json exists in limenRoot, resume must use the recorded file.
		write(`{f.limenRoot}/targets/sample.json`, { id = "sample", path = "../sample-project", pack = "base@0.2.0" })
		runtime.removeFile(f.seatFile)
		local _, launcherMissing = lookup.launcher(f.limenRoot, "scripted", atReview.run.inputs, atReview.run.pins)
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
			finished.checkpoint.status == "finished" and runtime.isFile(`{old.repo}/.artifacts/records/say-hello.md`),
			"resuming an old run with no recorded targetFile still finds targets/<id>.json",
			`status={finished.checkpoint.status}`
		)
		cleanupWorktrees(`{old.base}/runs`)
		workspace.remove(runtime, old.base)
	end

	-- 4. A mismatched id between `.limen/limen.json` and the brief is refused, naming both ids.
	do
		local f = buildSeatFixture("seat-mismatch")
		local wrongBrief = `{f.repo}/.artifacts/briefs/queued/wrong-target.md`
		write(wrongBrief, (string.gsub(runtime.readFile(f.brief), "\ntarget: sample", "\ntarget: other-project", 1)))
		local wfFile = sprintWorkflow(f.base)
		local created = workflow.create({
			file = wfFile,
			root = f.limenRoot,
			runs = `{f.base}/runs`,
			inputs = { brief = wrongBrief },
			policy = "interactive",
			implementations = impl,
		})
		local stopped = workflow.resume({ dir = created.dir, implementations = impl }) :: workflow.View
		local briefRec = stopped.records[1]
		local _, lookupErr = lookup.launcher(f.limenRoot, "scripted", { brief = wrongBrief })
		report(
			stopped.checkpoint.status == "stopped"
				and briefRec ~= nil
				and briefRec.status == "failed"
				and string.find(briefRec.summary, "sample", 1, true) ~= nil
				and string.find(briefRec.summary, "other-project", 1, true) ~= nil
				and string.find(lookupErr or "", "sample", 1, true) ~= nil
				and string.find(lookupErr or "", "other-project", 1, true) ~= nil,
			"a mismatched id between .limen/limen.json and the brief is refused, naming both ids",
			`brief={if briefRec then briefRec.summary else "none"}; lookup={tostring(lookupErr)}`
		)
		workspace.remove(runtime, f.base)
	end

	-- 5. A brief with no `.limen/` above it still finds `targets/<id>.json`.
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
			"a brief with no .limen/ above it still finds targets/<id>.json and runs to review",
			`found={found}; recorded={tostring(recorded)}`
		)
		cleanupWorktrees(`{plain.base}/runs`)
		workspace.remove(runtime, plain.base)
	end

	-- 6. CLI commands without a brief accept a directory holding `.limen/limen.json`.
	do
		local f = buildSeatFixture("seat-cli")
		local validateRes = limen({ "validate", f.repo })
		report(
			validateRes.ok and string.find(validateRes.stdout, "target sample is valid", 1, true) ~= nil,
			"limen validate accepts a directory holding .limen/limen.json",
			trim(validateRes.stdout .. validateRes.stderr)
		)

		local scopeRes = limen({ "scope", "check", f.repo })
		report(
			scopeRes.ok and string.find(scopeRes.stdout, "sample: 5 tracked, 5 mapped, 0 unmapped", 1, true) ~= nil,
			"limen scope check accepts a directory holding .limen/limen.json",
			trim(scopeRes.stdout .. scopeRes.stderr)
		)

		local commitsRes = limen({ "commits", "check", "HEAD", "--target", f.repo })
		report(
			commitsRes.ok and string.find(commitsRes.stdout, "1 commit(s) in HEAD, 0 breaking", 1, true) ~= nil,
			"limen commits check --target accepts a directory holding .limen/limen.json",
			trim(commitsRes.stdout .. commitsRes.stderr)
		)

		local wtDir = `{f.base}/sample-runs/cli-checks`
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = f.repo,
			base = "main",
			dir = wtDir,
			branch = "limen/cli-checks",
		}) :: any
		local checksRes = limen({ "checks", f.repo, "--checkout", wt.dir })
		local checksOwn = limen({ "checks", f.repo, "--checkout", f.repo })
		report(
			checksRes.ok
				and string.find(checksRes.stdout, "hello-exists passed", 1, true) ~= nil
				and not checksOwn.ok
				and string.find(checksOwn.stdout .. checksOwn.stderr, "own checkout", 1, true) ~= nil,
			"limen checks accepts a directory holding .limen/limen.json and still refuses its own checkout",
			`pass={trim(checksRes.stdout)}; own={trim(checksOwn.stdout .. checksOwn.stderr)}`
		)
		workspace.removeWorktree(runtime :: any, wt, true)

		local notesCheckRes = limen({ "notes", "check", f.repo })
		local notesForRes = limen({ "notes", "for", f.repo, "src/hello.txt" })
		local notesBaseRes = limen({ "notes", "baseline", f.repo })
		report(
			notesCheckRes.ok
				and notesForRes.ok
				and string.find(notesForRes.stdout, "SEAT-NOTE-7a1", 1, true) ~= nil
				and notesBaseRes.ok
				and string.find(notesBaseRes.stdout, "sample:", 1, true) ~= nil,
			"limen notes check, for, and baseline accept a directory holding .limen/limen.json",
			`check={trim(notesCheckRes.stdout)}; for={trim(notesForRes.stdout)}`
		)

		local briefCheckRes = limen({ "brief", "check", f.brief, "--target", f.repo })
		report(
			briefCheckRes.ok and string.find(briefCheckRes.stdout, "brief say-hello checks against target sample", 1, true) ~= nil,
			"limen brief check --target accepts a directory holding .limen/limen.json",
			trim(briefCheckRes.stdout .. briefCheckRes.stderr)
		)

		if runtime.lacks.spawn then
			runtime.print(`skip  limen queue run --target <dir>: {runtime.name} cannot start and watch processes, so this runs on Lune`)
		else
			local wfFile = sprintWorkflow(f.base)
			local runsDir = `{f.base}/queue-runs`
			local queueRes = runtime.run(
				runtime.executable,
				{
					"run",
					`{ROOT}/tests/queue-child.luau`,
					f.limenRoot,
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
				{ env = { LIMEN_PERSON = "", LIMEN_TEST_WORKFLOW = wfFile } }
			)
			report(
				queueRes.ok and string.find(queueRes.stdout, "1 accepted, 0 stopped, 0 waiting", 1, true) ~= nil,
				"limen queue run --target accepts a directory holding .limen/limen.json",
				trim(string.sub(queueRes.stdout .. queueRes.stderr, -300))
			)
			cleanupWorktrees(runsDir)
		end

		workspace.remove(runtime, f.base)
	end
end
