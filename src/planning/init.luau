--!strict
-- A target's planning: where its briefs wait and run, and where their records
-- go, inside the target's own checkout. The target declares the layout; what
-- it leaves out is defaulted:
--
--   root      .artifacts
--   briefs    briefs       holding queued/ and active/
--   records   records      `<milestone>/<id>.md`, or `<id>.md` for a brief
--                          with no milestone
--
-- A brief moves from queued/ to active/ when its run starts. A run that
-- integrates its work consumes it: the record, written into records/, holds
-- it verbatim. Any other run returns it to queued/ unchanged, so its id is
-- free for a retry, and keeps its record in the run. Every path here is
-- computed; files move only through the tools a node is given.

local brief = require("@brief")
local schema = require("@schema")

export type Layout = { root: string, briefs: string, records: string }

export type Tools = {
	read isFile: (path: string) -> boolean,
	read isDir: (path: string) -> boolean,
	read makeDir: (path: string) -> (),
	read readFile: (path: string) -> string,
	read writeFile: (path: string, contents: string) -> (),
	read removeFile: (path: string) -> (),
	read rename: (from: string, to: string) -> (),
}

local planning = {}

function planning.layout(target: schema.Target): Layout
	local declared: schema.Planning = target.planning or {}
	return {
		root = declared.root or ".artifacts",
		briefs = declared.briefs or "briefs",
		records = declared.records or "records",
	}
end

local function slashes(path: string): string
	return (string.gsub(path, "\\", "/"))
end

-- Where briefs wait to run and where they run, in a checkout.
function planning.briefs(checkout: string, layout: Layout): { queued: string, active: string }
	local dir = `{slashes(checkout)}/{layout.root}/{layout.briefs}`
	return { queued = `{dir}/queued`, active = `{dir}/active` }
end

-- Where a brief's record goes: grouped by its milestone when it has one.
function planning.record(checkout: string, layout: Layout, b: brief.Brief): string
	local dir = `{slashes(checkout)}/{layout.root}/{layout.records}`
	if b.milestone then
		dir ..= `/{b.milestone}`
	end
	return `{dir}/{b.id}.md`
end

local function makeDirs(tools: Tools, path: string)
	local built = ""
	for part in string.gmatch(path, "[^/]+") do
		built = if built == "" then (if string.match(path, "^/") then "/" .. part else part) else `{built}/{part}`
		if not tools.isDir(built) then
			tools.makeDir(built)
		end
	end
end

-- Moves a brief from queued/ to active/, where its run works from it. A
-- brief already in active/ is a run resumed, and stays. Returns its path in
-- active/, or nil and why.
function planning.start(tools: Tools, checkout: string, layout: Layout, id: string): (string?, string?)
	local dirs = planning.briefs(checkout, layout)
	local queued, active = `{dirs.queued}/{id}.md`, `{dirs.active}/{id}.md`
	if tools.isFile(active) then
		return active, nil
	end
	if not tools.isFile(queued) then
		return nil, `{id} is in neither {dirs.queued} nor {dirs.active}`
	end
	makeDirs(tools, dirs.active)
	tools.rename(queued, active)
	return active, nil
end

-- Claims a queued brief for a new run: moves it from queued/ to active/ in
-- one rename, and nothing else, so of two runs started from one brief at
-- once, one rename wins and the other is refused. A brief already in active/
-- belongs to another run. Returns its path in active/, or nil and why.
function planning.claim(tools: Tools, checkout: string, layout: Layout, id: string): (string?, string?)
	local dirs = planning.briefs(checkout, layout)
	local queued, active = `{dirs.queued}/{id}.md`, `{dirs.active}/{id}.md`
	if tools.isFile(active) then
		return nil, `{id} is in {dirs.active} already, so another run has it`
	end
	makeDirs(tools, dirs.active)
	local moved = pcall(tools.rename, queued, active)
	if not moved or tools.isFile(queued) then
		return nil, `{id} was not in {dirs.queued} to claim: another run took it`
	end
	return active, nil
end

-- Moves a brief from active/ back to queued/, unchanged, for a run that ended
-- without integrating its work: as a job queue returns a failed job, the
-- brief waits where a retry finds it. Returns its path in queued/, or nil and
-- why; when the same id was queued again meanwhile, both are left as they are.
function planning.release(tools: Tools, checkout: string, layout: Layout, id: string): (string?, string?)
	local dirs = planning.briefs(checkout, layout)
	local queued, active = `{dirs.queued}/{id}.md`, `{dirs.active}/{id}.md`
	if not tools.isFile(active) then
		return nil, `{id} is not in {dirs.active}`
	end
	if tools.isFile(queued) then
		return nil, `{id} is queued again already, at {queued}, so the one in active/ stays`
	end
	makeDirs(tools, dirs.queued)
	tools.rename(active, queued)
	return queued, nil
end

-- Writes a brief's record, and takes the brief out of active/: the record
-- holds it now.
function planning.finish(tools: Tools, checkout: string, layout: Layout, b: brief.Brief, record: string): string
	local path = planning.record(checkout, layout, b)
	makeDirs(tools, string.match(path, "^(.*)/[^/]+$") :: string)
	tools.writeFile(path, record)
	local active = `{planning.briefs(checkout, layout).active}/{b.id}.md`
	if tools.isFile(active) then
		tools.removeFile(active)
	end
	return path
end

return table.freeze(planning)
