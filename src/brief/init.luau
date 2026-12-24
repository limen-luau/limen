--!strict
-- A brief: one unit of agent work, as a Markdown file. Its front matter pins
-- what the work is run against; its sections say what to read, what to do,
-- what to leave, what to watch for, how it is judged and what to raise.
--
--   ---
--   id: persistent-storage
--   target: example
--   role: engineer
--   base: main
--   workflow: sprint
--   budget: { "usd": 3, "turns": 80 }
--   allow: ["make test"]
--   ---
--
--   # A title
--
--   ## Read, ## Scope, ## Deferred, ## Traps, ## Done when, ## Flag
--
-- `id` names the one unit of work, and its record. Front matter fields the
-- core does not own pass through untouched in `extra`. The `# title` comes
-- first after the front matter. `budget`
-- and `allow` are JSON: an object of numbers and a list of strings. A budget
-- names the most a session may spend, `usd`, and may cap its `turns`. Every
-- fenced `sh` block under `Done when` is a command the work must pass, run in
-- the worktree. Before any session, a run's preflight runs each one on the
-- unchanged base, where it must pass too, unless its fence is marked
-- `fail-to-pass`, as SWE-bench's FAIL_TO_PASS tests are: such a command must
-- fail before the change and pass after it. A fence marked `no-worse` holds
-- a command whose last line of standard output is a number, how many findings it
-- counts, as Betterer and type checkers' baselines count: it is judged by
-- that number, which may not rise above the base's, whatever it exits.
-- Each item of the Flag section's list, or the whole section when it holds
-- none, is a question the work answers in its commit plan (see `flags`).
--
--   ```sh fail-to-pass
--   test -f src/new-file.txt
--   ```
--
--   ```sh no-worse
--   grep -c TODO src/*.txt
--   ```
--
-- Pure Luau: it reads text, never a file.

local markdown = require("@markdown")

-- The word on a Done when fence that marks its command as failing before the change.
local FAIL_TO_PASS = "fail-to-pass"
-- The word on a Done when fence that judges its command by the count it prints.
local NO_WORSE = "no-worse"

export type Brief = {
	id: string,
	target: string,
	role: string,
	base: string,
	workflow: string,
	budget: { usd: number, turns: number? },
	-- The commands a session may run.
	allow: { string },
	-- Front matter fields the core does not own, kept untouched.
	extra: { [string]: string },
	title: string,
	-- Each section's text, by its heading, as written.
	sections: { [string]: string },
	-- The `sh` blocks under `Done when`, in order.
	commands: { string },
	-- The index in `commands` of each one marked `fail-to-pass`, in order.
	failToPass: { number },
	-- The index in `commands` of each one marked `no-worse`, in order.
	noWorse: { number },
	-- The questions raised under `Flag`, in order.
	flags: { string },
	-- The brief as written, every byte.
	text: string,
}

local FIELDS = { "id", "target", "role", "base", "workflow", "budget", "allow" }
local OWNED: { [string]: boolean } = {}
for _, field in FIELDS do
	OWNED[field] = true
end
local HEADINGS = { "Read", "Scope", "Deferred", "Traps", "Done when", "Flag" }
local SHELLS = { sh = true, bash = true, shell = true }

-- Git commands that write. A session never runs one: the system commits from
-- the session's commit plan.
local GIT_WRITES = {
	add = true,
	am = true,
	apply = true,
	branch = true,
	checkout = true,
	["cherry-pick"] = true,
	clean = true,
	commit = true,
	config = true,
	merge = true,
	mv = true,
	push = true,
	rebase = true,
	reset = true,
	restore = true,
	revert = true,
	rm = true,
	stash = true,
	switch = true,
	tag = true,
	["update-ref"] = true,
	worktree = true,
}

local brief = {}

brief.FIELDS = FIELDS
brief.HEADINGS = HEADINGS
brief.FAIL_TO_PASS = FAIL_TO_PASS
brief.NO_WORSE = NO_WORSE

-- The count a `no-worse` command printed: its output's last line, when that
-- line is a whole number, else nil.
function brief.count(output: string): number?
	local last = string.match(string.gsub(output, "%s+$", ""), "([^\n]*)$") or ""
	local digits = string.match(last, "^%s*(%d+)%s*$")
	return if digits then tonumber(digits) else nil
end


-- The flags a Flag section raises, each a question the work must answer:
-- one per list item at the section's left edge, with the indented lines under
-- it, or the whole section as one flag when it holds no list. Empty when the
-- section is.
function brief.flags(section: string?): { string }
	local text = string.match((string.gsub(section or "", "\r\n", "\n")), "^%s*(.-)%s*$") or ""
	if text == "" then
		return {}
	end
	local items: { { string } } = {}
	local current: { string }? = nil
	local fenced = false
	for _, line in string.split(text, "\n") do
		local body = if fenced then nil else string.match(line, "^[%-%*%+]%s+(.-)%s*$") or string.match(line, "^%d+[%.%)]%s+(.-)%s*$")
		if string.match(line, "^%s*```") or string.match(line, "^%s*~~~") then
			fenced = not fenced
		end
		if body then
			current = { body }
			table.insert(items, current :: { string })
		elseif current and (fenced or string.match(line, "^%s+%S") or string.match(line, "^%s*```")) then
			table.insert(current, (string.match(line, "^%s*(.-)%s*$") :: string))
		elseif string.match(line, "%S") then
			-- A line at the left edge that is no item ends the one before it.
			current = nil
		end
	end
	if #items == 0 then
		return { text }
	end
	local out = {}
	for _, item in items do
		table.insert(out, table.concat(item, " "))
	end
	return out
end

-- Lua patterns have no alternation; this one stands for a JSON string's body.
local function strings(text: string): { string }
	local out = {}
	local at = 1
	while true do
		local open = string.find(text, '"', at, true)
		if not open then
			break
		end
		local close = open + 1
		while close <= #text do
			local char = string.sub(text, close, close)
			if char == "\\" then
				close += 2
			elseif char == '"' then
				break
			else
				close += 1
			end
		end
		table.insert(out, (string.gsub(string.sub(text, open + 1, close - 1), '\\(["\\])', "%1")))
		at = close + 1
	end
	return out
end

-- A JSON array of strings, or nil.
local function stringArray(text: string): { string }?
	local trimmed = string.match(text, "^%s*(.-)%s*$") :: string
	if string.sub(trimmed, 1, 1) ~= "[" or string.sub(trimmed, -1) ~= "]" then
		return nil
	end
	local inner = string.sub(trimmed, 2, -2)
	local items = strings(inner)
	-- Nothing may remain once the strings are taken out but commas and space.
	local rest = inner
	for _, item in items do
		local quoted = '"' .. string.gsub(string.gsub(item, "\\", "\\\\"), '"', '\\"') .. '"'
		local at = string.find(rest, quoted, 1, true)
		if not at then
			return nil
		end
		rest = string.sub(rest, 1, at - 1) .. string.sub(rest, at + #quoted)
	end
	if string.match(rest, "[^%s,]") then
		return nil
	end
	return items
end


-- A JSON object whose values are numbers, or nil.
local function numberObject(text: string): { [string]: number }?
	local trimmed = string.match(text, "^%s*(.-)%s*$") :: string
	if string.sub(trimmed, 1, 1) ~= "{" or string.sub(trimmed, -1) ~= "}" then
		return nil
	end
	local fields: { [string]: number } = {}
	for pair in string.gmatch(string.sub(trimmed, 2, -2), "[^,]+") do
		local key, value = string.match(pair, '^%s*"([%w_]+)"%s*:%s*(%-?[%d%.]+)%s*$')
		if not key or not tonumber(value) then
			return nil
		end
		fields[key :: string] = tonumber(value) :: number
	end
	return fields
end

-- Why `command` may not be allowed, or nil.
function brief.refuse(command: string): string?
	local sub = string.match(command, "^%s*git%s+([%w%-]+)")
	if sub and GIT_WRITES[sub] then
		return `"{command}" writes to git; a session never does, the system commits from its commit plan`
	end
	return nil
end

-- A brief read from its text, or nil and every way it is malformed, each
-- naming the field or heading.
function brief.parse(text: string): (Brief?, { string })
	local issues: { string } = {}
	local normalized = string.gsub(text, "\r\n", "\n")
	local page = markdown.parse(normalized)
	local fm = page.frontmatter
	for _, field in FIELDS do
		if fm[field] == nil or fm[field] == "" then
			table.insert(issues, `brief.{field}: is required`)
		end
	end
	if fm.id and not string.match(fm.id, "^[a-z0-9][a-z0-9%-]*$") then
		table.insert(issues, `brief.id: "{fm.id}" is not an id: use lowercase words joined by hyphens`)
	end
	local extra: { [string]: string } = {}
	for key, value in fm do
		if not OWNED[key] then
			extra[key] = value
		end
	end
	-- The title is the brief's first line after its front matter, as an H1.
	local afterFrontMatter = string.gsub(normalized, "^%-%-%-\n.-\n%-%-%-\n", "") :: string
	local title = string.match(afterFrontMatter, "^%s*#%s+([^\n]-)%s*\n") or string.match(afterFrontMatter, "^%s*#%s+([^\n]-)%s*$")
	if not title or title == "" then
		table.insert(issues, "brief.title: is required, as a # heading before any section")
	end
	local budget: { usd: number, turns: number? }? = nil
	if fm.budget then
		local parsed = numberObject(fm.budget)
		local usd: number? = if parsed then parsed.usd else nil
		local turns: number? = if parsed then parsed.turns else nil
		local unknown = false
		for key in parsed or {} do
			unknown = unknown or (key ~= "usd" and key ~= "turns")
		end
		if usd and usd > 0 and (turns == nil or turns >= 1) and not unknown then
			budget = { usd = usd, turns = turns }
		else
			table.insert(issues, `brief.budget: write it as {"{"} "usd": 3 {"}"}, or {"{"} "usd": 3, "turns": 80 {"}"} to cap its turns, each above zero`)
		end
	end
	local allow: { string }? = nil
	if fm.allow then
		allow = stringArray(fm.allow)
		if not allow then
			table.insert(issues, `brief.allow: write it as a JSON list of commands, such as ["make test"]`)
		else
			for index, command in allow do
				local why = brief.refuse(command)
				if why then
					table.insert(issues, `brief.allow[{index}]: {why}`)
				end
			end
		end
	end

	-- Sections: the text under each level-2 heading, up to the next one.
	local lines = string.split(normalized, "\n")
	local starts: { { name: string, line: number } } = {}
	for _, block in page.blocks do
		if block.kind == "heading" and block.level == 2 then
			table.insert(starts, { name = block.text, line = block.line })
		end
	end
	local sections: { [string]: string } = {}
	local ranges: { [string]: { first: number, last: number } } = {}
	for index, heading in starts do
		local last = if starts[index + 1] then starts[index + 1].line - 1 else #lines
		ranges[heading.name] = { first = heading.line + 1, last = last }
		sections[heading.name] = string.match(table.concat(lines, "\n", heading.line + 1, last), "^%s*(.-)%s*$") :: string
	end
	for _, heading in HEADINGS do
		if sections[heading] == nil then
			table.insert(issues, `brief.sections: there is no "## {heading}" section`)
		end
	end
	-- A session receives only the sections above, so any other one would be
	-- dropped from its packet without a word.
	local known: { [string]: boolean } = {}
	for _, heading in HEADINGS do
		known[heading] = true
	end
	for _, heading in starts do
		if not known[heading.name] then
			table.insert(
				issues,
				`brief.sections: "## {heading.name}" is not a section a session receives; put its text under one of {table.concat(HEADINGS, ", ")}`
			)
		end
	end

	-- Commands: every shell fence under Done when.
	local commands: { string } = {}
	local failToPass: { number } = {}
	local noWorse: { number } = {}
	local done = ranges["Done when"]
	if done then
		for _, fence in page.fences do
			if fence.line >= done.first and fence.line <= done.last and SHELLS[fence.lang] then
				-- The words after the language on the fence's line.
				local info = string.match(lines[fence.line], "^%s*[`~]+%s*%S+%s*(.-)%s*$") or ""
				local marks: { [string]: boolean } = {}
				for mark in string.gmatch(info, "%S+") do
					if mark == FAIL_TO_PASS then
						table.insert(failToPass, #commands + 1)
					elseif mark == NO_WORSE then
						table.insert(noWorse, #commands + 1)
					else
						table.insert(issues, `brief.sections: the Done when fence on line {fence.line} is marked "{mark}"; the marks are {FAIL_TO_PASS} and {NO_WORSE}`)
					end
					marks[mark] = true
				end
				if marks[FAIL_TO_PASS] and marks[NO_WORSE] then
					table.insert(issues, `brief.sections: the Done when fence on line {fence.line} is marked both {FAIL_TO_PASS} and {NO_WORSE}; a command either fails before the change or counts no more than the base`)
				end
				local body = {}
				for at = fence.line + 1, #lines do
					if string.match(lines[at], "^%s*```") then
						break
					end
					table.insert(body, lines[at])
				end
				table.insert(commands, table.concat(body, "\n"))
			end
		end
		if #commands == 0 then
			table.insert(issues, 'brief.sections: "## Done when" holds no ```sh block, so nothing judges the work')
		end
	end

	if #issues > 0 then
		return nil, issues
	end
	return {
		id = fm.id,
		target = fm.target,
		role = fm.role,
		base = fm.base,
		workflow = fm.workflow,
		budget = budget :: { usd: number, turns: number? },
		allow = allow :: { string },
		extra = extra,
		title = title :: string,
		sections = sections,
		commands = commands,
		failToPass = failToPass,
		noWorse = noWorse,
		flags = brief.flags(sections.Flag),
		text = text,
	},
		issues
end

return table.freeze(brief)
