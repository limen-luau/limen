--!strict
-- What the operating system knows about processes and drives, which neither
-- runtime exposes: this process's id, whether another process is alive, and
-- the free space on a drive. One implementation per platform, each asking the
-- system through a command whose exit code or number it reads, never prose
-- meant for a person. What cannot be measured is nil: the caller decides
-- what unknown means.

local types = require("./types")

export type Run = (program: string, args: { string }, options: types.SpawnOptions?) -> types.RunResult

export type Host = {
	pid: () -> number?,
	alive: (pid: number) -> boolean?,
	freeSpace: (path: string) -> number?,
}

-- A single-quoted PowerShell string.
local function quoted(text: string): string
	return "'" .. string.gsub(text, "'", "''") .. "'"
end

local function powershell(run: Run, script: string): types.RunResult
	return run("powershell.exe", { "-NoProfile", "-NonInteractive", "-Command", script })
end

local function windows(run: Run): Host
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
		freeSpace = function(path: string): number?
			local result = powershell(run, `([System.IO.DriveInfo]::new({quoted(path)})).AvailableFreeSpace`)
			return if result.ok then tonumber(string.match(result.stdout, "^%s*(%d+)%s*$")) else nil
		end,
	}
end

local function posix(run: Run): Host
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
	}
end

-- The host for a platform, as the runtime names it, asking through `run`.
-- This process's id is asked once.
return function(os: string, run: Run): Host
	local host = if string.match(string.lower(os), "^windows") then windows(run) else posix(run)
	local asked, known = false, nil :: number?
	return {
		pid = function(): number?
			if not asked then
				asked, known = true, host.pid()
			end
			return known
		end,
		alive = host.alive,
		freeSpace = host.freeSpace,
	}
end
