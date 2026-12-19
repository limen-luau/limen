--!strict
-- What a validated target means where a field has moved: its setup, read the
-- same way by every command that runs one, and what in it is deprecated.

local types = require("./types")

local target = {}

-- The target's setup: its own, else its oracles' setup, the deprecated place
-- for it; empty when it has neither.
function target.setupOf(t: types.Target): { types.Command }
	if t.setup then
		return t.setup
	end
	if t.oracles and t.oracles.setup then
		return t.oracles.setup
	end
	return {}
end

-- Each field of the target that still works and has moved, with where it goes.
function target.deprecations(t: types.Target): { string }
	local found = {}
	if t.oracles and t.oracles.setup then
		table.insert(found, "target.oracles.setup is deprecated: move it to target.setup, which a run's worktree, its workspaces and the oracles all read")
	end
	return found
end

return table.freeze(target)
