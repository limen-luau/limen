--!strict
-- The bump-follows-commits check plug: verifies that the declared version in
-- the worktree is at least what the Conventional Commits since the last tag
-- reached from HEAD imply over that tag. Passes and says so when no tag is
-- reached from HEAD.
--
--   lune run packs/versions/bump-follows-commits.luau <snapshot.json | repo-dir> <settings.json>
--
-- Exit codes: 0 passes, 1 fails with findings on stdout lines 2+, 2 could not run.

local commitRules = require("@conventions/commits")
local declared = require("./declared")
local runtime = require("@runtime")
local schemes = require("./schemes")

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

-- Finds the last version tag reached from HEAD, never a tag on another branch.
local function lastTagReached(worktree: string, scheme: schemes.Scheme): (string?, schemes.Version?, number)
	local mergedOk, mergedOut, mergedErr = git(worktree, { "tag", "--merged", "HEAD" })
	if not mergedOk then
		declared.die(`git tag --merged HEAD failed: {mergedErr}`)
	end
	local reachedTags = nonEmptyLines(mergedOut)
	local validTags: { [string]: schemes.Version } = {}
	local validList: { string } = {}
	for _, tag in reachedTags do
		local parsed = schemes.parseTag(scheme, tag)
		if parsed then
			validTags[tag] = parsed
			table.insert(validList, tag)
		end
	end
	if #validList == 0 then
		return nil, nil, #reachedTags
	end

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
						return name, ver, #reachedTags
					end
				end
			end
			return candidate, validTags[candidate], #reachedTags
		end
	end

	local logOk, logOut, logErr = git(worktree, { "log", "--decorate=full", "--simplify-by-decoration", "--format=%D", "HEAD" })
	if not logOk then
		declared.die(`git log failed while searching for version tags: {logErr}`)
	end
	for line in string.gmatch(logOut, "[^\r\n]+") do
		local onCommit: { string } = {}
		for ref in string.gmatch(line, "tag:%s*refs/tags/([^,]+)") do
			table.insert(onCommit, trim(ref))
		end
		local name, ver = highestTag(scheme, onCommit, validTags)
		if name and ver then
			return name, ver, #reachedTags
		end
	end

	local fallbackName, fallbackVer = highestTag(scheme, validList, validTags)
	return fallbackName, fallbackVer, #reachedTags
end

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
for i = 2, #entries do
	if not declared.sameVersion(settings.scheme, entries[i], first) then
		runtime.print(
			`declared versions disagree across {#entries} file(s): {first.file} ({first.key}) has {first.raw}, {entries[i].file} ({entries[i].key}) has {entries[i].raw}`
		)
		for _, entry in entries do
			runtime.print(`{entry.file} ({entry.key}): {entry.raw}`)
		end
		runtime.exit(1)
	end
end

local lastTag, lastTagVer, reachedTagCount = lastTagReached(worktree, settings.scheme)

local buildNum: number? = nil
local buildNote = ""
if settings.scheme == "cargo-build" then
	local source = settings.build :: declared.BuildSource
	if source == "commits" then
		local countOk, countOut, countErr = git(worktree, { "rev-list", "--count", "HEAD" })
		if not countOk then
			declared.die(`git rev-list --count HEAD failed: {countErr}`)
		end
		local count = tonumber(trim(countOut))
		if count == nil then
			declared.die(`unexpected commit count from git: {countOut}`)
		end
		buildNum = count
	else
		buildNum = reachedTagCount
	end
	buildNote = `, build={source} ({buildNum})`
end

if not lastTag or not lastTagVer then
	runtime.print(`no tag reached from HEAD; declared version {first.raw} passes ({settings.scheme}{buildNote})`)
	runtime.exit(0)
end

local logOk, logOut, logErr = git(worktree, commitRules.logArgs(`{lastTag}..HEAD`))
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
	runtime.print(
		`declared version {first.raw} is below {impliedStr} implied by {#commitEntries} commit(s) since {lastTag} (impact: {maxImpact}{buildNote})`
	)
	for _, entry in entries do
		runtime.print(`{entry.file} ({entry.key}): {entry.raw} (expected >= {impliedStr})`)
	end
	for _, driver in drivers do
		runtime.print(`commit {driver}`)
	end
	runtime.exit(1)
end

runtime.print(
	`declared version {first.raw} satisfies {#commitEntries} commit(s) since {lastTag} (impact: {maxImpact}, requires >= {impliedStr}{buildNote})`
)
runtime.exit(0)
