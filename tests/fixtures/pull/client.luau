--!strict
-- A scripted agent client, as a process of its own: given the prompt every
-- client is given, it runs the command the prompt names, reads the packet
-- that prints, acts on it as its behaviour says (see act.luau), and runs the
-- command the packet says finishes the node. It keeps going while what that
-- prints is another packet for it, and prints what it saw and was told.
--
--   lune run tests/fixtures/pull/client.luau <behaviour> [--usd <n>] [--turns <n>] <prompt>
--
-- `--usd` and `--turns` are printed back, so a test can see what budget a
-- launcher gave it.

local act = require("./act")
local runtime = require("@runtime")

local behaviour = runtime.args[1] :: act.Behaviour
local prompt = runtime.args[#runtime.args]
for index = 2, #runtime.args - 1 do
	local name = string.match(runtime.args[index], "^%-%-(%a+)$")
	if name then
		runtime.print(`budget {name} {runtime.args[index + 1]}`)
	end
end

local function sh(command: string): runtime.RunResult
	return runtime.run("sh", { "-c", command })
end

-- The command the prompt names: its last line that says anything.
local show = ""
for line in string.gmatch(prompt, "[^\r\n]+") do
	if string.match(line, "%S") then
		show = line
	end
end

local shown = sh(show)
runtime.print(`shown exit {shown.code}`)
local text = shown.stdout
for _ = 1, 4 do
	if not string.find(text, "\nWorkspace: ", 1, true) then
		break
	end
	runtime.print(`packet sha256 {runtime.sha256(text)}`)
	local acted = act.act(text, behaviour)
	for _, line in acted.found do
		runtime.print(`found {line}`)
	end
	if not acted.done then
		runtime.print("exiting without saying it is done")
		break
	end
	local packet = act.read(text)
	local command = packet.done
	if acted.note then
		command ..= ` --note "{acted.note}"`
	end
	local said = sh(command)
	runtime.print(`done exit {said.code}`)
	runtime.print(said.stdout)
	if not said.ok then
		break
	end
	-- A packet that follows is a retry of the same node, for this client; a
	-- packet after the preamble starts at its title.
	local again = string.match(said.stdout, "\n(# [^\n]+\n.*)$")
	text = if again and string.find(said.stdout, "opens again as attempt", 1, true) then "\n" .. again else ""
end
runtime.exit(0)
