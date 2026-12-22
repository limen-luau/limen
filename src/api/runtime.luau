--!strict
-- Published runtime helper for pack checks (`require("@jig/runtime")`).
-- Exposes jig's cross-runtime (Lune and Lute) adapter without exposing internal
-- modules.

local runtime = require("../runtime")
local types = require("../runtime/types")

export type ExitStatus = types.ExitStatus
export type RunResult = types.RunResult
export type Child = types.Child
export type SpawnOptions = types.SpawnOptions
export type Request = types.Request
export type Response = types.Response
export type Server = types.Server
export type RequestOptions = types.RequestOptions
export type Capability = types.Capability
export type Runtime = types.Runtime

return runtime
