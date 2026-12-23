--!strict
-- A packet's "Committing" section is the commit policy that will judge the
-- plan, after every layer: base, the person's, the product's. On a fixture
-- target whose policy has each `feat` name its scope, the packet says so, and
-- a scripted client that writes exactly the packet's example passes the plan
-- check, where one that writes `feat: ...` fails it; with the fixture's own
-- policy, which asks for no scope, the section does not mention scopes. The
-- person's layer's rules, its body limit among them, appear when it is set
-- and not when it is not. Every example the renderer builds keeps the policy
-- it was built from, judged by the same check the plan gate uses, and a rule
-- the renderer cannot state plainly is listed by its id and message.
--
-- Run from tests/run. No paid session.

local act = require("./fixtures/pull/act")
local commitRules = require("@conventions/commits")
local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local PERSON = `{ROOT}/examples/person`

-- The fixture's policy with each type but docs and chore naming its scope.
local function scoped(f: fixtures.Fixture)
	local file = `{f.root}/packs/example/policies/commits.json`
	local policy = runtime.jsonDecode(runtime.readFile(file)) :: any
	policy.rules[1].scopes = { "greeting", "docs" }
	policy.rules[1].scopeOptional = { "docs", "chore" }
	runtime.writeFile(file, runtime.jsonEncode(policy))
end

-- A run started on the fixture's brief in-process, with or without the
-- example person's layer; its first packet's Committing section; and the
-- result of its implement and commit nodes once `behaviour` works it.
local function packet(f: fixtures.Fixture, person: string, behaviour: act.Behaviour?): (string, workflow.NodeRecord?, workflow.NodeRecord?, string)
	local before = schema.person.chosen()
	schema.person.use(if person == "" then nil else person)
	local impl = shared.registry()
	local wf = shared.implementOnlyWorkflow(f)
	local started = shared.start(f, "interactive", wf, impl)
	local dir = started.dir
	local working = started.checkpoint.working :: any
	local section = ""
	if working and working.packet then
		local text = runtime.readFile(`{dir}/{working.packet.file}`)
		section = string.match(text, "\n## Committing\n(.-)\n## ") or ""
		if behaviour then
			shared.driveNode(dir, behaviour, impl)
		end
	end
	schema.person.use(before)
	local implement: workflow.NodeRecord?, committed: workflow.NodeRecord? = nil, nil
	for _, entry in workflow.read(dir).records do
		if entry.id == "implement" then
			implement = entry
		elseif entry.id == "commit" then
			committed = entry
		end
	end
	return section, implement, committed, dir
end

local function planCheck(record: workflow.NodeRecord?): string
	for _, check in if record then record.checks or {} else {} do
		if check.node == "plan" then
			return `{if check.ok then "passed" else "failed"}: {check.summary}`
		end
	end
	return "not run"
end

local function cleanup(f: fixtures.Fixture, dir: string)
	local view = workflow.read(dir)
	local tree = view.checkpoint.state.worktree
	if tree then
		workspace.removeWorktree(runtime :: any, tree, true)
	end
	workspace.remove(runtime, f.base)
end

return function(report: Report)
	-- A policy that has each feat name its scope.
	local f = fixtures.new(nil)
	scoped(f)
	local section, implement, committed, fDir = packet(f, "", "example")
	report(
		string.find(section, "`<type>(<scope>): <summary>`", 1, true) ~= nil
			and string.find(section, "Only `docs` and `chore` may leave the scope out", 1, true) ~= nil
			and string.find(section, "    feat(greeting): add what the change is for", 1, true) ~= nil,
		"with a policy that has each feat name its scope, the packet says so, its example naming one",
		section
	)
	report(
		string.find(section, "Write each message as Conventional Commits", 1, true) == nil
			and string.find(section, "Each message is judged by the commit policy of base, then example, rule by rule:", 1, true) ~= nil,
		"the section holds no fixed sentence about messages: it says whose policy judges them, rule by rule",
		string.match(section, "Each message[^\n]*") or "none"
	)
	report(
		string.find(planCheck(implement), "passed", 1, true) == 1 and committed ~= nil and committed.status == "passed",
		"a client that writes exactly the packet's example passes the plan check and commits",
		`{planCheck(implement)}; commit {if committed then committed.status else "not run"}`
	)
	cleanup(f, fDir)
	local g = fixtures.new(nil)
	scoped(g)
	local _, unscoped, unscopedCommit, gDir = packet(g, "", "good")
	report(
		string.find(planCheck(unscoped), "passed", 1, true) == 1
			and unscopedCommit ~= nil
			and unscopedCommit.status == "failed"
			and string.find(unscopedCommit.summary, "a feat names its scope", 1, true) ~= nil,
		"and one that writes feat: with no scope passes the plan script (which checks only files and flags) and is refused when committing",
		`{planCheck(unscoped)}; commit: {if unscopedCommit then unscopedCommit.summary else "not run"}`
	)
	cleanup(g, gDir)

	-- The fixture's own policy, which asks for no scope: read from the shared accepted run.
	local acc = shared.accepted()
	local plainPacket = runtime.readFile(`{acc.dir}/packets/implement-1.md`)
	local plain = string.match(plainPacket, "\n## Committing\n(.-)\n## ") or ""
	report(
		plain ~= "" and string.find(string.lower(plain), "scope", 1, true) == nil and string.find(plain, "`<type>: <summary>`", 1, true) ~= nil,
		"with a policy that asks for no scope, the section does not mention scopes",
		plain
	)
	report(
		string.find(plain, "at most 6 line(s)", 1, true) == nil and string.find(plain, "body-lines", 1, true) == nil,
		"without the person's layer, its body limit is not in the section",
		string.match(plain, "Each message[^\n]*") or ""
	)
	local p = fixtures.new(nil)
	local withPerson, _, _, pDir = packet(p, PERSON)
	report(
		string.find(withPerson, "- body-lines: The body, after the first line and a blank line, is at most 6 line(s)", 1, true) ~= nil
			and string.find(withPerson, "- imperative-summary: ", 1, true) ~= nil
			and string.find(withPerson, "base, then person, then example", 1, true) ~= nil,
		"with the person's layer set, its rules reach the section, the six-line body among them",
		string.match(withPerson, "Each message.-\n\n") or withPerson
	)
	cleanup(p, pDir)

	-- Every example keeps the policy it was built from, by the plan gate's own check.
	local kept = {}
	for _, entry in {
		{ name = "base", dir = `{ROOT}/packs/base` },
		{ name = "layered", dir = `{ROOT}/tests/fixtures/valid/layered-pack` },
		{ name = "limen", dir = `{ROOT}/packs/limen` },
	} do
		for _, person in { false, PERSON } :: { string | false } do
			local loaded = schema.load.pack(entry.dir, { person = person, packs = `{ROOT}/packs` }) :: schema.LoadedPack
			local policy = loaded.policies.commits :: commitRules.Policy
			local example = commitRules.example(policy)
			local findings = if example then commitRules.check(policy, example) else { "no example" }
			table.insert(kept, `{entry.name}{if person then "+person" else ""}: {if #findings == 0 then "kept" else table.concat(findings, "; ")}`)
		end
	end
	local allKept = true
	for _, line in kept do
		allKept = allKept and string.find(line, ": kept$") ~= nil
	end
	report(allKept, "the example built from each pack's policy, with and without the person's layer, keeps that policy", table.concat(kept, " | "))

	-- A rule the renderer cannot state is listed by id and message, not dropped.
	local lines = commitRules.describe({
		kind = "commits",
		layers = {},
		rules = { { id = "header", check = "header", types = { "feat" } }, { id = "house-style", check = "mystery", says = "messages follow the house style guide" } },
	})
	report(
		#lines == 2 and lines[2] == "- house-style: messages follow the house style guide",
		"a rule whose check the renderer cannot state is listed by its id and message",
		table.concat(lines, " | ")
	)
end
