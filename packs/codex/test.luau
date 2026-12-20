--!strict
-- The Codex CLI client pack: its launcher validates, reports no spend, has no
-- reader, fills its command template with hardening and without for --bare,
-- resolves through lookup.launcher, and its program is refused by deterministic
-- tools.
--
-- Run from tests/run. No client is started.

local fixtures = require("../../tests/fixtures/sprint/fixture")
local harness = require("@harness")
local launch = require("@workflow/launch")
local lookup = require("@planning/lookup")
local runtime = require("@runtime")
local schema = require("@schema")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

return function(report: Report)
	local pack = schema.load.pack(`{ROOT}/packs/codex`, { person = false })
	local codex = pack and pack.launchers.codex
	report(
		codex ~= nil and codex.spend == false and codex.reader == nil,
		"the codex client pack holds a Codex launcher that reports no spend and has no reader",
		if codex then codex.id else "missing"
	)
	if not codex then
		return
	end

	local values: launch.Values = { prompt = "PROMPT", workspace = "/w", run = "/r", allow = {}, model = "o3" }
	local program, hardened = launch.argv(codex, values)
	local _, bare = launch.argv(codex, values, true)
	local joined, bareJoined = table.concat(hardened, " "), table.concat(bare, " ")
	report(
		program == "codex"
			and string.find(joined, "exec --cd /w --skip-git-repo-check --sandbox workspace-write --model o3 PROMPT", 1, true) == 1
			and string.find(joined, "network_access=false", 1, true) ~= nil
			and string.find(bareJoined, "network_access=false", 1, true) == nil,
		"the Codex launcher fills its template and includes its network-off hardening unless --bare",
		joined
	)

	-- Lookup finds packs/codex when a composed pack declares no codex launcher.
	local f = fixtures.new(nil)
	local resolved = lookup.launcher(f.root, "codex", { brief = f.brief })
	report(
		resolved ~= nil and resolved.id == "codex",
		"lookup.launcher finds packs/codex when the composed pack declares none",
		if resolved then resolved.id else "missing"
	)
	workspace.remove(runtime, f.base)

	-- Forbidden program: deterministic tools refuse codex.
	local programs = harness.programs()
	local tools = workflow.tools(function(_line: string) end)
	local ok, err = pcall(tools.run, "codex", { "--version" }, nil)
	report(
		programs.codex == true and not ok and string.find(tostring(err), "may not start", 1, true) ~= nil,
		"harness.programs() includes codex and deterministic tools refuse it",
		tostring(err)
	)
end
