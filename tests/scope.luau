--!strict
-- Ownership and boundaries: each check is seen to fail on a fixture before it
-- is trusted to pass on a real target. Run from tests/run.

local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Role = schema.Role

local FIXTURES = "tests/fixtures/scope"
local READ_RULE = "Rule: a role reads only what it owns plus what other roles expose"
local EXPOSE_RULE = "Rule: a role exposes only what it owns"

-- Runs this command line on the runtime running the tests.
local function jig(args: { string }): (boolean, string)
	local program, script = "lune", "jig"
	if runtime.name == "lute" then
		program, script = "lute", "jig.luau"
	end
	local result = runtime.run(program, { "run", script, table.unpack(args) })
	return result.ok, result.stdout .. result.stderr
end

local function role(id: string, owns: { string }, reads: { string }, exposes: { string }, forbids: { string }?): Role
	return {
		id = id,
		label = id,
		audience = "tests",
		owns = { dew = owns },
		reads = { targets = { dew = reads }, pack = {} },
		forbids = { paths = { dew = forbids or {} }, vocabulary = {} },
		exposes = { dew = exposes },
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
	local ok, output = jig({ "scope", "check", "dew", "--files", FIXTURES .. "/unmapped.txt" })
	report(
		not ok and contains(output, "unmapped: notes/stray.md", "1 unmapped"),
		"scope check exits 1 on an unmapped file, naming it",
		output
	)

	ok, output = jig({ "scope", "check", "dew", "--files", FIXTURES .. "/dew-files.txt" })
	report(ok and contains(output, "11 tracked, 11 mapped, 0 unmapped, 0 owned by more than one role"), "the same list without it passes", output)

	ok, output = jig({ "scope", "check", "dew", "--pack", FIXTURES .. "/overlap", "--files", FIXTURES .. "/overlap.txt" })
	report(
		not ok and contains(output, "owned by more than one role: docs/interface/classes.md: engine-engineer, technical-writer"),
		"scope check exits 1 on a file owned by two roles, naming it and both roles",
		output
	)

	ok, output = jig({ "validate", FIXTURES .. "/writer-reads-host", "--files", FIXTURES .. "/dew-files.txt" })
	report(
		not ok and contains(output, 'role.reads.targets.dew[3]: "host/**" reaches host/Cargo.toml', READ_RULE),
		"validate exits 1 on a technical writer granted host/**, naming the path and the rule",
		output
	)

	-- Read resolution, on lists small enough to see whole.
	local files = { "docs/a.md", "docs/secret/b.md", "types/t.d.luau", "host/main.rs", "site/x.mjs" }
	local engine = role("engine-engineer", { "host/**", "types/**" }, { "host/**" }, { "types/**" })
	local site = role("docs-site-engineer", { "site/**" }, { "site/**" }, {})
	local writer = role("technical-writer", { "docs/**" }, { "docs/**", "types/**" }, {}, { "docs/secret/**" })
	local roles = { engine, site, writer }

	local readable, issues = scope.reads(writer, "dew", files, roles)
	local got = if readable then table.concat(readable, ", ") else table.concat(issues, "; ")
	report(
		got == "docs/a.md, types/t.d.luau",
		"a role reads what it owns and what others expose, minus its forbidden paths",
		got
	)

	writer.reads.targets.dew = { "docs/**", "site/**" }
	readable, issues = scope.reads(writer, "dew", files, roles)
	report(
		readable == nil and contains(issues[1] or "", 'role.reads.targets.dew[2]: "site/**" reaches site/x.mjs', "owned by docs-site-engineer", READ_RULE),
		"reading what another role owns and does not expose fails, naming the path, its owner and the rule",
		table.concat(issues, "; ")
	)

	-- Forbidding a path does not excuse reaching for it.
	writer.reads.targets.dew = { "docs/**", "host/**" }
	writer.forbids.paths.dew = { "host/**" }
	readable, issues = scope.reads(writer, "dew", files, roles)
	report(
		readable == nil and contains(issues[1] or "", '"host/**" reaches host/main.rs', READ_RULE),
		"a read outside the boundary fails even when the same path is forbidden",
		table.concat(issues, "; ")
	)

	-- An exposure of something the role does not own widens no one.
	writer.reads.targets.dew = { "docs/**", "host/**" }
	writer.forbids.paths.dew = {}
	site.exposes.dew = { "site/**", "host/**" }
	issues = scope.boundaries(roles, "dew", files)
	report(
		contains(table.concat(issues, "\n"), 'role.exposes.dew[2]: "host/**" reaches host/main.rs, which docs-site-engineer does not own', EXPOSE_RULE)
			and contains(table.concat(issues, "\n"), 'role technical-writer: role.reads.targets.dew[2]: "host/**"'),
		"exposing what another role owns fails, and grants nothing",
		table.concat(issues, "; ")
	)

	-- A role keyed to a target its pack does not serve is caught.
	issues = scope.targetsNamed({ role("x", {}, {}, {}) }, { "aether" })
	report(
		contains(issues[1] or "", "role.exposes.dew: no target pinned to this pack has the id dew"),
		"a role naming a target no one pins to its pack fails, naming the field",
		table.concat(issues, "; ")
	)

	-- The real targets: every tracked file has one owner, and boundaries hold.
	-- Each is a checkout beside this one, which a clone of this repository
	-- alone, or a run's worktree, does not have: those checks are skipped,
	-- saying so, rather than failed.
	local absent: { [string]: string } = {}
	for _, id in { "dew", "aether", "dew-platform", "rally" } do
		local loaded = schema.load.target(`targets/{id}.json`)
		if loaded and not runtime.isDir(loaded.path) then
			absent[id] = loaded.path
			runtime.print(`skip  the {id} target's checks need its checkout at {loaded.path}, which is not here`)
		end
	end
	if next(absent) == nil then
		ok, output = jig({ "scope", "check" })
		report(
			ok
				and contains(output, "dew: ", "aether: ", "dew-platform: ", "rally: ")
				and not string.find(output, "[1-9]%d* unmapped")
				and not string.find(output, "[1-9]%d* owned by more than one role"),
			"scope check passes on dew, aether, dew-platform and rally",
			output
		)
	end
	for _, target in { "dew", "aether", "dew-platform", "rally" } do
		if not absent[target] then
			ok, output = jig({ "validate", `targets/{target}.json` })
			report(ok and contains(output, `boundaries hold in {target}`), `the {target} pack's boundaries hold on its real files`, output)
		end
	end

	-- The technical writer, on Dew's real file list.
	if absent.dew then
		return
	end
	local target, targetIssues = schema.load.target("targets/dew.json")
	local pack, packIssues = if target then scope.packFor(target) else nil, targetIssues
	local tracked, problem = if target then scope.tracked(target.path) else nil, nil
	if not target or not pack or not tracked then
		report(false, "the technical writer reads Dew without host/ or crates/", problem or table.concat(packIssues, "; "))
		return
	end
	local technicalWriter
	for _, candidate in pack.roles do
		if candidate.id == "technical-writer" then
			technicalWriter = candidate
		end
	end
	assert(technicalWriter, "packs/dew has a technical-writer role")
	local reads, readIssues = scope.reads(technicalWriter, "dew", tracked, pack.roles)
	local leaked = {}
	for _, path in reads or {} do
		if string.sub(path, 1, 5) == "host/" or string.sub(path, 1, 7) == "crates/" then
			table.insert(leaked, path)
		end
	end
	local has: { [string]: boolean } = {}
	for _, path in reads or {} do
		has[path] = true
	end
	runtime.print(`      reads(technical-writer, dew): {if reads then #reads else 0} of {#tracked} tracked files`)
	report(
		reads ~= nil
			and #reads > 0
			and #leaked == 0
			and has["docs/applets/surfaces.md"] == true
			and has["types/desktop.d.luau"] == true
			and has["docs/interface/classes.md"] == true
			and has["examples/README.md"] == true,
		"the technical writer reads Dew's docs, contract and examples, and nothing under host/ or crates/",
		if reads == nil then table.concat(readIssues, "; ") elseif #leaked > 0 then "leaked: " .. table.concat(leaked, ", ") else `{#reads} files`
	)
end
