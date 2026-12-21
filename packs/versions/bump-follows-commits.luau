--!strict
-- The bump-follows-commits check plug: verifies that the declared version in
-- the worktree (repository-wide and/or per configured unit) is at least what
-- the Conventional Commits since the last tag reached from HEAD imply over
-- that tag. Passes and says so when no tag is reached from HEAD.
--
--   lune run packs/versions/bump-follows-commits.luau <snapshot.json | repo-dir> <settings.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local commitRules = require("@conventions/commits")
local declared = require("./declared")
local runtime = require("@runtime")
local schemes = require("./schemes")

type ScopeResult = {
	ok: boolean,
	summary: string,
	findings: { string },
}

type GitHistory = {
	reachedTags: { string }?,
	decoratedCommits: { { string } }?,
}

local IMPACT_RANK: { [schemes.Impact]: number } = {
	none = 0,
	patch = 1,
	minor = 2,
	major = 3,
}

local function git(dir: string, args: { string }): (boolean, string, string)
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = runtime.run("git", full)
	return result.ok, result.stdout, (string.gsub(result.stderr, "%s+$", ""))
end

local function trim(text: string): string
	return (string.gsub(text, "^%s*(.-)%s*$", "%1"))
end

local function nonEmptyLines(text: string): { string }
	local out: { string } = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		local cleaned = trim(line)
		if cleaned ~= "" then
			table.insert(out, cleaned)
		end
	end
	return out
end

-- Maps a Conventional Commit to its version impact.
-- Only breaking changes, feat, fix, and perf raise the version; all other
-- commit types have impact "none" unless marked breaking.
local function commitImpact(message: commitRules.Message): schemes.Impact
	if message.breaking then
		return "major"
	end
	if message.kind == "feat" then
		return "minor"
	end
	if message.kind == "fix" or message.kind == "perf" then
		return "patch"
	end
	return "none"
end

local function parsePrefixedTag(scheme: schemes.Scheme, prefix: string, tag: string): schemes.Version?
	if #tag <= #prefix or string.sub(tag, 1, #prefix) ~= prefix then
		return nil
	end
	local parsed = schemes.parse(scheme, string.sub(tag, #prefix + 1))
	return parsed
end

local function highestTag(
	scheme: schemes.Scheme,
	names: { string },
	validTags: { [string]: schemes.Version }
): (string?, schemes.Version?)
	local bestName: string? = nil
	local bestVer: schemes.Version? = nil
	for _, name in names do
		local ver = validTags[name]
		if ver then
			if bestVer == nil then
				bestName, bestVer = name, ver
			else
				local order = schemes.compare(scheme, ver, bestVer)
				if order > 0 or (order == 0 and name > (bestName :: string)) then
					bestName, bestVer = name, ver
				end
			end
		end
	end
	return bestName, bestVer
end

local function getReachedTags(worktree: string, history: GitHistory): { string }
	if history.reachedTags ~= nil then
		return history.reachedTags
	end
	local mergedOk, mergedOut, mergedErr = git(worktree, { "tag", "--merged", "HEAD" })
	if not mergedOk then
		declared.die(`git tag --merged HEAD failed: {mergedErr}`)
	end
	local tags = nonEmptyLines(mergedOut)
	history.reachedTags = tags
	return tags
end

local function getDecoratedCommits(worktree: string, history: GitHistory): { { string } }
	if history.decoratedCommits ~= nil then
		return history.decoratedCommits
	end
	local logOk, logOut, logErr = git(worktree, { "log", "--date-order", "--decorate=full", "--simplify-by-decoration", "--format=%D", "HEAD" })
	if not logOk then
		declared.die(`git log failed while searching for version tags: {logErr}`)
	end
	local commits: { { string } } = {}
	for line in string.gmatch(logOut, "[^\r\n]+") do
		local onCommit: { string } = {}
		for ref in string.gmatch(line, "tag:%s*refs/tags/([^,]+)") do
			table.insert(onCommit, trim(ref))
		end
		if #onCommit > 0 then
			table.insert(commits, onCommit)
		end
	end
	history.decoratedCommits = commits
	return commits
end

-- Finds the last version tag reached from HEAD, never a tag on another branch.
-- When `tagPrefix` is given, only tags starting literally with `tagPrefix`
-- followed by a valid version match, and the returned count is that unit's tags.
local function lastTagReached(
	worktree: string,
	scheme: schemes.Scheme,
	tagPrefix: string?,
	history: GitHistory
): (string?, schemes.Version?, number)
	local reachedTags = getReachedTags(worktree, history)
	local validTags: { [string]: schemes.Version } = {}
	local validList: { string } = {}
	for _, tag in reachedTags do
		local parsed: schemes.Version?
		if tagPrefix ~= nil then
			parsed = parsePrefixedTag(scheme, tagPrefix, tag)
		else
			parsed = schemes.parseTag(scheme, tag)
		end
		if parsed then
			validTags[tag] = parsed
			table.insert(validList, tag)
		end
	end
	local releaseCount = if tagPrefix ~= nil then #validList else #reachedTags
	if #validList == 0 then
		return nil, nil, releaseCount
	end

	if tagPrefix == nil then
		local descOk, descOut = git(worktree, { "describe", "--tags", "--abbrev=0", "HEAD" })
		if descOk then
			local candidate = trim(descOut)
			if validTags[candidate] then
				local shaOk, shaOut = git(worktree, { "rev-list", "-n", "1", candidate })
				if shaOk then
					local atOk, atOut = git(worktree, { "tag", "--points-at", trim(shaOut) })
					if atOk then
						local name, ver = highestTag(scheme, nonEmptyLines(atOut), validTags)
						if name and ver then
							return name, ver, releaseCount
						end
					end
				end
				return candidate, validTags[candidate], releaseCount
			end
		end
	end

	for _, onCommit in getDecoratedCommits(worktree, history) do
		local name, ver = highestTag(scheme, onCommit, validTags)
		if name and ver then
			return name, ver, releaseCount
		end
	end

	local fallbackName, fallbackVer = highestTag(scheme, validList, validTags)
	return fallbackName, fallbackVer, releaseCount
end

local function computeBuild(
	worktree: string,
	settings: declared.Settings,
	folder: string?,
	releaseCount: number
): (number?, string)
	if settings.scheme ~= "cargo-build" then
		return nil, ""
	end
	local source = settings.build :: declared.BuildSource
	local buildNum: number
	if source == "commits" then
		local args = if folder ~= nil
			then { "rev-list", "--count", "HEAD", "--", folder }
			else { "rev-list", "--count", "HEAD" }
		local countOk, countOut, countErr = git(worktree, args)
		if not countOk then
			declared.die(`git rev-list --count failed: {countErr}`)
		end
		local count = tonumber(trim(countOut))
		if count == nil then
			declared.die(`unexpected commit count from git: {countOut}`)
		end
		buildNum = count
	else
		buildNum = releaseCount
	end
	return buildNum, `, build={source} ({buildNum})`
end

local function checkScope(
	worktree: string,
	settings: declared.Settings,
	specs: { declared.DeclaredSpec },
	unitName: string?,
	folder: string?,
	tagPrefix: string?,
	history: GitHistory
): ScopeResult
	local prefix = if unitName then `unit {unitName}: ` else ""
	local entries, readFindings = declared.readSpecs(worktree, settings.scheme, specs)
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
	for i = 2, #entries do
		if not declared.sameVersion(settings.scheme, entries[i], first) then
			local details: { string } = {}
			for _, entry in entries do
				table.insert(details, `{prefix}{entry.file} ({entry.key}): {entry.raw}`)
			end
			return {
				ok = false,
				summary = `{prefix}declared versions disagree across {#entries} file(s): {first.file} ({first.key}) has {first.raw}, {entries[i].file} ({entries[i].key}) has {entries[i].raw}`,
				findings = details,
			}
		end
	end

	local lastTag, lastTagVer, releaseCount = lastTagReached(worktree, settings.scheme, tagPrefix, history)
	local buildNum, buildNote = computeBuild(worktree, settings, folder, releaseCount)

	if not lastTag or not lastTagVer then
		local summary = if unitName and tagPrefix
			then `{prefix}no tag matching {tagPrefix} reached from HEAD; declared version {first.raw} passes ({settings.scheme}{buildNote})`
			else `no tag reached from HEAD; declared version {first.raw} passes ({settings.scheme}{buildNote})`
		return { ok = true, summary = summary, findings = {} }
	end

	local logArgs = commitRules.logArgs(`{lastTag}..HEAD`)
	if folder ~= nil then
		table.insert(logArgs, "--")
		table.insert(logArgs, folder)
	end
	local logOk, logOut, logErr = git(worktree, logArgs)
	if not logOk then
		declared.die(`git log {lastTag}..HEAD failed: {logErr}`)
	end

	local commitEntries = commitRules.entries(logOut)
	local maxImpact: schemes.Impact = "none"
	local drivers: { string } = {}
	for _, item in commitEntries do
		local impact = commitImpact(item.message)
		if IMPACT_RANK[impact] > IMPACT_RANK[maxImpact] then
			maxImpact = impact
		end
		if impact ~= "none" then
			table.insert(drivers, `{string.sub(item.sha, 1, 7)} ({impact}): {item.message.subject}`)
		end
	end

	local implied, nextErr = schemes.next(settings.scheme, lastTagVer, maxImpact, buildNum)
	if not implied then
		declared.die(nextErr or "could not compute implied version")
	end

	local impliedStr = schemes.format(implied)
	local order = schemes.compare(settings.scheme, first.parsed, implied)
	if order < 0 then
		local details: { string } = {}
		for _, entry in entries do
			table.insert(details, `{prefix}{entry.file} ({entry.key}): {entry.raw} (expected >= {impliedStr})`)
		end
		for _, driver in drivers do
			table.insert(details, `{prefix}commit {driver}`)
		end
		return {
			ok = false,
			summary = `{prefix}declared version {first.raw} is below {impliedStr} implied by {#commitEntries} commit(s) since {lastTag} (impact: {maxImpact}{buildNote})`,
			findings = details,
		}
	end

	return {
		ok = true,
		summary = `{prefix}declared version {first.raw} satisfies {#commitEntries} commit(s) since {lastTag} (impact: {maxImpact}, requires >= {impliedStr}{buildNote})`,
		findings = {},
	}
end

local worktree, settings = declared.loadContext()
local history: GitHistory = {}

if #settings.units == 0 then
	local result = checkScope(worktree, settings, settings.declared, nil, nil, nil, history)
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
local failed: { ScopeResult } = {}
local passed: { string } = {}

for _, finding in resolveFindings do
	table.insert(failed, { ok = false, summary = finding, findings = {} })
end

if #settings.declared > 0 then
	local rootResult = checkScope(worktree, settings, settings.declared, nil, nil, nil, history)
	if rootResult.ok then
		table.insert(passed, rootResult.summary)
	else
		table.insert(failed, rootResult)
	end
end

for _, unit in units do
	local unitResult = checkScope(worktree, settings, unit.declared, unit.name, unit.folder, unit.tagPrefix, history)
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
		runtime.print(`{#failed} bump check(s) failed: {failed[1].summary}`)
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
runtime.print(`{#units} unit(s){scopeNote} satisfy bump-follows-commits ({settings.scheme})`)
for _, summary in passed do
	runtime.print(summary)
end
runtime.exit(0)
