--!strict
-- The versions-agree check plug: verifies that every declared manifest file in
-- the worktree names the same version under the configured scheme.
--
--   lune run packs/versions/versions-agree.luau <snapshot.json | repo-dir> <settings.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local declared = require("./declared")
local runtime = require("@runtime")
local schemes = require("./schemes")

local worktree, settings = declared.loadContext()
local entries, findings = declared.readAll(worktree, settings)

if #findings > 0 then
	runtime.print(`{#findings} problem(s) reading declared version(s): {findings[1]}`)
	for _, finding in findings do
		runtime.print(finding)
	end
	runtime.exit(1)
end

local first = entries[1]
local mismatch: declared.DeclaredVersion? = nil
local allSameRaw = true
for i = 2, #entries do
	if entries[i].raw ~= first.raw then
		allSameRaw = false
	end
	if not declared.sameVersion(settings.scheme, entries[i], first) then
		mismatch = entries[i]
		break
	end
end

if mismatch then
	runtime.print(
		`declared versions disagree across {#entries} file(s): {first.file} ({first.key}) has {first.raw}, {mismatch.file} ({mismatch.key}) has {mismatch.raw}`
	)
	for _, entry in entries do
		runtime.print(`{entry.file} ({entry.key}): {entry.raw}`)
	end
	runtime.exit(1)
end

local agreed = if allSameRaw then first.raw else schemes.formatCore(first.parsed)
runtime.print(`{#entries} declared file(s) agree on {agreed} ({settings.scheme})`)
runtime.exit(0)
