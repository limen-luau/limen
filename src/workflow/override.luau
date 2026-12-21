--!strict
-- A workflow that extends another and patches it, as a Kustomize overlay
-- patches a base by name, so a project refines a workflow without forking it:
--
--   {
--     "extends": "sprint",
--     "patch": { "implement": { "budget": { "usd": 5, "turns": 100 } } },
--     "add": [{ "id": "lint", "kind": "gate", "run": "commands" }],
--     "remove": ["paths"],
--     "limits": { "visits": 8 }
--   }
--
-- `extends` names a workflow in the repository's workflows/, or a path
-- beside the overriding file. Each entry of `patch` is laid over the node of
-- that id as a JSON merge patch, so a field is replaced, added or rewired
-- (`next`, `on`, `onFail`) and every field it does not name stays. `add`
-- puts whole nodes after the base's. `id`, `version`, `description`,
-- `inputs`, `start`, `finally`, `limits` and `report` are patched the same
-- way. `remove` takes nodes out by id, as Kustomize's `$patch: delete`
-- does; whatever still names a removed node must be patched to name another,
-- or the result does not validate. Patching or removing an id the base has no
-- node for, adding one it has, or removing one the override also patches, is
-- an error, never ignored. The result is validated as any workflow is.

local merge = require("@schema/merge")

local override = {}

local TOP = { id = true, version = true, description = true, inputs = true, start = true, finally = true, limits = true, report = true }

-- Whether `value` is an override rather than a workflow of its own.
function override.is(value: unknown): boolean
	return typeof(value) == "table" and (value :: any).extends ~= nil
end

-- The workflow `value` makes of the base `read` returns for its `extends`.
-- `read(name)` returns the base, decoded, or nil and why.
function override.compose(value: { [string]: any }, read: (name: string) -> (any, string?)): (any, { string })
	local issues: { string } = {}
	if typeof(value.extends) ~= "string" then
		return nil, { "workflow.extends: names the workflow this one overrides" }
	end
	for key in value do
		if key ~= "extends" and key ~= "patch" and key ~= "add" and key ~= "remove" and not TOP[key] then
			table.insert(issues, `workflow.{key}: is not a field of an override; patch a node in patch, or add one in add`)
		end
	end
	local base, problem = read(value.extends)
	if base == nil then
		table.insert(issues, `workflow.extends: {problem}`)
		return nil, issues
	end
	local out = merge.copy(base)
	for key in TOP do
		if value[key] ~= nil then
			out[key] = merge.patch(out[key], value[key])
		end
	end

	local function index(): { [string]: number }
		local found: { [string]: number } = {}
		for position, node in out.nodes or {} do
			if typeof(node) == "table" and typeof(node.id) == "string" then
				found[node.id] = position
			end
		end
		return found
	end
	if value.remove ~= nil and (typeof(value.remove) ~= "table" or (next(value.remove) ~= nil and value.remove[1] == nil)) then
		table.insert(issues, "workflow.remove: is a list of node ids")
	else
		for position, id in value.remove or {} do
			local at = index()
			if typeof(id) ~= "string" or not at[id] then
				table.insert(issues, `workflow.remove[{position}]: {value.extends} has no node called {tostring(id)}`)
			elseif typeof(value.patch) == "table" and value.patch[id] ~= nil then
				table.insert(issues, `workflow.remove[{position}]: {id} is patched as well as removed`)
			else
				table.remove(out.nodes, at[id])
			end
		end
	end
	local at = index()
	if value.patch ~= nil and (typeof(value.patch) ~= "table" or value.patch[1] ~= nil) then
		table.insert(issues, "workflow.patch: is a table of node ids, each to the fields that change")
	else
		local ids = {}
		for id in value.patch or {} do
			table.insert(ids, id)
		end
		table.sort(ids)
		for _, id in ids do
			local fields = value.patch[id]
			local position = at[id]
			if not position then
				table.insert(issues, `workflow.patch.{id}: {value.extends} has no node called {id}`)
			elseif typeof(fields) ~= "table" or fields[1] ~= nil then
				table.insert(issues, `workflow.patch.{id}: is a table of the fields that change`)
			elseif fields.id ~= nil and fields.id ~= id then
				table.insert(issues, `workflow.patch.{id}.id: a patch cannot rename its node; add a node instead`)
			else
				out.nodes[position] = merge.patch(out.nodes[position], fields)
			end
		end
	end
	if value.add ~= nil and (typeof(value.add) ~= "table" or (next(value.add) ~= nil and value.add[1] == nil)) then
		table.insert(issues, "workflow.add: is a list of nodes")
	else
		for position, node in value.add or {} do
			local id = if typeof(node) == "table" then node.id else nil
			if typeof(id) == "string" and at[id] then
				table.insert(issues, `workflow.add[{position}]: {value.extends} has a node called {id} already; patch it instead`)
			else
				table.insert(out.nodes, merge.copy(node))
				if typeof(id) == "string" then
					at[id] = #out.nodes
				end
			end
		end
	end
	if #issues > 0 then
		return nil, issues
	end
	return out, issues
end

return table.freeze(override)
