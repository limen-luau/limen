--!strict
-- Role pack guides in rendered packets: every Markdown file named in a role's
-- reads.pack is written whole under `## Guides` after the task and before what
-- was handed over, each under a heading naming its pack path; non-Markdown
-- entries such as the role's own JSON are excluded; layered packs and packs
-- seated in a project's `.limen/` resolve guides from the layer that provides
-- them; a missing reads.pack file fails the node before any session starts,
-- naming both the file and the role; and clearance still passes on a handoff
-- that does not carry a guide's words.
--
-- Run from tests/run or tests/only packet-guides.

local agent = require("@work/agent")
local fixtures = require("./fixtures/sprint/fixture")
local runner = require("./runner")
local runtime = require("@runtime")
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

local function cleanupRuns(runsDir: string)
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

local function recordOf(view: workflow.View, id: string): workflow.NodeRecord?
	local found = nil
	for _, entry in view.records do
		if entry.id == id and not entry.asCheck then
			found = entry
		end
	end
	return found
end

return function(report: Report)
	local impl = shared.registry()

	-- 1. Writer's packet holds its Markdown guide under ## Guides (after
	--    ## The task and before ## Handed to you), excludes non-Markdown pack
	--    files, engineer with no Markdown has no ## Guides, and clearance passes.
	do
		local f = fixtures.new(nil)
		local guideBody = "# Voice\n\nWrite directly for first-time users.\n\nNever describe internal details or removed behavior.\n"
		write(`{f.root}/packs/example/guides/voice.md`, guideBody)
		local writerRolePath = `{f.root}/packs/example/roles/technical-writer.json`
		local writerRole = runtime.jsonDecode(runtime.readFile(writerRolePath)) :: any
		writerRole.reads.pack = { "roles/technical-writer.json", "guides/voice.md" }
		write(writerRolePath, writerRole)

		-- Keep real clearance plug active while skipping setup and preflight.
		local wfFile = `{f.base}/guides-flow.json`
		write(wfFile, {
			extends = fixtures.SPRINT,
			remove = { "setup", "preflight", "commands", "comments", "plan" },
			patch = {
				worktree = { next = "implement" },
				implement = { checks = { "ownership", "paths" } },
			},
		})
		local started = shared.start(f, "interactive", wfFile, impl)
		local dir = started.dir
		local implementPacket = runtime.readFile(`{dir}/packets/implement-1.md`)
		local implementData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/implement-1.json`)) :: any
		local withoutPackGuides = table.clone(implementData)
		withoutPackGuides.packGuides = nil
		local renderedWithoutPackGuides = agent.render(withoutPackGuides)
		report(
			implementData.guides == nil
				and string.find(renderedWithoutPackGuides, "## Guides", 1, true) == nil
				and string.find(implementPacket, "### base/reuse", 1, true) ~= nil,
			"an engineer packet with no Markdown in reads.pack has no role guides (and no Guides section without pack guides)",
			`hasRoleGuides={tostring(implementData.guides ~= nil)}; hasHeadingWithoutPackGuides={tostring(string.find(renderedWithoutPackGuides, "## Guides", 1, true) ~= nil)}`
		)

		shared.driveNode(dir, "good", impl)
		shared.driveNode(dir, "good", impl)
		local atDoc = workflow.read(dir)
		local condenseRec = recordOf(atDoc, "condense")
		local clearanceOk = false
		for _, check in if condenseRec then condenseRec.checks or {} else {} do
			if check.node == "clearance" then
				clearanceOk = check.ok
			end
		end
		report(
			clearanceOk and atDoc.awaiting ~= nil and atDoc.awaiting.node == "document",
			"clearance passes on a clean handoff even when the receiver's guide mentions a forbidden term",
			`clearanceOk={tostring(clearanceOk)}; awaiting={if atDoc.awaiting then atDoc.awaiting.node else "none"}`
		)

		local writerPacket = runtime.readFile(`{dir}/packets/document-1.md`)
		local writerData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/document-1.json`)) :: any
		local taskPos = string.find(writerPacket, "\n## The task\n", 1, true)
		local guidesPos = string.find(writerPacket, "\n## Guides\n", 1, true)
		local handedPos = string.find(writerPacket, "\n## Handed to you\n", 1, true)
		local headingPos = string.find(writerPacket, "\n### guides/voice.md\n", 1, true)
		local bodyPresent = string.find(writerPacket, (string.gsub(guideBody, "\n+$", "")), 1, true) ~= nil
		local noRoleJson = string.find(writerPacket, "### roles/technical-writer.json", 1, true) == nil
		report(
			taskPos ~= nil
				and guidesPos ~= nil
				and handedPos ~= nil
				and taskPos < guidesPos
				and guidesPos < handedPos
				and headingPos ~= nil
				and guidesPos < headingPos
				and headingPos < handedPos
				and bodyPresent
				and noRoleJson
				and agent.render(writerData) == writerPacket,
			"a writer packet places its Markdown guide whole under ## Guides after ## The task and before ## Handed to you, omitting non-Markdown pack files",
			`task={tostring(taskPos)}, guides={tostring(guidesPos)}, heading={tostring(headingPos)}, handed={tostring(handedPos)}, body={tostring(bodyPresent)}, noRoleJson={tostring(noRoleJson)}`
		)

		cleanupRuns(`{f.base}/runs`)
		workspace.remove(runtime, f.base)
	end

	-- 2. Layered pack: reads a guide from a lower layer and overrides one in the top layer.
	do
		local f = fixtures.new(nil)
		write(`{f.root}/packs/base/guides/base-guide.md`, "# Base guide\n\nFrom base layer.\n")
		write(`{f.root}/packs/base/guides/voice.md`, "# Base voice\n\nOverridden by top layer.\n")
		write(`{f.root}/packs/example/guides/voice.md`, "# Example voice\n\nFrom example layer.\n")
		local engRolePath = `{f.root}/packs/example/roles/engineer.json`
		local engRole = runtime.jsonDecode(runtime.readFile(engRolePath)) :: any
		engRole.reads.pack = { "roles/engineer.json", "guides/base-guide.md", "guides/voice.md" }
		write(engRolePath, engRole)

		local wfFile = shared.implementOnlyWorkflow(f, { implement = { checks = { "ownership", "paths" } } }, nil, { "plan" })
		local started = shared.start(f, "interactive", wfFile, impl)
		local packet = runtime.readFile(`{started.dir}/packets/implement-1.md`)
		report(
			string.find(packet, "### guides/base-guide.md", 1, true) ~= nil
				and string.find(packet, "From base layer.", 1, true) ~= nil
				and string.find(packet, "### guides/voice.md", 1, true) ~= nil
				and string.find(packet, "From example layer.", 1, true) ~= nil
				and string.find(packet, "Overridden by top layer.", 1, true) == nil,
			"a layered pack resolves each guide from the highest layer that provides it",
			`hasBase={tostring(string.find(packet, "From base layer.", 1, true) ~= nil)}; hasTop={tostring(string.find(packet, "From example layer.", 1, true) ~= nil)}`
		)

		cleanupRuns(`{f.base}/runs`)
		workspace.remove(runtime, f.base)
	end

	-- 3. Project seated in `.limen/limen.json` with a local `./packs/sample` pack
	--    holding its guide inside `.limen/`.
	do
		local base = scratch("seat-guides")
		local limenRoot = `{base}/limen-root`
		local repo = `{base}/sample-project`
		workspace.makeDirs(runtime :: any, `{limenRoot}/targets`)
		fixtures.copyTree(`{ROOT}/packs/base`, `{limenRoot}/packs/base`)
		fixtures.copyTree(`{ROOT}/schemas`, `{limenRoot}/schemas`)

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
			reads = {
				targets = { sample = { ".gitignore", "src/**", "build.luau", "docs/**", "README.md" } },
				pack = { "roles/engineer.json", "guides/local-style.md" },
			},
			exposes = { sample = { "build.luau" } },
		})
		write(`{packDir}/roles/technical-writer.json`, {
			id = "technical-writer",
			owns = { sample = { "docs/**", "README.md" } },
			reads = {
				targets = { sample = { "docs/**", "README.md" } },
				pack = { "roles/technical-writer.json" },
			},
			forbids = { paths = { sample = { "src/**" } }, vocabulary = {} },
			exposes = { sample = { "docs/**", "README.md" } },
		})
		write(`{packDir}/guides/local-style.md`, "# Local Style\n\nSEAT-GUIDE-9c4: keep every greeting plain.\n")
		write(`{repo}/.limen/limen.json`, {
			id = "sample",
			pack = "./packs/sample",
			worktrees = "../{id}-runs",
		})
		local briefText = (string.gsub(runtime.readFile(`{fixtures.DIR}/brief.md`), "\ntarget: example", "\ntarget: sample", 1))
		local briefFile = `{repo}/.artifacts/briefs/queued/say-hello.md`
		write(briefFile, briefText)

		local wfFile = `{base}/seat-guides.json`
		write(wfFile, {
			extends = fixtures.SPRINT,
			remove = { "setup", "preflight", "commands", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
			patch = {
				worktree = { next = "implement" },
				implement = { retries = 0, checks = { "ownership", "paths" } },
				commit = { next = "review" },
			},
		})
		local runsDir = `{base}/runs`
		local created = workflow.create({
			file = wfFile,
			root = limenRoot,
			runs = runsDir,
			inputs = { brief = briefFile },
			policy = "interactive",
			implementations = impl,
		})
		workflow.resume({ dir = created.dir, implementations = impl })
		local seatPacket = runtime.readFile(`{created.dir}/packets/implement-1.md`)
		report(
			string.find(seatPacket, "\n## Guides\n", 1, true) ~= nil
				and string.find(seatPacket, "\n### guides/local-style.md\n", 1, true) ~= nil
				and string.find(seatPacket, "SEAT-GUIDE-9c4: keep every greeting plain.", 1, true) ~= nil,
			"a pack loaded from a fixture project's .limen/ reads its guides from there",
			string.match(seatPacket, "SEAT%-GUIDE[^\n]*") or "guide text missing"
		)

		cleanupRuns(runsDir)
		workspace.remove(runtime, base)
	end

	-- 4. A missing reads.pack entry fails the node before any session starts,
	--    naming both the missing file and the role.
	do
		local f = fixtures.new(nil)
		local engRolePath = `{f.root}/packs/example/roles/engineer.json`
		local engRole = runtime.jsonDecode(runtime.readFile(engRolePath)) :: any
		engRole.reads.pack = { "roles/engineer.json", "guides/missing.md" }
		write(engRolePath, engRole)

		local wfFile = shared.implementOnlyWorkflow(f, { implement = { checks = { "ownership", "paths" } } }, nil, { "plan" })
		local started = shared.start(f, "interactive", wfFile, impl)
		local implementRec = recordOf(started, "implement")
		local noPacket = not runtime.isFile(`{started.dir}/packets/implement-1.md`)
		local notAwaitingImplement = not (started.awaiting ~= nil and started.awaiting.node == "implement")
		report(
			implementRec ~= nil
				and implementRec.status == "failed"
				and noPacket
				and notAwaitingImplement
				and string.find(implementRec.summary, "guides/missing.md", 1, true) ~= nil
				and string.find(implementRec.summary, "engineer", 1, true) ~= nil,
			"a missing guide in reads.pack fails the node before any session starts, naming the file and role",
			if implementRec then implementRec.summary else "no implement record"
		)

		cleanupRuns(`{f.base}/runs`)
		workspace.remove(runtime, f.base)
	end

	-- 5. Limen's own pack and writer guide: verifies voice.md reaches limen's
	--    technical-writer packet and reports its size before and after.
	do
		local base = scratch("limen-writer-size")
		local repo = `{base}/limen-checkout`
		write(`{repo}/README.md`, "# limen\n")
		write(`{repo}/docs/runtimes.md`, "# Runtimes\n")
		write(`{repo}/src/init.luau`, "return {}\n")
		git(repo, { "init", "-q", "-b", "main" })
		git(repo, { "config", "user.name", "Fixture" })
		git(repo, { "config", "user.email", "fixture@example.invalid" })
		git(repo, { "add", "." })
		git(repo, { "commit", "-q", "-m", "feat: seed fixture checkout" })

		local targetFile = `{repo}/.limen/limen.json`
		write(targetFile, { id = "limen", pack = "limen@0.2.0" })
		local runDir = `{base}/run`
		workspace.makeDirs(runtime :: any, runDir)
		local wt = workspace.addWorktree(runtime :: any, {
			checkout = repo,
			base = "main",
			dir = `{base}/wt`,
			branch = "limen/writer-size",
		}) :: any
		local wf = runtime.jsonDecode(runtime.readFile(`{ROOT}/workflows/sprint.json`)) :: any
		local docNode: any = nil
		for _, node in wf.nodes do
			if node.id == "document" then
				docNode = node
				break
			end
		end
		local runId = runner.uniqueId("writer-size")
		local ctx: workflow.AgentContext = {
			state = { worktree = wt },
			inputs = {},
			run = {
				id = runId,
				name = "sprint",
				workflow = wf,
				root = ROOT,
				dir = runDir,
				inputs = {},
				pins = { targetFile = targetFile },
				policy = "interactive",
				started = "2026-01-01T00:00:00Z",
			} :: any,
			node = docNode,
			tools = workflow.tools(function() end),
			handoffs = {
				condense = {
					behavior = "An agent packet now includes Markdown guides from reads.pack.",
					interfaces = {},
					constraints = {},
					decisions = {},
					open = {},
				},
			},
			history = {},
			attempt = 1,
			feedback = {},
		}
		local opened = agent.session.open(ctx)
		local afterText = if opened.ok and opened.packet then agent.render(opened.packet) else ""
		local withoutGuides = if opened.ok and opened.packet then table.clone(opened.packet) else {}
		withoutGuides.guides = nil
		local beforeText = if opened.ok and opened.packet then agent.render(withoutGuides) else ""
		local voiceBody = string.gsub(string.gsub(runtime.readFile(`{ROOT}/packs/limen/guides/voice.md`), "\r\n", "\n"), "\n+$", "")
		report(
			opened.ok
				and string.find(afterText, "\n## Guides\n\n### guides/voice.md\n\n", 1, true) ~= nil
				and string.find(afterText, voiceBody, 1, true) ~= nil
				and #afterText > #beforeText,
			"limen's technical-writer packet includes packs/limen/guides/voice.md under ## Guides",
			if opened.ok then `before={#beforeText} bytes, after={#afterText} bytes, delta=+{#afterText - #beforeText} bytes` else tostring(opened.summary)
		)
		workspace.removeWorktree(runtime :: any, wt, true)
		local temp = `{runtime.tempDir()}/limen/{runId}`
		if runtime.isDir(temp) then
			pcall(workspace.remove, runtime, temp)
		end
		workspace.remove(runtime, base)
	end
end
