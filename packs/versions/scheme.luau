--!strict
-- CLI for version schemes: prints JSON for parse, compare, and next so a
-- release workflow or check can query a scheme directly.
--
--   lune run packs/versions/scheme.luau <scheme> parse <version>
--   lune run packs/versions/scheme.luau <scheme> compare <a> <b>
--   lune run packs/versions/scheme.luau <scheme> next <version> <impact> [--build <n>]

local runtime = require("@limen/runtime")
local schemes = require("./schemes")

local function die(message: string, code: number?): never
	runtime.eprint(message)
	return runtime.exit(code or 2)
end

local schemeArg = runtime.args[1]
local action = runtime.args[2]

if not schemes.isScheme(schemeArg) then
	die(`expected scheme "semver" or "cargo-build", got "{tostring(schemeArg)}"`)
end
local scheme = schemeArg :: schemes.Scheme

if action == "parse" then
	local raw = runtime.args[3]
	if typeof(raw) ~= "string" or raw == "" or #runtime.args ~= 3 then
		die("usage: lune run packs/versions/scheme.luau <scheme> parse <version>")
	end
	local parsed, err = schemes.parse(scheme, raw)
	if not parsed then
		die(err or "invalid version", 1)
	end
	local payload: { [string]: unknown } = {
		scheme = parsed.scheme,
		raw = parsed.raw,
		version = schemes.format(parsed),
		core = schemes.formatCore(parsed),
		major = parsed.major,
		minor = parsed.minor,
		patch = parsed.patch,
		prerelease = runtime.jsonArray(parsed.prerelease),
		build = parsed.build,
	}
	runtime.print(runtime.jsonEncode(payload))
	runtime.exit(0)
elseif action == "compare" then
	local rawA, rawB = runtime.args[3], runtime.args[4]
	if typeof(rawA) ~= "string" or typeof(rawB) ~= "string" or #runtime.args ~= 4 then
		die("usage: lune run packs/versions/scheme.luau <scheme> compare <a> <b>")
	end
	local verA, errA = schemes.parse(scheme, rawA)
	if not verA then
		die(`first version: {errA or "invalid version"}`, 1)
	end
	local verB, errB = schemes.parse(scheme, rawB)
	if not verB then
		die(`second version: {errB or "invalid version"}`, 1)
	end
	local order = schemes.compare(scheme, verA, verB)
	runtime.print(runtime.jsonEncode({
		scheme = scheme,
		a = schemes.format(verA),
		b = schemes.format(verB),
		order = order,
		relation = schemes.relation(order),
	}))
	runtime.exit(0)
elseif action == "next" then
	local raw, impactArg = runtime.args[3], runtime.args[4]
	if typeof(raw) ~= "string" or typeof(impactArg) ~= "string" then
		die("usage: lune run packs/versions/scheme.luau <scheme> next <version> <impact> [--build <n>]")
	end
	local build: number? = nil
	local idx = 5
	while idx <= #runtime.args do
		local flag = runtime.args[idx]
		if flag == "--build" then
			local val = runtime.args[idx + 1]
			if typeof(val) ~= "string" or not string.match(val, "^%d+$") then
				die(`--build requires a non-negative integer, got "{tostring(val)}"`)
			end
			build = tonumber(val)
			idx += 2
		else
			die(`unknown argument: {flag}`)
		end
	end
	if not schemes.isImpact(impactArg) then
		die(`expected impact "none", "patch", "minor", or "major", got "{impactArg}"`)
	end
	local parsed, err = schemes.parse(scheme, raw)
	if not parsed then
		die(err or "invalid version", 1)
	end
	local nextVer, nextErr = schemes.next(scheme, parsed, impactArg :: schemes.Impact, build)
	if not nextVer then
		die(nextErr or "could not compute next version", 1)
	end
	local payload: { [string]: unknown } = {
		scheme = scheme,
		current = schemes.format(parsed),
		impact = impactArg,
		next = schemes.format(nextVer),
		core = schemes.formatCore(nextVer),
		build = nextVer.build,
	}
	runtime.print(runtime.jsonEncode(payload))
	runtime.exit(0)
else
	die(`expected action "parse", "compare", or "next", got "{tostring(action)}"`)
end
