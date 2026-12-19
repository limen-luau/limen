--!strict
-- Two runs' records set side by side: every difference between their
-- record.json files, once what any two runs differ in is set aside (run ids,
-- dates, commit and packet hashes, and where each fixture lies), each sorted
-- by what it is. A difference of no known kind is "other".
--
--   launcher      which launcher started the clients, if any
--   spend         what the clients spent
--   transcripts   what only a client's transcript holds: its answer, its
--                 sessions, the tools it said it had, and what auditing
--                 them found
--   authored      what a client wrote: a handoff's text, a commit message,
--                 how many files it changed
--   attempts      how many attempts a node took, and the packets they added
--
-- `shape` is what must not differ between two runs of one workflow on one
-- brief, whoever works it: the nodes visited, in order, each gate's result,
-- and each answer.

local runtime = require("@runtime")

local compare = {}

export type Difference = { path: string, kind: string, a: string, b: string }

local function escape(text: string): string
	return (string.gsub(text, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
end

-- `text` with what differs between any two runs replaced by fixed words.
local function normalize(text: string, swaps: { { string } }): string
	for _, swap in swaps do
		text = string.gsub(text, escape(swap[1]), function()
			return swap[2]
		end)
	end
	-- A short or full commit hash can be all digits, so a whole word of exactly
	-- 7 or 40 hex characters counts as one too.
	text = string.gsub(text, "%f[%w]%x%x%x%x%x%x%x+%f[%W]", function(hex: string): string
		local mixed = string.find(hex, "%d") and string.find(hex, "%a")
		return if mixed or #hex == 7 or #hex == 40 then "<hex>" else hex
	end)
	text = string.gsub(text, "%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ", "<time>")
	text = string.gsub(text, "%d%d%d%d%-%d%d%-%d%d", "<date>")
	return text
end

local function kindOf(path: string, a: any, b: any): string
	if string.match(path, "^run%.harness") then
		return "launcher"
	elseif string.match(path, "^clients") then
		if string.match(path, "%.launcher$") then
			return "launcher"
		elseif string.match(path, "%.spent$") or string.match(path, "%.turns$") then
			return "spend"
		end
		return "transcripts"
	elseif string.match(path, "^outcome%.cost") or string.match(path, "%.cost$") then
		return "spend"
	elseif string.match(path, "^claims") or string.match(path, "^tooled") then
		return "transcripts"
	end
	-- What the paths gate found in a transcript, or that there was none.
	for _, text in { tostring(a), tostring(b) } do
		if string.find(text, "tool call(s), none reaching a path", 1, true) or string.find(text, "no client reported its calls", 1, true) then
			return "transcripts"
		end
	end
	if string.match(path, "^packets%.") or string.match(path, "^nodes%.%d+%.attempts$") then
		return "attempts"
	end
	local both = `{tostring(a)}\n{tostring(b)}`
	if string.match(path, "^found%.") and string.find(both, "took %d+ attempts") then
		return "attempts"
	end
	if string.match(path, "%.summary$") and string.find(tostring(a), "after %d+ failed") ~= string.find(tostring(b), "after %d+ failed") then
		return "attempts"
	end
	if string.match(path, "^handoffs%.%d+%.value") or string.match(path, "^work%.commits%.%d+%.subject$") then
		return "authored"
	end
	-- A summary that lists commits by their messages, or counts what a client changed.
	if string.match(path, "%.summary$") then
		local function shaped(text: string): string
			return (string.gsub(string.gsub(text, "<hex> [^;]*", "<commit>"), "%d+ changed file", "<n> changed file"))
		end
		if shaped(tostring(a)) == shaped(tostring(b)) then
			return "authored"
		end
	end
	return "other"
end

-- What two runs of one workflow on one brief share whoever works them: each
-- node visited, in order, with its status; each gate's result; each answer.
function compare.shape(dir: string): string
	local data = runtime.jsonDecode(runtime.readFile(`{dir}/record.json`)) :: any
	local lines = {}
	for _, node in data.nodes do
		table.insert(lines, `{node.id} {node.status}{if node.asCheck then ", as a check" else ""}`)
	end
	for _, gate in data.gates do
		table.insert(lines, `gate {gate.id} {gate.result}`)
	end
	for _, answer in data.answers do
		table.insert(lines, `answer {answer.node} {answer.option} {answer.how}`)
	end
	table.insert(lines, `integration {data.integration.strategy}`)
	return table.concat(lines, "\n")
end

local function walk(a: any, b: any, path: string, out: { Difference })
	if typeof(a) == "table" and typeof(b) == "table" then
		local keys: { [string]: boolean } = {}
		for key in a do
			keys[tostring(key)] = true
		end
		for key in b do
			keys[tostring(key)] = true
		end
		local sorted = {}
		for key in keys do
			table.insert(sorted, key)
		end
		table.sort(sorted)
		for _, key in sorted do
			local index = tonumber(key)
			local left = if index then a[index] else a[key]
			local right = if index then b[index] else b[key]
			walk(left, right, if path == "" then key else `{path}.{key}`, out)
		end
	elseif a ~= b then
		table.insert(out, {
			path = path,
			kind = kindOf(path, a, b),
			a = if typeof(a) == "table" then runtime.jsonEncode(a) else tostring(a),
			b = if typeof(b) == "table" then runtime.jsonEncode(b) else tostring(b),
		})
	end
end

-- Every difference between two run directories' record.json, sorted by kind.
-- `bases` are each run's fixture directory, set aside like run ids.
function compare.records(aDir: string, bDir: string, aBase: string, bBase: string): { Difference }
	local function load(dir: string, base: string): any
		local text = runtime.readFile(`{dir}/record.json`)
		local data = runtime.jsonDecode(text) :: any
		local swaps = {
			{ base, "<base>" },
			{ (string.gsub(base, "/", "\\\\")), "<base>" },
			{ data.run.id, "<run>" },
		}
		return runtime.jsonDecode(normalize(text, swaps))
	end
	local out: { Difference } = {}
	walk(load(aDir, aBase), load(bDir, bBase), "", out)
	return out
end

-- The differences of kinds other than `allowed`.
function compare.unexpected(differences: { Difference }, allowed: { string }): { Difference }
	local out = {}
	for _, difference in differences do
		if not table.find(allowed, difference.kind) then
			table.insert(out, difference)
		end
	end
	return out
end

-- One line per difference.
function compare.describe(differences: { Difference }): string
	local lines = {}
	for _, difference in differences do
		table.insert(lines, `{difference.kind}: {difference.path}: {string.sub(difference.a, 1, 80)} | {string.sub(difference.b, 1, 80)}`)
	end
	return table.concat(lines, "\n")
end

return table.freeze(compare)
