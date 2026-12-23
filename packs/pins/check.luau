--!strict
-- Settings loading, manifest discovery, cross-manifest pin agreement,
-- lockfile agreement, and installed-package peer agreement for the pins pack.

local glob = require("@limen/glob")
local pesde = require("./pesde")
local runtime = require("@limen/runtime")

export type AllowEntry = {
	repo: string,
	revs: { string },
}

export type Settings = {
	manifests: { string },
	allow: { [string]: { [string]: boolean } },
}

export type Report = {
	manifests: { pesde.Manifest },
	repoCount: number,
	allowedSplits: number,
	checkedLocks: number,
	missingLocks: number,
	checkedInstalled: number,
	uninstalledCount: number,
	findings: { string },
	notes: { string },
}

local WORKTREE_SKIP_DIRS: { [string]: boolean } = {
	[".git"] = true,
	[".limen"] = true,
	node_modules = true,
}

local check = {}

function check.die(message: string): never
	runtime.eprint(message)
	return runtime.exit(2)
end

local function normalizePath(path: string): string
	local out = string.gsub(path, "\\", "/")
	out = string.gsub(out, "/+$", "") :: string
	return if out == "" then "." else out
end

local function isAbsolute(path: string): boolean
	return string.match(path, "^%a:") ~= nil or string.match(path, "^/") ~= nil
end

local function isSafeRelative(path: string): boolean
	if path == "" or isAbsolute(path) or string.find(path, "\\", 1, true) ~= nil then
		return false
	end
	for seg in string.gmatch(path, "[^/]+") do
		if seg == ".." then
			return false
		end
	end
	return true
end

local function cleanRelative(path: string): string
	local out = string.gsub(path, "^%./+", "") :: string
	return out
end

local function isArrayTable(value: unknown, allowEmpty: boolean): boolean
	if typeof(value) ~= "table" then
		return false
	end
	local tbl = value :: { [unknown]: unknown }
	local count = 0
	for k in tbl do
		if typeof(k) ~= "number" or k < 1 or k % 1 ~= 0 then
			return false
		end
		count += 1
	end
	if count == 0 then
		return allowEmpty
	end
	return count == #tbl
end

function check.resolveTarget(): (string, string)
	local arg1 = runtime.args[1]
	local arg2 = runtime.args[2]
	if typeof(arg1) ~= "string" or arg1 == "" then
		check.die("expected a snapshot file or repository directory as the first argument")
	end
	if typeof(arg2) ~= "string" or arg2 == "" then
		check.die("expected a settings JSON file as the second argument")
	end

	local worktree: string
	if runtime.isDir(arg1) then
		worktree = normalizePath(arg1)
	else
		if not runtime.isFile(arg1) then
			check.die(`snapshot or directory does not exist: {arg1}`)
		end
		local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(arg1))
		if not ok or typeof(decoded) ~= "table" then
			check.die(`snapshot is not valid JSON: {arg1}`)
		end
		local snapshot = decoded :: { [string]: any }
		if snapshot.version ~= 1 then
			check.die(`unsupported snapshot version: {tostring(snapshot.version)}`)
		end
		if typeof(snapshot.worktree) ~= "string" or snapshot.worktree == "" then
			check.die("no worktree: a worktree node runs before any gate")
		end
		worktree = normalizePath(snapshot.worktree)
	end

	local settingsFile = if isAbsolute(arg2) then normalizePath(arg2) else `{worktree}/{arg2}`
	return worktree, settingsFile
end

function check.loadSettings(settingsFile: string): Settings
	if not runtime.isFile(settingsFile) then
		check.die(`settings file does not exist: {settingsFile}`)
	end
	local ok, decoded = pcall(runtime.jsonDecode, runtime.readFile(settingsFile))
	if not ok or typeof(decoded) ~= "table" then
		check.die(`settings file is not valid JSON: {settingsFile}`)
	end
	local raw = decoded :: { [string]: unknown }

	if not isArrayTable(raw.manifests, false) then
		check.die("settings.manifests: expected a non-empty array of manifest globs")
	end
	local rawManifests = raw.manifests :: { unknown }
	local manifests: { string } = {}
	for index, entry in rawManifests do
		if typeof(entry) ~= "string" then
			check.die(`settings.manifests[{index}]: expected a relative glob inside the worktree`)
		end
		local rawGlob = entry :: string
		if not isSafeRelative(rawGlob) then
			check.die(`settings.manifests[{index}]: expected a relative glob inside the worktree`)
		end
		local cleaned = cleanRelative(rawGlob)
		if cleaned == "" then
			check.die(`settings.manifests[{index}]: expected a non-empty relative glob`)
		end
		table.insert(manifests, cleaned)
	end

	local allow: { [string]: { [string]: boolean } } = {}
	if raw.allow ~= nil then
		if not isArrayTable(raw.allow, true) then
			check.die("settings.allow: expected an array of { repo, revs } objects")
		end
		for index, entry in raw.allow :: { unknown } do
			if typeof(entry) ~= "table" then
				check.die(`settings.allow[{index}]: expected an object with repo and revs`)
			end
			local item = entry :: { [string]: unknown }
			if typeof(item.repo) ~= "string" then
				check.die(`settings.allow[{index}].repo: expected a non-empty repository string`)
			end
			local repo = pesde.normalizeRepo(item.repo :: string)
			if repo == "" then
				check.die(`settings.allow[{index}].repo: expected a non-empty repository string`)
			end
			if not isArrayTable(item.revs, false) then
				check.die(`settings.allow[{index}].revs: expected a non-empty array of commit strings`)
			end
			local set = allow[repo]
			if not set then
				set = {}
				allow[repo] = set
			end
			for revIndex, revVal in item.revs :: { unknown } do
				if typeof(revVal) ~= "string" then
					check.die(`settings.allow[{index}].revs[{revIndex}]: expected a non-empty commit string`)
				end
				local revStr = revVal :: string
				if string.match(revStr, "%S") == nil then
					check.die(`settings.allow[{index}].revs[{revIndex}]: expected a non-empty commit string`)
				end
				local trimmed = (string.gsub(revStr, "^%s*(.-)%s*$", "%1"))
				set[trimmed] = true
			end
		end
	end

	return {
		manifests = manifests,
		allow = allow,
	}
end

function check.loadContext(): (string, Settings)
	local worktree, settingsFile = check.resolveTarget()
	return worktree, check.loadSettings(settingsFile)
end

local function walkWorktree(root: string, relDir: string, out: { string })
	local absDir = if relDir == "" then root else `{root}/{relDir}`
	local ok, entries = pcall(runtime.listDir, absDir)
	if not ok then
		return
	end
	table.sort(entries)
	for _, entry in entries do
		local childAbs = `{absDir}/{entry}`
		local childRel = if relDir == "" then entry else `{relDir}/{entry}`
		if runtime.isDir(childAbs) then
			if not WORKTREE_SKIP_DIRS[entry] and not pesde.SKIP_DIRS[entry] then
				walkWorktree(root, childRel, out)
			end
		elseif runtime.isFile(childAbs) then
			table.insert(out, childRel)
		end
	end
end

local function isLiteralPath(pattern: string): boolean
	return string.find(pattern, "*", 1, true) == nil and string.find(pattern, "?", 1, true) == nil
end

function check.discoverManifests(worktree: string, patterns: { string }): ({ string }, { string })
	local allFiles: { string } = {}
	walkWorktree(worktree, "", allFiles)

	local matchedSet: { [string]: boolean } = {}
	local findings: { string } = {}

	for _, pattern in patterns do
		local compiled = glob.compile(pattern)
		local hits = 0
		for _, relPath in allFiles do
			if glob.matches(compiled, relPath) then
				matchedSet[relPath] = true
				hits += 1
			end
		end
		if hits == 0 and isLiteralPath(pattern) then
			table.insert(findings, `{pattern}: manifest file does not exist`)
		end
	end

	local matched: { string } = {}
	for relPath in matchedSet do
		table.insert(matched, relPath)
	end
	table.sort(matched)

	if #matched == 0 and #findings == 0 then
		table.insert(findings, `no manifests matched settings.manifests ({table.concat(patterns, ", ")})`)
	end
	return matched, findings
end

function check.evaluate(worktree: string, settings: Settings): Report
	if runtime.lacks.toml then
		check.die(`cannot read TOML manifests: {runtime.lacks.toml} (run on Lune)`)
	end

	local manifestPaths, findings = check.discoverManifests(worktree, settings.manifests)
	local manifests: { pesde.Manifest } = {}
	for _, relPath in manifestPaths do
		local parsed, err = pesde.readManifest(worktree, relPath)
		if not parsed then
			table.insert(findings, err or `{relPath}: failed to read manifest`)
		else
			table.insert(manifests, parsed)
		end
	end

	-- Group pins by repo -> rev -> set of manifests pinning that rev.
	local byRepo: { [string]: { [string]: { [string]: boolean } } } = {}
	for _, manifest in manifests do
		for _, pin in manifest.pins do
			local revs = byRepo[pin.repo]
			if not revs then
				revs = {}
				byRepo[pin.repo] = revs
			end
			local holders = revs[pin.rev]
			if not holders then
				holders = {}
				revs[pin.rev] = holders
			end
			holders[manifest.path] = true
		end
	end

	local repos: { string } = {}
	for repo in byRepo do
		table.insert(repos, repo)
	end
	table.sort(repos)

	local allowedSplits = 0
	for _, repo in repos do
		local revMap = byRepo[repo]
		local revList: { string } = {}
		for rev in revMap do
			table.insert(revList, rev)
		end
		table.sort(revList)
		if #revList <= 1 then
			continue
		end

		local allowed = settings.allow[repo]
		local unallowed: { string } = {}
		if allowed then
			for _, rev in revList do
				if not allowed[rev] then
					table.insert(unallowed, rev)
				end
			end
		end

		if allowed and #unallowed == 0 then
			allowedSplits += 1
			continue
		end

		local parts: { string } = {}
		for _, rev in revList do
			local holderList: { string } = {}
			for mPath in revMap[rev] do
				table.insert(holderList, mPath)
			end
			table.sort(holderList)
			table.insert(parts, `{rev} ({table.concat(holderList, ", ")})`)
		end
		local extra = if allowed and #unallowed > 0
			then ` (unallowed rev(s): {table.concat(unallowed, ", ")})`
			else ""
		table.insert(findings, `disagreement on {repo}{extra}: {table.concat(parts, "; ")}`)
	end

	-- Check lockfile agreement beside each manifest.
	local notes: { string } = {}
	local checkedLocks = 0
	local missingLocks = 0

	for _, manifest in manifests do
		local lock, lockErrors = pesde.readLock(worktree, manifest)
		if #lockErrors > 0 then
			for _, err in lockErrors do
				table.insert(findings, err)
			end
			continue
		end
		if not lock then
			missingLocks += 1
			table.insert(notes, `note: {manifest.path}: no pesde.lock beside manifest; lock check skipped`)
			continue
		end

		checkedLocks += 1
		local manifestByAlias: { [string]: { pesde.Pin } } = {}
		local lockByAlias: { [string]: { pesde.LockEntry } } = {}
		local aliasSet: { [string]: boolean } = {}

		for _, pin in manifest.pins do
			aliasSet[pin.alias] = true
			local list = manifestByAlias[pin.alias]
			if not list then
				list = {}
				manifestByAlias[pin.alias] = list
			end
			table.insert(list, pin)
		end

		for _, entry in lock.entries do
			aliasSet[entry.alias] = true
			local list = lockByAlias[entry.alias]
			if not list then
				list = {}
				lockByAlias[entry.alias] = list
			end
			table.insert(list, entry)
		end

		local aliases: { string } = {}
		for alias in aliasSet do
			table.insert(aliases, alias)
		end
		table.sort(aliases)

		for _, alias in aliases do
			local mPins = manifestByAlias[alias] or {}
			local lEntries = lockByAlias[alias] or {}

			if #mPins == 1 and #lEntries == 1 then
				local pin = mPins[1]
				local entry = lEntries[1]
				if pin.repo ~= entry.repo then
					table.insert(
						findings,
						`lock mismatch in {manifest.path}: alias "{alias}" pins {pin.repo} @ {pin.rev}, but {lock.path} locks {entry.repo} @ {entry.rev}`
					)
				elseif pin.rev ~= entry.rev then
					table.insert(
						findings,
						`lock mismatch in {manifest.path}: alias "{alias}" ({pin.repo}) pins rev {pin.rev}, but {lock.path} locks rev {entry.rev}`
					)
				end
				continue
			end

			if #lEntries == 0 then
				for _, pin in mPins do
					table.insert(
						findings,
						`lock mismatch in {manifest.path}: alias "{alias}" pins {pin.repo} @ {pin.rev}, but {lock.path} has no direct git entry for "{alias}"`
					)
				end
				continue
			end

			if #mPins == 0 then
				for _, entry in lEntries do
					table.insert(
						findings,
						`lock mismatch in {manifest.path}: {lock.path} has direct git entry for alias "{alias}" ({entry.repo} @ {entry.rev}), but {manifest.path} has no git pin for "{alias}"`
					)
				end
				continue
			end

			for _, pin in mPins do
				local matched = false
				for _, entry in lEntries do
					if entry.repo == pin.repo and entry.rev == pin.rev then
						matched = true
						break
					end
				end
				if not matched then
					local lockedDesc: { string } = {}
					for _, entry in lEntries do
						table.insert(lockedDesc, `{entry.repo} @ {entry.rev}`)
					end
					table.insert(
						findings,
						`lock mismatch in {manifest.path}: alias "{alias}" pins {pin.repo} @ {pin.rev}, but {lock.path} locks {table.concat(lockedDesc, ", ")}`
					)
				end
			end

			for _, entry in lEntries do
				local matched = false
				for _, pin in mPins do
					if pin.repo == entry.repo and pin.rev == entry.rev then
						matched = true
						break
					end
				end
				if not matched then
					local manifestDesc: { string } = {}
					for _, pin in mPins do
						table.insert(manifestDesc, `{pin.repo} @ {pin.rev}`)
					end
					table.insert(
						findings,
						`lock mismatch in {manifest.path}: {lock.path} locks alias "{alias}" at {entry.repo} @ {entry.rev}, but {manifest.path} pins {table.concat(manifestDesc, ", ")}`
					)
				end
			end
		end
	end

	-- Check installed packages beside each manifest for pinned peer agreement.
	local checkedInstalled = 0
	local uninstalledCount = 0
	local notedMissing: { [string]: boolean } = {}

	for _, manifest in manifests do
		local consumerPinsByRepo: { [string]: { string } } = {}
		local consumerSeenRev: { [string]: { [string]: boolean } } = {}
		for _, pin in manifest.pins do
			local list = consumerPinsByRepo[pin.repo]
			local seen = consumerSeenRev[pin.repo]
			if not list or not seen then
				list = {}
				seen = {}
				consumerPinsByRepo[pin.repo] = list
				consumerSeenRev[pin.repo] = seen
			end
			if not seen[pin.rev] then
				seen[pin.rev] = true
				table.insert(list, pin.rev)
			end
		end
		for _, revs in consumerPinsByRepo do
			table.sort(revs)
		end

		for _, pin in manifest.pins do
			local installed, readErr = pesde.readInstalledPeers(worktree, manifest, pin)
			if readErr then
				table.insert(findings, readErr)
				continue
			end
			if not installed then
				local noteKey = `{manifest.path}|{pin.alias}|{pin.repo}|{pin.rev}`
				if not notedMissing[noteKey] then
					notedMissing[noteKey] = true
					uninstalledCount += 1
					table.insert(
						notes,
						`note: {manifest.path}: {pin.alias} ({pin.repo} @ {pin.rev}) is not installed; peer check skipped`
					)
				end
				continue
			end

			checkedInstalled += 1
			for _, peer in installed.peers do
				local consumerRevs = consumerPinsByRepo[peer.repo]
				if not consumerRevs then
					continue
				end
				for _, consumerRev in consumerRevs do
					if consumerRev ~= peer.rev then
						table.insert(
							findings,
							`peer mismatch in {manifest.path}: installed {pin.alias} ({pin.repo} @ {pin.rev}) declares peer {peer.repo} @ {peer.rev}, but {manifest.path} pins {peer.repo} @ {consumerRev}`
						)
					end
				end
			end
		end
	end

	return {
		manifests = manifests,
		repoCount = #repos,
		allowedSplits = allowedSplits,
		checkedLocks = checkedLocks,
		missingLocks = missingLocks,
		checkedInstalled = checkedInstalled,
		uninstalledCount = uninstalledCount,
		findings = findings,
		notes = notes,
	}
end

return table.freeze(check)
