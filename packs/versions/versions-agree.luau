--!strict
-- The versions-agree check plug: verifies that every declared manifest file in
-- the worktree (repository-wide and/or per configured unit) names the same
-- version under the configured scheme.
--
--   lune run packs/versions/versions-agree.luau <snapshot.json | repo-dir> <settings.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local declared = require("./declared")
local runtime = require("@limen/runtime")
local schemes = require("./schemes")

type GroupResult = {
	ok: boolean,
	summary: string,
	findings: { string },
}

local function checkGroup(
	worktree: string,
	scheme: schemes.Scheme,
	specs: { declared.DeclaredSpec },
	unitName: string?
): GroupResult
	local prefix = if unitName then `unit {unitName}: ` else ""
	local entries, readFindings = declared.readSpecs(worktree, scheme, specs)
	if #readFindings > 0 then
		local prefixed: { string } = {}
		for _, finding in readFindings do
			table.insert(prefixed, `{prefix}{finding}`)
		end
		return {
			ok = false,
			summary = `{prefix}{#readFindings} problem(s) reading declared version(s): {readFindings[1]}`,
			findings = prefixed,
		}
	end

	local first = entries[1]
	local mismatch: declared.DeclaredVersion? = nil
	local allSameRaw = true
	for i = 2, #entries do
		if entries[i].raw ~= first.raw then
			allSameRaw = false
		end
		if not declared.sameVersion(scheme, entries[i], first) then
			mismatch = entries[i]
			break
		end
	end

	if mismatch then
		local details: { string } = {}
		for _, entry in entries do
			table.insert(details, `{prefix}{entry.file} ({entry.key}): {entry.raw}`)
		end
		return {
			ok = false,
			summary = `{prefix}declared versions disagree across {#entries} file(s): {first.file} ({first.key}) has {first.raw}, {mismatch.file} ({mismatch.key}) has {mismatch.raw}`,
			findings = details,
		}
	end

	local agreed = if allSameRaw then first.raw else schemes.formatCore(first.parsed)
	return {
		ok = true,
		summary = `{prefix}{#entries} declared file(s) agree on {agreed} ({scheme})`,
		findings = {},
	}
end

local worktree, settings = declared.loadContext()

if #settings.units == 0 then
	local result = checkGroup(worktree, settings.scheme, settings.declared, nil)
	runtime.print(result.summary)
	if not result.ok then
		for _, finding in result.findings do
			runtime.print(finding)
		end
		runtime.exit(1)
	end
	runtime.exit(0)
end

local units, resolveFindings = declared.resolveUnits(worktree, settings)
local failed: { GroupResult } = {}
local passed: { string } = {}

for _, finding in resolveFindings do
	table.insert(failed, { ok = false, summary = finding, findings = {} })
end

if #settings.declared > 0 then
	local rootResult = checkGroup(worktree, settings.scheme, settings.declared, nil)
	if rootResult.ok then
		table.insert(passed, rootResult.summary)
	else
		table.insert(failed, rootResult)
	end
end

for _, unit in units do
	local unitResult = checkGroup(worktree, settings.scheme, unit.declared, unit.name)
	if unitResult.ok then
		table.insert(passed, unitResult.summary)
	else
		table.insert(failed, unitResult)
	end
end

if #failed > 0 then
	if #failed == 1 then
		runtime.print(failed[1].summary)
		for _, finding in failed[1].findings do
			runtime.print(finding)
		end
	else
		runtime.print(`{#failed} version agreement problem(s): {failed[1].summary}`)
		for _, item in failed do
			runtime.print(item.summary)
			for _, finding in item.findings do
				runtime.print(finding)
			end
		end
	end
	runtime.exit(1)
end

local scopeNote = if #settings.declared > 0 then " and repository" else ""
runtime.print(`{#units} unit(s){scopeNote} agree ({settings.scheme})`)
for _, summary in passed do
	runtime.print(summary)
end
runtime.exit(0)
