--!strict
-- The one interface every runtime implementation provides. Nothing outside
-- src/runtime/ sees a runtime's own modules; it sees this.

export type ExitStatus = {
	ok: boolean,
	code: number,
}

export type RunResult = {
	ok: boolean,
	code: number,
	stdout: string,
	stderr: string,
}

-- A running child process. `readLine` yields until the child writes a whole
-- line, and returns nil once its stdout closes.
export type Child = {
	readLine: (self: Child) -> string?,
	readStderrLine: ((self: Child) -> string?)?,
	write: (self: Child, data: string) -> (),
	closeStdin: (self: Child) -> (),
	wait: (self: Child) -> ExitStatus,
	kill: (self: Child) -> (),
}

export type SpawnOptions = {
	cwd: string?,
	env: { [string]: string }?,
}

export type Request = {
	method: string,
	path: string,
	headers: { [string]: string },
	body: string,
}

export type Response = {
	status: number,
	headers: { [string]: string }?,
	body: string,
}

export type Server = {
	port: number,
	stop: (self: Server) -> (),
}

export type RequestOptions = {
	method: string?,
	headers: { [string]: string }?,
	body: string?,
}

-- A capability a runtime may lack. An implementation that lacks one says so
-- here and raises `unsupported` from the function, rather than imitating it.
export type Capability = "spawn" | "childStdin" | "stderr" | "toml"

export type Runtime = {
	name: "lune" | "lute",
	version: string,
	-- Operating system reported by the runtime ("windows", "macos", "linux", ...).
	os: string,
	-- The program running this script, by its path, so a child started from
	-- any directory runs this runtime and not whichever one that directory pins.
	executable: string,
	lacks: { [Capability]: string },

	args: { string },
	exit: (code: number) -> never,
	print: (text: string) -> (),
	-- Writes a line to stderr. A runtime that lacks `stderr` writes it to stdout,
	-- so a process whose stdout carries a protocol must not call it there.
	eprint: (text: string) -> (),
	sleep: (seconds: number) -> (),
	clock: () -> number,
	defer: (fn: () -> ()) -> (),
	-- Calls `fn` after `seconds`, unless the returned function is called first.
	after: (seconds: number, fn: () -> ()) -> () -> (),

	-- Run a program to completion and collect its output. The child's stdin is
	-- empty and closed, except on a runtime that lacks `childStdin`, where it
	-- stays open and a child that reads it never finishes.
	run: (program: string, args: { string }, options: SpawnOptions?) -> RunResult,
	-- Start a program and talk to it while it runs.
	spawn: (program: string, args: { string }, options: SpawnOptions?) -> Child,

	-- Read one line of this process's stdin, without its line ending; nil at end of input.
	readLine: () -> string?,

	serve: (port: number, handler: (Request) -> Response) -> Server,
	request: (url: string, options: RequestOptions?) -> Response,

	-- The working directory this process started in.
	cwd: () -> string,
	-- An environment variable of this process, or nil when it is unset.
	env: (name: string) -> string?,
	-- Sets an environment variable of this process so `env` reads it and child
	-- processes started through `run` and `spawn` inherit it.
	setEnv: (name: string, value: string) -> (),
	-- The system's directory for temporary files, `/`-separated.
	tempDir: () -> string,

	readFile: (path: string) -> string,
	writeFile: (path: string, contents: string) -> (),
	-- Adds to the end of a file, creating it if needed.
	appendFile: (path: string, contents: string) -> (),
	listDir: (path: string) -> { string },
	isFile: (path: string) -> boolean,
	isDir: (path: string) -> boolean,
	makeDir: (path: string) -> (),
	removeFile: (path: string) -> (),
	removeDir: (path: string) -> (),
	-- Moves a file over another in one step, so a reader sees the old file or
	-- the new one and never half of either.
	rename: (from: string, to: string) -> (),
	-- When a file was last changed, in seconds since the Unix epoch.
	modified: (path: string) -> number,

	-- This process's id; nil when the system cannot say.
	pid: () -> number?,
	-- Whether a process with this id is running; nil when the system cannot say.
	alive: (pid: number) -> boolean?,
	-- Whether a process with this id is running, treating an unknown answer
	-- as running so a live process is never mistaken for gone.
	running: (pid: number) -> boolean,
	-- This machine's name; nil when the system cannot say.
	hostname: () -> string?,
	-- The bytes free to this user on the drive that holds `path`; nil when the
	-- system cannot say.
	freeSpace: (path: string) -> number?,
	-- Seconds since the Unix epoch, with a fraction where the runtime has one.
	now: () -> number,

	jsonDecode: (text: string) -> unknown,
	-- Decodes TOML text into plain tables. Raises `unsupported` on a runtime that lacks `toml`.
	tomlDecode: (text: string) -> unknown,
	-- One line of JSON, the same bytes on every runtime: object keys sorted, and
	-- an empty table encoded as `{}` unless `jsonArray` marked it.
	jsonEncode: (value: unknown) -> string,
	-- Marks a table as an array, so it encodes as `[]` when empty.
	jsonArray: <T>(items: { T }) -> { T },
	-- Encodes as JSON null, where a value must be present and null.
	jsonNull: unknown,

	-- SHA-256 of `data`, as lowercase hex.
	sha256: (data: string) -> string,
}

return nil
