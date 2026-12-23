# Workflows

A workflow is a graph of typed nodes in a JSON file, such as
`workflows/sprint.json`. `limen run` drives a workflow and writes every piece of
run state into its own directory under `runs/`, allowing a run to pause at any
node and resume later in a fresh process from that directory alone.

## Node kinds and execution

Every node declares one of four kinds.

| Kind | What it is | What it is given |
| :--- | :--- | :--- |
| `deterministic` | Code. | The run's shared state, its inputs, an optional positive integer attempt counter (defaulting to `1`), and tools that refuse to start any program driven by a registered harness or a client pack launcher. When the active runtime supports spawning child processes, workflow tools also expose optional cooperative scheduling helpers (`defer` to schedule callbacks and `sleep` to delay for a given number of seconds); both are `nil` when spawning is unavailable. |
| `gate` | Code or an external command that passes or fails with findings and changes nothing. | Before any gate runs, a version-1 JSON gate snapshot is written outside the worktree. Built-in gates receive the same context as a deterministic node; command-list gates receive only their expanded command arguments (`{limen}`, `{snapshot}`) and the worktree environment, with no internal run state or engine tools. |
| `agent` | Work by an agent: the run pauses at it for a client, just as it pauses at a `human` node for a person. | A workspace and a packet per attempt, its `budget`, and the feedback of whatever failed its last attempt. |
| `human` | A question with named answers. | Nothing: the run waits for a person, or for its policy. |

Each node advances to its `next` node, and a node without `next` ends the run.
A `human` node branches through `on`, which maps each offered answer to the
next node. An `agent` node lists gate or deterministic nodes in `checks` that
judge each attempt in order. The first failing check sends its findings to a
new attempt, up to `retries` additional attempts and never more than twice. A
check that also sits on the workflow path is recorded there with its latest
outcome. If a check fails after attempts are exhausted, the agent node is
recorded as failed and the run follows that check's failure route. Any node
that fails for good routes to its `onFail` node when set, or stops the run
otherwise.

An agent node numbers its attempts monotonically across every visit during the
run. A second visit, such as after a person answers `revise`, continues from
the previous visit's last attempt so no attempt's packet, transcript, inputs,
or workspace overwrites an earlier one. If a file already exists where an
attempt needs to write, the node stops and names that file. If a run directory
lacks saved attempt counters, numbering continues past the highest attempt
recorded in its node files. Whenever a run stops for any reason, it passes
through the workflow's `finally` node when one is declared.

Two limits keep every run finite. `limits.visits` caps how many times any one
node can be visited, and every workflow whose edges form a cycle must set it.
`limits.usd` stops the run before starting a node or next attempt whose budget
would push total spending past the ceiling. An attempt worked by a client whose
launcher declares `"spend": false` adds zero dollars toward `limits.usd`
because spend is unreported, and the record notes that dollars were not
reported; its node's `turns` or `seconds` cap bounds it instead, and an attempt
whose node names neither is refused with the missing bound named. A client that
no launcher started has unknown spend reporting, so its attempt counts at its
budget's full dollar amount.

A node's `role` and `budget` can reference values from shared run state, such
as `"{brief.role}"` and `"{brief.budget}"`, resolved when the node runs. A
budget expression that resolves to nothing fails the node before any session
starts. Both workflow nodes and check nodes executed against an agent attempt can
return pins (facts the run fixes in place, such as the base commit, the person
layer, pinned setup outputs, or the commits created), which the runner merges
and persists into `run.json` immediately so retries and later nodes observe
them, then appends a `run.pinned` event to `events.jsonl` whenever the merge
contains qualifying scalar pins (see [Live run events](#live-run-events)).

A node can pass a typed handoff value to a later node. The sender declares
`"handoff": { "to": "<node>", "schema": "<id>" }` and returns a value validated
against `schemas/handoffs/<id>.json` through the shared JSON Schema validator
(see [schemas.md](schemas.md)). Handoff workflows audit the handoff schema
before opening work so an invalid schema fails before any client starts. When a
handoff schema declares decision anchors, the sender's packet automatically
asks for code anchors on code-explaining decisions while keeping file paths
forbidden elsewhere in the handoff. Decision anchors stay in the recorded
handoff for downstream steps such as note generation, while Limen strips them
before `clearance` checks and before receiver delivery so code paths never
reach a restricted writer. The receiver lists the sender in `receives` and
receives that handoff value alone, without shared run state, and with
`"history": "none"` receives no records of earlier nodes either.

An agent node declares what its sessions read in `inputs`: `"brief"`, `"diff"`,
`"transcripts"` of earlier sessions, or target file globs. A node that
condenses a handoff receives exactly those inputs, and the run stores a copy in
`inputs/` so gates can verify what the sender handed on against what it saw.

`limen run` validates the workflow graph before executing any node. Validation
checks that node ids are unique; every `start`, `next`, `onFail`, `on`, check,
and `finally` names an existing node; every node is reachable; every cycle has
a visit limit; agent retries do not exceed 2; every human answer leads
somewhere and every non-interactive mode has a policy for it; every `gate`
node's `run` is either a registered built-in identifier or a non-empty array of
non-empty command strings while `deterministic` and `agent` nodes name
registered built-in implementations; an optional non-empty `claim` string
appears solely on `gate` nodes; an optional boolean `allowNoChange` property
appears solely on `agent` nodes; and every handoff targets a later node that
receives it with an existing schema.

### Zero-edit agent completion

Implementation stages exist to edit code and fail when closed untouched without
a commit plan, whereas stages such as documentation can legitimately finish
with no edits after internal refactors. Rather than relaxing commit checks
globally, workflow authors opt individual `agent` nodes into clean zero-edit
completion by setting `"allowNoChange": true` in a standalone workflow
definition or a workflow override `patch` (workflow schema `0.2.0`).

When an `agent` node sets `allowNoChange` to `true` and finishes with an
untouched worktree, the node succeeds even if the client wrote no commit plan
or submitted a zero-commit plan omitting the `nothing` field. In that outcome,
the agent step records a concise no-change summary, the plan gate passes, and a
downstream commit step completes cleanly without creating a new commit,
removing the commit plan file only when it exists on disk. Supplying an empty
or blank `nothing` string in a zero-commit plan is rejected, and required brief
flags are enforced even during a planless zero-edit close. Whenever pending
worktree edits exist, omitting the commit plan or submitting a zero-commit plan
fails regardless of `allowNoChange`, checking for pending edits before
inspecting `nothing` and listing every modified entry.

To avoid configuration drift between an agent step and its commit step,
downstream commit steps infer no-change eligibility automatically by tracing
backward along `next` edges across intervening `gate` nodes only, stopping at
any other intermediate node kind. A no-change commit step verifies that the run
branch holds at least one prior commit ahead of base and that no uncommitted
edits remain outside `.limen/`. Gate scripts run isolated from internal workflow
definitions, so Limen forwards `allowNoChange` into the gate snapshot (snapshot
schema `0.3.0`) whenever the target agent step enables it. Propagating
`allowNoChange` across non-gate intermediate nodes or waiving required brief
flags on zero-edit runs is not built yet.

| Property | Scope | Default | Rules |
| :--- | :--- | :--- | :--- |
| `allowNoChange` (node) | `agent` nodes in standalone workflows (schema `0.2.0`) | `false` (omitted) | Optional boolean; rejected on `deterministic`, `gate`, and `human` nodes and for non-boolean values |
| `allowNoChange` (override) | Patched `agent` nodes in workflow overrides (schema `0.2.0`) | Inherited from base workflow | Optional boolean; rejected on non-agent nodes and for non-boolean values |
| `allowNoChange` (snapshot) | Gate snapshot exposed to gate scripts (schema `0.3.0`) | Omitted unless the target agent step enables it | Optional boolean forwarding the target agent node's zero-edit setting to isolated plan checks |

## External gate commands

A `gate` node requires `run` with no default value. It accepts either a
registered built-in workflow identifier string or a non-empty array of
non-empty command strings that invoke an external check. Command-list execution
is valid exclusively on `gate` nodes and gate override `patch` entries;
`deterministic` and `agent` nodes require registered built-in implementations,
and empty command arrays or blank argument strings fail validation.

A `gate` node, or a gate node override `patch`, also accepts an optional
non-empty `claim` string stating what passing guarantees. Validation rejects
`claim` on `deterministic`, `agent`, and `human` nodes, and rejects empty
`claim` strings on `gate` nodes.

Before any gate runs, whether built-in or external, Limen writes a
schema-verified version-1 JSON snapshot in a run-level folder outside the
worktree so uncommitted-change detection, `git status`, clean-tree checks, and
ownership checks never mistake the snapshot for worktree edits. External check
commands are isolated to the snapshot file with no access to internal run
state, engine tools, or any agent harness. Import checks permit runtime helpers
and shared libraries while forbidding direct or transitive dependencies on
harness implementations beyond type definitions. Any check that inspects git
history runs `git` directly against the worktree path recorded in the snapshot.

For command-list gates, Limen expands two optional placeholders wherever they
appear inside each argument, passing arguments without placeholders verbatim,
and launches the command in the active worktree with worktree environment
variables applied (or in the run directory when no worktree exists).

| Placeholder | Expands to |
| :--- | :--- |
| `{limen}` | `limen`'s installation root directory |
| `{snapshot}` | The absolute path of the generated version-1 gate snapshot file |

### Gate snapshot format

The version-1 snapshot is a closed, schema-verified JSON object governed by
gate snapshot schema `0.3.0`. Only payload version `1` is
accepted, unknown properties are forbidden, non-boolean `allowNoChange` values
are rejected, and empty strings for `plan`, `flags` entries, or `seen`'s input
directory, as well as invalid receiving node identifiers in `receiver`, are
rejected. `changed` and `paths` default to empty arrays, `policies` defaults to
an empty object, and optional fields are omitted when not applicable.

| Field | Required | Contents |
| :--- | :--- | :--- |
| `version` | Yes | Snapshot payload version (`1`; only version `1` is accepted) |
| `run` | Yes | Run identifier |
| `node` | Yes | Gate node identifier |
| `attempt` | Yes | Attempt number (`>= 1`) |
| `changed` | Yes | Array of status-code and unquoted relative-name pairs from NUL-delimited porcelain `git status` output (shared with commit-plan checking), omitting Limen's private `.limen/` worktree folder, preserving spaces, quotation marks, and non-ASCII characters unquoted, and reporting only the new destination for renames and copies |
| `paths` | Yes | Sorted, unique list of recorded tool-call paths |
| `policies` | Yes | Composed pack policies map |
| `worktree`, `base`, `head` | No | Active worktree directory, base commit, and `HEAD` commit (omitted when not applicable) |
| `role`, `brief`, `handoff` | No | Optional role, brief, and handoff context fields (omitted when not applicable). `handoff` prefers the judged attempt's pending packet handoff before falling back to any previously accepted handoff |
| `plan` | No | Non-empty string locating the session commit plan (omitted when the run has no active worktree) |
| `flags` | No | Array of non-empty strings listing brief questions the judged session must answer (omitted when no brief questions apply or the checked agent receives handoffs instead of the brief) |
| `receiver` | No | Object holding the receiving node identifier, resolved role scope, declared inputs list, all target-resolved pack roles, and optional target identifier (omitted when no active handoff targets a node with a role) |
| `seen` | No | Object holding the recorded input directory and relative file list for the handoff sender (omitted when no sender input manifest was captured) |
| `allowNoChange` | No | Optional boolean forwarded when the judged agent step enables zero-edit completion (omitted unless the target agent step enables it) |

Several version-1 snapshot fields (`role`, `paths`, `head`, and pack policies
other than `comments` and `commits`) are emitted for forward compatibility even
when no bundled external check script reads them.

### Exit status and output protocol

Command-list gate nodes communicate strictly through exit codes and plain
non-blank lines on standard output or standard error; structured JSON findings
reports are supported for seated pack checks via `{findings}` rather than
workflow gate nodes (see [packs.md#seated-packs](packs.md#seated-packs)).

| Exit code | Outcome | Summary and feedback |
| :--- | :--- | :--- |
| `0` | Pass | First line of stdout is the summary; empty stdout produces a generated pass message naming the gate node |
| `1` | Fail | First line of stdout is the summary, and later non-blank stdout lines become findings and agent feedback; empty stdout produces a generated fail message naming the gate node |
| Any other | Fail | Emits `"the check could not run"` as summary with non-blank stderr lines as feedback; empty stderr reports the numeric exit status |

Capturing standard error on unexpected non-zero exits requires a runtime that
supports writing to standard error (see [runtimes.md](runtimes.md)).

When a run directory is configured, command-list gates write full verbatim
standard output and standard error to `logs/<node>-<attempt>-<n>.log` inside
the run directory and store the executed command text, exit status, and
relative log location in node details and in the `Command logs` sections of the
run report and run record (see [Command logs](#command-logs)). Unlike setup,
preflight, and command checks, command-list gates do not append an inline log
reference to their summary or feedback text.

Built-in claim lookups apply solely to the three built-in gates (`commands`,
`ownership`, and `paths`), whose verbatim claims live in the built-in gates
module's `CLAIMS` table. Command-list gates provide their run-record and
agent-packet descriptions through the gate node's optional `claim` string; a
script gate that omits `claim` receives a generic exit-zero fallback naming the
gate node rather than inheriting a built-in claim by identifier. In
`workflows/sprint.json`, the five external script gates (`comments`, `plan`,
`document-plan`, `clearance`, and `commit-rules`) declare explicit `claim`
strings for record continuity, including `plan` and `document-plan`, whose
declared claim mentions policy-compliant messages while commit message
validation runs in the `commit` step and `commit-rules` check.

## Overrides

A project refines a workflow without copying it by declaring an override that
names the base workflow, patches nodes by id, and adds or removes nodes.

```json
{
  "extends": "sprint",
  "patch": { "implement": { "retries": 1 }, "commit-rules": { "next": "lint" } },
  "add": [{ "id": "lint", "kind": "gate", "run": "commands", "next": "review", "onFail": "review" }]
}
```

Each entry in `patch` applies over the matching node as a JSON merge patch:
named fields are replaced, rewired (`next`, `on`, `onFail`), or added (such as
setting `allowNoChange` on an `agent` node), while unnamed fields remain
untouched and inherit their values from the base workflow. Top-level workflow fields (`id`, `version`,
`description`, `inputs`, `start`, `finally`, `limits`, and `report`) can be
patched in the same way. `"remove": ["paths"]` deletes nodes by id in the same
way Kustomize uses `$patch: delete`; any node still referencing a removed id
(such as an `implement` node listing it in `checks`) must be patched to update
that reference. Patching or removing an unknown id, adding an id that already
exists, or both patching and removing the same id is an error. The composed
graph undergoes full workflow validation.

`extends` names a workflow in `workflows/` or a path relative to the override
file. A pack registers its overrides in `workflows` keyed by the id of the
overridden workflow, so running `limen run sprint` with a brief for that pack's
target runs the pack's override in place of `workflows/sprint.json`.

## The run directory

Run directories live under `runs/`, which git ignores. Alongside individual run
folders and queue coordination files, `runs/` also holds `active.json` and
transient lock or temporary files, so callers scanning `runs/` must filter for
actual run folders. Before any gate runs, Limen also writes a version-1 JSON gate
snapshot into a run-level folder under the run directory, separate from the
worktree.

| File | Holds |
| :--- | :--- |
| `run.json` | The workflow as validated, the inputs, the policy, the `harness` metadata for the client or launcher used to start it (pinning optional `pack`, `packVersion`, layer-relative `file`, and `sha256` when started with a pack-declared launcher, alongside upward instructions and configuration locations), and the pins nodes and check nodes returned, including the `launcher` and optional non-empty `model` pinned once at the opening launched agent session. Rewritten atomically through a temporary file and rename whenever a node or check returns pins. |
| `state.json` | The checkpoint: the next node, visit counts per node, total spend, shared state, every handoff, optional carried reviewer note (`told`, holding `by`, `note`, `to`, and optional `from` for send-back or retry guidance), and optional active launch state (`Working.launched`, holding `launcher`, `attempt`, optional relative `transcript` path, and optional `model` while a launcher-managed client is running). Rewritten atomically after every visit through a temporary file and rename so a crash never leaves a partial file. |
| `events.jsonl` | Append-only JSON Lines log of live run progress events, starting at `seq` 1 on run creation and continuing across pauses, retries, and resumes (see [Live run events](#live-run-events)). |
| `nodes/<n>-<node>.json` | One file per visit, numbered from `001`. Closed agent nodes that experienced interrupted sessions store an optional `interruptions` list of objects holding `attempt`, `launcher`, `reason`, `wait`, and `transcript` (omitted when no interruptions occurred). Restricted write nodes also store an optional alphabetically sorted `ignored` list of relative path strings inside their details object whenever newly created files matching the worktree's git ignore rules were skipped during copy-back (omitted when none matched), including alongside refused entries when another failure occurs. |
| `handoffs/<node>.json` | Each value a node handed on. |
| `packets/<node>-<attempt>.md` | The packet an agent node gave its client, beside a format version `11` `.json` file holding the data it renders from plus a top-level `sources` provenance object omitted from the rendered Markdown (see [sprint.md#packet-provenance](sprint.md#packet-provenance)). Attempts are numbered across all visits to the node. When the attempt has an existing workspace directory on disk, Limen also writes the same rendered packet to `.limen/local/run/packet.md` inside that workspace (ensuring git ignores `.limen/`) and refreshes it on every new attempt so retries include prior rejection feedback. |
| `sessions/<node>-<attempt>-<n>.txt` | Raw output streamed incrementally from each client started by a launcher, beginning with a JSON metadata header line written before the client launches. Each complete newline-terminated output line is appended immediately as it arrives, with a trailing newline appended on exit when a client prints nothing so an empty body ends with a double newline. For reader-backed stream launchers and ACP launchers, Limen also writes a dedicated neutral, newline-delimited JSON session event log beside the raw transcript in a matching unique numbered attempt slot, conforming to `session-event` schema `0.3.0`; stream launchers without a configured reader emit no session event log. Target slots for both raw transcripts and session event logs are never overwritten, partial logs stay intact on interruption while resumed attempts claim the next numbered slot, and transcripts have no size limit or rotation. Session records carry optional `interrupted` (boolean, omitted unless interrupted), `refused` (boolean, omitted unless terminated by a policy-denied command or tool refusal), `refusedCommands` and `refusedPaths` (string arrays, omitted when no refusals occurred, propagated to session summaries, checkpoints, and session-ended checkpoint events), `wait` (seconds waited before retrying, omitted when not interrupted or when no retry followed), `reported` (object holding an optional non-empty `models` array of distinct answering model names in first-use order, omitted when no answering models were reported), and `reportError` (non-empty string capturing a post-session reporting failure reason, omitted when reporting succeeds or no report command is configured). |
| `logs/<node>-<attempt>-<n>.log` | Full verbatim standard output and standard error for every command executed during setup, setup reruns, preflight, `Done when` verification, target standing checks, seated pack checks, and command-list gates (see [Command logs](#command-logs)). Validated structured findings reports written by seated pack checks via `{findings}` are also stored in `logs/` beside the check log and referenced by `findingsFile` on the seated check result. Agent session transcripts stay separate under `sessions/`. |
| `awaiting.json` | What the run waits on while paused: a human node's question, or an agent node's packet, its hash, and where its client works. |
| `inputs/<node>-<attempt>/` | Copies of what a node declaring `inputs` was given to read. |
| `uncommitted/` | Backup of uncommitted work saved before retiring a dirty worktree: `tracked.patch` holds tracked diffs against `HEAD` (including binaries), and `untracked/` mirrors non-ignored untracked files while excluding `.limen` metadata and git-ignored files. Omitted when the worktree is clean at retirement (see [sprint.md#worktree-retirement-and-managing-runs](sprint.md#worktree-retirement-and-managing-runs)). |
| `record.json` | The run's record as structured data, once a `record` node writes it. |
| `report.md` | What ran, in order, and how the run ended, rendered from the files above, escaping pipe characters in recorded session end reasons, reported model names, and report failure text when building tabular Markdown records so pipelines or special characters do not corrupt tables and appending capped single-line refusal summaries to failed node outcomes when refusals occurred. Rewritten immediately after each interruption and includes an `Interruptions` section (omitted when none were recorded) listing node, attempt, reason, and wait duration or left-open status across visited and currently open nodes, reading dedicated node-detail interruption lists when present and falling back to scanning session records for interrupted entries, a `Command logs` section (omitted when no failed command has a recorded log) listing each failed command's node, optional check or step label, single-line command, optional exit status, and relative log location in visit order, deduplicated by relative log location and including failed checks from an active in-progress node, and a `Warnings` section (omitted when no warnings exist) displaying send-back command warnings from `answer.warned` events in `events.jsonl` (pairing each originating node identifier, falling back to `review` when missing, with its warning message in chronological order) alongside any requested-versus-reported model mismatch warnings. |

### Command logs

Every command executed during setup, setup reruns, preflight, `Done when`
verification, target standing checks, seated pack checks, and command-list
gates records its full standard output and standard error to a log file under
`logs/` inside the run directory. Storing logs inside the run directory rather
than the git worktree keeps complete diagnostic output alongside run metadata
while leaving `git status` clean and keeping logs out of commits, so you can
inspect full compiler or test failures without rerunning commands. Agent
session transcripts are managed separately under `sessions/`.

Each log filename joins the node identifier, attempt number, and a one-based
sequence index with hyphens and a `.log` extension
(`logs/<node>-<attempt>-<n>.log`). Before creating a file, the sequence counter
advances past any existing file for the same node and attempt so retries,
rechecks, and repeated commands within an attempt never overwrite earlier
evidence. Skipped setup steps and skipped standing checks produce no log files,
and logging is skipped cleanly whenever no run directory is configured. When a
seated pack check declares `{findings}` and writes a valid findings document,
Limen also saves that validated JSON report in `logs/` beside the check log using
the node id, attempt number, and check id (adding the seat slug on filename
collision) and records its run-relative path in `findingsFile` on the seated
check result (see [packs.md#seated-packs](packs.md#seated-packs)).

A command log opens with a command header line and an exit code header line (or
an error marker when invocation failed), followed by a blank line and the raw
output streams. Standard output and standard error are persisted verbatim as
emitted, preserving platform-specific paths and original CRLF line endings
without normalization. When both streams produce output, a stderr separator
line divides standard output from standard error; when only one stream has
content, no divider is inserted.

Summaries and agent feedback stay compact by keeping short bounded excerpts
(2000 bytes for `Done when` verification, 40 lines for preflight, setup, and
standing checks, and 15 lines in preflight problem text) computed by scanning
backward from the end of each stream rather than concatenating and splitting
large outputs in memory. Node details record each executed command's relative
log location, and setup step, seated check, and command-list gate details also
record the executed command text and exit code so reports and records can
display uniform failure metadata. Failing setup, setup rerun, preflight,
`Done when`, standing, and seated checks append a parenthesized log location
note to their summaries and feedback; command-list gates record their log
location in node details and in `Command logs` sections without appending an
inline note to summary or feedback text.

Both `report.md` and the run record include a `Command logs` section (omitted
when no failed command has a recorded log) listing each failed command's node
identifier, optional check or step label, single-line command text, optional
exit status, and relative log location. Entries appear in visit order and are
deduplicated by relative log location. `report.md` also includes failed checks
from an active in-progress node, whereas the run record reflects recorded
visits only.

Command logging is implemented as a pure helper over injected filesystem
callbacks and passed optionally into workspace step runners alongside the
attempt counter on deterministic and gate node contexts, letting gate,
deterministic, and workspace layers write logs consistently without coupling to
concrete runtime I/O.

| Interface / artifact | Default | Rules and behavior |
| :--- | :--- | :--- |
| Command log artifact (`logs/<node>-<attempt>-<n>.log`) | Created automatically for every executed command when a run directory is configured; omitted for skipped steps and checks or when no run directory is configured | Stored inside the run directory's `logs/` subfolder outside the git worktree; filename joins node identifier, attempt number, and a one-based sequence counter that skips occupied slots |
| Command log format | Written as raw bytes with original line endings preserved | Command header line, exit code header line (or error marker on invocation failure), blank separator line, verbatim stdout, an optional stderr separator line inserted only when both streams are non-empty, and verbatim stderr |
| Node details log reference | Omitted when no run directory is configured or when a step or check is skipped | Relative log location string stored on setup step results, preflight command entries, `Done when` command entries, standing target check entries, seated check entries, and command-list gate details; setup steps, seated checks, and command-list gates also store executed command text and exit status |
| Failure summary and feedback log reference | Omitted when no log file is written; not appended inline for command-list gates | Parenthesized relative log location note appended to failing summaries and feedback for setup, setup reruns, preflight, `Done when` commands, standing checks, and seated checks |
| `Command logs` report and record section | Omitted when no failed command has a recorded log | Markdown section listing each failed command's node identifier, optional check or step label, single-line command text, optional exit status, and relative log location in visit order, deduplicated by relative log location; `report.md` includes failed checks from an active in-progress node, while the run record reflects recorded visits only |
| Deterministic and gate context attempt counter | Falls back to `1` when omitted | Optional positive integer carrying the current visit or attempt count for deterministic and gate nodes |
| Workspace step logging option and result fields | No callback supplied; exit code and log location omitted for skipped steps | Optional log writer callback accepted by setup, rerun, and standing check options; step result entries carry optional exit code and relative log location fields |

Streaming command output directly to disk while a command runs (rather than
buffering stdout and stderr through the process runner first), log size caps,
and automatic retention or pruning of accumulated command logs across runs are
not built yet.

## Live run events

Every workflow run streams live progress through standalone JSON files:
`runs/<id>/events.jsonl` for per-run history, `runs/active.json` for a live
index of unfinished runs, and, for reader-backed stream sessions and ACP
sessions, a neutral newline-delimited JSON session event log beside each raw
transcript under `sessions/`. Keeping these files self-contained and backed by
published JSON schemas lets external viewers in any language discover active
runs from one file, validate records independently, and follow live run and
agent activity across clients in one shared shape without importing engine
modules or parsing internal checkpoints. No viewer application, terminal
display, or server for reading run or session event logs is built yet.

`events.jsonl` is created when a run starts and is strictly append-only. Each
line holds one complete JSON object, and earlier lines are never rewritten.
Every event carries four common fields: `at` (UTC ISO 8601 timestamp), `run`
(non-empty run identifier), `seq` (integer sequence number starting at `1`), and
`kind` (one of seventeen event kinds), followed by kind-specific fields.
Sequence numbers rise strictly by `1` for each written event, never repeat, and
carry across pauses, retries, and resumes. When a run resumes, Limen finds the
highest valid integer `seq` already present in `events.jsonl` and tracks the
counter in memory during the drive so sequence numbers stay monotonic without
rescanning the whole file on every transition. Viewers can persist their last
processed `seq` and resume cleanly from the next event.

Timestamps are written in UTC ISO 8601 format at whole-second precision, while
the published schemas also accept fractional seconds. Only session start and
end markers appear in `events.jsonl` so the run log stays compact and fast to
scan, while raw client output and neutral session events stream incrementally
under `sessions/`. Before launching a client, the runner verifies that no file
already occupies the target raw transcript slot or, when the launcher defines a
reader or uses ACP, the matching numbered session event log slot (aborting
before writing metadata or logging `session.started` if either slot is
occupied), writes the JSON metadata header line, and emits `session.started`
carrying the transcript's relative path under the run directory and any
requested `model`.
Because every complete newline-terminated output line is appended immediately
as it arrives, viewers can open the transcript named by `session.started` right
away and follow long-running attempts live, while a transcript cut off
mid-session still holds a valid header and complete lines. When a client exits
without printing any output lines, Limen appends one trailing newline so the file
ends with a double newline after the header.

Whenever a stream launcher configures a `reader` or a launcher uses the `acp`
protocol, Limen writes a dedicated neutral newline-delimited JSON session event
log beside the raw transcript as updates arrive rather than post-processing
after session completion. Live updates let observers follow activity across
clients in one shared shape and preserve earlier events if a session is
interrupted abruptly; resumed or retried attempts claim the next numbered log
slot rather than appending. Each line satisfies the `session-event` schema
(`0.3.0`), pairing one of ten event kinds (`init`, `text`, `call`, `result`,
`scratch`, `done`, `thought`, `plan`, `usage`, and `permission`) with a UTC
ISO 8601 timestamp (`at`), a 1-based per-session sequence number (`seq`), and
kind-specific payload fields with every serialized list field encoded as a JSON
array rather than an empty object. In stream sessions, adjacent `text`
fragments produced within a single transcript line merge into one logged entry
on disk to keep event log volume at or below the raw transcript line count,
while cross-line `text` entries, all other event kinds, and the unmerged
in-memory reader events used by internal workflow checks stay untouched. In ACP
sessions, consecutive `text` or `thought` chunks coalesce in place into a
single growing event entry and the log flushes atomically via temporary file
and rename after every update so live viewers tailing the log mid-turn see
growing messages without partial reads. Stream launchers without a configured
`reader` emit only the raw transcript and never create a session event log.
Per-message turn accounting inside stream session event logs and enforcing
transcript size limits or rotation are not built yet.

### Event kinds

All three published schemas forbid undeclared properties, so producers and
viewers adhere strictly to the keys defined for each event kind. Summary text
on `check.passed`, `check.failed`, and `node.closed` may be an empty string,
whereas identifier, launcher, reason, question, option, sender name, note, and
warning fields require non-empty strings, `answer.awaited` requires at least
one option, and `answer.warned` requires at least one non-empty string in both
`commands` and `allowed`.

| Kind | Additional required fields | Optional fields | When emitted and live state effect |
| :--- | :--- | :--- | :--- |
| `run.started` | `workflow` (workflow id), `version` (semver string), `policy` (`interactive` or `chained`) | `target` (non-empty string, omitted when not supplied in run inputs) | Immediately upon creating a fresh run, starting at `seq` `1` |
| `run.resumed` | None | `node` (non-empty string, omitted when no node is active) | When a paused, stopped, or interrupted run resumes, including recheck and retry resumes; omitted on the initial drive right after run creation |
| `run.pinned` | `node` (workflow id), `pins` (non-empty map of non-empty string keys to `PinValue`: boolean, finite number, or string, including empty strings, `0`, and `false`) | None | After a node or check persists returned pins to `run.json` and yields at least one qualifying scalar pin, or once during the opening launched agent session to pin `launcher` and optional non-empty `model` (omitting `model` when no model was selected and never mutating those pins on later sessions or retries); carries only newly merged scalars and is omitted when none qualify. A node's event appears after `node.opened` and before `node.closed`; a check's event appears after `checks.started` and before `check.passed` or `check.failed`, setting `node` to the check id while keeping `active.json` tracking on the owning node |
| `node.opened` | `node` (workflow id), `nodeKind` (`deterministic`, `gate`, `agent`, or `human`) | `role` (non-empty string, omitted when the resolved node has no role) | When a workflow node starts a visit |
| `attempt.noted` | `node` (workflow id), `attempt` (integer >= `1`), `by` (`person`), `name` (non-empty string), `note` (non-empty string) | None | Immediately before the matching `attempt.started` when a standalone client resume note opens a new attempt on a client-waiting agent node; omitted when resuming without a note |
| `attempt.started` | `node` (workflow id), `attempt` (integer >= `1`) | None | When an agent node creates a fresh attempt with its packet; sets `active.json` state to `waiting-for-client` |
| `session.started` | `node` (workflow id), `attempt` (integer >= `1`), `launcher` (non-empty string) | `transcript` (non-empty relative path confined inside the run directory, rejecting absolute paths and parent-directory traversal segments; omitted when no non-empty transcript location is supplied), `model` (non-empty string capturing the requested model passed to the client; empty strings are rejected and the field is omitted when no model was passed) | When a launcher starts client execution on an active attempt, after writing the transcript metadata header line; sets `active.json` state to `working`. Clearing active launch state without starting a session emits no event |
| `session.ended` | `node` (workflow id), `attempt` (integer >= `1`), `outcome` (`finished`, `failed`, `timed-out`, `unstarted`, `exhausted`, `interrupted`, or `refused`) | `launcher`, `reason` (non-empty strings, omitted when empty), `reported` (object holding an optional non-empty `models` array of distinct non-empty strings ordered by first appearance, omitted when no answering models are reported), `reportError` (non-empty string capturing a post-session reporting failure reason, omitted when reporting succeeds or no report command is configured) | When a launched client session ends; sets `active.json` state to `waiting-for-client` |
| `checks.started` | `node` (agent workflow id), `attempt` (integer >= `1`) | None | Immediately before evaluating an attempt's checks, strictly after `session.ended` and prior to any `check.passed` or `check.failed` event for that attempt; omitted when a node has zero checks |
| `check.passed` | `node` (agent workflow id), `attempt` (integer >= `1`), `check` (check workflow id), `summary` (string, empty allowed) | None | When an attempt verification check succeeds |
| `check.failed` | `node` (agent workflow id), `attempt` (integer >= `1`), `check` (check workflow id), `summary` (string, empty allowed) | None | When an attempt verification check fails |
| `answer.awaited` | `node` (human workflow id), `question` (non-empty string), `options` (non-empty array of non-empty strings) | None | When an interactive human node pauses for input; sets `active.json` state to `awaiting-answer` |
| `answer.given` | `node` (human workflow id), `option` (non-empty string), `by` (`person` or `policy`) | `name` (non-empty string), `to` (workflow id), `note` (non-empty string), each omitted when empty | When a human node gets a choice from a person or policy |
| `answer.warned` | `node` (human workflow id), `warning` (non-empty string), `commands` (non-empty array of non-empty strings), `allowed` (non-empty array of non-empty strings) | `to` (workflow id, omitted when absent) | Immediately after `answer.given` when a human send-back note quotes at least one command outside the run's permitted command list; advisory only and leaves `active.json` state unchanged |
| `node.closed` | `node` (workflow id), `nodeKind` (`deterministic`, `gate`, `agent`, or `human`), `status` (`passed` or `failed`), `summary` (string, empty allowed) | None | When a workflow node finishes execution. When an agent node recheck fails, sets `active.json` state to `awaiting-answer`; when a recheck passes, sets state to `working` |
| `run.finished` | None | None | Upon normal run completion; removes the run from `active.json` |
| `run.stopped` | None | `node` (non-empty string), `reason` (non-empty string), omitted when empty | When a run halts from failure, a limit, or an explicit stop; removes the run from `active.json` |

To classify all seven `session.ended` outcomes consistently across launchers,
Limen evaluates conditions in a fixed precedence order: `timed-out`, `unstarted`,
`exhausted`, `interrupted`, `refused`, `finished`, and otherwise `failed`. A
session qualifies as `refused` when its completion carries an explicit
`refused` flag or when a non-ok failure reason contains `refused`
(case-insensitive) without any higher-precedence outcome. Only one bundled
stream reader currently sets the explicit `refused` boolean and refusal lists
(`refusedCommands` and `refusedPaths`) directly, while other launchers emit no
refusal lists and rely on reason-text matching (see
[sprint.md#stream-readers](sprint.md#stream-readers)).

Streaming scalar pins through `run.pinned` lets event-stream readers discover
run metadata such as `brief` and `target` without opening separate persisted
files, while keeping event lines compact and valid JSON primitives. Nested
objects, lists, `null`, `NaN`, infinities, empty keys, and list-indexed tables
are saved to `run.json` and excluded from `run.pinned`, so viewers
needing complete structured pin state read `run.json` directly. Persisting pins
to `run.json` before appending `run.pinned`, and ordering the event before
`node.closed` or the check outcome, guarantees that observers reacting to the
event see up-to-date persisted state inside the producing step's lifecycle.
Because each `run.pinned` record carries only newly merged scalars and skips
emission when none qualify, later steps avoid repeating earlier pins and logs
stay free of empty pin entries; consumers should never treat `run.pinned` as
mandatory because runs or logs without qualifying scalar merges contain none.
When a check returns pins, setting `node` to the check identifier records
accurate provenance in `events.jsonl` while leaving `active.json` focused on
the owning workflow node. Deleting or renaming pins is not built yet, so pins
strictly accumulate across a run.

### The active runs index

Directly inside `runs/`, `active.json` holds a snapshot of every run that has
neither finished nor stopped, ordered ascending by run identifier. The file is
absent before the first run writes it, holds an empty `runs` array when no runs
are active, and drops a run on `run.finished` or `run.stopped`. No background
stale-run reaper is built yet, so a run whose process crashes abruptly before
finishing or stopping can remain listed in `active.json` until it is resumed
and terminated.

| Object and field | Required | Type and rules |
| :--- | :--- | :--- |
| `version` | Yes | Integer `1` |
| `updated` | Yes | UTC ISO 8601 timestamp string |
| `runs` | Yes | Array of `activeRun` entries sorted ascending by `id` (empty when no runs are active) |
| `activeRun.id` | Yes | Run identifier |
| `activeRun.workflow` | Yes | Workflow identifier |
| `activeRun.state` | Yes | Live state: `working`, `waiting-for-client`, or `awaiting-answer` |
| `activeRun.seq` | Yes | Latest event sequence number (integer >= `1`) |
| `activeRun.at` | Yes | UTC ISO 8601 timestamp of the latest event |
| `activeRun.dir` | Yes | Normalized run directory path |
| `activeRun.target` | No | Target identifier (omitted when unknown) |
| `activeRun.brief` | No | Brief identifier (omitted when unknown) |
| `activeRun.node` | No | Active node identifier (omitted when unknown) |

### Concurrency and error handling

Because multiple concurrent runs can share one `runs/` folder, updates to
`active.json` coordinate across processes with a short-lived advisory lock
having a 2-second staleness window (up to 60 acquisition retries) and an
optimistic read-modify-compare-rename-verify loop (up to 32 retries). Writing
each new snapshot to a temporary file and renaming it into place guarantees
that concurrent readers observe either the complete previous snapshot or the
complete new snapshot and never partial or malformed JSON, while a lock left by
a crashed process clears automatically after two seconds.

All event appends and `active.json` updates are strictly best-effort and
non-throwing so observability write failures never block or abort workflow
execution. Any filesystem error logs a warning through an optional warning
callback (taking one warning message string on run creation options and on
session launch and completion calls), defaulting to standard error when
omitted. If appending a non-terminal event fails, Limen skips the matching
`active.json` update because no new `seq` or `at` was recorded; finishing or
stopping still attempts to remove the run from `active.json`. Published JSON
Schema Draft 2020-12 definitions for `events.jsonl` (`run-event`, version
`0.7.0`), `active.json` (`active-runs`, version `0.1.0`), and per-session
neutral event logs (`session-event`, version `0.3.0`) live in the `socket`
layer (see [schemas.md#live-run-progress-schemas](schemas.md#live-run-progress-schemas)).

### Active launch state and crash recovery

Because session transcripts and session event logs are created on
disk before a client launches, clearing a launch marker after an abrupt runner
crash would cause the next session to collide with leftover log files. Limen
records active launcher state in the checkpoint so resuming a run
(`limen run --resume`) or closing work (`limen work done`) detects any orphaned
active session, records it as `interrupted` with an elapsed duration of zero
seconds while forwarding its launched `model` and preserving its saved
transcript and partial session event log intact, and clears the launch marker
so the following session claims the next numbered slot.

| Interface | Contract | Default |
| :--- | :--- | :--- |
| `workflow.launch` | Accepts a run directory string, an optional launch descriptor `{ launcher: string, attempt: integer, transcript?: string, model?: string }`, and an optional warning log callback | `transcript` and `model` default to absent (`model` is omitted from run pins and `session.started` events when absent or empty); passing `nil` as the descriptor clears active launch state without emitting an event |
| `Working.launched` | Optional checkpoint field on `state.json` storing `launcher` (`string`), `attempt` (`integer`), optional relative `transcript` path (`string`), and optional `model` (`string`) | Absent when no launcher-managed client is active; `Working.launched.model` is `nil` when no model was requested |

## Running a workflow

```sh
lune run limen run sprint --input brief=<brief> --launcher claude-code
lune run limen run <workflow> --policy chained
lune run limen run --resume <id>
lune run limen run --resume <id> --note "<message>"
lune run limen run --resume <id> --answer accept
lune run limen run show <id>
lune run limen run diff <id> <id>
```

A workflow is specified by its name in `workflows/` or by a file path. Each
`--input name=value` sets one declared input; inputs of type `list` accept
`--input` once per item.

Runs are interactive by default. At a `human` node, Limen writes `awaiting.json`,
prints the question, its answers, and the resume command, and exits with status
`0` without blocking on stdin. An `agent` node pauses the same way, writing its
packet into the run directory (and to `.limen/local/run/packet.md` whenever the
attempt has an existing workspace directory on disk), printing the workspace
and starter prompt, and exiting with `0`, unless `--launcher` names a launcher
to start the client automatically. Launched clients receive a prompt directing
them to open `.limen/local/run/packet.md` with their file-reading tool and fall
back to `limen work show` if file access fails. Resuming with
`--resume <id> --answer <option>` continues past the question; an unlisted
answer is refused and the run stays waiting. Supplying `--note "<text>"` saves
the reviewer's note beside the answer in the record with who gave it. When a
human reviewer supplies non-whitespace text on an answer whose destination has
a graph path returning to that review (such as `revise`, with or without
`--to <node>`), Limen stores the message in the checkpoint's `told` field with
the reviewer's identity, target node, and originating review. Gating delivery
on graph reachability back to the originating review separates genuine revision
cycles from forward approvals and keeps carried guidance alive across
intermediate deterministic and gate nodes without leaking into unrelated,
post-review, or `finally` nodes. Every agent node executed during the reopened
cycle that can still reach that review receives the note in its packet under
any gate feedback, naming who wrote it, which node received the send-back, and
which review initiated it.

Policy-driven answers, blank or whitespace-only notes, and forward transitions
such as `accept` never attach a carried message to downstream agents. Entering
any human review discards the active `told` message immediately so stale
guidance never crosses a review boundary: a later send-back with non-blank text
replaces it, an acceptance or note-free send-back leaves nothing carried, and
in workflows with multiple reviews an earlier review clears a message from a
later review before nodes beyond it run. Stopping a run also clears `told`, and
`finally` nodes never receive it. Retry notes (`--retry`) and saved checkpoints
whose `told` record omits an originating review (`from`) act as single-target
notes: they deliver strictly to their named `to` node and clear as soon as the
first agent opens.

| Field or input | Shape and rules | Default and lifecycle |
| :--- | :--- | :--- |
| Review revise response | Human answer choosing a looping option such as `revise` with optional `--to <node>` and non-blank `--note "<text>"` | Routes to the review's configured revise target with no carried message when note text is absent or blank |
| Checkpoint `told` (`state.json`) | Optional object holding reviewer identity (`by`), message text (`note`), target node id (`to`), and optional originating review id (`from`) | Absent until a human sends work back with non-blank text or retries with a note; cleared on entering any human review, stopping the run, or opening the first agent when `from` is absent |
| Agent context `told` | Optional object holding `by`, `note`, optional `to`, and optional `from` passed to eligible agent nodes and packets | Absent unless the active checkpoint holds a matching single-target note or an originating-review note whose review the agent node can reach while the run is not finalizing, or a standalone client resume note populates it transiently for one opened attempt |

With `--policy chained`, each human node is answered automatically by its
policy object, `{ "when": <condition>, "choose": <answer>, "else": <answer> }`,
and the visit records the mode, the condition, and whether it held. Supported
conditions are `always` and `all-gates-passed`, which holds when every node and
check passed according to its latest recorded visit (so a retried node counts
by its retry outcome).

Resuming a run whose process exited mid-way with `--resume <id>` continues at
the first unfinished node without repeating completed nodes, preserving shared
state such as the worktree path, resolved target location, and pins;
interruptions of the orchestrator process itself rely on this checkpoint
resumption. If the runner exits while a launched client session is active,
resuming the run or closing work with `limen work done` records that orphaned
session as interrupted with zero elapsed seconds, forwards its launched
`model`, and preserves its partial transcript and partial session event log so
the next session uses the next index (see
[Active launch state and crash recovery](#active-launch-state-and-crash-recovery)).
Because a run records its resolved target location during brief intake (avoiding upward discovery from a worktree, where git-ignored `.limen/`
folders are absent), resuming fails with an error naming that path if the
target has moved or been removed rather than falling back to Limen's `targets/`
folder. Runs whose state omits a stored target location fall back to `targets/`
by target identifier.

When a launched client session is interrupted by a transient network or service
outage, or exits silently without emitting a `done` event while a healthy
reader is attached and no timeout occurred, Limen deletes any stale workspace
completion marker, skips checks, keeps the same attempt open, updates
`report.md`, and retries up to twice after fixed 5-second and 15-second waits
(see [sprint.md#interrupted-sessions](sprint.md#interrupted-sessions)). If all
retries end with interruptions, `limen run` leaves the node paused on that
attempt for manual resumption and exits with status `1`; resuming manually
starts a fresh retry allowance while preserving earlier interruption records.
Configurable retry schedules for end users are not built yet.

A resume that omits `--launcher` drives the run with the launcher recorded on
the run's last client session and prints which launcher it chose, regardless of
how the run originally started. Passing `--launcher none` waits for a manual
client instead, as does resuming a run that no launcher ever worked. The same
launcher rule applies with `--answer`, `--to`, `--retry`, and standalone
`--note`. While a process
started by a queue is still active on a run, a resume that would take over its
launcher is refused so two clients never work the same attempt.

`limen run show <id>` prints a run summary from its directory.
`limen run diff <id> <id>` places two runs' visits side by side, marks visits
that differ, and names the differing nodes. `--resume <id> --stop` ends a
waiting run through its `finally` node so a record is written, recording that a
person stopped the run or quoting `--note "<why>"`.

`limen run` exits with `0` when a run completes or pauses for a person, `1` when
it stops at a failure or limit or pauses on an agent node after exhausting
interruption retries, and `2` when the command is refused.

### Resuming an agent node with a note

When a run pauses waiting for a client on an active agent node that already has
an opened attempt, such as after a stopped or timed-out client, resuming with a
standalone `--note "<message>"` steers the next pass without needing
`--answer`, `--recheck`, or `--retry`. Given non-empty note text, Limen opens a
fresh attempt for that node while keeping all uncommitted modifications and
untracked files in the agent worktree intact, so the new attempt's packet
reflects prior worktree edits. Right before opening the attempt, Limen logs an
`attempt.noted` event naming the node, new attempt number, `person` actor kind,
sender name, and message, ordered strictly before the matching
`attempt.started` event. Any configured or named launcher then executes against
the fresh attempt.

Limen delivers the message by populating the node's `told` context transiently
while generating the packet and restoring the previous value immediately
afterward. That places the note in the packet under the same earlier unaccepted
attempt heading and sender attribution style used for review send-backs, while
ensuring the message applies exclusively to that single attempt and never
carries into later retry attempts of the same node or downstream workflow
nodes. Opening the fresh attempt enforces normal attempt-opening and workflow
budget checks, failing the node if opening cannot succeed.

Resuming a client-waiting agent node without `--note` continues the active
attempt without opening another attempt packet or writing an `attempt.noted`
event. Providing a standalone note is refused with an explanatory error and
leaves run state and events untouched when the run is finished, stopped, or
awaiting human input at a person node, when the note text is blank or
whitespace-only, or when combined with `--stop` or a client closing a node.
`--retry` applies strictly to runs waiting on human input and refuses agent
nodes awaiting a client.

CLI commands and `work` subcommands that forward a note resolve and attach the
configured operator identity as the sender. Programmatic callers invoke
`workflow.resume` with optional `note` and `by` fields without `answer` on a
client-waiting agent node; when `by` is omitted or blank, Limen falls back to
`"a person"` so packet attribution and `attempt.noted` always carry a non-empty
sender name.

| Interface | Signature and rules | Default |
| :--- | :--- | :--- |
| `run --resume --note` | `--resume <run-id> --note <message> [--launcher <launcher-id> \| none] [--bare] [--input model=<model>]`; requires a non-blank note on a client-waiting agent node with an open attempt and cannot combine with `--stop` or node closing | Omitted; without `--note`, resuming continues the current attempt |
| `workflow.resume` | Resume options accept optional `note` (string) and `by` (string) without `answer` when resuming an agent node awaiting a client | `note` defaults to unset; `by` defaults to the configured operator identity via CLI or `"a person"` when omitted or blank |
| `attempt.noted` | Closed run event requiring `kind` (`attempt.noted`), `node`, `attempt` (integer >= `1`), `by` (`person`), `name` (non-empty string), and `note` (non-empty string), plus `seq`, `at`, and `run`, emitted immediately before `attempt.started` under run event schema `0.7.0` | Omitted unless a standalone note opens a new attempt on a client-waiting agent node |
| Attempt packet note section | Packet metadata `told` carrying `by`, `note`, and `to` (the agent node identifier), rendered under the earlier unaccepted attempt heading with sender attribution and message | Absent unless a client resume note, retry note, or review send-back note applies to that attempt |

### Send-back command warnings

When a human reviewer sends a run back to an earlier reachable node with a
non-empty `--note`, Limen checks that note for quoted commands outside the run's
permitted command list before resuming execution. Alerting reviewers right
away catches disallowed flags or subcommands for permitted tools before an
agent spends a session hitting client refusals, while keeping the warning
advisory lets intentional review notes proceed without blocking the
transition. Forward answers such as `accept` and empty notes never warn.
Because span extraction, command matching, and warning formatting live in a
standalone pure module invoked during workflow execution rather than in CLI
argument parsing, interactive and programmatic resumes apply identical checks.

To catch disallowed invocations without triggering false alerts on ordinary
prose, quoted file paths, or error text, checking scans only spans enclosed in
matching backtick runs, double quotes, or single quotes and ignores unquoted
commands in plain commentary. Single quotes preceded by alphanumeric
characters or closing delimiters are skipped, and closing single quotes
followed by alphanumeric characters are ignored, preventing prose contractions
and possessives from pairing with later single quotes and distorting quoted
commands. After stripping outer whitespace, a span counts as a command only
when its opening whitespace-delimited token matches the opening token of a
permitted command; quoted strings invoking an unrepresented tool name do not
warn, and trimmed spans matching any permitted command verbatim are allowed.
Repeated disallowed commands within a single note are deduplicated in
first-seen order.

Limen reads permitted commands from the brief configuration in run state first,
falling back to the destination node's latest attempt packet and then the
newest non-check agent packet so warnings still work when allowed commands
exist only in earlier packet records; when none exist, no warning is emitted.
When disallowed commands are found, Limen prints an advisory warning line before
resuming, appends an `answer.warned` record to `events.jsonl` right after
`answer.given`, and still forwards the reviewer's note unchanged to reopen the
target node. Rendering send-back command warnings in the run report's `Warnings` section
directly from persisted `events.jsonl` records preserves a permanent audit
trail without mutating checkpoint state, alongside any requested-versus-reported
model mismatch warnings surfaced on launched sessions (see
[sprint.md#post-session-reporting](sprint.md#post-session-reporting)). Refusing
send-back notes that name disallowed commands, matching unquoted commands in
plain prose, and detecting quoted commands whose executable is absent from the
permitted command list are not built yet.

| Artifact or output | Default | Rules and behavior |
| :--- | :--- | :--- |
| Reviewer command warning | Suppressed when no disallowed commands are found | Advisory log line printed before execution resumes, prefixed as a warning, using singular or plural wording, enumerating each deduplicated disallowed command in first-seen order, and listing the permitted alternatives |
| `answer.warned` event (`events.jsonl`) | Emitted only when a human send-back note quotes at least one disallowed command; `to` is optional | Closed run event record carrying `at`, `run`, `seq`, `kind`, required `node` identifier, non-empty `warning` text, non-empty `commands` array of non-empty strings, non-empty `allowed` array of non-empty strings, and optional destination node identifier `to`; written immediately after `answer.given` |
| `Warnings` report section (`report.md`) | Omitted whenever no send-back command warnings or model mismatch warnings occurred; missing node names on `answer.warned` fall back to `review` | Level-two Markdown heading titled `Warnings` in the rendered run report, displaying bulleted lines for each `answer.warned` event (in chronological log order) and each requested-versus-reported model mismatch |

## Running a queue

```sh
lune run limen queue run --target ../project --target limen --parallel 2 --launcher claude-code --policy chained
lune run limen queue run --target ../project limen --parallel 2 --launcher claude-code \
    --retries 3 --min-free 10 --queue night
```

`limen queue run` works queued briefs from each target's `queued/` folder, oldest
first, running up to `--parallel` runs concurrently. Each run executes in its
own `limen run` process with `--launcher`, isolating crashes to one run.
`--policy` forwards to every started run; omitting it runs interactively.
`--target` is required and accepts target ids, standalone target files, or
project directories containing `.limen/limen.json`, passed sequentially or
repeated.

A queue finishes when no brief remains queued and no active run can proceed. It
prints a line per brief showing its record path, followed by accepted, stopped,
and waiting totals. Runs paused for human answers remain waiting and can be
answered individually with `limen run --resume`.

```sh
lune run limen queue summary
lune run limen queue summary night
```

`limen queue summary` reports on the most recently started queue unless a name is
given. It groups briefs into accepted, stopped, waiting, and otherwise (waiting
on a client, unfinished, or unstarted) with each brief's spend and the queue
total. Any client attempt with unrecorded spend is listed explicitly so the
total is not misread; clients whose launcher sets `"spend": false` cost $0 and
are not flagged as missing spend. Unanswered brief flags appear at the end,
grouped by brief. All figures are computed live from the run records listed in
the queue file, so re-running summary reflects later changes.

Restarting the same queue command after a crash or reboot resumes cleanly
because moving a brief from `queued/` to `active/` claims it and each run's
checkpoint holds its state:

- Each brief in `active/` matches the latest run naming it and resumes with the
  same launcher unless finished or waiting on a person.
- A brief never starts twice in one queue; a run that stops without integrating
  returns its brief to `queued/`, and the same queue skips it.

Two files in `runs/` coordinate queue state.

| File | Holds |
| :--- | :--- |
| `runs/queue.lock` | The runner's process id and every child run process id it started. A second runner is refused while the first is alive; a lock left by a dead runner is taken over, while live child runs are left undisturbed. |
| `runs/queues/<name>.json` | Every brief claimed by the queue and its assigned run ids. `--queue` sets the name (defaulting to the queue start timestamp, preserved across lock takeover). Run records remain the source of truth. |

If a client never starts, such as when given an unknown model name, the queue
retries resuming it after 30 seconds, then 60, then 120, up to `--retries`
times (default `3`), and then stops it with the reason in its record before
moving on. All other failures follow the workflow's own retries and `onFail`
routing without queue-level retries.

Before starting or resuming any run, the runner checks free disk space on both
the target checkout's drive and the `runs/` drive. When free space falls below
`--min-free` gigabytes (default `10`), it prints the reason once, starts no new
runs, leaves active runs untouched, and checks again later. When free space
cannot be measured, nothing starts unless `--min-free 0` is passed.

Each child run writes its process id to the file named by `--pid-file <path>`
so the queue runner can track liveness. Queues require Lune, just as launchers
do.

The workflow engine in `src/workflow/` names no workflow and no client. Modules
defining nodes register them by name (as `src/work/` does through
`work.register`), and `limen` passes the registry to the engine. Workflows can
name a registered report renderer in `report`; otherwise the engine writes its
own report.
