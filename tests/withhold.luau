--!strict
-- Withholding unreadable and forbidden files from a role's workspace:
--
--   * a role that cannot read every tracked file works in a silo holding only
--     what its reads allow, with forbids winning over reads;
--   * forbidden and unexposed paths are absent from the silo's directory tree
--     and absent from the silo's git repository;
--   * target environment files are materialized for commands but kept out of
--     the role's readable list and the silo's git commit.
--
-- Run from tests/run or tests/only withhold.

local runtime = require("@runtime")
local schema = require("@schema")
local silo = require("@work/silo")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local function scratch(name: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{name}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function write(path: string, contents: string)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(runtime :: any, parent)
	end
	runtime.writeFile(path, contents)
end

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function asSet(items: { string }): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for _, item in items do
		out[item] = true
	end
	return out
end

return function(report: Report)
	local base = scratch("withhold")
	local repo = `{base}/repo`
	local targetDir = `{base}/silo`

	local files: { [string]: string } = {
		["docs/guide.md"] = "# Guide\n",
		["docs/internal/draft.md"] = "# Private draft\n",
		["types/api.d.luau"] = "export type Window = {}\n",
		["host/main.rs"] = "fn secret_host() {}\n",
		["crates/core/lib.rs"] = "pub fn internal_core() {}\n",
		["rokit.toml"] = "[tools]\n",
	}
	for path, contents in files do
		write(`{repo}/{path}`, contents)
	end
	git(repo, { "init", "-q", "-b", "main" })
	git(repo, { "add", "." })
	git(repo, { "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "feat: seed fixture repo" })

	local writer: schema.Role = {
		id = "technical-writer",
		label = "Technical writer",
		audience = "People using the product",
		owns = { example = { "docs/**" } },
		reads = {
			targets = { example = { "docs/**", "types/**" } },
			pack = { "roles/technical-writer.json" },
		},
		forbids = {
			paths = { example = { "docs/internal/**", "host/**", "crates/**" } },
			vocabulary = {},
		},
		exposes = { example = { "docs/**" } },
	}
	local engineer: schema.Role = {
		id = "engine-engineer",
		label = "Engine engineer",
		audience = "People building the engine",
		owns = { example = { "host/**", "crates/**", "types/**", "rokit.toml" } },
		reads = {
			targets = { example = { "**" } },
			pack = { "roles/engine-engineer.json" },
		},
		forbids = { paths = {}, vocabulary = {} },
		exposes = { example = { "types/**" } },
	}
	local target: schema.Target = {
		id = "example",
		path = repo,
		pack = "example@0.1.0",
		environment = { "rokit.toml" },
	}

	local tools = workflow.tools(function() end) :: any
	local plan, planErr = silo.plan(tools, target, writer, { writer, engineer }, repo)
	report(plan ~= nil and plan.siloed == true, "a role that cannot read every tracked file gets a siloed plan", planErr or "planned")
	if not plan then
		workspace.remove(runtime, base)
		return
	end

	local readable = asSet(plan.readable)
	local envFiles = asSet(plan.environment)
	report(
		readable["docs/guide.md"] == true
			and readable["types/api.d.luau"] == true
			and not readable["docs/internal/draft.md"]
			and not readable["host/main.rs"]
			and not readable["crates/core/lib.rs"]
			and not readable["rokit.toml"]
			and envFiles["rokit.toml"] == true,
		"readable holds allowed paths, excludes forbidden and unexposed paths, and separates environment files",
		`readable: {table.concat(plan.readable, ", ")}; env: {table.concat(plan.environment, ", ")}`
	)

	local given, buildErr = silo.build(tools, plan, repo, targetDir, {})
	report(given ~= nil, "silo.build materializes the filtered workspace and its isolated git repository", buildErr or "built")
	if given then
		local onDisk = asSet(workspace.list(tools, targetDir))
		report(
			onDisk["docs/guide.md"] == true
				and onDisk["types/api.d.luau"] == true
				and onDisk["rokit.toml"] == true
				and not onDisk["docs/internal/draft.md"]
				and not onDisk["host/main.rs"]
				and not onDisk["crates/core/lib.rs"],
			"forbidden and unexposed paths are absent from the materialized silo while readable and environment files are present",
			table.concat(workspace.list(tools, targetDir), ", ")
		)

		local tracked = asSet(silo.tracked(tools, targetDir))
		report(
			tracked["docs/guide.md"] == true
				and tracked["types/api.d.luau"] == true
				and not tracked["docs/internal/draft.md"]
				and not tracked["host/main.rs"]
				and not tracked["crates/core/lib.rs"]
				and not tracked["rokit.toml"],
			"the silo's git commit tracks only readable files and excludes forbidden, unexposed, and environment files",
			table.concat(silo.tracked(tools, targetDir), ", ")
		)
	end

	-- A role that reads everything works directly without a silo.
	local fullPlan, fullErr = silo.plan(tools, target, engineer, { writer, engineer }, repo)
	report(
		fullPlan ~= nil and fullPlan.siloed == false and #fullPlan.readable == 6,
		"a role that may read every tracked file is not siloed",
		fullErr or `{if fullPlan then #fullPlan.readable else 0} readable`
	)

	-- A role whose reads reach a path it neither owns nor is exposed to is refused.
	local overreach: schema.Role = table.clone(writer)
	overreach.reads = { targets = { example = { "docs/**", "host/**" } }, pack = { "roles/technical-writer.json" } }
	local badPlan, badErr = silo.plan(tools, target, overreach, { overreach, engineer }, repo)
	report(
		badPlan == nil and string.find(badErr or "", "host/main.rs", 1, true) ~= nil,
		"a role whose reads reach an unexposed path is refused, naming the path",
		badErr or "accepted"
	)

	workspace.remove(runtime, base)
end
