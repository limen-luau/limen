--!strict
-- The one reader of `git status` the gates and nodes share: a path with a
-- space or a non-ASCII letter reads as it is, never quoted, and a rename
-- reads as its new path alone.
--
-- Run from tests/run.

local planCheck = require("@conventions/plan")
local runtime = require("@runtime")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local function git(dir: string, args: { string })
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

return function(report: Report)
	local dir = `{runtime.tempDir()}/limen-tests-status-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	runtime.makeDir(dir)
	git(dir, { "init", "--quiet" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })
	runtime.writeFile(`{dir}/old name.txt`, "old\n")
	runtime.writeFile(`{dir}/kept.txt`, "kept\n")
	git(dir, { "add", "." })
	git(dir, { "commit", "--quiet", "-m", "chore: start" })
	git(dir, { "mv", "old name.txt", "new name.txt" })
	runtime.removeFile(`{dir}/kept.txt`)
	runtime.makeDir(`{dir}/notes and drafts`)
	runtime.writeFile(`{dir}/notes and drafts/café.md`, "# Café\n")

	local ctx = {
		tools = {
			run = function(program: string, args: { string })
				return runtime.run(program, args)
			end,
		},
	}
	local entries = planCheck.status(ctx :: any, dir, { "--untracked-files=all" }) or {}
	local byPath: { [string]: string } = {}
	local shown = {}
	for _, entry in entries do
		byPath[entry.path] = entry.code
		table.insert(shown, `{entry.code}:{entry.path}`)
	end
	local detail = table.concat(shown, ", ")
	report(byPath["notes and drafts/café.md"] == "??", "an untracked path with spaces and a non-ASCII letter reads as it is", detail)
	report(byPath["new name.txt"] ~= nil and byPath["old name.txt"] == nil, "a rename reads as its new path alone", detail)
	report(byPath["kept.txt"] ~= nil and #entries == 3, "a deletion reads too, and nothing else is listed", detail)
	report(planCheck.pending(ctx :: any, dir)[1] == "kept.txt" and #planCheck.pending(ctx :: any, dir) == 3, "and pending lists the same paths, sorted", table.concat(planCheck.pending(ctx :: any, dir), ", "))

	workspace.remove(runtime, dir)
end
