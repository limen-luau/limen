--!strict
-- Pure conversions from each existing check declaration into a value conforming
-- to schemas/sockets/check.json: workflow gate nodes, target oracle gates,
-- brief Done when commands with their marks, and commit policies.

local brief = require("@brief")
local schemaTypes = require("@schema/types")
local workflowTypes = require("@workflow/types")

export type Judge = "exit-zero" | "fail-to-pass" | "no-worse"
export type RunKind = "builtin" | "argv" | "shell"
export type DoneWhenMark = "fail-to-pass" | "no-worse"

export type BuiltinParams = {
	policy: string?,
	role: string?,
}

export type Run = {
	kind: RunKind,
	name: string?,
	params: BuiltinParams?,
	argv: { string }?,
	cwd: string?,
	command: string?,
}

export type Check = {
	id: string,
	claim: string,
	run: Run,
	paths: { string }?,
	judge: Judge,
}

export type OracleGate = {
	id: string,
	cwd: string,
	run: { string },
	paths: { schemaTypes.Glob }?,
}

local BUILTIN_CLAIMS: { [string]: string } = {
	commands = "Every Done when command passes",
	["commits-exist"] = "The work is committed on the run's branch",
	["tree-clean"] = "Nothing is left uncommitted",
	ownership = "Every changed file is the role's to change",
	["commit-rules"] = "Every commit keeps the commit policy",
	paths = "No tool call a client reported named a path outside its worktree or workspace",
	clearance = "The handoff carries nothing its receiver may not hold",
	comments = "No comment the work added names a plan, and no implementation comment runs too long",
	plan = "The commit plan holds every change, once, under messages that keep the policy",
}

local checks = {}

checks.BUILTIN_CLAIMS = table.freeze(BUILTIN_CLAIMS)

-- Converts a workflow node of kind `gate` into a builtin or argv check value.
-- Workflow routing edges (next, onFail) stay in the workflow graph.
function checks.fromGateNode(node: workflowTypes.Node): Check
	if node.kind ~= "gate" then
		error(`expected a gate node, got kind "{tostring(node.kind)}"`, 2)
	end
	if typeof(node.run) == "table" then
		local argv = node.run :: { string }
		if #argv == 0 then
			error(`gate node "{node.id}" has an empty command list`, 2)
		end
		local claim = node.claim or `Gate {node.id} exits zero.`
		return {
			id = node.id,
			claim = claim,
			run = {
				kind = "argv",
				argv = table.clone(argv),
				cwd = ".",
			},
			judge = "exit-zero",
		}
	end
	if typeof(node.run) ~= "string" or node.run == "" then
		error(`gate node "{node.id}" has no built-in run name`, 2)
	end
	local name = node.run :: string
	local claim = node.claim or BUILTIN_CLAIMS[name] or `Built-in gate {name} passes.`
	local params: BuiltinParams? = if typeof(node.role) == "string" and node.role ~= ""
		then ({ role = node.role :: string } :: BuiltinParams)
		else nil
	return {
		id = node.id,
		claim = claim,
		run = {
			kind = "builtin",
			name = name,
			params = params,
		},
		judge = "exit-zero",
	}
end

-- Converts a target oracle gate into an argv check value, keeping its argv and paths intact.
function checks.fromOracleGate(gate: OracleGate): Check
	if #gate.run == 0 then
		error(`oracle gate "{gate.id}" has an empty argv`, 2)
	end
	local claim = if gate.cwd == "."
		then `Oracle gate {gate.id} exits zero in the repository root.`
		else `Oracle gate {gate.id} exits zero in {gate.cwd}.`
	local paths = if gate.paths and #gate.paths > 0 then table.clone(gate.paths) else nil
	return {
		id = gate.id,
		claim = claim,
		run = {
			kind = "argv",
			argv = table.clone(gate.run),
			cwd = gate.cwd,
		},
		paths = paths,
		judge = "exit-zero",
	}
end

-- Converts one brief Done when command and its optional mark into a shell check value.
function checks.fromDoneWhen(command: string, mark: DoneWhenMark?, index: number?, id: string?): Check
	local n = index or 1
	local judge: Judge
	local claim: string
	if mark == nil then
		judge = "exit-zero"
		claim = `Done when command {n} exits zero.`
	elseif mark == "fail-to-pass" then
		judge = "fail-to-pass"
		claim = `Done when command {n} fails before the change and exits zero after.`
	elseif mark == "no-worse" then
		judge = "no-worse"
		claim = `Done when command {n} prints a count no higher than the base.`
	else
		error(`unknown Done when mark "{tostring(mark)}"`, 2)
	end
	return {
		id = id or `done-when-{n}`,
		claim = claim,
		run = {
			kind = "shell",
			command = command,
		},
		judge = judge,
	}
end

-- Converts every Done when command in a parsed brief into shell check values, in order.
function checks.fromBrief(parsed: brief.Brief): { Check }
	local failToPass: { [number]: boolean } = {}
	for _, index in parsed.failToPass do
		failToPass[index] = true
	end
	local noWorse: { [number]: boolean } = {}
	for _, index in parsed.noWorse do
		noWorse[index] = true
	end
	local out: { Check } = {}
	for index, command in parsed.commands do
		local mark: DoneWhenMark? = nil
		if failToPass[index] then
			mark = "fail-to-pass"
		elseif noWorse[index] then
			mark = "no-worse"
		end
		table.insert(out, checks.fromDoneWhen(command, mark, index))
	end
	return out
end

-- Converts a commit policy into the commit-rules builtin check parameterized by policyFile.
function checks.fromCommitPolicy(policy: schemaTypes.Policy, policyFile: string, id: string?): Check
	if typeof(policyFile) ~= "string" or policyFile == "" then
		error("commit policy conversion requires a relative policy file path", 2)
	end
	return {
		id = id or "commit-rules",
		claim = `Every commit since the base satisfies commit policy {policy.id}@{policy.version}.`,
		run = {
			kind = "builtin",
			name = "commit-rules",
			params = {
				policy = policyFile,
			},
		},
		judge = "exit-zero",
	}
end

return table.freeze(checks)
