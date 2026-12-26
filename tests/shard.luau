--!strict
-- Sharded test-module runner: executes each module as its own child process,
-- at most N at a time, longest first by previous timings, buffering each
-- child's output so lines from different modules never interleave.

local runner = require("./runner")
local runtime = require("@runtime")
local workspace = require("@workspace")

export type CommandSpec = {
	program: string,
	args: { string },
	cwd: string?,
	env: { [string]: string }?,
}

export type SpawnFn = (program: string, args: { string }, options: runtime.SpawnOptions?) -> runtime.Child?

export type Options = {
	modules: { string },
	jobs: number,
	commandFor: (name: string) -> CommandSpec?,
	timingsFile: string?,
	writeTimings: boolean?,
	timeout: number?,
	maxSeconds: number?,
	onOutput: ((text: string) -> ())?,
	spawn: SpawnFn?,
	quietPasses: boolean?,
}

export type Result = {
	ok: boolean,
	passed: number,
	failures: number,
	failedChecks: { string },
	timings: { runner.Timing },
	order: { string },
	anyGuardFailed: boolean,
	anyHomeFailed: boolean,
}

local DEFAULT_TIMEOUT = 240
local GUARD_FAIL_LINE = "FAIL  no test suite wrote worktrees under the temporary home's .limen/worktrees"
local HOME_FAIL_LINE = "FAIL  test home redirected to temporary folder"

local shard = {}

-- Parses `--jobs N` or `--jobs=N` from CLI arguments. Returns nil when absent,
-- or nil plus an error message when malformed.
function shard.parseJobs(args: { string }): (number?, string?)
	local jobs: number? = nil
	local i = 1
	while i <= #args do
		local arg = args[i]
		local inline = string.match(arg, "^%-%-jobs=(.*)$")
		if inline ~= nil then
			local n = tonumber(inline)
			if n == nil or n < 1 or n % 1 ~= 0 then
				return nil, `--jobs expects a positive integer, got "{inline}"`
			end
			jobs = n
		elseif arg == "--jobs" then
			local nextArg = args[i + 1]
			if nextArg == nil then
				return nil, "--jobs requires a positive integer argument"
			end
			local n = tonumber(nextArg)
			if n == nil or n < 1 or n % 1 ~= 0 then
				return nil, `--jobs expects a positive integer, got "{nextArg}"`
			end
			jobs = n
			i += 1
		end
		i += 1
	end
	return jobs, nil
end

-- Reads per-module seconds from a JSON timings file; returns empty when missing
-- or unreadable so callers fall back to registration order.
function shard.readTimings(path: string?): { [string]: number }
	if not path or path == "" or not runtime.isFile(path) then
		return {}
	end
	local ok, decoded = pcall(function(): unknown
		return runtime.jsonDecode(runtime.readFile(path))
	end)
	if not ok or typeof(decoded) ~= "table" then
		return {}
	end
	local out: { [string]: number } = {}
	for key, value in decoded :: { [unknown]: unknown } do
		if typeof(key) == "string" and typeof(value) == "number" and value == value and value >= 0 and value ~= math.huge then
			out[key] = value
		end
	end
	return out
end

-- Persists recorded per-module timings atomically to `path`. Never fails a run
-- if the timings file cannot be written.
function shard.writeTimings(path: string, recorded: { runner.Timing })
	if path == "" or #recorded == 0 then
		return
	end
	pcall(function()
		local existing = shard.readTimings(path)
		for _, entry in recorded do
			existing[entry.name] = math.floor(entry.seconds * 1000 + 0.5) / 1000
		end
		local parent = string.match(string.gsub(path, "\\", "/"), "^(.*)/[^/]+$")
		if parent and parent ~= "" then
			workspace.makeDirs(runtime :: any, parent)
		end
		local tmp = `{path}.{runner.uniqueId("timings")}.tmp`
		runtime.writeFile(tmp, runtime.jsonEncode(existing) .. "\n")
		runtime.rename(tmp, path)
	end)
end

-- Orders modules longest-first by `timings`, breaking ties and unknown modules
-- in their original registration order.
function shard.order(names: { string }, timings: { [string]: number }): { string }
	if next(timings) == nil then
		return table.clone(names)
	end
	type Indexed = { name: string, index: number, seconds: number }
	local indexed: { Indexed } = {}
	for i, name in names do
		local sec = timings[name]
		table.insert(indexed, {
			name = name,
			index = i,
			seconds = if sec ~= nil then sec else -1,
		})
	end
	table.sort(indexed, function(a: Indexed, b: Indexed): boolean
		if a.seconds == b.seconds then
			return a.index < b.index
		end
		return a.seconds > b.seconds
	end)
	local ordered: { string } = {}
	for _, item in indexed do
		table.insert(ordered, item.name)
	end
	return ordered
end

-- Runs every module in `options.modules` with at most `options.jobs` concurrent
-- children, buffering each child's output so modules never interleave.
function shard.run(options: Options): Result
	local say = options.onOutput or runtime.print
	local spawnFn: SpawnFn = options.spawn or function(program, args, spawnOptions)
		return runtime.spawn(program, args, spawnOptions)
	end
	local timeout = options.timeout or DEFAULT_TIMEOUT
	local maxJobs = math.max(1, options.jobs)

	local previous = shard.readTimings(options.timingsFile)
	local ordered = shard.order(options.modules, previous)

	local nextIndex = 1
	local completed: { [string]: boolean } = {}
	local timings: { runner.Timing } = {}
	local failedChecks: { string } = {}
	local totalPassed = 0
	local totalFailures = 0
	local anyGuardFailed = false
	local anyHomeFailed = false

	local function runOne(name: string)
		local spec = options.commandFor(name)
		if spec == nil then
			return
		end
		local spawnOk, childOrErr = pcall(spawnFn, spec.program, spec.args, {
			cwd = spec.cwd,
			env = spec.env,
		})
		if not spawnOk then
			completed[name] = true
			local errLine = runner.firstLine(childOrErr)
			local label = `{name} failed to start`
			local detail = `spawn error: {errLine}`
			say(string.format("FAIL  %s\n      %s", label, detail))
			totalFailures += 1
			table.insert(failedChecks, `{name}: {label} -- {(string.gsub(string.sub(detail, 1, 160), "[\r\n]+", " "))}`)
			return
		end
		local child = childOrErr :: runtime.Child?
		if child == nil then
			return
		end

		local began = runtime.clock()
		local lastActivity = began
		local idleTimedOut = false
		local maxTimedOut = false

		-- A single poll loop (rather than a timer cancelled and recreated on
		-- every line) avoids racing the stdout and stderr readers, which run
		-- as separate coroutines and would otherwise both touch the same
		-- cancel handle.
		local maxSeconds: number = options.maxSeconds or math.huge
		local watchDone = false
		runtime.defer(function()
			while not watchDone do
				local now = runtime.clock()
				if now - lastActivity >= timeout then
					idleTimedOut = true
					pcall(child.kill, child)
					break
				end
				if now - began >= maxSeconds then
					maxTimedOut = true
					pcall(child.kill, child)
					break
				end
				runtime.sleep(0.25)
			end
		end)

		local stdoutLines: { string } = {}
		local stderrLines: { string } = {}
		local stderrDone = true
		if child.readStderrLine ~= nil then
			local readErr = child.readStderrLine
			stderrDone = false
			runtime.defer(function()
				while true do
					local okRead, line = pcall(readErr, child)
					if not okRead or line == nil then
						break
					end
					lastActivity = runtime.clock()
					table.insert(stderrLines, line)
				end
				stderrDone = true
			end)
		end

		while true do
			local okRead, line = pcall(child.readLine, child)
			if not okRead or line == nil then
				break
			end
			lastActivity = runtime.clock()
			table.insert(stdoutLines, line)
		end

		local waitOk, statusOrErr = pcall(child.wait, child)
		watchDone = true
		while not stderrDone do
			runtime.sleep(0.005)
		end

		local status: runtime.ExitStatus = if waitOk
			then statusOrErr :: runtime.ExitStatus
			else { ok = false, code = -1 }
		local elapsed = runtime.clock() - began

		completed[name] = true
		table.insert(timings, { name = name, seconds = elapsed })

		local bodyLines: { string } = {}
		local childFailedEntries: { string } = {}
		local sawPassed = false
		local sawFailed = false
		local childPasses = 0
		local childFails = 0

		for _, line in stdoutLines do
			local failedEntry = string.match(line, "^  failed: (.+)$")
			if failedEntry then
				table.insert(childFailedEntries, failedEntry)
			elseif line == "all checks passed" then
				sawPassed = true
			elseif string.match(line, "^%d+ check%(s%) failed$") then
				sawFailed = true
			else
				if string.match(line, "^pass  ") then
					childPasses += 1
				elseif string.match(line, "^FAIL  ") then
					childFails += 1
					if line == GUARD_FAIL_LINE then
						anyGuardFailed = true
					elseif line == HOME_FAIL_LINE then
						anyHomeFailed = true
					end
				end
				table.insert(bodyLines, line)
			end
		end

		local extraFails: { { label: string, detail: string } } = {}
		if idleTimedOut then
			table.insert(extraFails, {
				label = `{name} gave no output for {timeout}s`,
				detail = `child process printed nothing for {timeout}s`,
			})
		elseif maxTimedOut then
			table.insert(extraFails, {
				label = `{name} ran past {options.maxSeconds}s`,
				detail = `child process ran past {options.maxSeconds}s`,
			})
		elseif not sawPassed and not sawFailed then
			local errInfo = if #stderrLines > 0
				then table.concat(stderrLines, " | ")
				elseif #bodyLines > 0 then bodyLines[#bodyLines]
				else "no output"
			table.insert(extraFails, {
				label = `{name} exited without finishing`,
				detail = `exit code {status.code}; {errInfo}`,
			})
		elseif not status.ok and childFails == 0 then
			local errInfo = if #stderrLines > 0 then table.concat(stderrLines, " | ") else `exit code {status.code}`
			table.insert(extraFails, {
				label = `{name} exited with code {status.code}`,
				detail = errInfo,
			})
		elseif status.ok and sawFailed and childFails == 0 then
			table.insert(extraFails, {
				label = `{name} reported failures with exit 0`,
				detail = "inconsistent child exit status",
			})
		end

		-- Emit the child's entire output synchronously so concurrent modules never interleave.
		if not options.quietPasses then
			for _, line in bodyLines do
				say(line)
			end
		else
			local i = 1
			while i <= #bodyLines do
				local line = bodyLines[i]
				if string.match(line, "^FAIL  ") then
					say(line)
					if i + 1 <= #bodyLines and string.sub(bodyLines[i + 1], 1, 6) == "      " then
						say(bodyLines[i + 1])
						i += 1
					end
				end
				i += 1
			end
		end
		for _, ef in extraFails do
			childFails += 1
			say(string.format("FAIL  %s\n      %s", ef.label, ef.detail))
			table.insert(childFailedEntries, `{name}: {ef.label} -- {(string.gsub(string.sub(ef.detail, 1, 160), "[\r\n]+", " "))}`)
		end
		if childFails > 0 and #childFailedEntries == 0 then
			table.insert(childFailedEntries, `{name}: exited {status.code}`)
		end

		totalPassed += childPasses
		totalFailures += childFails
		for _, entry in childFailedEntries do
			table.insert(failedChecks, entry)
		end
	end

	local workers = math.min(maxJobs, #ordered)
	local active = workers
	for _ = 1, workers do
		runtime.defer(function()
			while true do
				if nextIndex > #ordered then
					break
				end
				local name = ordered[nextIndex]
				nextIndex += 1
				local runOk, runErr = pcall(runOne, name)
				if not runOk then
					completed[name] = true
					local errLine = runner.firstLine(runErr)
					local label = `{name} worker raised: {errLine}`
					local detail = `uncaught error running shard {name}`
					say(string.format("FAIL  %s\n      %s", label, detail))
					totalFailures += 1
					table.insert(failedChecks, `{name}: {label} -- {detail}`)
				end
			end
			active -= 1
		end)
	end

	while active > 0 do
		runtime.sleep(0.01)
	end

	-- Every listed module must have been run by a child.
	for _, name in options.modules do
		if not completed[name] then
			local label = `{name} was never run`
			local detail = `module {name} was listed but no child ran it`
			say(string.format("FAIL  %s\n      %s", label, detail))
			totalFailures += 1
			table.insert(failedChecks, `{name}: {label} -- {detail}`)
		end
	end

	if options.timingsFile and options.writeTimings ~= false and #timings > 0 then
		shard.writeTimings(options.timingsFile, timings)
	end

	return {
		ok = totalFailures == 0,
		passed = totalPassed,
		failures = totalFailures,
		failedChecks = failedChecks,
		timings = timings,
		order = ordered,
		anyGuardFailed = anyGuardFailed,
		anyHomeFailed = anyHomeFailed,
	}
end

return table.freeze(shard)
