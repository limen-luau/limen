--!strict
-- Published Conventional Commits helper for pack checks (`require("@limen/commits")`).
-- Exposes commit parsing, git-log formatting/reading, and policy evaluation on
-- plain policy objects without exposing limen's internal pack loader.

local commits = require("../conventions/commits")

export type Policy = commits.Policy
export type Rule = commits.Rule
export type Finding = commits.Finding
export type Message = commits.Message
export type Entry = commits.Entry
export type Broken = commits.Broken

return table.freeze({
	parse = commits.parse,
	logArgs = commits.logArgs,
	entries = commits.entries,
	validate = commits.validate,
	findings = commits.findings,
	check = commits.check,
	log = commits.log,
	describe = commits.describe,
	example = commits.example,
})
