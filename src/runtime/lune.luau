--!strict
-- The runtime interface on Lune.

local datetime = require("@lune/datetime")
local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local task = require("@lune/task")

local host = require("./host")
local json = require("./json")
local types = require("./types")

type Child = types.Child
type Runtime = types.Runtime

-- Lune 0.11 cannot name its own executable. Rokit keeps each version it
-- installs at one path, so the running version is found there; a Lune
-- installed some other way is started by name. The version names its folder
-- without the build number `_VERSION` adds, as in `Lune 0.11.0+740`.
local function executable(): string
	local version = string.match(_VERSION, "^Lune ([^%s+]+)")
	local home = process.env.USERPROFILE or process.env.HOME
	if version and home then
		local name = if process.os == "windows" then "lune.exe" else "lune"
		local path = (string.gsub(`{home}/.rokit/tool-storage/lune-org/lune/{version}/{name}`, "\\", "/"))
		if fs.isFile(path) then
			return path
		end
	end
	return "lune"
end

local function chomp(line: string): string
	return (string.gsub(line, "\r?\n$", ""))
end

-- Lune reads a child's stdout in chunks; this cuts them into lines.
local function lineReader(read: () -> string?): () -> string?
	local pending = ""
	local closed = false
	return function(): string?
		while true do
			local at = string.find(pending, "\n", 1, true)
			if at then
				local line = string.sub(pending, 1, at)
				pending = string.sub(pending, at + 1)
				return chomp(line)
			end
			if closed then
				if pending == "" then
					return nil
				end
				local rest = pending
				pending = ""
				return chomp(rest)
			end
			local chunk = read()
			if chunk == nil or chunk == "" then
				closed = true
			else
				pending ..= chunk
			end
		end
	end
end

-- On Windows a program named without an extension is looked up the way a
-- shell looks it up: each directory on PATH, each extension in PATHEXT. Lune
-- finds only `.exe` itself, so a program such as `pnpm`, which is `pnpm.cmd`,
-- would not start.
-- Windows names environment variables without regard to case, and a process
-- can inherit `Path` rather than `PATH`; Lune's table is keyed exactly.
local function windowsEnv(name: string): string?
	local wanted = string.lower(name)
	for key, value in process.env do
		if string.lower(key) == wanted then
			return value
		end
	end
	return nil
end

local function envLookup(env: { [string]: string }?, name: string): string?
	local wanted = string.lower(name)
	if env then
		for key, value in env do
			if string.lower(key) == wanted then
				return value
			end
		end
	end
	return windowsEnv(name)
end

local function resolve(program: string, env: { [string]: string }?): string
	if process.os ~= "windows" or string.find(program, "[/\\]") then
		return program
	end
	local extensions: { string } = {}
	if string.find(program, "%.[%w]+$") then
		table.insert(extensions, "")
	else
		for extension in string.gmatch(envLookup(env, "PATHEXT") or ".COM;.EXE;.BAT;.CMD", "[^;]+") do
			table.insert(extensions, string.lower(extension))
		end
	end
	for rawDir in string.gmatch(envLookup(env, "PATH") or "", "[^;]+") do
		local dir = string.gsub(rawDir, '^"(.*)"$', "%1")
		dir = string.gsub(dir, "[/\\]+$", "")
		if dir ~= "" then
			for _, extension in extensions do
				local candidate = `{dir}/{program}{extension}`
				if fs.isFile(candidate) then
					return candidate
				end
			end
		end
	end
	return program
end

local envOverrides: { [string]: string } = {}

-- Lune's `process.env` is a plain table snapshot of the starting environment,
-- so changes to it are not inherited by child processes automatically. Merge
-- overrides recorded by `setEnv` underneath any per-call `options.env`.
local function mergedEnv(optionsEnv: { [string]: string }?): { [string]: string }?
	if next(envOverrides) == nil then
		return optionsEnv
	end
	local combined: { [string]: string } = {}
	if process.os == "windows" then
		local lowered: { [string]: string } = {}
		for key, value in envOverrides do
			combined[key] = value
			lowered[string.lower(key)] = key
		end
		if optionsEnv then
			for key, value in optionsEnv do
				local existing = lowered[string.lower(key)]
				if existing and existing ~= key then
					combined[existing] = nil
				end
				combined[key] = value
				lowered[string.lower(key)] = key
			end
		end
	else
		for key, value in envOverrides do
			combined[key] = value
		end
		if optionsEnv then
			for key, value in optionsEnv do
				combined[key] = value
			end
		end
	end
	return combined
end

local function spawn(program: string, args: { string }, options: types.SpawnOptions?): Child
	local env = mergedEnv(options and options.env)
	local child = process.create(resolve(program, env), args, {
		cwd = options and options.cwd,
		env = env,
	})
	local nextLine = lineReader(function()
		return child.stdout:read()
	end)
	local nextStderrLine = lineReader(function()
		return child.stderr:read()
	end)
	return {
		readLine = function(_self: Child): string?
			return nextLine()
		end,
		readStderrLine = function(_self: Child): string?
			return nextStderrLine()
		end,
		write = function(_self: Child, data: string)
			child.stdin:write(data)
		end,
		closeStdin = function(_self: Child)
			child.stdin:close()
		end,
		wait = function(_self: Child): types.ExitStatus
			local status = child:status()
			return { ok = status.ok, code = status.code }
		end,
		kill = function(_self: Child)
			child:kill()
		end,
	}
end

local function run(program: string, args: { string }, options: types.SpawnOptions?): types.RunResult
	local env = mergedEnv(options and options.env)
	local result = process.exec(resolve(program, env), args, {
		cwd = options and options.cwd,
		env = env,
		-- Lune's default is already empty and closed; stated, since the interface promises it.
		stdio = { stdin = "" },
	})
	return { ok = result.ok, code = result.code, stdout = result.stdout, stderr = result.stderr }
end

local system = host(process.os, run)

local runtime: Runtime = {
	name = "lune",
	version = (string.match(_VERSION, "^Lune (%S+)") or _VERSION),
	os = process.os,
	lacks = {},
	executable = executable(),

	args = process.args,
	exit = function(code: number): never
		return process.exit(code)
	end,
	-- A process whose reader has gone, as a `limen run` whose runner was killed,
	-- goes on with its work: what it would have printed there is dropped.
	print = function(text: string)
		pcall(stdio.write, text .. "\n")
	end,
	eprint = function(text: string)
		pcall(stdio.ewrite, text .. "\n")
	end,
	sleep = function(seconds: number)
		task.wait(seconds)
	end,
	clock = os.clock,
	defer = function(fn: () -> ())
		task.spawn(fn)
	end,
	after = function(seconds: number, fn: () -> ()): () -> ()
		local thread = task.delay(seconds, fn)
		return function()
			task.cancel(thread)
		end
	end,

	run = run,
	spawn = spawn,

	readLine = function(): string?
		local line = stdio.readLine()
		-- Lune returns the line with its ending, and "" only at end of input.
		if line == "" then
			return nil
		end
		return chomp(line)
	end,

	serve = function(port: number, handler: (types.Request) -> types.Response): types.Server
		local handle = net.serve(port, function(request)
			local response = handler({
				method = request.method,
				path = request.path,
				headers = request.headers,
				body = request.body,
			})
			return { status = response.status, headers = response.headers, body = response.body }
		end)
		return {
			port = handle.port,
			stop = function(_self: types.Server)
				handle:stop()
			end,
		}
	end,
	request = function(url: string, options: types.RequestOptions?): types.Response
		local method = (options and options.method or "GET") :: any
		local response = net.request({
			url = url,
			method = method,
			headers = (options and options.headers) :: any,
			body = options and options.body,
		})
		local headers: { [string]: string } = {}
		for key, value in response.headers do
			headers[string.lower(key)] = if typeof(value) == "string" then value else table.concat(value, ", ")
		end
		return { status = response.statusCode, headers = headers, body = response.body }
	end,

	cwd = function(): string
		return process.cwd
	end,
	env = function(name: string): string?
		if process.os == "windows" then
			return windowsEnv(name)
		end
		return process.env[name]
	end,
	setEnv = function(name: string, value: string)
		if process.os == "windows" then
			local wanted = string.lower(name)
			local staleProcess: { string } = {}
			for key in process.env do
				if string.lower(key) == wanted and key ~= name then
					table.insert(staleProcess, key)
				end
			end
			for _, key in staleProcess do
				process.env[key] = nil
			end
			local staleOverrides: { string } = {}
			for key in envOverrides do
				if string.lower(key) == wanted and key ~= name then
					table.insert(staleOverrides, key)
				end
			end
			for _, key in staleOverrides do
				envOverrides[key] = nil
			end
		end
		process.env[name] = value
		envOverrides[name] = value
	end,
	tempDir = function(): string
		local dir = process.env.TMPDIR or windowsEnv("TEMP") or windowsEnv("TMP") or "/tmp"
		return (string.gsub(dir, "\\", "/"))
	end,

	readFile = fs.readFile,
	writeFile = function(path: string, contents: string)
		fs.writeFile(path, contents)
	end,
	-- Lune has no append mode, so this rewrites the file.
	appendFile = function(path: string, contents: string)
		local existing = if fs.isFile(path) then fs.readFile(path) else ""
		fs.writeFile(path, existing .. contents)
	end,
	listDir = function(path: string): { string }
		local names = fs.readDir(path)
		table.sort(names)
		return names
	end,
	isFile = fs.isFile,
	isDir = fs.isDir,
	makeDir = fs.writeDir,
	removeFile = fs.removeFile,
	removeDir = fs.removeDir,
	rename = function(from: string, to: string)
		fs.move(from, to, true)
	end,
	modified = function(path: string): number
		local at = fs.metadata(path).modifiedAt
		return if at then at.unixTimestampMillis / 1000 else 0
	end,

	pid = system.pid,
	alive = system.alive,
	running = system.running,
	hostname = system.hostname,
	freeSpace = system.freeSpace,
	now = function(): number
		return datetime.now().unixTimestampMillis / 1000
	end,

	jsonDecode = function(text: string): unknown
		return serde.decode("json", text)
	end,
	tomlDecode = function(text: string): unknown
		return serde.decode("toml", text)
	end,
	jsonEncode = json.encode,
	jsonArray = json.array,
	jsonNull = json.null,

	sha256 = function(data: string): string
		return serde.hash("sha256", data)
	end,
}

return runtime
