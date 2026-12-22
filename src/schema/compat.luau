--!strict
-- SemVer version range validation and compatibility checks for pack `requires`.
-- Pure Luau; shares the running API version from src/api/version.luau.

local apiVersion = require("../api/version")

export type Semver = {
	major: number,
	minor: number,
	patch: number,
}

type Comparator = {
	op: string,
	version: Semver,
}

local compat = {}

compat.API_VERSION = apiVersion

local RANGE_ERROR = "is not a version range: use comparators like ^0.1.0 or >=0.1.0 <0.2.0, optionally joined by ||"

function compat.parseVersion(text: string): Semver?
	local maj, min, pat = string.match(text, "^(%d+)%.(%d+)%.(%d+)$")
	if not maj or not min or not pat then
		return nil
	end
	return {
		major = tonumber(maj) :: number,
		minor = tonumber(min) :: number,
		patch = tonumber(pat) :: number,
	}
end

function compat.compare(a: Semver, b: Semver): number
	if a.major ~= b.major then
		return if a.major < b.major then -1 else 1
	end
	if a.minor ~= b.minor then
		return if a.minor < b.minor then -1 else 1
	end
	if a.patch ~= b.patch then
		return if a.patch < b.patch then -1 else 1
	end
	return 0
end

local function parseComparator(token: string): Comparator?
	local op = "="
	local rest = token
	local two = string.sub(token, 1, 2)
	if two == ">=" or two == "<=" then
		op = two
		rest = string.sub(token, 3)
	else
		local one = string.sub(token, 1, 1)
		if one == ">" or one == "<" or one == "=" or one == "^" or one == "~" then
			op = one
			rest = string.sub(token, 2)
		end
	end
	local ver = compat.parseVersion(rest)
	if not ver then
		return nil
	end
	return { op = op, version = ver }
end

local function parseRange(range: string): ({ { Comparator } }?, string?)
	if range == "" or string.sub(range, 1, 1) == " " or string.sub(range, -1) == " " then
		return nil, RANGE_ERROR
	end
	if string.find(range, "[\t\r\n\f\v]") ~= nil then
		return nil, RANGE_ERROR
	end
	local alts: { { Comparator } } = {}
	local start = 1
	while true do
		local at = string.find(range, "||", start, true)
		local rawAlt = if at then string.sub(range, start, at - 1) else string.sub(range, start)
		local trimmed = (string.gsub(rawAlt, "^ +", ""))
		trimmed = (string.gsub(trimmed, " +$", ""))
		if trimmed == "" then
			return nil, RANGE_ERROR
		end
		local comparators: { Comparator } = {}
		for token in string.gmatch(trimmed, "[^ ]+") do
			local comp = parseComparator(token)
			if not comp then
				return nil, RANGE_ERROR
			end
			table.insert(comparators, comp)
		end
		if #comparators == 0 then
			return nil, RANGE_ERROR
		end
		table.insert(alts, comparators)
		if not at then
			break
		end
		start = at + 2
	end
	return alts, nil
end

function compat.validateRange(range: string): string?
	local _, err = parseRange(range)
	return err
end

local function matchesComparator(ver: Semver, comp: Comparator): boolean
	local op, target = comp.op, comp.version
	local order = compat.compare(ver, target)
	if op == "=" then
		return order == 0
	elseif op == ">" then
		return order > 0
	elseif op == ">=" then
		return order >= 0
	elseif op == "<" then
		return order < 0
	elseif op == "<=" then
		return order <= 0
	elseif op == "^" then
		if order < 0 then
			return false
		end
		local upper: Semver
		if target.major > 0 then
			upper = { major = target.major + 1, minor = 0, patch = 0 }
		elseif target.minor > 0 then
			upper = { major = 0, minor = target.minor + 1, patch = 0 }
		else
			upper = { major = 0, minor = 0, patch = target.patch + 1 }
		end
		return compat.compare(ver, upper) < 0
	elseif op == "~" then
		if order < 0 then
			return false
		end
		local upper: Semver = { major = target.major, minor = target.minor + 1, patch = 0 }
		return compat.compare(ver, upper) < 0
	end
	return false
end

function compat.satisfies(version: string, range: string): boolean
	local ver = compat.parseVersion(version)
	local alts = parseRange(range)
	if not ver or not alts then
		return false
	end
	for _, group in alts do
		local ok = true
		for _, comp in group do
			if not matchesComparator(ver, comp) then
				ok = false
				break
			end
		end
		if ok then
			return true
		end
	end
	return false
end

return table.freeze(compat)
