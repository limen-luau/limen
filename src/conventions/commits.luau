--!strict
-- A commit message against a commit policy: rules as data, composed from the
-- layers of a target's pack, each naming one of the checks below and giving
-- it its fields. Every finding names the rule it breaks. The commit-rules
-- script, the commit node, the agent's packet and `limen commits check` all
-- judge or describe a policy here. Pure Luau.
--
--   header            <type>(<scope>)!: <summary>, Conventional Commits 1.0.0;
--                     `types`, and optionally `scopes` and `scopeOptional`,
--                     the types whose subject may leave the scope out
--   header-length     the subject is at most `max` characters
--   body-line-length  no body line is longer than `max` characters
--   body-lines        at most `max` body lines that are not trailers
--   forbid            no match of any of `patterns`, each a Lua pattern
--                     with the `detail` a finding gives
--   ascii             every byte is ASCII
--   dashes            no dash used as punctuation, outside `code`
--   summary-words     the summary starts with none of `notImperative` or
--                     `declarative`

export type Rule = {
	id: string,
	check: string?,
	off: boolean?,
	[string]: any,
}

export type PolicyLayer = {
	pack: string,
	source: string,
	version: string?,
	file: string?,
	sha256: string?,
	packSource: string?,
	commit: string?,
}

export type Policy = {
	kind: string,
	layers: { PolicyLayer },
	rules: { Rule },
}

export type Finding = { rule: string, says: string }

-- A message as the checks and Conventional Commit readers see it.
export type Message = {
	text: string,
	subject: string,
	kind: string?,
	scope: string?,
	breaking: boolean,
	summary: string?,
	-- Lines after the subject, blank ones out.
	body: { string },
}

export type Entry = {
	sha: string,
	message: Message,
}

type Check = {
	-- Each field the check takes, to the kind of value it is.
	fields: { [string]: "number" | "strings" | "patterns" },
	required: { string },
	-- The rule's fields are the evaluator's own, so a judge reads them untyped.
	judge: (rule: any, message: Message) -> { string },
}

local function has(list: { string }?, word: string): boolean
	return list ~= nil and table.find(list, word) ~= nil
end

-- `line` with its `code` spans taken out, where a dash is syntax.
local function prose(line: string): string
	return (string.gsub(line, "`[^`]*`", ""))
end

local function trailer(line: string): boolean
	return string.find(line, "^%a[%w%-]*:%s") ~= nil
end

local CHECKS: { [string]: Check } = {
	header = {
		fields = { types = "strings", scopes = "strings", scopeOptional = "strings" },
		required = { "types" },
		judge = function(rule, m)
			if not m.kind then
				return { `the subject "{m.subject}" is not <type>(<scope>): <summary>` }
			end
			local out = {}
			if not has(rule.types, m.kind :: string) then
				return { `the type {m.kind} is not one of {table.concat(rule.types, ", ")}` }
			end
			if m.scope and rule.scopes and not has(rule.scopes, (string.match(m.scope, "^[^/]+") :: string)) then
				table.insert(out, `the scope {m.scope} is not one of {table.concat(rule.scopes, ", ")}`)
			elseif not m.scope and rule.scopeOptional and not has(rule.scopeOptional, m.kind :: string) then
				table.insert(out, `a {m.kind} names its scope, as {m.kind}(<scope>): ...`)
			end
			return out
		end,
	},
	["header-length"] = {
		fields = { max = "number" },
		required = { "max" },
		judge = function(rule, m)
			return if #m.subject > rule.max then { `the subject is {#m.subject} characters, more than {rule.max}` } else {}
		end,
	},
	["body-line-length"] = {
		fields = { max = "number" },
		required = { "max" },
		judge = function(rule, m)
			for _, line in m.body do
				if #line > rule.max then
					return { `a body line is {#line} characters, more than {rule.max}` }
				end
			end
			return {}
		end,
	},
	["body-lines"] = {
		fields = { max = "number" },
		required = { "max" },
		judge = function(rule, m)
			local count = 0
			for _, line in m.body do
				if not trailer(line) then
					count += 1
				end
			end
			return if count > rule.max then { `the body is {count} lines, more than {rule.max}` } else {}
		end,
	},
	forbid = {
		fields = { patterns = "patterns" },
		required = { "patterns" },
		judge = function(rule, m)
			local out = {}
			for _, entry in rule.patterns do
				local says = `it holds {entry.detail}`
				if string.find(m.text, entry.pattern) and not table.find(out, says) then
					table.insert(out, says)
				end
			end
			return out
		end,
	},
	ascii = {
		fields = {},
		required = {},
		judge = function(_rule, m)
			for index = 1, #m.text do
				if (string.byte(m.text, index) :: number) > 127 then
					return { `it has a character that is not ASCII at byte {index}` }
				end
			end
			return {}
		end,
	},
	dashes = {
		fields = {},
		required = {},
		judge = function(_rule, m)
			for line in string.gmatch(m.text, "[^\n]+") do
				-- A list item's marker is not punctuation; a dash between words is.
				local words = prose(string.gsub(line, "^%s*%- ", ""))
				if string.find(words, "%s%-%-?%s") or string.find(words, "%w%-%-%w") then
					return { `"{line}" uses a dash as punctuation; use a colon, a comma or a full stop` }
				end
			end
			return {}
		end,
	},
	["summary-words"] = {
		fields = { notImperative = "strings", declarative = "strings" },
		required = {},
		judge = function(rule, m)
			local first = string.lower(string.match(m.summary or "", "^(%a[%w'%-]*)") or "")
			if has(rule.notImperative, first) then
				return { `the summary starts with "{first}"; say it as an instruction, "fix", not "fixes" or "fixed"` }
			elseif has(rule.declarative, first) then
				return { `the summary starts with "{first}", which states a result rather than what applying it does` }
			end
			return {}
		end,
	},
}

-- A list of words, in code, joined plainly: `a`, `b` and `c`.
local function listed(words: { string }, joiner: string?): string
	local quoted = {}
	for _, word in words do
		table.insert(quoted, `\`{word}\``)
	end
	if #quoted <= 1 then
		return quoted[1] or ""
	end
	return `{table.concat(quoted, ", ", 1, #quoted - 1)} {joiner or "and"} {quoted[#quoted]}`
end

-- The first `count` of `words`, and how many more there are.
local function some(words: { string }, count: number): string
	local shown = table.move(words, 1, math.min(count, #words), 1, {})
	local rest = #words - #shown
	return listed(shown, "or") .. (if rest > 0 then `, or {rest} more like them` else "")
end

-- What each check asks of a message, in plain words, from its rule's fields.
-- A check missing here is listed by its rule's id and message instead.
local STATES: { [string]: (rule: any) -> string } = {
	header = function(rule)
		local types = `<type> is one of {listed(rule.types, "or")}`
		local scopes = if rule.scopes then `<scope> one of {listed(rule.scopes, "or")}` else "<scope> a word naming what the change touches"
		if rule.scopeOptional then
			local optional = {}
			for _, kind in rule.types do
				if has(rule.scopeOptional, kind) then
					table.insert(optional, kind)
				end
			end
			local leave = if #optional > 0 then ` Only {listed(optional)} may leave the scope out, as \`<type>: <summary>\`.` else " Every type names its scope."
			return `The first line is \`<type>(<scope>): <summary>\`, where {types} and {scopes}.{leave}`
		end
		if rule.scopes then
			return `The first line is \`<type>: <summary>\`, or \`<type>(<scope>): <summary>\`, where {types} and a scope, when given, is one of {listed(rule.scopes, "or")}.`
		end
		return `The first line is \`<type>: <summary>\`, where {types}.`
	end,
	["header-length"] = function(rule)
		return `The first line is at most {rule.max} characters.`
	end,
	["body-line-length"] = function(rule)
		return `No line after the first is longer than {rule.max} characters.`
	end,
	["body-lines"] = function(rule)
		return `The body, after the first line and a blank line, is at most {rule.max} line(s), trailers not counted.`
	end,
	forbid = function(rule)
		local details = {}
		for _, entry in rule.patterns do
			if not table.find(details, entry.detail) then
				table.insert(details, entry.detail)
			end
		end
		return `It holds none of these: {table.concat(details, "; ")}.`
	end,
	ascii = function(_rule)
		return "Every character is ASCII."
	end,
	dashes = function(_rule)
		return "It uses no dash as punctuation outside `code`: a colon, a comma or a full stop instead."
	end,
	["summary-words"] = function(rule)
		local parts = {}
		if rule.notImperative and #rule.notImperative > 0 then
			table.insert(parts, `a word like {some(rule.notImperative, 6)}, which does not give an instruction`)
		end
		if rule.declarative and #rule.declarative > 0 then
			table.insert(parts, `a word like {some(rule.declarative, 6)}, which states a result`)
		end
		local starts = if #parts == 1 then `it does not start with {parts[1]}` else `it starts with neither {table.concat(parts, ", nor ")}`
		return `The summary, after the colon, is an instruction, as "fix", not "fixes" or "fixed": {starts}.`
	end,
}

local commits = {}

commits.CHECKS = CHECKS
commits.STATES = STATES

-- The fields every rule may have whatever its check.
local COMMON = { id = true, check = true, off = true, says = true }

local function isStrings(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end
	for key, item in value :: { [unknown]: unknown } do
		if typeof(key) ~= "number" or typeof(item) ~= "string" then
			return false
		end
	end
	return true
end

-- Every way a composed policy's rules are not ones these checks can judge.
function commits.validate(policy: Policy): { string }
	local issues = {}
	for _, rule in policy.rules do
		local where = `policy {policy.kind}: rule {rule.id}`
		local spec = CHECKS[rule.check or ""]
		if not spec then
			local known = {}
			for name in CHECKS do
				table.insert(known, name)
			end
			table.sort(known)
			table.insert(issues, `{where}: no check is called {tostring(rule.check)}; there are {table.concat(known, ", ")}`)
			continue
		end
		for _, field in spec.required do
			if rule[field] == nil then
				table.insert(issues, `{where}: {rule.check} needs {field}`)
			end
		end
		for field, value in rule :: { [string]: unknown } do
			local kind = spec.fields[field]
			if COMMON[field] then
				if field == "says" and typeof(value) ~= "string" then
					table.insert(issues, `{where}: says is a sentence`)
				end
			elseif not kind then
				table.insert(issues, `{where}: {field} is not a field of {rule.check}`)
			elseif kind == "number" and typeof(value) ~= "number" then
				table.insert(issues, `{where}: {field} is a number`)
			elseif kind == "strings" and not isStrings(value) then
				table.insert(issues, `{where}: {field} is a list of strings`)
			elseif kind == "patterns" then
				local ok = typeof(value) == "table"
				for _, entry in if ok then value :: { any } else {} do
					ok = ok and typeof(entry) == "table" and typeof(entry.pattern) == "string" and typeof(entry.detail) == "string"
					if ok and not pcall(string.find, "", entry.pattern) then
						table.insert(issues, `{where}: {entry.pattern} is not a Lua pattern`)
					end
				end
				if not ok then
					table.insert(issues, `{where}: {field} is a list of {"{"} "pattern", "detail" {"}"}`)
				end
			end
		end
	end
	return issues
end

-- A composed pack's commit policy, refused when missing or when any rule
-- cannot be judged by this evaluator.
function commits.policyIn(loaded: { read pack: { read id: string }, read policies: { [string]: Policy } }): (Policy?, string?)
	local policy = loaded.policies.commits
	if not policy then
		return nil, `pack {loaded.pack.id} has no commit policy in any of its layers`
	end
	local issues = commits.validate(policy)
	if #issues > 0 then
		return nil, table.concat(issues, "; ")
	end
	return policy, nil
end

local function parse(message: string): Message
	local text = string.match(string.gsub(message, "\r\n", "\n"), "^%s*(.-)%s*$") :: string
	local subject = string.match(text, "^[^\n]*") :: string
	local kind, scope, bang, summary = string.match(subject, "^([%w_]+)%(([%w%-_/]+)%)(!?):%s+(.+)$")
	if not kind then
		kind, bang, summary = string.match(subject, "^([%w_]+)(!?):%s+(.+)$")
	end
	local body = {}
	local breaking = bang == "!"
	local seenSubject = false
	for line in string.gmatch(text, "[^\n]+") do
		if seenSubject then
			table.insert(body, line)
			if string.find(line, "^BREAKING[ %-]CHANGE:%s") ~= nil or string.find(line, "^BREAKING[ %-]CHANGE%s+#%S") ~= nil then
				breaking = true
			end
		end
		seenSubject = true
	end
	return { text = text, subject = subject, kind = kind, scope = scope, breaking = breaking, summary = summary, body = body }
end

commits.parse = parse

-- Every rule of `policy` that `message` breaks, in the policy's order.
function commits.findings(policy: Policy, message: string): { Finding }
	local m = parse(message)
	local found: { Finding } = {}
	for _, rule in policy.rules do
		local spec = CHECKS[rule.check or ""]
		if spec then
			for _, says in spec.judge(rule, m) do
				table.insert(found, { rule = rule.id, says = if rule.says then `{says}; {rule.says}` else says })
			end
		end
	end
	return found
end

-- The same, one line each, naming the rule.
function commits.check(policy: Policy, message: string): { string }
	local out = {}
	for _, finding in commits.findings(policy, message) do
		table.insert(out, `{finding.rule}: {finding.says}`)
	end
	return out
end

-- `git log` arguments that print each commit in a range for `commits.log`:
-- its hash, a unit separator and its message, then a record separator. A
-- merge commit's message is the forge's, not an author's, so merges are left
-- out, as commitlint leaves them.
function commits.logArgs(range: string): { string }
	return { "log", "--no-merges", "--format=%H%x1f%B%x1e", range }
end

export type Broken = { sha: string, subject: string, problems: { string } }

-- Every commit in `log`, printed with `logArgs`, parsed as a Conventional Commit.
function commits.entries(log: string): { Entry }
	local out: { Entry } = {}
	for entry in string.gmatch(log, "([^\30]+)") do
		local sha, message = string.match(entry, "^%s*(%x+)\31(.*)$")
		if sha then
			table.insert(out, { sha = sha :: string, message = parse(message :: string) })
		end
	end
	return out
end

-- Every commit in `log`, printed with `logArgs`, judged: how many there were,
-- and each that breaks the policy.
function commits.log(policy: Policy, log: string): (number, { Broken })
	local broken: { Broken } = {}
	local checked = 0
	for entry in string.gmatch(log, "([^\30]+)") do
		local sha, message = string.match(entry, "^%s*(%x+)\31(.*)$")
		if sha then
			checked += 1
			local problems = commits.check(policy, message :: string)
			if #problems > 0 then
				table.insert(broken, { sha = sha :: string, subject = string.match(message :: string, "^[^\n]*") :: string, problems = problems })
			end
		end
	end
	return checked, broken
end

-- What `policy` asks of a message, a line per rule in the policy's order, each
-- naming its rule: in plain words where its check can say them, with the
-- rule's own reason; else by its id and its message, never left out.
function commits.describe(policy: Policy): { string }
	local lines = {}
	for _, rule in policy.rules do
		local state = STATES[rule.check or ""]
		local plain = if state then state(rule) else nil
		if plain then
			local reason = if rule.says then ` ({rule.says})` else ""
			table.insert(lines, `- {rule.id}: {plain}{reason}`)
		else
			table.insert(lines, `- {rule.id}: {rule.says or `the rule's check is {tostring(rule.check)}`}`)
		end
	end
	return lines
end

-- A message that keeps `policy`, built from it: the type a change most often
-- takes among its types, a scope where that type must name one, a summary
-- given as an instruction, and a line of body when the body may hold one.
-- Nil when no such message keeps every rule.
function commits.example(policy: Policy): string?
	local header: any = nil
	for _, rule in policy.rules do
		if rule.check == "header" then
			header = rule
		end
	end
	local kind = "feat"
	if header and not has(header.types, kind) then
		kind = header.types[1]
	end
	local scope: string? = nil
	if header and header.scopeOptional and not has(header.scopeOptional, kind) then
		scope = if header.scopes then header.scopes[1] else "core"
	end
	local subject = `{kind}{if scope then `({scope})` else ""}: add what the change is for`
	for _, candidate in { `{subject}\n\nSay why, in a sentence, for a reader of the history.`, subject } do
		if #commits.check(policy, candidate) == 0 then
			return candidate
		end
	end
	return nil
end

return table.freeze(commits)
