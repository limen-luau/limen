--!strict
-- Seated packs: a target seats packs under `seats`, each key `limen/<name>`
-- naming `packs/<name>` in limen's repository, and the commands gate runs every
-- check of every seated pack after the target's own checks, in key order,
-- from the worktree, with settings written beside the snapshot outside the
-- worktree.
--
-- Run from tests/run or tests/only seats.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local FIXTURE_PACK = `{ROOT}/tests/fixtures/seats/packs/settings-gate`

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

local function norm(path: string): string
	return string.lower(schema.locate.normalize(path))
end

local function installSeatPack(rootDir: string, packId: string, version: string?)
	local dest = `{rootDir}/packs/{packId}`
	fixtures.copyTree(FIXTURE_PACK, dest)
	local manifest = runtime.jsonDecode(runtime.readFile(`{dest}/pack.json`)) :: { [string]: any }
	manifest.id = packId
	if version then
		manifest.version = version
	end
	write(`{dest}/pack.json`, manifest)
	if not runtime.isFile(`{rootDir}/.luaurc`) then
		write(`{rootDir}/.luaurc`, { aliases = { runtime = `{ROOT}/src/runtime` } })
	end
end

local function commandsWorkflow(base: string): string
	local file = `{base}/sprint-seats.json`
	write(file, {
		extends = fixtures.SPRINT,
		remove = { "setup", "preflight", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
		patch = {
			worktree = { next = "implement" },
			implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
			commit = { next = "review" },
		},
	})
	return file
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

local function commandsCheckOf(view: workflow.View): workflow.CheckRecord?
	local implRec = visit(view, "implement")
	for _, check in (implRec and implRec.checks) or {} do
		if check.node == "commands" then
			return check
		end
	end
	return nil
end

local function cleanupView(view: workflow.View)
	local tree = view.checkpoint.state.worktree
	if tree then
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
end

return function(report: Report)
	local impl = shared.registry()

	-- 1. Fixture pack loads with its check, and schema.load.seats refuses a version mismatch naming both versions.
	do
		local loaded, packIssues = schema.load.pack(FIXTURE_PACK, { person = false })
		local firstCheck = if loaded then loaded.checks[1] else nil
		report(
			loaded ~= nil
				and #loaded.checks == 1
				and firstCheck ~= nil
				and firstCheck.id == "policy-check"
				and firstCheck.claim == "The seated settings check passes",
			"fixture pack under tests/fixtures/ validates and exposes its declared check",
			if loaded then `checks={#loaded.checks}, id={if firstCheck then firstCheck.id else "none"}` else table.concat(packIssues, "; ")
		)

		local base = scratch("seats-version")
		installSeatPack(base, "settings-gate", "0.1.0")
		local target: schema.Target = {
			id = "example",
			path = ".",
			pack = "base@0.2.0",
			seats = {
				["limen/settings-gate"] = {
					version = "0.2.0",
					settings = { fail = false },
					notes = "Written for a newer pack version",
				},
			},
		}
		local seats, seatIssues = schema.load.seats(target, { root = base })
		local joined = table.concat(seatIssues, "; ")
		report(
			seats == nil
				and string.find(joined, "0.2.0", 1, true) ~= nil
				and string.find(joined, "0.1.0", 1, true) ~= nil,
			"schema.load.seats refuses a version mismatch, naming both the seat's version and the pack's version",
			joined
		)

		-- limen validate refuses a target whose seated pack version mismatches.
		fixtures.copyTree(`{ROOT}/packs/base`, `{base}/packs/base`)
		local targetFile = `{base}/targets/example.json`
		write(targetFile, {
			id = "example",
			path = ".",
			pack = "base@0.2.0",
			seats = {
				["limen/settings-gate"] = {
					version = "0.2.0",
					settings = { fail = false },
				},
			},
		})
		local valRes = runtime.run(
			runtime.executable,
			{ "run", `{ROOT}/limen.luau`, "validate", targetFile },
			{ cwd = base, env = { LIMEN_PERSON = "" } }
		)
		local valOut = string.gsub(valRes.stdout .. valRes.stderr, "%s+$", "")
		report(
			not valRes.ok
				and string.find(valOut, "0.2.0", 1, true) ~= nil
				and string.find(valOut, "0.1.0", 1, true) ~= nil,
			"limen validate refuses a target with a seat version mismatch, naming both versions",
			valOut
		)
		workspace.remove(runtime, base)
	end

	-- 2. Seated check passing on a sprint fixture: summary counts seated checks
	--    apart, details list each with its seat, settings file is written beside
	--    the snapshot outside the worktree, and plug runs from the worktree.
	do
		local sf = fixtures.new(nil, {
			checks = {
				{ id = "hello-present", cwd = ".", run = { "sh", "-c", "test -f src/hello.txt" } },
			},
		})
		installSeatPack(sf.root, "settings-gate", "0.1.0")
		local recordFile = `{sf.base}/plug-pass-log.jsonl`
		local targetPath = `{sf.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["limen/settings-gate"] = {
				version = "0.1.0",
				settings = {
					fail = false,
					summary = "all seated rules hold",
					label = "pass-run",
					recordFile = recordFile,
				},
				notes = "Seat settings-gate for passing check test.",
			},
		}
		write(targetPath, targetData)

		local wfFile = commandsWorkflow(sf.base)
		local started = shared.start(sf, "interactive", wfFile, impl)
		local driven = shared.drive(started.dir, "good", impl)
		local cmdCheck = commandsCheckOf(driven)
		local details: any = if cmdCheck then cmdCheck.details else nil
		local seatedEntry = if details and typeof(details.seated) == "table" then details.seated[1] else nil
		local wt = driven.checkpoint.state.worktree
		local logged = if runtime.isFile(recordFile) then runtime.jsonDecode(runtime.readFile(recordFile)) :: any else {}
		local expectedSnapDir = `{driven.dir}/snapshots`
		local settingsFile = if seatedEntry then seatedEntry.settings else ""
		local wtStatus = if wt then fixtures.git(wt.dir, { "status", "--short" }).stdout else ""
		local settingsInWt = wt ~= nil and string.find(norm(settingsFile), norm(wt.dir), 1, true) == 1
		local settingsBesideSnap = settingsFile ~= ""
			and norm(schema.locate.parentDir(settingsFile)) == norm(expectedSnapDir)
			and runtime.isFile(settingsFile)

		report(
			driven.checkpoint.status == "awaiting"
				and driven.awaiting ~= nil
				and driven.awaiting.node == "review"
				and visit(driven, "commit") ~= nil
				and cmdCheck ~= nil
				and cmdCheck.ok
				and string.find(cmdCheck.summary, "1 target check(s) passed", 1, true) ~= nil
				and string.find(cmdCheck.summary, "1 seated check(s) passed", 1, true) ~= nil
				and seatedEntry ~= nil
				and seatedEntry.seat == "limen/settings-gate"
				and seatedEntry.id == "policy-check"
				and seatedEntry.ok == true
				and seatedEntry.summary == "all seated rules hold",
			"a seated pack's check passing passes commands on a sprint fixture, counts seated checks apart, and lists its seat in details",
			if cmdCheck then cmdCheck.summary else "missing commands check"
		)
		report(
			settingsBesideSnap
				and not settingsInWt
				and norm(logged.cwd or "") == norm(wt.dir)
				and norm(logged.settings or "") == norm(settingsFile)
				and norm(logged.snapshot or "") == norm(`{expectedSnapDir}/commands-1.json`)
				and string.find(wtStatus, ".settings.json", 1, true) == nil,
			"the settings file is written outside the worktree beside the snapshot and the plug runs from the worktree",
			`settings={settingsFile}; snapDir={expectedSnapDir}; cwd={tostring(logged.cwd)}`
		)
		cleanupView(driven)
		workspace.remove(runtime, sf.base)
	end

	-- 3. Seated check failing (exit 1) on a sprint fixture, with summary and
	--    findings, plus multiple seated packs running in sorted key order.
	do
		local sf = fixtures.new(nil)
		installSeatPack(sf.root, "a-gate", "0.1.0")
		installSeatPack(sf.root, "z-gate", "0.1.0")
		local recordFile = `{sf.base}/order-log.jsonl`
		local targetPath = `{sf.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["limen/z-gate"] = {
				version = "0.1.0",
				settings = {
					fail = true,
					summary = "z-gate found two issues",
					findings = { "first seated finding", "second seated finding" },
					label = "z-gate",
					recordFile = recordFile,
				},
			},
			["limen/a-gate"] = {
				version = "0.1.0",
				settings = {
					fail = false,
					summary = "a-gate clean",
					label = "a-gate",
					recordFile = recordFile,
				},
			},
		}
		write(targetPath, targetData)

		local wfFile = commandsWorkflow(sf.base)
		local started = shared.start(sf, "interactive", wfFile, impl)
		local driven = shared.drive(started.dir, "good", impl)
		local implRec = visit(driven, "implement")
		local cmdCheck = commandsCheckOf(driven)
		local details: any = if cmdCheck then cmdCheck.details else nil
		local seated: { any } = if details and typeof(details.seated) == "table" then details.seated else {}
		local implDetails: any = if implRec then implRec.details else nil
		local feedbackText = if implDetails and typeof(implDetails.feedback) == "table"
			then table.concat(implDetails.feedback, "\n")
			else ""
		local runOrder: { string } = {}
		if runtime.isFile(recordFile) then
			for line in string.gmatch(runtime.readFile(recordFile), "[^\r\n]+") do
				local decoded = runtime.jsonDecode(line) :: any
				table.insert(runOrder, tostring(decoded.label))
			end
		end

		report(
			driven.checkpoint.status == "awaiting"
				and driven.awaiting ~= nil
				and driven.awaiting.node == "review"
				and visit(driven, "commit") == nil
				and cmdCheck ~= nil
				and not cmdCheck.ok
				and #seated == 2
				and seated[1].seat == "limen/a-gate"
				and seated[1].ok == true
				and seated[2].seat == "limen/z-gate"
				and seated[2].ok == false
				and seated[2].code == 1
				and seated[2].summary == "z-gate found two issues"
				and #seated[2].findings == 2
				and seated[2].findings[1] == "first seated finding"
				and seated[2].findings[2] == "second seated finding"
				and table.concat(runOrder, ",") == "a-gate,z-gate"
				and string.find(cmdCheck.summary, "1 of 2 seated check(s) failed (limen/z-gate:policy-check)", 1, true) ~= nil
				and string.find(cmdCheck.summary, "z-gate found two issues", 1, true) ~= nil
				and string.find(feedbackText, "first seated finding", 1, true) ~= nil
				and string.find(feedbackText, "second seated finding", 1, true) ~= nil,
			"a failing seated check fails the commands gate and run in key order with its summary and findings",
			`order={table.concat(runOrder, ",")}; summary={if cmdCheck then cmdCheck.summary else "missing"}`
		)
		cleanupView(driven)
		workspace.remove(runtime, sf.base)
	end

	-- 4. Version mismatch refused on a sprint fixture, naming both versions
	--    (both at implement open and in the commands gate when pinned after open).
	do
		local sf = fixtures.new(nil)
		installSeatPack(sf.root, "settings-gate", "0.1.0")
		local targetPath = `{sf.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["limen/settings-gate"] = {
				version = "9.9.9",
				settings = { fail = false },
			},
		}
		write(targetPath, targetData)

		local wfFile = commandsWorkflow(sf.base)
		local started = shared.start(sf, "interactive", wfFile, impl)
		local implRec = visit(started, "implement")
		report(
			started.checkpoint.status == "awaiting"
				and started.awaiting ~= nil
				and started.awaiting.node == "review"
				and visit(started, "commit") == nil
				and implRec ~= nil
				and implRec.status == "failed"
				and string.find(implRec.summary, "9.9.9", 1, true) ~= nil
				and string.find(implRec.summary, "0.1.0", 1, true) ~= nil,
			"a seat version mismatch fails implement before any session starts, naming both versions",
			if implRec then implRec.summary else "missing implement record"
		)
		cleanupView(started)
		workspace.remove(runtime, sf.base)

		-- When the version pin drifts after implement opens, commands also refuses it.
		local sf2 = fixtures.new(nil)
		installSeatPack(sf2.root, "settings-gate", "0.1.0")
		local targetPath2 = `{sf2.root}/targets/example.json`
		local targetData2 = runtime.jsonDecode(runtime.readFile(targetPath2)) :: { [string]: any }
		targetData2.seats = {
			["limen/settings-gate"] = {
				version = "0.1.0",
				settings = { fail = false },
			},
		}
		write(targetPath2, targetData2)

		local wfFile2 = commandsWorkflow(sf2.base)
		local started2 = shared.start(sf2, "interactive", wfFile2, impl)
		targetData2.seats["limen/settings-gate"].version = "9.9.9"
		write(targetPath2, targetData2)
		local driven = shared.drive(started2.dir, "good", impl)
		local cmdCheck = commandsCheckOf(driven)
		report(
			driven.checkpoint.status == "awaiting"
				and driven.awaiting ~= nil
				and driven.awaiting.node == "review"
				and visit(driven, "commit") == nil
				and cmdCheck ~= nil
				and not cmdCheck.ok
				and string.find(cmdCheck.summary, "9.9.9", 1, true) ~= nil
				and string.find(cmdCheck.summary, "0.1.0", 1, true) ~= nil,
			"a seat version mismatch fails the commands gate on a sprint fixture, naming both versions",
			if cmdCheck then cmdCheck.summary else "missing commands check"
		)
		cleanupView(driven)
		workspace.remove(runtime, sf2.base)
	end

	-- 5. A seat in a fixture project's `.limen/limen.json` (worktree holds no `.limen/limen.json`).
	do
		local base = scratch("seats-project")
		local limenRoot = `{base}/limen-root`
		local repo = `{base}/sample-project`
		workspace.makeDirs(runtime :: any, `{limenRoot}/targets`)
		fixtures.copyTree(`{ROOT}/packs/base`, `{limenRoot}/packs/base`)
		fixtures.copyTree(`{ROOT}/schemas`, `{limenRoot}/schemas`)
		installSeatPack(limenRoot, "settings-gate", "0.1.0")

		write(`{repo}/.gitignore`, ".limen/\n.artifacts/\n")
		write(`{repo}/src/hello.txt`, "hello\n")
		write(`{repo}/docs/guide.md`, "# Guide\n")
		write(`{repo}/build.luau`, 'print("BUILD-OK")\n')
		write(`{repo}/README.md`, "# Sample\n")
		fixtures.git(repo, { "init", "-q", "-b", "main" })
		fixtures.git(repo, { "config", "user.name", "Fixture" })
		fixtures.git(repo, { "config", "user.email", "fixture@example.invalid" })
		fixtures.git(repo, { "add", "." })
		fixtures.git(repo, { "commit", "-q", "-m", "feat: add sample project" })

		local packDir = `{repo}/.limen/packs/sample`
		write(`{packDir}/pack.json`, {
			id = "sample",
			version = "0.1.0",
			extends = { "base@0.2.0" },
			roles = { "roles/engineer.json", "roles/technical-writer.json" },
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

		local seatFile = `{repo}/.limen/limen.json`
		write(seatFile, {
			id = "sample",
			pack = "./packs/sample",
			worktrees = "../{id}-runs",
			env = { EXAMPLE_MARK = "{worktree}/mark" },
			seats = {
				["limen/settings-gate"] = {
					version = "0.1.0",
					settings = {
						fail = true,
						summary = "project seat blocked sprint",
						findings = { "project-level setting triggered failure" },
					},
					notes = "Seated from the project's own .limen/limen.json.",
				},
			},
		})

		local briefText = (string.gsub(runtime.readFile(`{fixtures.DIR}/brief.md`), "\ntarget: example", "\ntarget: sample", 1))
		local briefFile = `{repo}/.artifacts/briefs/queued/say-hello.md`
		write(briefFile, briefText)

		local wfFile = commandsWorkflow(base)
		local created = workflow.create({
			file = wfFile,
			root = limenRoot,
			runs = `{base}/runs`,
			inputs = { brief = briefFile },
			policy = "interactive",
			implementations = impl,
		})
		workflow.resume({ dir = created.dir, implementations = impl })
		local driven = shared.drive(created.dir, "good", impl)
		local wt = driven.checkpoint.state.worktree
		local wtHasSeat = wt ~= nil and runtime.isFile(`{wt.dir}/.limen/limen.json`)
		local cmdCheck = commandsCheckOf(driven)
		local details: any = if cmdCheck then cmdCheck.details else nil
		local seatedEntry = if details and typeof(details.seated) == "table" then details.seated[1] else nil

		report(
			not wtHasSeat
				and driven.checkpoint.status == "awaiting"
				and driven.awaiting ~= nil
				and driven.awaiting.node == "review"
				and visit(driven, "commit") == nil
				and cmdCheck ~= nil
				and not cmdCheck.ok
				and seatedEntry ~= nil
				and seatedEntry.seat == "limen/settings-gate"
				and seatedEntry.summary == "project seat blocked sprint"
				and seatedEntry.findings[1] == "project-level setting triggered failure",
			"a seat in a fixture project's .limen/limen.json runs via {settings} even though the worktree holds no .limen/limen.json",
			`wtHasSeat={tostring(wtHasSeat)}; summary={if cmdCheck then cmdCheck.summary else "missing"}`
		)
		cleanupView(driven)
		workspace.remove(runtime, base)
	end

	-- 6. A plug exiting 2 is reported as "the check could not run" with stderr as findings.
	do
		local sf = fixtures.new(nil)
		installSeatPack(sf.root, "settings-gate", "0.1.0")
		local targetPath = `{sf.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["limen/settings-gate"] = {
				version = "0.1.0",
				settings = {
					exitCode = 2,
					stderr = "broken dependency\nmissing configuration",
				},
			},
		}
		write(targetPath, targetData)

		local wfFile = commandsWorkflow(sf.base)
		local started = shared.start(sf, "interactive", wfFile, impl)
		local driven = shared.drive(started.dir, "good", impl)
		local implRec = visit(driven, "implement")
		local cmdCheck = commandsCheckOf(driven)
		local details: any = if cmdCheck then cmdCheck.details else nil
		local seatedEntry = if details and typeof(details.seated) == "table" then details.seated[1] else nil
		local implDetails: any = if implRec then implRec.details else nil
		local feedbackText = if implDetails and typeof(implDetails.feedback) == "table"
			then table.concat(implDetails.feedback, "\n")
			else ""

		report(
			driven.checkpoint.status == "awaiting"
				and driven.awaiting ~= nil
				and driven.awaiting.node == "review"
				and visit(driven, "commit") == nil
				and cmdCheck ~= nil
				and not cmdCheck.ok
				and seatedEntry ~= nil
				and seatedEntry.seat == "limen/settings-gate"
				and seatedEntry.ok == false
				and seatedEntry.code == 2
				and seatedEntry.summary == "the check could not run"
				and #seatedEntry.findings == 2
				and seatedEntry.findings[1] == "broken dependency"
				and seatedEntry.findings[2] == "missing configuration"
				and string.find(cmdCheck.summary, "the check could not run", 1, true) ~= nil
				and string.find(feedbackText, "broken dependency", 1, true) ~= nil
				and string.find(feedbackText, "missing configuration", 1, true) ~= nil
				and string.find(feedbackText, "ignored stdout", 1, true) == nil,
			'a seated plug exiting 2 fails commands as "the check could not run" with stderr lines as findings',
			if cmdCheck then cmdCheck.summary else "missing commands check"
		)
		cleanupView(driven)
		workspace.remove(runtime, sf.base)
	end
end
