--!strict
-- Installs the checkout's pesde packages from its lockfile, when it has one.
-- Run as a target setup step, so a run's worktree has its dependencies before
-- any command runs, on every line whether or not that line uses pesde yet.
--
--   lune run scripts/install-packages.luau

local runtime = require("@runtime")

if not runtime.isFile("pesde.toml") then
	runtime.print("no pesde.toml; nothing to install")
	return
end

local result = runtime.run("pesde", { "install", "--locked" })
runtime.print(result.stdout)
if not result.ok then
	runtime.print(result.stderr)
	runtime.exit(1)
end
