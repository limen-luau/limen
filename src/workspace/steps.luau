--!strict
-- Target setup steps and standing checks: ordered commands run in a target's
-- checkout or workspace with the target's environment. A step or check that
-- declares `paths` runs only when the work changed a file matching one of its
-- globs, and is reported as skipped otherwise; when what changed is not known,
-- every step runs.

local glob = require("@scope/glob")
local types = require("@schema/types")

export type Tools = {
	read run: (program: string, args: { string }, options: { cwd: string?, env: { [string]: string }? }?) -> { ok: boolean, code: number, stdout: string, stderr: string },
}

export type RunOptions = {
	env: { [string]: string }?,
	changed: { string }?,
}

export type StepResult = {
	id: string,
	-- "passed", "failed", or "skipped" when the work changed none of its paths.
	status: string,
	command: string,
	seconds: number,
	-- The last lines of the command's output, where a failure explains itself.
	output: string?,
}

local TAIL = 40

local steps = {}

local function tail(text: string, lines: number): string
	local all = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		table.insert(all, line)
	end
	local from = math.max(1, #all - lines + 1)
	return table.concat(all, "\n", from)
end

local function command(run: { string }): string
	return table.concat(run, " ")
end

-- Whether a step with `paths` matches anything in `changed`; a step without
-- paths, or a run that does not know what changed, always runs.
local function applies(paths: { string }?, changed: { string }?): boolean
	if not paths or not changed then
		return true
	end
	for _, path in changed do
		for _, pattern in paths do
			if glob.match(pattern, path) then
				return true
			end
		end
	end
	return false
end

local function runOne(tools: Tools, dir: string, id: string, step: { cwd: string, run: { string } }, env: { [string]: string }?): StepResult
	local began = os.clock()
	local cwd = if step.cwd == "." then dir else `{dir}/{step.cwd}`
	local args = table.move(step.run, 2, #step.run, 1, {})
	local ok, result = pcall(tools.run, step.run[1], args, { cwd = cwd, env = env } :: { cwd: string?, env: { [string]: string }? })
	local seconds = os.clock() - began
	if not ok then
		return { id = id, status = "failed", command = command(step.run), seconds = seconds, output = tostring(result) }
	end
	local outcome = result :: { ok: boolean, code: number, stdout: string, stderr: string }
	return {
		id = id,
		status = if outcome.ok then "passed" else "failed",
		command = command(step.run),
		seconds = seconds,
		output = if outcome.ok then nil else tail(outcome.stdout .. "\n" .. outcome.stderr, TAIL),
	}
end

-- Runs a target's setup steps in order in `dir`, skipping any whose paths
-- match nothing in `changed`. Stops at the first failure and returns each
-- step's result plus the command that failed, if one did.
function steps.setup(tools: Tools, dir: string, commands: { types.Command }, options: RunOptions?): ({ StepResult }, string?)
	local env = options and options.env
	local changed = options and options.changed
	local results: { StepResult } = {}
	for index, step in commands do
		if not applies(step.paths, changed) then
			table.insert(results, { id = `setup-{index}`, status = "skipped", command = command(step.run), seconds = 0 })
			continue
		end
		local result = runOne(tools, dir, `setup-{index}`, step, env)
		table.insert(results, result)
		if result.status ~= "passed" then
			return results, result.command
		end
	end
	return results, nil
end

-- Runs a target's standing checks in order in `dir`, skipping any whose paths
-- match nothing in `changed`. Returns every check's result.
function steps.checks(tools: Tools, dir: string, list: { types.Check }, options: RunOptions?): { StepResult }
	local env = options and options.env
	local changed = options and options.changed
	local results: { StepResult } = {}
	for _, item in list do
		if not applies(item.paths, changed) then
			table.insert(results, { id = item.id, status = "skipped", command = command(item.run), seconds = 0 })
			continue
		end
		table.insert(results, runOne(tools, dir, item.id, item, env))
	end
	return results
end

return table.freeze(steps)
