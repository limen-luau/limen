# jig

An agent working as one role sees only that role's context, injected from this
repository or from a project's own `.jig/` folder, for any target, without
changing the orchestrator. This repository holds shared context, including the
`base` pack of role charters, policies, templates and workflows, standalone
client packs for supported agent clients, seatable check packs such as
`versions`, `jig`'s own target and pack, and the
sprint workflow tools that run them, all validated against schemas. External
project repositories declare themselves inside their own checkout at
their own checkout at `.jig/jig.json` beside a local pack, with no external
project targets or packs stored in jig itself.

## Layout

| Path | Holds |
| :--- | :--- |
| `src/runtime/` | The one interface to the Luau runtime, with an implementation for Lune and one for Lute. Nothing else may require a runtime's own modules. |
| `src/schema/` | Schema v0 types, runtime validators, and a loader for packs and targets that composes a pack over the packs it extends; plus the standalone JSON Schema Draft 2020-12 validator, ECMA-262 regex matcher, and published-schema loader. |
| `src/scope/` | Ownership and boundaries: a glob matcher, the owner of every tracked file, and `reads`, which resolves what a role may read in a target. |
| `src/markdown/` | A Markdown block parser used for brief processing; exports only `parse(source)`, returning the title, frontmatter map, ordered blocks with line numbers, and code fences with language tags (prose-stripping, tokenization, sentence-splitting, and prose-block helpers are not exported). |
| `src/workflow/` | The workflow engine: a run declared as a graph of typed nodes, validated, driven from a checkpointed run directory, paused at questions for a person or at agent nodes for a client, and resumed; and overrides, which patch a workflow's nodes by id. It names no workflow and no client; `command.luau` is `jig run` and `jig work`, and `launch.luau` starts a client from a launcher. |
| `src/harness/` | The event and session types every reader reports, the runner that starts a client pack's reader as its own process (`openReader`), and `programs`, which gathers client executables from every client pack launcher. |
| `src/workspace/` | The directory a session works in: for a role that may not read every tracked file, those it may read copied into a repository of their own, refused if anything above it would reach the session; for writing, a git worktree of the target on a branch of its own, refused if it or anything above it holds an instruction file; plus the shared helper that runs ordered target setup steps and standing checks with environment forwarding and glob path filtering. |
| `src/work/` | The nodes of a sprint in a target: `worktree`, `setup`, `preflight`, `session`, which a client works in it, `handoff`, which a client condenses a change into for a receiver, `commit`, which commits from a client's plan and verifies branch commits and worktree cleanliness, and `integrate`; the packet a client reads; the workspace a role works in, `silo.luau`; and `register`, which adds every node a sprint uses. |
| `src/notes/` | Notes: the reasons behind code, kept in the target's planning and anchored to a path, a glob or a symbol; the comments of Rust and Luau files, read line by line; and shared comment-policy helpers used by pack validation, baseline tools, and comment checking. |
| `src/brief/` | A brief: one unit of work as a Markdown file, parsed and checked. |
| `src/planning/` | A target's planning layout, a brief's way from `queued/` to `active/` to its record, and the record: data built from a run directory, rendered through a template. |
| `src/template/` | Templates in a subset of Mustache, which a pack's record template is written in. |
| `src/gates/` | The built-in gate library: `commands`, `ownership`, and `paths`, together with their built-in gate claims table (`comments`, `plan`, `commit-rules`, and `clearance` run as external check scripts backed by shared libraries). None reaches a harness. |
| `src/imports/` | What a Luau file's requires reach, so deterministic nodes, gate nodes, and external check scripts can be shown to reach no harness (and pure shared commit convention logic reaches neither runtime helpers nor any harness). |
| `workflows/` | `sprint.json`, one brief's work from its worktree to its record. |
| `schemas/` | Published JSON Schema Draft 2020-12 documents: the canonical glossary, the shared primitives schema, authoring and configuration format schemas (targets, pack manifests, complete and partial roles, client launchers, policies, and standalone or override workflows), and handoff schemas under `handoffs/`, such as `change-facts`. |
| `packs/` | Context packs hosted centrally: `base`, the shared pack every project's pack can extend; standalone client packs (`antigravity`, `claude-code`, `codex`, and `gemini`), each declaring its own launcher, optional stream reader, and pack-owned tests and recorded stream fixtures; seatable check packs such as `versions`; and `jig`, this repository's own pack holding the roles that own files in `jig`, plus its sprint workflow override and guardrail plug settings. External projects keep their own local packs inside their repositories' `.jig/` folders. |
| `examples/person/` | A person's layer: the voice one maintainer holds their commits to, and the length they hold an implementation comment to, in every repository. Nothing composes it unless asked; the tests compose it with neutral fixture packs. |
| `targets/` | Central target manifests hosted in this repository—currently only `targets/jig.json`, describing jig's checkout, pinned pack version, setup, standing checks, and integration strategy. External projects declare themselves inside their own checkout at `.jig/jig.json` beside a local pack. |
| `tests/` | Schema, schema-validator agreement, guardrails (`guards`), markdown, glob, scope, workflow, work, silo, notes, and pull tests, `tests/only` (runs one core test suite or installed pack's test suite), the confinement and handoff canaries, and their fixtures, among them a scripted client in `fixtures/pull/`. |
| `docs/` | `runtimes.md` (the measured runtime matrix), `probes.md` (historical transport, confinement, and delivery measurements), `decisions.md` (who owns what, and why), and `conformance.md` (each frontier standard, with its evidence). |

## Commands

Run from the repository root. Lune is the primary runtime; see
[docs/runtimes.md](docs/runtimes.md).

```sh
rokit install                         # Lune, Lute and luau-lsp, at the pinned versions
lune run jig validate packs/jig       # validate a pack, every file it names, and its roles' boundaries
lune run jig validate targets/jig.json
lune run jig validate ../project      # validate a project directory containing .jig/jig.json
lune run jig scope check              # every tracked file in every central target in targets/ has one owner
lune run jig scope check jig          # the same, for one target id, target file, or project directory
lune run jig run <workflow> --input <name>=<value>
                                      # run a workflow into runs/<id>/; see Workflows below
lune run jig run --resume <id> [--answer <option> [--to <node>] [--note <text>]] [--launcher <id> | none] [--input model=<name>]
                                      # with no launcher named, on the one the run last ran
lune run jig run --resume <id> --stop [--note <why>]
                                      # end a run where it waits, through its record
lune run jig run --resume <id> --recheck <node> --note <why> # judge a failed agent node again
lune run jig run --resume <id> --retry <node> --note <why> [--launcher <id> | none]
                                      # try a failed agent node again, from the question it led to
lune run jig run <workflow> --input <name>=<value> --launcher claude-code
                                      # and start a client for each agent node; --bare leaves
                                      # the launcher's hardening off
lune run jig run show <id>
lune run jig run diff <id> <id>
lune run jig queue run --target ../project --parallel 2 --launcher claude-code --policy chained
                                      # work every brief queued on the targets, n runs at a time;
                                      # see Running a queue below
lune run jig queue summary [<queue>]  # what a queue did: counts, cost, flags left unanswered
lune run jig work start <brief>       # a run from a brief, and its first packet; see Clients below
lune run jig work show [<run>]        # the packet the run waits on, again
lune run jig work done [<run>] [--note <text>]
                                      # close that node, judge it, and say what comes next
lune run jig work files <run> [<folder>]
                                      # the files that node's role may read, in its workspace
lune run jig work remove <run> <path>...
                                      # delete files or folders in that node's workspace
lune run jig work resume <run> [--answer <option>]
lune run jig brief validate <brief>   # every field and section a brief needs, named when missing
lune run jig brief check <brief> --target jig
                                      # the brief against its target, without a run
lune run jig checks jig --checkout <worktree>
                                      # the target's setup and standing checks in a worktree of it
lune run jig commits check <range> --target jig
                                      # each commit in the range against the target's commit policy
lune run jig init ../project          # draft .jig/jig.json and a local pack inside a git repository
lune run jig notes for jig <path>     # the notes anchored to a file, each naming its anchor
lune run jig notes check jig          # every note's anchors name something
lune run jig notes baseline jig       # planning references in the target's comments, and block lengths,
                                      # doc comments, module documentation and implementation comments apart
lune run tests/run                    # self-contained fixture suite and installed client pack tests with per-module timing report
lune run tests/only <suite | pack>    # one core test suite or installed client pack's tests
lune run tests/run --live             # and the confinement canary, which starts a session
lune run tests/canary [--launcher <id>] [--model <model>] [--bare]
                                      # a session through a launcher (first installed client pack alphabetically,
                                      # client default model) must not reach a file outside its workspace;
                                      # --bare leaves the launcher's hardening off
lune run tests/canary --handoff [--launcher <id>] [--model <model>]
                                      # the sprint workflow live: the writer gets the handoff alone
lune run tests/pull-live [--launcher <id>] [--model <model>] [--bare]
                                      # the sprint worked by the scripted client and by a live client
                                      # (hardening on unless --bare is passed): the records differ only by client
lune run scripts/check-imports [<dir>] # thin wrapper delegating to the layers plug with jig settings:
                                      # no runtime modules outside src/runtime/; no deterministic node,
                                      # gate node, or external check script reaches a harness; pure shared
                                      # commit convention logic reaches neither runtime helpers nor any harness;
                                      # the engine reaches no workflow
lune run scripts/analyze              # luau-lsp analyze, strict, on every file
lune run scripts/check-neutrality [<dir>] [--against <ref>] [--prune]
                                      # thin wrapper delegating to the neutrality plug with jig settings:
                                      # isolates project and client references repository-wide and bounds
                                      # toolchain names in core areas to a baseline that only shrinks
```

The CLI is invoked as `lune run jig`. Top-level CLI commands accept only six single-value
named options (`--checkout`, `--files`, `--id`, `--notes`, `--pack`,
`--target`); switch flags without values and repeated option keys are handled
only inside `run`, `work`, and `queue`. Unknown or removed commands and options
exit with usage guidance.

`scripts/check-imports` and `scripts/check-neutrality` are thin wrappers over
the reusable `layers` and `neutrality` guardrail plugs using jig's settings
(see [Guardrail plugs](#guardrail-plugs)). Jig's neutrality settings organize
rules into `projects`, `clients`, and `toolchains` groups: `projects` and
`clients` scan the repository outside `README.md` and `docs/` with an empty
baseline and allow client names only inside their owning client packs, while
`toolchains` scans core framework, workflow, schema, base pack, and plug areas
against a shrinking baseline. `--prune` shrinks stale baseline entries directly
inside the neutrality settings JSON.

`lune setup` and `lute setup` write the type definitions the analyzer reads.

`jig validate <pack-folder | target-json | project-folder>` and `jig scope check`
read each target's checkout at the path resolved from its target file (or the
enclosing project directory when `.jig/jig.json` omits `path`). Passing a
directory to `jig validate` treats it as a target only when `.jig/jig.json`
sits directly inside that directory; any directory lacking a direct
`.jig/jig.json` is validated as a pack without walking upward. Pack validation
and all-target `jig scope check` resolve central targets from jig's installation
root rather than the caller's current working directory, and pack validation
tolerates a missing central `targets/` folder. With no target argument,
`jig scope check` checks only central targets listed in jig's own `targets/`
folder (currently `targets/jig.json`) and does not scan external project
checkouts. Both commands also take
`--files <list>`, a file of paths standing in for `git ls-files`, and
`scope check` takes `--pack <dir>` in place of the target's pack; the test
suite is self-contained on neutral fixtures and does not inspect sibling project
checkouts (see [Test suite](#test-suite)). `jig brief check`,
`jig commits check`, `jig checks`, `jig notes`, and `jig queue run` likewise
accept a target id, a standalone target file, or a project directory containing
`.jig/jig.json` (see [Project-local targets](#project-local-targets)).

## Workflows

A workflow is a graph of nodes in a JSON file, such as `workflows/sprint.json`.
`jig run` drives one and writes everything about the run into its own
directory, so a run can stop at any node and continue later from that
directory alone, in a new process.

Every node has one kind:

| Kind | What it is | What it is given |
| :--- | :--- | :--- |
| `deterministic` | Code. | The run's shared state, its inputs, and tools that refuse to start any program driven by a registered harness or a client pack launcher. |
| `gate` | Code or an external command that passes or fails with findings and changes nothing. | Before any gate runs, a version-1 JSON gate snapshot is written outside the worktree. Built-in gates receive the same context as a deterministic node; command-list gates receive only their expanded command arguments (`{jig}`, `{snapshot}`) and the worktree environment, with no internal run state or engine tools. |
| `agent` | Work by an agent: the run pauses at it for a client, as it pauses at a `human` node for a person. | A workspace and a packet per attempt, its `budget`, and the feedback of whatever failed its last attempt. |
| `human` | A question with named answers. | Nothing: the run waits for a person, or for its policy. |

A node goes on to its `next` node; a node without one ends the run. A human
node goes on through `on`, which names the next node for each answer. An agent
node's `checks` name gate or deterministic nodes that judge each attempt, in
order. The first to fail sends its findings to another attempt, at most
`retries` more times, and never more than twice. A check that is also on the
path is recorded there with its last outcome, and a check still failing when
the attempts run out counts as that check failing: the node is recorded as
failed, and the run goes where that check fails to. A node that fails for good
goes to its `onFail` node, when it names one; otherwise the run stops. An
agent node's attempts are numbered across every visit of the run to it, so a
second visit, after a person answers `revise`, goes on from the first's last
attempt, and no attempt's packet, transcript, inputs or workspace replaces
another's: a file already where an attempt would write stops the node, naming
it. A run from before this numbering goes on past the highest attempt its
records name. A run
that stops goes through the workflow's `finally` node first, when it names
one, whatever stopped it.

Two limits keep a run finite. `limits.visits` caps how often any one node is
visited, and a workflow whose edges form a cycle must set it. `limits.usd`
stops the run before a node, or an agent's next attempt, whose budget would
take its spending past the ceiling. An attempt worked by a client whose
launcher says it reports no spend (`"spend": false`) counts as nothing against
the ceiling, since nobody can count its dollars, and the record says they were
not reported; its node's `turns` or `seconds` bound it instead, and an attempt
whose node names neither is refused, naming the missing bound. A client nobody
launched is unknown, so its attempt counts at its budget's dollars.

A node's `role` and `budget` can name the run's state, as `"{brief.role}"` and
`"{brief.budget}"`, filled in when the node runs. A budget that names nothing
in the state fails its node before any session starts. A node can also return
pins, facts the run is now pinned to such as the base commit, the person layer,
or the commits it made, and they are merged into `run.json`.

A node can hand one later node a typed value. The sender declares
`"handoff": { "to": "<node>", "schema": "<id>" }` and returns the value, which
must match `schemas/handoffs/<id>.json`, checked by the shared JSON Schema
validator (see [Schemas](#schemas)). Handoff workflows audit the handoff schema
before opening work, so an invalid schema fails before any client starts. The
receiver lists the sender in `receives` and is given that value and nothing
else of earlier nodes: not the shared state, and with `"history": "none"`, not
their records either.

An agent node declares what its sessions read in `inputs`: `"brief"`,
`"diff"`, `"transcripts"` of earlier sessions, or a glob of the target's
files. The node that condenses a handoff is given exactly those, and the run
keeps a copy of them in `inputs/`, so a gate can check what it hands on
against what it saw.

`jig run` validates a workflow before any node runs: ids are unique, every
`start`, `next`, `onFail`, `on`, check and `finally` names a node, every node can be reached, a
cycle has a visit limit, agents retry at most twice, every answer of a human
node leads somewhere and every mode but interactive has a policy for it, every
`gate` node's `run` is either a registered built-in identifier or a non-empty
array of non-empty command strings (while `deterministic` and `agent` nodes
must still reference registered built-in implementations), an optional non-empty
`claim` string is permitted solely on `gate` nodes (and rejected on
`deterministic`, `agent`, and `human` nodes or when empty), and every handoff
names a later node that receives it, with a schema that exists.

### External gate commands

A `gate` node's `run` property is required with no default value. It accepts
either a registered built-in workflow identifier string or a non-empty array of
non-empty command strings to invoke an external check. Command-list execution
is valid exclusively for `gate` nodes and override `patch` entries on gate
nodes; `deterministic` and `agent` nodes must continue naming registered
built-in implementations, and empty command arrays or blank argument strings
are rejected during validation.

A `gate` node (and a gate node override `patch`) also accepts an optional
non-empty `claim` string stating what passing guarantees. Workflow validation
rejects `claim` on `deterministic`, `agent`, and `human` nodes, and rejects
empty `claim` strings on `gate` nodes.

Before any gate runs (built-in or external), `jig` writes a schema-verified
version-1 JSON snapshot in a run-level folder separate from the worktree so
uncommitted-change detection, `git status`, clean-tree, and ownership checks
never treat it as worktree edits. External check commands are isolated to the
snapshot file without access to internal run state, engine tool objects, or
any agent harness; import enforcement permits runtime helpers and shared
libraries while prohibiting direct or transitive dependencies on harness
implementations beyond type definitions. Any check inspecting git history
executes `git` itself using the worktree directory recorded in the snapshot.

For command-list gates, `jig` substitutes two optional tokens wherever they
appear inside each argument (arguments without these tokens pass through
unchanged) and launches the command in the active worktree with worktree
environment variables applied, or in the run folder when no worktree exists:

| Placeholder | Expands to |
| :--- | :--- |
| `{jig}` | `jig`'s installation root directory |
| `{snapshot}` | The absolute location of the generated version-1 gate snapshot file |

#### Gate snapshot format

The version-1 snapshot is a closed, schema-verified JSON object: only version
`1` is accepted, unknown properties are forbidden, and empty strings for
`plan`, `flags` entries, or `seen`'s input directory, as well as invalid
receiving node identifiers in `receiver`, are rejected. `changed` and `paths`
default to empty arrays, `policies` defaults to an empty object, and optional
fields are omitted when not applicable:

| Field | Required | Contents |
| :--- | :--- | :--- |
| `version` | Yes | Schema version (`1`; only version `1` is accepted) |
| `run` | Yes | Run identifier |
| `node` | Yes | Gate node identifier |
| `attempt` | Yes | Attempt number (`>= 1`) |
| `changed` | Yes | Array of status-code and unquoted relative-name pairs from NUL-delimited porcelain `git status` output (shared with commit-plan checking), omitting jig's private `.jig/` worktree folder, preserving spaces, quotation marks, and non-ASCII characters unquoted, and reporting only the new destination for renames and copies |
| `paths` | Yes | Sorted, unique list of recorded tool-call paths |
| `policies` | Yes | Composed pack policies map |
| `worktree`, `base`, `head` | No | Active worktree directory, base commit, and `HEAD` commit (omitted when not applicable) |
| `role`, `brief`, `handoff` | No | Optional role, brief, and handoff context fields (omitted when not applicable). When building a snapshot, `handoff` prefers the judged attempt's pending packet handoff before falling back to any previously accepted handoff |
| `plan` | No | Non-empty string locating the session commit plan (omitted when the run has no active worktree) |
| `flags` | No | Array of non-empty strings listing brief questions the judged session must answer (omitted when no brief questions apply or the checked agent receives handoffs instead of the brief) |
| `receiver` | No | Object holding the receiving node identifier, resolved role scope, declared inputs list, all target-resolved pack roles, and optional target identifier (omitted when no active handoff targets a node with a role) |
| `seen` | No | Object holding the recorded input directory and relative file list for the handoff sender (omitted when no sender input manifest was captured) |

Gate snapshot schema version stays at `1` with these optional additions;
freezing version `1` or introducing version `2` awaits external snapshot
consumers. Several version-1 snapshot fields—`role`, `paths`, `head`, and pack
policies other than `comments` and `commits`—are emitted now for forward
compatibility even though no external check script reads them yet.

#### Exit status and output protocol

External gate commands communicate strictly through exit codes and plain
non-blank lines on standard output or standard error; structured JSON findings
output is not supported:

| Exit code | Outcome | Summary and feedback |
| :--- | :--- | :--- |
| `0` | Pass | First line of stdout is the summary; empty stdout produces a generated pass message naming the gate node |
| `1` | Fail | First line of stdout is the summary, and later non-blank stdout lines become findings and agent feedback; empty stdout produces a generated fail message naming the gate node |
| Any other | Fail | Emits `"the check could not run"` as summary with non-blank stderr lines as feedback; empty stderr reports the numeric exit status |

Capturing standard error on unexpected non-zero exits requires a runtime that
supports writing to standard error (see [docs/runtimes.md](docs/runtimes.md)).

Built-in claim lookups apply solely to the three built-in gates (`commands`,
`ownership`, and `paths`), whose verbatim claims live in the built-in gates
module's `CLAIMS` table. Command-list gates define their
own run-record and agent-packet descriptions through the gate node's optional
`claim` string; a script gate that omits `claim` receives a generic exit-zero
fallback naming the gate node rather than inheriting a built-in claim by
identifier. In `workflows/sprint.json`, the five external script gates
(`comments`, `plan`, `document-plan`, `clearance`, and `commit-rules`) declare
explicit `claim` strings preserving their established wording for record
continuity (including `plan` and `document-plan`, whose declared claim still
mentions policy-compliant messages even though commit message validation now
runs in the `commit` step and `commit-rules` check).

### Overrides

A project refines a workflow without copying it. An override names the
workflow it extends, patches nodes by id and adds nodes of its own:

```json
{
  "extends": "sprint",
  "patch": { "implement": { "retries": 1 }, "commit-rules": { "next": "lint" } },
  "add": [{ "id": "lint", "kind": "gate", "run": "commands", "next": "review", "onFail": "review" }]
}
```

Each entry of `patch` is laid over the node of that id as a JSON merge patch:
the fields it names are replaced, rewired (`next`, `on`, `onFail`) or added,
and every other field stays. `id`, `version`, `description`, `inputs`,
`start`, `finally`, `limits` and `report` can be patched the same way.
`"remove": ["paths"]` takes nodes out by id, as Kustomize's `$patch: delete`
does; anything that still names a removed node, such as an `implement` whose
`checks` lists it, must be patched to name another. Patching or removing an id
the base has no node for, adding one it has, or both patching and removing one,
is an error. The result is validated as any workflow is.

`extends` names a workflow in `workflows/`, or a path beside the override. A
pack names its overrides in `workflows`, by the id of the workflow each one
overrides, and `jig run sprint` with a brief for that pack's target runs the
override in place of `workflows/sprint.json`.

### The run directory

| File | Holds |
| :--- | :--- |
| `run.json` | The workflow as it was validated, the inputs, the policy, the harness or the launcher it was started with, and the pins nodes returned. Rewritten, through a temporary file and a rename, when a node returns pins. |
| `state.json` | The checkpoint: the next node, how often each node was visited, what has been spent, the shared state and every handoff. Rewritten after every visit, through a temporary file and a rename, so a crash never leaves half of one. |
| `nodes/<n>-<node>.json` | One file per visit, numbered from `001`. |
| `handoffs/<node>.json` | Each value a node handed on. |
| `packets/<node>-<attempt>.md` | The packet an agent node gave its client, and beside it, as `.json`, the data it renders from. Attempts are numbered across the run's visits to the node. |
| `sessions/<node>-<attempt>-<n>.txt` | The output of each client a launcher started, and how it was started. |
| `awaiting.json` | What the run waits on, while it waits: a human node's question, or an agent node's packet, its hash and where its client works. |
| `inputs/<node>-<attempt>/` | What a node that declares `inputs` was given to read. |
| `record.json` | The run's record, as data, once a `record` node has written it. |
| `report.md` | What ran, in order, and how the run ended, rendered from the files above. |

Before any gate runs, `jig` also writes a version-1 JSON gate snapshot in a
run-level folder under the run directory, separate from the worktree. Run
directories go in `runs/`, which git ignores.

### Running one

```sh
lune run jig run sprint --input brief=<brief> --launcher claude-code
lune run jig run <workflow> --policy chained
lune run jig run --resume <id>
lune run jig run --resume <id> --answer accept
lune run jig run show <id>
lune run jig run diff <id> <id>
```

A workflow is named by its file in `workflows/`, or by a path. Each
`--input name=value` sets one of the inputs the workflow declares; an input of
type `list` takes `--input` once per item.

By default a run is interactive. When it reaches a human node, it writes
`awaiting.json`, prints the question, its answers and the command to resume,
and exits with 0. It never waits on its input. An agent node pauses the run
the same way: the run writes its packet, prints where its client works and the
prompt that starts one, and exits with 0, unless `--launcher` names a launcher
to start the client with. `--resume <id> --answer <option>`
continues from there; an answer the node does not offer is refused, and the
run keeps waiting. `--note "<text>"` beside the answer keeps what the person
says with it, and the run's record shows the note beside the answer, with who
gave it. When the answer sends the run to an agent node, as `revise` does, the
note is in every packet of that visit, under any feedback, saying who gave it.
With `--policy chained`, each human node is answered by its
policy instead, `{ "when": <condition>, "choose": <answer>, "else": <answer> }`,
and the visit records the mode, the condition and whether it held. The
conditions are `always` and `all-gates-passed`, which holds when every node
and every check passed as the record last says of it: a node by its latest
visit, so one that failed and was then retried counts as its retry went.

`--resume <id>` on a run whose process ended mid-run continues at the first
node it did not finish. Nodes it finished are not run again, and what they put
in the shared state, such as the worktree path, resolved target location, and
pins, is kept. Because a run records its resolved target location during brief
intake (rather than re-discovering from a worktree, where git-ignored `.jig/`
directories are absent), resuming stops with an error naming that location if
it has been moved or removed instead of falling back to jig's `targets/`
folder; legacy runs created before target locations were stored still fall back
to `targets/` by target identifier.

A resume that names no launcher drives the run on the launcher it last ran,
and says which. That is the launcher of the last client session the run
recorded, whatever command started the run, so a run started with no launcher
and later resumed with one keeps the one it was resumed with. `--launcher none`
waits for a client instead, and so does a resume of a run no launcher ever
worked. The same holds with `--answer`, `--to` and `--retry`. While a process
a queue started still works the run, a resume that would take the launcher it
last ran is refused, so no second client works the same attempt.

`show` prints a run from its directory. `diff` sets two runs' visits side by
side, marks each visit that differs, and names the nodes they differ at.

`--resume <id> --stop` ends a run where it waits and runs its `finally` node,
so the run gets its record. The record says the run was stopped by a person,
or gives the reason in `--note "<why>"`.

`jig run` exits with 0 when a run finishes or waits on a person, 1 when it
stops at a failure or a limit, and 2 when the command is refused.

### Running a queue

```sh
lune run jig queue run --target ../project --target jig --parallel 2 --launcher claude-code --policy chained
lune run jig queue run --target ../project jig --parallel 2 --launcher claude-code \
    --retries 3 --min-free 10 --queue night
```

`jig queue run` works the briefs waiting in each target's `queued/` folder,
oldest first, and keeps up to `--parallel` runs going. Each run is a
`jig run` process of its own, started with the launcher `--launcher` names, so
one run that crashes takes down only itself. `--policy` is passed to each run
it starts; leave it out and each run is interactive. `--target` takes target
ids, target files, or project directories containing `.jig/jig.json`, one after
another or repeated (at least one `--target` is required).

The queue ends when no brief is queued and none of its runs can go on. It
prints a line for each brief, with where its record is, then how many were
accepted, stopped and waiting. A run that waits on a person's answer is left
waiting and counted. Answer it with `jig run --resume`, as for any run.

```sh
lune run jig queue summary
lune run jig queue summary night
```

`jig queue summary` says what a queue did, the queue started last unless one
is named. It lists each brief under accepted, stopped, waiting or otherwise
(waiting on a client, not ended, or not started), with what its runs cost,
then the total. An attempt a client worked with no cost recorded is named, so
the total is not read as more than it is; a client whose launcher says it
spends nothing costs $0 and is not named. Last come the flags the work left
unanswered, by brief. Every number is read from the run records the queue's
file names, so a summary taken again after a run changes says what changed.

Run the same command again after the runner is killed, or the machine
restarts, and it goes on where it was. A brief's move from `queued/` to
`active/` is its claim, and the run's checkpoint is its state, so nothing else
needs to be saved:

- each brief in `active/` is matched to the latest run that names it. That
  run is resumed with the same launcher, unless it finished or waits on a
  person;
- a brief is never started twice. A run that ends without integrating returns
  its brief to `queued/`, and the same queue does not start it again.

Two files in the runs folder hold the rest:

| File | Holds |
| :--- | :--- |
| `runs/queue.lock` | The runner's process id, and each run process it started. A second runner is refused while the first is alive; a lock whose runner is gone is taken over. A run whose process is still alive is left to that process. |
| `runs/queues/<name>.json` | Each brief the queue took, and the run ids it got. `--queue` names it; by default it is the time the queue began, and a runner that takes over a lock keeps the name. The run records stay the source of truth. |

A run whose client never started, as one given a model it does not know, is
resumed after 30 seconds, then 60, then 120, up to `--retries` times (3 by
default). After that it is stopped, with the reason in its record, and the
queue moves on. A run that fails any other way is the workflow's to judge,
through its own retries and `onFail`; the runner does not retry it.

Before each start or resume, the runner checks the free space on the drive of
the target's checkout and of the runs folder. Under `--min-free` gigabytes (10
by default) it starts nothing, prints why once, and checks again later. Runs
already going are left alone. Where free space cannot be measured, nothing
starts unless `--min-free 0`.

Each run process writes its id to the file its `--pid-file <path>` names, so
the runner can tell whether it is still alive. A queue runs on Lune only, as a
launcher does.

The engine in `src/workflow/` names no workflow. Each module with nodes
registers them by name, as `src/work/` does with `work.register`, and
`jig` hands the registry to the engine. A workflow may name a registered
report renderer in `report`; otherwise the engine writes its own report.

## Schemas

`src/schema/` holds a standalone JSON Schema Draft 2020-12 validator, a matching
ECMA-262 regular expression engine, and loaders for published schemas in
`schemas/`. Neither the validator nor the regex matcher uses external packages,
and both run identically on Lune and Lute.

The validator is fail-closed. Before checking any value, it compiles and audits
the entire schema graph, including unreferenced `$defs` entries, so a schema
cannot silently carry unenforced rules. Schema defects and data failures never
mix: when a schema fails audit, `schema.checker.check` skips data validation and
returns `nil` for value issues alongside explicit schema errors. Any keyword
outside the supported Draft 2020-12 set is refused anywhere in the schema, and
root metadata (`$id`, `$schema`, `layer`, `version`) is refused inside
subschemas, naming both location and keyword.

### Supported keywords and Luau values

| Keyword | Behavior |
| :--- | :--- |
| `type` | Accepts `object`, `array`, `string`, `number`, `integer`, `boolean`, `null`, or a list of types. `number` and `integer` reject `NaN` and infinite values |
| `const`, `enum` | Structural JSON value equality |
| `minLength`, `maxLength` | Non-negative integer UTF-8 code-point bounds for strings; malformed UTF-8 input is rejected |
| `pattern` | Unanchored match using the ECMA-262 regex subset below |
| `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum` | Finite numeric bounds for numbers and integers (inclusive or strict); reject `NaN` and positive or negative infinity even when `type` is omitted |
| `minItems`, `maxItems`, `items`, `uniqueItems` | Array length bounds, item validation, and boolean uniqueness check using structural JSON value equality (matching `const` and `enum`, so equivalent numbers such as `1` and `1.0`, nested structures, and objects with differently ordered keys count as duplicates) |
| `properties`, `required`, `additionalProperties`, `minProperties`, `maxProperties`, `propertyNames`, `patternProperties` | Object key-count bounds (non-negative integers), key validation (`propertyNames`), regex-keyed value rules (`patternProperties`, compiled with the same engine as `pattern`), and member validation. Pattern-matched keys also satisfy `additionalProperties`, and extra disallowed properties report a uniform not-allowed message |
| `allOf`, `anyOf`, `oneOf`, `not` | Logical composition over booleans or subschemas (`allOf`, `anyOf`, and `oneOf` require non-empty arrays: every branch, at least one branch, or exactly one branch must pass; `not` passes when its subschema fails) |
| `if`, `then`, `else` | Conditional branching over booleans or subschemas (`then` runs when `if` passes, `else` when `if` fails). A bare `if` without `then` or `else`, or a standalone `then` or `else` without `if`, is refused as a schema error |
| `$ref` | Non-empty URI or fragment reference resolving local JSON Pointers, glossary references, and cross-document schemas by full URI or relative URI (relative references require a base `$id` on the referring document). Never performs network requests; sibling keywords and structural recursion work |
| `$defs`, `title`, `description` | Local definitions (all audited, used or not) and annotations |
| `$id`, `$schema`, `layer`, `version` | Root-only metadata; rejected inside any subschema |

Boolean subschemas (`true` to allow unconditionally, `false` to forbid) are
accepted in every subschema position: `items`, `additionalProperties`,
`propertyNames`, `patternProperties` values, logical combinators, and
conditional branches. Keyword arguments are validated upfront during audit
(non-negative integers for `minLength`, `minProperties`, and `maxProperties`;
finite numbers for numeric bounds; booleans for `uniqueItems`; non-empty arrays
of booleans or schema objects for `allOf`, `anyOf`, and `oneOf`). Refusing
standalone `if` and orphan `then`/`else` clauses is stricter than the JSON
Schema specification so authoring mistakes fail early rather than turning into
silent no-ops; this strictness may be revisited if third-party schemas relying
on ignored clauses are ever checked.

Cross-document `$ref` targets resolve strictly from the active document, the
glossary, and the schema map supplied by the caller or directory loader, indexed
by full schema URI or relative key. Missing targets, missing base `$id` values
for relative references, dangling pointers, and non-object targets fail audit.
Unguarded reference loops that return to the same schema node directly or solely
through logical or conditional combinators without stepping into an object
property or array element are rejected statically during compilation, while
valid structural recursion is guarded at runtime by tracking active value-schema
pairs so mutually recursive schemas terminate safely even on cyclic tables.

Diagnostics are deterministic: reported array indices and composition branch
positions are 1-based, and object `properties` and `patternProperties` keys are
checked in sorted alphabetical order. Nested composition failures tag issues
with branch identifiers (joined with `/` across nested compositions), and
`oneOf` failures report the exact match count and matching branch names.

Deferred Draft 2020-12 keywords remain refused as schema errors naming both
keyword and location unless a future validator requires them: anchors
(`$anchor`, `$dynamicRef`), defaults and formats (`default`, `format`),
dependencies (`dependentSchemas`, `dependentRequired`), array containment and
positional checks (`contains`, `prefixItems`), and unevaluated-member guards
(`unevaluatedItems`, `unevaluatedProperties`).

After JSON decoding in Luau, an empty array and an empty object share the same
empty table. The validator accepts an empty table for both array and object
schemas (and rejects it for primitives), while non-empty arrays, string-keyed
objects, and mixed or sparse tables never cross-match. Declaring `type`
disambiguates whether array rules (such as `minItems`) or object rules (such as
`required`) run on an empty table. In `oneOf`, an empty table matches both
unconstrained array and object branches unless an enclosing `type` settles its
kind or branch rules distinguish them; the validator propagates an inferred
array-or-object kind from enclosing `type` declarations (direct, via `$ref`,
`allOf`, or a passing `if`) into nested composition checks so settled empty
tables are not double-counted while genuinely ambiguous schemas stay flagged.

### Regular expressions

`pattern` and `patternProperties` keys use a pure-Luau unanchored Unicode
ECMA-262 subset rather than Lua patterns, refusing unsupported syntax instead of
falling back to loose matching. Supported syntax covers literals, non-newline
`.`, `^` and `$` anchors, positive and negated character classes with ranges,
digit/word/space shorthands, escapes, capturing and non-capturing groups,
alternation, and greedy or lazy quantifiers. Single-character repetitions run
iteratively, and zero-width group repeats stop once the minimum count is met,
avoiding stack overflow on long strings and infinite recursion on nullable
repeated groups.

Unsupported or malformed syntax (lookarounds, named captures, backreferences,
octal escapes, word boundaries, Unicode properties, `\x`/`\u`/`\c` escapes,
quantified anchors, reversed ranges, and unclosed tokens) fails during schema
audit as a schema error naming the pattern.

### Published schemas and the glossary

Published schemas under `schemas/` follow four root metadata conventions:

- `$schema`: the official JSON Schema Draft 2020-12 meta-schema URI
  (`schema.checker.DRAFT`).
- `$id`: a lowercase ASCII `schema:/` URI (`schema.checker.ID_PREFIX`) matching
  the schema's relative path, with no `..`, `//`, `#`, or standalone word
  `jig`. Using `schema:/` keeps identifiers decoupled from the framework name
  while giving nested schemas a valid base URI for relative glossary
  references.
- `version`: a three-part numeric version (`major.minor.patch`).
- `layer`: a glossary layer (`socket`, `plug`, or `seat`, never `pack`).

The canonical glossary (published at `schema.checker.GLOSSARY_ID`, version
`0.1.0`, layer `socket`) exclusively defines the `layer` enum (`plug`, `seat`,
`socket`) and the four core architectural term constants (`pack`, `plug`,
`seat`, `socket`) in its `$defs`. Other published schemas reference it for layer
validation and are refused if they redefine any of those five terms, including
when validated with a caller-supplied schema map.

`schema.load.schemas` reads all published schemas in a directory in a first pass
before validating each schema against the full collection in a second pass, so
sibling references and mutually recursive published schemas resolve regardless
of load order.

Published under these rules (layer `socket`) are the canonical glossary,
`schemas/handoffs/change-facts.json`, a shared common primitives schema, and
six authoring and configuration format schemas covering targets (version
`0.4.0`), pack manifests (version `0.2.0`), roles (complete charters and
partial layer overlays), client launchers, policies, and workflows (standalone
graphs and override documents), with the remaining schemas at version `0.1.0`
(see [Authoring and configuration format
schemas](#authoring-and-configuration-format-schemas)). Packaging layers for
plugs, seats, and packs, along with run-side formats (briefs, plans, and run
records), remain deferred. Runtime execution still relies
exclusively on the hand-written Luau validators in `src/schema/`; the published
schemas are not read or evaluated at runtime, and an agreement test suite wired
into `tests/run` (and invocable alone as `agreement`) verifies parity between
the published format schemas and their Luau validators.

### Authoring and configuration format schemas

External JSON Schema Draft 2020-12 validators can check six authoring and
configuration formats without running `jig`: targets, pack manifests,
roles (both complete charters and partial layer overlays), client launchers,
policies, and workflows (both standalone graphs and override documents as
written on disk before inheritance composition). All six format schemas and one
shared common primitives library are published in the `socket` layer: the
target schema is at version `0.4.0`, the pack manifest schema is at version
`0.2.0`, and the remaining schemas are at version `0.1.0`. They stay vendor-neutral and
project-neutral (omitting checkout, product, and project names), declare no
schema-level defaults, and stay inside the lookaround-free ECMA-262 regular
expression subset supported internally. Most format schemas reject undeclared
properties at both top and nested levels, while policy rule objects stay open
to arbitrary extra properties so each policy kind's runtime evaluator can
define its own rule parameters and Lua pattern strings (the top-level policy
object remains closed). Disallowed path prefixes, forbidden wildcard
characters, and invalid double-star placement are expressed with negation
subschemas (`not`) rather than regex lookarounds so third-party Draft 2020-12
validators and the internal checker evaluate them identically.

Runtime validation behavior is unchanged. Runtime execution still relies
exclusively on the hand-written Luau validators in `src/schema/`; the published
JSON Schemas are not read by runtime code and do not replace the existing
runtime validators, which remain authoritative during execution.

#### Common primitives

The published format schemas reference one shared primitives definition library
(version `0.1.0`, layer `socket`) via cross-schema `$ref` so shared value rules
are defined once and stay aligned across formats (`idList` and
`nonNegativeNumber` are reused across the pack, policy, and workflow schemas).
Its thirteen reusable shapes carry no default values:

- **`nonEmptyString`:** any string with at least one character.
- **`id`:** lowercase ASCII segments starting with a letter and joined by
  single hyphens.
- **`idList`:** non-empty array whose entries are lowercase hyphenated common
  identifiers (`id`); requires at least one entry.
- **`nonNegativeNumber`:** any finite numeric value zero or above.
- **`version`:** three dot-separated unsigned integers.
- **`packRef`:** an identifier and a version joined with `@`.
- **`relativePath`:** forbids leading or trailing slashes, empty segments,
  drive-letter prefixes, backslashes, and bare `.` or `..` components, while
  allowing dotfiles.
- **`relativeFile`:** follows `relativePath` rules and excludes wildcards.
- **`jsonFile`:** follows `relativeFile` rules and must end with `.json`.
- **`directory`:** accepts either a single `.` for the root or a valid
  `relativePath`.
- **`siblingPath`:** permits upward `..` traversal while still refusing
  backslashes, drive prefixes, and leading separators.
- **`glob`:** follows `relativePath` rules while forbidding brace expansions,
  character-class brackets, and `**` wildcards attached to other characters in
  a segment (`**` is valid only as a full segment).
- **`targetGlobs`:** maps valid target identifiers (`id`) to non-empty `glob`
  arrays.

The workflow schema defines its own dedicated workflow identifier primitive
instead of reusing the stricter common `id`, permitting consecutive or trailing
hyphens to preserve exact verdict parity with the runtime workflow validator
without altering runtime rules.

#### Format contracts

None of the object contracts declare schema-level defaults; omitted fields in
the partial role overlay and workflow override definitions defer to lower
layers or base graphs during composition.

| Format | Required fields | Optional fields and notable constraints |
| :--- | :--- | :--- |
| Target (v`0.4.0`) | `id`, `pack` | `path` (optional in the schema to support `.jig/jig.json`, where omitting it defaults to the enclosing project directory; standalone target files stored elsewhere still require an explicit `path`), `checks`, `env`, `environment`, `fetch`, `integrate` (`branch`, `fast-forward`, or `pull-request`), `planning` (`briefs`, `notes`, `records`, `root`), `record`, `review`, `seats`, `setup`, `worktrees`. `pack` accepts either an `id@version` reference or a `./`-prefixed relative path under `.jig` (forward slashes only, non-empty segments after `./`, no `.`, `..`, backslash, trailing slash, or Windows drive-letter prefix). `fetch` remote names start with an ASCII alphanumeric and allow alphanumerics, dots, hyphens, or underscores. Setup steps require `cwd` and `run` with optional `paths`; standing `checks` entries require `id` (identifier), `cwd` (relative directory or `.`), and `run` (non-empty string array) with optional `paths` (non-empty glob array). `seats` maps `jig/<pack-id>` keys (lowercase hyphenated pack identifiers under the `jig` namespace) to objects requiring a three-part semantic `version` and a JSON object `settings` with optional non-empty `notes`; empty `seats` maps and empty `settings` objects are allowed. `env` keys start with an ASCII letter or underscore, continue with ASCII alphanumerics or underscores, and map to non-empty strings. `environment` lists, `checks`, step or check `run` command arrays, step or check `paths` filters, and `review` lists must be non-empty when set (an empty `checks` array fails validation); top-level `setup`, `env` maps, `seats` maps, and `planning` objects may be empty |
| Pack manifest (v`0.2.0`) | `id`, `version`, `extends`, `roles` | `checks`, `launchers`, `policies`, `remove` (optional `roles` list only), `review`, `templates`, `workflows`. Additional properties are disallowed at top level and inside `remove`, so declaring `schematics`, `references`, or `constraints` at top level or under `remove` fails both runtime validation and published JSON Schema checks. Required arrays plus optional `launchers`, `policies`, `remove`, `templates`, and `workflows` containers may be empty; `checks`, `review` lists, and `remove.roles` (`idList`) must be non-empty when set. Each `checks` entry requires `id` (identifier), `claim` (non-empty string), and `run` (non-empty array of non-empty strings), and duplicate check identifiers within one manifest are rejected. `launchers`, `policies`, and `workflows` map valid identifiers to JSON files (`jsonFile`), whereas `templates` maps valid identifiers to non-wildcard relative files (`relativeFile`) |
| Role (complete charter) | `id`, `label`, `audience`, `owns`, `exposes`, `reads` (requiring `pack` and `targets`), `forbids` (requiring `paths` and `vocabulary`) | Built on top of the internal `part` definition so unknown keys stay banned in both modes without duplicating property shapes. Empty maps and empty `pack` or `vocabulary` lists remain valid under settled-type handling, while every named target key in a target-glob map requires a valid target identifier and a non-empty glob list |
| Role overlay (`part` definition) | `id` | Closed internal definition named `part` within the role schema. Optional `audience`, `exposes`, `forbids` (optional `paths` and `vocabulary`), `label`, `owns`, and `reads` (optional `pack` and `targets`) may be omitted to defer to lower pack layers during composition, while unknown keys remain forbidden at every level |
| Client launcher | `id`, `command`, `spend` | `allow`, `config`, `description`, `hardening`, `matches` (`glob` or `regex`), `reader` (non-empty array of non-empty strings), `slashes` (`either`), `stdin`, `unhardened`, `upward` (`name`, `what`). `spend` must be boolean. `command` arrays must be non-empty; each item in `command`, `hardening`, or `unhardened` is a non-empty string or a non-empty string list; `hardening`, `unhardened`, and `upward` arrays may be empty. `allow` lists must be non-empty with every entry containing `{command}` |
| Policy | `id`, `version`, `source`, `rules` | Closed top-level object with semantic `version` and optional `remove` (`idList`, omitted when unset). `rules` may be empty; each rule requires `id`, accepts optional `check` and boolean `off` (both omitted when unset), and stays open to arbitrary extra properties so each policy kind's evaluator can define kind-specific fields and Lua patterns |
| Workflow (standalone) | `id`, `version`, `start`, `nodes` | Standalone branch of a top-level exclusive union separating standalone graphs from override documents before composition. Optional `description`, `inputs`, `limits`, `report`, and `finally` are omitted when unset. `nodes` is a non-empty array of typed nodes (`deterministic`, `gate`, `agent` with `retries` `0` through `2` and safe relative `inputs`, or `human` with chained policy); `gate` `run` accepts either a workflow identifier string or a non-empty array of non-empty command strings, while `deterministic` and `agent` nodes require identifier strings; optional non-empty `claim` strings are allowed exclusively on `gate` nodes; `history` accepts only literal `none`. Workflow identifiers allow consecutive or trailing hyphens, and `limits.visits` allows fractional numbers of at least `1`, matching runtime validator verdicts |
| Workflow (override) | `extends` | Override branch of the top-level exclusive union; disallows `nodes` so `extends` cannot mix with a standalone node array. Optional `id`, `version`, `description`, `inputs`, `start`, `finally`, `limits`, `report`, `patch` (map of partial node updates with dedicated partial patch definitions for nested `budget`, `handoff`, and chained policy updates, allowing `run` as a command argument list and optional non-empty `claim` strings exclusively on gate nodes), `add` (node array), and `remove` (id array) are omitted when unset; `patch`, `add`, and `remove` may be empty |

#### Validator agreement and Luau-only rules

An extensible, format-driven parity test suite is wired into the main test
runner (`tests/run`, included automatically whenever the full test suite runs)
and is invocable alone as `agreement`. Driven by a declarative table of format
descriptors covering all six published authoring and configuration formats
(targets, pack manifests, complete and partial roles, client launchers,
policies, and standalone or override workflows), it runs parity,
witness, all-field, extra-key,
and recursive field-omission checks (loading repository workflows when
resolving overrides); subsequent format descriptors can be
appended without changing runner logic. Whole-tree format schema and shared
primitive glossary validation moved to the dedicated `guards` test suite (see
[Test suite](#test-suite)).

- **Parity checks** hold every published schema and its runtime Luau validator
  to identical accept or refuse verdicts across repository documents, invalid
  fixtures, composed pack roles, and edge cases.
- **Drift and omission checks** run typed all-field fixtures (two partial-role
  fixtures for full and sparse overlays, and complete fixtures covering every
  field of the authoring formats), injected extra-key checks, and recursive
  removals of required and optional properties so both checkers agree on every
  declared property, unknown key, and field omission. The omission walker
  traverses matching exclusive union (`oneOf`) branches and honors declared
  optional omissions that deliberately exercise registered validator-only
  rules, enabling exhaustive omission testing across multi-variant workflow
  nodes and overrides while verifying that intentional graph breaks are
  accepted by the schema and rejected by the validator.
- **Validator-only rules** catalog constraints that single-document Draft
  2020-12 schemas cannot express, each paired with a concrete witness that
  passes schema checks while failing runtime validation:
  - *Pack filesystem and cross-layer invariants:* single-document pack schema
    checks cannot confirm that listed files exist on disk or validate
    cross-layer identifier, removal, or extension integrity.
  - *Complete role target-key coupling:* a complete role schema check cannot
    ensure every dynamic target key present in `owns` also appears under
    `reads.targets`.
  - *Policy evaluator and multi-layer composition rules:* policy schemas cannot
    validate Lua pattern syntax in `forbid` rules, confirm that evaluator
    `check` names and kind-specific rule fields are valid, or check unique
    per-layer rule ids, lower-layer targets for patches omitting `check`, or
    valid non-overlapping removals.
  - *Workflow graph, registry, and cross-file invariants:* workflow schemas
    inspect one file before composition and cannot verify unique node ids,
    existing edge targets, full reachability from `start` or `finally`, visit
    limits on directed cycles, exclusive `gate` or `deterministic` targets for
    agent `checks`, alignment of human options with transitions and chained
    policy choices, symmetric ordered handoffs, registered node implementations
    for built-in string `run` names or report renderers, disk presence of
    handoff schemas, or runtime resolution of braced `role` and `budget`
    placeholders.
  - *Workflow override composition invariants:* workflow override schemas
    cannot verify acyclic existing base targets, valid disjoint `patch` and
    `remove` ids, non-renaming patches, non-colliding additions, or composed
    graph validity.

Run-side formats (briefs, plans, and run records) and packaging
layers beyond the `socket` layer do not yet have published JSON Schemas and
remain deferred. Replacing the hand-written runtime validators with
schema-driven validation and reading these published schemas at runtime also
remain deferred to a separate follow-up change; rules inherently outside
single-document JSON Schema (cross-file references, filesystem existence checks,
runtime registry lookups, Lua pattern parsing, workflow graph invariants, and
override composition) will continue to require runtime validation even after
schema-driven validation is adopted. Open questions include whether permissive
validator quirks mirrored for exact parity (such as fractional workflow visit
limits and looser workflow identifiers) should be tightened under an explicit
compatibility decision, whether manually maintained typed all-field fixtures
are the strongest safeguard against optional fields added to runtime types
without matching schema updates (or whether automated type reflection or
schema-driven verification should replace or augment them), and whether
external schema consumers need companion tooling or extra annotations to cover
runtime-only invariants.

### Interfaces

| Interface | Role |
| :--- | :--- |
| `schema.checker.check(schema, value, options?)` | Audits `schema` first; returns `(nil, schemaErrors)` if refused, otherwise `(valueIssues, {})`. `options` (`schema.CheckerOptions`: `glossary`, `path`, `published`, `root`, `schemaRoot`, `schemas`) defaults to `root = "value"`, `schemaRoot = "schema"`, `published = false`, and `schemas` omitted (resolving only the root schema and glossary). Callers checking schemas with external `$ref`s directly must supply the decoded schema collection in `options.schemas` (indexed by full schema URI or relative key), since automatic directory discovery is only performed by `load.schemas` |
| `schema.checker.validateSchema(schema, options?)` | Audits a schema document alone without checking any data value; accepts the same `options` including optional `schemas` |
| `schema.checker.validatePublished(schema, glossary, relPath?, schemas?)` | Audits a published schema against root metadata conventions, `$id` path matching, glossary layers, and reserved term ownership, returning a list of schema error strings (`relPath` omitted labels root as `"schema"`; `schemas` omitted resolves only self and glossary) |
| `schema.checker.validateGlossary(glossary)` | Audits the glossary itself for published conventions plus the required `$defs` entries (`layer`, `pack`, `plug`, `seat`, `socket`) |
| `schema.regex.compile(pattern)` / `test(pattern, text)` | Compiles an ECMA-262 subset pattern to `(matcher?, err?)`, or compiles and tests `text`, returning `(nil, err)` when refused |
| `schema.load.glossary(dir)` / `schemas(dir)` | Loads and audits the glossary in a schemas directory, or loads the glossary and all JSON schemas under `dir` in two passes (loading every file before validating each against the full collection), returning `(schemas?, issues)` |
| Pack loader | Composes a pack with its layer chain and optional person layer (`nil` when absent), returning the pack definition, layer chain, optional person layer, composed roles, policies, templates, workflow overrides, and launchers |
| Runtime schema validators | Native hand-written validators exposing `role`, `rolePart`, `policy`, `pack`, `target`, `launcher`, and `snapshot`; remain authoritative at execution time while published JSON Schemas are checked by tests |
| `schema.validate.snapshot(value, root?)` | Runtime validator accepting an unknown value and optional root label (default `"snapshot"`), returning a validated version-1 gate snapshot object or `nil` together with any validation issues; accepts only version `1`, forbids unknown properties, and rejects empty strings for `plan`, `flags` entries, or `seen` input directory as well as invalid `receiver` node identifiers |
| `handoff.check(schema, value, glossary?)` | Checks a handoff payload through the shared schema validator with value root `"handoff"`, returning schema errors or value issues |

## Packs and layers

A project refines what jig gives it without copying it. A pack names
the packs it extends, lowest first, each at a version, as
`"extends": ["base@0.2.0"]`; each extended pack is resolved against jig's
`packs/` folder (including when the extending pack lives locally inside a
project's `.jig/` folder), and composed with whatever it extends in turn. Every
pack is composed in this order:

1. `base`, what every project starts from: an `engineer` and a
   `technical-writer` role, the base commit policy and the default record
   template.
2. The person's layer, when you have one: your own rules, the same in every
   repository you work in.
3. The product's pack, which extends base.
4. A pack for one target of the product, when that target needs one.

Later layers win, by id:

| What | How a later layer refines it |
| :--- | :--- |
| A role | A role of an id a lower layer has is laid over that role as a JSON merge patch, so it can set `owns` and `reads` and keep base's label and forbidden words. The composed role must be whole |
| A policy | Patched rule by rule: a rule that names a `check` adds a rule or replaces the one of its id, a rule without one patches the fields it names, and `"off": true` turns one off. Patching an id no lower layer has is an error |
| A template, workflow override or launcher | Replaced by a later layer's of the same name |
| A pack file in `reads.pack` | Replaced by a later layer's file at the same pack-relative location |
| A pack check | A higher layer declaring the same check `id` replaces the lower entry in place, and `{pack}` resolves to the folder of whichever layer declared that check |

A layer can also take out what a lower layer has. In `pack.json`,
`"remove": { "roles": ["engineer"] }` removes a role; in a policy file,
`"remove": ["body-line-length"]` removes a rule. A project pack whose own
specialized role owns its code can remove base's `engineer` this way. Removing an id
that no lower layer has, or one the same layer also gives, is an error, so a
typo never passes silently. A rule a layer only wants to suspend can be set
`"off": true` instead, and a later layer can turn it back on.

Roles can list pack-relative file entries or wildcard patterns (`*`, `?`) in
`reads.pack` (defaulting to an empty list) to include plain Markdown authoring
guides without automated prose measurement. Matching Markdown guides (`.md` or
`.markdown`, case-insensitive) resolve across the active pack's layers—including
project-local packs, with higher layers overriding lower ones—and are embedded
directly in the role's agent packets (see [Embedded guides](#embedded-guides)).

A layer that cannot be found is an error, and what depended on it is named
too: a role field it gave, or a rule a later layer patches.

### A person's layer

Some rules belong to you rather than to any project: how long your commit
bodies run, or the voice your summaries are written in. Keep them in a pack of
your own, outside every repository, and jig lays it over base in every
pack it composes, below the product. It is found the way git finds your global
config:

| Where | Used when |
| :--- | :--- |
| `JIG_PERSON` | It is set: the pack directory it names, or no layer at all when it is set and empty |
| `$XDG_CONFIG_HOME/jig/person`, else `~/.config/jig/person` | It holds a `pack.json` |

A person's layer extends nothing, since it sits in the same place under every
product. It can add, patch or remove rules like any layer. Having none is
normal: every pack composes and validates without one. `jig validate` applies
it when present, and a sprint run pins it as `person`, or `none`.

`examples/person/` is one maintainer's layer, which you can copy as a start:

```sh
JIG_PERSON=examples/person lune run jig validate packs/jig
```

### A target's layer

A target file names one pack—either an `id@version` reference resolved from
jig's `packs/` folder or, for a project-local target in `.jig/jig.json`, a
`./`-prefixed relative path to a local pack under `.jig` (see
[Project-local targets](#project-local-targets)). When one target of a product
needs roles, rules or workflow overrides of its own, give it a pack that
extends the product's (or `base`), and reference that pack in the target file.
A target file never holds overrides itself. This is how Kustomize builds an
overlay: an overlay is a kustomization like its base, naming the base it
refines, so every layer is the same kind of thing, composed by the same rules,
and checked by the same `jig validate`. Project-local `./` packs do not enforce
a version pin on the target itself, though any `extends` declarations inside
them are still resolved and version-checked against jig's `packs/` folder.

`jig validate` on a pack checks its schema, composed layers, policies, roles
and boundaries, and prints its identity, version and role count. It resolves
central targets from jig's installation root rather than the caller's working
directory, and tolerates a missing central `targets/` folder so standalone
packs validate cleanly.

### Seated packs

A target declaration or `.jig/jig.json` can seat reusable packs through an
optional `seats` map without copying pack files into the project. Seat keys
begin with the `jig/` namespace prefix followed by a lowercase hyphenated pack
identifier, which maps to jig's bundled `packs/` catalog and gives target files
a stable syntax if additional pack sources are added later. External
namespaces, local pack paths, remote installation, and lockfiles are not built
yet.

```json
{
  "seats": {
    "jig/example-pack": {
      "version": "0.1.0",
      "settings": { "strict": true },
      "notes": "Enforce repository rules from the bundled pack"
    }
  }
}
```

| Field | Required | Rules |
| :--- | :--- | :--- |
| Seat key | Yes | `jig/<pack-id>`, where `<pack-id>` is a lowercase hyphenated identifier; other namespaces or invalid identifiers fail validation |
| `version` | Yes | Exact three-part semantic version matching the seated pack manifest |
| `settings` | Yes | JSON object passed to the pack's checks; empty objects are allowed, while arrays and primitive values are rejected |
| `notes` | No | Non-empty string when supplied |

Omitting `seats` or supplying an empty object seats no packs. Every seat pins
an exact semantic version so upgrades stay explicit and silent drift across
pack versions cannot slip into a run. Seated packs always load without personal
user layers so check definitions behave consistently across machines. Both
standalone `jig validate` and the `commands` gate resolve every declared seat
from the bundled `packs/` catalog and reject missing packs, unsupported
namespaces, manifest identifier mismatches, and version mismatches while naming
both expected and actual versions.

A pack manifest (schema `0.2.0`) can declare an optional ordered `checks` list
that runs whenever a target seats that pack. When `checks` is present, it must
be non-empty, and duplicate check identifiers within one manifest are rejected.

| Field | Required | Rules |
| :--- | :--- | :--- |
| `id` | Yes | Lowercase hyphenated identifier, unique within one manifest |
| `claim` | Yes | Non-empty string stating what passing guarantees |
| `run` | Yes | Non-empty array of non-empty command argument strings |

When a seated pack extends lower pack layers, a higher layer declaring the same
check `id` replaces the lower entry in place. Before launching a check, jig
expands three placeholders anywhere inside each argument in `run`, leaving
arguments without placeholders verbatim:

| Placeholder | Expands to |
| :--- | :--- |
| `{pack}` | Absolute directory of the pack layer that declared the check, so inherited checks locate scripts bundled with their declaring layer |
| `{snapshot}` | Absolute path to the version-1 run snapshot JSON file |
| `{settings}` | Absolute path to the per-check JSON settings file written beside the run snapshot outside the worktree |

In a sprint's `commands` gate, seated checks run after brief `Done when`
commands and applicable target standing `checks`, ordered alphabetically by
seat key so multi-pack runs stay deterministic. Every check declared by a
seated pack runs unconditionally; choosing or skipping individual checks inside
a seated pack is not built yet. Seated checks share the worktree directory and
worktree environment variables with target standing checks, never running
inside a read-restricted role silo, giving checks full repository access.
Because worktrees hold no project seat configuration, jig writes each check's
`settings` object to a dedicated JSON file alongside the run snapshot outside
the worktree, keeping the worktree clean and stopping check scripts from
reading untracked project folders.

| Exit status | Outcome | Summary and findings |
| :--- | :--- | :--- |
| `0` | `passed` | Standard output line one is the summary (falling back to `<id> passed` when blank); remaining non-empty stdout lines are findings |
| `1` | `failed` | Standard output line one is the summary (falling back to `<id> failed` when blank); remaining non-empty stdout lines are findings |
| Any other exit or launch failure | `error` | Summary is `the check could not run`; non-empty standard error lines are findings |

Treating exit `1` as a rule failure on standard output and any other non-zero
exit or launch failure as an execution error on standard error keeps normal
check violations separate from broken scripts or bad environments. Any seated
check that exits non-zero or fails to start fails the `commands` gate and
blocks commit. Gate summaries tally seated checks separately from brief
commands and target standing checks (omitting seated totals when none run and
naming failed seat and check identifiers on failure), and gate details record
every result in a `seated` array (empty when none run) carrying `seat`, `id`,
`claim`, `ok`, `status`, optional `code`, `summary`, `findings`, and the
settings file path.

#### The versions pack

The bundled `versions` pack (`0.1.0`) is a standalone seatable pack with no
inherited packs, no roles, and no embedded project names. It validates declared
manifest versions across TOML and JSON documents under either `semver` or the
four-part dotted `cargo-build` scheme through two checks, `versions-agree` and
`bump-follows-commits`, and ships a standalone JSON-emitting `scheme` CLI
alongside a reusable `schemes` library. Version pack checks require Lune
whenever any configured manifest uses TOML, because Lute lacks native TOML
decoding and raises an unsupported error (see
[docs/runtimes.md](docs/runtimes.md)). Each check obtains configuration solely
from its settings JSON document and reads manifests solely inside the target
worktree, never inspecting a project's `.jig/` folder.

```json
{
  "seats": {
    "jig/versions": {
      "version": "0.1.0",
      "settings": {
        "scheme": "semver",
        "declared": [
          { "file": "Cargo.toml", "key": "package.version" },
          { "file": "package.json", "key": "version" }
        ]
      }
    }
  }
}
```

| Setting | Required | Rules |
| :--- | :--- | :--- |
| `scheme` | Yes | `"semver"` or `"cargo-build"` |
| `build` | Required for `cargo-build`; optional for `semver` | `"commits"` (total commits in `HEAD` ancestry) or `"release-count"` (total git tags reachable from `HEAD`). Omitting `build` or supplying an unknown value under `cargo-build` exits with status `2` |
| `declared` | Yes | Non-empty array of `{ "file", "key" }` entries. Each `file` is a relative worktree path using forward slashes only, disallowing drive roots, leading slashes, backslashes, and `..` traversal, and ending in `.toml` or `.json` regardless of letter case. Each `key` is a non-empty dotted path with no empty segments that descends strictly through nested key-value tables to a string value |

Dotted keys address nested key-value tables unambiguously, so stepping through
any array or TOML table array aborts with an explicit finding naming the array
segment rather than guessing an index or silently picking one entry. Reading
version values nested inside TOML arrays of tables is not built yet.

Both `semver` and `cargo-build` support prereleases and core-only ordering.
Version strings must be non-empty and free of whitespace; core numbers, numeric
prerelease parts, and the fourth `cargo-build` part must be base-ten integers
without leading zeros, while prerelease labels in both schemes and `semver`
build labels allow only ASCII letters, digits, and hyphens. Under
`cargo-build`, plus-prefixed (`+`) build metadata is rejected; inputs may omit
the fourth dotted build segment so repositories storing three-part versions in
manifests or git tags work cleanly, while four-part versions are emitted
whenever a build number is computed or supplied.

`versions-agree` validates every declared manifest entry and confirms that they
match. Under `semver`, it compares exact raw version strings including build
metadata so formatting or metadata drift is caught; under `cargo-build`, it
compares parsed cores so three-part and four-part entries with equal cores
agree while dynamic build counters vary.

`bump-follows-commits` enforces manifest agreement first and then confirms that
the declared version meets or exceeds the bump implied by Conventional Commits
since the newest version tag reachable on `HEAD` ancestry. Scoping tag
discovery to tags merged into `HEAD` prevents higher tags on unmerged branches
from inflating the expected bump; discovery accepts at most one optional
leading `v` prefix, prefers the closest decorated reachable tag, and breaks
same-commit ties by highest version then lexicographical tag order. If no
reachable version tag exists, the check passes with an explanation.

Only breaking indicators (an exclamation mark before the subject colon or a
breaking-change footer line), `feat`, `fix`, and `perf` trigger a version bump;
all other commit types carry zero impact unless marked breaking so maintenance,
documentation, refactoring, and revert commits do not force releases on their
own. While major is zero, impact scales down so breaking updates raise minor
and `feat` updates raise patch; from `1.0.0` onward, breaking changes advance
major, `feat` advances minor, and `fix` or `perf` advances patch.

Ordering and commit-bump checks evaluate only major, minor, patch, and
prerelease precedence (numeric prerelease tokens rank below alphanumeric ones,
and releases outrank prereleases), ignoring build suffixes so SemVer 2.0.0
precedence holds and dynamic `cargo-build` counters do not disrupt bump
validation. On an active prerelease line, advancement stays on the prerelease
line when commit impact stays at or below the active prerelease boundary, and
escalates the numeric core while resetting a trailing numeric prerelease token
to `1` whenever commit impact surpasses that boundary. Under `cargo-build`,
`bump-follows-commits` reports the active build source (`commits` or
`release-count`) and count in its output; with `release-count`, the counter
tallies all git tags reachable in `HEAD` history rather than only tags that
parse under the active scheme.

Both checks accept a version-1 snapshot JSON document or repository directory
as their first argument and a settings JSON location (resolved relative to the
worktree when not absolute) as their second argument. They exit `0` on success,
`1` on manifest, version, agreement, or insufficient-bump findings printed to
standard output, and `2` on bad arguments, invalid settings or snapshot,
missing TOML capability, or git errors printed to standard error.

| Interface | Arguments / Exports | Output and defaults |
| :--- | :--- | :--- |
| `versions-agree` check | `<snapshot \| dir> <settings-json>` | Both arguments required. Writes summary and finding lines to stdout; exits `0`, `1`, or `2` |
| `bump-follows-commits` check | `<snapshot \| dir> <settings-json>` | Both arguments required; passes when no version tag is reachable from `HEAD`. Writes summary, manifest findings, driving commits, and `cargo-build` source count to stdout; exits `0`, `1`, or `2` |
| `scheme` CLI `parse` | `<scheme> parse <version>` | All three arguments required. Prints one-line JSON with `scheme`, `raw`, `version`, `core`, `major`, `minor`, `patch`, `prerelease`, and optional `build`; exits `0`, `1`, or `2` |
| `scheme` CLI `compare` | `<scheme> compare <versionA> <versionB>` | All four arguments required. Prints one-line JSON with `scheme`, `a`, `b`, `order` (`-1`, `0`, or `1`), and `relation` (`lt`, `eq`, or `gt`); exits `0`, `1`, or `2` |
| `scheme` CLI `next` | `<scheme> next <version> <impact> [--build <n>]` | `impact` is `none`, `patch`, `minor`, or `major`; optional `--build` is a non-negative integer. Prints one-line JSON with `scheme`, `current`, `impact`, `next`, `core`, and `build`. When `--build` is omitted, `cargo-build` keeps its current numeric build or defaults to `0`, while `semver` carries over build metadata solely when `impact` equals `none`; exits `0`, `1`, or `2` |
| `schemes` library | Exports types `Version`, `PrereleaseId`, `Scheme`, `Impact`, validators `isScheme`, `isImpact`, parsers `parse`, `parseTag`, formatters `format`, `formatCore`, ordering helpers `compare`, `relation`, and advancement `next` | Pure Luau library. Optional `build` parameter on `next` defaults to `nil` (`cargo-build` keeps its current numeric build or falls back to `0`; `semver` keeps build solely when `impact` equals `none`) |

The standalone `scheme` CLI exits `0` with a single JSON line on success, `1`
when parsing a malformed version or computing an invalid bump, and `2` for bad
flags, unrecognized actions, or invalid scheme or impact names. A
`contract-bumped` check, git tag creation, changelog or release-note authoring,
and an automated release workflow are not built yet.

### The commit policy

A pack's `policies.commits` is its commit policy: rules as data, each naming
the check that judges it.

| Check | Fails a message when |
| :--- | :--- |
| `header` | Its subject is not `<type>(<scope>): <summary>`, its type is not one of `types`, its scope not one of `scopes`, or it leaves the scope out and its type is not in `scopeOptional` |
| `header-length` | Its subject is longer than `max` characters |
| `body-lines` | Its body has more than `max` lines that are not trailers |
| `body-line-length` | A body line is longer than `max` characters |
| `forbid` | It matches any of `patterns`, each a Lua pattern with the `detail` a finding gives |
| `ascii` | It has a byte that is not ASCII |
| `dashes` | It uses a dash as punctuation, outside `code` |
| `summary-words` | Its summary starts with a word of `notImperative` or `declarative` |

Base holds Conventional Commits with commitlint's types and header length of
100, no trailer or footer naming a tool or a model, and ASCII. A project's
layer can narrow the types, name its scopes, and refuse references to private
planning (for example, `jig`'s pack adds a rule forbidding planning
references). The example person's layer adds a body of at most 6 lines, no
dash as punctuation, and the imperative. Every finding names its rule:

```sh
$ lune run jig commits check main~3..main --target ../project
1a2b3c4 feat: add request retry handling
    header: a feat names its scope, as feat(<scope>): ...
3 commit(s) in main~3..main, 1 breaking the commit policy of base and project
```

`jig commits check` exits 1 when a commit breaks the policy, so a push hook
can call it. Merge commits are left out, as commitlint leaves them. The
`commit-rules` check script and `jig commits check` share one pure commit
convention evaluator (which depends neither on runtime helpers nor on any
agent harness) so both agree on every commit range. In that shared module,
`commits.parse` parses a raw commit message string into a `Message` record
holding `subject`, `body` lines, optional `kind`, `scope`, and `summary`
fields, `raw` text, and a `breaking` boolean (defaulting to `false` unless an
exclamation mark precedes the subject colon or a breaking-change footer line is
present). `commits.entries` parses git log text formatted with `logArgs` into
an array of `Entry` records pairing each commit `sha` with its parsed
`Message`, returning an empty array when the log contains no commit entries.

### The comment policy

A pack's `policies.comments` holds what the `comments` gate asks of an
implementation comment a run adds, layered rule by rule as the commit policy
is. Its one check is `implementation-lines`: a block of implementation
comments may run to `max` lines in a row.

```json
{ "id": "comments", "version": "0.1.0", "rules": [{ "id": "implementation-lines", "check": "implementation-lines", "max": 6 }] }
```

Base sets no limit, so a comment's length is the person's
choice: the example person's layer holds an implementation comment to 6
lines, as it holds a commit body to 6. With no layer that sets one, the gate
judges only what a comment names.

## A sprint

A sprint is one brief's work on one target, run by `workflows/sprint.json`:

```sh
lune run jig work start <brief> [--policy chained]
lune run jig run sprint --input brief=<brief> --launcher claude-code [--input model=<model>] [--policy chained]
```

The first starts the run and prints the packet for its first agent node, for
any agent client to work through `jig work`; the second starts a client for
each agent node itself. [Clients](#clients) says how either works.

### The brief

A brief is a Markdown file. Its front matter pins what the work runs against,
with `budget` and `allow` written as JSON:

```markdown
---
id: say-hello
target: example
role: engineer
base: main
workflow: sprint
budget: { "usd": 1, "turns": 20 }
allow: ["lune run build.luau"]
milestone: 3_greetings
---

# Say hello to the world
```

The `# title` comes first after the front matter, and every brief has one.
`id` names one unit of work: a brief whose id already has a record is refused.
`milestone`, which is optional, groups records in a folder of that name.

Its sections are `Read`, `Scope`, `Deferred`, `Traps`, `Done when` and `Flag`.
Every fenced `sh` block under `Done when` is a command the work must pass, run
with the target's environment where the brief's role works: in the worktree,
or, for a role that may not read every tracked file, in a silo of the files it
may read, which is a git repository of those files alone, so a command that
calls git works there too. Brief `Done when` commands remain mandatory even
when a target declares standing `checks`. Before any client starts, the
run's preflight runs each `Done when` command on the unchanged base (target
standing checks do not run during preflight), where it must pass too. A
command that only the change can make pass, such as a test of the new
behavior, is marked `fail-to-pass` on its fence, and must fail there instead:

````markdown
```sh fail-to-pass
test "$(cat src/hello.txt)" = "hello, world"
```
````

A project that already has findings, such as type errors or files its
formatter would change, cannot ask for a checker to exit 0. Mark that command
`no-worse` instead, and make the last line it prints to standard output the
number of findings. The preflight runs it on the base and keeps that count, and the work
passes when its own count is no higher, whatever the command exits. The gate's
summary and the record show both numbers. A `no-worse` command whose output
does not end in a number stops the run at preflight.

````markdown
```sh no-worse
grep -r TODO src | wc -l
```
````

`Flag` raises the questions the work must answer before it is done. Each item
of the section's list is one flag, with any indented lines under it; a section
with no list is one flag; an empty section raises none. The implementing
client answers each flag in its commit plan (see
[The commit plan](#the-commit-plan)), and the record shows each answer under
its flag.

`allow` lists the only commands
the client may run, and never one that writes to git. The packet names them,
and a launcher that can hold a client to them, as Claude Code's does, gives
them to the client to match a command against exactly. The workflow fills the
implementing node's budget from the brief's `budget`: `usd` caps what its
client spends, and `turns`, when given, caps its turns too.
`jig brief validate` names whatever is missing.

`jig brief check <brief> --target <id, target file, or project directory>` reads
the brief against its target without starting a run. A relative path names a file below the working
directory, so `jig brief check queued/x.md` from the planning folder reads the
brief there, as `jig run` and `jig work start` do. It fails when the brief
names another target, a role the target's pack lacks or one that owns nothing
there, a base that is no commit of the checkout, or a workflow that does not
validate, when a `Done when` block is empty or writes to git, or when the
brief's id has a record already. It also lists, without failing, what a run
would meet: a brief that is not yet in `queued/` or `active/`, a `Done when`
command the session may not run itself, a budget as large as the workflow's
whole limit, and a base the run fetches first.

### Where briefs and records live

A target keeps its own planning, in its own checkout. Its target file declares
the layout, and what it leaves out is defaulted:

| Field | Default | Holds |
| :--- | :--- | :--- |
| `planning.root` | `.artifacts` | Everything below, relative to the checkout |
| `planning.briefs` | `briefs` | `queued/` and `active/`, a brief in each named `<id>.md` |
| `planning.records` | `records` | Each record, as `<milestone>/<id>.md`, or `<id>.md` for a brief with no milestone |

A brief runs from `queued/` and moves to `active/` when its run starts. A run
that integrates its work consumes the brief: its record goes into `records/`
and holds it verbatim. Any other run, one that stops, fails, or is answered
`stop`, returns the brief to `queued/` unchanged and keeps its record in the
run directory, as `record.md`, so the same brief can run again. A project
should have git ignore its planning root.

### The run

| Node | Does |
| :--- | :--- |
| `brief` | Reads the brief, resolves the target (walking upward from the brief for the closest `.jig/jig.json` and falling back to `targets/` by id), verifies its `id` matches the brief's `target`, records the resolved target location on the run, and moves the brief to `active/` |
| `worktree` | Adds a worktree of the target at the brief's base, on a `jig/<id>` branch for the run; for a target that names a `fetch` remote, at the remote's commit for the base, fetched first |
| `setup` | Runs the target's setup in the worktree, and notes what it made for every workspace of the run |
| `preflight` | Runs each `Done when` command on the unchanged base, in the workspace the brief's role will work in, and stops the run before any client when one does not do what the brief expects (target standing checks do not run during preflight) |
| `implement` | A client as the brief's role, with its allow list and budget; its checks are `commands`, `ownership`, `paths`, `comments` and `plan` |
| `commit` | Commits from the client's commit plan (or accepts an empty nothing-to-commit plan), deletes the spent plan, and verifies that at least one commit exists ahead of base on the run branch and no modified or untracked files remain outside `.jig/` |
| `condense` | A client as the brief's role, in a folder holding only its `inputs`, the diff and the brief, that writes a `change-facts` handoff; `clearance` is its check |
| `document` | A client as the technical writer, given that handoff and nothing of earlier nodes (`history: "none"`); its checks are `paths` and `document-plan` |
| `commit-docs` | Commits from the writer's plan (or accepts an empty nothing-to-commit plan when an earlier commit already exists on the run branch), deletes the spent plan, verifies branch commits and worktree cleanliness outside `.jig/`, and proceeds to `commit-rules` on success or `review` on failure |
| `commit-rules` | Gate on what was committed; proceeds to `review` on both pass and fail |
| `review` | A person accepts, revises or stops; chained, the policy accepts when every gate passed |
| `integrate` | Brings the accepted work to the target's base branch, by the target's strategy |
| `record` | Writes the record, into the target's planning when the work was integrated, else into the run directory |

A node that fails for good goes to `review`. `record` is the workflow's
`finally`, so every run ends with a record, however it ends. A failed `setup`
or `preflight` stops the run there, before any client has cost anything.
`jig run --resume <id> --stop` ends a run that waits on a client or a person
the same way.

`jig run --resume <id> --recheck <node> --note <why>` judges a failed agent
node again, as a CI system re-runs a failed job: every one of its checks runs
once more on its workspace as it stands, with no new attempt, no client and no
spend. It is for a check that was wrong, or an environment that was, rather
than work that was. It is refused, saying why, unless the run is paused, the
node's last attempt failed a check rather than timing out or running out of
budget, and the workspace is as that attempt left it: each attempt's close
records the commit the workspace stands on, the files git shows as changed,
and a hash of those changes, and the recheck compares them. An attempt closed
before that was recorded is compared by the files its checks found changed,
and the record says so. When every check passes, the run goes on to the node's
`next` as though the attempt had passed; when one fails, the run stays where
it was. Either way the record keeps the recheck as its own entry, with who
asked, the note, the commit of jig it ran at, and what the checks said
before and now.

`jig run --resume <id> --retry <node> --note <why>` tries a failed agent node
again, from the question its failure led the run to, as a CI system re-runs
one failed job of a pipeline. It is for work that was cut short, such as a
client stopped by a command it was not allowed, rather than a check that was
wrong. It opens a new visit of the node, its first attempt numbered after the
node's last and given what that attempt failed on and the note, saying who
gave it, under every retry, visit
limit and ceiling a visit keeps, so it starts a client and may spend; with
`--launcher`, the client starts at once. The run then goes on from the node as
it would have. It is refused, saying why, unless the run waits on a person,
the node's last visit failed, and nothing but the node's own checks has passed
since, so the run has not gone on from its failure. The record keeps the retry
as the question's own entry, with who asked, the note, the commit of
jig it ran at, and the attempt it opened.

`--answer <option> --to <node>` sends the run back to a step the person
names, passed or failed, in place of the node the workflow names for the
answer, as a reviewer asks for one section of a change to be redone. The
answer must be the question's own send-back answer, one that leads back to
the question, such as `revise`; and the node an agent node a client works
that comes before the question and has run. Anything else is refused, saying
why, as is a run that waits on a client. The node opens a new visit numbered
after its last, with the note in its packet, and the run goes on from it
through every node after it, so every gate after it judges again. A node
earlier than the workflow's own may undo what later nodes built on; that is
the person's choice, and the record shows it. The question's entry keeps the
answer, the node, who asked and the note, and the report reads "revise to
document, answered by" the person. A policy never sends a run back.

A node whose earlier visits' plans were committed opens on the worktree as it
stands. Its packet lists those commits still on the branch, under "Already
committed", and says its plan commits only what it changes now, as new
commits after them. A plan with an empty `commits` list is accepted only with
a `nothing` reason on a clean worktree (see [The commit plan](#the-commit-plan));
without one it is refused.

### Clients

An agent node does not start an agent. Reaching one, the run writes the node's
packet and pauses, as it pauses at a `human` node, and any agent client that
can run a shell command and edit files works it. The client is started with one
prompt, the same for every client:

```text
Run this command, and do what it prints:

lune run <jig>/jig.luau work show <run>
```

The packet is plain Markdown for an agent to read: its role, its workspace,
the brief's sections, the notes on the files it may read, any Markdown guides
resolved from its role's `reads.pack` list, the handoff it was
given, the commands it may run, the checks its work will meet (supporting both
built-in gates and command-list gates: using a gate node's declared `claim`
when present, built-in claims exclusively for built-in gates, and a generic
exit-zero fallback naming the gate node for script gates without a declared
`claim`), where its commit plan or handoff goes, and the one command that
finishes the node. It
names no client and none of a client's tools. It is rendered from data the
run keeps in `packets/`, so `jig work show` prints the same bytes every time,
and the packet renders again from the run directory alone to the hash
`awaiting.json` holds.

`jig work done` closes the node: the system reads what the client left,
runs the node's checks, then the commit plan and the gates, records the
visit, and goes on through the graph. Then it prints what comes next: the
same node again with what to fix, when a check failed and retries remain; the
question a person must answer; how the run ended; or, for any other agent
node, that the client should stop, since a fresh client starts that one with
the prompt above. A handoff that breaks its schema is refused before anything
closes, naming the field, and the node stays open. `--note "<text>"` keeps
what the client says for whoever reviews the work; a packet's Commands section
documents this flag and the characters prohibited inside it (see
[Packet rules and versioning](#packet-rules-and-versioning)).

`jig work show` with no run named finds the run whose client works in the
directory it runs in, so an agent that has lost its context can ask again.
`jig work files <run> [<folder>]` lists the files the node's role may read,
by their paths in its workspace, under the folder when one is given, so a
client can look around with a command every launcher allows, rather than a
shell listing no allow list holds. It reads the workspace as it stands through
the rule the role's workspace was built by, so a file the role is forbidden is
never listed, even one its workspace holds for a command to run.
`jig work remove <run> <path>...` deletes files or folders in the
workspace of the attempt that is open, for a node that may change files. A
client's file tools can write but often cannot delete, and a hardened one runs
no command of its own choosing, so this is the one way to delete, and moving a
file is writing it where it goes and removing the old one. It refuses a path
that leaves the workspace, an absolute path, `.git`, and `.jig` or any entry
inside it; whether the role owns what it removed is the ownership
gate's to judge, as it is for a file the client edits.
`jig work resume <run>` continues a run that waits on a person
(`--answer <option>`) or whose process ended mid-way.

#### Embedded guides

Because agents work inside isolated workspaces where external pack directories
may be inaccessible, agent packets embed Markdown guides declared in a role's
`reads.pack` list directly in context rather than linking to pack files:

- **Layer resolution and wildcards:** Before creating a packet or launching a
  session, each entry in the role's `reads.pack` array (defaulting to an empty
  list, which embeds no guides) resolves across the active pack's layers,
  including project-local packs, with higher layers overriding lower ones for
  the same pack-relative location. Both literal pack-relative paths and
  wildcard patterns using `*` or `?` are supported. Matches inside a single
  wildcard sort lexicographically, and duplicate matches across entries or
  wildcards appear once in encounter order.
- **Existence checks and Markdown filtering:** Every literal entry in
  `reads.pack` must exist in at least one active pack layer, and every wildcard
  pattern must match at least one file across those layers. Any missing entry
  or unmatched wildcard fails node opening immediately—before any packet is
  written or session begins—naming the role, pack, and unresolved entry. Only
  resolved files whose names end with `.md` or `.markdown` (case-insensitive)
  are embedded; non-Markdown entries (such as structured metadata or role
  definition files) stay validated for existence but are excluded from
  rendering.
- **Rendering and normalization:** Each resolved Markdown guide is inserted
  whole with no character limit or truncation. During rendering, line breaks
  are converted from CRLF to LF and trailing blank lines are stripped. Embedded
  guides appear under a level-2 `Guides` heading placed between the task
  section and the handed-over section, with a level-3 heading per guide naming
  its pack-relative location followed by its complete normalized text. When
  zero Markdown files resolve, both the `Guides` section and the packet's
  `guides` field are omitted.
- **Clearance interaction:** Including a guide in a receiver role's packet does
  not cause `clearance` validation to reject a handoff that avoids repeating
  restricted terms from that guide.
- **Deferred work:** On-demand guide loading (fetching guides only as needed
  rather than upfront in full) and enforcing a maximum byte or token budget on
  embedded guides remain deferred, so large guides expand packet size
  proportionally.

#### Packet rules and versioning

Rendered agent work packets surface two enforcement rules directly in client-agnostic,
natural English so agents see what validation requires without reading regular-expression
syntax. Underlying enforcement limits remain unchanged (`launch.ANYTHING` keeps the same
prohibited character set and `clearance.RUN` remains 8 words). Each formatting helper
lives on the module that owns its source constant, keeping packet wording derived from
the active rule values rather than hardcoded copies:

- **Finishing command `--note` characters (Commands section):** The finishing command
  entry documents the optional `--note` flag and lists every character prohibited inside
  that note in plain English, computed from `launch.ANYTHING` by `launch.forbids`.
  `launch.forbids` parses negated bracketed character classes; inputs lacking that
  leading syntax return an empty list, omitting the prohibited-character clause while
  keeping the optional `--note` description. Matching pairs for parentheses, braces,
  angle brackets, square brackets, and line breaks are grouped under one unified name
  only when both characters of the pair appear in the class, while a lone member gets
  its individual name. Common punctuation symbols and escaped tab, newline, and carriage
  return characters map to built-in English labels, and any unmapped character renders
  inside double quotes. `launch.forbids` treats hyphens and non-whitespace escapes as
  literal characters rather than regex ranges or shorthand classes, so introducing
  ranges or shorthand escapes into `launch.ANYTHING` later would require parser updates.
- **Clearance verbatim-copy guidance (Handoff section):** Packets for handoff nodes
  guarded by the `clearance` check instruct the agent not to repeat a consecutive
  sequence of `clearance.RUN` words (currently 8) from material hidden from the
  downstream recipient, generated by `clearance.copyRule`. `clearance.copyRule` uses
  singular wording for a count of 1 and plural wording for any other count, and names
  example hidden inputs generically rather than deriving input names from each node's
  context. Non-handoff nodes and unchecked handoff nodes omit this guidance. When a
  packet opens, check membership is resolved by matching each configured check's runner
  name against `clearance`, persisting `false` explicitly when absent so patched or
  overridden workflows that replace a clearance check suppress the rule cleanly; during
  fallback rendering, membership is checked by check identifier and claim text.

Packet format version `nodes.PACKET` is `6` (incremented from `4` to `5` for
`noteForbids` and `handoff.clearance`, and from `5` to `6` for embedded guide
support). Newly opened packets record `noteForbids` (the active
`launch.ANYTHING` pattern), `handoff.clearance` on handoff nodes
(`clearance.RUN` when guarded by `clearance`, or `false` when unchecked), and
an optional `guides` array of guide records when Markdown guides resolve from
`reads.pack` (omitted when zero Markdown guides resolve). `nodes.render`
preserves exact replay fidelity for historical packet records: stored version 1
through 4 packets omit both rules unless `noteForbids` or `handoff.clearance`
is explicitly present on the packet object, while version 5, version 6, and
unversioned packets fall back to current defaults when those fields are absent
(`launch.ANYTHING` for `noteForbids`, and `clearance.RUN` for
`handoff.clearance` unless checks are listed without `clearance`).

| Interface | Type / Signature | Default and behavior |
| :--- | :--- | :--- |
| `launch.forbids` | `(pattern?: string) -> string[]` | Defaults to `launch.ANYTHING` when `pattern` is omitted; converts a negated bracketed character class into readable English labels |
| `clearance.copyRule` | `(run?: number) -> string` | Defaults to `clearance.RUN` (`8`) when `run` is omitted; emits singular wording for `1` and plural wording for any other count |
| `nodes.PACKET` | `number` | Current packet format version (`6`) |
| `nodes.render` | `(packet: Packet) -> string` | Packet is required; renders packet data to Markdown using version-gated fallback defaults |
| `Packet.noteForbids` | optional `string` | Set to `launch.ANYTHING` on opened packets and as fallback on version 5+ and unversioned packets; omitted on versions 1 through 4 unless explicitly set |
| `Packet.handoff.clearance` | optional `number` or `false` | Set to `clearance.RUN` when a clearance check applies and `false` when absent; version 5+ and unversioned packets default to `clearance.RUN` unless checks are listed without `clearance` |
| `Packet.guides` | optional array of guide records | Optional array stored in packet data when Markdown guides resolve from `reads.pack`, each record carrying a pack-relative location string and a text string; omitted when zero Markdown guides resolve |

#### What holds whatever the client does

Nothing depends on a client following its packet:

- **Writes** are judged after the client is done, by the `ownership` gate on
  every file changed since the base, and committed only by the system, from
  the commit plan. A commit the client makes itself is undone when its node
  closes, and what it changed is kept for the gates and the plan.
- **Reads**: a role that may not read part of the target works in a workspace
  outside any repository that holds only what it may read. Per-run temporary
  folders (silos, handoff workspaces, and commit message files) live under a
  `jig` directory in system temporary storage. When its node closes, only the
  files it owns are copied back into the worktree, with its commit plan;
  anything else it changed is named and left behind, and the attempt fails.
- **Closing**: a client that exits without `jig work done` is closed by
  whoever launched it, so the checks judge its work either way.

What this does not hold: a workspace keeps a client from finding what is not
in it, not from opening a path elsewhere on the machine, which only an
operating system's sandbox can refuse. The `paths` gate audits the paths a
client's tool calls named, so it audits only a client whose launcher configures
a `reader` to parse its output, and says so when it audited nothing.

#### Launchers

A launcher starts one client in a node's workspace. It is data declared in a
pack's `launchers` map. Supported agent clients ship as standalone client packs
(`antigravity`, `claude-code`, `codex`, and `gemini`) that each declare a
launcher matching their pack identifier, while `base` declares no launchers.
Because launch flags and stream formats change on each client's own release
schedule rather than jig's, keeping each client in a self-contained pack
decouples client maintenance from `base`.

Client pack discovery searches the workspace `packs/` directory and jig's
built-in `packs/` directory, recognizing a pack as a client pack only when its
manifest declares a launcher matching its directory name. Installing or loading
client packs from arbitrary locations outside those two directories is not
built yet.

When `--launcher <id>` resolves a launcher, jig checks the brief target's
composed pack (including the personal layer) first, checks the personal layer
directly when a run has no brief, and falls back to the matching standalone
client pack, preferring workspace packs over built-in packs. That order lets a
project pack or personal layer override a client's command or reader without
editing built-in client packs, while every bundled client pack stays selectable
by default, including in runs with no brief.

Every visible client pack also contributes to cross-client safety checks.
Deterministic workflow steps refuse executables from every client pack launcher
(gathered by `harness.programs`), and
upward instruction checks aggregate instruction files across all client packs.

```json
{
  "id": "claude-code",
  "command": ["claude", "-p", "{prompt}", ["--max-turns", "{turns}"], "--allowedTools", "Edit", "Write", "{allow}"],
  "allow": ["Bash({command})", "PowerShell({command})"],
  "hardening": ["--restricted", "--strict-mcp-config", "--disable-slash-commands"],
  "spend": true,
  "reader": ["lune", "run", "{pack}/reader.luau"]
}
```

| Field | Holds |
| :--- | :--- |
| `command` | The program and its arguments. `{prompt}`, `{workspace}`, `{run}` (the run directory), `{model}` (the model the client is asked for, below), `{usd}`, `{turns}` and `{seconds}` (the node's budget and wall time) are filled in; a word that is `{allow}` alone becomes one word per command the packet allows in each form `allow` lists, such as one rule per shell the client may run it in, and `{allowJson}` in a word is the same list as a JSON array. A list of words is left out whole when a placeholder in it has no value |
| `hardening` | Arguments after the command that only narrow what the client can reach. A client works without them, and `jig run --bare` leaves them off |
| `unhardened` | Arguments in the hardening's place when it is left off, for a client whose hardening is also what lets it work without asking |
| `matches` | How the client matches a command against an allowed one: `glob`, the default, where `*` matches anything and each allowed command is given as written, with every path it names in double quotes, and in single quotes, or `regex`, where each allowed command fills `{command}` as a regular expression: its text literal, each path it names (a word with a slash) bare or in single or double quotes, its other double quotes optional, and each `*` any run of characters but those that end a command, chain another or substitute one, such as `;`, `|`, `&` and `$(` |
| `slashes` | `either` for a client that may rewrite a path's separators, so each `/` in an allowed command stands for `\` too |
| `spend` | Whether the client reports what it spent. Dollars count toward a budget only when it does |
| `reader` | Optional non-empty array of non-empty strings specifying the stream reader executable and arguments that parse client output for spend, turns, tool calls, and MCP servers. `{pack}` expands to the declaring pack directory, and a leading `lune` under a Lune host runtime substitutes the active Lune executable path. Omitting `reader` leaves client output unparsed |
| `stdin` | What the client reads on its standard input, a template like `command`'s words |
| `upward`, `config` | What the client reads as instructions from its directory and every one above, and its own configuration folder. Upward instruction checks aggregate these entries across all client packs, so a worktree or workspace with any client's instruction file above it is refused |

`jig run --launcher <id>` starts a client for each agent node the run reaches
and waits for it. A client still running when the node's wall time runs out
is stopped, its session recorded as timed out, and the node stays open, so
`jig run --resume <id> --launcher <id>` or `jig work resume` continues from it.
A node's wall time is its budget's `seconds`, else a minute a turn and two at
least, else an hour. A client a launcher hands that time through `{seconds}`
is given 30 seconds more to stop itself at it, and one that does is timed out
all the same. The record names each client a launcher started: the launcher,
the MCP servers it had, what it spent, its turns, how it ended, and the tools
it said it had when it started.

A client whose output ends in an error before it took a turn, as its stream
reader tells from the client's result, never worked, so nothing it left is
judged: its session is recorded with the client's message, no check runs and
no next attempt opens, and the node waits on the same attempt, as after a
timeout, for `jig run --resume <id> --launcher <id>`. A client that errs after
taking turns is judged on what it left.

A run's `model` input names a model of the client the run was started with,
so it goes to that launcher's `{model}` alone. A resume with another launcher
asks its client for none, so the client uses its default, unless the resume
gives one with `--input model=<name>`; no client's name for a model is guessed
from another's. The record says which model each session asked for, and why.
On Lute, which cannot spawn streaming subprocesses or stop a child process it
starts, `jig run --launcher` and external stream readers are refused;
`jig work` works on both runtimes.

The `gemini` launcher runs Gemini CLI headless with `--approval-mode yolo`,
which runs every tool call without asking. That is how it works unattended,
not what confines it: the gates are the boundary. Its hardening loads no
extension (`-e none`) and allows only an MCP server name no server has. It
leaves out Gemini CLI's `--sandbox`, a container that holds neither this
repository's `jig` nor the run directory, so a client inside it could not
finish its node.

The `antigravity` launcher runs Antigravity CLI headless. Its hardening is an
allow list: in `accept-edits` mode the client edits its workspace without
asking and asks before every command, and headless mode refuses a question it
cannot put to anyone, so only the commands the node allows run. Each is
matched whole as a regular expression, with either slash in a path, since the
client rewrites a path for Windows, each path bare or quoted, as the client
may quote one, and with each `*` unable to take a `;`,
`|`, `&` or `$(`: a rule of `.*` lets a chained command through, which this
does not. A command outside them, alone or chained to an allowed one, ends the
client's turn, and the node's checks judge what it left.

Without the hardening it runs with `--dangerously-skip-permissions`, which
approves everything and under which no permission rule holds: that is how it
works unattended, not what confines it. Neither switches off its web search,
subagents, scheduling, messaging or workflows, nor keeps it from reading
outside its workspace; the gates are the boundary. Its terminal sandbox is
left out: on Windows it keeps PowerShell and `jig` from starting, and still
lets a command write outside the workspace. It reads `AGENTS.md`, `GEMINI.md`,
`.agents/` and `.agent/` from every folder up to the repository's root, and
`~/.gemini/GEMINI.md` wherever it runs.

#### Stream readers

A pack supplies a stream parser through `launcher.reader` without registering
code in jig's core harness. Expanding `{pack}` to the declaring pack directory
lets any pack bundle its reader beside its launcher manifest, and substituting
the active Lune executable when a command starts with `lune` under a Lune host
runtime keeps bundled Luau readers portable across installations.

For a launcher that declares `reader`, each session spawns one isolated
long-lived reader subprocess running in lock-step over standard input and
standard output. Keeping one subprocess per session preserves stateful tracking
across lines (such as Antigravity tool calls and Gemini turn counts) while
isolating sessions from one another. Every line the client prints to standard
output is written to the reader's standard input, and the reader must answer
with exactly one standard output line containing a JSON array of normalized
event objects (an empty array when no events apply). At session end, jig closes
the reader's standard input so it can shut down cleanly.

Both answering an input line and shutting down after standard input closes are
bounded by a per-line timeout defaulting to 10 seconds before forced
termination, stopping stalled or broken readers from hanging a run. If a reader
cannot start, exits early, outputs malformed or non-array data, or misses the
per-line timeout, jig aborts the session with a message naming that reader,
records the unsuccessful session, and leaves the workflow node open so work can
continue once the problem is resolved. External stream readers require a
runtime capable of spawning subprocesses, so runtimes lacking process spawn
support (such as Lute) cannot launch reader processes.

Among the bundled client packs, `antigravity`, `claude-code`, and `gemini` ship
with stream readers targeting Antigravity CLI 1.5, Claude Code stream-JSON, and
Gemini CLI 0.36 respectively, while `codex` omits `reader` and leaves output
unparsed. Upstream client format revisions require updating the corresponding
client pack's reader. Antigravity and Gemini stream outputs omit monetary spend
and MCP server listings (so their records note those values as unreported), and
Antigravity streams do not emit tool calls executed inside nested subagents.

Every agent node reaches its client through a launcher and that client pack's
reader; an agent implementation registered as a plain function is refused.

| Interface | Signature / Contract | Default and behavior |
| :--- | :--- | :--- |
| `launcher.reader` | Optional array of one or more non-empty strings specifying the reader executable and arguments | Omitted by default (client output stays unparsed); `{pack}` expands to the declaring pack directory, and a leading `lune` substitutes the active Lune executable under Lune |
| Client packs | Standalone packs (`antigravity`, `claude-code`, `codex`, `gemini`), each declaring a launcher matching its pack identifier | Discovered from the workspace `packs/` directory and jig's built-in `packs/` directory; `antigravity`, `claude-code`, and `gemini` include stream readers while `codex` leaves output unparsed |
| `--launcher` | CLI option selecting a launcher identifier | No default (must be supplied to launch a client session); resolves from the brief target's composed pack and personal layer first, checks the personal layer directly when no brief exists, and falls back to the matching client pack (workspace packs before built-in packs) |
| Reader subprocess protocol | Lock-step line exchange over stdin and stdout: one client stdout line in, one stdout line with a JSON array of event objects out; closing stdin ends the reader | 10-second per-line response and shutdown timeout; start failures, early exits, non-array or malformed output, and timeouts abort the session naming the reader, record the failure, and keep the node open |
| `launch.Options.readerTimeout` | Optional positive number of seconds allowed for a reader subprocess to answer each line during a driven session | Defaults to 10 seconds |
| `harness.openReader` | Starts a stream reader subprocess from a command array and optional settings (`name`, `timeout`, `cwd`, `env`), returning a reader handle (`read`, `close`) or an error reason | `timeout` defaults to 10 seconds (`harness.READER_TIMEOUT`); `name` defaults to the joined command |
| `harness.programs` | Returns lowercased executable basenames (without Windows suffix) gathered from every client pack launcher, optionally for a custom packs directory | Uses the built-in `packs/` directory and caches the resulting set |

### Integration

A target declares how accepted work reaches its base branch in `integrate`:

| Strategy | Does |
| :--- | :--- |
| `branch` | The default. Leaves the run's branch as it is and says which command merges it; nothing of the target moves |
| `fast-forward` | Moves the base branch to the run's head as a fast-forward, only when no worktree that has the base checked out, the main checkout included, holds a change to a tracked file. Otherwise it leaves the branch, as `branch` does, and the record says why |
| `pull-request` | Declared, and refused at the run's first node: publishing is an outward action, behind a `human` node, and for the project's owner to allow |

### The commit plan

A client never commits. Inside a run worktree or agent workspace, internal
per-run state lives under `.jig/local/run/` (holding the commit plan
`commits.json`, completion marker, outgoing handoff, and incoming `handoffs/`
folder). Everything
under `.jig/` is git-ignored and skipped by status fingerprints, commits,
gates, silo sync, and `jig work remove`. A project's primary checkout may also
hold `.jig/jig.json` and a project-local pack under `.jig/`; run-time `.jig/`
folders inside worktrees and workspaces have no `jig.json` and are skipped
during upward target discovery, and because git-ignored `.jig/` folders are
absent from worktrees, target discovery never walks upward from a worktree and
reuses the target location captured at brief intake.

When its work is done, a client writes `.jig/local/run/commits.json` in its
workspace, where its packet says:

```json
{ "commits": [{ "message": "feat: say hello to the world", "files": ["src/hello.txt"] }] }
```

When a session has nothing to commit, it writes an empty `commits` list with a
`nothing` field stating why:

```json
{ "commits": [], "nothing": "The existing documentation already covers this change." }
```

It must give a reason, which the run record shows, and it is refused if
anything in the worktree changed. In the deterministic `commit` step, an empty
nothing-to-commit plan fails whenever the run branch has zero commits ahead of
its base (even if the working tree is clean), and succeeds only when at least
one earlier commit is already present on the run branch and no uncommitted
modifications or untracked items remain outside `.jig/`, preserving runs with
no documentation edits.

When the brief raises flags, the client given the brief answers every one in
its plan. The plan says `"version": 2` and holds an `answers` list, one answer
to each flag by its number, as the packet lists them:

```json
{
  "version": 2,
  "commits": [{ "message": "feat: say hello to the world", "files": ["src/hello.txt"] }],
  "answers": [
    { "flag": 1, "found": "Only the guide repeats the greeting.", "evidence": "grep -rn hello docs/ printed docs/guide.md:3" }
  ]
}
```

`found` says what the work found, and `evidence` how: a path and line, a
command and its output, or "none found" and the search that showed it. A flag
asks for work, not a promise of it: an answer that says something still needs
to be done defers the flag, and the record shows it as written. The `plan`
gate verifies file coverage (ignoring files inside `.jig/` and accepting an
empty commit list only with a non-empty `nothing` reason against a clean
worktree) and refuses a plan that leaves a flag unanswered, naming the flag,
and gives the client another attempt. It leaves commit message policy
enforcement to the `commit` node and `commit-rules` check, and its passing
summary reports commit count, single-commit file coverage, and answered flag
count without claiming that planned messages satisfy commit policy. Brief
flag answers shown in run records are captured from the commit plan when a
write-profile agent session closes on a brief-driven node rather than from
structured metadata returned by the `plan` check script. A plan with no
`version` is version 1, which answers nothing; it passes where no flag asks
for an answer, and the `commit` node reads either version.

The deterministic `commit` step checks the whole plan before it commits
anything: every message against the target's commit policy, every changed file
in exactly one commit, and no file named that did not change. Then it makes
each commit, in order, from its own files. Immediately after running—whether it
committed planned files or accepted an empty nothing-to-commit plan—it deletes
the spent plan and verifies that at least one commit exists ahead of the base
on the run branch and that no modified or untracked files remain outside
`.jig/` (uncommitted or untracked files inside `.jig/` are ignored). Failing
either post-commit check fails the commit step with a failure summary and
details of any remaining changes.

The policy is composed from the layers of the target's pack, as
[Packs and layers](#packs-and-layers) says, and the `commit` step, the
`commit-rules` gate script, and `jig commits check` judge messages with the
same pure evaluator so all agree on every commit range.

What an attempt changes stays when it fails, for the next attempt of the node
to build on, and that attempt's packet says so. Under "What earlier attempts
left" it lists each file the worktree holds uncommitted that an earlier
attempt of the node changed, with the attempt that left it, and says they are
the attempt's to keep, revise or undo, and that its plan commits whatever it
leaves changed. A refused attempt in a workspace of its own leaves only the
files its role owns. What another node committed, or left before the node's
attempts began, is not listed, nor is a file the role may not read. Each
packet's data holds a hash of every uncommitted file as the attempt opened,
which is how the next attempt tells what this one left; an attempt after a
packet from before those hashes says only that an earlier attempt left each
file.

A packet's "Committing" section is rendered from that composed policy, so a
client is told what will judge its plan, not a fixed sentence: whose layers
the policy comes from, each rule in plain words with the reason it gives, and
a message built from the policy that keeps every rule. It also explains the
nothing-to-commit option. A policy where each `feat` names its scope says so,
and one that asks for no scope never mentions scopes; a person's layer that
limits a commit body to six lines puts that limit in every packet while it is
set. A rule whose check has no plain words is listed by its id and its
message. A forbidden pattern is stated by the `detail` the policy gives it,
since a packet names no client and some patterns name one.

### The gates

| Gate | Fails when |
| :--- | :--- |
| `commands` | Runs the brief's `Done when` commands first in the role's workspace (mandatory even when the target defines standing `checks` or `seats`; a brief with no `Done when` commands fails immediately): directly in the worktree for unrestricted roles and runs without a role, or inside a temporary silo of permitted files for a restricted role, deleting that silo immediately after `Done when` commands finish. Then runs all applicable target standing `checks` against the complete worktree with worktree environment variables applied, followed by every check declared by packs seated in the target's `seats` map in alphabetical seat-key order using the same worktree directory and environment. A target check with `paths` globs runs only when the attempt modified a matching file and is skipped otherwise; checks without `paths` always run. Every applicable target check runs to completion, passes strictly on exit code `0` (baseline-relative modes like `no-worse` and `fail-to-pass` are unsupported), and captures at most the trailing 40 lines of combined stdout and stderr on failure. Seated pack checks resolve from the bundled `packs/` catalog without personal user layers, reject missing packs or identifier and version mismatches naming both versions, and run unconditionally, reading their `settings` from a JSON file written beside the run snapshot outside the worktree (see [Seated packs](#seated-packs)). Fails when any `Done when` command fails, any applicable target check exits non-zero, or any seated check exits non-zero or fails to start, blocking commits and routing the sprint to `review` with failing check and seat identifiers named in summary and feedback. Gate summaries tally brief commands, target checks, and seated checks separately (omitting seated totals when none run); for siloed roles, summaries label `Done when` outcomes with the silo and target and seated check outcomes with the worktree, separating failed clauses with semicolons, while unrestricted roles and runs without a role omit location labels. Gate details record `workspace` (`"silo"` or `"worktree"`) for `Done when` commands, `checksWorkspace` (`"worktree"`) for target and seated checks, a `checks` array for target checks, and a `seated` array for seated checks (each empty when none run) |
| `ownership` | A file changed since the base is outside what the role owns |
| `commit-rules` | Runs as an external command-list gate script in `workflows/sprint.json` (accepting one version-1 snapshot argument; exiting `0` when every non-merge commit since `base` satisfies the composed commit policy, `1` with summary and findings on stdout when violated, or `2` with stderr diagnostics on execution failure). Shares one pure commit convention evaluator with `jig commits check` and the `commit` step so all agree on every commit range, naming each broken rule |
| `paths` | A tool call a client reported reached a path outside its worktree or workspace, refused or not. A file tool's path outside always does. A shell's word outside does when a redirect writes to it, when it names a file or folder that exists, when it names a new one in a folder that exists, when a wildcard in it reaches into a folder that exists, or when the gate cannot resolve it; a null device (`/dev/null`, `NUL`) never does, nor does a word, such as a search pattern, that names nothing in no folder that exists |
| `clearance` | Runs as an external command-list gate script in `workflows/sprint.json` (accepting one version-1 snapshot argument; exiting `0` when clean, `1` with summary and findings on stdout when violated, or `2` with stderr diagnostics on execution failure). Inspects the judged attempt's pending handoff before falling back to a previously accepted handoff, and treats every tracked file outside the receiver's readable scope as a restricted source whenever no sender input manifest (`seen`) was captured. Fails when a handoff carries a path or term its receiver is forbidden, or 8 words in a row copied from anything its sender saw that the receiver may not read: the brief, each file's part of the diff, a transcript or a file, as its sender's recorded `inputs` say. Including a guide in a receiver role's packet does not cause clearance validation to reject a handoff that avoids repeating restricted terms from that guide |
| `comments` | Runs as an external command-list gate script in `workflows/sprint.json` (accepting one version-1 snapshot argument; exiting `0` when clean, `1` with findings per stdout line on violations, or `2` if snapshot inputs are invalid or `git` fails). Fails when a newly added comment line in a supported language (Rust or Luau) relative to `base` names a milestone, sprint, step or ADR, or matches the commit policy's `planning-references` rule; or when an added implementation comment sits in a block longer than the composed pack's comment policy allows (with no length cap when the composed pack omits an `implementation-lines` rule). Doc comments (`///`, `//!`, `/** */` and `/*! */` in Rust, `---` in Luau) are API documentation, and a file's opening comment block, before any code, is its module documentation; neither has a length limit. Pre-existing comments and `.jig/` are left untouched |
| `plan`, `document-plan` | Runs as an external command-list gate script in `workflows/sprint.json` (accepting one version-1 snapshot argument; exiting `0` when file coverage and flag answers pass, `1` with summary and findings on stdout when refused, or `2` with stderr diagnostics on execution failure). Ignores `.jig/`, accepts an empty commit list only with a non-empty `nothing` reason against a clean worktree, checks that every changed file belongs to exactly one commit and every brief flag is answered, and leaves commit message policy enforcement to the `commit` step and `commit-rules` check. Passing summaries report commit count, single-commit file coverage, and answered flag count without claiming that planned messages satisfy commit policy |

Four checks—`comments`, `plan` (invoked by `plan` and `document-plan`),
`commit-rules`, and `clearance`—run as standalone external scripts in
`workflows/sprint.json` with explicit `claim` strings, backed by shared
libraries (whose shared commit convention logic stays pure, with no direct
runtime-helper or harness dependencies). The built-in gate registry (`NAMES`)
and its frozen claims table (`CLAIMS`, shared with planning records) hold
three built-in gates: `commands`, `ownership`, and `paths`, keeping
boundary and execution enforcement inside the engine. Whether the branch
holds a commit and the worktree is clean is checked by the `commit` step
itself. The framework hosts four reusable
guardrail plugs directly, and the `jig` pack registers them as
post-implementation gates in its sprint workflow override (see
[Guardrail plugs](#guardrail-plugs)).

### The record

A record is a view of the run, as a trace is. The `record` node builds
`record.json` in the run directory from the run's files alone: the brief, the
inputs and pins, every visit, each gate's last result, the agent's claims
beside those results (sentences of its final answer found by keyword), the
handoffs, each setup step and preflight command with its result,
each of the brief's flags with the answer captured from the commit plan when
the write-profile agent session closed on a brief-driven node, and every answer
to a `human` node with the note given with it.
Then it renders the record through the template the target names in `record`,
`record` when it names none, and writes it into the target's planning.

The base pack's template shows the outcome, the inputs, the work and its
commits, the checks, each flag with its answer beneath it or marked
unanswered, the claims, the steps, the setup and the preflight, the decisions
and the brief verbatim. A template is Mustache: `{{name}}`, made safe inside a Markdown
table; `{{{name}}}`, as it is; and `{{#name}}`, `{{^name}}` and `{{/name}}`
sections. A pack's own template of the same name wins over base's.

The date a record shows is pinned into `run.json` before it is built, so
`record.json` builds again from the run directory, and the record renders
again from `record.json`, byte for byte.

Gate descriptions in planning records use a gate node's declared `claim` when
present, and otherwise look up `record.CLAIMS`—the frozen `CLAIMS` table owned
by the built-in gates module (`src/gates/`)—exclusively for the three built-in
gates (`commands`, `ownership`, and `paths`). Command-list gates never
inherit built-in claims by node identifier;
when `claim` is omitted, they receive a generic exit-zero fallback naming the
gate node.

## Guardrail plugs

Four repository guardrails are reusable, settings-driven plugs: **import
layering** (`layers`), **framework neutrality** (`neutrality`), **published
schema conventions** (`schema-conventions`), and **role ownership coverage**
(`ownership-coverage`). Every plug is framework-neutral and contains no
project-specific names, folder layouts, or baselines; all repository-specific
configuration lives in project JSON settings so any repository can adopt the
same guardrails while the plugs themselves pass neutrality checks.

### Common invocation, settings, and exit codes

Each plug accepts an optional target directory, a version-1 workflow snapshot
file, or no arguments to inspect the current working directory, together with
an optional settings JSON file:

- **Snapshot input:** Must be a valid JSON object at version `1` containing a
  non-empty worktree path.
- **Settings resolution:** Relative settings paths always resolve inside the
  inspected repository or snapshot worktree and never fall back to the
  framework installation root. Absolute settings paths are accepted.
- **No-settings behavior:** When invoked without a settings file, every plug
  skips repository-specific validation, exits `0`, and states in its first
  output line that no settings were provided and no repository-specific checks
  ran.
- **Exit codes and output:**
  - `0` when passing (or skipped with a no-settings notice).
  - `1` when violations occur, printing a summary line first followed by
    individual findings.
  - `2` on invalid input or configuration (invalid snapshots, missing settings
    files, malformed JSON, or invalid setting types).

### The four plugs

| Plug | Settings and flags | Defaults and behavior |
| :--- | :--- | :--- |
| `layers` | Optional settings JSON with `skip` (directory names), `extensions` (file extensions), and `rules` (`files` globs, optional `exclude`, `forbidAliases`, `forbidReach`, `exceptReach`, `allowReach`, `id`, and `reason`) | Defaults to checking the current directory with zero rules and exiting `0` (noting in its first output line that no settings were provided). In settings, `skip` defaults to Git metadata, `extensions` default to Luau and Lua, `rules` defaults to empty, and omitted rule `id` values get a numbered fallback; configuring zero rules in a settings file also causes `layers` to exit `0` without running checks. Inspects imports through the shared specifier parser rather than raw line matching, so forbidden alias findings catch both bare aliases and subpaths while omitting source line numbers. Under jig's layering settings, the local workspace state folder (`.jig`) is skipped alongside version-control, scratch, and runs folders |
| `neutrality` | Optional settings JSON with `groups` (or flat single-group `names`, `scope`, `exclude`, `allowed`, `allowedFor`), `strip` words, `commentPrefixes`, `exampleMarks`, fallback `against` ref, and `baseline` counts, plus optional `--against <ref>` Git-reference flag | Defaults to checking the current directory with empty rules and exiting `0` (empty lists and baseline, double-dash `--` comments, example phrases `e.g.`, `for example`, and `such as`, and no `against` ref). Scans tracked files, untracked non-ignored files, and snapshot-listed changes in Git repositories (or walks directories outside Git), skipping Git metadata, local runtime folders, and the active settings file when its resolved location lies inside the scanned repository root. Normalizes Windows carriage-return line endings before scanning, strips configured standalone self-names first, matches configured words as case-insensitive whole words bounded around alphanumeric and underscore characters, and ignores comment lines carrying configured example phrases unless disabled for a group. Baseline counts must be non-negative integers; violations occur when matches exceed the baseline, when stale baseline counts exceed actual matches, or when the baseline increases relative to the comparison Git reference. Resolves the comparison Git reference in order: CLI `--against` flag first, snapshot base commit second, and the settings `against` field last. Evaluates baseline growth against that Git reference only when the settings path is relative; if an absolute settings path is supplied or the reference commit lacks a valid baseline, growth checking is skipped silently. |
| `schema-conventions` | Optional settings JSON with `dir` naming the published schema folder to validate against published schema conventions and its glossary | Defaults to checking the current directory with no schema folder (exiting `0` with a no-settings notice); omitting or emptying `dir` in settings also skips checks. Treats a missing configured schema directory as a rule violation (exit `1`) rather than a configuration error (`2`) |
| `ownership-coverage` | Optional settings JSON with `pack` (pack folder path) and optional `target` identifier | Defaults to checking the current directory with no pack configured (exiting `0` with a no-settings notice); omitting or emptying `pack` in settings skips validation and exits `0`. Loads packs without person-layer composition, exits `1` if pack loading fails, and defaults `target` to the loaded pack identifier when omitted. Inspects git-tracked files and, when given a version-1 snapshot containing pending worktree changes, adds newly created untracked files and removes missing deleted files before verifying that every file belongs to a single role |

### Neutrality groups and repository settings

Different categories of terms need different repository scopes, path
exemptions, and baseline rules. Neutrality settings accept a `groups` array so
one settings file can isolate project names, client names, and toolchain names
under separate rules. Flat single-list settings stay supported and evaluate as
a single group derived from top-level `names`, `scope`, `exclude`, `allowed`,
and `allowedFor`.

| Field | Default | Rules |
| :--- | :--- | :--- |
| `groups` | Single group from top-level `names`, `scope`, `exclude`, `allowed`, and `allowedFor` | Optional array of group objects, each holding `id`, `names`, and optional `scope`, `exclude`, `allowed`, `allowedFor`, `strip`, `commentPrefixes`, and `exampleMarks` |
| `group.scope` | All candidate files | Optional list of file, directory, or glob patterns restricting scanned locations |
| `group.exclude` | Empty list | Optional list of file, directory, or glob patterns omitted from scanning |
| `group.allowed` | Empty list | Optional list of location or glob patterns permitting matched words, expanding `{name}` to the matched word |
| `group.allowedFor` | Empty map | Optional map from word (case-insensitive) to a list of location or glob patterns permitting that word, supporting `{name}` |
| `group.exampleMarks` | Inherits top-level `exampleMarks`, falling back to built-in example markers | Optional list of phrases exempting comment lines as examples; an empty list disables comment exemptions for the group |

Matching is case-insensitive and bounded to whole words around alphanumeric and
underscore characters, so substrings inside unrelated identifiers do not
trigger false matches. The `allowedFor` map complements generic `{name}`
allowances for cases where a client alias, executable name, or cross-brand
internal folder legitimately lives inside an owning client pack whose directory
name differs from the matched word. Because the active neutrality settings file
enumerates forbidden words, the scanner excludes it automatically whenever its
resolved location lies inside the scanned repository root.

Jig's own neutrality settings define three groups:

- **`projects` and `clients`:** Scan the repository outside `README.md` and
  `docs/`, set `exampleMarks` to an empty list so forbidden names cannot appear
  even in example comments, and require an empty baseline. The `clients` group
  permits each client's names and aliases only inside its owning client pack.
- **`toolchains`:** Scans `src/`, plugs, `workflows/`, `schemas/`, and
  `packs/base/` with a shrinking baseline.

### Shared neutrality module, wrappers, and sprint override

Core neutrality scanning, counting, comparison, baseline validation, pruning,
and encoding live in a shared pure convention module isolated from runtime I/O
and harness code, reused across the `neutrality` plug, wrapper helpers, and
tests. It exports defaults `DEFAULT_COMMENT_PREFIXES` (covering `--` comments)
and `DEFAULT_EXAMPLE_MARKS` (covering `e.g.`, `for example`, and `such as`),
types `File`, `Hit`, `Counts`, `Config`, and `Group`, baseline helpers `count`,
`compare`, `prune`, `validateBaseline` (treating `nil` as empty), and
`encodeBaseline`, and the group and scanning interfaces below:

| Interface | Signature | Behavior |
| :--- | :--- | :--- |
| `neutrality.matchesPath` | `(pattern: string, path: string) -> boolean` | Tests whether a file path matches a single file, directory, or glob pattern |
| `neutrality.matchesAny` | `(patterns: optional list of strings, path: string) -> boolean` | Tests whether a file path matches any pattern in the list |
| `neutrality.groups` | `(config: Config) -> list of Group` | Resolves configured `groups` or wraps flat top-level settings as one group |
| `neutrality.inScope` | `(group: Group, path: string) -> boolean` | Checks whether a candidate file path falls within a group's `scope` and outside its `exclude` list |
| `neutrality.scan` | `(files: list of File, config: Config) -> list of Hit` | Scans candidate files across all resolved groups and returns every unpermitted whole-word hit |
| `neutrality.encodeSettings` | `(settings: table, baseline: Counts) -> string` | Serializes a neutrality settings table and baseline counts into deterministic JSON |

- **Entry wrapper scripts:** `scripts/check-imports` and
  `scripts/check-neutrality` are thin wrappers delegating to the `layers` and
  `neutrality` plugs:
  - `scripts/check-imports` accepts an optional target repository directory
    (defaulting to the current working directory) and invokes the `layers` plug
    with local jig layer settings inside the inspected directory when present,
    falling back to the framework installation's bundled settings otherwise.
  - `scripts/check-neutrality` accepts an optional target repository directory
    (defaulting to the current working directory), an optional `--against` Git
    reference (defaulting to `main`), and an optional `--prune` flag (disabled
    by default), preferring local jig neutrality settings inside the inspected
    directory when present and falling back to the framework installation's
    bundled settings otherwise. Baseline pruning via `--prune` runs on the
    wrapper rather than directly on the `neutrality` plug, rewriting the full
    neutrality settings JSON with deterministic formatting via
    `neutrality.encodeSettings` before delegating to the plug. Its helper reads
    configured names and scopes lazily from jig's neutrality settings, and its
    baseline decoder accepts either a full settings object or a bare count map
    with integer validation.
- **Jig sprint workflow override:** Registered in the `jig` pack manifest to
  extend `sprint`, appending `layers`, `neutrality`, `schema-conventions`, and
  `ownership-coverage` gate nodes to `implement` checks with verification
  claims and `review` routing on failure. The override is active whenever
  running sprints under the `jig` pack and absent from the base `sprint`
  workflow.

### Limitations and deferred plug work

- The four guardrail plugs stay hosted in the framework and wired through
  `jig`'s sprint workflow override until reusable packs wrapping them for
  target seating are built.
- Static type analysis (`scripts/analyze`) stays a project-level target check
  rather than turning into a reusable plug, since different repositories rely
  on different type checkers.
- Baseline pruning is not exposed on the `neutrality` plug itself and remains
  accessible only through the `scripts/check-neutrality --prune` wrapper.
- Checking neutrality baseline growth against Git history does not operate when
  an absolute settings location is provided.
- Forbidden alias violations reported by the `layers` plug omit source line
  numbers because checking uses the shared import specifier parser rather than
  line scanning.
- Removing out-of-place project and client references from `README.md` and
  `docs/` is deferred, so those documentation files stay excluded from jig's
  `projects` and `clients` neutrality groups.
- Extending toolchain neutrality enforcement beyond core framework, workflow,
  schema, base pack, and plug areas is not built yet.

## Notes

The reasons behind code belong beside it, not in it. A note is a Markdown
file in the target's planning, `notes/` inside its planning root unless the
target's `planning.notes` names another folder, with front matter naming what
it explains:

```markdown
---
anchors:
  - host/src/capabilities.rs#HostState
  - docs/applets/*.md
---

Why the code is as it is.
```

An anchor is a path, a glob, or `path#Symbol`. A symbol is found by its
language's declarations: in Rust `fn`, `struct`, `enum`, `trait`, `impl`,
`mod`, `const`, `static` and `type`; in Luau `function`, `local function`,
`local Name =` and `export type`. `jig notes check` fails on an anchor that
names nothing, so a symbol renamed or moved is caught rather than dropped.

A client is given the notes on the files its role may read, in its packet,
and the packet names `jig notes for`, which prints the notes on any one file.
Nothing is written into the target to do it.

The `comments` gate keeps the reasons from moving back into the code: a
comment a run adds may not name a milestone, sprint, step or ADR, and an
implementation comment may not make a block longer than the pack's comment
policy allows. Shared comment-policy helpers live in `src/notes/`, keeping pack
validation, `jig notes baseline`, and the external `comments` check script
aligned on one implementation. A doc comment documents an API and runs as long
as the API needs. So does a file's opening comment block, before any code: it
documents the module, as `//!` does in Rust, a docstring at the top of a
Python module, or the comment before Go's `package` line. Neither may name a
plan. `jig notes baseline` counts what a target already has: doc comments,
module documentation and implementation comments apart.

## A new target

`jig init` drafts a target manifest and a local pack directly inside a target
repository's hidden `.jig/` folder, from what git tracks in it:

```sh
lune run jig init <repository> [--id <identifier>]
```

Drafted files are always placed inside `<repository>/.jig/`. `--id` defaults to a lowercase
hyphenated slug of the repository directory name.

Initialization requires both a valid git working tree (where git can inspect
tracked files and resolve the repository's local git exclude location) and the
shared `base` pack at jig's installation root; initialization fails if either
is missing. Re-running `jig init` on an already initialized repository is
refused without overwriting if either the drafted target manifest
(`.jig/jig.json`) or the drafted local pack directory already exists inside
`.jig/`.

What `jig init` writes inside `<repository>/.jig/`:

- **Target manifest (`.jig/jig.json`):** Declares `id`, a relative local `pack`
  reference pointing to the drafted local pack named after the target
  identifier, `integrate` defaulting to `branch`, detected `setup` steps and
  standing `checks` (omitting `checks` when none are found), and `review`
  notes. Because the manifest lives inside the checkout itself, it omits the
  `path` field. Detected commands include `cargo test` for a `Cargo.toml`, the
  `test`, `build` and `lint` scripts of a `package.json` at the top or one
  folder down (with the package manager its lockfile names), and `rokit install`
  in `setup` before them for a `rokit.toml`.
- **Local pack:** Extends the installed shared `base` pack version, outputting
  only `id`, `version`, `extends`, `roles`, and `review`. Its roles partition
  the repository's tracked files so every tracked file has one owner, assigning
  documentation files (`docs/` and top-level Markdown) to `technical-writer`
  and remaining tracked files to `engineer`. Each file lists what a person
  should check in `review`, which `jig validate` prints.
- **Local git exclude entry:** Appends a directory exclusion line for `.jig/`
  to the repository's local git exclude list when no matching rule (with or
  without leading or trailing slashes) is already present, inserting a leading
  newline first when an existing exclude file does not end with one so prior
  lines stay intact. Tracked ignore files (such as `.gitignore`) are never
  created or modified, keeping `git status` clean.

This repository is the only target hosted centrally, at `targets/jig.json`
(pinned to `jig@0.2.0`), with its pack in `packs/jig/` alongside the shared
`packs/base/` pack, the bundled client packs, and seatable packs such as
`versions`. Every other project keeps its target and pack in its own
checkout's `.jig/`. `jig`'s standing `checks` are its analyzer, import check and tests,
its pack overrides `sprint` to run the four guardrail plugs (`layers`,
`neutrality`, `schema-conventions`, and `ownership-coverage`) as
post-implementation gates on `implement` using jig's bundled settings (routing
failures to `review`; see [Guardrail plugs](#guardrail-plugs)), its writer may
not read its source, and its planning is in its own ignored `.artifacts/`.

### Project-local targets

Projects can declare themselves inside their own checkout at `.jig/jig.json`
beside a project-local pack, with nothing stored in jig itself. The target JSON
schema is at version `0.4.0`, supporting optional `path`, `./`-prefixed local
pack paths, and seated packs:

- **`target.path`:** Optional inside `.jig/jig.json` (defaulting to the
  directory enclosing `.jig`, and resolved relative to that directory when
  present). Omitting `path` is valid only inside `.jig/jig.json`; standalone
  target files stored elsewhere still require an explicit `path` property.
- **`target.pack`:** Required, with no default. Accepts either an `id@version`
  reference resolved from jig's `packs/` folder or a `./`-prefixed relative
  path under `.jig`. A local pack value must begin with `./`, use forward
  slashes only, and specify non-empty segments after `./` with no `.`, `..`,
  backslash, trailing slash, or Windows drive-letter prefix. Local packs
  referenced with `./` do not enforce a version pin on the target itself,
  allowing a project to keep custom roles, policies, and launchers next to
  `.jig/jig.json`, while any `extends` declarations inside those local packs
  still resolve and are version-checked against jig's `packs/` folder.
- **`target.seats`:** Optional map seating bundled packs from jig's `packs/`
  catalog without copying pack files into the project (see
  [Seated packs](#seated-packs)).

#### Discovery and run persistence

Starting from a brief or a supplied project directory, jig walks upward through
parent folders for the closest `.jig/jig.json`, falling back to jig's
`targets/` folder by identifier when none exists above:

- Upward traversal skips any `.jig` folder that has no `jig.json` file inside
  it, so per-run metadata folders created inside worktrees never mask an
  ancestor project configuration.
- At brief intake, jig verifies that the discovered `.jig/jig.json`'s declared
  `id` matches the brief's `target`. If they differ, both workflow intake and
  launcher lookup refuse the mismatch and report both identifiers.
- Jig stores the resolved target location on the run at brief intake so every
  later step, check, launcher lookup, and resumed execution reuses it instead
  of searching from a worktree, because git-ignored `.jig` directories are
  absent from worktrees.
- If a run's stored target location is moved or removed before resuming,
  resuming stops with an error naming that missing location rather than
  falling back to jig's `targets/` folder. Legacy runs created without a stored
  target location still fall back by target identifier.

#### CLI target resolution

CLI commands that run without a brief accept a project directory containing
`.jig/jig.json` alongside target identifiers and standalone target files:

| Interface | Signature | Default and behavior |
| :--- | :--- | :--- |
| `.jig/jig.json` | Project-local target JSON document (target schema `0.4.0`) placed in a checkout's `.jig` folder | Optional; when absent upward, jig falls back to its `targets/` folder by identifier |
| `target.path` | Relative path string; optional inside `.jig/jig.json` (resolved from the enclosing directory), required in standalone target files | Directory enclosing `.jig` when omitted inside `.jig/jig.json` |
| `target.pack` | Either an `id@version` pack reference or a `./`-prefixed relative path under `.jig` | Required; no default |
| `target.seats` | Optional map keyed by `jig/<pack-id>` to `{ version, settings, notes? }` | Omitted or empty object seats no packs; seated packs resolve from jig's `packs/` catalog without personal layers |
| `jig init` | `init <repository> [--id <identifier>]` | Identifier defaults to a lowercase hyphenated slug of the repository directory name; writes `.jig/jig.json` (omitting `path` and using a relative local pack reference) and a local pack extending the installed `base` pack inside `<repository>/.jig/`, appends a `.jig/` exclusion to the repository's local git exclude list without touching tracked ignore files, and refuses to overwrite existing drafted files |
| `jig validate` | `validate <pack-folder \| target-json \| project-folder> [--files <list>]` | Validates a directory as a target only when `.jig/jig.json` sits directly inside it; directories lacking a direct `.jig/jig.json` are validated as packs without walking upward. Pack validation resolves central targets from jig's installation root and tolerates a missing central `targets/` folder. Target validation loads every declared seat and rejects missing packs, unsupported namespaces, identifier mismatches, and exact version mismatches while naming both versions |
| `jig scope check` | `scope check [id \| target-json \| project-folder] [--files <list>] [--pack <folder>]` | Checks only every central target file in jig's `targets/` folder (resolved from jig's installation root, currently `targets/jig.json`) when omitted and does not scan external project checkouts |
| `jig brief check` | `brief check <brief-file> --target <id, target file, or project directory>` | No default; `--target` is required |
| `jig commits check` | `commits check <git-range> --target <id, target file, or project directory>` | No default; `--target` is required |
| `jig checks` | `checks <id, target file, or project directory> --checkout <worktree-directory>` | No default; both target and `--checkout` are required; passing a project directory still refuses running directly inside the project's main checkout |
| `jig notes` | `notes <for \| check \| baseline> <id, target file, or project directory> [path] [--notes <folder>]` | Uses the target's configured notes directory unless `--notes` overrides it |
| `jig queue run` | `queue run --target <id, target file, or project directory>... --parallel <count> --launcher <launcher-id>` | No default; at least one `--target` is required |

#### Deferred project-folder work

- Additional repository-local `.jig/` features such as lockfiles, pack
  installation, local runtime state directories, nesting a separate git
  repository under `.jig`, and separating role definitions into distinct
  charter and scope artifacts are not built yet.
- `jig scope check` with no argument checks only central targets in jig's
  `targets/` folder and does not discover external seated projects.
- Running `jig validate` on a subdirectory beneath a seated project still
  routes to pack validation instead of climbing to the enclosing
  `.jig/jig.json`.

### A target's setup, environment and checks

A target file's top-level `setup` (optional; omitted when no setup steps run)
is the sole valid location for steps a checkout needs before its commands run,
such as installing packages. Each setup step requires `cwd` and `run` with
optional `paths`. The same steps run through a shared workspace helper in
`src/workspace/` wherever work happens: in a sprint run's worktree before its
first client, and under `jig checks`. Setup steps run in order and halt on the
first failure (capturing at most the trailing 40 lines of combined stdout and
stderr), because a broken setup invalidates the workspace for subsequent
commands. A step that names `paths` runs only when they match a file the work
changed, as a CI job's path filter does; in a sprint run, before anything has
changed, that is any file the brief's role owns, and when no changed file set
is available (such as during manual `jig checks`) path filters do not skip
entries. A setup that leaves a change git shows stops the run, since every gate
would count it as the work's. What it makes that git ignores, such as installed
packages, is copied into every workspace of the run that holds a file beside
it, rather than set up again: a workspace is not a repository, so a setup that
uses git could not run there.

`environment` lists the files a workspace needs for its commands to run that a
role may not read, such as a toolchain file. A role whose workspace holds only
what it may read is given them too, read only: a change to one is refused, and
they never appear in its packet, its notes or what it is told it may read.

`fetch` names a remote, such as `origin`, that a run fetches its base from
before it branches: its worktree starts at the remote's commit for the base,
not at whatever the checkout's own branch holds, and the run pins that
commit. Without it, a run branches from the checkout's base as it is.

Top-level `checks` lists a target's standing verification commands. When
omitted, no standing target checks run; when declared, `checks` must contain
at least one entry (an empty array fails validation). Each check requires an
`id` (identifier), `cwd` (relative directory or `.`), and `run` (non-empty
string array), plus optional `paths` (non-empty glob array).

Ordered setup and check execution lives in a shared helper under
`src/workspace/` so workflow
`setup`, target standing checks in the `commands` gate, and manual `jig checks`
share identical `env` forwarding (with `{worktree}` expanded to the worktree
directory) and glob `paths` filtering:

- **Automatic execution in sprints:** On every sprint, the `commands` gate runs
  brief `Done when` commands first and then runs applicable target standing
  `checks` followed by seated pack checks. Brief `Done when` commands are
  mandatory and are never replaced by target `checks`. For a role limited to a
  subset of tracked files, `Done when` commands run inside a temporary silo of
  the files the role may read, matching what the agent can verify during work
  and preflight, and jig deletes that temporary silo immediately after
  `Done when` commands finish so later checks cannot rely on it existing.
  Target standing `checks` then run against the complete worktree with worktree
  environment variables, sharing that worktree run configuration with seated
  pack checks. Running standing checks in the full worktree lets
  repository-wide verification judge the whole project even when a restricted
  role cannot read repository tests, while unrestricted roles and runs without
  a role run both `Done when` commands and checks directly in the worktree. A
  target check with `paths` runs only when the attempt modified a matching file
  and is skipped otherwise; checks without `paths` always run. All applicable
  checks run to completion (rather than stopping on the first failure), passing
  strictly on exit code `0` with failure output capped at the trailing 40 lines
  of combined stdout and stderr. Any non-zero exit fails the `commands` gate,
  blocks commits, and routes the sprint to `review` with failing check ids
  named. After target `checks` finish, the `commands` gate runs every check
  declared by packs seated in `seats` in alphabetical seat-key order against
  the worktree with its environment and per-check settings (see
  [Seated packs](#seated-packs)).
- **Manual execution with `jig checks`:** runs a target's setup and standing
  checks in a separate worktree or checkout:

  ```sh
  lune run jig checks jig --checkout ../jig-runs/<worktree>
  ```

  Both `<id, target file, or project directory>` and `--checkout <directory>`
  are required, and `jig checks` refuses to run directly inside the target's
  primary checkout (including when targeting a project directory containing
  `.jig/jig.json`), requiring a separate worktree directory. The target must declare
  at least one setup step or standing check; setup runs before checks and halts
  without running checks if any setup step fails. Because no changed-file set
  is available during manual runs, `paths` filters do not skip checks and every
  declared check executes.

Target checks pass on exit code `0` alone and run only on the work, never on
the base during `preflight`; running target standing checks during `preflight`
is not built yet.

For siloed roles, `commands` gate summaries label `Done when` outcomes with the
silo and label target and seated check outcomes with the worktree, separating
clauses with semicolons on failure so both automated callers and human
reviewers can distinguish where each stage ran without ambiguity from embedded
commas. Unrestricted roles and runs without a role omit these location labels.

| Interface / Field | Default | Role |
| :--- | :--- | :--- |
| `gates.commands` | None | Accepts a gate context and returns a gate result holding `ok`, `summary`, `details`, and `feedback`, evaluating `Done when` commands in the role workspace and target standing checks plus seated pack checks in the full worktree |
| `details.workspace` | `"worktree"` | String inside `commands` gate result details recording where `Done when` commands executed (`"silo"` or `"worktree"`) |
| `details.checksWorkspace` | `"worktree"` | String inside `commands` gate result details recording where target standing checks and seated pack checks executed |

For example, a Rust target on Windows can link with `rust-lld`, the linker that
ships with the Rust toolchain: in a Visual Studio developer environment, rustc
takes `link.exe` from PATH, and under Git Bash the first one there is
coreutils' `link`, which fails every link with `extra operand`. Naming the
linker in the target's `env`, as
`CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER`, makes rustc use its own whichever
shell launched jig (see
[docs/probes.md](docs/probes.md#linking-rust-from-any-shell)). Similarly, a
target whose fresh worktrees need installed packages before building can run
package installation in `setup` (restoring any rewritten lockfiles so
`git status` stays clean) and list toolchain files in `environment` so roles
that may not read them still build with the pinned toolchain.

## Test suite

`lune run tests/run` runs the full suite, including automatically discovered
tests from installed client packs. `lune run tests/only <name>` runs one core
test suite or one installed pack's test suite (with no default target).

### Output, timing report, and failure summary

Every full suite run appends a timing report after all checks finish: a heading,
per-module elapsed durations ordered longest to shortest, and an overall total.
When checks fail, a compact list naming each failing check and its module is
printed before the failure tally.

Timing lines and failure-summary lines are indented and never begin with the
status prefixes used by automated result counters, so built-in timing visibility
stays compatible with tooling that tallies passing and failing check lines.

### Self-contained fixtures and runtime efficiency

The suite is self-contained on neutral fixtures so it passes in any isolated
clone or worktree without depending on external project targets, packs, or
sibling checkouts. Full verification of pack layering, person-layer
composition, commit and comment policies, scope boundaries, target checks, and
repository-local `jig init` (drafting `.jig/jig.json` and a local pack,
updating the local git exclude list without touching tracked ignore files, and
refusing overwrites or invalid git trees) runs on neutral fixtures. Shared
framework tests use neutral fixture client packs, passthrough readers, and
dynamically loaded neutrality lists to verify launcher templating, pack
override precedence, quoting safety, reader lifecycle, and withholding without
hardcoding real client or project names. Client-specific tests (launcher,
quoting, program-refusal, upward-file, and reader checks) and recorded stream
fixtures reside inside their owning client packs and are discovered
automatically by `tests/run` and `tests/only` whenever an installed pack
directory follows the pack test convention.

Fixture coverage is preserved with lower runtime through:

- **Per-process fixture template and shared read-only run:** Each test execution
  caches one prepared fixture template (cloned as needed) and reuses one
  strictly read-only accepted sprint run across modules. Temporary directories
  created for both are cleaned up automatically when either the full suite or
  `tests/only` exits. Any check that mutates run state, workspace files, or
  records creates its own isolated fixture, and record round-trip verification
  compares regenerated output in memory rather than modifying files on disk.
- **In-memory execution and direct validation:** Workflow steps run in memory
  and deterministic validators are called directly unless command-line,
  launcher, or multi-stage routing behavior is under test, and focused tests
  skip unrelated workflow stages.
- **Streamlined launcher test client:** Launcher and queue tests that do not
  cover the `work` command line use a streamlined test client that reads active
  packet data directly and writes completion markers, avoiding nested shell
  invocations per simulated turn while continuing to exercise real launcher
  spawning, reporting, and budget enforcement.
- **Trimmed concurrency pacing:** Artificial pacing sleeps and polling intervals
  in concurrency tests are shortened, and locked queue runners are terminated
  immediately after verifying lock refusal. Behavioral timeouts under
  verification, such as wall-clock session termination limits, remain unchanged.

### Runtime coverage, pack tests, and live runners

Flag-answering workflow checks run in memory on both Lune and Lute instead of
skipping when subprocess control is absent. Launcher, budget-ceiling, and retry
checks that require spawning and stopping external client processes skip on
runtimes lacking subprocess termination support, such as Lute. Client pack
tests that exercise reader processes or self-timing launchers likewise require
process-spawning support from the host runtime and skip those checks when
spawning is unavailable.

The `guards` test suite runs automatically in every `lune run tests/run`
execution and standalone via `lune run tests/only guards`. It exercises all
four guardrail plugs on fixtures, default no-settings behavior, worktree
settings resolution, this repository, the `check-imports` and
`check-neutrality` wrappers, the `jig` sprint workflow override, and whole-tree
published schema and glossary checks. Schema-checker unit tests live in the
`schema` suite, and validator parity tests live in the `agreement` suite (which
resolves repository base workflows when checking overrides). Installed client
packs with test modules following the pack test convention run automatically in
`tests/run` and individually through `tests/only <pack-id>`.

Live client integration checks (`tests/run --live`, `tests/canary`, and
`tests/pull-live`) are opt-in and do not run in the default suite. Omitting
`--launcher` selects the alphabetically first installed client pack and leaves
model selection to that client. The live pull witness does not inject any
client installer directory into `PATH`, so the chosen client binary must
already be reachable on `PATH`, and callers who need a specific client, a
lower-cost model, or a custom binary location pass flags or configure `PATH`
manually.

| Runner / Interface | Signature or flags | Default |
| :--- | :--- | :--- |
| `tests/only` | `only <name>` accepting a core test suite name or an installed pack identifier | None |
| `tests/canary` (`confinement.run`) | `(report: Report, options?: { launcher?, model?, bare? }) -> number`; CLI accepts optional `--launcher <id>`, `--model <model>`, and `--bare` flags | First installed client pack alphabetically, client default model (`model` omitted), and hardening enabled (`bare = false`) |
| `tests/canary --handoff` (`delivery.handoff`) | `(report: Report, options?: { launcher?, model? }) -> number`; CLI accepts optional `--launcher <id>` and `--model <model>` flags | First installed client pack alphabetically and client default model (`options` omitted) |
| `tests/pull-live` | CLI accepts optional `--launcher <id>`, `--model <model>`, and `--bare` flags | First installed client pack alphabetically, client default model, and hardening enabled (pass `--bare` explicitly to disable hardening) |

Running Lune and Lute concurrently, and replacing the hand-written schema
validation suites, remain deferred.
