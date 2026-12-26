--!strict
-- What the operating system knows about processes and drives, which neither
-- runtime exposes: this process's id, whether another process is alive, the
-- name of this machine, and the free space on a drive. One implementation per
-- platform, each asking the system through a command whose exit code or
-- number it reads, never prose meant for a person. What cannot be measured is
-- nil: the caller decides what unknown means, except `running`, which decides
-- for the caller that an unknown answer counts as running.

local types = require("./types")

export type Run = (program: string, args: { string }, options: types.SpawnOptions?) -> types.RunResult

-- What a platform asks the system for directly.
type Platform = {
	pid: () -> number?,
	alive: (pid: number) -> boolean?,
	hostname: () -> string?,
	freeSpace: (path: string) -> number?,
}

export type Host = {
	pid: () -> number?,
	alive: (pid: number) -> boolean?,
	-- Whether the process named `pid` is running; an answer the system cannot
	-- give counts as running, so a live process is never mistaken for gone.
	running: (pid: number) -> boolean,
	-- This machine's name, as the system names it; nil when it cannot say.
	hostname: () -> string?,
	freeSpace: (path: string) -> number?,
}

-- A single-quoted PowerShell string.
local function quoted(text: string): string
	return "'" .. string.gsub(text, "'", "''") .. "'"
end

local function powershell(run: Run, script: string): types.RunResult
	return run("powershell.exe", { "-NoProfile", "-NonInteractive", "-Command", script })
end

local function windows(run: Run): Platform
	return {
		-- PowerShell's parent is the process that started it: this one.
		pid = function(): number?
			local result = powershell(run, '(Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId')
			return if result.ok then tonumber(string.match(result.stdout, "%d+")) else nil
		end,
		alive = function(pid: number): boolean?
			local result = powershell(run, `if (Get-Process -Id {pid} -ErrorAction SilentlyContinue) \{ exit 0 \} else \{ exit 3 \}`)
			if result.code == 0 then
				return true
			elseif result.code == 3 then
				return false
			end
			return nil
		end,
		-- `hostname.exe` itself needs no shell, but running it directly through a
		-- runtime's child process is unproven; PowerShell is already how this
		-- platform asks the system every other question here.
		hostname = function(): string?
			local result = powershell(run, "[System.Environment]::MachineName")
			local name = if result.ok then string.match(result.stdout, "%S+") else nil
			return if name and name ~= "" then name else nil
		end,
		freeSpace = function(path: string): number?
			local result = powershell(run, `([System.IO.DriveInfo]::new({quoted(path)})).AvailableFreeSpace`)
			return if result.ok then tonumber(string.match(result.stdout, "^%s*(%d+)%s*$")) else nil
		end,
	}
end

local function posix(run: Run): Platform
	return {
		-- The shell's parent is the process that started it: this one.
		pid = function(): number?
			local result = run("sh", { "-c", "echo $PPID" })
			return if result.ok then tonumber(string.match(result.stdout, "%d+")) else nil
		end,
		-- `ps -p` exits 0 when the process exists and 1 when it does not.
		alive = function(pid: number): boolean?
			local result = run("ps", { "-p", tostring(pid), "-o", "pid=" })
			if result.code == 0 then
				return true
			elseif result.code == 1 then
				return false
			end
			return nil
		end,
		-- POSIX `df -P` prints a header line, then one line per file system
		-- whose fourth field is the space available, in 1024-byte blocks.
		freeSpace = function(path: string): number?
			local result = run("df", { "-Pk", path })
			if not result.ok then
				return nil
			end
			local lines: { string } = {}
			for line in string.gmatch(result.stdout, "[^\r\n]+") do
				table.insert(lines, line)
			end
			local fields: { string } = {}
			for field in string.gmatch(lines[#lines] or "", "%S+") do
				table.insert(fields, field)
			end
			local blocks = if #lines >= 2 then tonumber(fields[4]) else nil
			return if blocks then blocks * 1024 else nil
		end,
		-- `hostname` prints this machine's name on POSIX, read no differently
		-- than any other command this platform already runs through `run`.
		hostname = function(): string?
			local result = run("hostname", {})
			local name = if result.ok then string.match(result.stdout, "%S+") else nil
			return if name and name ~= "" then name else nil
		end,
	}
end

-- The host for a platform, as the runtime names it, asking through `run`.
-- This process's id and this machine's name are each asked once.
return function(os: string, run: Run): Host
	local host = if string.match(string.lower(os), "^windows") then windows(run) else posix(run)
	local asked, known = false, nil :: number?
	local namedAsked, namedKnown = false, nil :: string?
	return {
		pid = function(): number?
			if not asked then
				asked, known = true, host.pid()
			end
			return known
		end,
		alive = host.alive,
		running = function(pid: number): boolean
			return host.alive(pid) ~= false
		end,
		hostname = function(): string?
			if not namedAsked then
				namedAsked, namedKnown = true, host.hostname()
			end
			return namedKnown
		end,
		freeSpace = host.freeSpace,
	}
end
