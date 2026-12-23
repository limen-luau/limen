--!strict
-- Root module of limen's published pack helper API (`require("@limen")`).
-- Exposes the API version alongside every published helper submodule.

local changes = require("@self/changes")
local comments = require("@self/comments")
local commits = require("@self/commits")
local findings = require("@self/findings")
local glob = require("@self/glob")
local runtime = require("@self/runtime")
local version = require("@self/version")

export type Runtime = runtime.Runtime
export type Glob = glob.Glob
export type CommitMessage = commits.Message
export type CommitEntry = commits.Entry
export type CommitPolicy = commits.Policy
export type AddedLine = changes.AddedLine
export type FileStatus = changes.FileStatus
export type ChangedFile = changes.ChangedFile
export type ChangeCommit = changes.Commit
export type ChangeSet = changes.ChangeSet
export type CommentKind = comments.Kind
export type CommentLine = comments.Line
export type FindingSeverity = findings.Severity
export type Finding = findings.Finding
export type FindingsDocument = findings.Document

return table.freeze({
	version = version,
	runtime = runtime,
	glob = glob,
	commits = commits,
	changes = changes,
	comments = comments,
	findings = findings,
})
