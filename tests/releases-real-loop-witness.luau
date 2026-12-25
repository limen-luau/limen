--!strict
-- Confirms tests/releases-real-loop.luau fails on all four completion-test
-- parts (freeze, tag, open-line, no-push) until the release and open-line
-- workflows the milestone plans exist. Registered in tests/modules.luau so
-- the suite runs it; the real test stays unregistered while it is meant to
-- fail.
--
--   lune run tests/releases-real-loop-check.luau   (this file is a suite module)

local runtime = require("@runtime")

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))
local SCRIPT = `{ROOT}/tests/releases-real-loop.luau`

local PARTS = { "freeze", "tag", "open-line", "no-push" }

local function witness(report: (ok: boolean, label: string, detail: string) -> ())
	local result = runtime.run(runtime.executable, { "run", SCRIPT })
	local output = result.stdout .. "\n" .. result.stderr

	local missing: { string } = {}
	for _, part in PARTS do
		if not string.find(output, `FAIL {part}:`, 1, true) then
			table.insert(missing, part)
		end
	end

	local ok = result.code ~= 0 and #missing == 0
	local detail: string
	if result.code == 0 then
		detail = "exited 0; expected a nonzero exit code without --reference"
	elseif #missing > 0 then
		detail = `missing a "FAIL <part>:" line for: {table.concat(missing, ", ")}`
	else
		detail = `exit code {result.code}; all four parts (freeze, tag, open-line, no-push) reported failing`
	end
	report(ok, "releases-real-loop fails on all four completion-test parts without --reference", detail)
end

return witness
