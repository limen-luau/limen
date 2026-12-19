--!strict
-- The nodes that do work in a target, from its brief to its record:
--
--   brief       deterministic   the brief, moved from queued/ to active/
--   worktree    deterministic   a worktree of the target for the run
--   setup       deterministic   the target's setup, in the worktree
--   preflight   deterministic   the Done when commands on the base, at no cost
--   session     agent           a harness session in the worktree
--   commit      deterministic   the session's commit plan, committed
--   integrate   deterministic   the target's branch fast-forwarded, once accepted
--   record      deterministic   the run's record, into the target's planning
--
-- and every gate of the gate library. A workflow uses them by name once
-- `register` has added them to its registry.

local agent = require("@self/agent")
local deterministic = require("@self/deterministic")
local gates = require("@gates")
local planningNodes = require("@planning/deterministic")
local workflow = require("@workflow")

local work = {}

function work.register(implementations: workflow.Implementations)
	workflow.register(implementations, "deterministic", "brief", planningNodes.brief)
	workflow.register(implementations, "deterministic", "worktree", deterministic.worktree)
	workflow.register(implementations, "deterministic", "setup", deterministic.setup)
	workflow.register(implementations, "deterministic", "preflight", deterministic.preflight)
	workflow.register(implementations, "agent", "session", agent.session)
	workflow.register(implementations, "agent", "handoff", agent.handoff)
	workflow.register(implementations, "deterministic", "commit", deterministic.commit)
	workflow.register(implementations, "deterministic", "integrate", deterministic.integrate)
	workflow.register(implementations, "deterministic", "record", planningNodes.record)
	gates.register(implementations)
end

return table.freeze(work)
