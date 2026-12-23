--!strict
-- Ownership and boundaries on fixture file lists and packs. Run from tests/run.

local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Role = schema.Role

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/+$", ""))
local FIXTURES = `{ROOT}/tests/fixtures/scope`
local READ_RULE = "Rule: a role reads only what it owns plus what other roles expose"
local EXPOSE_RULE = "Rule: a role exposes only what it owns"

-- Runs this command line on the runtime running the tests, in the scope fixture root.
local function limen(args: { string }): (boolean, string)
	local argv = { "run", `{ROOT}/limen.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	local result = runtime.run(runtime.executable, argv, { cwd = FIXTURES, env = { LIMEN_PERSON = "" } })
	return result.ok, result.stdout .. result.stderr
end

local function role(id: string, owns: { string }, reads: { string }, exposes: { string }, forbids: { string }?): Role
	return {
		id = id,
		label = id,
		audience = "tests",
		owns = { sample = owns },
		reads = { targets = { sample = reads }, pack = {} },
		forbids = { paths = { sample = forbids or {} }, vocabulary = {} },
		exposes = { sample = exposes },
	}
end

local function contains(text: string, ...: string): boolean
	for _, part in { ... } do
		if not string.find(text, part, 1, true) then
			return false
		end
	end
	return true
end

return function(report: Report)
	-- The command line, on fixture file lists.
	local ok, output = limen({ "scope", "check", "sample", "--files", "unmapped.txt" })
	report(
		not ok and contains(output, "unmapped: notes/stray.md", "1 unmapped"),
		"scope check exits 1 on an unmapped file, naming it",
		output
	)

	ok, output = limen({ "scope", "check", "sample", "--files", "sample-files.txt" })
	report(ok and contains(output, "11 tracked, 11 mapped, 0 unmapped, 0 owned by more than one role"), "the same list without it passes", output)

	ok, output = limen({ "scope", "check", "sample", "--pack", "overlap", "--files", "overlap.txt" })
	report(
		not ok and contains(output, "owned by more than one role: docs/interface/classes.md: engine-engineer, technical-writer"),
		"scope check exits 1 on a file owned by two roles, naming it and both roles",
		output
	)

	ok, output = limen({ "validate", "writer-reads-host", "--files", "sample-files.txt" })
	report(
		not ok and contains(output, 'role.reads.targets.sample[3]: "host/**" reaches host/manifest.toml', READ_RULE),
		"validate exits 1 on a technical writer granted host/**, naming the path and the rule",
		output
	)

	-- Read resolution, on lists small enough to see whole.
	local files = { "docs/a.md", "docs/secret/b.md", "types/t.d.luau", "host/main.luau", "site/x.mjs" }
	local engine = role("engine-engineer", { "host/**", "types/**" }, { "host/**" }, { "types/**" })
	local site = role("site-engineer", { "site/**" }, { "site/**" }, {})
	local writer = role("technical-writer", { "docs/**" }, { "docs/**", "types/**" }, {}, { "docs/secret/**" })
	local roles = { engine, site, writer }

	local readable, issues = scope.reads(writer, "sample", files, roles)
	local got = if readable then table.concat(readable, ", ") else table.concat(issues, "; ")
	report(
		got == "docs/a.md, types/t.d.luau",
		"a role reads what it owns and what others expose, minus its forbidden paths",
		got
	)

	writer.reads.targets.sample = { "docs/**", "site/**" }
	readable, issues = scope.reads(writer, "sample", files, roles)
	report(
		readable == nil and contains(issues[1] or "", 'role.reads.targets.sample[2]: "site/**" reaches site/x.mjs', "owned by site-engineer", READ_RULE),
		"reading what another role owns and does not expose fails, naming the path, its owner and the rule",
		table.concat(issues, "; ")
	)

	-- Forbidding a path does not excuse reaching for it.
	writer.reads.targets.sample = { "docs/**", "host/**" }
	writer.forbids.paths.sample = { "host/**" }
	readable, issues = scope.reads(writer, "sample", files, roles)
	report(
		readable == nil and contains(issues[1] or "", '"host/**" reaches host/main.luau', READ_RULE),
		"a read outside the boundary fails even when the same path is forbidden",
		table.concat(issues, "; ")
	)

	-- An exposure of something the role does not own widens no one.
	writer.reads.targets.sample = { "docs/**", "host/**" }
	writer.forbids.paths.sample = {}
	site.exposes.sample = { "site/**", "host/**" }
	issues = scope.boundaries(roles, "sample", files)
	report(
		contains(table.concat(issues, "\n"), 'role.exposes.sample[2]: "host/**" reaches host/main.luau, which site-engineer does not own', EXPOSE_RULE)
			and contains(table.concat(issues, "\n"), 'role technical-writer: role.reads.targets.sample[2]: "host/**"'),
		"exposing what another role owns fails, and grants nothing",
		table.concat(issues, "; ")
	)

	-- A role keyed to a target its pack does not serve is caught.
	issues = scope.targetsNamed({ role("x", {}, {}, {}) }, { "other" })
	report(
		contains(issues[1] or "", "role.exposes.sample: no target pinned to this pack has the id sample"),
		"a role naming a target no one pins to its pack fails, naming the field",
		table.concat(issues, "; ")
	)
end
