--!strict
-- A session's commit plan, checked whole: every message against the target's
-- commit policy, every changed file in exactly one commit, and no file named
-- that did not change or lies outside the worktree. The commit node checks the
-- plan this way before it commits anything, and the `plan` gate checks it as
-- a session's check, so a refused plan goes back to the session that wrote it
-- while it can still be fixed.
--
-- A plan of version 2 also answers the brief's flags, when the session it
-- judges was given them: one answer for each, saying what was found and the
-- evidence for it. A plan with no version is version 1, which answers
-- nothing, and is still read where no flag asks for an answer. Whether an
-- answer answers or defers is not judged here; the record shows it.

local briefs = require("@brief")
local commitRules = require("./commits")
local workflow = require("@workflow/types")

type Ctx = workflow.DeterministicContext
type Result = workflow.Result

-- One flag and what the plan says of it: nil `found` when it has no answer.
export type Answer = { flag: number, text: string, found: string?, evidence: string? }

-- Where a session leaves its commit plan, inside its worktree.
local PLAN = ".jig/local/run/commits.json"
local OWN = ".jig/"

local plan = {}

plan.PLAN = PLAN
-- The plan's version that answers flags.
plan.VERSION = 2

-- The flags the session a check judges must answer: the brief's, when the
-- agent node it checks is given the brief rather than handoffs. None for a
-- check no agent node names, or of a node that receives handoffs.
function plan.asked(ctx: Ctx): { string }
	local brief = ctx.state.brief
	if typeof(brief) ~= "table" or typeof(brief.sections) ~= "table" then
		return {}
	end
	local given = false
	for _, node in ctx.run.workflow.nodes do
		if node.kind == "agent" and node.checks and table.find(node.checks, ctx.node.id) and not (node.receives and #node.receives > 0) then
			given = true
		end
	end
	return if given then briefs.flags(brief.sections.Flag) else {}
end

local function text(value: unknown): string?
	if typeof(value) ~= "string" then
		return nil
	end
	local trimmed = string.match(value :: string, "^%s*(.-)%s*$") :: string
	return if trimmed == "" then nil else trimmed
end

-- Each flag with the plan's answer to it, and why any answer is refused. With
-- no flags given, the answers are not judged: only the plan's version is.
local function answersOf(body: { [string]: any }, judged: { string }?): ({ Answer }, { string })
	local issues: { string } = {}
	local version = body.version
	if version ~= nil and version ~= 1 and version ~= plan.VERSION then
		table.insert(issues, `{PLAN} says version {tostring(version)}; a plan is version 1, or {plan.VERSION} to answer flags`)
	end
	if not judged then
		return {}, issues
	end
	local flags = judged :: { string }
	local given: { [number]: { [string]: any } } = {}
	if body.answers ~= nil then
		if version ~= plan.VERSION then
			table.insert(issues, `{PLAN} holds "answers", which a plan of version {plan.VERSION} holds: set "version": {plan.VERSION}`)
		elseif typeof(body.answers) ~= "table" then
			table.insert(issues, `{PLAN}'s "answers" is a list of {"{"} "flag", "found", "evidence" {"}"}`)
		else
			for index, entry in body.answers do
				local number = if typeof(entry) == "table" then entry.flag else nil
				if typeof(number) ~= "number" or not flags[number :: number] then
					table.insert(issues, `answer {index} names flag {tostring(number)}; the brief raises {#flags} flag(s), numbered from 1`)
				elseif given[number :: number] then
					table.insert(issues, `flag {number} is answered twice; give it one answer`)
				else
					given[number :: number] = entry
				end
			end
		end
	end
	local out: { Answer } = {}
	for index, flag in flags do
		local entry = given[index]
		local found = if entry then text(entry.found) else nil
		local evidence = if entry then text(entry.evidence) else nil
		table.insert(out, { flag = index, text = flag, found = found, evidence = evidence })
		if not entry then
			table.insert(issues, `flag {index} has no answer: {flag}`)
		elseif not found or not evidence then
			table.insert(issues, `flag {index}'s answer needs both what was found and its evidence: {flag}`)
		end
	end
	return out, issues
end

local function git(ctx: Ctx, dir: string, args: { string }): string?
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = ctx.tools.run("git", full)
	return if result.ok then result.stdout else nil
end

-- Each entry `git status` gives with `args`, as its two-letter code and its
-- path, a rename's new one. Read with -z, where git never quotes a path, so
-- a name holding a space, a quote or a non-ASCII letter reads as it is. Nil
-- when git fails.
function plan.status(ctx: Ctx, dir: string, args: { string }): { { code: string, path: string } }?
	local full = { "status", "--porcelain=v1", "-z" }
	table.move(args, 1, #args, #full + 1, full)
	local out = git(ctx, dir, full)
	if out == nil then
		return nil
	end
	local parts = string.split(out, "\0")
	local entries = {}
	local index = 1
	while index <= #parts do
		local item = parts[index]
		if #item > 3 then
			local code = string.sub(item, 1, 2)
			table.insert(entries, { code = code, path = string.sub(item, 4) })
			-- A rename or copy is followed by the path it came from.
			if string.find(code, "[RC]") then
				index += 1
			end
		end
		index += 1
	end
	return entries
end

-- Every file the worktree holds uncommitted, but jig's own.
function plan.pending(ctx: Ctx, dir: string): { string }
	local out = {}
	for _, entry in plan.status(ctx, dir, { "--untracked-files=all" }) or {} do
		if string.sub(entry.path, 1, #OWN) ~= OWN then
			table.insert(out, entry.path)
		end
	end
	table.sort(out)
	return out
end

local function outsideWorktree(path: unknown): boolean
	if typeof(path) ~= "string" then
		return true
	end
	local p = path :: string
	return string.match(p, "^%a:") ~= nil or string.match(p, "^[/\\]") ~= nil or string.find(p, "..", 1, true) ~= nil
end

local function trim(text: string): string
	return (string.match(text, "^%s*(.-)%s*$") :: string)
end

-- The plan's commits, or nil; every way the plan is refused; the reason when
-- the plan commits nothing; and each of `flags`, the flags the plan must
-- answer, with its answer.
function plan.check(ctx: Ctx, policy: commitRules.Policy, flags: { string }?): ({ any }?, { string }, string?, { Answer })
	local asked = flags or {}
	local unanswered: { Answer } = {}
	for index, flag in asked do
		table.insert(unanswered, { flag = index, text = flag })
	end
	local worktree = ctx.state.worktree
	if typeof(worktree) ~= "table" then
		return nil, { "no worktree: a worktree node runs before the plan is read" }, nil, unanswered
	end
	local planFile = `{worktree.dir}/{PLAN}`
	if not ctx.tools.isFile(planFile) then
		return nil, { `no commit plan: write {PLAN} with the commits to make` }, nil, unanswered
	end
	local ok, decoded = pcall(ctx.tools.jsonDecode, ctx.tools.readFile(planFile))
	if not ok or typeof(decoded) ~= "table" then
		return nil, { `{PLAN} holds one object with a "commits" list of at least one commit, or an empty "commits" list with a "nothing" reason` }, nil, unanswered
	end
	local body = decoded :: { [string]: any }
	local commits = body.commits
	if typeof(commits) ~= "table" or (#commits == 0 and next(commits) ~= nil) then
		return nil, { `{PLAN} holds one object with a "commits" list of at least one commit, or an empty "commits" list with a "nothing" reason` }, nil, unanswered
	end
	local answers, answerIssues = answersOf(body, flags)
	-- The plan's own issues first, then its answers'.
	local function with(issues: { string }): { string }
		table.move(answerIssues, 1, #answerIssues, #issues + 1, issues)
		return issues
	end
	local changed = plan.pending(ctx, worktree.dir)
	if #commits == 0 then
		local reason = if typeof(body.nothing) == "string" then trim(body.nothing) else ""
		if reason == "" then
			return nil, with({ `{PLAN} holds an empty "commits" list with no "nothing" reason: list at least one commit, or set "nothing" to a non-empty string` }), nil, answers
		end
		if #changed > 0 then
			return nil, with({ `the plan says there is nothing to commit, but {#changed} file(s) changed in the worktree: {table.concat(changed, ", ")}` }), nil, answers
		end
		return commits, with({}), reason, answers
	end
	local issues: { string } = {}
	local isChanged: { [string]: boolean } = {}
	for _, path in changed do
		isChanged[path] = true
	end
	if body.nothing ~= nil then
		table.insert(issues, `{PLAN} has both "commits" and "nothing": give commits or a "nothing" reason, not both`)
	end
	local owner: { [string]: number } = {}
	for index, entry in commits do
		local where = `commit {index}`
		if typeof(entry) ~= "table" or typeof(entry.message) ~= "string" or typeof(entry.files) ~= "table" or #entry.files == 0 then
			table.insert(issues, `{where} needs a message and at least one file`)
			continue
		end
		for _, problem in commitRules.check(policy, entry.message) do
			table.insert(issues, `{where}: {problem}`)
		end
		for _, path in entry.files do
			if outsideWorktree(path) then
				table.insert(issues, `{where} names {tostring(path)}, which is not a path inside the worktree`)
			elseif owner[path] then
				table.insert(issues, `{path} is in commit {owner[path]} and commit {index}; a file belongs to one commit`)
			elseif not isChanged[path] then
				table.insert(issues, `{where} names {path}, which did not change`)
			else
				owner[path] = index
			end
		end
	end
	for _, path in changed do
		if not owner[path] then
			table.insert(issues, `{path} changed and is in no commit`)
		end
	end
	return commits, with(issues), nil, answers
end

-- The layers a composed policy came from, in order.
local function layersOf(policy: commitRules.Policy): { string }
	local out = {}
	for _, layer in policy.layers do
		table.insert(out, layer.pack)
	end
	return out
end

-- What a session that writes is told about committing: what this check asks
-- of the plan it reads, and what `policy` asks of each message in it, with an
-- example built from the policy. Lines of Markdown, the plan's file last.
--
-- With `flags`, the brief's flags, the session is also told to answer each in
-- the plan, and the flags are listed, numbered.
function plan.instructions(policy: commitRules.Policy?, file: string, flags: { string }?): { string }
	local lines = {
		"Do not commit, and run no git command that writes: the system commits, from your plan, once the checks pass.",
		"When the work is done, write the commit plan to the file named below, holding the commits to make, in order:",
		"",
		'    { "commits": [{ "message": "<the whole commit message>", "files": ["<path>", "..."] }] }',
		"",
		"Every file you changed belongs to exactly one commit, whole, by its path relative to the workspace. Name no file you did not change.",
		'If nothing needs to change, write `{ "commits": [], "nothing": "<why>" }` instead. The check verifies that the worktree holds no pending changes.',
		"",
	}
	if flags and #flags > 0 then
		table.insert(lines, `The brief raises {#flags} flag(s), each a question your work must answer. Answer every one in the plan: set "version": {plan.VERSION} and add an "answers" list, one answer to each flag by its number:`)
		table.insert(lines, "")
		table.insert(lines, `    {"{"} "version": {plan.VERSION}, "commits": [...], "answers": [{"{"} "flag": 1, "found": "<what you found>", "evidence": "<a path and line, a command and its output, or none found and the search that showed it>" {"}"}] {"}"}`)
		table.insert(lines, "")
		table.insert(lines, "Do the work a flag asks for before you answer it: an answer that says it still needs doing is a deferral, and the record shows it as one. The plan check refuses a plan that leaves a flag unanswered.")
		table.insert(lines, "")
		for index, flag in flags do
			table.insert(lines, `Flag {index}: {flag}`)
		end
		table.insert(lines, "")
	end
	if not policy then
		table.insert(lines, "The target's pack composes no commit policy, so the plan check refuses every plan; say so when you finish.")
		table.insert(lines, "")
		table.insert(lines, `Commit plan: {file}`)
		return lines
	end
	table.insert(lines, `Each message is judged by the commit policy of {table.concat(layersOf(policy), ", then ")}, rule by rule:`)
	table.insert(lines, "")
	for _, line in commitRules.describe(policy) do
		table.insert(lines, line)
	end
	local example = commitRules.example(policy)
	if example then
		table.insert(lines, "")
		table.insert(lines, "A message that keeps every rule:")
		table.insert(lines, "")
		for line in string.gmatch(example .. "\n", "([^\n]*)\n") do
			table.insert(lines, if line == "" then "" else `    {line}`)
		end
	end
	table.insert(lines, "")
	table.insert(lines, `Commit plan: {file}`)
	return lines
end

-- The plan as a gate: refused with every issue as feedback, or passed.
--
-- The flags the judged session was asked, with what the plan answered, go in
-- its details as `flags`, whether it passes or not, so the record shows them.
function plan.gate(ctx: Ctx, policy: commitRules.Policy): Result
	local asked = plan.asked(ctx)
	local commits, issues, nothing, answers = plan.check(ctx, policy, asked)
	local flags = if #asked > 0 then answers else nil
	local answered = if #asked > 0 then `, and its {#asked} flag(s) answered` else ""
	if #issues > 0 then
		return { ok = false, summary = `the commit plan would be refused: {issues[1]}`, details = { issues = issues, flags = flags }, feedback = issues }
	end
	if nothing then
		return { ok = true, summary = `nothing to commit, verified against a clean worktree: "{nothing}"{answered}`, details = { nothing = nothing, flags = flags } }
	end
	return {
		ok = true,
		summary = `a commit plan of {#(commits :: { any })} commit(s), each message keeping the commit policy and every change in one{answered}`,
		details = if flags then { flags = flags } else nil,
	}
end

return table.freeze(plan)
