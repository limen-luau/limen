--!strict
-- Removing a worktree deletes a link inside it, never what the link points
-- to. A path pin installs junctions to a whole checkout into a worktree's
-- packages, and git for Windows deletes through a junction, so each removal
-- here holds a link to a folder outside and checks that folder afterwards.
-- Run from tests/run.

local runtime = require("@runtime")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

-- Links `link` to `target`: a junction on Windows, as pesde makes, else a
-- symbolic link.
local function link(link: string, target: string): runtime.RunResult
	if string.find(string.lower(runtime.os), "windows", 1, true) then
		return runtime.run("powershell", {
			"-NoProfile",
			"-Command",
			`New-Item -ItemType Junction -Path '{link}' -Target '{target}' | Out-Null`,
		})
	end
	return runtime.run("ln", { "-s", target, link })
end

return function(report: Report)
	local base = `{runtime.tempDir()}/limen-worktree-links-{os.time()}-{math.random(1, 1e6)}`
	local checkout = `{base}/repo`
	local outside = `{base}/outside`
	runtime.makeDir(base)
	runtime.makeDir(checkout)
	runtime.makeDir(outside)
	runtime.writeFile(`{outside}/keep.txt`, "keep")
	git(checkout, { "init", "-q" })
	git(checkout, { "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init" })

	local removals: { { label: string, remove: (tree: { checkout: string, dir: string, branch: string }) -> (boolean, string?) } } = {
		{
			label = "removeWorktree by force",
			remove = function(tree)
				return workspace.removeWorktree(runtime :: any, tree, true)
			end,
		},
		{
			label = "retireWorktree",
			remove = function(tree)
				local retired, problem = workspace.retireWorktree(runtime :: any, {
					checkout = tree.checkout,
					dir = tree.dir,
					branch = tree.branch,
					runDir = `{base}/run`,
				})
				return retired ~= nil and retired.removedWorktree, problem
			end,
		},
	}

	for index, removal in removals do
		local dir = `{base}/tree-{index}`
		local tree, problem = workspace.addWorktree(runtime :: any, { checkout = checkout, base = "HEAD", dir = dir, branch = `links-{index}` })
		if not tree then
			report(false, `{removal.label}: a worktree to remove`, tostring(problem))
			continue
		end
		runtime.makeDir(`{dir}/packages`)
		local linked = link(`{dir}/packages/outside`, outside)
		local through = runtime.isFile(`{dir}/packages/outside/keep.txt`)
		report(linked.ok and through, `{removal.label}: the worktree reaches the outside folder through a link`, linked.stderr)
		local ok, removeProblem = removal.remove({ checkout = checkout, dir = dir, branch = `links-{index}` })
		report(ok and not runtime.isDir(dir), `{removal.label}: the worktree is gone`, tostring(removeProblem))
		report(runtime.isFile(`{outside}/keep.txt`), `{removal.label}: the folder the link points to keeps its files`, outside)
		runtime.writeFile(`{outside}/keep.txt`, "keep")
	end

	workspace.remove(runtime, base)
end
