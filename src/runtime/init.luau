--!strict
-- The runtime this process is running on, behind the interface in ./types.
-- Everything outside src/runtime/ requires this, never a runtime's own modules.

local types = require("@self/types")

export type ExitStatus = types.ExitStatus
export type Runtime = types.Runtime
export type Child = types.Child
export type Request = types.Request
export type Response = types.Response
export type Server = types.Server
export type RequestOptions = types.RequestOptions
export type Capability = types.Capability
export type RunResult = types.RunResult
export type SpawnOptions = types.SpawnOptions

local runtime: Runtime = if string.match(_VERSION, "^Lune ")
	then require("@self/lune") :: any
	else require("@self/lute") :: any

return runtime
