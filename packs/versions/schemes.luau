--!strict
-- Pure Luau version schemes for the versions pack: `semver` (SemVer 2.0.0 with
-- prerelease support) and `cargo-build` (a semver core with a fourth numeric
-- dotted build part `major.minor.patch.build`, compared on the core only).

export type Scheme = "semver" | "cargo-build"
export type Impact = "none" | "patch" | "minor" | "major"
export type PrereleaseId = number | string

export type Version = {
	scheme: Scheme,
	raw: string,
	major: number,
	minor: number,
	patch: number,
	prerelease: { PrereleaseId },
	build: (number | string)?,
}

local schemes = {}

function schemes.isScheme(value: unknown): boolean
	return value == "semver" or value == "cargo-build"
end

function schemes.isImpact(value: unknown): boolean
	return value == "none" or value == "patch" or value == "minor" or value == "major"
end

local function parseNonNegInt(text: string): number?
	if text == "0" then
		return 0
	end
	if string.match(text, "^[1-9]%d*$") then
		return tonumber(text)
	end
	return nil
end

local function splitStrict(text: string, sep: string): { string }
	local out: { string } = {}
	local start = 1
	while true do
		local at = string.find(text, sep, start, true)
		if not at then
			table.insert(out, string.sub(text, start))
			break
		end
		table.insert(out, string.sub(text, start, at - 1))
		start = at + #sep
	end
	return out
end

function schemes.parse(scheme: Scheme, raw: string): (Version?, string?)
	if not schemes.isScheme(scheme) then
		return nil, `unknown scheme "{tostring(scheme)}"`
	end
	if typeof(raw) ~= "string" or raw == "" then
		return nil, "version must be a non-empty string"
	end
	if string.find(raw, "%s") then
		return nil, `version "{raw}" must not contain whitespace`
	end

	local mainPart = raw
	local build: (number | string)? = nil
	local plusAt = string.find(raw, "+", 1, true)
	if plusAt then
		if scheme == "cargo-build" then
			return nil, `cargo-build version "{raw}" uses a dotted fourth build part (major.minor.patch.build), not "+" build metadata`
		end
		mainPart = string.sub(raw, 1, plusAt - 1)
		local buildStr = string.sub(raw, plusAt + 1)
		if buildStr == "" then
			return nil, `version "{raw}" has empty build metadata after "+"`
		end
		if string.find(buildStr, "+", 1, true) then
			return nil, `version "{raw}" has more than one "+"`
		end
		for _, seg in splitStrict(buildStr, ".") do
			if seg == "" or not string.match(seg, "^[0-9A-Za-z%-]+$") then
				return nil, `invalid build identifier "{seg}" in "{raw}"`
			end
		end
		build = buildStr
	end

	local corePart = mainPart
	local prerelease: { PrereleaseId } = {}
	local dashAt = string.find(mainPart, "-", 1, true)
	if dashAt then
		corePart = string.sub(mainPart, 1, dashAt - 1)
		local preStr = string.sub(mainPart, dashAt + 1)
		if preStr == "" then
			return nil, `version "{raw}" has empty prerelease after "-"`
		end
		for _, seg in splitStrict(preStr, ".") do
			if seg == "" or not string.match(seg, "^[0-9A-Za-z%-]+$") then
				return nil, `invalid prerelease identifier "{seg}" in "{raw}"`
			end
			if string.match(seg, "^%d+$") then
				local num = parseNonNegInt(seg)
				if num == nil then
					return nil, `numeric prerelease identifier "{seg}" in "{raw}" must not have leading zeros`
				end
				table.insert(prerelease, num)
			else
				table.insert(prerelease, seg)
			end
		end
	end

	local parts = splitStrict(corePart, ".")
	if scheme == "cargo-build" then
		if #parts ~= 3 and #parts ~= 4 then
			return nil, `cargo-build version "{corePart}" must have major.minor.patch or major.minor.patch.build`
		end
	elseif #parts ~= 3 then
		return nil, `version core "{corePart}" must have major.minor.patch`
	end
	local major = parseNonNegInt(parts[1])
	local minor = parseNonNegInt(parts[2])
	local patch = parseNonNegInt(parts[3])
	if major == nil or minor == nil or patch == nil then
		return nil, `version core "{corePart}" must use non-negative integers without leading zeros`
	end
	if scheme == "cargo-build" and #parts == 4 then
		local buildNum = parseNonNegInt(parts[4])
		if buildNum == nil then
			return nil, `cargo-build fourth part "{parts[4]}" must be a non-negative integer without leading zeros`
		end
		build = buildNum
	end

	return {
		scheme = scheme,
		raw = raw,
		major = major,
		minor = minor,
		patch = patch,
		prerelease = prerelease,
		build = build,
	},
		nil
end

-- Parses a git tag under `scheme`, accepting a single optional leading "v".
function schemes.parseTag(scheme: Scheme, tag: string): (Version?, string?)
	local stripped = if string.sub(tag, 1, 1) == "v" then string.sub(tag, 2) else tag
	return schemes.parse(scheme, stripped)
end

local function formatPrerelease(prerelease: { PrereleaseId }): string
	local ids: { string } = {}
	for _, id in prerelease do
		table.insert(ids, tostring(id))
	end
	return table.concat(ids, ".")
end

function schemes.formatCore(ver: Version): string
	local base = `{ver.major}.{ver.minor}.{ver.patch}`
	if #ver.prerelease == 0 then
		return base
	end
	return `{base}-{formatPrerelease(ver.prerelease)}`
end

function schemes.format(ver: Version): string
	if ver.scheme == "cargo-build" then
		local base = if ver.build ~= nil
			then `{ver.major}.{ver.minor}.{ver.patch}.{tostring(ver.build)}`
			else `{ver.major}.{ver.minor}.{ver.patch}`
		if #ver.prerelease == 0 then
			return base
		end
		return `{base}-{formatPrerelease(ver.prerelease)}`
	end
	local core = schemes.formatCore(ver)
	if ver.build ~= nil then
		return `{core}+{tostring(ver.build)}`
	end
	return core
end

local function comparePrerelease(a: { PrereleaseId }, b: { PrereleaseId }): number
	if #a == 0 and #b == 0 then
		return 0
	end
	if #a == 0 then
		return 1
	end
	if #b == 0 then
		return -1
	end
	local limit = math.min(#a, #b)
	for i = 1, limit do
		local x, y = a[i], b[i]
		local xNum, yNum = typeof(x) == "number", typeof(y) == "number"
		if xNum and yNum then
			if (x :: number) < (y :: number) then
				return -1
			elseif (x :: number) > (y :: number) then
				return 1
			end
		elseif xNum ~= yNum then
			-- SemVer 2.0.0: numeric identifiers always have lower precedence.
			return if xNum then -1 else 1
		else
			if (x :: string) < (y :: string) then
				return -1
			elseif (x :: string) > (y :: string) then
				return 1
			end
		end
	end
	if #a < #b then
		return -1
	elseif #a > #b then
		return 1
	end
	return 0
end

-- Compares two versions on their core (major, minor, patch, prerelease).
-- Build metadata and the fourth cargo-build part do not affect order.
function schemes.compare(_scheme: Scheme, a: Version, b: Version): number
	if a.major ~= b.major then
		return if a.major < b.major then -1 else 1
	end
	if a.minor ~= b.minor then
		return if a.minor < b.minor then -1 else 1
	end
	if a.patch ~= b.patch then
		return if a.patch < b.patch then -1 else 1
	end
	return comparePrerelease(a.prerelease, b.prerelease)
end

function schemes.relation(order: number): "lt" | "eq" | "gt"
	if order < 0 then
		return "lt"
	elseif order > 0 then
		return "gt"
	end
	return "eq"
end

local function bumpPrerelease(ids: { PrereleaseId }): { PrereleaseId }
	local out = table.clone(ids)
	local last = out[#out]
	if typeof(last) == "number" then
		out[#out] = (last :: number) + 1
	else
		table.insert(out, 1)
	end
	return out
end

local function resetPrerelease(ids: { PrereleaseId }): { PrereleaseId }
	local out = table.clone(ids)
	if typeof(out[#out]) == "number" then
		out[#out] = 1
	end
	return out
end

-- Computes the next version from `current` for `impact` under `scheme`.
-- Below 1.0.0, major raises minor and minor raises patch.
function schemes.next(scheme: Scheme, current: Version, impact: Impact, build: number?): (Version?, string?)
	if not schemes.isScheme(scheme) then
		return nil, `unknown scheme "{tostring(scheme)}"`
	end
	if not schemes.isImpact(impact) then
		return nil, `unknown impact "{tostring(impact)}"`
	end
	if build ~= nil and (typeof(build) ~= "number" or build < 0 or build % 1 ~= 0 or build ~= build or build == math.huge) then
		return nil, `build must be a non-negative integer, got {tostring(build)}`
	end

	local effective: Impact = impact
	if current.major == 0 then
		if impact == "major" then
			effective = "minor"
		elseif impact == "minor" then
			effective = "patch"
		end
	end

	local major, minor, patch = current.major, current.minor, current.patch
	local pre = table.clone(current.prerelease)

	if effective ~= "none" then
		if #pre > 0 then
			if effective == "patch" then
				pre = bumpPrerelease(pre)
			elseif effective == "minor" then
				if patch == 0 then
					pre = bumpPrerelease(pre)
				else
					minor += 1
					patch = 0
					pre = resetPrerelease(pre)
				end
			else
				if minor == 0 and patch == 0 then
					pre = bumpPrerelease(pre)
				else
					major += 1
					minor = 0
					patch = 0
					pre = resetPrerelease(pre)
				end
			end
		else
			if effective == "patch" then
				patch += 1
			elseif effective == "minor" then
				minor += 1
				patch = 0
			else
				major += 1
				minor = 0
				patch = 0
			end
		end
	end

	local nextBuild: (number | string)? = nil
	if scheme == "cargo-build" then
		if build ~= nil then
			nextBuild = build
		elseif typeof(current.build) == "number" then
			nextBuild = current.build
		else
			nextBuild = 0
		end
	elseif effective == "none" then
		nextBuild = current.build
	end

	local out: Version = {
		scheme = scheme,
		raw = "",
		major = major,
		minor = minor,
		patch = patch,
		prerelease = pre,
		build = nextBuild,
	}
	out.raw = schemes.format(out)
	return out, nil
end

return table.freeze(schemes)
