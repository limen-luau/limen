--!strict
-- A client that prints a recorded stream and exits with a code, as a client
-- that stopped at its own time limit does. Every argument it is given past
-- the two it reads is printed, one to a line, so a test sees what its
-- launcher passed it.
--
--   lune run tests/fixtures/pull/replay.luau <stream file> <exit code> [argument]...

local runtime = require("@runtime")

local file, code = runtime.args[1], tonumber(runtime.args[2]) or 0
for index = 3, #runtime.args do
	runtime.eprint(`given {runtime.args[index]}`)
end
for line in string.gmatch(runtime.readFile(file), "[^\r\n]+") do
	runtime.print(line)
end
runtime.exit(code)
