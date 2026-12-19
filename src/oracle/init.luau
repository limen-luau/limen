--!strict
-- Oracle gates: a target's own checks, run on a page before anything compares
-- it. Validation comes before judgement: a page that breaks the target's
-- build is not measured against a reference.
--
-- The gates run in a disposable copy of the target at the pinned commit, never
-- in a checkout someone works in. The copy is a clone, so the target's
-- repository is only read; the produced page replaces the file at its path;
-- the target's setup commands install what the gates need into the copy.
--
-- Every step runs with the target's environment. A step that names `paths`
-- runs only when the work changed a file they match, as a CI job's path
-- filter does, and is skipped otherwise; when what changed is not known,
-- every step runs.

local schema = require("@schema")
local scope = require("@scope")

export type Tools = {
	read run: (program: string, args: { string }, options: { cwd: string?, env: { [string]: string }? }?) -> { ok: boolean, code: number, stdout: string, stderr: string },
	read writeFile: (path: string, contents: string) -> (),
	read isDir: (path: string) -> boolean,
}

export type GateResult = {
	id: string,
	-- "passed", "failed", "not run" when an earlier gate failed, or "skipped"
	-- when the work changed none of its paths.
	status: string,
	command: string,
	seconds: number,
	-- The last lines of the command's output, where a failure explains itself.
	output: string?,
}

export type Outcome = {
	ok: boolean,
	-- The first command that failed: a setup command or a gate.
	failed: string?,
	setup: { GateResult },
	gates: { GateResult },
}

local TAIL = 40

local oracle = {}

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

-- A clone of `source` at `commit` in `dir`, which must not exist.
function oracle.clone(tools: Tools, source: string, commit: string, dir: string): (boolean, string?)
	if tools.isDir(dir) then
		return false, `{dir} already exists`
	end
	local cloned = tools.run("git", { "clone", "--quiet", "--no-checkout", "--no-hardlinks", source, dir })
	if not cloned.ok then
		return false, `git clone {source} failed: {cloned.stderr}`
	end
	local checkedOut = tools.run("git", { "-C", dir, "checkout", "--quiet", "--detach", commit })
	if not checkedOut.ok then
		return false, `git checkout {commit} failed: {checkedOut.stderr}`
	end
	return true, nil
end

-- How a run of the oracles is made: the environment every step gets, and the
-- paths the work changed, when they are known.
export type RunOptions = {
	env: { [string]: string }?,
	changed: { string }?,
}

-- Whether a step with `paths` matches anything in `changed`; a step without
-- paths, or a run that does not know what changed, always runs.
local function applies(paths: { string }?, changed: { string }?): boolean
	if not paths or not changed then
		return true
	end
	for _, path in changed do
		for _, glob in paths do
			if scope.glob.match(glob, path) then
				return true
			end
		end
	end
	return false
end

local function runOne(tools: Tools, dir: string, id: string, step: { cwd: string, run: { string } }, env: { [string]: string }?): GateResult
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

-- Runs a target's setup steps in order in the checkout at `dir`, each skipped
-- when its paths match nothing in `changed`. The first that fails stops the
-- rest. Returns each step's result, and the command that failed, if one did.
function oracle.setup(tools: Tools, dir: string, steps: { schema.Command }, options: RunOptions?): ({ GateResult }, string?)
	local env = options and options.env
	local changed = options and options.changed
	local results: { GateResult } = {}
	for index, step in steps do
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

-- Runs the setup, then the gates in order, in the copy at `dir`. The first
-- failure stops everything after it. `setupDone` skips the setup, for a copy
-- an earlier run already set up. A target's setup is `schema.target.setupOf`.
function oracle.run(tools: Tools, dir: string, oracles: schema.Oracles, setupDone: boolean?, options: RunOptions?): Outcome
	local env = options and options.env
	local changed = options and options.changed
	local outcome: Outcome = { ok = true, setup = {}, gates = {} }
	if not setupDone then
		local results, failed = oracle.setup(tools, dir, oracles.setup or {}, options)
		outcome.setup = results
		if failed then
			outcome.ok, outcome.failed = false, `setup: {failed}`
		end
	end
	for _, gate in oracles.gates do
		if not outcome.ok then
			table.insert(outcome.gates, { id = gate.id, status = "not run", command = command(gate.run), seconds = 0 })
			continue
		end
		if not applies(gate.paths, changed) then
			table.insert(outcome.gates, { id = gate.id, status = "skipped", command = command(gate.run), seconds = 0 })
			continue
		end
		local result = runOne(tools, dir, gate.id, gate, env)
		table.insert(outcome.gates, result)
		if result.status ~= "passed" then
			outcome.ok, outcome.failed = false, gate.id
		end
	end
	return outcome
end

-- What `plant` adds to a page so that an oracle must fail: a link to a page
-- that does not exist, or a sentence using a dash as punctuation, which a
-- prose linter refuses. For showing that a gate stops the run.
local PLANTS: { [string]: string } = {
	link = "\nSee [the missing page](no-such-page.md) for more.\n",
	lint = "\nThis line breaks a prose rule -- it uses a dash as punctuation.\n",
}
oracle.PLANTS = table.freeze(PLANTS)

return table.freeze(oracle)
