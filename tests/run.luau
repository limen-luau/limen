--!strict
-- Every pack and target that must validate does, every malformed fixture
-- fails with an issue naming the field it breaks, and ownership and boundaries
-- fail on their fixtures before passing on the real targets.
--
--   lune run tests/run           everything that needs no harness session
--   lune run tests/run --live    and the confinement canary, which does

local runtime = require("@runtime")
local schema = require("@schema")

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

local failures = 0
local function report(ok: boolean, label: string, detail: string)
	if not ok then
		failures += 1
	end
	runtime.print(string.format("%s  %s\n      %s", if ok then "pass" else "FAIL", label, detail))
end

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

-- Packs and targets that must validate.
for _, dir in { "packs/base", "packs/dew", FIXTURES .. "/valid/full-pack" } do
	local loaded, issues = schema.load.pack(dir)
	report(loaded ~= nil, dir .. " validates", if loaded then "valid" else table.concat(issues, "; "))
end
for _, file in { "targets/dew.json", FIXTURES .. "/targets/valid.json" } do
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

require("./glob")(report)
require("./scope")(report)
require("./json")(report)
require("./markdown")(report)
require("./workflow")(report)
require("./engine")(report)
require("./sprint")(report)
require("./pull")(report)
require("./layering")(report)
require("./notes")(report)
require("./work")(report)
require("./withhold")(report)
require("./environment")(report)
require("./silos")(report)
require("./gemini")(report)
require("./antigravity")(report)
require("./any-path")(report)
require("./escapes")(report)
require("./recheck")(report)
require("./committing")(report)
require("./ceiling")(report)
require("./lookup")(report)
require("./attempts")(report)
require("./clients")(report)
require("./quoting")(report)
require("./files")(report)
require("./retry")(report)
require("./inherit")(report)
require("./sent-back")(report)
require("./send-back")(report)
require("./nothing-to-document")(report)
require("./queue")(report)
require("./summary")(report)
require("./resume-launcher")(report)
require("./flags")(report)
require("./noworse")(report)
require("./rally")(report)
require("./neutrality")(report)
require("./scratch")(report)
require("./schemas")(report)
require("./agreement")(report)
require("./sockets")(report)
require("./packets")(report)
require("./plugs")(report)
require("./remove")(report)
require("./status")(report)

-- The confinement canary starts a real harness session, so it needs a
-- signed-in harness and spends a few cents: it runs only when asked.
if table.find(runtime.args, "--live") then
	require("./confinement").minimal(report)
else
	runtime.print("skip  the confinement canary needs a harness session; run with --live, or lune run tests/canary")
end

if failures > 0 then
	runtime.print(`{failures} check(s) failed`)
	runtime.exit(1)
end
runtime.print("all checks passed")
runtime.exit(0)
