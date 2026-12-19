--!strict
-- The rally target, as a person's second project: its pack is base's roles
-- bound to its tree and nothing of its own, and its setup leaves only what
-- the checkout ignores. The checks that read the checkout are skipped, saying
-- so, where it is not beside this repository.
--
-- Run from tests/run. Reads the checkout; runs nothing in it that writes.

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

	if not runtime.isDir(target.path) then
		runtime.print(`skip  the rally target's checkout checks need it at {target.path}, which is not here`)
		return
	end

	-- The definitions are luau-lsp's own, at the version the checkout pins.
	local pinned = string.match(runtime.readFile(`{target.path}/rokit.toml`), 'luau%-lsp%s*=%s*"[^"@]+@([^"]+)"')
	local url, file = nil, nil
	for _, step in schema.target.setupOf(target) do
		for index, arg in step.run do
			if string.match(arg, "^https://") then
				url, file = arg, step.run[index - 1]
			end
		end
	end
	local version = if url then string.match(url, "/luau%-lsp/([^/]+)/scripts/globalTypes%.d%.luau$") else nil
	report(
		pinned ~= nil and version == pinned,
		"the setup downloads luau-lsp's Roblox definitions at the version the checkout's rokit.toml pins",
		`rokit.toml pins {tostring(pinned)}; the setup fetches {tostring(version)}`
	)

	-- What the setup writes, the checkout ignores.
	local written = { file or "", "sourcemap.json", "roblox_packages/x", "lune_packages/x", "luau_packages/x", ".pesde/x" }
	local tracked = {}
	for _, path in written do
		local result = runtime.run("git", { "-C", target.path, "check-ignore", "-q", "--no-index", path })
		if not result.ok then
			table.insert(tracked, path)
		end
	end
	report(
		#tracked == 0,
		"everything the setup writes is a path the checkout ignores",
		if #tracked == 0 then table.concat(written, ", ") else `not ignored: {table.concat(tracked, ", ")}`
	)
end
