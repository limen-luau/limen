--!strict
-- A person's layer: the rules one person holds every repository they work in
-- to, whoever's project it is. It sits between the framework's defaults and a
-- product, as git's global config sits between the system's and a
-- repository's, and user settings sit beneath a project's:
--
--   base, then the person, then the product, then the target
--
-- It lives outside any repository the framework runs on, so its absence is
-- normal. It is found, as git finds its global config:
--
--   LIMEN_PERSON                   a pack directory; set and empty, no layer
--   $XDG_CONFIG_HOME/limen/person, else ~/.config/limen/person
--                                used when it holds a pack.json
--
-- A process chooses its layer once, at its entry point, with `use`; a pack
-- composed without saying otherwise gets that one. Nothing chosen means none,
-- so code that composes a pack without an entry point, such as a test, gets no
-- layer it did not ask for.

local runtime = require("@runtime")

local person = {}

person.VARIABLE = "LIMEN_PERSON"

-- The person's pack directory, or nil when there is none.
function person.locate(): string?
	local named = runtime.env(person.VARIABLE)
	if named ~= nil then
		return if named == "" then nil else (string.gsub(named, "\\", "/"))
	end
	local config = runtime.env("XDG_CONFIG_HOME")
	if not config or config == "" then
		local home = runtime.env("USERPROFILE") or runtime.env("HOME")
		if not home then
			return nil
		end
		config = `{home}/.config`
	end
	local dir = (string.gsub(`{config}/limen/person`, "\\", "/"))
	return if runtime.isFile(`{dir}/pack.json`) then dir else nil
end

local chosen: string? = nil

-- Sets the layer this process composes, or none.
function person.use(dir: string?)
	chosen = dir
end

function person.chosen(): string?
	return chosen
end

return table.freeze(person)
