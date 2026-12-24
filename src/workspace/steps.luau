--!strict
-- Target setup steps and standing checks: ordered commands run in a target's
-- checkout or workspace with the target's environment.
--
-- Filtering:
--   * At setup time (`steps.setup`), a step without `roles` (or a run without
--     a role) always runs; a step with `roles` runs only for listed roles.
--     `paths` never skips a step at setup time.
--   * On a setup rerun (`steps.rerun`), only steps that apply to `role` (when
--     given) and declare `paths` matching a file the attempt changed run
--     again; steps without `paths` do not run again.
--   * For standing checks (`steps.checks`), a check without `paths` (or a run
--     without a file list) always runs, and one with `paths` runs when they
--     match the files the attempt changed.

local commandLogs = require("@workflow/logs")
local glob = require("@scope/glob")
local types = require("@schema/types")

export type LogWriter = commandLogs.Writer

export type Tools = {
	read run: (program: string, args: { string }, options: { cwd: string?, env: { [string]: string }? }?) -> { ok: boolean, code: number, stdout: string, stderr: string },
	read defer: ((fn: () -> ()) -> ())?,
	read sleep: ((seconds: number) -> ())?,
	read lacks: { [string]: string }?,
}

export type RunOptions = {
	env: { [string]: string }?,
	changed: { string }?,
	role: string?,
	log: LogWriter?,
}

export type CheckOptions = {
	read env: { [string]: string }?,
	read changed: { string }?,
	read log: LogWriter?,
	read reused: { [string]: StepResult }?,
}

export type RerunOptions = {
	env: { [string]: string }?,
	changed: { string },
	role: string?,
	log: LogWriter?,
}

export type StepResult = {
	id: string,
	-- "passed", "failed", or "skipped" when the work changed none of its paths.
	status: string,
	command: string,
	seconds: number,
	code: number?,
	-- The last lines of the command's output, where a failure explains itself.
	output: string?,
	-- Relative path in the run directory of the command's full output log.
	log: string?,
}

local TAIL = 40

local steps = {}

local function command(run: { string }): string
	return table.concat(run, " ")
end

-- Whether declared `paths` match any file in `files`. A step without `paths`
-- never matches here.
local function matches(paths: { string }?, files: { string }): boolean
	if not paths then
		return false
	end
	for _, path in files do
		for _, pattern in paths do
			if glob.match(pattern, path) then
				return true
			end
		end
	end
	return false
end

-- Whether a step declaring `roles` applies when running for `role`. A step
-- without `roles`, or a run without a role, always applies.
local function appliesRole(roles: { string }?, role: string?): boolean
	if not roles or not role then
		return true
	end
	return table.find(roles, role) ~= nil
end

-- Standing-check selection: a check without `paths`, or a run without a file
-- list, always runs; otherwise its `paths` must match `files`.
local function applies(paths: { string }?, files: { string }?): boolean
	if not paths or not files then
		return true
	end
	return matches(paths, files)
end

local function runOne(tools: Tools, dir: string, id: string, step: { cwd: string, run: { string } }, env: { [string]: string }?, writeLog: LogWriter?): StepResult
	local began = os.clock()
	local cwd = if step.cwd == "." then dir else `{dir}/{step.cwd}`
	local args = table.move(step.run, 2, #step.run, 1, {})
	local commandLine = command(step.run)
	local ok, result = pcall(tools.run, step.run[1], args, { cwd = cwd, env = env } :: { cwd: string?, env: { [string]: string }? })
	local seconds = os.clock() - began
	if not ok then
		local why = tostring(result)
		local logPath = if writeLog then writeLog(commandLine, nil, "", why) else nil
		return { id = id, status = "failed", command = commandLine, seconds = seconds, output = why, log = logPath }
	end
	local outcome = result :: { ok: boolean, code: number, stdout: string, stderr: string }
	local logPath = if writeLog then writeLog(commandLine, outcome.code, outcome.stdout, outcome.stderr) else nil
	return {
		id = id,
		status = if outcome.ok then "passed" else "failed",
		command = commandLine,
		seconds = seconds,
		code = outcome.code,
		output = if outcome.ok then nil else commandLogs.tailLines(outcome.stdout, outcome.stderr, TAIL),
		log = logPath,
	}
end

-- Runs a target's setup steps in order in `dir`, skipping only steps whose
-- `roles` exclude `options.role`. `paths` never skips a step at setup time.
-- Stops at the first failure and returns each step's result plus the failing
-- command, if one did.
function steps.setup(tools: Tools, dir: string, commands: { types.Command }, options: RunOptions?): ({ StepResult }, string?)
	local env = options and options.env
	local role = options and options.role
	local writeLog = options and options.log
	local results: { StepResult } = {}
	for index, step in commands do
		if not appliesRole(step.roles, role) then
			table.insert(results, { id = `setup-{index}`, status = "skipped", command = command(step.run), seconds = 0 })
			continue
		end
		local result = runOne(tools, dir, `setup-{index}`, step, env, writeLog)
		table.insert(results, result)
		if result.status ~= "passed" then
			return results, result.command
		end
	end
	return results, nil
end

-- Whether any setup step applies to `role` (when given) and declares `paths`
-- matching a file in `changed`.
function steps.needsRerun(commands: { types.Command }, changed: { string }, role: string?): boolean
	for _, step in commands do
		if appliesRole(step.roles, role) and matches(step.paths, changed) then
			return true
		end
	end
	return false
end

-- Runs again, in order in `dir`, each setup step that applies to
-- `options.role` (when given) and declares `paths` matching a file the attempt
-- changed (`options.changed`). Steps without `paths` do not run again. Stops
-- at the first failure and returns each rerun step's result (keeping its
-- `setup-<index>` id) plus the failing command.
function steps.rerun(tools: Tools, dir: string, commands: { types.Command }, options: RerunOptions): ({ StepResult }, string?)
	local env = options.env
	local changed = options.changed
	local role = options.role
	local writeLog = options.log
	local results: { StepResult } = {}
	for index, step in commands do
		if not appliesRole(step.roles, role) or not matches(step.paths, changed) then
			continue
		end
		local result = runOne(tools, dir, `setup-{index}`, step, env, writeLog)
		table.insert(results, result)
		if result.status ~= "passed" then
			return results, result.command
		end
	end
	return results, nil
end

-- Runs a target's standing checks in `dir`: non-concurrent checks first in
-- order, then all concurrent checks at once when the runtime supports it.
-- Skips checks whose paths miss `changed`, reuses any precomputed results by
-- id, and returns every check's result in declaration order.
function steps.checks(tools: Tools, dir: string, list: { types.Check }, options: CheckOptions?): { StepResult }
	local env = options and options.env
	local changed = options and options.changed
	local writeLog = options and options.log
	local reused = options and options.reused
	local results: { StepResult } = {}
	local serialIndices: { number } = {}
	local concurrentIndices: { number } = {}

	for index, item in list do
		if not applies(item.paths, changed) then
			results[index] = { id = item.id, status = "skipped", command = command(item.run), seconds = 0 }
		elseif reused and reused[item.id] then
			results[index] = reused[item.id]
		elseif item.concurrent then
			table.insert(concurrentIndices, index)
		else
			table.insert(serialIndices, index)
		end
	end

	for _, index in serialIndices do
		local item = list[index]
		results[index] = runOne(tools, dir, item.id, item, env, writeLog)
	end

	local canConcur = #concurrentIndices > 1
		and typeof(tools.defer) == "function"
		and typeof(tools.sleep) == "function"
		and not (tools.lacks and tools.lacks.spawn)
	if canConcur then
		local deferFn = tools.defer :: (fn: () -> ()) -> ()
		local sleepFn = tools.sleep :: (seconds: number) -> ()
		local remaining = #concurrentIndices
		for _, index in concurrentIndices do
			local item = list[index]
			deferFn(function()
				local ok, outcome = pcall(runOne, tools, dir, item.id, item, env, writeLog)
				if ok then
					results[index] = outcome :: StepResult
				else
					results[index] = {
						id = item.id,
						status = "failed",
						command = command(item.run),
						seconds = 0,
						output = tostring(outcome),
					}
				end
				remaining -= 1
			end)
		end
		while remaining > 0 do
			sleepFn(0.02)
		end
	else
		for _, index in concurrentIndices do
			local item = list[index]
			results[index] = runOne(tools, dir, item.id, item, env, writeLog)
		end
	end

	return results
end

return table.freeze(steps)
