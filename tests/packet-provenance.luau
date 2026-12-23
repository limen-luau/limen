--!strict
-- Packet provenance: a packet's data file (`packets/<node>-<n>.json`) records
-- where each part of it came from under `sources`, with pack-relative paths
-- and sha256 hashes taken from the bytes read to build it, while the rendered
-- Markdown packet stays byte for byte unchanged.
--
--   * loader origins: roles, composed policies, launchers, targets and checks
--     each keep their layer id, version, pack-relative file and sha256;
--   * layered fixture composition: base -> person -> parent -> child, with the
--     role in child, a commit policy in every layer, a guide in parent, a
--     seated check pack and a client launcher pack;
--   * session and handoff packets carry `sources` naming each part's layer,
--     relative file and matching sha256, marking the person's layer, and
--     detecting when a pack file changes on disk afterward;
--   * rendered packet text is byte for byte identical with or without sources.
--
-- Run from tests/run or tests/only packet-provenance.

local agent = require("@work/agent")
local fixtures = require("./fixtures/sprint/fixture")
local lookup = require("@planning/lookup")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local SEAT_FIXTURE = `{ROOT}/tests/fixtures/seats/packs/settings-gate`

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

local function isRelative(path: unknown): boolean
	if typeof(path) ~= "string" or path == "" then
		return false
	end
	local p = path :: string
	return string.sub(p, 1, 1) ~= "/" and string.match(p, "^%a:") == nil and string.find(p, "\\", 1, true) == nil
end

local function shaOf(path: string): string
	return runtime.sha256(runtime.readFile(path))
end

local function findCheck(list: { any }?, id: string): any
	for _, entry in list or {} do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

local function cleanupView(view: workflow.View)
	local tree = view.checkpoint.state.worktree
	if tree then
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/limen/{view.run.id}`
	if runtime.isDir(temp) then
		pcall(workspace.remove, runtime, temp)
	end
end

-- Builds a layered fixture: base -> personal -> parent -> child, with a guide
-- in parent, a policy in both parent and child (plus base and personal), a
-- role in child, a seated check pack and a standalone client launcher pack.
local function buildFixture()
	local base = scratch("provenance")
	local root = `{base}/context`
	local repo = `{base}/sample`
	local personDir = `{base}/personal-layer`

	fixtures.copyTree(`{ROOT}/packs/base`, `{root}/packs/base`)
	fixtures.copyTree(`{ROOT}/schemas`, `{root}/schemas`)
	fixtures.copyTree(SEAT_FIXTURE, `{root}/packs/settings-gate`)
	write(`{root}/.luaurc`, { aliases = { runtime = `{ROOT}/src/runtime` } })

	-- Person layer: sits directly above base, adds commit and comment rules.
	write(`{personDir}/pack.json`, {
		id = "personal",
		version = "0.3.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		policies = {
			commits = "policies/commits.json",
			comments = "policies/comments.json",
		},
	})
	write(`{personDir}/policies/commits.json`, {
		id = "commits",
		version = "0.1.0",
		source = "the person layer",
		rules = {
			{ id = "body-lines", check = "body-lines", max = 6 },
		},
	})
	write(`{personDir}/policies/comments.json`, {
		id = "comments",
		version = "0.1.0",
		source = "the person layer",
		rules = {
			{ id = "implementation-lines", check = "implementation-lines", max = 6 },
		},
	})

	-- Parent pack: extends base, provides a commit policy and a Markdown guide.
	write(`{root}/packs/parent/pack.json`, {
		id = "parent",
		version = "0.1.0",
		extends = { "base@0.2.0" },
		roles = runtime.jsonArray({}),
		policies = { commits = "policies/commits.json" },
	})
	write(`{root}/packs/parent/policies/commits.json`, {
		id = "commits",
		version = "0.1.0",
		source = "the parent pack",
		rules = {
			{ id = "header-length", max = 88 },
		},
	})
	write(`{root}/packs/parent/guides/parent-guide.md`, "# Parent Guide\n\nKeep every greeting direct and plain.\n")

	-- Child pack: extends parent, defines roles and patches the commit policy.
	write(`{root}/packs/child/pack.json`, {
		id = "child",
		version = "0.2.0",
		extends = { "parent@0.1.0" },
		roles = { "roles/engineer.json", "roles/technical-writer.json" },
		policies = { commits = "policies/commits.json" },
	})
	write(`{root}/packs/child/roles/engineer.json`, {
		id = "engineer",
		owns = { sample = { "src/**", "build.luau" } },
		reads = {
			targets = { sample = { "src/**", "build.luau", "docs/**", "README.md" } },
			pack = { "roles/engineer.json", "guides/parent-guide.md" },
		},
		exposes = { sample = { "build.luau" } },
	})
	write(`{root}/packs/child/roles/technical-writer.json`, {
		id = "technical-writer",
		owns = { sample = { "docs/**", "README.md" } },
		reads = {
			targets = { sample = { "docs/**", "README.md" } },
			pack = { "roles/technical-writer.json" },
		},
		forbids = { paths = { sample = { "src/**" } }, vocabulary = { "secret" } },
		exposes = { sample = { "docs/**", "README.md" } },
	})
	write(`{root}/packs/child/policies/commits.json`, {
		id = "commits",
		version = "0.1.0",
		source = "the child pack",
		rules = {
			{ id = "header-length", max = 72 },
		},
	})

	-- Standalone client launcher pack.
	write(`{root}/packs/sample-client/pack.json`, {
		id = "sample-client",
		version = "0.4.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		launchers = { ["sample-client"] = "launchers/sample-client.json" },
	})
	write(`{root}/packs/sample-client/launchers/sample-client.json`, {
		id = "sample-client",
		command = { runtime.executable, "run", `{ROOT}/tests/fixtures/pull/fast-client.luau`, "good", "{run}" },
		spend = false,
	})

	-- Target repository and manifest with a seated check pack.
	write(`{repo}/src/hello.txt`, "hello\n")
	write(`{repo}/docs/guide.md`, "# Guide\n\nThe sample says hello.\n")
	write(`{repo}/build.luau`, 'print("BUILD-OK")\n')
	write(`{repo}/README.md`, "# Sample\n")
	fixtures.git(repo, { "init", "-q", "-b", "main" })
	fixtures.git(repo, { "config", "user.name", "Fixture" })
	fixtures.git(repo, { "config", "user.email", "fixture@example.invalid" })
	fixtures.git(repo, { "add", "." })
	fixtures.git(repo, { "commit", "-q", "-m", "feat: add sample repo" })

	local targetFile = `{root}/targets/sample.json`
	write(targetFile, {
		id = "sample",
		path = "../sample",
		pack = "child@0.2.0",
		worktrees = "../{id}-runs",
		seats = {
			["limen/settings-gate"] = {
				version = "0.1.0",
				settings = { fail = false, summary = "seated check ok" },
			},
		},
	})

	local briefText = (string.gsub(runtime.readFile(`{fixtures.DIR}/brief.md`), "\ntarget: example", "\ntarget: sample", 1))
	local briefFile = `{repo}/.artifacts/briefs/queued/say-hello.md`
	write(briefFile, briefText)

	local wfFile = `{base}/provenance-sprint.json`
	write(wfFile, {
		extends = fixtures.SPRINT,
		remove = { "setup", "preflight" },
		patch = {
			worktree = { next = "implement" },
			implement = { retries = 0, checks = { "commands", "ownership", "paths", "comments", "plan" } },
		},
	})

	return {
		base = base,
		root = root,
		repo = repo,
		personDir = personDir,
		targetFile = targetFile,
		briefFile = briefFile,
		wfFile = wfFile,
	}
end

return function(report: Report)
	local impl = shared.registry()
	local f = buildFixture()
	local prevPerson = schema.person.chosen()

	local okRun, errRun = pcall(function()
		schema.person.use(f.personDir)

		-- 1. Loader keeps origins for roles, composed policies, checks, launchers and targets.
		local target, targetIssues, targetSha = schema.load.target(f.targetFile)
		local loaded, packIssues = schema.load.pack(`{f.root}/packs/child`, { person = f.personDir, packs = `{f.root}/packs` })
		local seats, seatIssues = if target then schema.load.seats(target, { root = f.root }) else nil, {}
		local roleOrigin = if loaded then loaded.roleOrigins.engineer else nil
		local commitPolicy = if loaded then loaded.policies.commits else nil
		local seatCheck = if seats and seats[1] then seats[1].pack.checks[1] else nil
		local policyLayers: { string } = {}
		for _, entry in if commitPolicy then commitPolicy.layers else {} do
			table.insert(policyLayers, `{entry.pack}@{tostring(entry.version)}:{tostring(entry.file)}`)
		end
		report(
			target ~= nil
				and targetSha == shaOf(f.targetFile)
				and loaded ~= nil
				and roleOrigin ~= nil
				and roleOrigin.pack == "child"
				and roleOrigin.version == "0.2.0"
				and roleOrigin.file == "roles/engineer.json"
				and roleOrigin.sha256 == shaOf(`{f.root}/packs/child/roles/engineer.json`)
				and #roleOrigin.layers == 2
				and roleOrigin.layers[1].pack == "base"
				and roleOrigin.layers[2].pack == "child"
				and table.concat(policyLayers, ",") == "base@0.2.0:policies/commits.json,personal@0.3.0:policies/commits.json,parent@0.1.0:policies/commits.json,child@0.2.0:policies/commits.json"
				and seatCheck ~= nil
				and seatCheck.pack == "settings-gate"
				and seatCheck.version == "0.1.0"
				and seatCheck.file == "check.luau"
				and seatCheck.sha256 == shaOf(`{f.root}/packs/settings-gate/check.luau`),
			"schema.load keeps role, policy, check and target origins with relative files and matching hashes",
			`target={table.concat(targetIssues, "; ")}; pack={table.concat(packIssues, "; ")}; seats={table.concat(seatIssues, "; ")}; policies={table.concat(policyLayers, ",")}`
		)

		-- 2. Open implement and condense packets via workflow.create with client launcher pins.
		local launcher, launcherErr, launcherOrigin = lookup.launcher(f.root, "sample-client", { brief = f.briefFile })
		local clientPins = if launcher and launcherOrigin
			then {
				id = launcher.id,
				pack = launcherOrigin.pack,
				packVersion = launcherOrigin.version,
				file = launcherOrigin.file,
				sha256 = launcherOrigin.sha256,
				upward = launcher.upward or {},
				fileTools = {},
			}
			else nil
		local created = workflow.create({
			file = f.wfFile,
			root = f.root,
			runs = `{f.base}/runs`,
			inputs = { brief = f.briefFile },
			policy = "interactive",
			client = clientPins :: any,
			implementations = impl,
		})
		local started = workflow.resume({ dir = created.dir, implementations = impl }) :: workflow.View
		local dir = started.dir

		local implJsonPath = `{dir}/packets/implement-1.json`
		local implMdPath = `{dir}/packets/implement-1.md`
		local implData = runtime.jsonDecode(runtime.readFile(implJsonPath)) :: any
		local implMd = runtime.readFile(implMdPath)
		local sources = implData.sources

		-- Target, workflow and launcher provenance.
		local expectedWf = started.run.workflow
		report(
			launcher ~= nil
				and launcherErr == nil
				and sources ~= nil
				and sources.target ~= nil
				and sources.target.file == schema.locate.normalize(f.targetFile)
				and sources.target.sha256 == shaOf(f.targetFile)
				and sources.workflow ~= nil
				and sources.workflow.id == expectedWf.id
				and sources.workflow.version == expectedWf.version
				and sources.launcher ~= nil
				and sources.launcher.id == "sample-client"
				and sources.launcher.pack == "sample-client"
				and sources.launcher.version == "0.4.0"
				and sources.launcher.file == "launchers/sample-client.json"
				and sources.launcher.sha256 == shaOf(`{f.root}/packs/sample-client/launchers/sample-client.json`),
			"implement packet sources record target file and hash, workflow id and version, and client launcher pack id and version",
			`workflow={sources and sources.workflow and sources.workflow.id or "none"}@{sources and sources.workflow and sources.workflow.version or "?"}; launcher={sources and sources.launcher and sources.launcher.pack or "none"}@{sources and sources.launcher and sources.launcher.version or "?"}`
		)

		-- Layer composition order and person marking.
		local layerOrder: { string } = {}
		local personMarks: { string } = {}
		local foldersOk = true
		for _, entry in if sources and sources.layers then sources.layers else {} do
			table.insert(layerOrder, `{entry.id}@{entry.version}`)
			if entry.person == true then
				table.insert(personMarks, entry.id)
			end
			if typeof(entry.folder) ~= "string" or not runtime.isDir(entry.folder) then
				foldersOk = false
			end
		end
		report(
			table.concat(layerOrder, ",") == "base@0.2.0,personal@0.3.0,parent@0.1.0,child@0.2.0"
				and table.concat(personMarks, ",") == "personal"
				and foldersOk,
			"sources.layers lists every layer lowest first with id, version and folder, marking only the person layer",
			`layers={table.concat(layerOrder, ",")}; person={table.concat(personMarks, ",")}`
		)

		-- Role, policies, guide and seated check provenance with pack-relative files and exact hashes.
		local srcRole = sources and sources.role
		local srcCommits = sources and sources.policies and sources.policies.commits
		local srcComments = sources and sources.policies and sources.policies.comments
		local srcGuides = sources and sources.guides
		local srcSeated = findCheck(sources and sources.checks, "policy-check")
		local srcCommentsGate = findCheck(sources and sources.checks, "comments")

		local commitsMatch = typeof(srcCommits) == "table" and #srcCommits == 4
		if commitsMatch then
			local expectedCommitFiles = {
				{ pack = "base", version = "0.2.0", full = `{f.root}/packs/base/policies/commits.json` },
				{ pack = "personal", version = "0.3.0", full = `{f.personDir}/policies/commits.json` },
				{ pack = "parent", version = "0.1.0", full = `{f.root}/packs/parent/policies/commits.json` },
				{ pack = "child", version = "0.2.0", full = `{f.root}/packs/child/policies/commits.json` },
			}
			for index, expected in expectedCommitFiles do
				local got = srcCommits[index]
				if
					not got
					or got.pack ~= expected.pack
					or got.version ~= expected.version
					or got.file ~= "policies/commits.json"
					or not isRelative(got.file)
					or got.sha256 ~= shaOf(expected.full)
				then
					commitsMatch = false
				end
			end
		end

		local guideEntry = if typeof(srcGuides) == "table" then srcGuides[1] else nil
		report(
			srcRole ~= nil
				and srcRole.id == "engineer"
				and srcRole.pack == "child"
				and srcRole.version == "0.2.0"
				and srcRole.file == "roles/engineer.json"
				and isRelative(srcRole.file)
				and srcRole.sha256 == shaOf(`{f.root}/packs/child/roles/engineer.json`)
				and commitsMatch
				and typeof(srcComments) == "table"
				and #srcComments == 1
				and srcComments[1].pack == "personal"
				and srcComments[1].version == "0.3.0"
				and srcComments[1].file == "policies/comments.json"
				and srcComments[1].sha256 == shaOf(`{f.personDir}/policies/comments.json`)
				and guideEntry ~= nil
				and guideEntry.pack == "parent"
				and guideEntry.version == "0.1.0"
				and guideEntry.file == "guides/parent-guide.md"
				and isRelative(guideEntry.file)
				and guideEntry.sha256 == shaOf(`{f.root}/packs/parent/guides/parent-guide.md`),
			"sources record the role in child, policies across all contributing layers, and guide in parent with relative paths and exact hashes",
			`role={srcRole and srcRole.pack or "none"}:{srcRole and srcRole.file or "none"}; guide={guideEntry and guideEntry.pack or "none"}:{guideEntry and guideEntry.file or "none"}`
		)

		report(
			srcSeated ~= nil
				and srcSeated.kind == "seated"
				and srcSeated.seat == "limen/settings-gate"
				and srcSeated.pack == "settings-gate"
				and srcSeated.version == "0.1.0"
				and srcSeated.file == "check.luau"
				and isRelative(srcSeated.file)
				and srcSeated.sha256 == shaOf(`{f.root}/packs/settings-gate/check.luau`)
				and srcCommentsGate ~= nil
				and srcCommentsGate.kind == "workflow"
				and srcCommentsGate.file == "plugs/comments.luau"
				and isRelative(srcCommentsGate.file)
				and srcCommentsGate.sha256 == shaOf(`{ROOT}/plugs/comments.luau`)
				and sources.seats ~= nil
				and #sources.seats == 1
				and sources.seats[1].seat == "limen/settings-gate"
				and sources.seats[1].pack == "settings-gate",
			"sources.checks names the seated check's pack, version, relative file and hash alongside workflow checks",
			`seated={srcSeated and srcSeated.pack or "none"}@{srcSeated and srcSeated.version or "?"}:{srcSeated and srcSeated.file or "none"}`
		)

		-- 3. Rendered packet text is byte for byte unchanged by sources.
		local withoutSources = table.clone(implData)
		withoutSources.sources = nil
		local renderedBefore = agent.render(withoutSources)
		local renderedAfter = agent.render(implData)
		report(
			implMd == renderedBefore and renderedAfter == renderedBefore and string.find(implMd, "settings-gate", 1, true) == nil,
			"the rendered implement packet text is byte for byte unchanged by sources",
			`bytes={#implMd}; beforeBytes={#renderedBefore}`
		)

		-- 4. Advance to condense (handoff) and verify handoff provenance and unchanged rendered text.
		shared.driveNode(dir, "good", impl)
		local atCondense = workflow.read(dir)
		local condenseData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/condense-1.json`)) :: any
		local condenseMd = runtime.readFile(`{dir}/packets/condense-1.md`)
		local condenseSources = condenseData.sources
		local clearanceCheck = findCheck(condenseSources and condenseSources.checks, "clearance")
		local condenseWithout = table.clone(condenseData)
		condenseWithout.sources = nil
		local condenseBefore = agent.render(condenseWithout)
		report(
			atCondense.awaiting ~= nil
				and atCondense.awaiting.node == "condense"
				and condenseSources ~= nil
				and condenseSources.target ~= nil
				and condenseSources.target.sha256 == shaOf(f.targetFile)
				and condenseSources.layers ~= nil
				and #condenseSources.layers == 4
				and condenseSources.layers[2].person == true
				and condenseSources.role ~= nil
				and condenseSources.role.pack == "child"
				and condenseSources.role.file == "roles/engineer.json"
				and condenseSources.role.sha256 == shaOf(`{f.root}/packs/child/roles/engineer.json`)
				and condenseSources.policies == nil
				and typeof(condenseSources.guides) == "table"
				and #condenseSources.guides == 1
				and condenseSources.guides[1].pack == "base"
				and condenseSources.guides[1].id == "reuse"
				and condenseSources.guides[1].file == "guides/reuse.md"
				and condenseSources.guides[1].sha256 == shaOf(`{f.root}/packs/base/guides/reuse.md`)
				and condenseSources.schema ~= nil
				and condenseSources.schema.file == "schemas/handoffs/change-facts.json"
				and condenseSources.schema.sha256 == shaOf(`{f.root}/schemas/handoffs/change-facts.json`)
				and clearanceCheck ~= nil
				and clearanceCheck.file == "plugs/clearance.luau"
				and clearanceCheck.sha256 == shaOf(`{ROOT}/plugs/clearance.luau`)
				and condenseSources.launcher ~= nil
				and condenseSources.launcher.pack == "sample-client"
				and condenseSources.launcher.version == "0.4.0"
				and condenseSources.workflow ~= nil
				and condenseSources.workflow.id == expectedWf.id
				and condenseMd == condenseBefore,
			"handoff packet carries sources for its shared parts and its rendered text is byte for byte unchanged",
			`awaiting={atCondense.awaiting and atCondense.awaiting.node or "none"}; schema={condenseSources and condenseSources.schema and condenseSources.schema.file or "none"}`
		)

		-- 5. Modifying a pack file on disk after the packet opened is detectable by comparing hashes.
		local guideOnDisk = `{f.root}/packs/parent/guides/parent-guide.md`
		local originalHash = shaOf(guideOnDisk)
		write(guideOnDisk, "# Parent Guide\n\nEdited after the run opened.\n")
		local changedHash = shaOf(guideOnDisk)
		report(
			guideEntry ~= nil and guideEntry.sha256 == originalHash and guideEntry.sha256 ~= changedHash,
			"comparing stored sha256 against the file on disk detects changes made after the packet opened",
			`recorded={string.sub(guideEntry and guideEntry.sha256 or "", 1, 12)}; disk={string.sub(changedHash, 1, 12)}`
		)

		cleanupView(workflow.read(dir))
	end)

	schema.person.use(prevPerson)
	pcall(workspace.remove, runtime, f.base)
	if not okRun then
		report(false, "packet provenance test completed without error", tostring(errRun))
		return
	end

	-- 6. End-to-end CLI launch through work-child with --launcher and LIMEN_PERSON.
	if runtime.lacks.spawn then
		runtime.print(`skip  launched CLI provenance test: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	local g = buildFixture()
	local cliWf = `{g.base}/cli-sprint.json`
	write(cliWf, {
		extends = fixtures.SPRINT,
		remove = { "setup", "preflight", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
		patch = {
			worktree = { next = "implement" },
			implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
			commit = { next = "review" },
		},
	})
	local ran = runtime.run(
		runtime.executable,
		{
			"run",
			`{ROOT}/tests/work-child.luau`,
			g.root,
			`{g.base}/runs`,
			"run",
			cliWf,
			"--input",
			`brief={g.briefFile}`,
			"--policy",
			"chained",
			"--launcher",
			"sample-client",
		},
		{ env = { LIMEN_PERSON = g.personDir, LIMEN_TEST_WORKFLOW = cliWf } }
	)
	local runDir = runs.only(g :: any)
	local packetData = if runtime.isFile(`{runDir}/packets/implement-1.json`)
		then runtime.jsonDecode(runtime.readFile(`{runDir}/packets/implement-1.json`)) :: any
		else {}
	local cliSources = packetData.sources
	local cliLauncher = cliSources and cliSources.launcher
	local cliSeated = findCheck(cliSources and cliSources.checks, "policy-check")
	local cliPersonMarked = false
	for _, layer in if cliSources and cliSources.layers then cliSources.layers else {} do
		if layer.id == "personal" and layer.person == true then
			cliPersonMarked = true
		end
	end
	report(
		ran.ok
			and cliLauncher ~= nil
			and cliLauncher.id == "sample-client"
			and cliLauncher.pack == "sample-client"
			and cliLauncher.version == "0.4.0"
			and cliLauncher.file == "launchers/sample-client.json"
			and cliLauncher.sha256 == shaOf(`{g.root}/packs/sample-client/launchers/sample-client.json`)
			and cliPersonMarked
			and cliSeated ~= nil
			and cliSeated.pack == "settings-gate",
		"limen run --launcher pins client launcher pack id and version and person layer into packets/implement-1.json",
		`ok={tostring(ran.ok)}; launcher={cliLauncher and cliLauncher.pack or "none"}@{cliLauncher and cliLauncher.version or "?"}`
	)
	if runtime.isFile(`{runDir}/run.json`) then
		cleanupView(workflow.read(runDir))
	end
	pcall(workspace.remove, runtime, g.base)
end
