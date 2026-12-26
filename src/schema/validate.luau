--!strict
-- Runtime validators for schema v0. Each takes decoded data and returns it as
-- its type when it is valid, or nil and the issues found. Every issue starts
-- with the path of the field it is about.

local check = require("./check")
local compat = require("./compat")
local kindMod = require("./kind")
local packid = require("./packid")
local types = require("./types")

export type Issues = check.Issues

local function id(value: string): string?
	if not packid.isId(value) then
		return "is not an id: use lowercase words joined by single hyphens, like technical-writer"
	end
	return nil
end

local function version(value: string): string?
	if not packid.isVersion(value) then
		return "is not a version: use major.minor.patch, like 0.1.0"
	end
	return nil
end

local function packRef(value: string): string?
	return packid.validateRef(value)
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
local PackId = check.stringWhere(packid.validate)
local SourceKey = check.stringWhere(packid.validateSourceKey)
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

local function markdownFile(value: string): string?
	local reason = fileIn("")(value)
	if reason then
		return reason
	end
	local lower = string.lower(value)
	if string.sub(lower, -3) ~= ".md" and string.sub(lower, -9) ~= ".markdown" then
		return "is not a Markdown file: use .md or .markdown"
	end
	return nil
end

local SingleLine = check.stringWhere(function(value: string): string?
	if string.find(value, "[\r\n]") then
		return "must be a single line"
	end
	return nil
end)

local PackGuide = check.record({
	id = { check = Id },
	path = { check = check.stringWhere(markdownFile) },
	claim = { check = SingleLine },
})

local PackCheck = check.record({
	id = { check = Id },
	claim = { check = Text },
	run = { check = check.array(Text, true) },
})

local Pack = check.record({
	id = { check = PackId },
	version = { check = check.stringWhere(version) },
	extends = { check = check.array(PackRef) },
	roles = { check = check.array(check.stringWhere(fileIn(".json"))) },
	policies = { check = check.map(Id, check.stringWhere(fileIn(".json"))), optional = true },
	templates = { check = check.map(Id, check.stringWhere(fileIn(""))), optional = true },
	workflows = { check = check.map(Id, check.stringWhere(fileIn(".json"))), optional = true },
	launchers = { check = check.map(Id, check.stringWhere(fileIn(".json"))), optional = true },
	kinds = { check = check.map(Id, check.stringWhere(fileIn(".json"))), optional = true },
	guides = { check = check.array(PackGuide, true), optional = true },
	checks = { check = check.array(PackCheck, true), optional = true },
	requires = {
		optional = true,
		check = check.record({
			limen = { check = check.stringWhere(compat.validateRange), optional = true },
		}),
	},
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
	roles = { check = check.array(Id, true), optional = true },
})

local Check = check.record({
	id = { check = Id },
	cwd = { check = Directory },
	run = { check = check.array(Text, true) },
	paths = { check = check.array(check.stringWhere(glob), true), optional = true },
	concurrent = { check = check.boolean(), optional = true },
})

local function targetPack(value: string): string?
	if string.sub(value, 1, 2) == "./" then
		local rest = string.sub(value, 3)
		if rest == "" then
			return "is empty after ./: name a pack directory inside .limen/"
		end
		return relative(rest)
	end
	local reason = packRef(value)
	if reason then
		if string.match(value, "^@limen/") then
			return reason
		end
		return "is not a pack reference or local path: use <id>@<version>, @<library>/<pack>@<version>, or a path starting ./"
	end
	return nil
end

local function seatKey(value: string): string?
	return packid.validateSeatKey(value)
end

local PackSource = check.stringWhere(function(value: string): string?
	if string.find(value, "[\r\n]") then
		return "must be a single line"
	end
	if not string.match(value, "^%S") or not string.match(value, "%S$") then
		return "must not start or end with whitespace"
	end
	return nil
end)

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

local function kindRef(value: string): string?
	if string.match(value, "^@limen/") then
		return 'uses reserved library name "limen", which belongs to the @limen pack helper API'
	end
	local pack, name, at = kindMod.parseRef(value)
	if not pack or not name or not at then
		return "is not a kind reference: use <pack>/<kind>@<version> or @<library>/<pack>/<kind>@<version>"
	end
	return nil
end

local function qualifiedKind(value: string): string?
	if string.match(value, "^@limen/") then
		return 'uses reserved library name "limen", which belongs to the @limen pack helper API'
	end
	local pack, name = kindMod.parseQualified(value)
	if not pack or not name then
		return "is not a qualified kind id: use <pack>/<kind> or @<library>/<pack>/<kind>"
	end
	return nil
end

local KindReference = check.record({
	kind = { check = check.stringWhere(qualifiedKind) },
	many = { check = check.boolean(), optional = true },
})

local KindSection = check.record({
	heading = { check = Text },
	required = { check = check.boolean() },
	description = { check = Text, optional = true },
})

local Kind = check.record({
	version = { check = check.stringWhere(version) },
	extends = { check = check.stringWhere(kindRef), optional = true },
	description = { check = Text, optional = true },
	key = { check = Text, optional = true },
	references = { check = check.map(Text, KindReference), optional = true },
	status = { check = check.array(Text, true), optional = true },
	import = { check = check.array(Text, true), optional = true },
	schema = { check = jsonObject },
	sections = { check = check.array(KindSection) },
	template = { check = check.stringWhere(fileIn("")), optional = true },
	guide = { check = check.stringWhere(fileIn("")), optional = true },
})

local PackSeat = check.record({
	version = { check = check.stringWhere(version) },
	settings = { check = jsonObject },
	off = { check = check.array(Id, true), optional = true },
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
	models = { check = check.map(Id, Text), optional = true },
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
	sources = { check = check.map(SourceKey, PackSource), optional = true },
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
	protocol = { check = check.oneOf({ "stream", "acp" }), optional = true },
	command = { check = check.array(LauncherArg, true) },
	hardening = { check = check.array(LauncherArg), optional = true },
	unhardened = { check = check.array(LauncherArg), optional = true },
	stdin = { check = Text, optional = true },
	allow = { check = check.array(check.string("{command}", "names no {command}: it is a form each allowed command is written in"), true), optional = true },
	matches = { check = check.oneOf({ "glob", "regex" }), optional = true },
	slashes = { check = check.oneOf({ "either" }), optional = true },
	spend = { check = check.boolean() },
	reader = { check = check.array(Text, true), optional = true },
	report = { check = check.array(Text, true), optional = true },
	upward = {
		check = check.array(check.record({ name = { check = Text }, what = { check = Text } })),
		optional = true,
	},
	config = { check = Text, optional = true },
	doneGrace = { check = check.number(0), optional = true },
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
	pack = { check = PackId },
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
	allowNoChange = { check = check.boolean(), optional = true },
	flags = { check = check.array(Text), optional = true },
	handoff = { check = Text, optional = true },
	receiver = { check = HandoffReceiver, optional = true },
	seen = { check = SeenInputs, optional = true },
})

local function AnyString(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "string" then
		check.issue(issues, path, "expected a string")
	end
end

local Timestamp = check.stringWhere(function(value: string): string?
	if
		string.match(value, "^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$")
		or string.match(value, "^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d%.%d+Z$")
	then
		return nil
	end
	return "is not an ISO 8601 UTC timestamp"
end)

local Seq = integer(1)
local NodeKind = check.oneOf({ "deterministic", "gate", "agent", "human" })
local PolicyMode = check.oneOf({ "interactive", "chained" })
local SessionOutcome = check.oneOf({ "finished", "failed", "timed-out", "unstarted", "exhausted", "interrupted", "refused" })
local ActiveRunState = check.oneOf({ "working", "waiting-for-client", "awaiting-answer" })
local AnswerBy = check.oneOf({ "person", "policy" })
local ClosedStatus = check.oneOf({ "passed", "failed" })

local function PinValue(value: unknown, path: string, issues: check.Issues)
	local kind = typeof(value)
	if kind == "string" or kind == "boolean" then
		return
	end
	if kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			check.issue(issues, path, "expected a finite number")
		end
		return
	end
	check.issue(issues, path, `expected string, number or boolean, got {kind}`)
end

local function PinsMap(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "table" then
		check.issue(issues, path, "expected a table of fields")
		return
	end
	local tbl = value :: { [unknown]: unknown }
	local count = 0
	for key, item in tbl do
		if typeof(key) ~= "string" then
			check.issue(issues, path, "expected a table of fields, got a list")
			return
		end
		count += 1
		if key == "" then
			check.issue(issues, `{path}. (property name)`, "must not be empty")
		end
		PinValue(item, `{path}.{key}`, issues)
	end
	if count == 0 then
		check.issue(issues, path, "must have at least 1 pin")
	end
end

local function constString(expected: string): check.Check
	return function(value: unknown, path: string, issues: check.Issues)
		if value ~= expected then
			check.issue(issues, path, `expected {string.format("%q", expected)}`)
		end
	end
end

local function eventRecord(kind: string, extra: { [string]: check.Field }): check.Check
	local fields: { [string]: check.Field } = {
		at = { check = Timestamp },
		run = { check = Text },
		seq = { check = Seq },
		kind = { check = constString(kind) },
	}
	for name, field in extra do
		fields[name] = field
	end
	return check.record(fields)
end

local SessionReported = check.record({
	models = { check = check.array(Text, true), optional = true },
})

local EVENT_CHECKS: { [string]: check.Check } = {
	["run.started"] = eventRecord("run.started", {
		workflow = { check = WorkflowId },
		version = { check = check.stringWhere(version) },
		policy = { check = PolicyMode },
		target = { check = Text, optional = true },
	}),
	["run.resumed"] = eventRecord("run.resumed", {
		node = { check = Text, optional = true },
	}),
	["node.opened"] = eventRecord("node.opened", {
		node = { check = WorkflowId },
		nodeKind = { check = NodeKind },
		role = { check = Text, optional = true },
	}),
	["attempt.noted"] = eventRecord("attempt.noted", {
		node = { check = WorkflowId },
		attempt = { check = integer(1) },
		by = { check = constString("person") },
		name = { check = Text },
		note = { check = Text },
	}),
	["attempt.started"] = eventRecord("attempt.started", {
		node = { check = WorkflowId },
		attempt = { check = integer(1) },
	}),
	["session.started"] = eventRecord("session.started", {
		node = { check = WorkflowId },
		attempt = { check = integer(1) },
		launcher = { check = Text },
		model = { check = Text, optional = true },
		transcript = { check = check.stringWhere(fileIn("")), optional = true },
	}),
	["session.ended"] = eventRecord("session.ended", {
		node = { check = WorkflowId },
		attempt = { check = integer(1) },
		launcher = { check = Text, optional = true },
		outcome = { check = SessionOutcome },
		reason = { check = Text, optional = true },
		reported = { check = SessionReported, optional = true },
		reportError = { check = Text, optional = true },
	}),
	["checks.started"] = eventRecord("checks.started", {
		node = { check = WorkflowId },
		attempt = { check = integer(1) },
	}),
	["check.passed"] = eventRecord("check.passed", {
		node = { check = WorkflowId },
		attempt = { check = integer(1) },
		check = { check = WorkflowId },
		summary = { check = AnyString },
	}),
	["check.failed"] = eventRecord("check.failed", {
		node = { check = WorkflowId },
		attempt = { check = integer(1) },
		check = { check = WorkflowId },
		summary = { check = AnyString },
	}),
	["answer.awaited"] = eventRecord("answer.awaited", {
		node = { check = WorkflowId },
		question = { check = Text },
		options = { check = check.array(Text, true) },
	}),
	["answer.given"] = eventRecord("answer.given", {
		node = { check = WorkflowId },
		option = { check = Text },
		by = { check = AnswerBy },
		name = { check = Text, optional = true },
		to = { check = WorkflowId, optional = true },
		note = { check = Text, optional = true },
	}),
	["answer.warned"] = eventRecord("answer.warned", {
		node = { check = WorkflowId },
		to = { check = WorkflowId, optional = true },
		warning = { check = Text },
		commands = { check = check.array(Text, true) },
		allowed = { check = check.array(Text, true) },
	}),
	["run.pinned"] = eventRecord("run.pinned", {
		node = { check = WorkflowId },
		pins = { check = PinsMap },
	}),
	["node.closed"] = eventRecord("node.closed", {
		node = { check = WorkflowId },
		nodeKind = { check = NodeKind },
		status = { check = ClosedStatus },
		summary = { check = AnyString },
	}),
	["run.finished"] = eventRecord("run.finished", {}),
	["run.stopped"] = eventRecord("run.stopped", {
		node = { check = Text, optional = true },
		reason = { check = Text, optional = true },
	}),
	["client.quota"] = eventRecord("client.quota", {
		node = { check = WorkflowId },
		attempt = { check = integer(1) },
		launcher = { check = Text, optional = true },
		resets = { check = Timestamp },
		wait = { check = check.number(0) },
	}),
}

local function RunEvent(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "table" then
		check.issue(issues, path, "expected a table of fields")
		return
	end
	local tbl = value :: { [unknown]: unknown }
	if next(tbl) ~= nil and tbl[1] ~= nil then
		check.issue(issues, path, "expected a table of fields, got a list")
		return
	end
	local kind = tbl.kind
	if typeof(kind) ~= "string" then
		check.issue(issues, `{path}.kind`, "is required")
		return
	end
	local branch = EVENT_CHECKS[kind]
	if not branch then
		check.issue(issues, `{path}.kind`, `unknown event kind {string.format("%q", kind)}`)
		return
	end
	branch(value, path, issues)
end

local ActiveRunner = check.record({
	pid = { check = integer(1) },
	host = { check = Text },
})

local ActiveRun = check.record({
	id = { check = Text },
	workflow = { check = WorkflowId },
	target = { check = Text, optional = true },
	brief = { check = Text, optional = true },
	node = { check = WorkflowId, optional = true },
	state = { check = ActiveRunState },
	seq = { check = Seq },
	at = { check = Timestamp },
	dir = { check = Text },
	runner = { check = ActiveRunner, optional = true },
	interrupted = { check = check.boolean(), optional = true },
})

local ActiveRuns = check.record({
	version = { check = versionOne },
	updated = { check = Timestamp },
	runs = { check = check.array(ActiveRun) },
})

local SessionTool = check.record({
	name = { check = Text },
	server = { check = Text, optional = true },
})

local SessionMcpServer = check.record({
	name = { check = Text },
	status = { check = AnyString },
})

local SessionInit = check.record({
	tools = { check = check.array(SessionTool) },
	mcpServers = { check = check.array(SessionMcpServer), optional = true },
	skills = { check = check.array(Text) },
	commands = { check = check.array(Text) },
	plugins = { check = check.array(Text) },
	builtins = { check = check.array(Text) },
	agents = { check = check.array(Text) },
	model = { check = Text, optional = true },
	session = { check = Text, optional = true },
	memory = { check = Text, optional = true },
	cwd = { check = AnyString },
})

local SessionPlanEntry = check.record({
	content = { check = AnyString },
	status = { check = Text },
	priority = { check = Text, optional = true },
})

local SessionUsageCost = check.record({
	amount = { check = check.number(0) },
	currency = { check = Text },
})

local SessionPermissionDecision = check.oneOf({ "allow", "reject" })

local function sessionEventRecord(kind: string, extra: { [string]: check.Field }): check.Check
	local fields: { [string]: check.Field } = {
		at = { check = Timestamp },
		seq = { check = Seq },
		kind = { check = constString(kind) },
	}
	for name, field in extra do
		fields[name] = field
	end
	return check.record(fields)
end

local SESSION_EVENT_CHECKS: { [string]: check.Check } = {
	init = sessionEventRecord("init", {
		init = { check = SessionInit },
	}),
	call = sessionEventRecord("call", {
		id = { check = Text },
		server = { check = Text, optional = true },
		tool = { check = Text },
		input = { check = jsonObject },
		paths = { check = check.array(AnyString) },
	}),
	result = sessionEventRecord("result", {
		id = { check = Text },
		text = { check = AnyString },
		isError = { check = check.boolean() },
	}),
	text = sessionEventRecord("text", {
		text = { check = AnyString },
	}),
	thought = sessionEventRecord("thought", {
		text = { check = AnyString },
	}),
	plan = sessionEventRecord("plan", {
		entries = { check = check.array(SessionPlanEntry) },
	}),
	usage = sessionEventRecord("usage", {
		used = { check = integer(0) },
		size = { check = integer(0) },
		cost = { check = SessionUsageCost, optional = true },
	}),
	permission = sessionEventRecord("permission", {
		id = { check = Text, optional = true },
		tool = { check = Text, optional = true },
		toolKind = { check = Text, optional = true },
		command = { check = AnyString, optional = true },
		paths = { check = check.array(AnyString) },
		decision = { check = SessionPermissionDecision },
		optionId = { check = Text, optional = true },
		reason = { check = Text, optional = true },
	}),
	scratch = sessionEventRecord("scratch", {
		path = { check = Text },
	}),
	done = sessionEventRecord("done", {
		ok = { check = check.boolean() },
		output = { check = AnyString },
		cost = { check = check.number(0) },
		turns = { check = integer(0) },
		reason = { check = Text, optional = true },
		timedOut = { check = check.boolean(), optional = true },
		exhausted = { check = check.boolean(), optional = true },
		unstarted = { check = check.boolean(), optional = true },
		interrupted = { check = check.boolean(), optional = true },
		refused = { check = check.boolean(), optional = true },
		refusedCommands = { check = check.array(Text, true), optional = true },
		refusedPaths = { check = check.array(Text, true), optional = true },
		quota = { check = check.number(0), optional = true },
	}),
}

local function SessionEvent(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "table" then
		check.issue(issues, path, "expected a table of fields")
		return
	end
	local tbl = value :: { [unknown]: unknown }
	if next(tbl) ~= nil and tbl[1] ~= nil then
		check.issue(issues, path, "expected a table of fields, got a list")
		return
	end
	local kind = tbl.kind
	if typeof(kind) ~= "string" then
		check.issue(issues, `{path}.kind`, "is required")
		return
	end
	local branch = SESSION_EVENT_CHECKS[kind]
	if not branch then
		check.issue(issues, `{path}.kind`, `unknown session event kind {string.format("%q", kind)}`)
		return
	end
	branch(value, path, issues)
end

local CatalogOrigin = check.oneOf({ "bundled", "packs", "target-local", "target-installed" })

local CatalogSocket = check.record({
	id = { check = Text },
	description = { check = AnyString },
})

local CatalogRole = check.record({
	id = { check = Id },
	label = { check = Text },
})

local CatalogCheck = check.record({
	id = { check = Id },
	claim = { check = Text },
})

local KNOWN_CONTRIBUTIONS: { [string]: check.Check } = {
	roles = check.array(CatalogRole),
	checks = check.array(CatalogCheck),
	guides = check.array(Text),
	kinds = check.array(Id),
	launchers = check.array(Id),
	policies = check.array(Id),
	templates = check.array(Id),
	workflows = check.array(Id),
}

local KNOWN_CONTRIBUTION_KEYS = { "checks", "guides", "kinds", "launchers", "policies", "roles", "templates", "workflows" }
local ExtraContribution = check.array(Text)

local function CatalogContributions(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "table" then
		check.issue(issues, path, "expected a table of fields")
		return
	end
	local tbl = value :: { [unknown]: unknown }
	if next(tbl) ~= nil and tbl[1] ~= nil then
		check.issue(issues, path, "expected a table of fields, got a list")
		return
	end
	for _, name in KNOWN_CONTRIBUTION_KEYS do
		local entry = tbl[name]
		if entry == nil then
			check.issue(issues, `{path}.{name}`, "is required")
		else
			KNOWN_CONTRIBUTIONS[name](entry, `{path}.{name}`, issues)
		end
	end
	local extras: { string } = {}
	for key in tbl do
		if typeof(key) ~= "string" then
			check.issue(issues, path, `has a key that is not a string: {tostring(key)}`)
		elseif key == "" then
			check.issue(issues, `{path}[""]`, "must not be empty")
		elseif KNOWN_CONTRIBUTIONS[key] == nil then
			table.insert(extras, key)
		end
	end
	table.sort(extras)
	for _, key in extras do
		ExtraContribution(tbl[key], `{path}.{key}`, issues)
	end
end

local CatalogPack = check.record({
	id = { check = PackId },
	version = { check = check.stringWhere(version) },
	location = { check = Text },
	origin = { check = CatalogOrigin },
	summary = { check = Text, optional = true },
	extends = { check = check.array(PackRef) },
	contributions = { check = CatalogContributions },
	kindBases = { check = check.map(Id, check.stringWhere(qualifiedKind)), optional = true },
})

local CatalogPlugOrigin = check.oneOf({ "declared", "inherited" })

local CatalogKindKey = check.record({
	field = { check = Text },
	inherited = { check = check.boolean() },
})

local CatalogKindPlugs = check.record({
	status = { check = CatalogPlugOrigin, optional = true },
	import = { check = CatalogPlugOrigin, optional = true },
})

local CatalogKind = check.record({
	id = { check = check.stringWhere(qualifiedKind) },
	version = { check = check.stringWhere(version) },
	key = { check = CatalogKindKey, optional = true },
	extends = { check = check.stringWhere(kindRef), optional = true },
	plugs = { check = CatalogKindPlugs },
	description = { check = Text, optional = true },
})

local CatalogMatrixRow = check.record({
	id = { check = PackId },
	version = { check = check.stringWhere(version) },
	location = { check = Text },
	sockets = { check = check.map(Text, check.boolean()) },
})

local CatalogLayer = check.record({
	id = { check = PackId },
	version = { check = check.stringWhere(version) },
	location = { check = Text },
	person = { check = check.boolean() },
})

local CatalogSeat = check.record({
	key = { check = Text },
	version = { check = check.stringWhere(version) },
	settings = { check = check.array(Text) },
})

local CatalogTarget = check.record({
	id = { check = Id },
	file = { check = Text },
	pack = { check = Text },
	layers = { check = check.array(CatalogLayer) },
	seats = { check = check.array(CatalogSeat) },
})

local Catalog = check.record({
	version = { check = versionOne },
	sockets = { check = check.array(CatalogSocket) },
	packs = { check = check.array(CatalogPack) },
	kinds = { check = check.array(CatalogKind) },
	matrix = { check = check.array(CatalogMatrixRow) },
	target = { check = CatalogTarget, optional = true },
})

local function qualifiedCheckId(value: string): string?
	local rest = value
	if string.sub(value, 1, 1) == "@" then
		local lib, tail = string.match(value, "^@([^/]+)/(.+)$")
		if not lib or not tail then
			return "is not a qualified check id: use <pack>/<check>, <namespace>/<pack>/<check>, or @<library>/<pack>/<check>"
		end
		if lib == packid.RESERVED_LIBRARY then
			return 'uses reserved library name "limen", which belongs to the @limen pack helper API'
		end
		if id(lib) ~= nil then
			return "is not a qualified check id: use <pack>/<check>, <namespace>/<pack>/<check>, or @<library>/<pack>/<check>"
		end
		rest = tail
	end
	local count = 0
	for segment in string.gmatch(rest .. "/", "([^/]*)/") do
		count += 1
		if id(segment) ~= nil then
			return "is not a qualified check id: use <pack>/<check>, <namespace>/<pack>/<check>, or @<library>/<pack>/<check>"
		end
	end
	if count < 2 then
		return "is not a qualified check id: use <pack>/<check>, <namespace>/<pack>/<check>, or @<library>/<pack>/<check>"
	end
	return nil
end

local FindingSeverity = check.oneOf({ "error", "warning", "info" })

local FindingItem = check.record({
	path = { check = Text },
	line = { check = integer(1), optional = true },
	rule = { check = Id },
	message = { check = Text },
	severity = { check = FindingSeverity },
	added = { check = check.boolean() },
})

local FindingsDocument = check.record({
	version = { check = versionOne },
	check = { check = check.stringWhere(qualifiedCheckId) },
	findings = { check = check.array(FindingItem) },
})

local StatusWord = check.stringWhere(function(value: string): string?
	if string.find(value, "%s") ~= nil then
		return "must be a single word with no whitespace"
	end
	return nil
end)

local DocumentStatus = check.record({
	status = { check = StatusWord },
	detail = { check = Text, optional = true },
})

local DocumentSection = check.record({
	heading = { check = Text },
	line = { check = integer(1) },
})

local function DocumentKey(value: unknown, path: string, issues: check.Issues)
	if typeof(value) == "string" then
		if value == "" then
			check.issue(issues, path, "must not be empty")
		end
	elseif typeof(value) == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			check.issue(issues, path, "expected a finite number")
		end
	else
		check.issue(issues, path, `expected a non-empty string or number, got {typeof(value)}`)
	end
end

local function ReferenceTarget(value: unknown, path: string, issues: check.Issues)
	if typeof(value) == "string" then
		Text(value, path, issues)
	elseif typeof(value) == "table" then
		check.array(Text)(value, path, issues)
	else
		check.issue(issues, path, `expected a path string or list of path strings, got {typeof(value)}`)
	end
end

local DocumentRecord = check.record({
	path = { check = Text },
	kind = { check = Text, optional = true },
	baseKind = { check = check.stringWhere(qualifiedKind), optional = true },
	version = { check = Text, optional = true },
	title = { check = Text, optional = true },
	key = { check = DocumentKey, optional = true },
	fields = { check = jsonObject },
	references = { check = check.map(Text, ReferenceTarget) },
	sections = { check = check.array(DocumentSection) },
	status = { check = DocumentStatus, optional = true },
	problems = { check = check.array(Text), optional = true },
})

local DocumentsOutput = check.record({
	version = { check = versionOne },
	target = { check = Id },
	documents = { check = check.array(DocumentRecord) },
	problems = { check = check.array(Text), optional = true },
	notices = { check = check.array(Text), optional = true },
})

local function boundedString(minLen: number?, maxLen: number): check.Check
	return function(value: unknown, path: string, issues: check.Issues)
		if typeof(value) ~= "string" then
			check.issue(issues, path, `expected a string, got {typeof(value)}`)
			return
		end
		local length = utf8.len(value)
		if length == nil then
			check.issue(issues, path, "is not valid UTF-8")
			return
		end
		if minLen and length < minLen then
			check.issue(issues, path, `{length} characters, fewer than the {minLen} required`)
		end
		if length > maxLen then
			check.issue(issues, path, `{length} characters, more than the {maxLen} allowed`)
		end
	end
end

local function boundedArray(item: check.Check, minItems: number?, maxItems: number): check.Check
	local base = check.array(item, minItems ~= nil and minItems >= 1)
	return function(value: unknown, path: string, issues: check.Issues)
		local before = #issues
		base(value, path, issues)
		if typeof(value) == "table" and #issues == before then
			local list = value :: { unknown }
			if minItems and #list < minItems then
				check.issue(issues, path, `{#list} item(s), fewer than {minItems}`)
			end
			if #list > maxItems then
				check.issue(issues, path, `{#list} item(s), more than {maxItems}`)
			end
		end
	end
end

local function anchor(value: string): string?
	local length = utf8.len(value)
	if length == nil then
		return "is not valid UTF-8"
	end
	if length > 300 then
		return `{length} characters, more than the 300 allowed`
	end
	if string.find(value, "#", 1, true) then
		local pathPart, symbol = string.match(value, "^([^#]+)#([A-Za-z0-9_]+)$")
		if not pathPart or not symbol then
			return "is not an anchor: use a relative path or glob, optionally followed by #Symbol"
		end
		return glob(pathPart)
	end
	return glob(value)
end

local Anchor = check.stringWhere(anchor)

local ChangeFactsInterface = check.record({
	name = { check = boundedString(nil, 120) },
	signature = { check = boundedString(nil, 300) },
	default = { check = boundedString(nil, 200), optional = true },
})

local ChangeFactsDecision = check.record({
	decision = { check = boundedString(nil, 300) },
	reason = { check = boundedString(nil, 400) },
	anchors = { check = boundedArray(Anchor, 1, 20), optional = true },
})

local ChangeFacts = check.record({
	behavior = { check = boundedString(nil, 1200) },
	interfaces = { check = boundedArray(ChangeFactsInterface, nil, 40) },
	constraints = { check = boundedArray(boundedString(nil, 300), nil, 30) },
	decisions = { check = boundedArray(ChangeFactsDecision, nil, 20) },
	open = { check = boundedArray(boundedString(nil, 300), nil, 20) },
})

local WorkspaceTarget = check.record({
	path = { check = Text },
	id = { check = Id, optional = true },
})

local WorkspaceConfig = check.record({
	targets = { check = check.array(WorkspaceTarget, true) },
})

local function boolConst(expected: boolean): check.Check
	return function(value: unknown, path: string, issues: check.Issues)
		if value ~= expected then
			check.issue(issues, path, `expected {tostring(expected)}`)
		end
	end
end

local CoordinateRunningStanding = check.oneOf({ "unfinished", "client" })

local CoordinateRunningRun = check.record({
	id = { check = Text },
	standing = { check = CoordinateRunningStanding },
	node = { check = Text, optional = true },
	brief = { check = Text, optional = true },
	attempt = { check = integer(1), optional = true },
	started = { check = Text, optional = true },
})

local CoordinateWaitingRun = check.record({
	id = { check = Text },
	node = { check = Text },
	question = { check = Text },
	resume = { check = Text },
	options = { check = check.array(Text, true), optional = true },
	brief = { check = Text, optional = true },
	started = { check = Text, optional = true },
})

local CoordinateUnlandedRun = check.record({
	id = { check = Text },
	brief = { check = Text, optional = true },
	branch = { check = Text, optional = true },
	base = { check = Text, optional = true },
	head = { check = Text, optional = true },
	merge = { check = Text, optional = true },
	note = { check = Text, optional = true },
})

local CoordinateDocumentKind = check.record({
	kind = { check = Text },
	total = { check = integer(1) },
	byStatus = { check = check.map(StatusWord, integer(1), true), optional = true },
})

local CoordinateLoadedTarget = check.record({
	ok = { check = boolConst(true) },
	id = { check = Id },
	path = { check = Text },
	checkout = { check = Text },
	running = { check = check.array(CoordinateRunningRun) },
	waiting = { check = check.array(CoordinateWaitingRun) },
	unlanded = { check = check.array(CoordinateUnlandedRun) },
	queued = { check = check.array(Text) },
	documents = { check = check.array(CoordinateDocumentKind), optional = true },
})

local CoordinateFailedTarget = check.record({
	ok = { check = boolConst(false) },
	id = { check = Id, optional = true },
	path = { check = Text },
	error = { check = Text },
})

local function CoordinateTarget(value: unknown, path: string, issues: check.Issues)
	if typeof(value) ~= "table" then
		check.issue(issues, path, `expected a table, got {typeof(value)}`)
		return
	end
	local tbl = value :: { [unknown]: unknown }
	if tbl.ok == true then
		CoordinateLoadedTarget(value, path, issues)
	elseif tbl.ok == false then
		CoordinateFailedTarget(value, path, issues)
	else
		check.issue(issues, `{path}.ok`, "expected true or false")
	end
end

local CoordinateReport = check.record({
	version = { check = versionOne },
	workspace = { check = Text, optional = true },
	targets = { check = check.array(CoordinateTarget) },
})

local RunsReportFilters = check.record({
	target = { check = Text, optional = true },
	since = { check = Text, optional = true },
})

local RunsReportRow = check.record({
	role = { check = Text },
	launcher = { check = Text },
	model = { check = Text },
	runs = { check = integer(1) },
	accepted = { check = integer(0) },
	firstAttemptPasses = { check = integer(0) },
	passedCount = { check = integer(0) },
	meanAttemptsToPass = { check = check.number(1), optional = true },
	gateFailures = { check = check.map(Text, integer(1)) },
	totalCost = { check = check.number(0), optional = true },
	meanCost = { check = check.number(0), optional = true },
	costCount = { check = integer(0) },
	meanTurns = { check = check.number(0), optional = true },
	turnsCount = { check = integer(0) },
	meanImplementMinutes = { check = check.number(0), optional = true },
	implementMinutesCount = { check = integer(0) },
})

local RunsReportMissingField = check.record({
	field = { check = Text },
	records = { check = integer(1) },
	rows = { check = integer(1) },
})

local RunsReport = check.record({
	version = { check = versionOne },
	filters = { check = RunsReportFilters, optional = true },
	records = { check = integer(0) },
	unreadable = { check = integer(0) },
	rows = { check = check.array(RunsReportRow) },
	missingFields = { check = check.array(RunsReportMissingField) },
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
	kind = run(Kind, "kind") :: (value: unknown, path: string?) -> (types.Kind?, Issues),
	snapshot = run(Snapshot, "snapshot") :: (value: unknown, path: string?) -> (types.Snapshot?, Issues),
	runEvent = run(RunEvent, "runEvent") :: (value: unknown, path: string?) -> (types.RunEvent?, Issues),
	sessionEvent = run(SessionEvent, "sessionEvent") :: (value: unknown, path: string?) -> (types.SessionEvent?, Issues),
	activeRuns = run(ActiveRuns, "activeRuns") :: (value: unknown, path: string?) -> (types.ActiveRuns?, Issues),
	catalog = run(Catalog, "catalog") :: (value: unknown, path: string?) -> (types.Catalog?, Issues),
	finding = run(FindingsDocument, "finding") :: (value: unknown, path: string?) -> (types.FindingsDocument?, Issues),
	documents = run(DocumentsOutput, "documents") :: (value: unknown, path: string?) -> (types.DocumentsOutput?, Issues),
	changeFacts = run(ChangeFacts, "changeFacts") :: (value: unknown, path: string?) -> (types.ChangeFacts?, Issues),
	workspace = run(WorkspaceConfig, "workspace") :: (value: unknown, path: string?) -> (types.WorkspaceConfig?, Issues),
	coordinate = run(CoordinateReport, "coordinate") :: (value: unknown, path: string?) -> (types.CoordinateReport?, Issues),
	runsReport = run(RunsReport, "runsReport") :: (value: unknown, path: string?) -> (types.RunsReport?, Issues),
})
