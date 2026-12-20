--!strict
-- Runs a client's stream reader as a separate process: one process per
-- session, lock-step line by line. Each line written to the reader's stdin
-- must produce one line on stdout: a JSON array of the events that line
-- produced, possibly empty. Closing the reader closes its stdin and waits
-- for it to exit.

local runtime = require("@runtime")
local types = require("./types")

export type ReaderOptions = {
	-- Human-readable name for the reader in failure messages.
	name: string?,
	-- Maximum seconds to wait for one line's answer.
	timeout: number?,
	cwd: string?,
	env: { [string]: string }?,
}

export type Reader = {
	read: (self: Reader, line: string) -> ({ types.Event }?, string?),
	close: (self: Reader) -> (),
}

local reader = {}

-- Default time limit for a reader to answer one line, in seconds.
reader.DEFAULT_TIMEOUT = 10

local function programOf(command: { string }): (string, { string })
	local program = command[1]
	if program == "lune" and runtime.name == "lune" then
		program = runtime.executable
	end
	local args: { string } = {}
	table.move(command, 2, #command, 1, args)
	return program, args
end

local function preview(text: string): string
	local clean = string.gsub(text, "[\r\n]+", " ")
	if #clean > 120 then
		return string.sub(clean, 1, 120) .. "..."
	end
	return clean
end

-- Starts a reader process for one session. Returns (reader, nil), or
-- (nil, reason) when the process could not be started.
function reader.open(command: { string }, options: ReaderOptions?): (Reader?, string?)
	local label = (options and options.name) or table.concat(command, " ")
	if #command == 0 then
		return nil, `reader {label}: command is empty`
	end
	if runtime.lacks.spawn then
		return nil, `reader {label}: {runtime.name} cannot run a reader process ({runtime.lacks.spawn})`
	end
	local timeout = (options and options.timeout) or reader.DEFAULT_TIMEOUT
	local program, args = programOf(command)
	local okSpawn, spawned = pcall(runtime.spawn, program, args, {
		cwd = options and options.cwd,
		env = options and options.env,
	})
	if not okSpawn then
		return nil, `reader {label} could not start: {tostring(spawned)}`
	end
	local child = spawned :: runtime.Child
	local closed = false
	local failedReason: string? = nil

	local function finish(killFirst: boolean)
		if closed then
			return
		end
		closed = true
		if killFirst then
			pcall(child.kill, child)
		else
			pcall(child.closeStdin, child)
		end
		local cancel = runtime.after(timeout, function()
			pcall(child.kill, child)
		end)
		pcall(child.wait, child)
		cancel()
	end

	local handle: Reader = {
		read = function(_self: Reader, line: string): ({ types.Event }?, string?)
			if failedReason then
				return nil, failedReason
			end
			if closed then
				return nil, `reader {label} is closed`
			end
			local clean = string.gsub(line, "\r?\n$", "")
			local timedOut = false
			local cancel = runtime.after(timeout, function()
				timedOut = true
				pcall(child.kill, child)
			end)
			local writeOk = pcall(child.write, child, clean .. "\n")
			if not writeOk then
				cancel()
				closed = true
				local waitOk, status = pcall(child.wait, child)
				local code = if waitOk and typeof(status) == "table" then ` with {(status :: any).code}` else ""
				failedReason = if timedOut
					then `reader {label} did not answer within {timeout} second(s)`
					else `reader {label} exited{code} before answering`
				return nil, failedReason
			end
			local readOk, answer = pcall(child.readLine, child)
			cancel()
			if timedOut then
				closed = true
				pcall(child.wait, child)
				failedReason = `reader {label} did not answer within {timeout} second(s)`
				return nil, failedReason
			end
			if not readOk or answer == nil then
				closed = true
				local waitOk, status = pcall(child.wait, child)
				local code = if waitOk and typeof(status) == "table" then ` with {(status :: any).code}` else ""
				failedReason = `reader {label} exited{code} before answering`
				return nil, failedReason
			end
			local trimmed = string.match(answer :: string, "^%s*(.-)%s*$") or ""
			if string.sub(trimmed, 1, 1) ~= "[" then
				finish(true)
				failedReason = `reader {label} printed a line that is not a JSON array: {preview(answer :: string)}`
				return nil, failedReason
			end
			local decodeOk, decoded = pcall(runtime.jsonDecode, trimmed)
			if not decodeOk or typeof(decoded) ~= "table" then
				finish(true)
				failedReason = `reader {label} printed a line that is not a JSON array: {preview(answer :: string)}`
				return nil, failedReason
			end
			return decoded :: { types.Event }, nil
		end,
		close = function(_self: Reader)
			finish(false)
		end,
	}
	return handle, nil
end

return table.freeze(reader)
