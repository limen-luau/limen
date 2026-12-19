--!strict
-- Commit conventions shared by check scripts, packets, the commit node, and
-- `jig commits check`: commit message policies and commit plan evaluation.

local commits = require("@self/commits")
local plan = require("@self/plan")

return table.freeze({
	commits = commits,
	plan = plan,
})
