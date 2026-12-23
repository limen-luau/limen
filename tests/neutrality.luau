--!strict
-- The neutrality check: the framework's code and data hold no name of a
-- project, language or toolchain beyond the baseline, the baseline allows
-- nothing that is not there, and it never grows. Each rule is seen to fail
-- on a planted case first; then the check passes on this repository, run as
-- scripts/check-neutrality runs it.
--
-- Run from tests/run.

local neutrality = require("../scripts/neutrality")
local runtime = require("@runtime")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function joined(lines: { string }): string
	return if #lines == 0 then "nothing" else table.concat(lines, "; ")
end

return function(report: Report)
	local files = neutrality.files(ROOT)
	local baseline = neutrality.decode(runtime.readFile(`{ROOT}/{neutrality.BASELINE}`)) :: neutrality.Counts
	local counts = neutrality.count(neutrality.scan(files))
	local clean = neutrality.compare(counts, baseline, nil)

	local planted = table.clone(files)
	table.insert(planted, { path = "src/planted.luau", text = 'local tool = "cargo"\n' })
	local plantedCounts = neutrality.count(neutrality.scan(planted))
	local found = neutrality.compare(plantedCounts, baseline, nil)
	report(
		#found == 1 and string.find(found[1], 'src/planted.luau names "cargo" 1 time(s), and the baseline allows 0', 1, true) ~= nil,
		'a "cargo" string planted in src/ fails the check, naming the file and the name',
		joined(found)
	)

	local grown = table.clone(baseline)
	grown["src/planted.luau"] = { cargo = 1 }
	local growth = neutrality.compare(plantedCounts, grown, baseline)
	report(
		#growth == 1 and string.find(growth[1], "it may only shrink", 1, true) ~= nil,
		"the same name let in by a new baseline entry fails the check, since the baseline may only shrink",
		joined(growth)
	)

	local stale = table.clone(baseline)
	stale["src/gone.luau"] = { rust = 1 }
	local staleFound = neutrality.compare(counts, stale, nil)
	local pruned = neutrality.prune(counts, stale)
	report(
		#staleFound == 1 and string.find(staleFound[1], "prune the baseline", 1, true) ~= nil and pruned["src/gone.luau"] == nil,
		"a baseline entry for a name no longer there fails until pruned, and pruning lowers it away",
		joined(staleFound)
	)

	local settings = runtime.jsonDecode(runtime.readFile(`{ROOT}/{neutrality.BASELINE}`)) :: { [string]: any }
	local projectName = ""
	for _, group in settings.groups or {} do
		if group.id == "projects" and typeof(group.names) == "table" and #group.names > 0 then
			projectName = group.names[1]
		end
	end
	local cases = neutrality.scan({
		{ path = "src/a.luau", text = `-- A build tool, such as cargo, reads it.\n-- cargo reads it.\nlocal kind = "rust"\nlocal project = "{projectName}"\n` },
		{ path = "src/b.luau", text = 'local dir = ".limen/local/run"\nlocal uri = "^limen://"\n-- LIMEN_PERSON is read once.\n' },
	})
	local lines = {}
	for _, hit in cases do
		table.insert(lines, `{hit.path}:{hit.line} {hit.name}`)
	end
	report(
		projectName ~= "" and table.concat(lines, " ") == `src/a.luau:2 cargo src/a.luau:3 rust src/a.luau:4 {projectName}`,
		"a comment marked as giving an example may name a toolchain, an unmarked comment or code may not (project names included), and the framework's own name is no project's",
		joined(lines)
	)

	report(#clean == 0, "this repository's code and data name nothing beyond the baseline, which allows nothing that is not there", joined(clean))
	local checked = runtime.run(runtime.executable, { "run", `{ROOT}/scripts/check-neutrality.luau`, ROOT })
	report(checked.ok, "scripts/check-neutrality passes on this repository", (string.gsub(checked.stdout .. checked.stderr, "%s+$", "")))
end
