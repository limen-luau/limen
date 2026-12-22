--!strict
-- Every pack and target that must validate does, every malformed fixture
-- fails with an issue naming the field it breaks, and ownership and boundaries
-- fail on their fixtures before passing on the real targets.
--
--   lune run tests/run           everything that needs no harness session
--   lune run tests/run --live    and the confinement canary, which does

local runner = require("./runner")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workspace = require("@workspace")

local FIXTURES = "tests/fixtures"

-- Each malformed pack, and the field path its failure must name.
local INVALID_PACKS: { [string]: string } = {
	["unknown-field"] = "role.writes",
	["missing-field"] = "pack.version",
	["wrong-type"] = "role.reads.targets.example",
	["absolute-glob"] = "role.reads.targets.example[2]",
	["glob-escapes-root"] = "role.reads.targets.example[1]",
	["bad-role-id"] = "role.id",
	["bad-version"] = "pack.version",
	["bad-extends"] = "pack.extends[1]",
	["missing-role-file"] = "pack.roles[1]",
	["empty-reads"] = "role.reads.targets",
}

local INVALID_TARGETS: { [string]: string } = {
	["absolute-path.json"] = "target.path",
	["unpinned-pack.json"] = "target.pack",
}

local suite = runner.new({ initialModule = "packs-and-targets" })
local report = suite.report

local function naming(issues: { string }, field: string): string?
	-- The field must appear as a whole path, not as a prefix of a longer one.
	for _, issue in issues do
		local at = string.find(issue, field .. ":", 1, true)
		if at and (at == 1 or string.match(string.sub(issue, at - 1, at - 1), "[%s:]")) then
			return issue
		end
	end
	return nil
end

type Timing = runner.Timing
local suiteStart = runtime.clock()

-- Guard against suites creating worktrees under the real home folder.
local realHome = runtime.env("USERPROFILE")
if not realHome or realHome == "" then
	realHome = runtime.env("HOME")
end
local realWorktrees: string? = if realHome and realHome ~= ""
	then workspace.normalize(`{realHome}/.jig/worktrees`)
	else nil
local worktreesExistedBefore = realWorktrees ~= nil and runtime.isDir(realWorktrees)
local worktreesBeforeTop: { [string]: boolean } = {}
local worktreesBeforeNested: { [string]: { [string]: boolean } } = {}
if worktreesExistedBefore and realWorktrees then
	for _, name in runtime.listDir(realWorktrees) do
		worktreesBeforeTop[name] = true
		local childDir = `{realWorktrees}/{name}`
		if runtime.isDir(childDir) then
			local nested: { [string]: boolean } = {}
			for _, sub in runtime.listDir(childDir) do
				nested[sub] = true
			end
			worktreesBeforeNested[name] = nested
		end
	end
end

local function timed(name: string, fn: runner.ModuleFn)
	suite.run(name, fn)
end

-- Packs and targets that must validate.
local inlineStart = runtime.clock()
local packDirs: { string } = {}
local packNames = runtime.listDir("packs")
table.sort(packNames)
for _, name in packNames do
	if runtime.isFile(`packs/{name}/pack.json`) then
		table.insert(packDirs, `packs/{name}`)
	end
end
table.insert(packDirs, FIXTURES .. "/valid/full-pack")
for _, dir in packDirs do
	local loaded, issues = schema.load.pack(dir)
	report(loaded ~= nil, dir .. " validates", if loaded then "valid" else table.concat(issues, "; "))
end
for _, file in { "targets/jig.json", FIXTURES .. "/targets/valid.json", FIXTURES .. "/targets/with-env-and-checks.json" } do
	local target, issues = schema.load.target(file)
	report(target ~= nil, file .. " validates", if target then "valid" else table.concat(issues, "; "))
end

-- Every fixture directory must have an expectation, so none is skipped silently.
local invalidDir = FIXTURES .. "/invalid"
for _, name in runtime.listDir(invalidDir) do
	local field = INVALID_PACKS[name]
	if field == nil then
		report(false, name, "has no expected field in tests/run.luau")
	else
		local loaded, issues = schema.load.pack(invalidDir .. "/" .. name)
		local hit = naming(issues, field)
		report(
			loaded == nil and hit ~= nil,
			`{name} fails, naming {field}`,
			if loaded then "validated" else hit or ("named other fields: " .. table.concat(issues, "; "))
		)
	end
end
for name in INVALID_PACKS do
	if not runtime.isDir(invalidDir .. "/" .. name) then
		report(false, name, "is expected but has no fixture directory")
	end
end
for name, field in INVALID_TARGETS do
	local target, issues = schema.load.target(FIXTURES .. "/targets/" .. name)
	local hit = naming(issues, field)
	report(target == nil and hit ~= nil, `{name} fails, naming {field}`, if target then "validated" else hit or table.concat(issues, "; "))
end
suite.recordTiming("packs-and-targets", runtime.clock() - inlineStart)

timed("glob", require("./glob"))
timed("scope", require("./scope"))
timed("json", require("./json"))
timed("markdown", require("./markdown"))
timed("workflow", require("./workflow"))
timed("run-events", require("./run-events"))
timed("pinned-events", require("./pinned-events"))
timed("live-transcripts", require("./live-transcripts"))
timed("session-readout", require("./session-readout"))
timed("reported-model", require("./reported-model"))
timed("engine", require("./engine"))
timed("sprint", require("./sprint"))
timed("pull", require("./pull"))
timed("layering", require("./layering"))
timed("notes", require("./notes"))
timed("work", require("./work"))
timed("worktrees-home", require("./worktrees-home"))
timed("withhold", require("./withhold"))
timed("environment", require("./environment"))
timed("silos", require("./silos"))
timed("silo-forbids", require("./silo-forbids"))
timed("reader-process", require("./reader-process"))
timed("in-process-gone", require("./in-process-gone"))
timed("any-path", require("./any-path"))
timed("escapes", require("./escapes"))
timed("recheck", require("./recheck"))
timed("committing", require("./committing"))
timed("commit-step", require("./commit-step"))
timed("ceiling", require("./ceiling"))
timed("lookup", require("./lookup"))
timed("attempts", require("./attempts"))
timed("clients", require("./clients"))
timed("quoting", require("./quoting"))
timed("files", require("./files"))
timed("listed-outputs", require("./listed-outputs"))
timed("unowned-outputs", require("./unowned-outputs"))
timed("retry", require("./retry"))
timed("inherit", require("./inherit"))
timed("sent-back", require("./sent-back"))
timed("send-back", require("./send-back"))
timed("review-notes", require("./review-notes"))
timed("client-note", require("./client-note"))
timed("note-commands", require("./note-commands"))
timed("nothing-to-document", require("./nothing-to-document"))
timed("docs-unchanged", require("./docs-unchanged"))
timed("queue", require("./queue"))
timed("runs-tidy", require("./runs-tidy"))
timed("summary", require("./summary"))
timed("resume-launcher", require("./resume-launcher"))
timed("interrupted-sessions", require("./interrupted-sessions"))
timed("flags", require("./flags"))
timed("noworse", require("./noworse"))
timed("neutrality", require("./neutrality"))
timed("neutral-everywhere", require("./neutral-everywhere"))
timed("scratch", require("./scratch"))
timed("schemas", require("./schemas"))
timed("agreement", require("./agreement"))
timed("packets", require("./packets"))
timed("packet-guides", require("./packet-guides"))
timed("packet-is-a-file", require("./packet-is-a-file"))
timed("packet-provenance", require("./packet-provenance"))
timed("refused-commands", require("./refused-commands"))
timed("plugs", require("./plugs"))
timed("guards", require("./guards"))
timed("remove", require("./remove"))
timed("status", require("./status"))
timed("target-bin", require("./target-bin"))
timed("target-checks", require("./target-checks"))
timed("command-logs", require("./command-logs"))
timed("setup-follows-the-work", require("./setup-follows-the-work"))
timed("attempts-see-the-work", require("./attempts-see-the-work"))
timed("checks-see-the-tree", require("./checks-see-the-tree"))
timed("project-seat", require("./project-seat"))
timed("init-seat", require("./init-seat"))
timed("pack-install", require("./pack-install"))
timed("install-extends", require("./install-extends"))
timed("places", require("./places"))
timed("seats", require("./seats"))
timed("pack-api", require("./pack-api"))
timed("versions", require("./versions"))
timed("versions-units", require("./versions-units"))
timed("pins", require("./pins"))
timed("pins-lock", require("./pins-lock"))
timed("analyze-warnings", require("./analyze-warnings"))
timed("module-throws", require("./module-throws"))
timed("catalog", require("./catalog"))
timed("kinds", require("./kinds"))

-- Pack test modules discovered under packs/<id>/test.luau.
local loadPackTest: (string) -> any = require :: any
for _, name in packNames do
	if runtime.isFile(`packs/{name}/test.luau`) then
		timed(`pack:{name}`, loadPackTest(`../packs/{name}/test`))
	end
end

-- The confinement canary starts a real harness session, so it needs a
-- signed-in harness and spends a few cents: it runs only when asked.
if table.find(runtime.args, "--live") then
	timed("confinement", require("./confinement").minimal)
else
	runtime.print("skip  the confinement canary needs a harness session; run with --live, or lune run tests/canary")
end

pcall(shared.cleanup)

if realWorktrees then
	local appeared: { string } = {}
	if runtime.isDir(realWorktrees) then
		local top = runtime.listDir(realWorktrees)
		table.sort(top)
		for _, name in top do
			if not worktreesBeforeTop[name] then
				table.insert(appeared, `{realWorktrees}/{name}`)
			else
				local childDir = `{realWorktrees}/{name}`
				if runtime.isDir(childDir) then
					local prev = worktreesBeforeNested[name] or {}
					local subs = runtime.listDir(childDir)
					table.sort(subs)
					for _, sub in subs do
						if not prev[sub] then
							table.insert(appeared, `{childDir}/{sub}`)
						end
					end
				end
			end
		end
		if not worktreesExistedBefore and #appeared == 0 then
			table.insert(appeared, realWorktrees)
		end
	end
	suite.run("real-home-guard", function(guardReport)
		guardReport(
			#appeared == 0,
			"no test suite created folders under the real home's .jig/worktrees",
			if #appeared == 0 then `{realWorktrees} unchanged` else `appeared: {table.concat(appeared, ", ")}`
		)
	end)
end

local timings = suite.timings()
table.sort(timings, function(a: Timing, b: Timing): boolean
	if a.seconds == b.seconds then
		return a.name < b.name
	end
	return a.seconds > b.seconds
end)
runtime.print("timings (slowest first):")
for _, entry in timings do
	runtime.print(string.format("  %6.2fs  %s", entry.seconds, entry.name))
end
runtime.print(string.format("  %6.2fs  total", runtime.clock() - suiteStart))

local failures = suite.failures()
if failures > 0 then
	for _, entry in suite.failedChecks() do
		runtime.print(`  failed: {entry}`)
	end
	runtime.print(`{failures} check(s) failed`)
	runtime.exit(1)
end
runtime.print("all checks passed")
runtime.exit(0)
