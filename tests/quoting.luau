--!strict
-- An allowed command is allowed however a client quotes the paths it names.
-- A client asked to run a command with paths in it may put each in double or
-- single quotes, and turn its slashes, as one docs writer did, quoting both
-- paths of `limen work show` with backslashes in them, and was refused. Every
-- path an allow list entry names matches bare and quoted, either way, while a
-- wildcard still admits nothing that ends, chains or substitutes a command,
-- quoted or not. Read through a matcher of the regular expressions the
-- launcher writes, as a client that matches by regular expression reads them.
--
-- Run from tests/run.

local launch = require("@workflow/launch")
local regex = require("./fixtures/regex")
local runtime = require("@runtime")
local schema = require("@schema")

type Report = (ok: boolean, label: string, detail: string) -> ()

-- A run's commands as a packet names them, its paths as a Windows machine's.
local LIMEN = "C:/Users/someone/limen/limen.luau"
local RUN = "C:/Users/someone/limen/runs/20261126T190825Z-3efcd3"
local SHOW = `lune run {LIMEN} work show {RUN}`
local DONE = `lune run {LIMEN} work done {RUN}`
local FILES = `lune run {LIMEN} work files {RUN}`

local function back(path: string): string
	return (string.gsub(path, "/", "\\"))
end

return function(report: Report)
	local regexLauncher: schema.Launcher = {
		id = "regex-client",
		command = { "regex-cli", "-p", "{prompt}" },
		allow = { "command(regex:^(& )?{command}$)" },
		matches = "regex",
		slashes = "either",
		hardening = { "--settings", '{"permissions":{"allow":{allowJson}}}' },
		spend = false,
	}
	local allow = { SHOW, DONE, `{DONE} *`, FILES, `{FILES} *`, 'lune run limen notes for t.json "*" --checkout c' }
	local _, args = launch.argv(regexLauncher, { prompt = "PROMPT", workspace = "/w", run = RUN, allow = allow })
	local settings = runtime.jsonDecode(args[#args]) :: any
	local rules: { string } = settings.permissions.allow
	local function allowed(command: string): boolean
		for _, rule in rules do
			if regex.matches(regex.inside(rule), command) then
				return true
			end
		end
		return false
	end
	local function each(commands: { string }, want: boolean): { string }
		local wrong = {}
		for _, command in commands do
			if allowed(command) ~= want then
				table.insert(wrong, command)
			end
		end
		return wrong
	end

	-- The matcher reads as the client does: what the shipped list allowed
	-- before is allowed, and what it refused is refused.
	local plain = { SHOW, `& {SHOW}`, `lune run {back(LIMEN)} work show {back(RUN)}`, `{DONE} --note "it is done"` }
	local wrong = each(plain, true)
	report(#wrong == 0, "each command as the packet names it, its slashes either way, is allowed", if #wrong == 0 then `{#plain} command(s)` else table.concat(wrong, " | "))

	-- What the docs writer ran, refused: both paths in double quotes, with
	-- backslashes; and its twin in single quotes.
	local writer = `lune run "{back(LIMEN)}" work show "{back(RUN)}"`
	local single = `lune run '{back(LIMEN)}' work show '{back(RUN)}'`
	wrong = each({ writer, single }, true)
	report(#wrong == 0, "limen work show with both paths quoted, as the docs writer ran it, double or single, is allowed", if #wrong == 0 then writer else table.concat(wrong, " | "))

	local quoted = {
		`lune run "{LIMEN}" work show {RUN}`,
		`lune run {LIMEN} work show '{RUN}'`,
		`& lune run "{LIMEN}" work show "{RUN}"`,
		`& lune run "{back(LIMEN)}" work show '{RUN}'`,
		`lune run "{LIMEN}" work done "{RUN}" --note "it is done"`,
		`lune run '{LIMEN}' work files '{back(RUN)}'`,
		`lune run "{LIMEN}" work files "{RUN}" "docs/guide"`,
	}
	wrong = each(quoted, true)
	report(#wrong == 0, "every path an entry names matches bare or quoted, each on its own, with either slash", if #wrong == 0 then `{#quoted} command(s)` else table.concat(wrong, " | "))

	-- A quote never lets a second command through, nor a path the entry does
	-- not name, nor quotes that do not pair.
	local refused = {
		`{SHOW}; Set-Content -Path chained.txt -Value x`,
		`lune run "{LIMEN}" work show "{RUN}"; Set-Content -Path chained.txt -Value x`,
		`lune run '{LIMEN}' work show '{RUN}' && Set-Content -Path chained.txt -Value x`,
		`lune run "{LIMEN}" work show "{RUN}" | Set-Content -Path chained.txt`,
		`lune run "{LIMEN}" work done "{RUN}" --note "a; Set-Content -Path chained.txt -Value x"`,
		`lune run "{LIMEN}" work done "{RUN}" --note "$(Set-Content -Path chained.txt -Value x)"`,
		`lune run "{LIMEN}" work files "{RUN}" "docs; Set-Content -Path chained.txt -Value x"`,
		`lune run "{LIMEN}' work show "{RUN}"`,
		`lune run "{LIMEN}" work show "{RUN}/../other"`,
		`lune run "{LIMEN}" work show "C:/Users/someone/elsewhere"`,
		`lune run "{LIMEN} work show {RUN}"`,
	}
	wrong = each(refused, false)
	report(#wrong == 0, "a chained or substituted command is refused, quoted or not, and so is a path not named or quotes that do not pair", if #wrong == 0 then `{#refused} command(s)` else table.concat(wrong, " | "))

	-- The chained witness of the live allow list, offline: with a wildcard
	-- that would take any words, quoting the allowed part changes nothing.
	local _, liveArgs = launch.argv(regexLauncher, { prompt = "PROMPT", workspace = "/w", run = "/r", allow = { "lune --version *" } })
	local liveRules: { string } = (runtime.jsonDecode(liveArgs[#liveArgs]) :: any).permissions.allow
	local chained = 0
	for _, command in { "lune --version now; Set-Content -Path chained.txt -Value x", 'lune --version "now"; Set-Content -Path chained.txt -Value x' } do
		for _, rule in liveRules do
			if regex.matches(regex.inside(rule), command) then
				chained += 1
			end
		end
	end
	report(chained == 0 and regex.matches(regex.inside(liveRules[1]), "lune --version now"), "a command chained to an allowed one whose * takes any words is refused, quoted or not", `{chained} chained command(s) matched`)

	-- A client that matches commands as written is given each quoted form.
	local literalLauncher: schema.Launcher = {
		id = "literal-client",
		command = { "literal-cli", "-p", "{prompt}", "--allowedTools", "{allow}" },
		allow = { "Bash({command})", "PowerShell({command})" },
		spend = true,
	}
	local _, literalArgs = launch.argv(literalLauncher, { prompt = "PROMPT", workspace = "/w", run = RUN, allow = { SHOW } })
	local forms = { `Bash({SHOW})`, `Bash(lune run "{LIMEN}" work show "{RUN}")`, `Bash(lune run '{LIMEN}' work show '{RUN}')`, `PowerShell(lune run "{LIMEN}" work show "{RUN}")` }
	local missing = {}
	for _, form in forms do
		if not table.find(literalArgs, form) then
			table.insert(missing, form)
		end
	end
	report(#missing == 0, "a launcher that matches commands as written allows each with every path in double quotes, and in single quotes", if #missing == 0 then `{#forms} form(s)` else table.concat(missing, " | "))
end
