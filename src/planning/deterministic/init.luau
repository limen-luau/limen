--!strict
-- The deterministic nodes that open and close a run in a target's planning:
-- code over the run's state and the tools the runner hands it, reaching no
-- harness.
--
--   brief    reads the brief the run's input names, from the target's
--            queued/ or active/, and moves it to active/; pins the person's
--            layer the target's pack is composed with, or "none"
--   record   builds the run's record from its directory into record.json
--            there and renders it through the template the target's pack
--            names; for a run that integrated its work, writes that where
--            the target keeps records and takes the brief out of active/,
--            and for any other, writes it into the run directory and
--            returns the brief to queued/ unchanged

local brief = require("@brief")
local notes = require("@notes")
local planning = require("@planning")
local record = require("@planning/record")
local schema = require("@schema")
local scope = require("@scope")
local view = require("@workflow/view")
local workflow = require("@workflow/types")
local workspace = require("@workspace")

type Ctx = workflow.DeterministicContext
type Result = workflow.Result

local nodes = {}

-- The template a record is rendered with when the target names none.
nodes.TEMPLATE = "record"

local function join(dir: string, path: string): string
	if string.match(path, "^%a:") or string.match(path, "^/") then
		return path
	end
	return `{dir}/{path}`
end

local function fail(summary: string, details: { [string]: unknown }?): Result
	return { ok = false, summary = summary, details = details }
end

local function lower(path: string): string
	return string.lower(workspace.normalize(path))
end

-- The target a brief names, its checkout and its planning layout.
local function placeOf(ctx: Ctx, file: string, expectedId: string?): (schema.Target?, string, planning.Layout?)
	local target, issues = schema.load.target(file)
	if not target then
		return nil, `target {expectedId or file}: {table.concat(issues, "; ")}`, nil
	end
	if expectedId and target.id ~= expectedId then
		return nil, `{file} is for target {target.id}, not {expectedId} as the brief names`, nil
	end
	return target, workspace.normalize(join(ctx.run.root, target.path)), planning.layout(target)
end

-- The brief the run's input `brief` names, read, checked and moved from its
-- target's queued/ to active/. A brief anywhere else is refused: a run works
-- from the target's own planning, so its record lands beside it. So is one
-- whose id already has a record, since an id names one unit of work, and one
-- for a target whose integration is not built.
function nodes.brief(ctx: Ctx): Result
	local path = ctx.inputs.brief
	if typeof(path) ~= "string" or not ctx.tools.isFile(path) then
		return fail(`no brief at {tostring(path)}`)
	end
	local text = ctx.tools.readFile(path)
	local parsed, issues = brief.parse(text)
	if not parsed then
		return fail(`the brief is malformed: {table.concat(issues, "; ")}`, { issues = issues })
	end
	local targetFile = schema.locate.target(ctx.run.root, parsed.target, path)
	local target, checkout, layout = placeOf(ctx, targetFile, parsed.target)
	if not target or not layout then
		return fail(checkout)
	end
	if target.integrate == "pull-request" then
		return fail(`{target.id} integrates by pull request, which is not built: publishing is an outward action, behind a human node, and the user's to allow`)
	end
	local dirs = planning.briefs(checkout, layout)
	local here = lower(path)
	if here ~= lower(`{dirs.queued}/{parsed.id}.md`) and here ~= lower(`{dirs.active}/{parsed.id}.md`) then
		return fail(`{path} is not {parsed.id}.md in {target.id}'s queued/ or active/ briefs, {dirs.queued}`)
	end
	local recorded = planning.findRecord(ctx.tools, checkout, layout, parsed.id)
	if recorded then
		return fail(`{parsed.id} has a record already, at {recorded}: a brief's id names one unit of work, so give this one its own`)
	end
	-- A run named for the queued brief claims it; one named for the active
	-- brief works from it where it is.
	local claim = if here == lower(`{dirs.queued}/{parsed.id}.md`) then planning.claim else planning.start
	local active, problem = claim(ctx.tools, checkout, layout, parsed.id)
	if not active then
		return fail(problem :: string)
	end
	-- What the session is told: the brief without its front matter.
	local body = string.gsub(string.gsub(text, "\r\n", "\n"), "^%-%-%-\n.-\n%-%-%-\n", "") :: string
	local state = table.clone(parsed) :: any
	state.path = active
	state.task = string.match(body, "^%s*(.-)%s*$")
	ctx.state.brief = state
	-- Whether the run's pack was composed with a person's layer, and which.
	local loaded = scope.packFor(target, nil, { root = ctx.run.root, targetFile = targetFile })
	local person = if loaded and loaded.person then `{loaded.person.id}@{loaded.person.version}` else "none"
	return {
		ok = true,
		summary = `{parsed.id} for {target.id}, as {parsed.role} from {parsed.base}, now in active/`,
		pins = { brief = parsed.id, target = target.id, targetFile = targetFile, person = person },
	}
end

-- The template the target names, from its composed pack.
local function templateOf(ctx: Ctx, target: schema.Target, targetFile: string): (string?, string?)
	local loaded, issues = scope.packFor(target, nil, { root = ctx.run.root, targetFile = targetFile })
	if not loaded then
		return nil, `pack for {target.id}: {table.concat(issues, "; ")}`
	end
	local name = target.record or nodes.TEMPLATE
	local file = loaded.templates[name]
	if not file then
		return nil, `no layer of {loaded.pack.id} has a template called {name}`
	end
	return ctx.tools.readFile(file), nil
end

-- The commit SHA that holds the run's integrated tree, if recorded.
local function integratedHead(pins: { [string]: any }): string?
	local done = pins.integrated
	if typeof(done) == "table" then
		if typeof(done.to) == "string" and done.to ~= "" then
			return done.to
		end
		if typeof(done.head) == "string" and done.head ~= "" then
			return done.head
		end
	end
	if typeof(pins.commits) == "table" and #pins.commits > 0 then
		local last = pins.commits[#pins.commits]
		if typeof(last) == "table" and typeof(last.sha) == "string" and last.sha ~= "" then
			return last.sha
		end
	end
	return nil
end

-- Every tracked path in commit `rev` of `checkout`, read from git's object store.
local function treeFiles(tools: workflow.Tools, checkout: string, rev: string): ({ string }?, string?)
	local listed = tools.run("git", { "-c", "core.longpaths=true", "-C", checkout, "ls-tree", "-r", "-z", "--name-only", rev })
	if not listed.ok then
		local detail = string.gsub(listed.stderr .. listed.stdout, "%s+$", "")
		return nil, `could not read integrated tree {rev}{if detail ~= "" then `: {detail}` else ""}`
	end
	local files: { string } = {}
	for _, path in string.split(listed.stdout, "\0") do
		if path ~= "" then
			table.insert(files, path)
		end
	end
	return files, nil
end

-- Collects every anchored decision from the run's recorded handoffs, in sorted
-- sender order. Decisions without anchors stay in the handoff only.
local function anchoredDecisions(handoffs: { [string]: unknown }): { { decision: string, reason: string, anchors: { string } } }
	local senders: { string } = {}
	for sender in handoffs do
		table.insert(senders, sender)
	end
	table.sort(senders)
	local out: { { decision: string, reason: string, anchors: { string } } } = {}
	for _, sender in senders do
		local value = handoffs[sender]
		if typeof(value) == "table" and typeof((value :: any).decisions) == "table" then
			for _, item in (value :: any).decisions do
				if
					typeof(item) == "table"
					and typeof(item.decision) == "string"
					and typeof(item.reason) == "string"
					and typeof(item.anchors) == "table"
					and #item.anchors > 0
				then
					local anchors: { string } = {}
					for _, anchor in item.anchors do
						if typeof(anchor) == "string" and anchor ~= "" then
							table.insert(anchors, anchor)
						end
					end
					if #anchors > 0 then
						table.insert(out, {
							decision = item.decision,
							reason = item.reason,
							anchors = anchors,
						})
					end
				end
			end
		end
	end
	return out
end

-- The run's record, from the run directory alone: record.json in the run
-- directory, and the Markdown its template renders, where the target keeps
-- records. The date is pinned before it is shown, so the record builds and
-- renders again from the directory byte for byte.
function nodes.record(ctx: Ctx): Result
	local parsed = ctx.state.brief
	if typeof(parsed) ~= "table" then
		return fail("no brief: the record has nothing to fold in")
	end
	local targetFile, targetId = schema.locate.forRun(ctx.run, ctx.state, nil, ctx.inputs)
	if not targetFile then
		return fail(`target {tostring(targetId or parsed.target)}: no target file found`)
	end
	local target, checkout, layout = placeOf(ctx, targetFile, parsed.target)
	if not target or not layout then
		return fail(checkout)
	end
	local current = view.read(ctx.tools, ctx.run.dir)
	local pins = current.run.pins :: { [string]: any }
	-- Nothing was integrated, so the unit of work is not done: its brief goes
	-- back to queued/ first, whatever else fails, and the record stays with
	-- the run.
	local said: string? = nil
	if pins.integrated == nil then
		local queued, kept = planning.release(ctx.tools, checkout, layout, parsed.id)
		said = if queued then `the brief is back in {queued}` else `the brief was not returned: {kept}`
	end
	local source, problem = templateOf(ctx, target, targetFile)
	if not source then
		return fail(if said then `{problem}; {said}` else problem :: string)
	end
	local notices: { string } = {}
	local saved: workspace.SavedUncommitted? = nil
	local worktree = ctx.state.worktree
	if typeof(worktree) == "table" and typeof(worktree.dir) == "string" and typeof(worktree.branch) == "string" then
		local wtCheckout = if typeof(worktree.checkout) == "string" and worktree.checkout ~= "" then worktree.checkout else checkout
		local base = parsed.base or ctx.inputs.base or worktree.base
		local retired, retireErr = workspace.retireWorktree(ctx.tools, {
			checkout = wtCheckout,
			dir = worktree.dir,
			branch = worktree.branch,
			base = base,
			runDir = ctx.run.dir,
		})
		if retireErr then
			ctx.tools.log(retireErr)
			table.insert(notices, `worktree kept: {retireErr}`)
		elseif retired then
			if retired.saved then
				saved = retired.saved
				pins.uncommitted = saved
				table.insert(notices, `uncommitted changes saved in {ctx.run.dir}/{saved.dir}`)
			end
			if retired.warning then
				ctx.tools.log(retired.warning)
				table.insert(notices, retired.warning)
			end
		end
	end
	local notesPin: { [string]: any }? = nil
	if pins.integrated ~= nil then
		local anchored = anchoredDecisions(current.checkpoint.handoffs)
		if #anchored > 0 then
			local planningRoot = `{workspace.normalize(checkout)}/{layout.root}`
			local hasPlanning = target.planning ~= nil or ctx.tools.isDir(planningRoot)
			if hasPlanning then
				local gitDir = if typeof(worktree) == "table" and typeof(worktree.checkout) == "string" and worktree.checkout ~= ""
					then worktree.checkout
					else checkout
				local rev = integratedHead(pins)
				local files: { string }?, treeErr: string? = nil, nil
				if rev then
					files, treeErr = treeFiles(ctx.tools, gitDir, rev)
				else
					treeErr = "no integrated head recorded"
				end
				if not files then
					local reason = treeErr or "could not read integrated tree"
					notesPin = { skipped = reason }
					pins.notes = notesPin
					table.insert(notices, `no notes written: {reason}`)
				else
					local present: { [string]: boolean } = {}
					for _, path in files do
						present[path] = true
					end
					local blobCache: { [string]: string } = {}
					local function readAtRev(path: string): string
						local cached = blobCache[path]
						if cached ~= nil then
							return cached
						end
						local shown = ctx.tools.run(
							"git",
							{ "-c", "core.longpaths=true", "-C", gitDir, "cat-file", "blob", `{rev :: string}:{path}` }
						)
						local text = if shown.ok then shown.stdout else ""
						blobCache[path] = text
						return text
					end
					local notesDir = notes.dir(checkout, target)
					local relDir = notes.relDir(target)
					local madeNotesDir = false
					local writtenNotes: { any } = {}
					local skippedDecisions: { any } = {}
					local droppedOnWritten = 0
					for _, entry in anchored do
						local resolved = notes.resolveAnchors(entry.anchors, files, readAtRev, present)
						if #resolved.kept > 0 then
							if not madeNotesDir then
								workspace.makeDirs(ctx.tools, notesDir)
								madeNotesDir = true
							end
							local baseName = notes.slug(entry.decision, parsed.id)
							local noteId, fullPath = notes.allocate(ctx.tools.isFile, notesDir, baseName)
							local body = notes.format({
								anchors = resolved.kept,
								run = ctx.run.id,
								brief = parsed.id,
								decision = entry.decision,
								reason = entry.reason,
							})
							ctx.tools.writeFile(fullPath, body)
							local recordItem: { [string]: any } = {
								id = noteId,
								path = `{relDir}/{noteId}.md`,
								decision = entry.decision,
								anchors = ctx.tools.jsonArray(table.clone(resolved.kept)),
							}
							if #resolved.dropped > 0 then
								recordItem.dropped = ctx.tools.jsonArray(resolved.dropped)
								droppedOnWritten += #resolved.dropped
							end
							table.insert(writtenNotes, recordItem)
						else
							table.insert(skippedDecisions, {
								decision = entry.decision,
								anchors = ctx.tools.jsonArray(table.clone(entry.anchors)),
								dropped = ctx.tools.jsonArray(resolved.dropped),
							})
						end
					end
					local pin: { [string]: any } = {
						written = ctx.tools.jsonArray(writtenNotes),
					}
					if #skippedDecisions > 0 then
						pin.skippedDecisions = ctx.tools.jsonArray(skippedDecisions)
					end
					notesPin = pin
					pins.notes = notesPin
					local parts: { string } = { `wrote {#writtenNotes} note(s)` }
					if droppedOnWritten > 0 then
						table.insert(parts, `dropped {droppedOnWritten} anchor(s)`)
					end
					if #skippedDecisions > 0 then
						table.insert(parts, `skipped {#skippedDecisions} decision(s)`)
					end
					table.insert(notices, table.concat(parts, ", "))
				end
			else
				notesPin = { skipped = "no planning folder configured" }
				pins.notes = notesPin
				table.insert(notices, "no notes written: no planning folder configured")
			end
		end
	end
	pins.closed = pins.closed or os.date("!%Y-%m-%d")
	local data = record.build(current, ctx.node.id)
	ctx.tools.writeFile(`{ctx.run.dir}/record.json`, ctx.tools.jsonEncode(data) .. "\n")
	local ok, text = pcall(record.render, data, source)
	if not ok then
		return fail(`the record template is malformed: {text}{if said then "; " .. said else ""}`)
	end
	local extra = if #notices > 0 then "; " .. table.concat(notices, "; ") else ""
	if said then
		local written = `{ctx.run.dir}/record.md`
		ctx.tools.writeFile(written, text)
		local outPins: { [string]: unknown } = { closed = pins.closed, record = written }
		if saved then
			outPins.uncommitted = saved
		end
		return { ok = true, summary = `not integrated, so recorded in the run, {written}, and {said}{extra}`, pins = outPins }
	end
	local written = planning.finish(ctx.tools, checkout, layout, parsed :: any, text)
	local outPins: { [string]: unknown } = { closed = pins.closed, record = written }
	if saved then
		outPins.uncommitted = saved
	end
	if notesPin then
		outPins.notes = notesPin
	end
	return { ok = true, summary = `recorded in {written}{extra}`, pins = outPins }
end

return table.freeze(nodes)
