--!strict
-- Layering, and the policies it composes, without a session:
--
--   * packs compose base, then product, then target, a later layer winning
--     by id, and taking a layer away breaks what depended on it, on synthetic
--     packs and on a layered fixture pack over base;
--   * a layer removes a lower layer's role, rule or node by id, and an id no
--     lower layer has is an error;
--   * a layered fixture commit policy, base and the fixture layer composed,
--     fails each witness naming the rule, and passes a clean message;
--   * the example person's layer, composed between base and the fixture layer,
--     adds the voice rules: each of their witnesses fails with it and passes
--     without it, and changing the layer updates the composed policy;
--   * a workflow override replaces one node and leaves every other as the
--     base has it, and an unknown id is an error;
--   * a record template renders sections, escapes, and standalone tags;
--   * `limen init` drafts a target and a pack into `.limen/` that validate, own
--     every tracked file once, and are marked for review.
--
-- Run from tests/run.

local commitRules = require("@conventions/commits")
local runtime = require("@runtime")
local schema = require("@schema")
local template = require("@template")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function scratch(name: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{name}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function write(path: string, value: unknown)
	workspace.makeDirs(runtime :: any, string.match(path, "^(.*)/[^/]+$") :: string)
	runtime.writeFile(path, if typeof(value) == "string" then value else runtime.jsonEncode(value))
end

local function copyTree(from: string, to: string)
	workspace.makeDirs(runtime :: any, to)
	for _, name in runtime.listDir(from) do
		if runtime.isDir(`{from}/{name}`) then
			copyTree(`{from}/{name}`, `{to}/{name}`)
		else
			runtime.writeFile(`{to}/{name}`, runtime.readFile(`{from}/{name}`))
		end
	end
end

local function naming(issues: { string }, text: string): boolean
	for _, issue in issues do
		if string.find(issue, text, 1, true) then
			return true
		end
	end
	return false
end

local function roleIn(loaded: schema.LoadedPack?, id: string): schema.Role?
	for _, role in if loaded then loaded.roles else {} do
		if role.id == id then
			return role
		end
	end
	return nil
end

local function ruleIn(policy: schema.ComposedPolicy?, id: string): schema.PolicyRule?
	for _, rule in if policy then policy.rules else {} do
		if rule.id == id then
			return rule
		end
	end
	return nil
end

-- Three layers: base, a product over it, and a target's layer over that.
local function layers(dir: string)
	local empty = { targets = {}, pack = runtime.jsonArray({}) }
	write(`{dir}/base/pack.json`, {
		id = "base",
		version = "0.1.0",
		extends = runtime.jsonArray({}),
		roles = { "roles/writer.json" },
		policies = { commits = "policies/commits.json" },
		templates = { record = "templates/record.md" },
	})
	write(`{dir}/base/roles/writer.json`, {
		id = "writer",
		label = "Writer",
		audience = "Readers of any project",
		owns = {},
		reads = empty,
		forbids = { paths = {}, vocabulary = { "internal" } },
		exposes = {},
	})
	write(`{dir}/base/policies/commits.json`, {
		id = "commits",
		version = "0.1.0",
		source = "the base layer",
		rules = {
			{ id = "header", check = "header", types = { "feat", "fix", "docs" } },
			{ id = "header-length", check = "header-length", max = 100 },
			{ id = "ascii", check = "ascii" },
		},
	})
	write(`{dir}/base/templates/record.md`, "# {{title}}\n")
	write(`{dir}/product/pack.json`, {
		id = "product",
		version = "0.2.0",
		extends = { "base@0.1.0" },
		roles = { "roles/writer.json" },
		policies = { commits = "policies/commits.json" },
	})
	-- Binds the writer to the target, taking its label, audience and forbids from base.
	write(`{dir}/product/roles/writer.json`, {
		id = "writer",
		owns = { example = { "docs/**" } },
		reads = { targets = { example = { "docs/**" } } },
	})
	write(`{dir}/product/policies/commits.json`, {
		id = "commits",
		version = "0.1.0",
		source = "the product layer",
		rules = { { id = "header-length", max = 72 } },
	})
	write(`{dir}/target/pack.json`, {
		id = "target",
		version = "0.3.0",
		extends = { "product@0.2.0" },
		roles = { "roles/writer.json" },
		policies = { commits = "policies/commits.json" },
		templates = { record = "templates/record.md" },
	})
	write(`{dir}/target/roles/writer.json`, { id = "writer", audience = "Readers of this one target" })
	write(`{dir}/target/policies/commits.json`, {
		id = "commits",
		version = "0.1.0",
		source = "the target layer",
		rules = { { id = "ascii", off = true }, { id = "body-lines", check = "body-lines", max = 3 } },
	})
	write(`{dir}/target/templates/record.md`, "Target: {{title}}\n")
end

return function(report: Report)
	-- Layer order: base, then product, then target; a later layer wins by id.
	local dir = scratch("layering")
	layers(dir)
	local loaded, issues = schema.load.pack(`{dir}/target`)
	local writer = roleIn(loaded, "writer")
	local policy = if loaded then loaded.policies.commits else nil
	local order = {}
	for _, layer in if loaded then loaded.layers else {} do
		table.insert(order, layer.id)
	end
	report(table.concat(order, " ") == "base product target", "a pack composes its layers base, then product, then target", if loaded then table.concat(order, " ") else table.concat(issues, "; "))
	report(
		writer ~= nil
			and writer.audience == "Readers of this one target"
			and writer.label == "Writer"
			and table.concat(writer.owns.example or {}, ",") == "docs/**"
			and table.concat(writer.forbids.vocabulary, ",") == "internal",
		"a role takes each field from the latest layer that sets it: the target's audience, the product's owns, base's label and forbids",
		if writer then runtime.jsonEncode(writer) else table.concat(issues, "; ")
	)
	local length = ruleIn(policy, "header-length")
	report(
		length ~= nil and length.max == 72 and ruleIn(policy, "ascii") == nil and ruleIn(policy, "body-lines") ~= nil and ruleIn(policy, "header") ~= nil,
		"a policy is patched rule by rule: the product's header length wins over base's, the target turns ascii off and adds body-lines, base's header stays",
		if policy then runtime.jsonEncode(policy.rules) else "no policy"
	)
	report(
		loaded ~= nil and loaded.templates.record == `{dir}/target/templates/record.md`,
		"a later layer's template of the same name wins",
		if loaded then tostring(loaded.templates.record) else "not loaded"
	)

	-- Without base, what depended on it is named.
	runtime.removeDir(`{dir}/base`)
	local orphan, orphanIssues = schema.load.pack(`{dir}/product`)
	report(
		orphan == nil
			and naming(orphanIssues, "pack.extends[1]: base@0.1.0: no pack at")
			and naming(orphanIssues, "roles/writer.json: role.label: is required")
			and naming(orphanIssues, "header-length patches no rule of a lower layer"),
		"taking base away fails the product, naming the missing layer, the role field base gave, and the rule base held",
		table.concat(orphanIssues, "; ")
	)
	layers(dir)
	local productPolicy = runtime.jsonDecode(runtime.readFile(`{dir}/product/policies/commits.json`)) :: any
	table.insert(productPolicy.rules, { id = "no-such-rule", max = 1 })
	write(`{dir}/product/policies/commits.json`, productPolicy)
	local _, unknownIssues = schema.load.pack(`{dir}/product`)
	report(naming(unknownIssues, "no-such-rule patches no rule of a lower layer"), "a patch of a rule id no lower layer has is an error, never ignored", table.concat(unknownIssues, "; "))
	layers(dir)
	local wrong = runtime.jsonDecode(runtime.readFile(`{dir}/product/pack.json`)) :: any
	wrong.extends = { "base@9.9.9" }
	write(`{dir}/product/pack.json`, wrong)
	local _, versionIssues = schema.load.pack(`{dir}/product`)
	report(naming(versionIssues, "pack.extends[1]: base@9.9.9:") and naming(versionIssues, "is base@0.1.0"), "a layer at another version than the one named is an error", table.concat(versionIssues, "; "))

	-- Removal by id: the target's layer takes out base's writer and base's ascii rule.
	layers(dir)
	local remover = runtime.jsonDecode(runtime.readFile(`{dir}/target/pack.json`)) :: any
	remover.roles = runtime.jsonArray({})
	remover.remove = { roles = { "writer" } }
	write(`{dir}/target/pack.json`, remover)
	write(`{dir}/target/policies/commits.json`, { id = "commits", version = "0.1.0", source = "the target layer", rules = runtime.jsonArray({}), remove = { "ascii" } })
	local removed, removedIssues = schema.load.pack(`{dir}/target`)
	local removedPolicy = if removed then removed.policies.commits else nil
	report(
		removed ~= nil and roleIn(removed, "writer") == nil and ruleIn(removedPolicy, "ascii") == nil and ruleIn(removedPolicy, "header") ~= nil,
		"a layer removes a lower layer's role and rule by id, and keeps every other",
		if removed then `{#removed.roles} role(s); rules {runtime.jsonEncode(removedPolicy and removedPolicy.rules)}` else table.concat(removedIssues, "; ")
	)
	remover.remove = { roles = { "editor" } }
	write(`{dir}/target/pack.json`, remover)
	write(`{dir}/target/policies/commits.json`, { id = "commits", version = "0.1.0", source = "the target layer", rules = runtime.jsonArray({}), remove = { "no-such-rule" } })
	local _, unknownRemoval = schema.load.pack(`{dir}/target`)
	report(
		naming(unknownRemoval, "pack.remove.roles[1]: no lower layer has a role editor") and naming(unknownRemoval, "policy.remove[1]: no lower layer has the rule no-such-rule"),
		"removing a role or a rule no lower layer has is an error, naming it",
		table.concat(unknownRemoval, "; ")
	)
	layers(dir)
	local both = runtime.jsonDecode(runtime.readFile(`{dir}/target/pack.json`)) :: any
	both.remove = { roles = { "writer" } }
	write(`{dir}/target/pack.json`, both)
	local _, bothIssues = schema.load.pack(`{dir}/target`)
	report(naming(bothIssues, "this layer both removes and gives a role writer"), "a layer that removes an id and gives it too is an error", table.concat(bothIssues, "; "))
	workspace.remove(runtime, dir)

	-- A fixture pack extending this repository's base, and depending on it.
	local LAYERED = `{ROOT}/tests/fixtures/valid/layered-pack`
	local PACKS = `{ROOT}/packs`
	local layered, layeredIssues = schema.load.pack(LAYERED, { packs = PACKS })
	local layeredOrder: { string } = {}
	for _, layer in if layered then layered.layers else {} do
		table.insert(layeredOrder, `{layer.id}@{layer.version}`)
	end
	report(table.concat(layeredOrder, " ") == "base@0.2.0 layered@0.1.0", "the layered fixture pack composes over packs/base", if layered then table.concat(layeredOrder, " ") else table.concat(layeredIssues, "; "))
	report(layered ~= nil and roleIn(layered, "engineer") == nil and roleIn(layered, "core-engineer") ~= nil, "the layered fixture removes base's engineer, which it never binds", if layered then `{#layered.roles} role(s)` else "not loaded")
	local alone = scratch("layered-alone")
	copyTree(LAYERED, `{alone}/layered`)
	local _, aloneIssues = schema.load.pack(`{alone}/layered`)
	report(
		naming(aloneIssues, "pack.extends[1]: base@0.2.0: no pack at")
			and naming(aloneIssues, "header patches no rule of a lower layer")
			and naming(aloneIssues, "pack.remove.roles[1]: no lower layer has a role engineer"),
		"the layered fixture pack without base fails, naming base, the rule of base it patches and the role it removes",
		table.concat(aloneIssues, "; ")
	)
	workspace.remove(runtime, alone)

	-- The layered fixture commit policy, composed: each witness fails naming
	-- its rule, for the reason the rule exists.
	local function findsRule(policy: any, message: string, rule: string, says: string): boolean
		for _, finding in commitRules.findings(policy, message) do
			if finding.rule == rule and string.find(finding.says, says, 1, true) ~= nil then
				return true
			end
		end
		return false
	end
	local layeredPolicy: any = (if layered then layered.policies.commits else nil) or { kind = "commits", layers = {}, rules = {} }
	report(#layeredPolicy.rules > 0 and #commitRules.validate(layeredPolicy) == 0, "the layered fixture's composed commit policy holds only rules the evaluator can judge", table.concat(commitRules.validate(layeredPolicy), "; "))
	for _, case in
		{
			{ "a Co-Authored-By trailer naming a tool", "feat(core): keep each module's storage\n\nCo-Authored-By: Assistant <noreply@anthropic.com>", "no-tool-attribution", "a trailer naming a tool" },
			{ "a build type", "build(core): pin the toolchain", "header", "the type build is not one of" },
			{ "a feat with no scope", "feat: keep each module's storage", "header", "a feat names its scope" },
			{ "a milestone reference", "docs: describe storage for milestone 6", "planning-references", "it holds a milestone" },
		}
	do
		report(findsRule(layeredPolicy, case[2], case[3], case[4]), `the layered commit policy fails {case[1]}, naming {case[3]}`, table.concat(commitRules.check(layeredPolicy, case[2]), "; "))
	end
	local clean = commitRules.check(layeredPolicy, "feat(core): keep each module's storage in one file\n\nA write goes through a temporary file and a rename.")
	report(#layeredPolicy.rules > 0 and #clean == 0, "the layered commit policy passes a clean message", table.concat(clean, "; "))
	-- Without the layered fixture, base alone lets each of its own witnesses through.
	local base = schema.load.pack(`{ROOT}/packs/base`)
	local basePolicy: any = (if base then base.policies.commits else nil) or { kind = "commits", layers = {}, rules = {} }
	local baseOnly = commitRules.check(basePolicy, "build: pin the toolchain for milestone 6")
	report(#basePolicy.rules > 0 and #baseOnly == 0, "base alone passes a build type and a milestone, so the layered fixture is what refuses them", table.concat(baseOnly, "; "))

	-- The person's layer: the example pack, composed with base and the layered fixture.
	local PERSON = `{ROOT}/examples/person`
	local withPerson, personIssues = schema.load.pack(LAYERED, { person = PERSON, packs = PACKS })
	local withoutPerson = schema.load.pack(LAYERED, { person = false, packs = PACKS })
	local personLayers: { string } = {}
	for _, layer in if withPerson then withPerson.layers else {} do
		table.insert(personLayers, `{layer.id}@{layer.version}`)
	end
	report(
		table.concat(personLayers, " ") == "base@0.2.0 person@0.2.0 layered@0.1.0"
			and withPerson ~= nil
			and withPerson.person ~= nil
			and withoutPerson ~= nil
			and withoutPerson.person == nil,
		"the person's layer composes between base and the product, and a pack without one is valid",
		if withPerson then table.concat(personLayers, " ") else table.concat(personIssues, "; ")
	)
	local personPolicy: any = (if withPerson then withPerson.policies.commits else nil) or { kind = "commits", layers = {}, rules = {} }
	local plainPolicy: any = (if withoutPerson then withoutPerson.policies.commits else nil) or { kind = "commits", layers = {}, rules = {} }
	local seven = "fix(core): keep the tray's menu in step\n\n" .. table.concat({ "One.", "Two.", "Three.", "Four.", "Five.", "Six.", "Seven." }, "\n")
	for _, case in
		{
			{ "a body of 7 lines", seven, "body-lines", "the body is 7 lines, more than 6" },
			{ "a dash as punctuation", "fix(core): keep the tray - and its menu", "no-dashes", "uses a dash as punctuation" },
			{ "a summary that is not imperative", "fix(core): added the tray's menu", "imperative-summary", "added" },
		}
	do
		local failsWith = findsRule(personPolicy, case[2], case[3], case[4])
		local passesWithout = #plainPolicy.rules > 0 and #commitRules.check(plainPolicy, case[2]) == 0
		report(
			failsWith and passesWithout,
			`{case[1]} fails the layered policy with the person's layer, naming {case[3]}, and passes without it`,
			`with: {table.concat(commitRules.check(personPolicy, case[2]), "; ")}; without: {table.concat(commitRules.check(plainPolicy, case[2]), "; ")}`
		)
	end
	local cleanWith = commitRules.check(personPolicy, "feat(core): keep each module's storage in one file\n\nA write goes through a temporary file and a rename.")
	report(#personPolicy.rules > 0 and #cleanWith == 0, "the layered policy with the person's layer passes a clean message", table.concat(cleanWith, "; "))

	-- Changing the person's layer changes the composed policy; loaded.person
	-- records the layer when present and is nil without one.
	local changedPerson = scratch("person")
	copyTree(PERSON, changedPerson)
	local changedPolicy = runtime.jsonDecode(runtime.readFile(`{changedPerson}/policies/commits.json`)) :: any
	changedPolicy.rules[1].max = 7
	write(`{changedPerson}/policies/commits.json`, changedPolicy)
	local withChanged = schema.load.pack(LAYERED, { person = changedPerson, packs = PACKS })
	local changedCommits: any = (if withChanged then withChanged.policies.commits else nil) or { kind = "commits", layers = {}, rules = {} }
	local changedRule = ruleIn(changedCommits, "body-lines")
	report(
		withChanged ~= nil
			and changedRule ~= nil
			and changedRule.max == 7
			and #commitRules.check(changedCommits, seven) == 0,
		"changing a rule in the person's layer updates the composed policy",
		if changedRule then `body-lines max={tostring(changedRule.max)}` else "not loaded"
	)
	report(
		withoutPerson ~= nil
			and withoutPerson.person == nil
			and withPerson ~= nil
			and withPerson.person ~= nil
			and withPerson.person.id == "person"
			and withPerson.person.person == true,
		"the loaded pack records the person's layer when composed, and leaves person nil without one",
		if withPerson and withPerson.person then `{withPerson.person.id}@{withPerson.person.version}` else "none"
	)
	workspace.remove(runtime, changedPerson)
	local extending = scratch("person-extends")
	copyTree(PERSON, extending)
	local extendingPack = runtime.jsonDecode(runtime.readFile(`{extending}/pack.json`)) :: any
	extendingPack.extends = { "base@0.2.0" }
	write(`{extending}/pack.json`, extendingPack)
	local _, extendsIssues = schema.load.pack(LAYERED, { person = extending, packs = PACKS })
	local _, missingIssues = schema.load.pack(LAYERED, { person = `{extending}/nowhere`, packs = PACKS })
	report(
		naming(extendsIssues, "a person's layer extends nothing") and naming(missingIssues, "the person's layer:"),
		"a person's layer that extends a pack, or one named and not there, is an error",
		`{table.concat(extendsIssues, "; ")} | {table.concat(missingIssues, "; ")}`
	)
	workspace.remove(runtime, extending)

	-- A workflow override: one node replaced, every other as the base has it.
	local work = scratch("override")
	local sprint = `{ROOT}/workflows/sprint.json`
	write(`{work}/override.json`, { extends = sprint, patch = { implement = { budget = { usd = 5, turns = 100 }, retries = 1 } } })
	local baseWf = workflow.load(sprint, nil, ROOT)
	local over, overIssues = workflow.load(`{work}/override.json`, nil, ROOT)
	local changed, same = {}, 0
	if baseWf and over then
		for index, node in over.nodes do
			if runtime.jsonEncode(node) == runtime.jsonEncode(baseWf.nodes[index]) then
				same += 1
			else
				table.insert(changed, node.id)
			end
		end
	end
	local implement = nil
	for _, node in if over then over.nodes else {} do
		if node.id == "implement" then
			implement = node
		end
	end
	report(
		baseWf ~= nil and over ~= nil and #over.nodes == #baseWf.nodes and table.concat(changed, ",") == "implement" and same == #baseWf.nodes - 1
			and implement ~= nil and implement.budget.usd == 5 and implement.retries == 1 and table.concat(implement.checks or {}, ",") == "commands,ownership,paths,comments,plan",
		"an override by node id replaces the fields it names in that node, and every other node is the base's, byte for byte",
		if over then `changed {table.concat(changed, ",")}; {same} of {#over.nodes} the same` else table.concat(overIssues, "; ")
	)
	write(`{work}/unknown.json`, { extends = sprint, patch = { implemnt = { retries = 1 } } })
	local _, unknownNode = workflow.load(`{work}/unknown.json`, nil, ROOT)
	report(naming(unknownNode, "workflow.patch.implemnt:") and naming(unknownNode, "has no node called implemnt"), "patching a node id the base does not have is an error, naming it", table.concat(unknownNode, "; "))
	write(`{work}/twice.json`, { extends = sprint, add = { { id = "record", kind = "deterministic", run = "record" } } })
	local _, twice = workflow.load(`{work}/twice.json`, nil, ROOT)
	report(naming(twice, "has a node called record already"), "adding a node the base already has is an error", table.concat(twice, "; "))
	write(`{work}/rewired.json`, {
		extends = sprint,
		patch = { ["commit-rules"] = { next = "lint" } },
		add = { { id = "lint", kind = "gate", run = "commands", next = "review", onFail = "review" } },
	})
	local rewired, rewiredIssues = workflow.load(`{work}/rewired.json`, nil, ROOT)
	report(rewired ~= nil and rewired.nodes[#rewired.nodes].id == "lint", "an override adds a node and rewires next to reach it, and the result validates", table.concat(rewiredIssues, "; "))
	-- Removal of a node: what named it must be rewired, or the result does not validate.
	write(`{work}/removed.json`, { extends = sprint, remove = { "paths" }, patch = { implement = { checks = { "commands", "ownership", "comments", "plan" } } } })
	local removedWf, removedWfIssues = workflow.load(`{work}/removed.json`, nil, ROOT)
	local hasPaths = false
	for _, node in if removedWf then removedWf.nodes else {} do
		hasPaths = hasPaths or node.id == "paths"
	end
	report(
		removedWf ~= nil and baseWf ~= nil and not hasPaths and #removedWf.nodes == #baseWf.nodes - 1,
		"an override removes a node by id, and the workflow without it validates once nothing names it",
		table.concat(removedWfIssues, "; ")
	)
	write(`{work}/still-named.json`, { extends = sprint, remove = { "paths" } })
	local _, stillNamed = workflow.load(`{work}/still-named.json`, nil, ROOT)
	report(#stillNamed > 0 and naming(stillNamed, "paths"), "removing a node another still names fails validation, naming it", table.concat(stillNamed, "; "))
	write(`{work}/remove-unknown.json`, { extends = sprint, remove = { "pathz" } })
	local _, removeUnknown = workflow.load(`{work}/remove-unknown.json`, nil, ROOT)
	report(naming(removeUnknown, "workflow.remove[1]:") and naming(removeUnknown, "has no node called pathz"), "removing a node id the base does not have is an error, naming it", table.concat(removeUnknown, "; "))
	write(`{work}/dangling.json`, { extends = sprint, patch = { ["commit-rules"] = { next = "nowhere" } } })
	local _, dangling = workflow.load(`{work}/dangling.json`, nil, ROOT)
	report(naming(dangling, "no node is called nowhere"), "the composed workflow is validated: a rewired next naming no node fails", table.concat(dangling, "; "))
	workspace.remove(runtime, work)

	-- Templates.
	local rendered = template.render(
		"{{! a comment }}\n# {{title}}\n\n{{#items}}\n- {{name}}: {{note}}\n{{/items}}\n{{^items}}\nNone.\n{{/items}}\n{{#items.1}}\nFirst: {{name}}\n{{/items.1}}\n{{{raw}}}\n",
		{ title = "A | b", items = { { name = "one", note = "line\nbreak" }, { name = "two" } }, raw = "| kept |" }
	)
	report(
		rendered == "# A \\| b\n\n- one: line break\n- two: \nFirst: one\n| kept |\n",
		"a template renders lists, inverted sections, a list's first item and raw values, escapes | and line breaks, and drops standalone tags' lines",
		rendered
	)
	local emptyRendered = template.render("{{#items}}\n- {{.}}\n{{/items}}\n{{^items}}\nNone.\n{{/items}}\n", { items = {} })
	report(emptyRendered == "None.\n", "an empty list renders its inverted section alone", emptyRendered)
	local ok, problem = pcall(template.render, "{{#open}}never closed", {})
	report(not ok and string.find(tostring(problem), "never closed", 1, true) ~= nil, "a section never closed is an error", tostring(problem))

	-- limen init on a fixture repository.
	local initBase = scratch("init")
	local repo = `{initBase}/sample-app`
	local sample: { [string]: string } = {
		["Cargo.toml"] = '[package]\nname = "sample"\n',
		["src/main.rs"] = "fn main() {}\n",
		["rokit.toml"] = "[tools]\n",
		["site/package.json"] = '{ "scripts": { "build": "astro build", "test": "vitest" } }\n',
		["site/pnpm-lock.yaml"] = "lockfileVersion: 9\n",
		["docs/guide.md"] = "# Guide\n",
		["README.md"] = "# Sample\n",
		["LICENSE"] = "MIT\n",
	}
	for path, text in sample do
		write(`{repo}/{path}`, text)
	end
	local function git(args: { string }): runtime.RunResult
		local full = { "-C", repo }
		table.move(args, 1, #args, 3, full)
		return runtime.run("git", full)
	end
	git({ "init", "-q", "-b", "main" })
	git({ "add", "." })
	git({ "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "feat: add the sample" })
	local function limen(args: { string }): runtime.RunResult
		local argv = { "run", `{ROOT}/limen.luau` }
		table.move(args, 1, #args, #argv + 1, argv)
		-- No person's layer, whatever this machine has: the draft is judged as drafted.
		return runtime.run(runtime.executable, argv, { cwd = ROOT, env = { LIMEN_PERSON = "" } })
	end
	local drafted = limen({ "init", repo })
	local seatFile = `{repo}/.limen/limen.json`
	local target = if runtime.isFile(seatFile) then runtime.jsonDecode(runtime.readFile(seatFile)) :: any else {}
	local checkIds = {}
	for _, item in target.checks or {} do
		table.insert(checkIds, `{item.id}:{item.cwd}:{table.concat(item.run, " ")}`)
	end
	local setups = {}
	for _, step in target.setup or {} do
		table.insert(setups, `{step.cwd}:{table.concat(step.run, " ")}`)
	end
	report(
		drafted.ok and target.path == nil and target.pack == "./packs/sample-app" and target.integrate == "branch" and #(target.review or {}) > 0,
		"limen init drafts .limen/limen.json into the checkout with its ./ pack path, the branch strategy and what to review",
		(string.gsub(drafted.stdout .. drafted.stderr, "%s+$", ""))
	)
	report(
		table.concat(checkIds, " ") == "cargo-test:.:cargo test site-test:site:pnpm run test site-build:site:pnpm run build"
			and table.concat(setups, " ") == ".:rokit install site:pnpm install"
			and target.oracles == nil,
		"its checks are detected from Cargo.toml, rokit.toml and a package.json's scripts, with the package manager its lockfile names, and its setup at the target's top level",
		`checks {table.concat(checkIds, " ")}; setup {table.concat(setups, " ")}`
	)
	local packValid = limen({ "validate", `{repo}/.limen/packs/sample-app` })
	local targetValid = limen({ "validate", repo })
	local scoped = limen({ "scope", "check", repo })
	report(
		packValid.ok and string.find(packValid.stdout, "composed from base@0.2.0, then sample-app@0.1.0", 1, true) ~= nil and string.find(packValid.stdout, "to review:", 1, true) ~= nil,
		"the drafted pack extends base and validates, listing what to review",
		(string.gsub(packValid.stdout .. packValid.stderr, "%s+$", ""))
	)
	report(targetValid.ok, "the drafted target validates", (string.gsub(targetValid.stdout .. targetValid.stderr, "%s+$", "")))
	report(
		scoped.ok and string.find(scoped.stdout, "8 tracked, 8 mapped, 0 unmapped, 0 owned by more than one role", 1, true) ~= nil,
		"every tracked file of the drafted target has exactly one owner",
		(string.gsub(scoped.stdout .. scoped.stderr, "%s+$", ""))
	)
	local twiceInit = limen({ "init", repo })
	report(not twiceInit.ok and string.find(twiceInit.stdout, "exists already", 1, true) ~= nil, "limen init refuses to draft over a target that exists", (string.gsub(twiceInit.stdout, "%s+$", "")))
	workspace.remove(runtime, initBase)
end
