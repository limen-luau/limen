--!strict
-- Shared test-module runner for tests/run and tests/only: records pass/FAIL
-- outcomes, timings, and failed-check summaries, and turns an uncaught error
-- from a module into one FAIL line naming the module and the error's first
-- line so the suite continues and exits with a nonzero code.

local runtime = require("@runtime")
local workspace = require("@workspace")

export type Report = (ok: boolean, label: string, detail: string) -> ()
export type ModuleFn = (report: Report) -> ...any
export type Timing = { name: string, seconds: number }

export type Options = {
	print: ((text: string) -> ())?,
	clock: (() -> number)?,
	initialModule: string?,
}

export type Runner = {
	report: Report,
	run: (name: string, fn: ModuleFn) -> boolean,
	recordTiming: (name: string, seconds: number) -> (),
	failures: () -> number,
	failedChecks: () -> { string },
	timings: () -> { Timing },
}

local runner = {}

local uniqueCounter = 0

function runner.uniqueId(prefix: string?): string
	uniqueCounter += 1
	local raw = `{runtime.name}|{table.concat(runtime.args, ",")}|{tostring(runtime.now())}|{tostring(os.clock())}|{tostring(math.random())}|{tostring({})}|{uniqueCounter}`
	local hash = string.sub(runtime.sha256(raw), 1, 10)
	return if prefix and prefix ~= "" then `{prefix}-{hash}` else hash
end

local function normHome(path: string): string
	local n = workspace.normalize(path)
	if runtime.os == "windows" then
		return string.lower(n)
	end
	return n
end

function runner.redirectHome(tempHome: string)
	if runtime.env("LIMEN_TEST_SKIP_HOME_REDIRECT") == "1" then
		return
	end
	runtime.setEnv("USERPROFILE", tempHome)
	runtime.setEnv("HOME", tempHome)
end

-- Verifies limen's home resolves inside `tempHome` before any test module runs.
function runner.assertHomeRedirected(tempHome: string): (boolean, string)
	local expected = workspace.normalize(tempHome)
	local expectedKey = normHome(expected)
	local resolved, err = workspace.worktreesOf(".", { id = "probe" }, runtime.env)
	if not resolved then
		return false, `limen home could not be resolved (expected inside {expected}): {tostring(err)}`
	end
	local resolvedNorm = workspace.normalize(resolved)
	local resolvedHome = string.match(resolvedNorm, "^(.*)/%.limen/worktrees/probe$") or resolvedNorm
	local resolvedKey = normHome(resolvedNorm)
	if string.sub(resolvedKey, 1, #expectedKey + 1) ~= expectedKey .. "/" then
		return false, `limen home resolved to {resolvedHome}, outside temporary home {expected}`
	end
	for _, key in { "USERPROFILE", "HOME" } do
		local value = runtime.env(key)
		if value == nil or normHome(value) ~= expectedKey then
			local actual = if value == nil then "(unset)" else workspace.normalize(value)
			return false, `{key} resolved to {actual}, outside temporary home {expected}`
		end
	end
	return true, resolvedHome
end

function runner.firstLine(err: unknown): string
	local text = tostring(err)
	local line = string.match(text, "([^\r\n]+)")
	return if line and line ~= "" then line else "(no error message)"
end

function runner.new(options: Options?): Runner
	local say = (options and options.print) or runtime.print
	local clock = (options and options.clock) or runtime.clock
	local currentModule = (options and options.initialModule) or "suite"
	local failureCount = 0
	local failed: { string } = {}
	local recorded: { Timing } = {}

	local function report(ok: boolean, label: string, detail: string)
		if not ok then
			failureCount += 1
			table.insert(failed, `{currentModule}: {label} -- {(string.gsub(string.sub(detail, 1, 160), "[\r\n]+", " "))}`)
		end
		say(string.format("%s  %s\n      %s", if ok then "pass" else "FAIL", label, detail))
	end

	local function run(name: string, fn: ModuleFn): boolean
		currentModule = name
		local started = clock()
		local ok, err = pcall(fn, report)
		if not ok then
			local line = runner.firstLine(err)
			report(false, `{name} raised: {line}`, `uncaught error in {name}`)
		end
		table.insert(recorded, { name = name, seconds = clock() - started })
		return ok
	end

	local function recordTiming(name: string, seconds: number)
		table.insert(recorded, { name = name, seconds = seconds })
	end

	return {
		report = report,
		run = run,
		recordTiming = recordTiming,
		failures = function(): number
			return failureCount
		end,
		failedChecks = function(): { string }
			return failed
		end,
		timings = function(): { Timing }
			return recorded
		end,
	}
end

-- Entries found inside `<homeDir>/.limen/worktrees`, or empty when the folder is
-- absent or empty.
function runner.leakedWorktrees(homeDir: string): { string }
	local dir = string.gsub(homeDir, "\\", "/")
	dir = string.gsub(dir, "/+$", "") :: string
	local worktreesDir = `{dir}/.limen/worktrees`
	local found: { string } = {}
	if runtime.isFile(worktreesDir) then
		table.insert(found, worktreesDir)
	elseif runtime.isDir(worktreesDir) then
		local top = runtime.listDir(worktreesDir)
		table.sort(top)
		for _, name in top do
			local child = `{worktreesDir}/{name}`
			if runtime.isDir(child) then
				local subs = runtime.listDir(child)
				table.sort(subs)
				if #subs > 0 then
					for _, sub in subs do
						table.insert(found, `{child}/{sub}`)
					end
				else
					table.insert(found, child)
				end
			else
				table.insert(found, child)
			end
		end
	end
	return found
end

-- Guard check: fails the suite if any test left entries under
-- `<homeDir>/.limen/worktrees`.
function runner.checkHomeWorktrees(suite: Runner, homeDir: string): boolean
	local dir = string.gsub(homeDir, "\\", "/")
	dir = string.gsub(dir, "/+$", "") :: string
	local worktreesDir = `{dir}/.limen/worktrees`
	local leaked = runner.leakedWorktrees(homeDir)
	local detail = if #leaked > 0
		then `leaked: {table.concat(leaked, ", ")}`
		elseif runtime.isDir(worktreesDir) then `{worktreesDir} empty`
		else `{worktreesDir} absent`
	suite.run("home-worktrees-guard", function(guardReport)
		guardReport(
			#leaked == 0,
			"no test suite wrote worktrees under the temporary home's .limen/worktrees",
			detail
		)
	end)
	return #leaked == 0
end

return table.freeze(runner)
