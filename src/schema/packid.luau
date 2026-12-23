--!strict
-- Pack and library identifiers: flat `<id>` and library-qualified
-- `@<library>/<pack>` forms, `@<library>` source keys, pinned `<pack>@<version>`
-- references, and seat keys. The library name `limen` is reserved for the `@limen`
-- pack helper API alias. Pure Luau.

local packid = {}

packid.RESERVED_LIBRARY = "limen"

-- Lowercase ASCII words joined by single hyphens.
function packid.isId(value: string): boolean
	if not string.match(value, "^[a-z][a-z0-9%-]*$") or string.find(value, "--", 1, true) or string.sub(value, -1) == "-" then
		return false
	end
	return true
end

-- Three-part numeric semantic version.
function packid.isVersion(value: string): boolean
	return string.match(value, "^%d+%.%d+%.%d+$") ~= nil
end

-- Splits `@<library>/<pack>` into library and pack names, or nil when not a
-- valid library pack id. Returns an error reason as the third value when the
-- input starts with `@` and is malformed or uses the reserved library name.
function packid.parseLibraryPack(value: string): (string?, string?, string?)
	if string.sub(value, 1, 1) ~= "@" then
		return nil, nil, nil
	end
	local lib, name = string.match(value, "^@([^/@]+)/([^/@]+)$")
	if not lib or not name then
		return nil, nil, "is not a qualified pack id: use @<library>/<pack>, like @example/tools"
	end
	if lib == packid.RESERVED_LIBRARY then
		return nil, nil, 'uses reserved library name "limen", which belongs to the @limen pack helper API'
	end
	if not packid.isId(lib) or not packid.isId(name) then
		return nil, nil, "is not a qualified pack id: use lowercase hyphenated words as @<library>/<pack>"
	end
	return lib, name, nil
end

-- Whether `value` is a valid `@<library>/<pack>` identifier.
function packid.isLibraryPack(value: string): boolean
	local lib, name = packid.parseLibraryPack(value)
	return lib ~= nil and name ~= nil
end

-- Validates a flat `<id>` or library-qualified `@<library>/<pack>` identifier.
function packid.validate(value: string): string?
	if string.sub(value, 1, 1) == "@" then
		local _, _, reason = packid.parseLibraryPack(value)
		return reason
	end
	if not packid.isId(value) then
		return "is not a pack id: use lowercase words joined by single hyphens or @<library>/<pack>"
	end
	return nil
end

-- Validates a `target.sources` key: either a flat pack `<id>` or `@<library>`.
function packid.validateSourceKey(value: string): string?
	if string.sub(value, 1, 1) == "@" then
		local lib = string.sub(value, 2)
		if lib == packid.RESERVED_LIBRARY then
			return 'uses reserved library name "limen", which belongs to the @limen pack helper API'
		end
		if string.find(lib, "/", 1, true) or not packid.isId(lib) then
			return "is not a library source key: use @<library>, like @example"
		end
		return nil
	end
	if not packid.isId(value) then
		return "is not a source key: use a pack id or @<library>"
	end
	return nil
end

-- Splits `<pack-id>@<version>` into pack id and version, or nil when malformed.
function packid.parseRef(value: string): (string?, string?)
	local idPart, ver = string.match(value, "^(.+)@([^@]+)$")
	if not idPart or not ver or packid.validate(idPart) ~= nil or not packid.isVersion(ver) then
		return nil, nil
	end
	return idPart, ver
end

-- Validates `<pack-id>@<version>`, returning a diagnostic message on failure.
function packid.validateRef(value: string): string?
	local idPart, ver = string.match(value, "^(.+)@([^@]+)$")
	if not idPart or not ver then
		return "is not a pack reference: use <id>@<version> or @<library>/<pack>@<version>"
	end
	local idErr = packid.validate(idPart)
	if idErr then
		if string.sub(idPart, 1, 1) == "@" and string.match(idPart, "^@limen/") then
			return idErr
		end
		return "is not a pack reference: use <id>@<version> or @<library>/<pack>@<version>"
	end
	if not packid.isVersion(ver) then
		return "is not a pack reference: use <id>@<version> or @<library>/<pack>@<version>"
	end
	return nil
end

-- Validates a `target.seats` key: `limen/<id>`, flat `<id>`, or `@<library>/<pack>`.
function packid.validateSeatKey(value: string): string?
	if string.sub(value, 1, 1) == "@" then
		local _, _, reason = packid.parseLibraryPack(value)
		return reason
	end
	local name = string.match(value, "^limen/(.+)$") or value
	if string.find(name, "/", 1, true) or not packid.isId(name) then
		return "is not a seat key: use limen/<name>, <id>, or @<library>/<pack>"
	end
	return nil
end

-- Bare pack name: `<pack>` for `@<library>/<pack>`, or `<id>` unchanged.
function packid.bareName(id: string): string
	local _, name = packid.parseLibraryPack(id)
	return name or id
end

-- `target.sources` key that provides `id`: `@<library>` for library packs, else `id`.
function packid.sourceKeyFor(id: string): string
	local lib = packid.parseLibraryPack(id)
	if lib then
		return `@{lib}`
	end
	return id
end

-- Release git tag for `id` at `version`: `<pack>/v<version>` for library packs,
-- else `v<version>`.
function packid.tagFor(id: string, version: string): string
	local _, name = packid.parseLibraryPack(id)
	if name then
		return `{name}/v{version}`
	end
	return `v{version}`
end

return table.freeze(packid)
