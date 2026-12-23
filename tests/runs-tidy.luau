--!strict
-- Ending a run removes its worktree while keeping its branch (saving
-- uncommitted tracked edits and untracked non-ignored files outside `.limen/`
-- into the run directory, named in the record, and deleting the branch only
-- when its head is already in base); `limen runs` lists runs and orphan `limen/*`
-- branches; `limen runs prune` tidies ended worktrees and merged `limen/*`
-- branches without touching active runs; and `limen runs open <id>` restores a
-- removed worktree on its branch. Run from tests/run or tests/only runs-tidy.

local fixtures = require("./fixtures/sprint/fixture")
local record = require("@planning/record")
local runs = require("@runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local git = fixtures.git

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function branchExists(repo: string, branch: string): boolean
	return git(repo, { "show-ref", "--verify", "--quiet", `refs/heads/{branch}` }).ok
end

local function writeBrief(f: fixtures.Fixture, id: string, title: string): string
	local text = runtime.readFile(`{fixtures.DIR}/brief.md`)
	text = string.gsub(text, "id: say%-hello", `id: {id}`, 1) :: string
	text = string.gsub(text, "# Say hello to the world", `# {title}`, 1) :: string
	local dir = `{f.repo}/{f.layout.root}/{f.layout.briefs}/queued`
	workspace.makeDirs(runtime :: any, dir)
	local file = `{dir}/{id}.md`
	runtime.writeFile(file, text)
	return file
end

local function startBrief(
	f: fixtures.Fixture,
	briefFile: string,
	wfFile: string,
	policy: workflow.Mode,
	impl: workflow.Implementations
): workflow.View
	local created = workflow.create({
		file = wfFile,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = briefFile },
		policy = policy,
		implementations = impl,
	})
	workflow.resume({ dir = created.dir, implementations = impl })
	return workflow.read(created.dir)
end

local function findEntry(entries: { runs.Entry }, id: string): runs.Entry?
	for _, entry in entries do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

return function(report: Report)
	local impl = shared.registry()
	local f = fixtures.new(nil)
	local runsDir = `{f.base}/runs`
	local targetFile = `{f.root}/targets/example.json`
	local target = schema.load.target(targetFile) :: schema.Target

	-- Add a .gitignore rule so we can assert gitignored files are not copied.
	runtime.writeFile(`{f.repo}/.gitignore`, "ignored.tmp\n.artifacts/\n")
	git(f.repo, { "add", ".gitignore" })
	git(f.repo, { "commit", "-q", "-m", "chore: ignore temporary build outputs" })

	local wfFile = shared.implementOnlyWorkflow(f, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })

	-- 1. Accepted run (integrate = "branch"): ending removes worktree, keeps branch.
	local acceptedStart = startBrief(f, f.brief, wfFile, "chained", impl)
	local acceptedView = shared.drive(acceptedStart.dir, "good", impl)
	local acceptedId = acceptedView.run.id
	local acceptedWt = acceptedView.checkpoint.state.worktree
	local acceptedBranch = acceptedWt.branch :: string
	report(
		acceptedView.checkpoint.status == "finished"
			and not runtime.isDir(acceptedWt.dir)
			and branchExists(f.repo, acceptedBranch),
		"ending an accepted run removes its worktree and keeps its branch",
		`status={acceptedView.checkpoint.status}; dirExists={tostring(runtime.isDir(acceptedWt.dir))}; branchExists={tostring(branchExists(f.repo, acceptedBranch))}`
	)

	-- 2. Stopped run holding a commit, a tracked edit, an untracked file,
	--    plus a gitignored file and a .limen/ file (both excluded from saving).
	local stoppedBrief = writeBrief(f, "stopped-work", "Work that stops mid-way")
	local stoppedStart = startBrief(f, stoppedBrief, wfFile, "interactive", impl)
	local stoppedPaused = shared.drive(stoppedStart.dir, "good", impl)
	local stoppedId = stoppedPaused.run.id
	local stoppedWt = stoppedPaused.checkpoint.state.worktree
	local stoppedBranch = stoppedWt.branch :: string
	runtime.writeFile(`{stoppedWt.dir}/src/hello.txt`, "hello, edited after commit\n")
	workspace.makeDirs(runtime :: any, `{stoppedWt.dir}/notes`)
	runtime.writeFile(`{stoppedWt.dir}/notes/scratch.txt`, "untracked note to keep\n")
	runtime.writeFile(`{stoppedWt.dir}/ignored.tmp`, "gitignored output\n")
	workspace.makeDirs(runtime :: any, `{stoppedWt.dir}/.limen/local`)
	runtime.writeFile(`{stoppedWt.dir}/.limen/local/internal.txt`, "limen internal file\n")

	local stoppedView = workflow.resume({
		dir = stoppedPaused.dir,
		stop = true,
		reason = "stopped with uncommitted edits",
		implementations = impl,
	}) :: workflow.View
	local patchFile = `{stoppedView.dir}/uncommitted/tracked.patch`
	local untrackedCopy = `{stoppedView.dir}/uncommitted/untracked/notes/scratch.txt`
	local ignoredCopy = `{stoppedView.dir}/uncommitted/untracked/ignored.tmp`
	local limenCopy = `{stoppedView.dir}/uncommitted/untracked/.limen/local/internal.txt`
	local patchText = if runtime.isFile(patchFile) then runtime.readFile(patchFile) else ""
	local untrackedText = if runtime.isFile(untrackedCopy) then runtime.readFile(untrackedCopy) else ""
	report(
		stoppedView.checkpoint.status == "stopped"
			and not runtime.isDir(stoppedWt.dir)
			and branchExists(f.repo, stoppedBranch),
		"ending a stopped run with uncommitted changes removes its worktree and keeps its branch",
		`status={stoppedView.checkpoint.status}; dirExists={tostring(runtime.isDir(stoppedWt.dir))}; branchExists={tostring(branchExists(f.repo, stoppedBranch))}`
	)
	report(
		runtime.isFile(patchFile)
			and string.find(patchText, "hello, edited after commit", 1, true) ~= nil
			and string.find(patchText, ".limen", 1, true) == nil
			and untrackedText == "untracked note to keep\n"
			and not runtime.isFile(ignoredCopy)
			and not runtime.isFile(limenCopy),
		"uncommitted tracked edits and non-ignored untracked files are saved in the run directory, excluding .limen/ and gitignored files",
		`patch={tostring(runtime.isFile(patchFile))}; untracked={tostring(runtime.isFile(untrackedCopy))}; ignored={tostring(runtime.isFile(ignoredCopy))}; limen={tostring(runtime.isFile(limenCopy))}`
	)
	local stoppedRecordPath = (stoppedView.run.pins :: any).record
	local stoppedRecordMd = if typeof(stoppedRecordPath) == "string" and runtime.isFile(stoppedRecordPath)
		then runtime.readFile(stoppedRecordPath)
		else ""
	local stoppedRecordJson = if runtime.isFile(`{stoppedView.dir}/record.json`)
		then runtime.readFile(`{stoppedView.dir}/record.json`)
		else ""
	local rebuiltJson = runtime.jsonEncode(record.build(workflow.read(stoppedView.dir), "record")) .. "\n"
	report(
		string.find(stoppedRecordMd, "## Uncommitted changes", 1, true) ~= nil
			and string.find(stoppedRecordMd, "uncommitted/tracked.patch", 1, true) ~= nil
			and string.find(stoppedRecordMd, "uncommitted/untracked", 1, true) ~= nil
			and string.find(stoppedRecordMd, "notes/scratch.txt", 1, true) ~= nil
			and stoppedRecordJson == rebuiltJson,
		"the stopped run's record names where the uncommitted changes were saved, and record.json rebuilds identically",
		`hasSection={tostring(string.find(stoppedRecordMd, "## Uncommitted changes", 1, true) ~= nil)}; sameJson={tostring(stoppedRecordJson == rebuiltJson)}`
	)

	-- 3. A run still waiting at review (interactive), plus an orphan limen/*
	--    branch already in base and an unrelated non-limen branch.
	local waitingBrief = writeBrief(f, "waiting-work", "Work waiting on a person")
	local waitingStart = startBrief(f, waitingBrief, wfFile, "interactive", impl)
	local waitingView = shared.drive(waitingStart.dir, "good", impl)
	local waitingId = waitingView.run.id
	local waitingWt = waitingView.checkpoint.state.worktree
	local waitingBranch = waitingWt.branch :: string
	git(f.repo, { "branch", "limen/orphan-merged", "main" })
	git(f.repo, { "branch", "feature/untouched", "main" })

	-- 4. `runs` lists all four correctly and excludes branches outside `limen/*`.
	local listed = runs.list(target, targetFile, f.repo, runsDir)
	local accEntry = findEntry(listed, acceptedId)
	local stopEntry = findEntry(listed, stoppedId)
	local waitEntry = findEntry(listed, waitingId)
	local orphanEntry = findEntry(listed, "orphan-merged")
	local nonLimenEntry = findEntry(listed, "feature/untouched")
	report(
		#listed == 4
			and accEntry ~= nil
			and accEntry.brief == "say-hello"
			and accEntry.outcome == "accepted"
			and accEntry.branch == acceptedBranch
			and accEntry.ahead == 1
			and accEntry.inBase == false
			and accEntry.worktree == false
			and stopEntry ~= nil
			and stopEntry.brief == "stopped-work"
			and stopEntry.outcome == "stopped"
			and stopEntry.branch == stoppedBranch
			and stopEntry.ahead == 1
			and stopEntry.inBase == false
			and stopEntry.worktree == false
			and waitEntry ~= nil
			and waitEntry.brief == "waiting-work"
			and waitEntry.outcome == "waiting"
			and waitEntry.branch == waitingBranch
			and waitEntry.ahead == 1
			and waitEntry.inBase == false
			and waitEntry.worktree == true
			and orphanEntry ~= nil
			and orphanEntry.brief == nil
			and orphanEntry.outcome == "orphan"
			and orphanEntry.branch == "limen/orphan-merged"
			and orphanEntry.ahead == 0
			and orphanEntry.inBase == true
			and orphanEntry.worktree == false
			and nonLimenEntry == nil,
		"runs lists accepted, stopped, waiting, and orphan entries with brief, outcome, branch, commits ahead, in-base, and worktree state",
		runs.render(target.id, f.repo, listed)
	)

	-- 5. `open` restores the accepted run's removed worktree on its branch.
	local openedMsg, openErr = runs.open(acceptedId, f.root, runsDir, { cliRoot = f.root })
	local openedBranch = trim(git(acceptedWt.dir, { "rev-parse", "--abbrev-ref", "HEAD" }).stdout)
	local reopenedHello = if runtime.isFile(`{acceptedWt.dir}/src/hello.txt`)
		then runtime.readFile(`{acceptedWt.dir}/src/hello.txt`)
		else ""
	local listedAfterOpen = runs.list(target, targetFile, f.repo, runsDir)
	local accAfterOpen = findEntry(listedAfterOpen, acceptedId)
	report(
		openedMsg ~= nil
			and openErr == nil
			and runtime.isDir(acceptedWt.dir)
			and openedBranch == acceptedBranch
			and string.find(reopenedHello, "hello, world", 1, true) ~= nil
			and accAfterOpen ~= nil
			and accAfterOpen.worktree == true,
		"runs open restores a removed worktree at its usual directory on its branch with its committed work",
		openedMsg or tostring(openErr)
	)

	-- 6. `prune` removes the reopened ended worktree, deletes the orphan branch
	--    already in base, and leaves the waiting run and non-limen branch untouched.
	local actions, pruneErrs = runs.prune(target, targetFile, f.repo, runsDir)
	local actionsText = table.concat(actions, "\n")
	report(
		#pruneErrs == 0
			and not runtime.isDir(acceptedWt.dir)
			and branchExists(f.repo, acceptedBranch)
			and runtime.isDir(waitingWt.dir)
			and branchExists(f.repo, waitingBranch)
			and not branchExists(f.repo, "limen/orphan-merged")
			and branchExists(f.repo, "feature/untouched")
			and string.find(actionsText, `removed worktree for {acceptedId}`, 1, true) ~= nil
			and string.find(actionsText, "deleted branch limen/orphan-merged", 1, true) ~= nil,
		"prune removes ended worktrees, deletes orphan limen/* branches already in base, prints each action, and never touches waiting runs or non-limen branches",
		actionsText .. (if #pruneErrs > 0 then "\nerrors: " .. table.concat(pruneErrs, "; ") else "")
	)

	-- Reopen again after prune to verify `open` still works on the kept branch.
	local reopenedAgain, reopenErr = runs.open(acceptedId, f.root, runsDir, { cliRoot = f.root })
	report(
		reopenedAgain ~= nil and reopenErr == nil and runtime.isDir(acceptedWt.dir),
		"open restores the worktree again after prune removed it",
		reopenedAgain or tostring(reopenErr)
	)
	workspace.retireWorktree(runtime :: any, {
		checkout = f.repo,
		dir = acceptedWt.dir,
		branch = acceptedBranch,
		base = "main",
		runDir = acceptedView.dir,
	})

	-- 7. A branch whose head is already in base is deleted with the worktree on ending.
	local zeroBrief = writeBrief(f, "already-in-base", "Stopped before committing")
	local zeroStart = startBrief(f, zeroBrief, wfFile, "interactive", impl)
	local zeroWt = zeroStart.checkpoint.state.worktree
	local zeroBranch = zeroWt.branch :: string
	local zeroEnded = workflow.resume({
		dir = zeroStart.dir,
		stop = true,
		reason = "stopped with no commits",
		implementations = impl,
	}) :: workflow.View
	report(
		zeroEnded.checkpoint.status == "stopped"
			and not runtime.isDir(zeroWt.dir)
			and not branchExists(f.repo, zeroBranch),
		"a branch whose head is already in the target's base branch is deleted with its worktree on ending",
		`dirExists={tostring(runtime.isDir(zeroWt.dir))}; branchExists={tostring(branchExists(f.repo, zeroBranch))}`
	)

	-- 8. Safety traps: never force-remove when saving fails, delete any
	--    surviving worktree directory git unregistered, and warn naming the
	--    folder if deleting it also fails.
	local trapDir = `{workspace.worktreesOf(f.repo, target, runtime.env) :: string}/trap-save`
	local trapWt = workspace.addWorktree(runtime :: any, {
		checkout = f.repo,
		base = "main",
		dir = trapDir,
		branch = "limen/trap-save",
	}) :: workspace.Worktree
	runtime.writeFile(`{trapWt.dir}/src/hello.txt`, "unsaved edit\n")
	local failWriteTools = {
		isFile = runtime.isFile,
		isDir = runtime.isDir,
		makeDir = runtime.makeDir,
		removeDir = runtime.removeDir,
		readFile = runtime.readFile,
		writeFile = function(_path: string, _contents: string)
			error("disk full")
		end,
		run = runtime.run,
		env = runtime.env,
		os = runtime.os,
	}
	local refusedRetire, refusedErr = workspace.retireWorktree(failWriteTools :: any, {
		checkout = f.repo,
		dir = trapWt.dir,
		branch = trapWt.branch,
		base = "main",
		runDir = `{f.base}/trap-run`,
	})
	report(
		refusedRetire == nil
			and string.find(refusedErr or "", "could not save uncommitted changes", 1, true) ~= nil
			and runtime.isDir(trapWt.dir),
		"retireWorktree refuses to force-remove a dirty worktree if saving uncommitted changes fails",
		tostring(refusedErr)
	)

	-- Simulate git unregistering a worktree while leaving its directory behind.
	local surviveTools = {
		isFile = runtime.isFile,
		isDir = runtime.isDir,
		makeDir = runtime.makeDir,
		removeDir = runtime.removeDir,
		readFile = runtime.readFile,
		writeFile = runtime.writeFile,
		run = function(program: string, args: { string }, opts: { cwd: string?, env: { [string]: string }? }?)
			local res = runtime.run(program, args, opts)
			if program == "git" and table.find(args, "remove") ~= nil then
				workspace.makeDirs(runtime :: any, `{trapWt.dir}/leftover`)
				runtime.writeFile(`{trapWt.dir}/leftover/file.txt`, "leftover\n")
				return {
					ok = false,
					code = 1,
					stdout = "",
					stderr = `error: failed to delete '{trapWt.dir}': Directory not empty\n`,
				}
			end
			return res
		end,
		env = runtime.env,
		os = runtime.os,
	}
	local survivedRes, survivedErr = workspace.retireWorktree(surviveTools :: any, {
		checkout = f.repo,
		dir = trapWt.dir,
		branch = trapWt.branch,
		base = "main",
		runDir = `{f.base}/trap-run`,
	})
	report(
		survivedRes ~= nil
			and survivedErr == nil
			and survivedRes.removedWorktree
			and survivedRes.leftoverDir == nil
			and survivedRes.warning == nil
			and not runtime.isDir(trapWt.dir),
		"if git unregisters a worktree but its directory survives, retireWorktree deletes the folder with no warning",
		if survivedRes
			then `leftover={tostring(survivedRes.leftoverDir)}; warning={tostring(survivedRes.warning)}; dirExists={tostring(runtime.isDir(trapWt.dir))}`
			else tostring(survivedErr)
	)

	-- Simulate git unregistering a worktree and deleting the surviving directory also failing.
	local trapFailDir = `{workspace.worktreesOf(f.repo, target, runtime.env) :: string}/trap-delete-fail`
	local trapFailWt = workspace.addWorktree(runtime :: any, {
		checkout = f.repo,
		base = "main",
		dir = trapFailDir,
		branch = "limen/trap-delete-fail",
	}) :: workspace.Worktree
	local failDeleteTools = {
		isFile = runtime.isFile,
		isDir = runtime.isDir,
		makeDir = runtime.makeDir,
		removeDir = function(_path: string)
			error("permission denied")
		end,
		readFile = runtime.readFile,
		writeFile = runtime.writeFile,
		run = function(program: string, args: { string }, opts: { cwd: string?, env: { [string]: string }? }?)
			local res = runtime.run(program, args, opts)
			if program == "git" and table.find(args, "remove") ~= nil then
				workspace.makeDirs(runtime :: any, trapFailWt.dir)
			end
			return res
		end,
		env = runtime.env,
		os = runtime.os,
	}
	local failDeleteRes, failDeleteErr = workspace.retireWorktree(failDeleteTools :: any, {
		checkout = f.repo,
		dir = trapFailWt.dir,
		branch = trapFailWt.branch,
		base = "main",
		runDir = `{f.base}/trap-fail-run`,
	})
	local normalizedFailDir = workspace.normalize(trapFailWt.dir)
	report(
		failDeleteRes ~= nil
			and failDeleteErr == nil
			and failDeleteRes.leftoverDir == normalizedFailDir
			and runtime.isDir(trapFailWt.dir)
			and string.find(failDeleteRes.warning or "", normalizedFailDir, 1, true) ~= nil
			and string.find(failDeleteRes.warning or "", "could not be deleted", 1, true) ~= nil,
		"if deleting a surviving worktree directory also fails, retireWorktree warns naming the folder",
		if failDeleteRes then tostring(failDeleteRes.warning) else tostring(failDeleteErr)
	)
	workspace.remove(runtime, trapFailWt.dir)

	-- 9. End-to-end CLI invocation through `limen.luau runs` and `limen.luau runs prune`
	--    on a seated temp repository with an orphan branch.
	local cliRepo = `{f.base}/cli-seated`
	workspace.makeDirs(runtime :: any, `{cliRepo}/.limen/packs/cli-demo/roles`)
	git(cliRepo, { "init", "-q", "-b", "main" })
	git(cliRepo, { "config", "user.name", "Fixture" })
	git(cliRepo, { "config", "user.email", "fixture@example.invalid" })
	runtime.writeFile(`{cliRepo}/README.md`, "# Demo\n")
	git(cliRepo, { "add", "README.md" })
	git(cliRepo, { "commit", "-q", "-m", "chore: initial" })
	runtime.writeFile(
		`{cliRepo}/.limen/limen.json`,
		runtime.jsonEncode({ id = "cli-demo", pack = "./packs/cli-demo", worktrees = "../{id}-runs", integrate = "branch" })
	)
	runtime.writeFile(
		`{cliRepo}/.limen/packs/cli-demo/pack.json`,
		runtime.jsonEncode({
			id = "cli-demo",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = { "roles/engineer.json" },
		})
	)
	runtime.writeFile(
		`{cliRepo}/.limen/packs/cli-demo/roles/engineer.json`,
		runtime.jsonEncode({
			id = "engineer",
			label = "Engineer",
			audience = "Developers",
			owns = { ["cli-demo"] = { "**" } },
			reads = { targets = { ["cli-demo"] = { "**" } }, pack = runtime.jsonArray({}) },
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = {},
		})
	)
	git(cliRepo, { "branch", "limen/cli-orphan", "main" })

	local cliList = runtime.run(
		runtime.executable,
		{ "run", `{fixtures.ROOT}/limen.luau`, "runs", "--target", cliRepo },
		{ env = { LIMEN_PERSON = "" } }
	)
	local cliPrune = runtime.run(
		runtime.executable,
		{ "run", `{fixtures.ROOT}/limen.luau`, "runs", "prune", "--target", cliRepo },
		{ env = { LIMEN_PERSON = "" } }
	)
	report(
		cliList.ok
			and string.find(cliList.stdout, "cli-orphan", 1, true) ~= nil
			and string.find(cliList.stdout, "orphan", 1, true) ~= nil
			and cliPrune.ok
			and string.find(cliPrune.stdout, "deleted branch limen/cli-orphan", 1, true) ~= nil
			and not branchExists(cliRepo, "limen/cli-orphan"),
		"lune run limen runs and limen runs prune work end-to-end against a target directory",
		`list=({cliList.code}) {trim(cliList.stdout .. cliList.stderr)}; prune=({cliPrune.code}) {trim(cliPrune.stdout .. cliPrune.stderr)}`
	)

	-- Clean up waiting worktree and temp base.
	workspace.removeWorktree(runtime :: any, waitingWt, true)
	workspace.remove(runtime, f.base)
end
