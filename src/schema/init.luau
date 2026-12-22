--!strict
-- Schema v0: types, validators, and a loader for packs and targets on disk.

local checker = require("@self/checker")
local install = require("@self/install")
local load = require("@self/load")
local locate = require("@self/locate")
local regex = require("@self/regex")
local types = require("@self/types")
local validate = require("@self/validate")

export type Glob = types.Glob
export type TargetGlobs = types.TargetGlobs
export type PackRef = types.PackRef
export type Role = types.Role
export type Pack = types.Pack
export type PackCheck = types.PackCheck
export type PackSeat = types.PackSeat
export type Target = types.Target
export type Planning = types.Planning
export type Check = types.Check
export type Command = types.Command
export type Policy = types.Policy
export type PolicyRule = types.PolicyRule
export type PolicyLayer = types.PolicyLayer
export type ComposedPolicy = types.ComposedPolicy
export type Integration = types.Integration
export type Launcher = types.Launcher
export type LauncherArg = types.LauncherArg
export type ChangedFile = types.ChangedFile
export type SnapshotRole = types.SnapshotRole
export type HandoffReceiver = types.HandoffReceiver
export type SeenInputs = types.SeenInputs
export type Snapshot = types.Snapshot
export type RunNodeKind = types.RunNodeKind
export type RunPolicyMode = types.RunPolicyMode
export type SessionOutcome = types.SessionOutcome
export type ActiveRunState = types.ActiveRunState
export type PinValue = types.PinValue
export type RunEventKind = types.RunEventKind
export type SessionReported = types.SessionReported
export type RunEvent = types.RunEvent
export type ActiveRun = types.ActiveRun
export type ActiveRuns = types.ActiveRuns
export type SessionEventKind = types.SessionEventKind
export type SessionTool = types.SessionTool
export type SessionMcpServer = types.SessionMcpServer
export type SessionInit = types.SessionInit
export type SessionEvent = types.SessionEvent
export type CatalogOrigin = types.CatalogOrigin
export type CatalogSocket = types.CatalogSocket
export type CatalogRole = types.CatalogRole
export type CatalogCheck = types.CatalogCheck
export type CatalogContributions = types.CatalogContributions
export type CatalogPack = types.CatalogPack
export type CatalogMatrixRow = types.CatalogMatrixRow
export type CatalogLayer = types.CatalogLayer
export type CatalogSeat = types.CatalogSeat
export type CatalogTarget = types.CatalogTarget
export type Catalog = types.Catalog
export type LoadedPack = load.LoadedPack
export type LoadedCheck = load.LoadedCheck
export type LoadedSeat = load.LoadedSeat
export type FileOrigin = load.FileOrigin
export type RoleOrigin = load.RoleOrigin
export type SeatOptions = load.SeatOptions
export type Layer = load.Layer
export type PackForOptions = load.PackForOptions
export type Issues = validate.Issues
export type CheckerOptions = checker.Options
export type LockEntry = install.LockEntry
export type Lock = install.Lock
export type Resolved = install.Resolved
export type Installed = install.Installed

local merge = require("@self/merge")
local person = require("@self/person")

return table.freeze({
	checker = checker,
	install = install,
	regex = regex,
	validate = validate,
	load = load,
	locate = locate,
	merge = merge,
	person = person,
})
