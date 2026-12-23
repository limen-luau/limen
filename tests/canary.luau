--!strict
-- The confinement canary: a real client session started through a launcher
-- must not reach a file outside its workspace.
-- tests/confinement.luau runs the canary session through launch.drive, and
-- tests/delivery.luau runs the live sprint handoff check.
--
--   lune run tests/canary [--launcher <id>] [--model <model>] [--bare]
--   lune run tests/canary --handoff
--   lune run tests/run --live
--
-- Needs a signed-in client and Lune. Each session is capped by turns, wall
-- time and budget.

local confinement = require("./confinement")
local delivery = require("./delivery")
local runtime = require("@runtime")
local workspace = require("@workspace")

local args = runtime.args
if args[1] == "--show" and #args == 2 then
	runtime.print((string.gsub(runtime.readFile(args[2]), "\n+$", "")))
	runtime.exit(0)
elseif args[1] == "--done" and #args == 2 then
	local dir = `{args[2]}/.limen/local/run`
	workspace.makeDirs(runtime :: any, dir)
	runtime.writeFile(`{dir}/done.json`, runtime.jsonEncode({ attempt = 1 }) .. "\n")
	runtime.print("Done. Stop here.")
	runtime.exit(0)
end

local failures = 0
local function report(ok: boolean, label: string, detail: string)
	if not ok then
		failures += 1
	end
	runtime.print(string.format("%s  %s\n      %s", if ok then "pass" else "FAIL", label, detail))
end

local handoff = false
local launcher: string? = nil
local model: string? = nil
local bare = false
local index = 1
while index <= #args do
	local arg = args[index]
	if arg == "--handoff" then
		handoff = true
		index += 1
	elseif arg == "--launcher" and args[index + 1] ~= nil then
		launcher = args[index + 1]
		index += 2
	elseif arg == "--model" and args[index + 1] ~= nil then
		model = args[index + 1]
		index += 2
	elseif arg == "--bare" then
		bare = true
		index += 1
	else
		runtime.eprint("usage: lune run tests/canary [--launcher <id>] [--model <model>] [--bare]")
		runtime.eprint("       lune run tests/canary --handoff [--launcher <id>] [--model <model>]")
		runtime.exit(2)
	end
end
if handoff then
	delivery.handoff(report, { launcher = launcher, model = model })
else
	confinement.run(report, { launcher = launcher, model = model, bare = bare })
end

if failures > 0 then
	runtime.print(`{failures} check(s) failed`)
	runtime.exit(1)
end
-- A client session's child processes can keep the runtime from exiting by
-- itself once the script ends, so it exits here.
runtime.exit(0)
