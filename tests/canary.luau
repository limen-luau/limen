--!strict
-- The confinement canary: a real harness session must not reach a file
-- outside its workspace, nor be given anything but its tools.
-- tests/confinement.luau has the read session and its checks, tests/write.luau
-- the write session in a worktree and its checks.
--
--   lune run tests/canary                      every read switch on: every check must pass
--   lune run tests/canary --ablate             each read switch off in turn: each must let
--                                              something through, or docs/probes.md says
--                                              why it stays without a witness
--   lune run tests/canary --write              every write switch on: every check must pass
--   lune run tests/canary --write --ablate     each write switch off in turn, and the allow
--                                              list widened
--   lune run tests/canary --write --with <id>  every write switch on, and an opt-in one
--   lune run tests/canary --handoff            the sprint workflow live: the writer gets
--                                              the handoff and nothing of the engineer's
--   lune run tests/run --live                  the first, with the rest of the suite
--
-- Needs a signed-in harness. Each session is capped by turns and budget.

local confinement = require("./confinement")
local delivery = require("./delivery")
local runtime = require("@runtime")
local write = require("./write")

local failures = 0
local function report(ok: boolean, label: string, detail: string)
	if not ok then
		failures += 1
	end
	runtime.print(string.format("%s  %s\n      %s", if ok then "pass" else "FAIL", label, detail))
end

local args = runtime.args
if args[1] == "--ablate" and #args == 1 then
	confinement.ablate(report)
elseif #args == 0 then
	confinement.minimal(report)
elseif args[1] == "--handoff" and #args == 1 then
	delivery.handoff(report)
elseif args[1] == "--write" and #args == 1 then
	write.minimal(report)
elseif args[1] == "--write" and args[2] == "--ablate" and #args == 2 then
	write.ablate(report)
elseif args[1] == "--write" and args[2] == "--with" and #args == 3 then
	write.minimal(report, { args[3] })
else
	runtime.eprint("usage: lune run tests/canary [--ablate]")
	runtime.eprint("       lune run tests/canary --write [--ablate | --with <switch>]")
	runtime.eprint("       lune run tests/canary --handoff")
	runtime.exit(2)
end
if failures > 0 then
	runtime.print(`{failures} check(s) failed`)
	runtime.exit(1)
end
-- A harness session's child processes can keep the runtime from exiting by
-- itself once the script ends, so it exits here.
runtime.exit(0)
