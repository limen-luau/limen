--!strict
-- The comments gate: what a run's work adds to the code's comments. Only
-- comment lines the diff adds since the base are judged; a comment already
-- there never fails it. An added comment of either kind fails when it names a
-- milestone, a sprint, a step or an ADR, or matches a pattern of the commit
-- policy's `planning-references` rule, all of which name notes no reader of
-- the code can open. A doc comment is API documentation, and a file's
-- opening block is the file's own, as `//!` is in Rust: both run as long as
-- they need. An added implementation comment fails when its block runs
-- longer than the `implementation-lines` rule of the composed pack's
-- `comments` policy allows: reasons that long belong in a note, anchored to
-- the code, where they reach the next agent that reads it. A pack with no
-- such rule sets no limit. Rust and Luau.

local scope = require("@scope")
local sourceComments = require("@notes/comments")
local schema = require("@schema")
local workflow = require("@workflow/types")

type Ctx = workflow.DeterministicContext
type Result = workflow.Result

-- The worktree's own folder, which no gate judges.
local OWN = ".jig/"

-- The comment policy rule that caps an implementation comment block.
local IMPLEMENTATION_LINES = "implementation-lines"

-- The commit policy rule whose patterns name a project's private planning.
local PLANNING = "planning-references"

local comments = {}

comments.IMPLEMENTATION_LINES = IMPLEMENTATION_LINES
comments.PLANNING = PLANNING

local function git(ctx: Ctx, dir: string, args: { string }): (string?, string?)
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = ctx.tools.run("git", full)
	if not result.ok then
		return nil, result.stderr
	end
	return result.stdout, nil
end

-- The line numbers `diff -U0` says were added.
function comments.added(diff: string): { [number]: boolean }
	local lines: { [number]: boolean } = {}
	for start, count in string.gmatch(diff, "\n@@ %-%d+,?%d* %+(%d+),?(%d*) @@") do
		local first, n = tonumber(start) :: number, if count == "" then 1 else tonumber(count) :: number
		for line = first, first + n - 1 do
			lines[line] = true
		end
	end
	return lines
end

-- Every way the comments in `text` break the rules, judging only the lines
-- in `added`. `maxLines` caps implementation comment blocks alone.
function comments.findings(path: string, text: string, added: { [number]: boolean }, maxLines: number?, vocabulary: { string }): { string }
	local found: { string } = {}
	local lines = sourceComments.lines(path, text)
	local sizes = sourceComments.blocks(lines)
	local reported: { [number]: boolean } = {}
	for _, entry in lines do
		if added[entry.line] then
			for _, reference in sourceComments.references(entry.text) do
				table.insert(found, `{path}:{entry.line} names {reference}: {entry.text}`)
			end
			for _, pattern in vocabulary do
				local hit = string.match(entry.text, pattern)
				if hit then
					table.insert(found, `{path}:{entry.line} uses the planning term "{hit}": {entry.text}`)
				end
			end
			local size = sizes[entry.block]
			if entry.kind == "implementation" and maxLines and size > maxLines and not reported[entry.block] then
				reported[entry.block] = true
				table.insert(found, `{path}:{entry.line} is in a block of {size} implementation comment lines, more than {maxLines}; move the reasons to a note`)
			end
		end
	end
	return found
end

-- The most lines an implementation comment block may run to, from a composed
-- pack's comment policy, or nil when it sets no limit.
function comments.limit(loaded: schema.LoadedPack): number?
	local policy = loaded.policies.comments
	for _, rule in if policy then policy.rules else {} do
		if rule.check == IMPLEMENTATION_LINES and typeof(rule.max) == "number" then
			return rule.max
		end
	end
	return nil
end

-- What is wrong with a composed comment policy: a check nothing evaluates,
-- or a limit that is not a whole number of lines.
function comments.validate(policy: schema.ComposedPolicy): { string }
	local problems = {}
	for _, rule in policy.rules do
		if rule.check ~= IMPLEMENTATION_LINES then
			table.insert(problems, `policies.comments: rule {rule.id} checks {tostring(rule.check)}, and the only check is {IMPLEMENTATION_LINES}`)
		elseif typeof(rule.max) ~= "number" or rule.max < 1 or rule.max % 1 ~= 0 then
			table.insert(problems, `policies.comments: rule {rule.id}: max is the most lines an implementation comment block may run to, a whole number above zero`)
		end
	end
	return problems
end

-- The patterns of a composed pack's planning references, from its commit policy.
function comments.vocabulary(loaded: schema.LoadedPack): { string }
	local out: { string } = {}
	local policy = loaded.policies.commits
	for _, rule in if policy then policy.rules else {} do
		if rule.id == PLANNING then
			for _, entry in rule.patterns or {} do
				table.insert(out, entry.pattern)
			end
		end
	end
	return out
end

function comments.gate(ctx: Ctx): Result
	local worktree = ctx.state.worktree
	if typeof(worktree) ~= "table" then
		return { ok = false, summary = "no worktree: a worktree node runs before any gate" }
	end
	local id = (ctx.state.brief and ctx.state.brief.target) or (ctx.run.pins and ctx.run.pins.target) or ctx.inputs.target
	local target, issues = schema.load.target(`{ctx.run.root}/targets/{id}.json`)
	if not target then
		return { ok = false, summary = `target {tostring(id)}: {table.concat(issues, "; ")}` }
	end
	local packId = string.match(target.pack, "^([^@]+)@") :: string
	local loaded, packIssues = scope.packFor(target, `{ctx.run.root}/packs/{packId}`)
	if not loaded then
		return { ok = false, summary = `pack for {target.id}: {table.concat(packIssues, "; ")}` }
	end
	local vocabulary = comments.vocabulary(loaded)
	local maxLines = comments.limit(loaded)

	-- Every file changed since the base, committed or not.
	local changed: { string } = {}
	local untracked: { [string]: boolean } = {}
	local seen: { [string]: boolean } = {}
	for path in string.gmatch(git(ctx, worktree.dir, { "diff", "--name-only", worktree.commit }) or "", "[^\r\n]+") do
		seen[path] = true
		table.insert(changed, path)
	end
	for path in string.gmatch(git(ctx, worktree.dir, { "ls-files", "--others", "--exclude-standard" }) or "", "[^\r\n]+") do
		if not seen[path] then
			untracked[path] = true
			table.insert(changed, path)
		end
	end

	local found: { string } = {}
	local judged = 0
	for _, path in changed do
		if string.sub(path, 1, #OWN) ~= OWN and sourceComments.language(path) and ctx.tools.isFile(`{worktree.dir}/{path}`) then
			judged += 1
			local text = ctx.tools.readFile(`{worktree.dir}/{path}`)
			local added: { [number]: boolean }
			if untracked[path] then
				added = {}
				local count = 0
				for _ in string.gmatch(text .. "\n", "([^\n]*)\n") do
					count += 1
					added[count] = true
				end
			else
				added = comments.added("\n" .. (git(ctx, worktree.dir, { "diff", "-U0", worktree.commit, "--", path }) or ""))
			end
			for _, finding in comments.findings(path, text, added, maxLines, vocabulary) do
				table.insert(found, finding)
			end
		end
	end
	if #found > 0 then
		return { ok = false, summary = `{#found} added comment(s) to change: {found[1]}`, details = { found = found }, feedback = found }
	end
	local limit = if maxLines then `no implementation comment block runs past {maxLines} line(s)` else "the pack sets no limit on an implementation comment block"
	return { ok = true, summary = `the comments added in {judged} file(s) name no plan, and {limit}` }
end

return table.freeze(comments)
