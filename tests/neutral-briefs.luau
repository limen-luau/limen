--!strict
-- Neutral core briefs: the brief parser reads only the fields the core owns,
-- keeps unknown front matter fields untouched in `extra`, writes records flat
-- to `<records>/<id>.md`, still finds older records in subfolders, still fails
-- on malformed owned fields, and keeps the word "milestone" out of `src/`,
-- `schemas/`, `workflows/`, and `packs/base/` except `src/notes/comments.luau`.
--
-- Run from tests/run or tests/only neutral-briefs.

local brief = require("@brief")
local fixtures = require("./fixtures/sprint/fixture")
local planning = require("@planning")
local runtime = require("@runtime")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

local function walkFiles(dir: string, prefix: string, out: { string })
	if not runtime.isDir(dir) then
		return
	end
	local entries = runtime.listDir(dir)
	table.sort(entries)
	for _, name in entries do
		local full = `{dir}/{name}`
		local rel = if prefix == "" then name else `{prefix}/{name}`
		if runtime.isDir(full) then
			walkFiles(full, rel, out)
		elseif runtime.isFile(full) then
			table.insert(out, rel)
		end
	end
end

local function visit(view: workflow.View, id: string): workflow.NodeRecord?
	for _, entry in view.records do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

return function(report: Report)
	local baseBrief = runtime.readFile(`{fixtures.DIR}/brief.md`)
	local withExtras = string.gsub(
		baseBrief,
		"milestone: 3_greetings",
		table.concat({
			"milestone: ../elsewhere",
			"kind: planning/brief",
			"version: 0.1.0",
			"epic-id: core-neutral",
			'owner: "platform"',
			"tags:",
			"  - core",
			"  - neutral",
		}, "\n"),
		1
	)

	-- 1. A brief with `milestone` and other unknown fields parses and keeps them in `extra`.
	local parsed, issues = brief.parse(withExtras)
	local extra: { [string]: string } = if parsed then parsed.extra else {}
	report(
		parsed ~= nil
			and #issues == 0
			and (parsed :: any).milestone == nil
			and extra.milestone == "../elsewhere"
			and extra.kind == "planning/brief"
			and extra.version == "0.1.0"
			and extra["epic-id"] == "core-neutral"
			and extra.owner == "platform"
			and extra.tags == "- core\n- neutral"
			and extra.id == nil
			and extra.target == nil
			and extra.budget == nil,
		"a brief with milestone and other unknown front matter fields parses and keeps them untouched in extra",
		if parsed then runtime.jsonEncode(parsed.extra) else table.concat(issues, "; ")
	)

	-- 2. Malformed owned fields still fail, naming the field.
	local badCases = {
		{ "missing id", string.gsub(withExtras, "id: say%-hello\r?\n", "", 1), "brief.id" },
		{ "uppercase id", string.gsub(withExtras, "id: say%-hello", "id: Bad_Id", 1), "brief.id" },
		{ "missing target", string.gsub(withExtras, "target: example\r?\n", "", 1), "brief.target" },
		{ "missing role", string.gsub(withExtras, "role: engineer\r?\n", "", 1), "brief.role" },
		{ "missing base", string.gsub(withExtras, "base: main\r?\n", "", 1), "brief.base" },
		{ "missing workflow", string.gsub(withExtras, "workflow: sprint\r?\n", "", 1), "brief.workflow" },
		{ "bad budget", string.gsub(withExtras, '{ "usd": 1, "turns": 20 }', '{ "usd": 0 }', 1), "brief.budget" },
		{ "non-array allow", string.gsub(withExtras, '%["lune run build.luau"%]', '"lune run build.luau"', 1), "brief.allow" },
		{ "git-writing allow", string.gsub(withExtras, '%["lune run build.luau"%]', '["git push origin main"]', 1), "brief.allow[1]" },
	}
	for _, case in badCases do
		local badParsed, badIssues = brief.parse(case[2] :: string)
		local hit = false
		for _, issue in badIssues do
			if string.find(issue, case[3], 1, true) ~= nil then
				hit = true
				break
			end
		end
		report(
			badParsed == nil and hit,
			`a brief with malformed owned field ({case[1]}) still fails, naming {case[3]}`,
			table.concat(badIssues, "; ")
		)
	end

	-- 3. Record path is flat `<records>/<id>.md` even when the brief carries `milestone` and extra fields.
	local f = fixtures.new(nil)
	runtime.writeFile(f.brief, withExtras)
	local expectedRecord = `{f.repo}/{f.layout.root}/{f.layout.records}/say-hello.md`
	local computed = if parsed then planning.record(f.repo, f.layout, parsed) else ""
	report(
		computed == expectedRecord,
		"planning.record maps a brief with milestone and extra fields to <records>/<id>.md",
		`computed={computed}; expected={expectedRecord}`
	)

	local wfFile = shared.implementOnlyWorkflow(f, { implement = { retries = 0, checks = { "ownership", "paths" } } }, nil, { "plan" })
	local impl = shared.registry()
	local started = shared.start(f, "chained", wfFile, impl)
	local view = shared.drive(started.dir, "good", impl)
	local recordJson = if runtime.isFile(`{view.dir}/record.json`)
		then runtime.jsonDecode(runtime.readFile(`{view.dir}/record.json`)) :: any
		else {}
	local recordText = if runtime.isFile(expectedRecord) then runtime.readFile(expectedRecord) else ""
	local summaryLine = string.match(recordText, "^[^\n]*\n\n([^\n]*)") or ""
	report(
		view.checkpoint.status == "finished"
			and runtime.isFile(expectedRecord)
			and not runtime.isFile(`{f.repo}/{f.layout.root}/{f.layout.records}/3_greetings/say-hello.md`)
			and (recordJson.brief == nil or recordJson.brief.milestone == nil)
			and string.find(summaryLine, "for the brief `say-hello`.", 1, true) ~= nil
			and string.find(summaryLine, "in ", 1, true) == nil,
		"an accepted run writes its record flat to <records>/<id>.md and drops milestone from record.json and the record summary",
		`status={view.checkpoint.status}; file={tostring(runtime.isFile(expectedRecord))}; summary={summaryLine}`
	)
	workspace.remove(runtime, f.base)

	-- 4. Older records in subfolders stay where they are and are still found.
	local old = fixtures.new(nil)
	local recordsRoot = `{old.repo}/{old.layout.root}/{old.layout.records}`
	local flatRec = `{recordsRoot}/flat-work.md`
	local subRec = `{recordsRoot}/3_greetings/say-hello.md`
	local deepRec = `{recordsRoot}/archive/2026/deep-work.md`
	workspace.makeDirs(runtime :: any, `{recordsRoot}/3_greetings`)
	workspace.makeDirs(runtime :: any, `{recordsRoot}/archive/2026`)
	runtime.writeFile(flatRec, "# Flat\n")
	runtime.writeFile(subRec, "# Older subfolder\n")
	runtime.writeFile(deepRec, "# Deep subfolder\n")

	local listed = planning.records(runtime, old.repo, old.layout)
	local foundFlat = planning.findRecord(runtime, old.repo, old.layout, "flat-work")
	local foundSub = planning.findRecord(runtime, old.repo, old.layout, "say-hello")
	local foundDeep = planning.findRecord(runtime, old.repo, old.layout, "deep-work")
	local foundMissing = planning.findRecord(runtime, old.repo, old.layout, "not-there")
	report(
		#listed == 3
			and foundFlat == flatRec
			and foundSub == subRec
			and foundDeep == deepRec
			and foundMissing == nil,
		"planning.records and planning.findRecord find both flat records and records in older subfolders",
		`listed={table.concat(listed, ", ")}; sub={tostring(foundSub)}; deep={tostring(foundDeep)}`
	)

	-- The brief node refuses a brief whose id already has a record in an older subfolder.
	local dupWf = shared.implementOnlyWorkflow(old)
	local dupImpl = shared.registry()
	local dupView = shared.start(old, "chained", dupWf, dupImpl)
	local briefVisit = visit(dupView, "brief")
	report(
		briefVisit ~= nil
			and briefVisit.status == "failed"
			and string.find(briefVisit.summary, "has a record already", 1, true) ~= nil
			and string.find(briefVisit.summary, "3_greetings/say-hello.md", 1, true) ~= nil,
		"the brief node finds an older subfolder record and refuses a duplicate brief id",
		if briefVisit then briefVisit.summary else "no brief visit"
	)

	-- limen brief check also refuses a brief whose id already has a record in an older subfolder.
	local checked = runtime.run(
		runtime.executable,
		{ "run", `{ROOT}/limen.luau`, "brief", "check", old.brief, "--target", `{old.root}/targets/example.json` },
		{ env = { LIMEN_PERSON = "" } }
	)
	report(
		not checked.ok
			and string.find(checked.stdout, "has a record already", 1, true) ~= nil
			and string.find(checked.stdout, "3_greetings/say-hello.md", 1, true) ~= nil,
		"limen brief check finds an older subfolder record and refuses a duplicate brief id",
		(string.gsub(checked.stdout .. checked.stderr, "%s+$", ""))
	)
	workspace.remove(runtime, old.base)

	-- 5. No file under src/, schemas/, workflows/, or packs/base/ names "milestone" except src/notes/comments.luau.
	local scanned: { string } = {}
	for _, folder in { "src", "schemas", "workflows", "packs/base" } do
		walkFiles(`{ROOT}/{folder}`, folder, scanned)
	end
	local hits: { string } = {}
	for _, rel in scanned do
		local text = runtime.readFile(`{ROOT}/{rel}`)
		if string.find(string.lower(text), "milestone", 1, true) ~= nil then
			table.insert(hits, rel)
		end
	end
	table.sort(hits)
	report(
		#hits == 1 and hits[1] == "src/notes/comments.luau",
		"scanning src/, schemas/, workflows/, and packs/base/ finds the word milestone only in src/notes/comments.luau",
		`scanned {#scanned} file(s); hits: {if #hits > 0 then table.concat(hits, ", ") else "none"}`
	)
end
