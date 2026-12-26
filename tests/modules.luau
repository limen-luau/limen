--!strict
-- Single source of truth for the registered test modules: both serial and
-- sharded runs (on Lune and Lute) read this list so a module registered once
-- is run by every runner.

local runner = require("./runner")
local runtime = require("@runtime")

local CORE: { string } = {
	"packs-and-targets",
	"glob",
	"scope",
	"json",
	"markdown",
	"workflow",
	"run-events",
	"run-liveness",
	"pinned-events",
	"live-transcripts",
	"session-readout",
	"reported-model",
	"engine",
	"sprint",
	"pull",
	"layering",
	"notes",
	"comment-limits",
	"notes-from-reasons",
	"work",
	"worktrees-home",
	"withhold",
	"environment",
	"silos",
	"silo-forbids",
	"reader-process",
	"in-process-gone",
	"any-path",
	"escapes",
	"recheck",
	"committing",
	"commit-step",
	"ceiling",
	"ceiling-remaining",
	"worktree-links",
	"lookup",
	"attempts",
	"acp",
	"clients",
	"quoting",
	"files",
	"listed-outputs",
	"unowned-outputs",
	"retry",
	"inherit",
	"sent-back",
	"send-back",
	"review-notes",
	"client-note",
	"note-commands",
	"nothing-to-document",
	"docs-unchanged",
	"queue",
	"runs-tidy",
	"runs-report",
	"summary",
	"resume-launcher",
	"interrupted-sessions",
	"client-accounting",
	"flags",
	"noworse",
	"neutrality",
	"neutral-everywhere",
	"neutral-briefs",
	"scratch",
	"schemas",
	"agreement",
	"packets",
	"packet-guides",
	"packet-is-a-file",
	"packet-provenance",
	"refused-commands",
	"plugs",
	"guards",
	"remove",
	"status",
	"target-bin",
	"target-checks",
	"fast-checks",
	"command-logs",
	"setup-follows-the-work",
	"setup-and-landing",
	"attempts-see-the-work",
	"checks-see-the-tree",
	"project-seat",
	"init-seat",
	"pack-install",
	"install-extends",
	"libraries",
	"places",
	"seats",
	"seated-guides",
	"pack-api",
	"findings",
	"versions",
	"versions-units",
	"releases-real-loop-witness",
	"pins",
	"pins-lock",
	"analyze-warnings",
	"module-throws",
	"catalog",
	"kinds",
	"documents",
	"cross-pack-kinds",
	"seat-folders",
	"docs-import",
	"coordinate",
	"consolidated",
	"run-hygiene",
	"shards",
	"shard-idle",
}

local modules = {}
local loading = false

-- Whether `modules.load` is currently requiring a test module.
function modules.isLoading(): boolean
	return loading
end

-- Ordered list of every non-live test module, including discovered pack tests.
function modules.list(): { string }
	local out = table.clone(CORE)
	if runtime.isDir("packs") then
		local packNames = runtime.listDir("packs")
		table.sort(packNames)
		for _, name in packNames do
			if runtime.isFile(`packs/{name}/test.luau`) then
				table.insert(out, `pack:{name}`)
			end
		end
	end
	return out
end

-- Require path (relative to tests/) for a module name.
function modules.resolve(name: string): string
	local packName = string.match(name, "^pack:(.+)$")
	if packName then
		return `../packs/{packName}/test`
	end
	if runtime.isFile(`tests/{name}.luau`) then
		return `./{name}`
	end
	if runtime.isFile(`packs/{name}/test.luau`) then
		return `../packs/{name}/test`
	end
	return `./{name}`
end

-- Loads the callable test function for `name`, handling `confinement`'s
-- `.minimal` export.
function modules.load(name: string): (boolean, runner.ModuleFn?, string?)
	local load: (string) -> any = require :: any
	local target = modules.resolve(name)
	loading = true
	local ok, loaded = pcall(load, target)
	loading = false
	if not ok then
		return false, nil, runner.firstLine(loaded)
	end
	if name == "confinement" and typeof(loaded) == "table" and typeof((loaded :: any).minimal) == "function" then
		return true, (loaded :: any).minimal :: runner.ModuleFn, nil
	end
	if typeof(loaded) ~= "function" then
		return false, nil, `{target}.luau does not return a test function`
	end
	return true, loaded :: runner.ModuleFn, nil
end

return table.freeze(modules)
