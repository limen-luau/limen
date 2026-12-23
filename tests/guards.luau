--!strict
-- The four guardrail plugs (layers, neutrality, schema-conventions,
-- ownership-coverage): each fails on a fixture repository that breaks its rule,
-- passes on one that keeps it, passes on this repository with packs/limen's
-- settings, resolves relative settings against the checked repository rather
-- than limen's root, uses non-project-specific defaults when given no settings,
-- and is wired into packs/limen's sprint workflow override. Run from tests/run
-- or tests/only guards.

local runtime = require("@runtime")
local schema = require("@schema")
local work = require("@work")
local workflow = require("@workflow")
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
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function initRepo(dir: string): string
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "add", "." })
	git(dir, { "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "chore: initial fixture" })
	local rev = git(dir, { "rev-parse", "HEAD" })
	return (string.gsub(rev.stdout, "%s+$", ""))
end

local function writeSnapshot(path: string, worktree: string, base: string?, changed: { { code: string, path: string } }?): string
	local payload: { [string]: any } = {
		version = 1,
		run = "guards-test",
		node = "guard",
		attempt = 1,
		worktree = worktree,
		changed = runtime.jsonArray(changed or {}),
		paths = runtime.jsonArray({}),
		policies = {},
	}
	if base then
		payload.base = base
	end
	write(path, payload)
	return path
end

local function runPlug(plugName: string, args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{ROOT}/plugs/{plugName}.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { LIMEN_PERSON = "" } })
end

local function linesOf(text: string): { string }
	local out = {}
	local normalized = string.gsub(text, "\r\n", "\n")
	for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
		if string.match(line, "%S") ~= nil then
			table.insert(out, line)
		end
	end
	return out
end

local function trim(res: runtime.RunResult): string
	return (string.gsub(res.stdout .. res.stderr, "%s+$", ""))
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

return function(report: Report)
	local base = scratch("guards")

	-- 1. Default mode (no settings): every plug runs with no args and with a
	-- snapshot alone, checks nothing project-specific, and says so in its summary.
	local emptyRepo = `{base}/empty-repo`
	workspace.makeDirs(runtime :: any, emptyRepo)
	local emptySnap = writeSnapshot(`{base}/empty-snap.json`, emptyRepo)
	for _, plugName in { "layers", "neutrality", "schema-conventions", "ownership-coverage" } do
		local byHand = runPlug(plugName, {}, emptyRepo)
		local bySnap = runPlug(plugName, { emptySnap })
		local handLine = linesOf(byHand.stdout)[1] or ""
		local snapLine = linesOf(bySnap.stdout)[1] or ""
		report(
			byHand.code == 0
				and bySnap.code == 0
				and contains(handLine, "no settings given")
				and contains(snapLine, "no settings given"),
			`plugs/{plugName}.luau passes with no settings (by hand and via snapshot) and says so in its summary`,
			`hand=({byHand.code}) {handLine}; snap=({bySnap.code}) {snapLine}`
		)
	end

	-- 2. plugs/layers.luau: fixture breaking rules, fixture keeping rules, and this repository.
	do
		local layersRepo = `{base}/layers-repo`
		write(`{layersRepo}/.luaurc`, {
			aliases = {
				core = "./lib/core",
				driver = "./lib/driver",
				app = "./lib/app",
			},
		})
		write(`{layersRepo}/lib/driver/types.luau`, "export type Handle = { id: string }\nreturn {}\n")
		write(`{layersRepo}/lib/driver/init.luau`, "return { start = function() end }\n")
		write(`{layersRepo}/lib/core/helper.luau`, 'local _t = require("@driver/types")\nreturn { ok = true }\n')
		write(`{layersRepo}/lib/app/main.luau`, 'local core = require("@core/helper")\nreturn core\n')
		write(`{layersRepo}/settings/layers.json`, {
			rules = {
				{
					id = "no-raw-builtin",
					files = { "**" },
					exclude = { "lib/driver/**" },
					forbidAliases = { "rawsys" },
					reason = "only lib/driver/ may require @rawsys",
				},
				{
					id = "core-no-driver",
					files = { "lib/core/**" },
					forbidAliases = { "driver" },
					forbidReach = { "lib/driver/**" },
					exceptReach = { "lib/driver/types.luau" },
					reason = "core never reaches driver code",
				},
				{
					id = "app-scope",
					files = { "lib/app/**" },
					allowReach = { "lib/app/**", "lib/core/**", "lib/driver/types.luau" },
					reason = "app may not reach driver directly",
				},
			},
		})
		local layersSnap = writeSnapshot(`{base}/layers-snap.json`, layersRepo)

		-- Passing fixture (note: lib/core/helper.luau requires @driver/types directly,
		-- so remove forbidAliases for the clean pass or require via relative path).
		write(`{layersRepo}/lib/core/helper.luau`, 'local _t = require("../driver/types")\nreturn { ok = true }\n')
		local clean = runPlug("layers", { layersSnap, "settings/layers.json" })
		report(
			clean.code == 0 and contains(clean.stdout, "no violations"),
			"plugs/layers.luau passes on a fixture repository that keeps its layer rules (including exceptReach)",
			trim(clean)
		)

		-- Breaking fixture: alias violation, transitive forbidReach, and allowReach violation.
		write(`{layersRepo}/lib/core/bad.luau`, 'local _sys = require("@rawsys/fs")\nlocal _d = require("@driver")\nreturn {}\n')
		local broken = runPlug("layers", { layersSnap, "settings/layers.json" })
		local brokenLines = linesOf(broken.stdout)
		report(
			broken.code == 1
				and #brokenLines >= 3
				and contains(broken.stdout, "lib/core/bad.luau: requires @rawsys/fs")
				and contains(broken.stdout, "lib/core/bad.luau: requires @driver")
				and contains(broken.stdout, "reaches lib/driver/init.luau"),
			"plugs/layers.luau fails (exit 1) on a fixture breaking forbidAliases and forbidReach, reporting findings",
			trim(broken)
		)

		-- Settings resolution trap: relative path resolves against snapshot.worktree,
		-- not limen's root (limen has no settings/layers.json, and fixture has its own).
		local missingInFixture = runPlug("layers", { layersSnap, "packs/limen/settings/layers.json" })
		local missingOut = if runtime.lacks.stderr then missingInFixture.stdout else missingInFixture.stderr
		report(
			missingInFixture.code == 2 and contains(missingOut, "settings file does not exist"),
			"plugs/layers.luau resolves relative settings paths against the checked repository, never against limen's root",
			trim(missingInFixture)
		)

		-- This repository, via snapshot and via scripts/check-imports.
		local limenSnap = writeSnapshot(`{base}/limen-layers-snap.json`, ROOT)
		local onLimen = runPlug("layers", { limenSnap, "packs/limen/settings/layers.json" })
		local viaScript = runtime.run(runtime.executable, { "run", `{ROOT}/scripts/check-imports.luau`, ROOT })
		report(
			onLimen.code == 0 and viaScript.code == 0,
			"plugs/layers.luau and scripts/check-imports pass on this repository with packs/limen/settings/layers.json",
			`plug=({onLimen.code}) {trim(onLimen)}; script=({viaScript.code}) {trim(viaScript)}`
		)
	end

	-- 3. plugs/neutrality.luau: fixture breaking rules, fixture keeping rules, and this repository.
	do
		local neutRepo = `{base}/neutrality-repo`
		write(`{neutRepo}/pkg/clean.luau`, "-- For example, cargo builds projects.\nlocal dir = \".limen/local\"\nreturn dir\n")
		write(`{neutRepo}/pkg/legacy.luau`, 'local tool = "cargo"\nreturn tool\n')
		write(`{neutRepo}/settings/neutrality.json`, {
			names = { "acme", "cargo" },
			scope = { "pkg" },
			strip = { "limen" },
			exampleMarks = { "for example", "such as", "e.g." },
			commentPrefixes = { "--" },
			against = "main",
			baseline = {
				["pkg/legacy.luau"] = { cargo = 1 },
			},
		})
		local baseCommit = initRepo(neutRepo)
		local neutSnap = writeSnapshot(`{base}/neut-snap.json`, neutRepo, baseCommit)

		local clean = runPlug("neutrality", { neutSnap, "settings/neutrality.json" })
		report(
			clean.code == 0 and contains(clean.stdout, "nothing new"),
			"plugs/neutrality.luau passes on a fixture keeping its baseline, stripping own name and allowing example comments",
			trim(clean)
		)

		-- Neutrality trap: standalone configured name is caught even though "limen" is stripped.
		write(`{neutRepo}/pkg/leaky.luau`, 'local project = "acme"\nreturn project\n')
		local leaky = runPlug("neutrality", { neutSnap, "settings/neutrality.json" })
		report(
			leaky.code == 1 and contains(leaky.stdout, 'pkg/leaky.luau names "acme" 1 time(s), and the baseline allows 0'),
			"plugs/neutrality.luau fails (exit 1) when a file names a configured project beyond the baseline",
			trim(leaky)
		)

		-- Baseline growth compared against snapshot.base is refused.
		write(`{neutRepo}/settings/neutrality.json`, {
			names = { "acme", "cargo" },
			scope = { "pkg" },
			strip = { "limen" },
			exampleMarks = { "for example", "such as", "e.g." },
			commentPrefixes = { "--" },
			against = "main",
			baseline = {
				["pkg/legacy.luau"] = { cargo = 1 },
				["pkg/leaky.luau"] = { acme = 1 },
			},
		})
		local grown = runPlug("neutrality", { neutSnap, "settings/neutrality.json" })
		report(
			grown.code == 1 and contains(grown.stdout, "it may only shrink"),
			"plugs/neutrality.luau fails (exit 1) when the baseline grows relative to the base commit",
			trim(grown)
		)

		-- Stale baseline entry is refused.
		runtime.removeFile(`{neutRepo}/pkg/leaky.luau`)
		write(`{neutRepo}/pkg/legacy.luau`, "return true\n")
		write(`{neutRepo}/settings/neutrality.json`, {
			names = { "acme", "cargo" },
			scope = { "pkg" },
			strip = { "limen" },
			exampleMarks = { "for example", "such as", "e.g." },
			commentPrefixes = { "--" },
			against = "main",
			baseline = {
				["pkg/legacy.luau"] = { cargo = 1 },
			},
		})
		local stale = runPlug("neutrality", { neutSnap, "settings/neutrality.json" })
		report(
			stale.code == 1 and contains(stale.stdout, "prune the baseline"),
			"plugs/neutrality.luau fails (exit 1) on a stale baseline entry",
			trim(stale)
		)

		-- A line naming a project from packs/limen/settings/neutrality.json alone fails.
		local projectRepo = `{base}/project-repo`
		local limenNeutSettings = runtime.jsonDecode(runtime.readFile(`{ROOT}/packs/limen/settings/neutrality.json`)) :: { [string]: any }
		local sampleProject = ""
		for _, group in limenNeutSettings.groups or {} do
			if group.id == "projects" and typeof(group.names) == "table" and #group.names > 0 then
				sampleProject = group.names[#group.names]
			end
		end
		limenNeutSettings.against = nil
		limenNeutSettings.baseline = {}
		write(`{projectRepo}/settings/neutrality.json`, limenNeutSettings)
		write(`{projectRepo}/src/leaky.luau`, `local project = "{sampleProject}"\nreturn project\n`)
		local projectSnap = writeSnapshot(`{base}/project-snap.json`, projectRepo)
		local projectLeaky = runPlug("neutrality", { projectSnap, "settings/neutrality.json" })
		report(
			sampleProject ~= ""
				and projectLeaky.code == 1
				and contains(projectLeaky.stdout, `src/leaky.luau names "{sampleProject}" 1 time(s), and the baseline allows 0`),
			"plugs/neutrality.luau fails (exit 1) when a line names a project from packs/limen/settings/neutrality.json",
			trim(projectLeaky)
		)

		-- This repository, via snapshot and via scripts/check-neutrality.
		local limenSnap = writeSnapshot(`{base}/limen-neut-snap.json`, ROOT)
		local onLimen = runPlug("neutrality", { limenSnap, "packs/limen/settings/neutrality.json" })
		local viaScript = runtime.run(runtime.executable, { "run", `{ROOT}/scripts/check-neutrality.luau`, ROOT })
		report(
			onLimen.code == 0 and viaScript.code == 0,
			"plugs/neutrality.luau and scripts/check-neutrality pass on this repository (including plugs/)",
			`plug=({onLimen.code}) {trim(onLimen)}; script=({viaScript.code}) {trim(viaScript)}`
		)
	end

	-- 4. plugs/schema-conventions.luau: fixture breaking rules, fixture keeping rules, and this repository.
	do
		local schemaRepo = `{base}/schema-repo`
		write(`{schemaRepo}/contracts/glossary.json`, runtime.readFile(`{ROOT}/schemas/glossary.json`))
		write(`{schemaRepo}/contracts/item.json`, {
			["$schema"] = schema.checker.DRAFT,
			["$id"] = "schema:/item.json",
			version = "0.1.0",
			layer = "socket",
			type = "object",
			properties = {
				layer = { ["$ref"] = "glossary.json#/$defs/layer" },
			},
			additionalProperties = false,
		})
		write(`{schemaRepo}/settings/schema-conventions.json`, { dir = "contracts" })
		local schemaSnap = writeSnapshot(`{base}/schema-snap.json`, schemaRepo)

		local clean = runPlug("schema-conventions", { schemaSnap, "settings/schema-conventions.json" })
		report(
			clean.code == 0 and contains(clean.stdout, "2 published schema(s)"),
			"plugs/schema-conventions.luau passes on a fixture repository following the published-schema conventions",
			trim(clean)
		)

		-- Breaking fixture: invalid layer + wrong $id + redefining a glossary term.
		write(`{schemaRepo}/contracts/bad.json`, {
			["$schema"] = schema.checker.DRAFT,
			["$id"] = "schema:/wrong-name.json",
			version = "0.1.0",
			layer = "pack",
			["$defs"] = {
				socket = { type = "string", const = "socket" },
			},
			type = "object",
		})
		local broken = runPlug("schema-conventions", { schemaSnap, "settings/schema-conventions.json" })
		report(
			broken.code == 1
				and contains(broken.stdout, "bad.json.$id")
				and contains(broken.stdout, "bad.json.layer")
				and contains(broken.stdout, 'term "socket"'),
			"plugs/schema-conventions.luau fails (exit 1) on a fixture breaking $id, layer, and glossary term rules",
			trim(broken)
		)

		-- This repository (also covers the published-schema convention checks moved from tests/schemas and tests/agreement).
		local limenSnap = writeSnapshot(`{base}/limen-schema-snap.json`, ROOT)
		local onLimen = runPlug("schema-conventions", { limenSnap, "packs/limen/settings/schema-conventions.json" })
		report(
			onLimen.code == 0 and contains(onLimen.stdout, "validate against the glossary"),
			"plugs/schema-conventions.luau passes on this repository: glossary and every published schema under schemas/ validate",
			trim(onLimen)
		)
	end

	-- 5. plugs/ownership-coverage.luau: fixture breaking rules, fixture keeping rules, and this repository.
	do
		local ownRepo = `{base}/ownership-repo`
		write(`{ownRepo}/packs/demo/pack.json`, {
			id = "demo",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = { "roles/engineer.json", "roles/writer.json" },
		})
		write(`{ownRepo}/packs/demo/roles/engineer.json`, {
			id = "engineer",
			label = "Engineer",
			audience = "Developers",
			owns = { demo = { "src/**", "packs/**", "settings/**" } },
			reads = { targets = { demo = { "src/**", "packs/**", "settings/**" } }, pack = runtime.jsonArray({}) },
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = {},
		})
		write(`{ownRepo}/packs/demo/roles/writer.json`, {
			id = "writer",
			label = "Writer",
			audience = "Users",
			owns = { demo = { "docs/**" } },
			reads = { targets = { demo = { "docs/**" } }, pack = runtime.jsonArray({}) },
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = {},
		})
		write(`{ownRepo}/src/main.luau`, "return 1\n")
		write(`{ownRepo}/docs/guide.md`, "# Guide\n")
		write(`{ownRepo}/settings/ownership-coverage.json`, { pack = "packs/demo", target = "demo" })
		local baseCommit = initRepo(ownRepo)
		local ownSnap = writeSnapshot(`{base}/own-snap.json`, ownRepo, baseCommit)

		local clean = runPlug("ownership-coverage", { ownSnap, "settings/ownership-coverage.json" })
		report(
			clean.code == 0 and contains(clean.stdout, "0 unmapped, 0 owned by more than one role"),
			"plugs/ownership-coverage.luau passes on a fixture repository where every tracked file has one owning role",
			trim(clean)
		)

		-- Unmapped file in snapshot.changed (untracked before commit) fails.
		write(`{ownRepo}/stray.txt`, "orphan\n")
		local straySnap = writeSnapshot(`{base}/own-stray-snap.json`, ownRepo, baseCommit, { { code = "??", path = "stray.txt" } })
		local unmapped = runPlug("ownership-coverage", { straySnap, "settings/ownership-coverage.json" })
		report(
			unmapped.code == 1 and contains(unmapped.stdout, "demo: unmapped: stray.txt: no role owns it"),
			"plugs/ownership-coverage.luau fails (exit 1) on an unmapped file, naming it",
			trim(unmapped)
		)

		-- Overlapping ownership between two roles fails.
		runtime.removeFile(`{ownRepo}/stray.txt`)
		write(`{ownRepo}/packs/demo/roles/engineer.json`, {
			id = "engineer",
			label = "Engineer",
			audience = "Developers",
			owns = { demo = { "src/**", "packs/**", "settings/**", "docs/**" } },
			reads = { targets = { demo = { "src/**", "packs/**", "settings/**", "docs/**" } }, pack = runtime.jsonArray({}) },
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = {},
		})
		local overlap = runPlug("ownership-coverage", { ownSnap, "settings/ownership-coverage.json" })
		report(
			overlap.code == 1 and contains(overlap.stdout, "demo: owned by more than one role: docs/guide.md: engineer, writer"),
			"plugs/ownership-coverage.luau fails (exit 1) when two roles own the same tracked file, naming both",
			trim(overlap)
		)

		-- This repository.
		local limenSnap = writeSnapshot(`{base}/limen-own-snap.json`, ROOT)
		local onLimen = runPlug("ownership-coverage", { limenSnap, "packs/limen/settings/ownership-coverage.json" })
		report(
			onLimen.code == 0 and contains(onLimen.stdout, "0 unmapped, 0 owned by more than one role"),
			"plugs/ownership-coverage.luau passes on this repository with packs/limen/settings/ownership-coverage.json",
			trim(onLimen)
		)
	end

	-- 6. packs/limen sprint workflow override: validates and seats all four plugs after implement.
	do
		local loaded, packIssues = schema.load.pack(`{ROOT}/packs/limen`, { person = false })
		local registry = workflow.implementations()
		work.register(registry)
		local sprintFile = if loaded then loaded.workflows.sprint else nil
		local wf, wfIssues = if sprintFile then workflow.load(sprintFile, registry, ROOT) else nil, { "no sprint override" }
		local byId: { [string]: workflow.Node } = {}
		for _, node in if wf then wf.nodes else {} do
			byId[node.id] = node
		end
		local impl = byId.implement
		local expected = { "layers", "neutrality", "schema-conventions", "ownership-coverage" }
		local allSeated = impl ~= nil and impl.checks ~= nil
		for _, id in expected do
			local node = byId[id]
			if not (allSeated and table.find(impl.checks :: { string }, id) ~= nil and node ~= nil and node.kind == "gate" and typeof(node.run) == "table" and typeof(node.claim) == "string" and node.claim ~= "") then
				allSeated = false
			end
		end
		report(
			loaded ~= nil and wf ~= nil and allSeated,
			"packs/limen overrides sprint with layers, neutrality, schema-conventions, and ownership-coverage as gate checks on implement, each with a claim",
			if wf then table.concat(if impl and impl.checks then impl.checks else {}, ", ") else `{table.concat(packIssues, "; ")}; {table.concat(wfIssues, "; ")}`
		)
	end

	workspace.remove(runtime, base)
end
