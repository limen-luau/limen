--!strict
-- What an attempt leaves is the run's record, and nothing later rewrites it.
-- On fixture runs worked by fixture launchers:
--
-- - a node visited twice numbers its second visit's attempts after the
--   first's, and every file of the first visit's attempts, in the run
--   directory and the temp tree, is byte for byte unchanged after the second,
--   and a file already where an attempt would write is refused, not replaced;
-- - a run made before attempts were numbered across visits, whose two visits
--   each wrote attempt 1, continues past the highest attempt it recorded;
-- - an agent node whose attempts run out on a failing check, and so leaves by
--   that check's onFail, is printed and recorded as failed, saying where.
--
-- Run from tests/run, on Lune: a launcher's client must be stoppable.

local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

-- Every file under `root`, by its path below it.
local function files(root: string): { [string]: string }
	local out: { [string]: string } = {}
	local function walk(dir: string, prefix: string)
		for _, name in runtime.listDir(dir) do
			local path = `{dir}/{name}`
			if runtime.isDir(path) then
				walk(path, `{prefix}{name}/`)
			elseif runtime.isFile(path) then
				out[`{prefix}{name}`] = runtime.readFile(path)
			end
		end
	end
	if runtime.isDir(root) then
		walk(root, "")
	end
	return out
end

-- Every file an attempt of the run wrote: its packets, sessions and inputs
-- in the run directory, and its folders in the temp tree.
local function attemptFiles(dir: string): { [string]: string }
	local out: { [string]: string } = {}
	for _, kind in { "packets", "sessions", "inputs" } do
		for path, text in files(`{dir}/{kind}`) do
			out[`{kind}/{path}`] = text
		end
	end
	for path, text in files(`{runtime.tempDir()}/limen/{workflow.read(dir).run.id}`) do
		out[`temp/{path}`] = text
	end
	return out
end

-- The files of `before` that are gone or differ in `after`.
local function changed(before: { [string]: string }, after: { [string]: string }): { string }
	local out = {}
	for path, text in before do
		if after[path] ~= text then
			table.insert(out, path)
		end
	end
	table.sort(out)
	return out
end

local function count(map: { [string]: any }): number
	local n = 0
	for _ in map do
		n += 1
	end
	return n
end

-- A node visited twice numbers its attempts after the first visit's, and
-- leaves every file of the first unchanged; the first, failed on its check,
-- says so.
local function twice(report: Report)
	local f, file, child = runs.setup()
	local started = child({ file, "--input", `brief={f.brief}`, "--launcher", "priced" })
	local dir = runs.only(f)
	local firstVisit = runs.implements(dir)[1]
	local said = string.match(started.stdout, "\n(%a+  implement %(agent[^\n]*)") or "no line for implement"
	report(
		firstVisit ~= nil
			and firstVisit.status == "failed"
			and string.find(firstVisit.summary, "so on to review", 1, true) ~= nil
			and string.find(said, "failed  implement (agent", 1, true) == 1
			and string.find(said, "so on to review", 1, true) ~= nil,
		"an agent node whose attempts ran out on a failing check is printed and recorded as failed, saying the run goes on to review",
		`{said}; recorded {if firstVisit then firstVisit.status else "nothing"}`
	)
	local before = attemptFiles(dir)
	child({ "--resume", dir, "--answer", "revise", "--launcher", "scripted" })
	local second = runs.implements(dir)[2]
	local after = attemptFiles(dir)
	report(
		second ~= nil
			and second.attempts == 2
			and second.first == 2
			and after["packets/implement-2.md"] ~= nil
			and after["sessions/implement-2-1.txt"] ~= nil,
		"answered revise, the second visit numbers its attempt 2, after the first visit's, with packet and transcript of its own",
		if second then `attempts {tostring(second.attempts)}, first {tostring(second.first)}: {second.summary}` else "no second visit"
	)
	local moved = changed(before, after)
	report(
		count(before) > 0 and #moved == 0,
		"every file the first visit's attempt wrote, in the run directory and the temp tree, is byte for byte unchanged after the second",
		`{count(before)} file(s) before; changed or gone: {if #moved > 0 then table.concat(moved, ", ") else "none"}`
	)
	runs.cleanup(f, dir)
end

-- Rewrites the second visit of a run as a run from before attempts were
-- numbered across visits wrote it: as attempt 1, over the first visit's files.
local function asBefore(dir: string)
	local function renumber(text: string): string
		return (string.gsub(text, "implement%-2", "implement-1"))
	end
	local temp = `{runtime.tempDir()}/limen/{workflow.read(dir).run.id}`
	for _, folder in { `{dir}/packets`, `{dir}/sessions`, `{dir}/inputs`, temp } do
		for path, text in files(folder) do
			if string.find(path, "implement-2", 1, true) then
				local target = `{folder}/{renumber(path)}`
				workspace.makeDirs(runtime :: any, string.match(target, "^(.*)/[^/]+$") :: string)
				runtime.writeFile(target, text)
				runtime.removeFile(`{folder}/{path}`)
			end
		end
	end
	local latest = ""
	for _, name in runtime.listDir(`{dir}/nodes`) do
		if string.find(name, "implement", 1, true) then
			latest = name
		end
	end
	local record = runtime.jsonDecode(runtime.readFile(`{dir}/nodes/{latest}`)) :: any
	record.attempts, record.first = 1, nil
	for _, check in record.checks or {} do
		check.attempt = 1
	end
	for _, list in { record.details.packets or {}, record.details.sessions or {} } do
		for _, item in list do
			item.attempt = 1
			if item.transcript then
				item.transcript = renumber(item.transcript)
			end
		end
	end
	runtime.writeFile(`{dir}/nodes/{latest}`, runtime.jsonEncode(record))
	local state = runtime.jsonDecode(runtime.readFile(`{dir}/state.json`)) :: any
	for _, session in state.state.sessions or {} do
		if session.node == "implement" and session.attempt == 2 then
			session.attempt = 1
			session.transcript = renumber(session.transcript)
		end
	end
	runtime.writeFile(`{dir}/state.json`, runtime.jsonEncode(state))
end

-- A run whose two visits each wrote attempt 1, resumed, continues past it.
local function old(report: Report)
	local f, file, child = runs.setup()
	child({ file, "--input", `brief={f.brief}`, "--launcher", "priced" })
	local dir = runs.only(f)
	child({ "--resume", dir, "--answer", "revise", "--launcher", "priced" })
	asBefore(dir)
	local visits = runs.implements(dir)
	local before = attemptFiles(dir)
	report(
		#visits == 2 and visits[1].attempts == 1 and visits[2].attempts == 1 and before["packets/implement-1.md"] ~= nil and before["packets/implement-2.md"] == nil,
		"a run made under the old numbering waits at review, both its implement visits recorded as attempt 1",
		`{#visits} visit(s), attempts {if visits[1] then tostring(visits[1].attempts) else "-"} and {if visits[2] then tostring(visits[2].attempts) else "-"}`
	)
	child({ "--resume", dir, "--answer", "revise", "--launcher", "scripted" })
	local third = runs.implements(dir)[3]
	local after = attemptFiles(dir)
	local moved = changed(before, after)
	report(
		third ~= nil and third.attempts == 2 and third.first == 2 and after["packets/implement-2.md"] ~= nil and #moved == 0,
		"resumed, it continues past the highest attempt it recorded, and its files, as they were, stay unchanged",
		`{if third then `attempts {tostring(third.attempts)}, first {tostring(third.first)}` else "no third visit"}; changed or gone: {if #moved > 0 then table.concat(moved, ", ") else "none"}`
	)
	runs.cleanup(f, dir)
end

-- A file in the way of an attempt is refused, named, and left as it was.
local function planted(report: Report)
	local f, file, child = runs.setup()
	child({ file, "--input", `brief={f.brief}`, "--launcher", "priced" })
	local dir = runs.only(f)
	runtime.writeFile(`{dir}/packets/implement-2.md`, "planted\n")
	child({ "--resume", dir, "--answer", "revise", "--launcher", "scripted" })
	local second = runs.implements(dir)[2]
	report(
		second ~= nil
			and second.status == "failed"
			and string.find(second.summary, "packets/implement-2.md already exists", 1, true) ~= nil
			and runtime.readFile(`{dir}/packets/implement-2.md`) == "planted\n",
		"a file already where an attempt would write is refused, naming it, and left as it was",
		if second then `{second.status}: {second.summary}` else "no second visit"
	)
	runs.cleanup(f, dir)
end

return function(report: Report)
	if runtime.lacks.spawn then
		runtime.print(`skip  attempts numbered across visits: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end
	twice(report)
	old(report)
	planted(report)
end
