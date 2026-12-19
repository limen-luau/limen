--!strict
-- A brief's flags are answered in the commit plan, and the record shows each
-- answer under its flag:
--
-- - a Flag section's list items are its flags, an item's indented lines part
--   of it; a section with no list is one flag; an empty one raises none;
-- - on fixture runs of the sprint without its writer, under the chained
--   policy, a brief with two flags: an engineer that answers only the first
--   fails its plan check, which names the second, and the record shows the
--   first answered and the second not;
-- - an engineer that answers both passes, and the record shows both answers
--   under their flags;
-- - a brief whose Flag section is empty needs no answers: a version 1 plan,
--   which answers nothing, passes, and the commit node reads it.
--
-- Run from tests/run, on Lune: a launcher's client must be stoppable.

local act = require("./fixtures/pull/act")
local brief = require("@brief")
local fixtures = require("./fixtures/sprint/fixture")
local runs = require("./fixtures/pull/runs")
local runtime = require("@runtime")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local WITHOUT = { "condense", "clearance", "document", "document-paths", "document-plan", "commit-docs", "commits-exist", "commit-rules", "tree-clean" }

local TWO = "- Anything in `docs/` that would need to change.\n- Every caller that repeats the greeting,\n  in code or in tests."
local SECOND = "Every caller that repeats the greeting, in code or in tests."

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

-- A fixture run of the sprint without its writer, on a brief whose Flag
-- section is `flag`, worked by the scripted client with `behaviour`.
local function sprint(flag: string, behaviour: string): (fixtures.Fixture, string)
	local f = fixtures.new(nil)
	local text = runtime.readFile(f.brief)
	local at = string.find(text, "## Flag", 1, true) :: number
	runtime.writeFile(f.brief, string.sub(text, 1, at - 1) .. "## Flag\n\n" .. flag .. (if flag == "" then "" else "\n"))
	fixtures.scripted(f, "scripted", behaviour)
	local file = `{f.base}/sprint.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = WITHOUT,
			patch = { implement = { retries = 0, budget = { usd = 1, turns = 20, seconds = 120 } }, commit = { next = "review" } },
			limits = { usd = 10, visits = 6 },
		})
	)
	local argv = { "run", `{fixtures.ROOT}/tests/work-child.luau`, f.root, `{f.base}/runs`, "run", file, "--input", `brief={f.brief}`, "--policy", "chained", "--launcher", "scripted" }
	runtime.run(runtime.executable, argv, { env = { JIG_PERSON = "", JIG_TEST_WORKFLOW = file } })
	return f, runs.only(f)
end

-- The plan check's last result on implement.
local function planCheck(dir: string): workflow.CheckRecord?
	local found: workflow.CheckRecord? = nil
	for _, entry in workflow.read(dir).records do
		if entry.id == "implement" then
			for _, check in entry.checks or {} do
				if check.node == "plan" then
					found = check
				end
			end
		end
	end
	return found
end

-- The record's flags, as record.json holds them, and the rendered record.
local function recorded(dir: string): ({ any }, string)
	local data = if runtime.isFile(`{dir}/record.json`) then runtime.jsonDecode(runtime.readFile(`{dir}/record.json`)) :: any else {}
	local pins: any = workflow.read(dir).run.pins or {}
	local where = if typeof(pins.record) == "string" then pins.record else ""
	return data.flags or {}, if where ~= "" and runtime.isFile(where) then runtime.readFile(where) else ""
end

local function cleanup(f: fixtures.Fixture, dir: string)
	local worktree = if runtime.isFile(`{dir}/run.json`) then workflow.read(dir).checkpoint.state.worktree else nil
	if worktree then
		pcall(workspace.removeWorktree, runtime :: any, worktree, true)
	end
	pcall(workspace.remove, runtime, f.base)
end

return function(report: Report)
	local two = brief.flags(TWO)
	local whole = brief.flags("Anything in `docs/` that would need to change.\nAnd the README.")
	local nested = brief.flags("Raise these:\n\n- first\n  - a detail of it\n1. second\n\nThat is all.")
	report(
		#two == 2 and two[2] == SECOND and #whole == 1 and whole[1] == "Anything in `docs/` that would need to change.\nAnd the README." and #brief.flags("  \n ") == 0 and #nested == 2 and nested[1] == "first - a detail of it",
		"a Flag section's list items are its flags, a section with no list one flag, an empty one none",
		`{#two}: {table.concat(two, " | ")}; {#whole} whole; {#nested}: {table.concat(nested, " | ")}`
	)

	if runtime.lacks.spawn then
		runtime.print(`skip  flags answered in a run: {runtime.name} cannot stop a client it starts, so this runs on Lune`)
		return
	end

	local f, dir = sprint(TWO, "one-flag")
	local check = planCheck(dir)
	local flags, text = recorded(dir)
	report(
		check ~= nil
			and not check.ok
			and string.find(check.summary, `flag 2 has no answer: {SECOND}`, 1, true) ~= nil
			and string.find(check.summary, "flag 1", 1, true) == nil,
		"a plan answering one of two flags fails its check, naming the other",
		if check then check.summary else "no plan check ran"
	)
	report(
		#flags == 2 and flags[1].answered == true and flags[2].answered == false and string.find(text, `- Flag 2: {SECOND}\n  - **Unanswered**`, 1, true) ~= nil,
		"the record shows the first flag answered and the second unanswered",
		trim(string.match(text, "## Flags.-\n## ") or `{#flags} flag(s) in record.json`)
	)
	cleanup(f, dir)

	local g, gDir = sprint(TWO, "good")
	local passed = planCheck(gDir)
	local gFlags, gText = recorded(gDir)
	local under = `- Flag 1: Anything in \`docs/\` that would need to change.\n  - Found: docs/guide.md says hello; the writer updates it.\n  - Evidence: {act.FLAG_EVIDENCE}\n- Flag 2: {SECOND}\n  - Found:`
	report(
		passed ~= nil and passed.ok and string.find(passed.summary, "its 2 flag(s) answered", 1, true) ~= nil and workflow.read(gDir).checkpoint.status == "finished",
		"a plan answering both flags passes its check, and the run finishes",
		if passed then passed.summary else "no plan check ran"
	)
	report(
		#gFlags == 2 and gFlags[1].answered == true and gFlags[2].answered == true and gFlags[2].evidence == act.FLAG_EVIDENCE and string.find(gText, under, 1, true) ~= nil,
		"the record shows both answers, each under its flag",
		trim(string.match(gText, "## Flags.-\n## ") or `{#gFlags} flag(s) in record.json`)
	)
	cleanup(g, gDir)

	local h, hDir = sprint("", "old-plan")
	local plain = planCheck(hDir)
	local hFlags, hText = recorded(hDir)
	local commits: any = workflow.read(hDir).run.pins or {}
	report(
		plain ~= nil and plain.ok and #hFlags == 0 and not string.find(hText, "## Flags", 1, true) and typeof(commits.commits) == "table" and #commits.commits == 1,
		"a brief with an empty Flag section needs no answers: a version 1 plan passes, and the commit node commits from it",
		`{if plain then plain.summary else "no plan check ran"}; {#hFlags} flag(s) recorded`
	)
	cleanup(h, hDir)
end
