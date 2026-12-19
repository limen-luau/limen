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
-- is anchored to, and an anchor that names nothing fails `jig notes check`.
-- Pure Luau: files are read through what the caller passes.

local schema = require("@schema")
local scope = require("@scope")

export type Note = {
	-- The note's file name, without `.md`.
	id: string,
	anchors: { string },
	-- The note without its front matter.
	body: string,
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
	return { id = id, anchors = anchors, body = string.match(body :: string, "^%s*(.-)%s*$") :: string }, {}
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

-- Where a target's notes are, in its checkout: its planning's `notes`, else
-- `notes` inside its planning root.
function notes.dir(checkout: string, target: schema.Target): string
	local planning: schema.Planning = target.planning or {}
	local root = planning.root or ".artifacts"
	return `{(string.gsub(checkout, "\\", "/"))}/{root}/{planning.notes or "notes"}`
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
				table.insert(issues, `note {note.id}: anchor {anchor} names no file`)
			elseif symbol then
				if not present[where] then
					table.insert(issues, `note {note.id}: anchor {anchor} names a symbol in a glob; name one file`)
				elseif not notes.symbol(where, read(where), symbol) then
					table.insert(issues, `note {note.id}: anchor {anchor}: {where} declares no {symbol}`)
				end
			end
		end
	end
	return issues
end

-- A note as a session is given it: its id, the anchor that matched, its body.
function notes.render(match: Match): string
	local at = if match.line then ` (line {match.line})` else ""
	return `### {match.note.id}\n\nAnchored to \`{match.anchor}\`{at}.\n\n{match.note.body}\n`
end

return table.freeze(notes)
