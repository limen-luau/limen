--!strict
-- The rally target, as a person's second project: its pack is base's roles
-- bound to its tree and nothing of its own.
--
-- Run from tests/run.

local runtime = require("@runtime")
local schema = require("@schema")

type Report = (ok: boolean, label: string, detail: string) -> ()

-- What a pack may declare that composes something of its own.
local OWN = { "policies", "templates", "launchers", "workflows" }

return function(report: Report)
	local target, issues = schema.load.target("targets/rally.json")
	if not target then
		report(false, "targets/rally.json loads", table.concat(issues, "; "))
		return
	end
	local declared = runtime.jsonDecode(runtime.readFile("packs/rally/pack.json")) :: any
	local base = runtime.jsonDecode(runtime.readFile("packs/base/pack.json")) :: any
	local own = {}
	for _, field in OWN do
		if declared[field] ~= nil and next(declared[field]) ~= nil then
			table.insert(own, field)
		end
	end
	local roles = {}
	for _, file in declared.roles do
		local role = runtime.jsonDecode(runtime.readFile(`packs/rally/{file}`)) :: any
		table.insert(roles, role.id)
	end
	local baseRoles = {}
	for _, file in base.roles do
		local role = runtime.jsonDecode(runtime.readFile(`packs/base/{file}`)) :: any
		baseRoles[role.id] = true
	end
	local foreign = {}
	for _, id in roles do
		if not baseRoles[id] then
			table.insert(foreign, id)
		end
	end
	report(
		target.pack == `rally@{declared.version}` and #declared.extends == 1 and declared.extends[1] == `base@{base.version}` and #own == 0 and #foreign == 0,
		"rally's pack extends base and binds base's roles to its tree, with no policy, template, launcher, workflow or role of its own",
		`roles {table.concat(roles, ", ")}; own {if #own > 0 then table.concat(own, ", ") else "nothing"}`
	)
end
