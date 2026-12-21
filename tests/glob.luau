--!strict
-- The glob matcher, case by case. Run from tests/run.

local glob = require("@scope/glob")

type Report = (ok: boolean, label: string, detail: string) -> ()

-- Pattern, path, and whether it must match.
local CASES: { { any } } = {
	{ "docs/**", "docs/a.md", true },
	{ "docs/**", "docs/a/b/c.md", true },
	{ "docs/**", "docsx/a.md", false },
	{ "docs/**", "site/docs/a.md", false },
	{ "**/README.md", "README.md", true },
	{ "**/README.md", "examples/README.md", true },
	{ "**/README.md", "examples/a/README.mdx", false },
	{ "host/**/tests/*.rs", "host/tests/render.rs", true },
	{ "host/**/tests/*.rs", "host/src/a/tests/render.rs", true },
	{ "host/**/tests/*.rs", "host/tests/common/mod.rs", false },
	{ "types/*.d.luau", "types/desktop.d.luau", true },
	{ "types/*.d.luau", "types/sub/desktop.d.luau", false },
	{ "types/*.d.luau", "types/desktop.luau", false },
	{ "*", "README.md", true },
	{ "*", "docs/a.md", false },
	{ "*.md", ".md", true },
	{ "a*b*c", "abc", true },
	{ "a*b*c", "aXbYbZc", true },
	{ "a*b*c", "aXbYcZ", false },
	{ "?.md", "a.md", true },
	{ "?.md", "ab.md", false },
	{ "Cargo.toml", "Cargo.toml", true },
	{ "Cargo.toml", "host/Cargo.toml", false },
	{ "Cargo.toml", "cargo.toml", false },
	{ "docs/interface/classes.md", "docs/interface/classes.md", true },
	{ "docs/interface/classes.md", "docs/interface/classes.mdx", false },
	{ ".github/workflows/**", ".github/workflows/ci.yml", true },
	{ ".github/workflows/**", ".github/assets/logo.png", false },
	-- Characters a Luau pattern treats specially are literal here.
	{ "a.b", "aXb", false },
	{ "a%d", "a%d", true },
	{ "a(b)+", "a(b)+", true },
	{ "**", "anything/at/all", true },
	{ "**/**/x", "x", true },
}

local REACHES: { { any } } = {
	{ "types/**", "types/", true },
	{ "types/sub/*.json", "types/", true },
	{ "types/api.json", "types/", true },
	{ "types", "types/", false },
	{ "typesetting/**", "types/", false },
	{ "types*/**", "types/", false },
	{ "type?/**", "types/", false },
	{ "**", "types/", false },
	{ "*.md", "types/", false },
	{ "**/types/**", "types/", false },
	{ "a/types/**", "a/types/", true },
	{ "a/**", "a/types/", false },
	{ "defs.d.luau", "defs.d.luau", true },
	{ "src/defs.d.luau", "src/defs.d.luau", true },
	{ "src/**", "src/defs.d.luau", false },
	{ "src/*.d.luau", "src/defs.d.luau", false },
	{ "defs.d.luau/**", "defs.d.luau", false },
	{ "defs.d.lua?", "defs.d.luau", false },
	{ "**", "defs.d.luau", false },
}

return function(report: Report)
	local wrong = {}
	for _, case in CASES do
		local pattern, path, expected = case[1] :: string, case[2] :: string, case[3] :: boolean
		if glob.match(pattern, path) ~= expected then
			table.insert(wrong, `{pattern} {if expected then "should match" else "should not match"} {path}`)
		end
	end
	report(#wrong == 0, `the glob matcher agrees on {#CASES} cases`, if #wrong == 0 then "all agree" else table.concat(wrong, "; "))

	local bad = {}
	for _, case in REACHES do
		local pattern, output, expected = case[1] :: string, case[2] :: string, case[3] :: boolean
		if glob.reaches(pattern, output) ~= expected then
			table.insert(bad, `{pattern} {if expected then "should reach" else "should not reach"} {output}`)
		end
	end
	report(#bad == 0, `glob.reaches agrees on {#REACHES} cases`, if #bad == 0 then "all agree" else table.concat(bad, "; "))
end
