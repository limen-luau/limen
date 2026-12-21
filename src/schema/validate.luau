--!strict
-- Runtime validators for schema v0. Each takes decoded data and returns it as
-- its type when it is valid, or nil and the issues found. Every issue starts
-- with the path of the field it is about.

local check = require("./check")
local types = require("./types")

export type Issues = check.Issues

local function id(value: string): string?
	if not string.match(value, "^[a-z][a-z0-9%-]*$") or string.find(value, "--", 1, true) or string.sub(value, -1) == "-" then
		return "is not an id: use lowercase words joined by single hyphens, like technical-writer"
	end
	return nil
end

local function version(value: string): string?
	if not string.match(value, "^%d+%.%d+%.%d+$") then
		return "is not a version: use major.minor.patch, like 0.1.0"
	end
	return nil
end

local function packRef(value: string): string?
	local name, at = string.match(value, "^([^@]+)@(.+)$")
	if not name or not at or id(name) or version(at) then
		return "is not a pack reference: use id@version, like base@0.2.0"
	end
	return nil
end

-- Shared by globs and plain paths: relative, `/`-separated, no step outside.
local function relative(value: string): string?
	if string.find(value, "\\", 1, true) then
		return "uses a backslash: separate segments with /"
	end
	if string.sub(value, 1, 1) == "/" or string.match(value, "^%a:") then
		return "is absolute: paths are relative to their root"
	end
	for segment in string.gmatch(value .. "/", "([^/]*)/") do
		if segment == "" then
			return "has an empty segment"
		end
		if segment == "." or segment == ".." then
			return "has a . or .. segment: a path may not step outside its root"
		end
	end
	return nil
end

local function glob(value: string): string?
	local reason = relative(value)
	if reason then
		return reason
	end
	if string.find(value, "[%[%]{}]") then
		return "uses [ ] or { }: v0 globs have only *, ? and **"
	end
	for segment in string.gmatch(value, "[^/]+") do
		if string.find(segment, "**", 1, true) and segment ~= "**" then
			return "puts ** inside a segment: ** must be a whole segment"
		end
	end
	return nil
end

local function fileIn(extension: string): (string) -> string?
	return function(value: string): string?
		local reason = relative(value)
		if reason then
			return reason
		end
		if string.find(value, "[%*%?%[%]{}]") then
			return "is a pattern: name one file"
		end
		if extension ~= "" and string.sub(value, -#extension) ~= extension then
			return `does not end in {extension}`
		end
		return nil
	end
end

local Id = check.stringWhere(id)
local Text = check.string()
local Glob = check.stringWhere(glob)
local TargetGlobs = check.map(Id, check.array(Glob, true))
local PackRef = check.stringWhere(packRef)

-- A role's fields. A layer's role file may leave out anything a lower layer's
-- role of the same id gives (`partial`); once composed, nothing may be missing.
local function roleShape(partial: boolean): check.Check
	return check.record({
		id = { check = Id },
		label = { check = Text, optional = partial },
		audience = { check = Text, optional = partial },
		owns = { check = TargetGlobs, optional = partial },
		reads = {
			optional = partial,
			check = check.record({
				targets = { check = check.map(Id, check.array(Glob, true)), optional = partial },
				pack = { check = check.array(Glob), optional = partial },
			}),
		},
		forbids = {
			optional = partial,
			check = check.record({
				paths = { check = TargetGlobs, optional = partial },
				vocabulary = { check = check.array(Text), optional = partial },
			}),
		},
		exposes = { check = TargetGlobs, optional = partial },
	})
end

local RolePart = roleShape(true)
local RoleWhole = roleShape(false)

-- A whole role, and one that owns files in a target reads there too. A role
-- that owns nothing anywhere, as a base layer's does until a later layer
-- binds it, reads nothing either.
local function Role(value: unknown, path: string, issues: check.Issues)
	local before = #issues
	RoleWhole(value, path, issues)
	if #issues > before then
		return
	end
	local role = value :: types.Role
	local owned = {}
	for target, globs in role.owns do
		if #globs > 0 and not role.reads.targets[target] then
			table.insert(owned, target)
		end
	end
	table.sort(owned)
	for _, target in owned do
		check.issue(issues, `{path}.reads.targets`, `owns files in {target} but reads none there`)
	end
end

local PackCheck = check.record({
	id = { check = Id },
	claim = { check = Text },
	run = { check = check.array(Text, true) },
})

local Pack = check.record({
	id = { check = Id },
	version = { check = check.stringWhere(version) },
	extends = { check = check.array(PackRef) },
	roles = { check = check.array(check.stringWhere(fileIn(".json"))) },
	policies = { check = check.map(Id, check.stringWhere(fileIn(".json"))), optional = true },
	templates = { check = check.map(Id, check.stringWhere(fileIn(""))), optional = true },
	workflows = { check = check.map(Id, check.stringWhere(fileIn(".json"))), optional = true },
	launchers = { check = check.map(Id, check.stringWhere(fileIn(".json"))), optional = true },
	checks = { check = check.array(PackCheck, true), optional = true },
	review ={ check = check.array(Text, true), optional = true },
	remove = {
		optional = true,
		check = check.record({
			roles = { check = check.array(Id, true), optional = true },
		}),
	},
})

-- A policy rule: its id, the evaluator that judges it unless it patches a
-- lower layer's rule, whether it is off, and the evaluator's own fields,
-- which the evaluator checks.
local function PolicyRule(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "table" or (value :: any)[1] ~= nil then
		check.issue(issues, path, "expected a table of fields")
		return
	end
	local rule = value :: { [string]: unknown }
	Id(rule.id, `{path}.id`, issues)
	if rule.check ~= nil then
		Id(rule.check, `{path}.check`, issues)
	end
	if rule.off ~= nil then
		check.boolean()(rule.off, `{path}.off`, issues)
	end
end

local Policy = check.record({
	id = { check = Id },
	version = { check = check.stringWhere(version) },
	source = { check = Text },
	-- Empty when the layer only removes.
	rules = { check = check.array(PolicyRule) },
	remove = { check = check.array(Id, true), optional = true },
})

-- A directory inside a target, or "." for its root.
local Directory = check.stringWhere(function(value: string): string?
	if value == "." then
		return nil
	end
	return relative(value)
end)

-- A path relative to somewhere outside this repository, so .. is allowed; an
-- absolute path is not.
local Sibling = check.stringWhere(function(value: string): string?
	if string.sub(value, 1, 1) == "/" or string.match(value, "^%a:") or string.find(value, "\\", 1, true) then
		return "is not a relative /-separated path"
	end
	return nil
end)

-- A tool directory path, absolute or relative to the target's checkout,
-- `/`-separated with no backslashes or drive-relative prefix.
local BinDir = check.stringWhere(function(value: string): string?
	if string.find(value, "\\", 1, true) then
		return "uses a backslash: separate segments with /"
	end
	if string.match(value, "^%a:$") or string.match(value, "^%a:[^/]") then
		return "is drive-relative: use an absolute path like C:/tools/bin or a relative path"
	end
	return nil
end)

local SetupStep = check.record({
	cwd = { check = Directory },
	run = { check = check.array(Text, true) },
	paths = { check = check.array(check.stringWhere(glob), true), optional = true },
})

local Check = check.record({
	id = { check = Id },
	cwd = { check = Directory },
	run = { check = check.array(Text, true) },
	paths = { check = check.array(check.stringWhere(glob), true), optional = true },
})

local function targetPack(value: string): string?
	if string.sub(value, 1, 2) == "./" then
		local rest = string.sub(value, 3)
		if rest == "" then
			return "is empty after ./: name a pack directory inside .jig/"
		end
		return relative(rest)
	end
	local reason = packRef(value)
	if reason then
		return "is not a pack reference or local path: use id@version, like base@0.2.0, or a path starting ./"
	end
	return nil
end

local function seatKey(value: string): string?
	local prefix, name = string.match(value, "^([^/]+)/(.+)$")
	if prefix ~= "jig" or not name or id(name) then
		return "is not a seat key: use jig/<name>, like jig/layers"
	end
	return nil
end

local function jsonObject(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "table" then
		check.issue(issues, path, "expected a table of fields")
		return
	end
	for key in value :: { [unknown]: unknown } do
		if typeof(key) ~= "string" then
			check.issue(issues, path, "expected a table of fields, got a list")
			return
		end
	end
end

local PackSeat = check.record({
	version = { check = check.stringWhere(version) },
	settings = { check = jsonObject },
	notes = { check = Text, optional = true },
})

local Target = check.record({
	id = { check = Id },
	path = { check = Sibling, optional = true },
	pack = { check = check.stringWhere(targetPack) },
	setup = { check = check.array(SetupStep), optional = true },
	environment = { check = check.array(check.stringWhere(glob), true), optional = true },
	worktrees = { check = Sibling, optional = true },
	fetch = { check = check.string("^[%w][%w%._%-]*$", "is not a remote's name"), optional = true },
	env = {
		optional = true,
		check = check.map(check.string("^[%a_][%w_]*$", "is not an environment variable name"), check.string()),
	},
	bin = { check = check.array(BinDir, true), optional = true },
	planning = {
		optional = true,
		check = check.record({
			root = { check = check.stringWhere(relative), optional = true },
			briefs = { check = check.stringWhere(relative), optional = true },
			records = { check = check.stringWhere(relative), optional = true },
			notes = { check = check.stringWhere(relative), optional = true },
		}),
	},
	integrate = { check = check.oneOf({ "branch", "fast-forward", "pull-request" }), optional = true },
	record = { check = Id, optional = true },
	review = { check = check.array(Text, true), optional = true },
	checks = { check = check.array(Check, true), optional = true },
	seats = { check = check.map(check.stringWhere(seatKey), PackSeat), optional = true },
})

-- One argument of a launcher's command: a word, or a group of words dropped
-- whole when a placeholder in it has no value.
local function LauncherArg(value: unknown, path: string, issues: Issues)
	if typeof(value) == "table" then
		check.array(Text, true)(value, path, issues)
	else
		Text(value, path, issues)
	end
end

local Launcher = check.record({
	id = { check = Id },
	description = { check = Text, optional = true },
	command = { check = check.array(LauncherArg, true) },
	hardening = { check = check.array(LauncherArg), optional = true },
	unhardened = { check = check.array(LauncherArg), optional = true },
	stdin = { check = Text, optional = true },
	allow = { check = check.array(check.string("{command}", "names no {command}: it is a form each allowed command is written in"), true), optional = true },
	matches = { check = check.oneOf({ "glob", "regex" }), optional = true },
	slashes = { check = check.oneOf({ "either" }), optional = true },
	spend = { check = check.boolean() },
	reader = { check = check.array(Text, true), optional = true },
	upward = {
		check = check.array(check.record({ name = { check = Text }, what = { check = Text } })),
		optional = true,
	},
	config = { check = Text, optional = true },
})

local WorkflowId = check.stringWhere(function(value: string): string?
	if not string.match(value, "^[a-z][a-z0-9%-]*$") then
		return "is not a workflow id: use lowercase words joined by hyphens"
	end
	return nil
end)

local function integer(minimum: number?): check.Check
	return function(value: unknown, path: string, issues: check.Issues)
		if typeof(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge or value % 1 ~= 0 then
			check.issue(issues, path, "expected an integer")
		elseif minimum and (value :: number) < minimum then
			check.issue(issues, path, `must be at least {minimum}, got {value}`)
		end
	end
end

local function versionOne(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "number" or value ~= 1 then
		check.issue(issues, path, "expected 1")
	end
end

local StatusCode = check.stringWhere(function(value: string): string?
	local len = utf8.len(value)
	if len == nil then
		return "is not valid UTF-8"
	end
	if len ~= 2 then
		return "must be a two-character git status code"
	end
	return nil
end)

local ChangedFile = check.record({
	code = { check = StatusCode },
	path = { check = Text },
})

local SnapshotRole = check.record({
	id = { check = Id },
	owns = { check = check.array(Glob) },
	reads = {
		check = check.record({
			targets = { check = check.array(Glob) },
			pack = { check = check.array(Glob) },
		}),
	},
	forbids = {
		check = check.record({
			paths = { check = check.array(Glob) },
			vocabulary = { check = check.array(Text) },
		}),
	},
	exposes = { check = check.array(Glob) },
})

local PolicyLayer = check.record({
	pack = { check = Id },
	source = { check = Text },
})

local ComposedPolicy = check.record({
	kind = { check = Id },
	layers = { check = check.array(PolicyLayer) },
	rules = { check = check.array(PolicyRule) },
})

local HandoffReceiver = check.record({
	node = { check = WorkflowId },
	role = { check = SnapshotRole },
	inputs = { check = check.array(Text) },
	roles = { check = check.array(SnapshotRole) },
	target = { check = Id, optional = true },
})

local SeenInputs = check.record({
	dir = { check = Text },
	files = { check = check.array(Text) },
})

local Snapshot = check.record({
	version = { check = versionOne },
	run = { check = Text },
	node = { check = WorkflowId },
	attempt = { check = integer(1) },
	worktree = { check = Text, optional = true },
	base = { check = Text, optional = true },
	head = { check = Text, optional = true },
	changed = { check = check.array(ChangedFile) },
	paths = { check = check.array(Text) },
	role = { check = SnapshotRole, optional = true },
	policies = { check = check.map(Id, ComposedPolicy) },
	brief = { check = Text, optional = true },
	plan = { check = Text, optional = true },
	flags = { check = check.array(Text), optional = true },
	handoff = { check = Text, optional = true },
	receiver = { check = HandoffReceiver, optional = true },
	seen = { check = SeenInputs, optional = true },
})

local function run<T>(validator: check.Check, name: string): (value: unknown, path: string?) -> (T?, Issues)
	return function(value: unknown, path: string?): (T?, Issues)
		local issues = {}
		validator(value, path or name, issues)
		if #issues > 0 then
			return nil, issues
		end
		return value :: T, issues
	end
end

return table.freeze({
	role = run(Role, "role") :: (value: unknown, path: string?) -> (types.Role?, Issues),
	-- A layer's role file, which may leave out what a lower layer's role gives.
	rolePart = run(RolePart, "role") :: (value: unknown, path: string?) -> ({ [string]: any }?, Issues),
	policy = run(Policy, "policy") :: (value: unknown, path: string?) -> (types.Policy?, Issues),
	pack = run(Pack, "pack") :: (value: unknown, path: string?) -> (types.Pack?, Issues),
	target = run(Target, "target") :: (value: unknown, path: string?) -> (types.Target?, Issues),
	launcher = run(Launcher, "launcher") :: (value: unknown, path: string?) -> (types.Launcher?, Issues),
	snapshot = run(Snapshot, "snapshot") :: (value: unknown, path: string?) -> (types.Snapshot?, Issues),
})
