--!strict
-- Rendered packets state the two rules that end attempts when unstated:
-- the finishing command's optional note and the characters it may not contain,
-- derived from launch.ANYTHING, and a cleared handoff's verbatim copy limit,
-- derived from clearance.RUN. Changing either constant changes the rendered
-- text, and nodes without a cleared handoff do not state the clearance rule.
--
-- Run from tests/run.

local act = require("./fixtures/pull/act")
local agent = require("@work/agent")
local clearance = require("@gates/clearance")
local fixtures = require("./fixtures/sprint/fixture")
local launch = require("@workflow/launch")
local runtime = require("@runtime")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local function registry(): workflow.Implementations
	local implementations = workflow.implementations()
	work.register(implementations)
	return implementations
end

local function commandsSection(text: string): string
	return string.match(text, "\n## Commands\n(.-)\n## ") or ""
end

local function handoffSection(text: string): string
	return string.match(text, "\n## The handoff\n(.-)\n## ") or ""
end

local function cleanupFixture(f: fixtures.Fixture, dir: string)
	if runtime.isFile(`{dir}/run.json`) then
		local view = workflow.read(dir)
		local tree = view.checkpoint.state.worktree
		if tree then
			pcall(workspace.removeWorktree, runtime :: any, tree, true)
		end
		local temp = `{runtime.tempDir()}/jig/{view.run.id}`
		if runtime.isDir(temp) then
			pcall(workspace.remove, runtime, temp)
		end
	end
	pcall(workspace.remove, runtime, f.base)
end

return function(report: Report)
	local implementations = registry()

	-- A sprint fixture run: inspect the real rendered packets for implement,
	-- condense and document.
	local f = fixtures.new(nil)
	local created = workflow.create({
		file = fixtures.SPRINT,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = f.brief },
		policy = "chained",
		implementations = implementations,
	})
	workflow.resume({ dir = created.dir, implementations = implementations })

	local packets: { [string]: string } = {}
	for _ = 1, 10 do
		local view = workflow.read(created.dir)
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		local node = view.awaiting.node
		local text = workflow.packet(created.dir, implementations) :: string
		packets[node] = text
		local acted = act.act(text, "good")
		local closing: workflow.Closing = if acted.done then { by = "client", note = acted.note } else { by = "runner" }
		workflow.resume({ dir = created.dir, closing = closing, implementations = implementations })
	end

	local expectedForbids = launch.forbids(launch.ANYTHING)
	local allHoldNote = true
	local missingNote: { string } = {}
	for _, node in { "implement", "condense", "document" } do
		local section = commandsSection(packets[node] or "")
		local ok = string.find(section, '--note "<text>"', 1, true) ~= nil and string.find(section, "[^", 1, true) == nil
		for _, name in expectedForbids do
			if string.find(section, name, 1, true) == nil then
				ok = false
				table.insert(missingNote, `{node} missing "{name}"`)
			end
		end
		if not ok then
			allHoldNote = false
			if #missingNote == 0 then
				table.insert(missingNote, `{node}: {section}`)
			end
		end
	end
	report(
		allHoldNote and #expectedForbids > 0,
		"every rendered packet's Commands section states the optional note and every character launch.ANYTHING forbids in plain words",
		if allHoldNote then table.concat(expectedForbids, ", ") else table.concat(missingNote, "; ")
	)

	local copyRule = clearance.copyRule(clearance.RUN)
	local condenseHandoff = handoffSection(packets.condense or "")
	report(
		string.find(condenseHandoff, copyRule, 1, true) ~= nil and string.find(condenseHandoff, `{clearance.RUN} words`, 1, true) ~= nil,
		"the handoff packet for a cleared node states the clearance copy rule derived from clearance.RUN",
		condenseHandoff
	)

	local implementHas = string.find(packets.implement or "", "words in a row", 1, true) ~= nil
	local documentHas = string.find(packets.document or "", "words in a row", 1, true) ~= nil
	report(
		not implementHas and not documentHas,
		"packets whose nodes have no handoff (implement and document) do not state the clearance copy rule",
		`implement={tostring(implementHas)}, document={tostring(documentHas)}`
	)
	cleanupFixture(f, created.dir)

	-- A handoff node whose workflow has no clearance check does not state the rule.
	local unchecked = fixtures.new(nil)
	local noClearanceFile = `{unchecked.base}/sprint-no-clearance.json`
	runtime.writeFile(
		noClearanceFile,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			patch = { clearance = { run = "paths" } },
		})
	)
	local createdUnchecked = workflow.create({
		file = noClearanceFile,
		root = unchecked.root,
		runs = `{unchecked.base}/runs`,
		inputs = { brief = unchecked.brief },
		policy = "chained",
		implementations = implementations,
	})
	workflow.resume({ dir = createdUnchecked.dir, implementations = implementations })
	local uncheckedCondense = ""
	for _ = 1, 5 do
		local view = workflow.read(createdUnchecked.dir)
		if not (view.checkpoint.status == "awaiting" and view.awaiting and view.awaiting.kind == "agent") then
			break
		end
		local text = workflow.packet(createdUnchecked.dir, implementations) :: string
		if view.awaiting.node == "condense" then
			uncheckedCondense = text
			break
		end
		local acted = act.act(text, "good")
		workflow.resume({ dir = createdUnchecked.dir, closing = { by = "client", note = acted.note }, implementations = implementations })
	end
	report(
		uncheckedCondense ~= "" and string.find(uncheckedCondense, "## The handoff", 1, true) ~= nil and string.find(uncheckedCondense, "words in a row", 1, true) == nil,
		"a handoff node without a clearance check does not state the clearance copy rule",
		handoffSection(uncheckedCondense)
	)
	cleanupFixture(unchecked, createdUnchecked.dir)

	-- Direct rendering with modified rule inputs changes the rendered text.
	local sample = {
		run = "run-1",
		node = "condense",
		attempt = 1,
		role = "engineer",
		workspace = "/tmp/ws",
		inputs = { "- diff.patch: the diff" },
		show = "jig work show run-1",
		done = "jig work done run-1",
		noteForbids = "[^;!\\n]*",
		handoff = {
			to = "document",
			description = "what changed",
			file = "/tmp/ws/.jig/local/run/handoff.json",
			fields = { "- behavior: string, required" },
			clearance = 5,
		},
	}
	local customRendered = agent.render(sample)
	report(
		string.find(customRendered, "semicolons, exclamation marks or newlines", 1, true) ~= nil
			and string.find(customRendered, "at signs", 1, true) == nil
			and string.find(customRendered, "Copy no run of 5 words in a row", 1, true) ~= nil
			and string.find(customRendered, "8 words", 1, true) == nil,
		"nodes.render updates both rules directly when given a different character class and word run",
		string.match(customRendered, "\n(%- `jig work done[^\n]*)") or "no done line"
	)

	-- Mutating the source constants launch.ANYTHING and clearance.RUN in a
	-- temporary copy of src/ changes what the renderer prints without overrides.
	local copyDir = `{runtime.tempDir()}/jig-tests-packets-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, copyDir)
	runtime.writeFile(`{copyDir}/.luaurc`, runtime.readFile(`{fixtures.ROOT}/.luaurc`))
	fixtures.copyTree(`{fixtures.ROOT}/src`, `{copyDir}/src`)

	local launchFile = `{copyDir}/src/workflow/launch.luau`
	local launchSource = runtime.readFile(launchFile)
	local launchPatched, launchCount = string.gsub(launchSource, 'launch%.ANYTHING = "%[%^;&|%$%(%){}<>`@\\\\r\\\\n%]%*"', 'launch.ANYTHING = "[^;&|$(){}<>`#\\\\r\\\\n]*"', 1)
	runtime.writeFile(launchFile, launchPatched)

	local clearanceFile = `{copyDir}/src/gates/clearance.luau`
	local clearanceSource = runtime.readFile(clearanceFile)
	local clearancePatched, clearanceCount = string.gsub(clearanceSource, "local RUN = 8", "local RUN = 5", 1)
	runtime.writeFile(clearanceFile, clearancePatched)

	local probeFile = `{copyDir}/probe.luau`
	runtime.writeFile(
		probeFile,
		table.concat({
			'local agent = require("@work/agent")',
			'local runtime = require("@runtime")',
			"local text = agent.render({",
			'\trun = "run-1",',
			'\tnode = "condense",',
			"\tattempt = 1,",
			'\tworkspace = "/tmp/ws",',
			'\tinputs = { "- diff.patch: the diff" },',
			'\tshow = "jig work show run-1",',
			'\tdone = "jig work done run-1",',
			"\thandoff = {",
			'\t\tto = "document",',
			'\t\tdescription = "what changed",',
			'\t\tfile = "/tmp/ws/.jig/local/run/handoff.json",',
			'\t\tfields = { "- behavior: string, required" },',
			"\t},",
			"})",
			"runtime.print(text)",
		}, "\n") .. "\n"
	)
	local probe = runtime.run(runtime.executable, { "run", probeFile }, { cwd = copyDir })
	local out = probe.stdout
	report(
		launchCount == 1
			and clearanceCount == 1
			and probe.ok
			and string.find(out, "hash signs", 1, true) ~= nil
			and string.find(out, "at signs", 1, true) == nil
			and string.find(out, "Copy no run of 5 words in a row", 1, true) ~= nil
			and string.find(out, "8 words", 1, true) == nil,
		"changing launch.ANYTHING and clearance.RUN in source changes the rendered packet text accordingly",
		if probe.ok then (string.match(out, "\n(%- `jig work done[^\n]*)") or "rendered") .. " | " .. (string.match(out, "(Copy no run[^\n]*)") or "no copy rule") else probe.stderr
	)
	pcall(workspace.remove, runtime, copyDir)
end
