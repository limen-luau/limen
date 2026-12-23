--!strict
-- Notes: the reasons behind code, kept beside it rather than in it. A note is
-- a Markdown file in a target's planning, with front matter naming what it
-- explains:
--
--   ---
--   anchors:
--     - host/src/capabilities.rs#HostState
--     - host/src/**/*.rs
--   ---
--
-- An anchor is a path, a glob, or `path#Symbol`. A symbol is found by its
-- language's declaration patterns: Rust `fn`, `struct`, `enum`, `trait`,
-- `impl`, `mod`, `const`, `static`; Luau `function`, `local function`,
-- `local Name =`, `export type`. A note reaches a session that reads what it
-- is anchored to, and an anchor that names nothing fails `limen notes check`.
-- Pure Luau: files are read through what the caller passes.

local schema = require("@schema")
local scope = require("@scope")

export type Note = {
	-- The note's file name, without `.md`.
	id: string,
	anchors: { string },
	-- The note without its front matter.
	body: string,
	-- The run and brief that left this note, when written from a run.
	run: string?,
	brief: string?,
}

export type Decision = {
	decision: string,
	reason: string,
	anchors: { string }?,
}

export type WrittenEntry = {
	anchors: { string },
	run: string,
	brief: string,
	decision: string,
	reason: string,
}

export type DroppedAnchor = {
	anchor: string,
	reason: string,
}

export type ResolvedAnchors = {
	kept: { string },
	dropped: { DroppedAnchor },
}

-- A note that applies to a file, and the anchor that made it apply.
export type Match = { note: Note, anchor: string, line: number? }

export type Io = {
	read listDir: (path: string) -> { string },
	read readFile: (path: string) -> string,
	read isDir: (path: string) -> boolean,
}

local notes = {}

-- A note from its text, or nil and why not.
function notes.parse(text: string, id: string): (Note?, { string })
	local normalized = string.gsub(text, "\r\n", "\n") :: string
	local front, body = string.match(normalized, "^%-%-%-\n(.-)\n%-%-%-\n?(.*)$")
	if not front then
		return nil, { `note {id}: it has no front matter between --- lines` }
	end
	local anchors: { string } = {}
	local runId: string? = nil
	local briefId: string? = nil
	local inList = false
	for line in string.gmatch((front :: string) .. "\n", "([^\n]*)\n") do
		local key, value = string.match(line, "^(%w+):%s*(.-)%s*$")
		if key then
			inList = key == "anchors" and value == ""
			if key == "anchors" and value ~= "" then
				-- The inline form, `anchors: [a, b]`.
				for item in string.gmatch(string.match(value :: string, "^%[(.*)%]$") or "", "[^,]+") do
					table.insert(anchors, (string.gsub(item, "^[%s\"']*(.-)[%s\"']*$", "%1")))
				end
			elseif key == "run" and value ~= "" then
				runId = (string.gsub(value :: string, "^[\"'](.*)[\"']$", "%1"))
			elseif key == "brief" and value ~= "" then
				briefId = (string.gsub(value :: string, "^[\"'](.*)[\"']$", "%1"))
			end
		elseif inList then
			local item = string.match(line, "^%s*%-%s*(.-)%s*$")
			if item and item ~= "" then
				table.insert(anchors, (string.gsub(item, "^[\"'](.*)[\"']$", "%1")))
			end
		end
	end
	if #anchors == 0 then
		return nil, { `note {id}: anchors names nothing it explains` }
	end
	return {
		id = id,
		anchors = anchors,
		body = string.match(body :: string, "^%s*(.-)%s*$") :: string,
		run = runId,
		brief = briefId,
	}, {}
end

-- Every note in `dir`, by its `.md` files, sorted by id.
function notes.load(io: Io, dir: string): ({ Note }, { string })
	local found: { Note } = {}
	local issues: { string } = {}
	if not io.isDir(dir) then
		return found, issues
	end
	for _, name in io.listDir(dir) do
		local id = string.match(name, "^(.+)%.md$")
		if id then
			local note, problems = notes.parse(io.readFile(`{dir}/{name}`), id)
			if note then
				table.insert(found, note)
			end
			table.move(problems, 1, #problems, #issues + 1, issues)
		end
	end
	table.sort(found, function(a: Note, b: Note): boolean
		return a.id < b.id
	end)
	return found, issues
end

-- Where a target's notes are, relative to its checkout.
function notes.relDir(target: schema.Target): string
	local planning: schema.Planning = target.planning or {}
	local root = planning.root or ".artifacts"
	return `{root}/{planning.notes or "notes"}`
end

-- Where a target's notes are, in its checkout: its planning's `notes`, else
-- `notes` inside its planning root.
function notes.dir(checkout: string, target: schema.Target): string
	return `{(string.gsub(checkout, "\\", "/"))}/{notes.relDir(target)}`
end

-- An anchor's path or glob, and its symbol when it names one.
function notes.split(anchor: string): (string, string?)
	local path, symbol = string.match(anchor, "^(.-)#([%w_]+)$")
	if path then
		return path :: string, symbol
	end
	return anchor, nil
end

local function escape(name: string): string
	return (string.gsub(name, "%W", "%%%0"))
end

-- The line `name` is declared on in `text`, read as `path`'s language, or nil.
function notes.symbol(path: string, text: string, name: string): number?
	local n = escape(name)
	local patterns: { string }
	if string.match(path, "%.rs$") then
		patterns = {
			`%f[%w_]fn%s+{n}%f[^%w_]`,
			`%f[%w_]struct%s+{n}%f[^%w_]`,
			`%f[%w_]enum%s+{n}%f[^%w_]`,
			`%f[%w_]trait%s+{n}%f[^%w_]`,
			`%f[%w_]mod%s+{n}%f[^%w_]`,
			`%f[%w_]const%s+{n}%f[^%w_]`,
			`%f[%w_]static%s+{n}%f[^%w_]`,
			`%f[%w_]type%s+{n}%f[^%w_]`,
			`^%s*impl[^\n]-%f[%w_]{n}%f[^%w_]`,
		}
	elseif string.match(path, "%.luau?$") then
		patterns = {
			`%f[%w_]function%s+[%w_%.:]-{n}%s*%(`,
			`%f[%w_]local%s+function%s+{n}%f[^%w_]`,
			`%f[%w_]local%s+{n}%s*[:=]`,
			`%f[%w_]export%s+type%s+{n}%f[^%w_]`,
			`%f[%w_]type%s+{n}%f[^%w_]`,
		}
	else
		return nil
	end
	local number = 0
	for line in string.gmatch(string.gsub(text, "\r\n", "\n") .. "\n", "([^\n]*)\n") do
		number += 1
		local code = string.match(line, "^%s*(.*)$") :: string
		-- A declaration is code, never a comment that mentions the name.
		if not string.match(code, "^//") and not string.match(code, "^%-%-") then
			for _, pattern in patterns do
				if string.find(line, pattern) then
					return number
				end
			end
		end
	end
	return nil
end

-- Whether `anchor` names `path`: the path itself, or a glob matching it; and
-- for `path#Symbol`, the line the symbol is on in `text`.
local function names(anchor: string, path: string, text: string?): (boolean, number?)
	local where, symbol = notes.split(anchor)
	local matches = where == path or scope.glob.match(where, path)
	if not matches then
		return false, nil
	end
	if not symbol then
		return true, nil
	end
	local line = if text then notes.symbol(path, text, symbol) else nil
	return line ~= nil, line
end

-- The notes for `path`, each with the first of its anchors that names it.
-- `text` is the file's contents, for symbols.
function notes.forFile(all: { Note }, path: string, text: string?): { Match }
	local found: { Match } = {}
	for _, note in all do
		for _, anchor in note.anchors do
			local matches, line = names(anchor, path, text)
			if matches then
				table.insert(found, { note = note, anchor = anchor, line = line })
				break
			end
		end
	end
	return found
end

local function anchorIssue(
	anchor: string,
	files: { string },
	present: { [string]: boolean },
	read: (path: string) -> string
): (string?, string?)
	local where, symbol = notes.split(anchor)
	local hit = present[where]
	if not hit then
		for _, path in files do
			if scope.glob.match(where, path) then
				hit = true
				break
			end
		end
	end
	if not hit then
		return "names no file", `anchor {anchor} names no file`
	elseif symbol then
		if not present[where] then
			return "names a symbol in a glob; name one file", `anchor {anchor} names a symbol in a glob; name one file`
		elseif not notes.symbol(where, read(where), symbol) then
			local reason = `{where} declares no {symbol}`
			return reason, `anchor {anchor}: {reason}`
		end
	end
	return nil, nil
end

local function checkOneAnchor(
	anchor: string,
	files: { string },
	present: { [string]: boolean },
	read: (path: string) -> string
): string?
	local _, formatted = anchorIssue(anchor, files, present, read)
	return formatted
end

-- Splits `anchors` into those that resolve against `files` (and `read` for
-- `#Symbol` anchors) and those that do not, pairing each dropped anchor with
-- the reason it did not resolve.
function notes.resolveAnchors(
	anchors: { string },
	files: { string },
	read: (path: string) -> string,
	presentMap: { [string]: boolean }?
): ResolvedAnchors
	local present: { [string]: boolean }
	if presentMap then
		present = presentMap
	else
		present = {}
		for _, path in files do
			present[path] = true
		end
	end
	local kept: { string } = {}
	local dropped: { DroppedAnchor } = {}
	for _, anchor in anchors do
		local reason = anchorIssue(anchor, files, present, read)
		if reason then
			table.insert(dropped, { anchor = anchor, reason = reason })
		else
			table.insert(kept, anchor)
		end
	end
	return { kept = kept, dropped = dropped }
end

-- Every anchor that names nothing in `files`: a path not there, a glob that
-- matches none, a symbol not declared in its file. `read` returns a file's text.
function notes.check(all: { Note }, files: { string }, read: (path: string) -> string): { string }
	local issues: { string } = {}
	local present: { [string]: boolean } = {}
	for _, path in files do
		present[path] = true
	end
	for _, note in all do
		for _, anchor in note.anchors do
			local problem = checkOneAnchor(anchor, files, present, read)
			if problem then
				table.insert(issues, `note {note.id}: {problem}`)
			end
		end
	end
	return issues
end

-- Every decision anchor that names nothing in `files`, naming both the
-- decision and the failing anchor. Returns issues, checked anchors, and
-- anchored decision count.
function notes.checkDecisions(
	decisions: { Decision },
	files: { string },
	read: (path: string) -> string
): ({ string }, number, number)
	local issues: { string } = {}
	local present: { [string]: boolean } = {}
	for _, path in files do
		present[path] = true
	end
	local checked, anchored = 0, 0
	for _, entry in decisions do
		if typeof(entry) == "table" and typeof(entry.anchors) == "table" and #entry.anchors > 0 then
			anchored += 1
			local label = if typeof(entry.decision) == "string" and entry.decision ~= ""
				then entry.decision
				else "(unnamed decision)"
			for _, anchor in entry.anchors do
				checked += 1
				local problem = checkOneAnchor(anchor, files, present, read)
				if problem then
					table.insert(issues, `decision "{label}": {problem}`)
				end
			end
		end
	end
	return issues, checked, anchored
end

-- A lowercase hyphenated file stem from `text`, capped in length, with `fallback`.
function notes.slug(text: string, fallback: string?): string
	local slug = string.gsub(string.lower(text), "[^a-z0-9]+", "-") :: string
	slug = string.gsub(string.gsub(slug, "^%-+", ""), "%-+$", "") :: string
	if #slug > 64 then
		local cut = string.sub(slug, 1, 64)
		local trimmed = string.match(cut, "^(.*)%-[^%-]*$")
		slug = if trimmed and #trimmed >= 16 then trimmed else (string.gsub(cut, "%-+$", "") :: string)
	end
	if slug == "" then
		return fallback or "note"
	end
	return slug
end

-- Picks `<base>.md` in `dir`, or `<base>-2.md`, `<base>-3.md`, ... when that
-- name already exists so an existing note is never overwritten.
function notes.allocate(isFile: (path: string) -> boolean, dir: string, base: string): (string, string)
	local first = `{dir}/{base}.md`
	if not isFile(first) then
		return base, first
	end
	local suffix = 2
	while true do
		local id = `{base}-{suffix}`
		local full = `{dir}/{id}.md`
		if not isFile(full) then
			return id, full
		end
		suffix += 1
	end
end

local function yamlScalar(value: string): string
	if
		string.match(value, "^[%*%?%-%[%]{}&#!|>'\"%%@`,]")
		or string.find(value, " #", 1, true)
		or string.find(value, ": ", 1, true)
		or string.find(value, '"', 1, true)
		or string.find(value, "'", 1, true)
	then
		local escaped = string.gsub(string.gsub(value, "\\", "\\\\"), '"', '\\"')
		return `"{escaped}"`
	end
	return value
end

-- Formats an anchored decision as a note Markdown file with front matter.
function notes.format(entry: WrittenEntry): string
	local lines: { string } = { "---", "anchors:" }
	for _, anchor in entry.anchors do
		table.insert(lines, `  - {yamlScalar(anchor)}`)
	end
	table.insert(lines, `run: {yamlScalar(entry.run)}`)
	table.insert(lines, `brief: {yamlScalar(entry.brief)}`)
	table.insert(lines, "---")
	table.insert(lines, "")
	local heading = string.match(string.gsub(entry.decision, "%s+", " "), "^%s*(.-)%s*$") :: string
	local body = string.match(string.gsub(entry.reason, "\r\n", "\n"), "^%s*(.-)%s*$") :: string
	table.insert(lines, `# {heading}`)
	table.insert(lines, "")
	table.insert(lines, body)
	return table.concat(lines, "\n") .. "\n"
end

-- A note as a session is given it: its id, the anchor that matched, its body.
function notes.render(match: Match): string
	local at = if match.line then ` (line {match.line})` else ""
	return `### {match.note.id}\n\nAnchored to \`{match.anchor}\`{at}.\n\n{match.note.body}\n`
end

return table.freeze(notes)
