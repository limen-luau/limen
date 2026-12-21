--!strict
-- Matches `/`-separated paths against the globs the schema allows: `**` as a
-- whole segment for any number of segments, `*` for any run of characters
-- inside one segment, `?` for one character inside one segment, and anything
-- else literally. Written by hand rather than translated into a Luau pattern,
-- because patterns have no alternation to express `**`.

export type Glob = {
	source: string,
	segments: { string },
}

local glob = {}

local function split(path: string): { string }
	local segments = {}
	for segment in string.gmatch(path, "[^/]+") do
		table.insert(segments, segment)
	end
	return segments
end

-- One segment against one segment's pattern. A `*` remembers where it started,
-- so a later mismatch retries with the `*` taking one more character.
local function segmentMatches(pattern: string, text: string): boolean
	local p, t = 1, 1
	local star, resume = 0, 0
	while t <= #text do
		local c = string.sub(pattern, p, p)
		if c == "*" then
			star, resume = p, t
			p += 1
		elseif p <= #pattern and (c == "?" or c == string.sub(text, t, t)) then
			p += 1
			t += 1
		elseif star > 0 then
			resume += 1
			p, t = star + 1, resume
		else
			return false
		end
	end
	while string.sub(pattern, p, p) == "*" do
		p += 1
	end
	return p > #pattern
end

local function segmentsMatch(pattern: { string }, i: number, path: { string }, j: number): boolean
	if i > #pattern then
		return j > #path
	end
	if pattern[i] == "**" then
		for k = j, #path + 1 do
			if segmentsMatch(pattern, i + 1, path, k) then
				return true
			end
		end
		return false
	end
	if j > #path or not segmentMatches(pattern[i], path[j]) then
		return false
	end
	return segmentsMatch(pattern, i + 1, path, j + 1)
end

function glob.compile(source: string): Glob
	return { source = source, segments = split(source) }
end

-- Compiles each glob in `sources` once for repeated matching.
function glob.compileAll(sources: { string }): { Glob }
	local out: { Glob } = {}
	for _, source in sources do
		table.insert(out, glob.compile(source))
	end
	return out
end

function glob.matches(compiled: Glob, path: string): boolean
	return segmentsMatch(compiled.segments, 1, split(path), 1)
end

-- Whether `path` matches any compiled glob in `patterns`.
function glob.matchesAny(patterns: { Glob }, path: string): boolean
	for _, pattern in patterns do
		if glob.matches(pattern, path) then
			return true
		end
	end
	return false
end

-- Whether `path` matches the glob written as `source`.
function glob.match(source: string, path: string): boolean
	return glob.matches(glob.compile(source), path)
end

-- Whether `source`'s literal leading path (segments before its first wildcard)
-- reaches into `output`: for a folder ending in `/`, into or below it with at
-- least one segment beneath; for a file, naming it literally with no wildcards.
function glob.reaches(source: string, output: string): boolean
	local target = split(output)
	if #target == 0 then
		return false
	end
	local segments = glob.compile(source).segments
	local literal = 0
	for _, segment in segments do
		if string.find(segment, "[*?]") then
			break
		end
		literal += 1
	end
	if literal < #target then
		return false
	end
	for i = 1, #target do
		if segments[i] ~= target[i] then
			return false
		end
	end
	if string.sub(output, -1) == "/" then
		return #segments > #target
	end
	return #segments == #target
end

return table.freeze(glob)
