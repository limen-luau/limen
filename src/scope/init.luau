--!strict
-- Who owns each tracked file in a target, and what each role may read there.
--
-- Two rules make a role's boundary mechanical rather than a matter of how its
-- pack was written:
--   * a role reads only what it owns plus what other roles expose, and its
--     forbidden paths remove anything left;
--   * a role exposes only what it owns.
-- Every file is owned by exactly one role. Overlapping `owns` globs are an
-- error, never resolved by precedence, so one role file shows its whole scope.

local clearance = require("@self/clearance")
local glob = require("@self/glob")
local runtime = require("@runtime")
local schema = require("@schema")

type Role = schema.Role
type Target = schema.Target
type LoadedPack = schema.LoadedPack
type Issues = schema.Issues

export type Shared = {
	path: string,
	roles: { string },
}

export type Ownership = {
	target: string,
	tracked: number,
	mapped: number,
	-- Owned by no role.
	unmapped: { string },
	-- Owned by more than one role.
	shared: { Shared },
	-- Each file owned by exactly one role, to that role's id.
	owners: { [string]: string },
}

local READ_RULE = "a role reads only what it owns plus what other roles expose"
local EXPOSE_RULE = "a role exposes only what it owns"

-- How many matching paths an issue names before it summarizes the rest.
local NAMED = 3

local scope = {}

scope.clearance = clearance
scope.glob = glob

local function globsFor(table_: { [string]: { string } }, target: string): { string }
	return table_[target] or {}
end

-- The files matched by any of `globs`, as a set.
local function matching(globs: { string }, files: { string }): { [string]: boolean }
	local compiled = {}
	for _, source in globs do
		table.insert(compiled, glob.compile(source))
	end
	local found = {}
	for _, path in files do
		for _, pattern in compiled do
			if glob.matches(pattern, path) then
				found[path] = true
				break
			end
		end
	end
	return found
end

-- The files `source` matches, in the order given.
local function matchedBy(source: string, files: { string }): { string }
	local compiled = glob.compile(source)
	local found = {}
	for _, path in files do
		if glob.matches(compiled, path) then
			table.insert(found, path)
		end
	end
	return found
end

local function sorted(set: { [string]: boolean }): { string }
	local list = {}
	for path in set do
		table.insert(list, path)
	end
	table.sort(list)
	return list
end

local function named(paths: { string }): string
	local shown = {}
	for index = 1, math.min(#paths, NAMED) do
		table.insert(shown, paths[index])
	end
	local text = table.concat(shown, ", ")
	if #paths > NAMED then
		text ..= ` and {#paths - NAMED} more`
	end
	return text
end

function scope.ownership(roles: { Role }, target: string, files: { string }): Ownership
	local owned = {}
	for _, role in roles do
		owned[role.id] = matching(globsFor(role.owns, target), files)
	end
	local result: Ownership = {
		target = target,
		tracked = #files,
		mapped = 0,
		unmapped = {},
		shared = {},
		owners = {},
	}
	for _, path in files do
		local owners = {}
		for _, role in roles do
			if owned[role.id][path] then
				table.insert(owners, role.id)
			end
		end
		table.sort(owners)
		if #owners == 0 then
			table.insert(result.unmapped, path)
		else
			result.mapped += 1
			if #owners == 1 then
				result.owners[path] = owners[1]
			else
				table.insert(result.shared, { path = path, roles = owners })
			end
		end
	end
	table.sort(result.unmapped)
	table.sort(result.shared, function(a: Shared, b: Shared)
		return a.path < b.path
	end)
	return result
end

-- What other roles expose in `target` and also own: an exposure of something a
-- role does not own widens no one's boundary, and `exposures` reports it.
local function exposedByOthers(role: Role, roles: { Role }, target: string, files: { string }): { [string]: boolean }
	local exposed = {}
	for _, other in roles do
		if other.id ~= role.id then
			local owned = matching(globsFor(other.owns, target), files)
			for path in matching(globsFor(other.exposes, target), files) do
				if owned[path] then
					exposed[path] = true
				end
			end
		end
	end
	return exposed
end

-- Who owns `path`, for an issue's explanation.
local function ownerOf(path: string, roles: { Role }, target: string): string
	local owners = {}
	for _, role in roles do
		for _, source in globsFor(role.owns, target) do
			if glob.match(source, path) then
				table.insert(owners, role.id)
				break
			end
		end
	end
	if #owners == 0 then
		return `{path} is owned by no role`
	end
	return `{path} is owned by {table.concat(owners, " and ")}`
end

-- The files `role` may read in `target`, out of `files`: those its `reads`
-- names, inside what it owns plus what other roles in `roles` expose, minus its
-- forbidden paths. A `reads` glob reaching past that boundary is an error, even
-- when a forbidden path would remove what it reaches, so nil comes back with an
-- issue naming the glob, a path it reaches and the rule.
function scope.reads(role: Role, target: string, files: { string }, roles: { Role }): ({ string }?, Issues)
	local issues: Issues = {}
	local inside = matching(globsFor(role.owns, target), files)
	for path in exposedByOthers(role, roles, target, files) do
		inside[path] = true
	end

	local readable: { [string]: boolean } = {}
	for index, source in globsFor(role.reads.targets, target) do
		local outside = {}
		for _, path in matchedBy(source, files) do
			if inside[path] then
				readable[path] = true
			else
				table.insert(outside, path)
			end
		end
		if #outside > 0 then
			table.sort(outside)
			local owner = ownerOf(outside[1], roles, target)
			table.insert(
				issues,
				`role {role.id}: role.reads.targets.{target}[{index}]: "{source}" reaches {named(outside)}, which {role.id} neither owns nor is exposed to; {owner}. Rule: {READ_RULE}`
			)
		end
	end
	if #issues > 0 then
		return nil, issues
	end

	for path in matching(globsFor(role.forbids.paths, target), files) do
		readable[path] = nil
	end
	return sorted(readable), issues
end

-- Every `exposes` glob of every role reaches only files that role owns.
function scope.exposures(roles: { Role }, target: string, files: { string }): Issues
	local issues: Issues = {}
	for _, role in roles do
		local owned = matching(globsFor(role.owns, target), files)
		for index, source in globsFor(role.exposes, target) do
			local outside = {}
			for _, path in matchedBy(source, files) do
				if not owned[path] then
					table.insert(outside, path)
				end
			end
			if #outside > 0 then
				table.sort(outside)
				local owner = ownerOf(outside[1], roles, target)
				table.insert(
					issues,
					`role {role.id}: role.exposes.{target}[{index}]: "{source}" reaches {named(outside)}, which {role.id} does not own; {owner}. Rule: {EXPOSE_RULE}`
				)
			end
		end
	end
	return issues
end

-- Every boundary rule for every role in `target`: exposures first, since a
-- role's reads are judged against what the others expose.
function scope.boundaries(roles: { Role }, target: string, files: { string }): Issues
	local issues = scope.exposures(roles, target, files)
	for _, role in roles do
		local _, problems = scope.reads(role, target, files, roles)
		table.move(problems, 1, #problems, #issues + 1, issues)
	end
	return issues
end

-- Every target a role names, in any field, is one of `targets`: a glob keyed
-- to a target the pack does not serve is never checked against any file.
function scope.targetsNamed(roles: { Role }, targets: { string }): Issues
	local known = {}
	for _, id in targets do
		known[id] = true
	end
	local issues: Issues = {}
	for _, role in roles do
		local fields: { [string]: { [string]: { string } } } = {
			["role.owns"] = role.owns,
			["role.reads.targets"] = role.reads.targets,
			["role.forbids.paths"] = role.forbids.paths,
			["role.exposes"] = role.exposes,
		}
		local names = {}
		for name in fields do
			table.insert(names, name)
		end
		table.sort(names)
		for _, name in names do
			local ids = {}
			for id in fields[name] do
				table.insert(ids, id)
			end
			table.sort(ids)
			for _, id in ids do
				if not known[id] then
					table.insert(issues, `role {role.id}: {name}.{id}: no target pinned to this pack has the id {id}`)
				end
			end
		end
	end
	return issues
end

-- The tracked files in a checkout, from `git ls-files`: never a directory
-- walk, so ignored files are not counted.
function scope.tracked(dir: string): ({ string }?, string?)
	if not runtime.isDir(dir) then
		return nil, `{dir} is not a directory`
	end
	local result = runtime.run("git", { "-C", dir, "ls-files", "-z" })
	if not result.ok then
		return nil, `git ls-files in {dir} failed: {result.stderr}`
	end
	local files = {}
	for path in string.gmatch(result.stdout, "[^%z]+") do
		table.insert(files, path)
	end
	return files, nil
end

-- A file list for tests: one path per line, blank lines and `#` comments skipped.
function scope.listed(file: string): ({ string }?, string?)
	if not runtime.isFile(file) then
		return nil, `{file} does not exist`
	end
	local files = {}
	for line in string.gmatch(runtime.readFile(file), "[^\r\n]+") do
		local path = string.match(line, "^%s*(.-)%s*$") :: string
		if path ~= "" and string.sub(path, 1, 1) ~= "#" then
			table.insert(files, path)
		end
	end
	return files, nil
end

-- The pack a target pins, from `packs/<id>` unless `dir` names another, and
-- refused when its id or version is not the pinned one.
function scope.packFor(target: Target, dir: string?): (LoadedPack?, Issues)
	local id, version = string.match(target.pack, "^([^@]+)@(.+)$")
	local packDir = dir or `packs/{id}`
	local loaded, issues = schema.load.pack(packDir)
	if loaded and (loaded.pack.id ~= id or loaded.pack.version ~= version) then
		table.insert(
			issues,
			`target {target.id}: target.pack: pinned to {target.pack}, but {packDir} is {loaded.pack.id}@{loaded.pack.version}`
		)
		return nil, issues
	end
	return loaded, issues
end

-- Every target file in `dir`, loaded, sorted by id.
function scope.targets(dir: string): ({ Target }, Issues)
	local targets, issues = {}, {}
	for _, name in runtime.listDir(dir) do
		if string.match(name, "%.json$") then
			local target, problems = schema.load.target(`{dir}/{name}`)
			table.move(problems, 1, #problems, #issues + 1, issues)
			if target then
				table.insert(targets, target)
			end
		end
	end
	table.sort(targets, function(a: Target, b: Target)
		return a.id < b.id
	end)
	return targets, issues
end

return table.freeze(scope)
