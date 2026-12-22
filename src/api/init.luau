--!strict
-- Root module of jig's published pack helper API (`require("@jig")`).
-- Exposes the API version alongside every published helper submodule.

local commits = require("@self/commits")
local glob = require("@self/glob")
local runtime = require("@self/runtime")
local version = require("@self/version")

export type Runtime = runtime.Runtime
export type Glob = glob.Glob
export type CommitMessage = commits.Message
export type CommitEntry = commits.Entry
export type CommitPolicy = commits.Policy

return table.freeze({
	version = version,
	runtime = runtime,
	glob = glob,
	commits = commits,
})
