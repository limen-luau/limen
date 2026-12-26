--!strict
-- The runtime interface on Lute.
--
-- Lute 1.0.0 starts a child only through `process.run`, which returns after the
-- child exits and takes nothing for its stdin. So `spawn` is listed in `lacks`
-- and raises; `run` covers the rest. docs/runtimes.md has the measurement.

local crypto = require("@lute/crypto")
-- @lute/fs, not @std/fs: the type definitions `lute setup` writes for @std/fs
-- require a folder it does not write.
local fs = require("@lute/fs")
local io = require("@lute/io")
local json = require("@std/json")
local net = require("@lute/net")
local process = require("@lute/process")
local system = require("@lute/system")
local task = require("@lute/task")

local host = require("./host")
local shared = require("./json")
local types = require("./types")

type Runtime = types.Runtime

local LACKS_SPAWN = "Lute 1.0.0 runs a child only through process.run, which returns after the child exits"
local LACKS_TOML = "Lute 1.0.0 has no TOML decoder"

-- Lute's decoder marks objects with a hidden key and returns a sentinel for
-- null. Callers get plain tables and nil, as on Lune.
local function plain(value: unknown): unknown
	if value == json.null then
		return nil
	end
	if typeof(value) ~= "table" then
		return value
	end
	local out = {}
	for key, item in value :: { [unknown]: unknown } do
		if typeof(key) == "string" or typeof(key) == "number" then
			out[key] = plain(item)
		end
	end
	return out
end

-- Lute's io.read returns whatever stdin has ready, which may be several lines
-- or part of one, and raises at end of input. This cuts it into lines.
local pending = ""
local stdinClosed = false
local function readLine(): string?
	while true do
		local at = string.find(pending, "\n", 1, true)
		if at then
			local line = string.sub(pending, 1, at - 1)
			pending = string.sub(pending, at + 1)
			return (string.gsub(line, "\r$", ""))
		end
		if stdinClosed then
			if pending == "" then
				return nil
			end
			local rest = pending
			pending = ""
			return (string.gsub(rest, "\r$", ""))
		end
		local ok, chunk = pcall(io.read)
		if not ok or chunk == "" then
			stdinClosed = true
		else
			pending ..= chunk
		end
	end
end

-- Removes a directory and everything in it, as Lune's removeDir does.
local function removeDir(path: string)
	for _, entry in fs.listdir(path) do
		local child = path .. "/" .. entry.name
		if entry.type == "dir" then
			removeDir(child)
		else
			fs.remove(child)
		end
	end
	fs.rmdir(path)
end

local isWindows = string.match(string.lower(system.os), "^windows") ~= nil

local function processEnv(name: string): string?
	local value = process.env[name]
	if value ~= nil then
		return value
	end
	if isWindows then
		local wanted = string.lower(name)
		for key, entry in process.env do
			if string.lower(key) == wanted then
				return entry
			end
		end
	end
	return nil
end

local function envLookup(env: { [string]: string }?, name: string): string?
	if env then
		local direct = env[name]
		if direct ~= nil then
			return direct
		end
		if isWindows then
			local wanted = string.lower(name)
			for key, value in env do
				if string.lower(key) == wanted then
					return value
				end
			end
		end
	end
	return processEnv(name)
end

local function isExecutableFile(path: string): boolean
	if not fs.exists(path) then
		return false
	end
	local ok, kind = pcall(fs.type, path)
	return ok and (kind == "file" or kind == "link")
end

-- Resolves a bare program name against `env`'s PATH (and PATHEXT on Windows)
-- so a child finds tools on a modified PATH the way a shell does.
local function resolve(program: string, env: { [string]: string }?): string
	if not isWindows then
		local envPath = if env then env.PATH else nil
		if not string.find(program, "/") and envPath then
			for dir in string.gmatch(envPath, "[^:]+") do
				if dir ~= "" then
					local clean = if dir == "/" then "" else string.gsub(dir, "/+$", "")
					local candidate = `{clean}/{program}`
					if isExecutableFile(candidate) then
						return candidate
					end
				end
			end
		end
		return program
	end
	if string.find(program, "[/\\]") then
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
				local candidate = (string.gsub(`{dir}/{program}{extension}`, "/", "\\"))
				if isExecutableFile(candidate) then
					return candidate
				end
			end
		end
	end
	return program
end

local function run(program: string, args: { string }, options: types.SpawnOptions?): types.RunResult
	local env = options and options.env
	local resolved = resolve(program, env)
	local argv: { string }
	local lowered = string.lower(resolved)
	if isWindows and (string.sub(lowered, -4) == ".cmd" or string.sub(lowered, -4) == ".bat") then
		local comspec = envLookup(env, "ComSpec") or "cmd.exe"
		argv = { comspec, "/d", "/c", "call", (string.gsub(resolved, "/", "\\")) }
		table.move(args, 1, #args, 6, argv)
	else
		argv = { resolved }
		table.move(args, 1, #args, 2, argv)
	end
	local result = process.run(argv, {
		cwd = options and options.cwd,
		env = env,
	})
	return { ok = result.ok, code = result.exitcode, stdout = result.stdout, stderr = result.stderr }
end

local hosted = host(system.os, run)

local runtime: Runtime = {
	name = "lute",
	version = "1.0.0",
	os = if isWindows then "windows" else string.lower(system.os),
	executable = (string.gsub(process.execPath(), "\\", "/")),
	lacks = {
		spawn = LACKS_SPAWN,
		childStdin = "Lute 1.0.0's process.run takes no stdin for the child, and leaves the child's stdin open and empty",
		stderr = "Lute 1.0.0 has no stderr writer; eprint writes to stdout",
		toml = LACKS_TOML,
	},

	-- Lute's args start with the script path; Lune's, and this interface's, do not.
	args = table.move(process.args, 2, #process.args, 1, {}),
	exit = function(code: number): never
		return process.exit(code)
	end,
	-- Lute 1.0.0 has no stdout writer that works everywhere. io.write is prompt on
	-- a pipe or terminal but never returns when stdout is a file; print works on a
	-- file but holds everything until exit on a pipe. A stdio server needs the
	-- pipe, so this is io.write: pipe a Lute run through `cat` to capture it.
	print = function(text: string)
		io.write(text .. "\n")
	end,
	eprint = function(text: string)
		-- Lute 1.0.0 has no stderr writer.
		io.write(text .. "\n")
	end,
	sleep = function(seconds: number)
		task.wait(seconds)
	end,
	clock = os.clock,
	defer = function(fn: () -> ())
		task.spawn(fn)
	end,
	-- Lute 1.0.0 has no task.cancel: a cancelled call is skipped, but its
	-- timer still runs out before the process can exit.
	after = function(seconds: number, fn: () -> ()): () -> ()
		local cancelled = false
		task.delay(seconds, function()
			if not cancelled then
				fn()
			end
		end)
		return function()
			cancelled = true
		end
	end,

	run = run,
	spawn = function(_program: string, _args: { string }, _options: types.SpawnOptions?): types.Child
		error("unsupported: " .. LACKS_SPAWN, 2)
	end,

	readLine = readLine,

	serve = function(port: number, handler: (types.Request) -> types.Response): types.Server
		local server = net.server.serve({
			hostname = "127.0.0.1",
			port = port,
			handler = function(request)
				local response = handler({
					method = request.method,
					path = request.path,
					headers = request.headers,
					body = request.body,
				})
				return { status = response.status, headers = response.headers, body = response.body }
			end,
		})
		return {
			port = server.port,
			stop = function(_self: types.Server)
				server.close()
			end,
		}
	end,
	request = function(url: string, options: types.RequestOptions?): types.Response
		local response = net.client.request(url, {
			method = options and options.method,
			headers = options and options.headers,
			body = options and options.body,
		})
		local headers: { [string]: string } = {}
		for key, value in response.headers do
			headers[string.lower(key)] = value
		end
		return { status = response.status, headers = headers, body = response.body }
	end,

	cwd = process.cwd,
	env = processEnv,
	setEnv = function(name: string, value: string)
		process.env[name] = value
	end,
	tempDir = function(): string
		return (string.gsub(system.tmpdir(), "\\", "/"))
	end,

	readFile = function(path: string): string
		local file = fs.open(path, "r")
		local contents = fs.read(file)
		fs.close(file)
		return contents
	end,
	writeFile = function(path: string, contents: string)
		local file = fs.open(path, "w+")
		fs.write(file, contents)
		fs.close(file)
	end,
	-- Lute 1.0.0's append mode does not create a missing file, so one is made
	-- empty first, as this interface promises.
	appendFile = function(path: string, contents: string)
		if not fs.exists(path) then
			local created = fs.open(path, "w+")
			fs.close(created)
		end
		local file = fs.open(path, "a")
		fs.write(file, contents)
		fs.close(file)
	end,
	listDir = function(path: string): { string }
		local names = {}
		for _, entry in fs.listdir(path) do
			table.insert(names, entry.name)
		end
		table.sort(names)
		return names
	end,
	isFile = function(path: string): boolean
		return fs.exists(path) and fs.type(path) == "file"
	end,
	isDir = function(path: string): boolean
		return fs.exists(path) and fs.type(path) == "dir"
	end,
	makeDir = function(path: string)
		fs.mkdir(path)
	end,
	removeFile = function(path: string)
		fs.remove(path)
	end,
	removeDir = removeDir,
	-- Lute 1.0.0 has no rename, so the system's own move does it: on Windows
	-- `move /y`, which replaces the target in one step, elsewhere `mv -f`.
	rename = function(from: string, to: string)
		-- Lute 1.0.0 names Windows "Windows_NT", though its definitions say "windows".
		local argv = if string.match(string.lower(system.os), "^windows")
			then { "cmd", "/c", "move", "/y", (string.gsub(from, "/", "\\")), (string.gsub(to, "/", "\\")) }
			else { "mv", "-f", from, to }
		local result = process.run(argv)
		if not result.ok then
			error(`could not move {from} to {to}: {result.stderr}{result.stdout}`, 2)
		end
	end,
	modified = function(path: string): number
		return fs.stat(path).modified:toSeconds()
	end,

	pid = hosted.pid,
	alive = hosted.alive,
	running = hosted.running,
	hostname = hosted.hostname,
	freeSpace = hosted.freeSpace,
	-- Lute 1.0.0 has no wall clock with a fraction; os.time counts whole seconds.
	now = function(): number
		return os.time()
	end,

	jsonDecode = function(text: string): unknown
		return plain(json.deserialize(text))
	end,
	tomlDecode = function(_text: string): unknown
		error("unsupported: " .. LACKS_TOML, 2)
	end,
	jsonEncode = shared.encode,
	jsonArray = shared.array,
	jsonNull = shared.null,

	sha256 = function(data: string): string
		local digest = crypto.digest(crypto.hash.sha256, data)
		local hex = table.create(buffer.len(digest))
		for i = 0, buffer.len(digest) - 1 do
			hex[i + 1] = string.format("%02x", buffer.readu8(digest, i))
		end
		return table.concat(hex)
	end,
}

return runtime
