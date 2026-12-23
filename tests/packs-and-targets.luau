--!strict
-- Every pack and target that must validate does, and every malformed fixture
-- fails with an issue naming the field it breaks.
--
-- Run from tests/run or tests/only packs-and-targets.

local runtime = require("@runtime")
local schema = require("@schema")

type Report = (ok: boolean, label: string, detail: string) -> ()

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

return function(report: Report)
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
	for _, file in { "targets/limen.json", FIXTURES .. "/targets/valid.json", FIXTURES .. "/targets/with-env-and-checks.json" } do
		local target, issues = schema.load.target(file)
		report(target ~= nil, file .. " validates", if target then "valid" else table.concat(issues, "; "))
	end

	-- Every fixture directory must have an expectation, so none is skipped silently.
	local invalidDir = FIXTURES .. "/invalid"
	for _, name in runtime.listDir(invalidDir) do
		local field = INVALID_PACKS[name]
		if field == nil then
			report(false, name, "has no expected field in tests/packs-and-targets.luau")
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
end
