--!strict
-- Published path-glob helper for pack checks (`require("@limen/glob")`).
-- Matches /-separated relative paths against *, ? and whole-segment **.

local glob = require("../scope/glob")

export type Glob = glob.Glob

return glob
