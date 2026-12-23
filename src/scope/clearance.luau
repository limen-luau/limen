--!strict
-- What a handoff may carry to its receiver: no path the receiver is forbidden,
-- no term of its forbidden vocabulary, and no run of words copied verbatim
-- from anything its sender saw that the receiver may not read. Information
-- flow control by checking, between a sender that saw more and a receiver
-- that may hold less: the label is where each text came from, and a copy
-- carries its source's label. Pure Luau.

local glob = require("./glob")

-- Words in a row that make a copy, not a paraphrase.
local RUN = 8

export type Receiver = {
	-- The receiver's forbidden path globs in the target.
	paths: { string },
	vocabulary: { string },
}

-- One text the sender saw and the receiver may not read, and where it is
-- from, as a finding names it.
export type Source = { where: string, text: string }

-- Inputs recorded by a sender node, as stored in a gate snapshot.
export type Seen = { dir: string, files: { string } }

export type Finding = { kind: "path" | "term" | "copied", what: string, where: string? }

local clearance = {}

clearance.RUN = RUN

-- The copy rule in plain words, derived from RUN so packets cannot drift.
function clearance.copyRule(run: number?): string
	local count = run or clearance.RUN
	local unit = if count == 1 then "word" else "words"
	return `Copy no run of {count} {unit} in a row from what the receiver may not hold, such as the diff or the brief; restate facts in your own words.`
end

-- Every string in a handoff, at any depth.
function clearance.strings(value: unknown, out: { string }?): { string }
	local found = out or {}
	if typeof(value) == "string" then
		table.insert(found, value :: string)
	elseif typeof(value) == "table" then
		for _, item in value :: { [any]: unknown } do
			clearance.strings(item, found)
		end
	end
	return found
end

-- Lowercase words, letters and digits only.
function clearance.words(text: string): { string }
	local words = {}
	for word in string.gmatch(string.lower(text), "[%w']+") do
		table.insert(words, word)
	end
	return words
end

-- Every run of RUN words in `words`, as one string each.
local function runs(words: { string }): { [string]: boolean }
	local set: { [string]: boolean } = {}
	for index = 1, #words - RUN + 1 do
		set[table.concat(words, " ", index, index + RUN - 1)] = true
	end
	return set
end

-- Each file's part of a unified diff, by the path it changes.
function clearance.diffFiles(diff: string): { { path: string, text: string } }
	local out = {}
	local text = "\n" .. string.gsub(diff, "\r\n", "\n")
	local at = 1
	while true do
		local start, finish, path = string.find(text, "\ndiff %-%-git a/.- b/([^\n]+)\n", at)
		if not start or not finish then
			break
		end
		local nextStart = string.find(text, "\ndiff --git ", finish, true) or (#text + 1)
		table.insert(out, { path = path :: string, text = string.sub(text, finish + 1, nextStart - 1) })
		at = nextStart
	end
	return out
end

-- Everything a sender saw that its receiver may not read, by where it came
-- from. When `seen` is absent, every tracked file outside `reads` is a source.
function clearance.sources(
	seen: Seen?,
	receiverInputs: { string }?,
	reads: { [string]: boolean },
	files: { string },
	worktreeDir: string,
	readFile: (string) -> string
): { Source }
	local sources: { Source } = {}
	if not seen then
		for _, path in files do
			if not reads[path] then
				table.insert(sources, { where = path, text = readFile(`{worktreeDir}/{path}`) })
			end
		end
		return sources
	end
	local own: { [string]: boolean } = {}
	for _, input in receiverInputs or {} do
		own[input] = true
	end
	for _, path in seen.files do
		local text = readFile(`{seen.dir}/{path}`)
		if path == "brief.md" then
			if not own.brief then
				table.insert(sources, { where = "the brief", text = text })
			end
		elseif path == "diff.patch" then
			for _, part in clearance.diffFiles(text) do
				if not reads[part.path] then
					table.insert(sources, { where = `the diff of {part.path}`, text = part.text })
				end
			end
		elseif string.sub(path, 1, 12) == "transcripts/" then
			if not own.transcripts then
				table.insert(sources, { where = `the transcript {string.sub(path, 13)}`, text = text })
			end
		elseif string.sub(path, 1, 6) == "files/" and not reads[string.sub(path, 7)] then
			table.insert(sources, { where = string.sub(path, 7), text = text })
		end
	end
	return sources
end

-- Strips code anchors from change-facts decisions before checking or
-- delivering a handoff to its receiver: anchors belong in notes and never
-- reach the receiver.
function clearance.forReceiver(value: unknown): unknown
	if typeof(value) ~= "table" then
		return value
	end
	local tbl = value :: { [any]: unknown }
	if typeof(tbl.decisions) ~= "table" then
		return value
	end
	local hasAnchors = false
	for _, item in tbl.decisions :: { unknown } do
		if typeof(item) == "table" and (item :: { [any]: unknown }).anchors ~= nil then
			hasAnchors = true
			break
		end
	end
	if not hasAnchors then
		return value
	end
	local copy = table.clone(tbl)
	local stripped: { unknown } = {}
	for index, item in tbl.decisions :: { unknown } do
		if typeof(item) == "table" and (item :: { [any]: unknown }).anchors ~= nil then
			local entry = table.clone(item :: { [any]: unknown })
			entry.anchors = nil
			stripped[index] = entry
		else
			stripped[index] = item
		end
	end
	copy.decisions = stripped
	return copy
end

-- What in `handoff` the receiver may not hold. `sources` is every text the
-- sender saw that the receiver may not read.
function clearance.check(handoff: unknown, receiver: Receiver, sources: { Source }): { Finding }
	local found: { Finding } = {}
	local texts = clearance.strings(clearance.forReceiver(handoff))
	local joined = table.concat(texts, "\n")
	local lower = string.lower(joined)

	-- Paths: every word that looks like one, against the forbidden globs.
	local seen: { [string]: boolean } = {}
	for word in string.gmatch(joined, "[%w%._%-/]+") do
		local path = string.gsub(string.gsub(word, "^%.?/", ""), "[%.,:;]+$", "") :: string
		if string.find(path, "/", 1, true) and not seen[path] then
			seen[path] = true
			for _, pattern in receiver.paths do
				-- A directory named alone, as `host/`, is forbidden when its files are.
				local probe = if string.sub(path, -1) == "/" then path .. "x" else path
				if glob.match(pattern, probe) or glob.match(pattern, path .. "/x") then
					table.insert(found, { kind = "path", what = path, where = pattern } :: Finding)
					break
				end
			end
		end
	end

	for _, term in receiver.vocabulary do
		if string.find(lower, string.lower(term), 1, true) then
			table.insert(found, { kind = "term", what = term } :: Finding)
		end
	end

	-- Copies: a run of RUN words of the handoff found in a source.
	local handed = runs(clearance.words(joined))
	if next(handed) ~= nil then
		for _, source in sources do
			local words = clearance.words(source.text)
			for index = 1, #words - RUN + 1 do
				local run = table.concat(words, " ", index, index + RUN - 1)
				if handed[run] then
					table.insert(found, { kind = "copied", what = run, where = source.where } :: Finding)
					break
				end
			end
		end
	end
	return found
end

return table.freeze(clearance)
