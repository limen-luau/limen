--!strict
-- End-to-end verification of `limen workspace check` and `limen coordinate` using
-- temporary fixture targets and a temporary limen home holding scripted runs:
-- running runs, waiting human nodes with resume commands, accepted unlanded
-- runs with merge commands (dropped once merged), accepted runs lacking a
-- recorded head, queued briefs, typed document counts by kind and derived
-- status, in-place load error reporting, implicit workspace/single-target
-- discovery, schema validation for `--format json`, and strict read-only
-- behavior leaving every fixture untouched.
--
-- Run from tests/run or tests/only coordinate.

local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/+$", ""))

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
	local full = { "-c", "core.longpaths=true", "-C", dir }
	table.move(args, 1, #args, 5, full)
	return runtime.run("git", full)
end

local function initRepo(dir: string): string
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "add", "." })
	git(dir, {
		"-c",
		"user.name=Fixture",
		"-c",
		"user.email=fixture@example.invalid",
		"commit",
		"-q",
		"-m",
		"chore: initial fixture",
	})
	local rev = git(dir, { "rev-parse", "HEAD" })
	return (string.gsub(rev.stdout, "%s+$", ""))
end

local function makeBranchCommit(dir: string, branch: string, relFile: string, content: string, message: string): string
	local co = git(dir, { "checkout", "-q", "-b", branch, "main" })
	if not co.ok then
		error(`git checkout -b {branch} failed: {co.stderr}`, 0)
	end
	write(`{dir}/{relFile}`, content)
	git(dir, { "add", relFile })
	local committed = git(dir, {
		"-c",
		"user.name=Fixture",
		"-c",
		"user.email=fixture@example.invalid",
		"commit",
		"-q",
		"-m",
		message,
	})
	if not committed.ok then
		error(`git commit on {branch} failed: {committed.stderr}`, 0)
	end
	local sha = (string.gsub(git(dir, { "rev-parse", "HEAD" }).stdout, "%s+$", ""))
	local back = git(dir, { "checkout", "-q", "main" })
	if not back.ok then
		error(`git checkout main failed: {back.stderr}`, 0)
	end
	return sha
end

local function runLimen(args: { string }, options: { cwd: string?, env: { [string]: string }? }?): runtime.RunResult
	local argv = { "run", `{ROOT}/limen.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	local mergedEnv: { [string]: string } = { LIMEN_PERSON = "" }
	if options and options.env then
		for k, v in options.env do
			mergedEnv[k] = v
		end
	end
	return runtime.run(runtime.executable, argv, {
		cwd = (options and options.cwd) or ROOT,
		env = mergedEnv,
	})
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

-- Captures a deterministic content fingerprint of every file under `roots`
-- (skipping `.git/` internals, which we check via git refs/status separately).
local function treeFingerprint(roots: { string }): string
	local entries: { string } = {}
	local function walk(rootLabel: string, at: string, prefix: string)
		if not runtime.isDir(at) then
			return
		end
		local names = runtime.listDir(at)
		table.sort(names)
		for _, name in names do
			if name == ".git" then
				continue
			end
			local full = `{at}/{name}`
			local rel = if prefix == "" then name else `{prefix}/{name}`
			if runtime.isDir(full) then
				table.insert(entries, `D:{rootLabel}/{rel}`)
				walk(rootLabel, full, rel)
			elseif runtime.isFile(full) then
				table.insert(entries, `F:{rootLabel}/{rel}:{runtime.sha256(runtime.readFile(full))}`)
			end
		end
	end
	for idx, rootPath in roots do
		walk(tostring(idx), rootPath, "")
	end
	table.sort(entries)
	return runtime.sha256(table.concat(entries, "\n"))
end

local STATUS_PLUG_SCRIPT = table.concat({
	"--!strict",
	'local runtime = require("@limen/runtime")',
	"local docPath = runtime.args[1]",
	"local indexPath = runtime.args[2]",
	"local index = runtime.jsonDecode(runtime.readFile(indexPath)) :: { [string]: any }",
	"local current: { [string]: any }? = nil",
	"for _, entry in index.documents :: { any } do",
	"\tif entry.path == docPath then",
	"\t\tcurrent = entry",
	"\t\tbreak",
	"\tend",
	"end",
	"if not current then",
	'\truntime.print(runtime.jsonEncode({ status = "unknown" }))',
	"\truntime.exit(0)",
	"end",
	"local key = current.key",
	"for _, run in index.runs :: { any } do",
	"\tlocal fm = run.brief",
	'\tif typeof(fm) == "table" and fm.report == key then',
	'\t\tif run.outcome == "accepted" then',
	'\t\t\truntime.print(runtime.jsonEncode({ status = "done" }))',
	"\t\t\truntime.exit(0)",
	'\t\telseif run.outcome == "waiting" then',
	'\t\t\truntime.print(runtime.jsonEncode({ status = "waiting" }))',
	"\t\t\truntime.exit(0)",
	"\t\tend",
	"\tend",
	"end",
	'runtime.print(runtime.jsonEncode({ status = "open" }))',
}, "\n") .. "\n"

local function validateCoordinateJson(
	raw: string,
	schemasLoaded: { [string]: { [string]: any } },
	glossary: { [string]: any }
): (schema.CoordinateReport?, { string })
	local okDec, decoded = pcall(runtime.jsonDecode, raw)
	if not okDec then
		return nil, { `not valid JSON: {tostring(decoded)}` }
	end
	local coordSchema = schemasLoaded["coordinate.json"]
	if not coordSchema then
		return nil, { "schemas/coordinate.json not loaded" }
	end
	local schemaIssues, schemaErrs = schema.checker.check(coordSchema, decoded, {
		root = "coordinate",
		glossary = glossary,
		schemas = schemasLoaded,
	})
	if #schemaErrs > 0 then
		return nil, schemaErrs
	end
	if schemaIssues and #schemaIssues > 0 then
		return nil, schemaIssues
	end
	local validated, valIssues = schema.validate.coordinate(decoded)
	if not validated or #valIssues > 0 then
		return nil, valIssues
	end
	return validated, {}
end

local function writeRun(
	runsDir: string,
	spec: {
		id: string,
		targetId: string,
		targetFile: string,
		checkout: string,
		briefId: string?,
		briefText: string?,
		status: string,
		nextNode: string?,
		working: { [string]: any }?,
		awaiting: { [string]: any }?,
		integrated: any?,
		started: string?,
	}
)
	local runDir = `{runsDir}/{spec.id}`
	local pins: { [string]: any } = {
		target = spec.targetId,
		targetFile = spec.targetFile,
	}
	if spec.briefId then
		pins.brief = spec.briefId
	end
	if spec.integrated ~= nil then
		pins.integrated = spec.integrated
	end
	write(`{runDir}/run.json`, {
		id = spec.id,
		workflow = {
			id = "sprint",
			version = "0.6.0",
			start = "brief",
			nodes = {
				{ id = "brief", kind = "deterministic", run = "brief" },
			},
		},
		name = "sprint@0.6.0",
		file = `{ROOT}/workflows/sprint.json`,
		root = ROOT,
		inputs = if spec.briefId then { brief = `{spec.checkout}/.artifacts/briefs/active/{spec.briefId}.md` } else {},
		policy = "interactive",
		runtime = runtime.name,
		started = spec.started or "2026-12-22T10:00:00Z",
		pins = pins,
	})
	local stateFields: { [string]: any } = {
		worktree = { checkout = spec.checkout, base = "main" },
	}
	if spec.briefId then
		stateFields.brief = {
			id = spec.briefId,
			target = spec.targetId,
			base = "main",
			text = spec.briefText,
		}
	end
	write(`{runDir}/state.json`, {
		status = spec.status,
		next = spec.nextNode,
		sequence = 1,
		visits = {},
		cost = 0,
		state = stateFields,
		handoffs = {},
		checked = {},
		working = spec.working,
	})
	if spec.awaiting then
		write(`{runDir}/awaiting.json`, spec.awaiting)
	end
end

return function(report: Report)
	local glossary, glossaryIssues = schema.load.glossary("schemas")
	local schemasLoaded, schemaIssues = schema.load.schemas("schemas")
	if not glossary or not schemasLoaded then
		report(
			false,
			"published schemas loaded for coordinate tests",
			`glossary: {joined(glossaryIssues)}; schemas: {joined(schemaIssues)}`
		)
		return
	end

	local base = scratch("coordinate")
	local limenHome = `{base}/limen-home`
	local runsDir = `{limenHome}/runs`
	workspace.makeDirs(runtime :: any, runsDir)

	-- Fixture target 1: alpha (git repo, local pack with document kinds + status plug, queued briefs).
	local alphaDir = `{base}/alpha`
	write(`{alphaDir}/README.md`, "# Alpha\n")
	write(`{alphaDir}/src/app.txt`, "alpha\n")
	initRepo(alphaDir)

	write(`{alphaDir}/.limen/packs/alpha/pack.json`, {
		id = "alpha",
		version = "0.1.0",
		extends = {},
		roles = { "roles/engineer.json" },
		kinds = {
			report = "kinds/report.json",
			note = "kinds/note.json",
		},
	})
	write(`{alphaDir}/.limen/packs/alpha/roles/engineer.json`, {
		id = "engineer",
		label = "Engineer",
		audience = "Alpha maintainers",
		owns = { alpha = { "**" } },
		reads = { targets = { alpha = { "**" } }, pack = { "roles/engineer.json" } },
		forbids = { paths = {}, vocabulary = {} },
		exposes = { alpha = { "README.md" } },
	})
	write(`{alphaDir}/.limen/packs/alpha/kinds/report.json`, {
		version = "1.0.0",
		key = "number",
		status = { "lune", "run", "{pack}/status.luau", "{document}", "{index}" },
		schema = {
			type = "object",
			required = { "number", "title" },
			additionalProperties = false,
			properties = {
				number = { type = "integer", minimum = 1 },
				title = { type = "string", minLength = 1 },
			},
		},
		sections = {
			{ heading = "Summary", required = true },
		},
	})
	write(`{alphaDir}/.limen/packs/alpha/kinds/note.json`, {
		version = "1.0.0",
		schema = {
			type = "object",
			required = { "title" },
			additionalProperties = false,
			properties = {
				title = { type = "string", minLength = 1 },
			},
		},
		sections = {
			{ heading = "Summary", required = true },
		},
	})
	write(`{alphaDir}/.limen/packs/alpha/status.luau`, STATUS_PLUG_SCRIPT)
	local alphaTargetFile = `{alphaDir}/.limen/limen.json`
	write(alphaTargetFile, {
		id = "alpha",
		pack = "./packs/alpha",
		integrate = "branch",
	})

	-- Typed documents on alpha: 2 reports (1 done via accepted run, 1 waiting via waiting run) + 1 note (no status plug).
	write(
		`{alphaDir}/.artifacts/reports/r1.md`,
		"---\nkind: alpha/report\nversion: 1.0.0\nnumber: 1\ntitle: First Report\n---\n\n## Summary\n\nReport one.\n"
	)
	write(
		`{alphaDir}/.artifacts/reports/r2.md`,
		"---\nkind: alpha/report\nversion: 1.0.0\nnumber: 2\ntitle: Second Report\n---\n\n## Summary\n\nReport two.\n"
	)
	write(
		`{alphaDir}/.artifacts/notes/n1.md`,
		"---\nkind: alpha/note\nversion: 1.0.0\ntitle: Plain Note\n---\n\n## Summary\n\nNo status plug.\n"
	)
	-- Queued briefs on alpha.
	write(`{alphaDir}/.artifacts/briefs/queued/queued-b.md`, "# Queued B\n")
	write(`{alphaDir}/.artifacts/briefs/queued/queued-a.md`, "# Queued A\n")

	-- Branches and commits on alpha for accepted-run ancestry checks.
	local landedHead = makeBranchCommit(
		alphaDir,
		"limen/20261222T080000Z-lnd001",
		"src/landed.txt",
		"landed\n",
		"feat: landed change"
	)
	local mergeLanded = git(alphaDir, { "merge", "--ff-only", "--quiet", "limen/20261222T080000Z-lnd001" })
	if not mergeLanded.ok then
		error(`fixture setup merge failed: {mergeLanded.stderr}`, 0)
	end
	local unlandedHead = makeBranchCommit(
		alphaDir,
		"limen/20261222T090000Z-acc001",
		"src/unlanded.txt",
		"unlanded\n",
		"feat: unlanded change"
	)

	-- Fixture target 2: beta (git repo, local pack with NO kinds, NO runs, NO queued briefs).
	local betaDir = `{base}/beta`
	write(`{betaDir}/README.md`, "# Beta\n")
	initRepo(betaDir)
	write(`{betaDir}/.limen/packs/beta/pack.json`, {
		id = "beta",
		version = "0.1.0",
		extends = {},
		roles = { "roles/engineer.json" },
	})
	write(`{betaDir}/.limen/packs/beta/roles/engineer.json`, {
		id = "engineer",
		label = "Engineer",
		audience = "Beta maintainers",
		owns = { beta = { "**" } },
		reads = { targets = { beta = { "**" } }, pack = { "roles/engineer.json" } },
		forbids = { paths = {}, vocabulary = {} },
		exposes = { beta = { "README.md" } },
	})
	write(`{betaDir}/.limen/limen.json`, {
		id = "beta",
		pack = "./packs/beta",
		integrate = "branch",
	})

	-- Scripted runs in temporary LIMEN_HOME for alpha.
	local expectedMergeCmd = `git -C {alphaDir} merge --ff-only limen/20261222T090000Z-acc001`
	writeRun(runsDir, {
		id = "20261222T100000Z-run001",
		targetId = "alpha",
		targetFile = alphaTargetFile,
		checkout = alphaDir,
		briefId = "live-work",
		status = "awaiting",
		awaiting = {
			kind = "agent",
			node = "implement",
			attempt = 1,
			workspace = `{base}/wt-run001`,
		},
		started = "2026-12-22T10:00:00Z",
	})
	writeRun(runsDir, {
		id = "20261222T100500Z-run002",
		targetId = "alpha",
		targetFile = alphaTargetFile,
		checkout = alphaDir,
		briefId = "setup-work",
		status = "running",
		nextNode = "setup",
		started = "2026-12-22T10:05:00Z",
	})
	writeRun(runsDir, {
		id = "20261222T110000Z-wait01",
		targetId = "alpha",
		targetFile = alphaTargetFile,
		checkout = alphaDir,
		briefId = "review-me",
		briefText = "---\nid: review-me\ntarget: alpha\nreport: 2\n---\n\n# Review me\n",
		status = "awaiting",
		awaiting = {
			node = "review",
			question = "Accept the change and its docs?",
			options = { "accept", "revise", "stop" },
		},
		started = "2026-12-22T11:00:00Z",
	})
	writeRun(runsDir, {
		id = "20261222T090000Z-acc001",
		targetId = "alpha",
		targetFile = alphaTargetFile,
		checkout = alphaDir,
		briefId = "ready-to-land",
		briefText = "---\nid: ready-to-land\ntarget: alpha\nreport: 1\n---\n\n# Ready to land\n",
		status = "finished",
		integrated = {
			strategy = "branch",
			branch = "limen/20261222T090000Z-acc001",
			base = "main",
			head = unlandedHead,
			how = expectedMergeCmd,
		},
	})
	writeRun(runsDir, {
		id = "20261222T080000Z-lnd001",
		targetId = "alpha",
		targetFile = alphaTargetFile,
		checkout = alphaDir,
		briefId = "already-landed",
		status = "finished",
		integrated = {
			strategy = "branch",
			branch = "limen/20261222T080000Z-lnd001",
			base = "main",
			head = landedHead,
			how = `git -C {alphaDir} merge --ff-only limen/20261222T080000Z-lnd001`,
		},
	})
	writeRun(runsDir, {
		id = "20261222T070000Z-nohd01",
		targetId = "alpha",
		targetFile = alphaTargetFile,
		checkout = alphaDir,
		briefId = "missing-head",
		status = "finished",
		integrated = {
			strategy = "branch",
			branch = "limen/20261222T070000Z-nohd01",
			base = "main",
		},
	})

	-- Valid workspace pointing to both targets.
	local wsDir = `{base}/ws`
	write(`{wsDir}/limen-workspace.json`, {
		targets = {
			{ path = "../alpha", id = "alpha" },
			{ path = "../beta", id = "beta" },
		},
	})

	-- Capture fixture fingerprint and git HEADs before running any read-only command.
	local fingerprintBefore = treeFingerprint({ alphaDir, betaDir, wsDir, limenHome })
	local alphaHeadBefore = (string.gsub(git(alphaDir, { "rev-parse", "HEAD" }).stdout, "%s+$", ""))
	local betaHeadBefore = (string.gsub(git(betaDir, { "rev-parse", "HEAD" }).stdout, "%s+$", ""))

	-- 1. `limen workspace check` succeeds on a valid workspace.
	local checkOk = runLimen({ "workspace", "check", wsDir }, { env = { LIMEN_HOME = limenHome } })
	report(
		checkOk.ok
			and contains(checkOk.stdout, "target alpha: ok")
			and contains(checkOk.stdout, "target beta: ok")
			and contains(checkOk.stdout, "2 target(s) valid"),
		"limen workspace check validates a workspace file and both fixture targets",
		checkOk.stdout .. checkOk.stderr
	)

	-- 2. `limen coordinate --workspace` (text) lists running, waiting, accepted-not-landed,
	--    no-head accepted, queued briefs, document counts by status, and empty sections on beta.
	local coordText = runLimen({ "coordinate", "--workspace", wsDir }, { env = { LIMEN_HOME = limenHome } })
	report(
		coordText.ok
			and contains(coordText.stdout, "20261222T100000Z-run001")
			and contains(coordText.stdout, "at implement")
			and contains(coordText.stdout, "20261222T100500Z-run002")
			and contains(coordText.stdout, "at setup")
			and contains(coordText.stdout, "20261222T110000Z-wait01")
			and contains(coordText.stdout, "Accept the change and its docs?")
			and contains(coordText.stdout, "lune run limen run --resume 20261222T110000Z-wait01 --answer <answer>")
			and contains(coordText.stdout, "20261222T090000Z-acc001")
			and contains(coordText.stdout, expectedMergeCmd)
			and not contains(coordText.stdout, "20261222T080000Z-lnd001")
			and contains(coordText.stdout, "20261222T070000Z-nohd01")
			and contains(coordText.stdout, "no recorded head")
			and contains(coordText.stdout, "queued-a")
			and contains(coordText.stdout, "queued-b")
			and contains(coordText.stdout, "alpha/report: 2 (done: 1, waiting: 1)")
			and contains(coordText.stdout, "alpha/note: 1")
			and contains(coordText.stdout, "target beta")
			and contains(coordText.stdout, "running: none"),
		"limen coordinate --workspace text reports running, waiting + resume, unlanded + merge, no-head note, queued briefs, document counts, and empty sections",
		coordText.stdout .. coordText.stderr
	)

	-- 3. `limen coordinate --workspace --format json` validates against schemas/coordinate.json
	--    and carries exact machine-readable state.
	local coordJson = runLimen(
		{ "coordinate", "--workspace", wsDir, "--format", "json" },
		{ env = { LIMEN_HOME = limenHome } }
	)
	local parsed, valErrs = validateCoordinateJson(coordJson.stdout, schemasLoaded, glossary)
	local alphaState: schema.CoordinateLoadedTarget? = nil
	local betaState: schema.CoordinateLoadedTarget? = nil
	if parsed then
		for _, t in parsed.targets do
			if t.ok then
				local loaded = t :: schema.CoordinateLoadedTarget
				if loaded.id == "alpha" then
					alphaState = loaded
				elseif loaded.id == "beta" then
					betaState = loaded
				end
			end
		end
	end

	local hasAcc001, hasLnd001, hasNohd01, nohdHasNoHead = false, false, false, false
	if alphaState then
		for _, u in alphaState.unlanded do
			if u.id == "20261222T090000Z-acc001" then
				hasAcc001 = (u.merge == expectedMergeCmd and u.head == unlandedHead)
			elseif u.id == "20261222T080000Z-lnd001" then
				hasLnd001 = true
			elseif u.id == "20261222T070000Z-nohd01" then
				hasNohd01 = true
				nohdHasNoHead = (u.head == nil and u.note ~= nil and contains(u.note, "no recorded head"))
			end
		end
	end
	local reportCountsOk = false
	if alphaState and alphaState.documents then
		for _, dk in alphaState.documents do
			if dk.kind == "alpha/report" and dk.total == 2 and dk.byStatus then
				reportCountsOk = (dk.byStatus.done == 1 and dk.byStatus.waiting == 1)
			end
		end
	end
	report(
		coordJson.ok
			and parsed ~= nil
			and #valErrs == 0
			and alphaState ~= nil
			and #alphaState.running == 2
			and #alphaState.waiting == 1
			and alphaState.waiting[1].resume == "lune run limen run --resume 20261222T110000Z-wait01 --answer <answer>"
			and hasAcc001
			and not hasLnd001
			and hasNohd01
			and nohdHasNoHead
			and #alphaState.queued == 2
			and alphaState.queued[1] == "queued-a"
			and alphaState.queued[2] == "queued-b"
			and reportCountsOk
			and betaState ~= nil
			and #betaState.running == 0
			and #betaState.waiting == 0
			and #betaState.unlanded == 0
			and #betaState.queued == 0
			and betaState.documents == nil,
		"limen coordinate --format json validates against schemas/coordinate.json and matches every target section",
		`code={coordJson.code}; errs={joined(valErrs)}; out={coordJson.stdout}`
	)

	-- 4. Implicit discovery without --workspace: cwd with limen-workspace.json, and cwd inside a single target.
	local implicitWs = runLimen(
		{ "coordinate", "--format", "json" },
		{ cwd = wsDir, env = { LIMEN_HOME = limenHome } }
	)
	local implicitWsParsed, implicitWsErrs = validateCoordinateJson(implicitWs.stdout, schemasLoaded, glossary)
	local implicitSingle = runLimen(
		{ "coordinate", "--format", "json" },
		{ cwd = `{alphaDir}/src`, env = { LIMEN_HOME = limenHome } }
	)
	local implicitSingleParsed, implicitSingleErrs = validateCoordinateJson(implicitSingle.stdout, schemasLoaded, glossary)
	report(
		implicitWs.ok
			and implicitWsParsed ~= nil
			and #implicitWsErrs == 0
			and implicitWsParsed.workspace ~= nil
			and #implicitWsParsed.targets == 2
			and implicitSingle.ok
			and implicitSingleParsed ~= nil
			and #implicitSingleErrs == 0
			and implicitSingleParsed.workspace == nil
			and #implicitSingleParsed.targets == 1
			and implicitSingleParsed.targets[1].ok == true
			and (implicitSingleParsed.targets[1] :: schema.CoordinateLoadedTarget).id == "alpha",
		"limen coordinate without --workspace uses cwd's limen-workspace.json or else the single target cwd belongs to",
		`wsErrs={joined(implicitWsErrs)}; singleErrs={joined(implicitSingleErrs)}`
	)

	-- 5. Strict read-only invariant: nothing in the fixtures or limen home changed.
	local fingerprintAfter = treeFingerprint({ alphaDir, betaDir, wsDir, limenHome })
	local alphaHeadAfter = (string.gsub(git(alphaDir, { "rev-parse", "HEAD" }).stdout, "%s+$", ""))
	local betaHeadAfter = (string.gsub(git(betaDir, { "rev-parse", "HEAD" }).stdout, "%s+$", ""))
	report(
		fingerprintAfter == fingerprintBefore
			and alphaHeadAfter == alphaHeadBefore
			and betaHeadAfter == betaHeadBefore,
		"limen workspace check and limen coordinate leave every fixture file and git ref untouched",
		`fpBefore={string.sub(fingerprintBefore, 1, 12)}, fpAfter={string.sub(fingerprintAfter, 1, 12)}`
	)

	-- 6. Merging the accepted branch drops it from unlanded on the next coordinate call.
	local merged = git(alphaDir, { "merge", "--ff-only", "--quiet", "limen/20261222T090000Z-acc001" })
	local afterMergeJson = runLimen(
		{ "coordinate", "--workspace", wsDir, "--format", "json" },
		{ env = { LIMEN_HOME = limenHome } }
	)
	local afterMerge, afterMergeErrs = validateCoordinateJson(afterMergeJson.stdout, schemasLoaded, glossary)
	local accStillListed = false
	local nohdStillListed = false
	if afterMerge then
		for _, t in afterMerge.targets do
			if t.ok and (t :: schema.CoordinateLoadedTarget).id == "alpha" then
				for _, u in (t :: schema.CoordinateLoadedTarget).unlanded do
					if u.id == "20261222T090000Z-acc001" then
						accStillListed = true
					elseif u.id == "20261222T070000Z-nohd01" then
						nohdStillListed = true
					end
				end
			end
		end
	end
	report(
		merged.ok
			and afterMergeJson.ok
			and afterMerge ~= nil
			and #afterMergeErrs == 0
			and not accStillListed
			and nohdStillListed,
		"merging an accepted run into base drops it from accepted-not-landed while keeping runs without a recorded head",
		`mergeOk={merged.ok}; errs={joined(afterMergeErrs)}; accStill={accStillListed}; nohdStill={nohdStillListed}`
	)

	-- 7. Broken workspace: missing target path and id mismatch fail `limen workspace check`,
	--    while `limen coordinate` reports failing targets in place and still prints the healthy one.
	local brokenWsDir = `{base}/ws-broken`
	write(`{brokenWsDir}/limen-workspace.json`, {
		targets = {
			{ path = "../does-not-exist", id = "missing" },
			{ path = "../alpha", id = "wrong-id" },
			{ path = "../beta", id = "beta" },
		},
	})
	local brokenCheck = runLimen({ "workspace", "check", brokenWsDir }, { env = { LIMEN_HOME = limenHome } })
	report(
		brokenCheck.code == 1
			and contains(brokenCheck.stdout, "../does-not-exist")
			and contains(brokenCheck.stdout, "does not exist")
			and contains(brokenCheck.stdout, "id mismatch"),
		"limen workspace check fails a missing target path and an id mismatch",
		`code={brokenCheck.code}; out={brokenCheck.stdout}`
	)

	local brokenCoordText = runLimen({ "coordinate", "--workspace", brokenWsDir }, { env = { LIMEN_HOME = limenHome } })
	local brokenCoordJson = runLimen(
		{ "coordinate", "--workspace", brokenWsDir, "--format", "json" },
		{ env = { LIMEN_HOME = limenHome } }
	)
	local brokenParsed, brokenErrs = validateCoordinateJson(brokenCoordJson.stdout, schemasLoaded, glossary)
	local failedCount, loadedBeta = 0, false
	if brokenParsed then
		for _, t in brokenParsed.targets do
			if not t.ok then
				failedCount += 1
			elseif (t :: schema.CoordinateLoadedTarget).id == "beta" then
				loadedBeta = true
			end
		end
	end
	report(
		brokenCoordText.ok
			and contains(brokenCoordText.stdout, "target missing (../does-not-exist): error:")
			and contains(brokenCoordText.stdout, "id mismatch")
			and contains(brokenCoordText.stdout, "target beta")
			and brokenCoordJson.ok
			and brokenParsed ~= nil
			and #brokenErrs == 0
			and failedCount == 2
			and loadedBeta,
		"limen coordinate reports failing targets in place while still printing healthy targets and valid JSON",
		`errs={joined(brokenErrs)}; failed={failedCount}; beta={loadedBeta}; out={brokenCoordText.stdout}`
	)

	-- 8. Invalid workspace schema fails `limen workspace check`.
	local emptyWsDir = `{base}/ws-empty`
	write(`{emptyWsDir}/limen-workspace.json`, { targets = {} })
	local emptyCheck = runLimen({ "workspace", "check", emptyWsDir }, { env = { LIMEN_HOME = limenHome } })
	report(
		emptyCheck.code == 1 and contains(emptyCheck.stdout, "targets"),
		"limen workspace check refuses a workspace file with an empty targets array",
		`code={emptyCheck.code}; out={emptyCheck.stdout}`
	)

	pcall(workspace.remove, runtime, base)
end
