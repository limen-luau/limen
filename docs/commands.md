# Commands

Run commands from the Limen repository root unless a command targets a project
directory directly. Lune is the primary runtime; see
[runtimes.md](runtimes.md) for runtime capabilities and Lute limitations.

## Command reference

```sh
rokit install                         # Lune, Lute and luau-lsp, at the pinned versions
lune run limen validate packs/limen       # validate a pack, every file it names, and its roles' boundaries
lune run limen validate targets/limen.json
lune run limen validate ../project      # validate a project directory containing .limen/limen.json
lune run limen scope check              # every tracked file in every central target in targets/ has one owner
lune run limen scope check limen          # the same, for one target id, target file, or project directory
lune run limen run <workflow> --input <name>=<value>
                                      # run a workflow into runs/<id>/; see workflows.md
lune run limen run --resume <id> [--answer <option> [--to <node>] [--note <text>]] [--launcher <id> | none] [--input model=<name>]
                                      # with no launcher named, resumes on the one the run last ran
lune run limen run --resume <id> --note <text> [--launcher <id> | none] [--bare] [--input model=<name>]
                                      # open a new attempt on a client-waiting agent node with a note
lune run limen run --resume <id> --stop [--note <why>]
                                      # end a run where it waits, through its record
lune run limen run --resume <id> --recheck <node> --note <why> # judge a failed agent node again
lune run limen run --resume <id> --retry <node> --note <why> [--launcher <id> | none]
                                      # try a failed agent node again, from the question it led to
lune run limen run <workflow> --input <name>=<value> --launcher claude-code
                                      # start a client for each agent node; --bare leaves
                                      # the launcher's hardening off
lune run limen run show <id>
lune run limen run diff <id> <id>
lune run limen runs [--target <target>] # list runs and orphan limen/ branches for a target
lune run limen runs prune [--target <target>]
                                      # retire ended run worktrees and delete merged limen/ branches
lune run limen runs open <run-id> [--target <target>]
                                      # recreate a retired worktree on its limen/ branch
lune run limen queue run --target ../project --parallel 2 --launcher claude-code --policy chained
                                      # work every brief queued on the targets, n runs at a time;
                                      # see workflows.md
lune run limen queue summary [<queue>]  # what a queue did: counts, cost, flags left unanswered
lune run limen work start <brief>       # a run from a brief, and its first packet; see sprint.md
lune run limen work show [<run>]        # the packet the run waits on, again
lune run limen work done [<run>] [--note <text>]
                                      # close that node, judge it, and say what comes next
lune run limen work files <run> [<folder>]
                                      # the files that node's role may read, in its workspace
lune run limen work remove <run> <path>...
                                      # delete files or folders in that node's workspace
lune run limen work resume <run> [--answer <option>]
lune run limen brief validate <brief>   # every field and section a brief needs, named when missing
lune run limen brief check <brief> --target limen
                                      # the brief against its target, without a run
lune run limen checks limen --checkout <worktree>
                                      # the target's setup and standing checks in a worktree of it
lune run limen commits check <range> --target limen
                                      # each commit in the range against the target's commit policy
lune run limen init ../project          # draft .limen/limen.json and a local pack inside a git repository
lune run limen install ../project       # fetch sourced external packs into .limen/local/packs/ and write .limen/limen.lock
lune run limen workspace check [<path>] # read-only validation of limen-workspace.json and every listed target
lune run limen coordinate [--format text | json] [--workspace <path>]
                                      # read-only report of runs, waiting reviews, unlanded branches, queued briefs, and documents
lune run limen catalog [--packs <dir>]... [--target <target>] [--pack <pack>] [--format markdown | json]
                                      # read-only overview of pack sockets, packs, kinds, matrix, and optional target view
lune run limen docs list <target> [--kind <id>] [--format text | json]
                                      # typed Markdown documents and derived statuses across the default root and active seat folders; see documents.md
lune run limen docs show <target> <document> [--format text | json]
                                      # fields, key, derived status, cross-root resolved references, and level-2 headings of one typed document
lune run limen docs check <target> [--kind <id>] [--format text | json]
                                      # validate typed documents, keys, references, relative links, status rules, seat ownership, and seat folders
lune run limen docs import <target> <folder> --as <kind> [--to <seat>] [--dry-run]
                                      # convert and validate legacy Markdown files into a target seat folder; see documents.md
lune run limen notes for limen <path>     # the notes anchored to a file, each naming its anchor
lune run limen notes check limen          # every note's anchors name something
lune run limen notes baseline limen       # planning references in the target's comments, and block lengths,
                                      # doc comments, module documentation and implementation comments apart
lune run tests/run [--jobs <n>]       # self-contained fixture suite and installed client pack tests,
                                      # optionally sharded across <n> isolated child workers, with timing report
lune run tests/only <suite | pack:<name> | pack>
                                      # one registered core test module or installed client pack's tests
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
lune run scripts/check-imports [<dir>] # thin wrapper delegating to the layers plug with limen settings:
                                      # no runtime modules outside src/runtime/; no deterministic node,
                                      # gate node, or external check script reaches a harness; pure shared
                                      # commit convention logic reaches neither runtime helpers nor any harness;
                                      # the engine reaches no workflow; the published @limen helper API stays
                                      # isolated from engine, gate, workspace, harness, and manifest internals;
                                      # standalone check packs (versions, pins) use no private host aliases
lune run scripts/analyze              # luau-lsp analyze, strict, failing on every error and lint warning
lune run scripts/check-neutrality [<dir>] [--against <ref>] [--prune]
                                      # thin wrapper delegating to the neutrality plug with limen settings:
                                      # isolates project and client references repository-wide and bounds
                                      # toolchain names in core areas to a baseline that only shrinks
```

## CLI conventions and target resolution

The CLI is invoked as `lune run limen`. Top-level CLI commands accept only six
single-value named options (`--checkout`, `--files`, `--id`, `--notes`,
`--pack`, and `--target`). Switch flags without values, additional command options, and repeated option
keys are handled inside `run`, `work`, `queue`, `catalog`, `docs`,
`workspace`, and `coordinate`. Unknown
commands and options exit with usage guidance (`workspace` and `coordinate`
reject unknown options, repeated options, and unexpected positional arguments
with exit code `2` and usage text on stderr).

`scripts/check-imports` and `scripts/check-neutrality` are thin wrappers over
the reusable `layers` and `neutrality` guardrail plugs using Limen's settings
(see [plugs.md](plugs.md)). Limen's neutrality settings organize rules into
`projects`, `clients`, and `toolchains` groups: `projects` scans every file,
documentation included, and `clients` every file outside `README.md` and
`docs/`, both with an empty baseline, client names allowed only inside their
owning client packs, while `toolchains` scans
core framework, workflow, schema, base pack, and plug areas against a shrinking
baseline. Passing `--prune` shrinks stale baseline entries directly inside the
neutrality settings JSON.

Running `lune setup` and `lute setup` writes the type definitions that
`luau-lsp` reads during `scripts/analyze`. `scripts/analyze` treats both errors
and lint warnings as failures and prints a pass or fail summary with separate
error and lint counts (see
[runtimes.md#type-checking](runtimes.md#type-checking)).

`limen validate <pack-folder | target-json | project-folder>` and
`limen scope check` read each target's checkout at the path resolved from its
target file, or the enclosing project directory when `.limen/limen.json` omits
`path`. Passing a directory to `limen validate` treats it as a target only when
`.limen/limen.json` sits directly inside that directory; any directory lacking a
direct `.limen/limen.json` is validated as a pack without walking upward. Pack
validation and all-target `limen scope check` resolve central targets from Limen's
installation root rather than the caller's current working directory, and pack
validation tolerates a missing central `targets/` folder. With no target
argument, `limen scope check` checks only central targets listed in Limen's own
`targets/` folder (`targets/limen.json`) and does not scan external project
checkouts.

Both `limen validate` and `limen scope check` accept `--files <list>`, a file of
paths standing in for `git ls-files`, and `limen scope check` also accepts
`--pack <dir>` in place of the target's pack. The test suite runs on neutral
fixtures and does not inspect sibling project checkouts (see
[tests.md](tests.md)). `limen brief check`, `limen commits check`, `limen checks`, `limen docs`, `limen notes`,
and `limen queue run` likewise accept a target id, a standalone target file, or a
project directory containing `.limen/limen.json`, while `limen catalog --target`
accepts a target directory or target id and `limen install <target dir>` requires
a target directory (see
[targets.md#project-local-targets](targets.md#project-local-targets),
[packs.md#pack-catalog](packs.md#pack-catalog), and
[documents.md](documents.md)).
`limen runs`, `limen runs prune`, and `limen runs open` accept an optional
`--target <id or directory>` (used by `limen runs open` only when resolving an
orphan `limen/` branch) and infer the target from a seated `.limen/limen.json`
above the working directory, a matching central target checkout, or the sole
central target when omitted, exiting with status `2` when no target can be
inferred or multiple central targets exist without `--target` (see
[sprint.md#worktree-retirement-and-managing-runs](sprint.md#worktree-retirement-and-managing-runs)).
`limen workspace check` inspects `limen-workspace.json` in the current working
directory or at `<path>` (folder or direct manifest file), while
`limen coordinate` inspects `--workspace <path>`, a `limen-workspace.json` in the
current working directory without walking upward, or the single target
enclosing the working directory (see [workspaces.md](workspaces.md)).

## Repository layout

| Path | Holds |
| :--- | :--- |
| `src/runtime/` | The single interface to the Luau runtime, with an implementation for Lune and one for Lute. Nothing else may require a runtime's own modules. |
| `src/schema/` | Schema v0 types, runtime validators, and a loader for packs and targets that composes a pack over the packs it extends; plus the standalone JSON Schema Draft 2020-12 validator, ECMA-262 regex matcher, and published-schema loader. |
| `src/scope/` | Ownership and boundaries: a glob matcher with shared precompiled multi-glob helpers (`compileAll` and `matchesAny`), the owner of every tracked file, and `reads`, which resolves what a role may read in a target. |
| `src/markdown/` | A Markdown block parser used for brief processing; exports only `parse(source)`, returning the title, front matter map (supporting letters, digits, underscores, hyphens, and periods in keys, single-line quote trimming, and newline-joined indented continuation lines), ordered blocks with line numbers, and code fences with language tags (prose-stripping, tokenization, sentence-splitting, and prose-block helpers are not exported). |
| `src/workflow/` | The workflow engine: a run declared as a graph of typed nodes, validated, driven from a checkpointed run directory, paused at questions for a person or at agent nodes for a client, and resumed; and overrides, which patch a workflow's nodes by id. It names no workflow and no client; `command.luau` is `limen run` and `limen work`, and `launch.luau` starts a client from a launcher. |
| `src/harness/` | The event and session types every reader and ACP session reports, the runners that start a client pack's stream reader (`openReader`), ACP session (`runAcp`), and post-session report plug (`runReport`) as isolated processes, and `programs`, which gathers client executables from every client pack launcher. |
| `src/workspace/` | The directory a session works in: for a role that may not read every tracked file, the live non-ignored worktree files it may read copied into a repository of their own, refused if anything above it would reach the session; for writing, a git worktree of the target on a branch of its own, refused if it or anything above it holds an instruction file; plus the shared helper that runs ordered target setup steps and sequential or concurrent standing checks with environment forwarding, glob path filtering, optional reused outcomes, and command log recording. |
| `src/work/` | The nodes of a sprint in a target: `worktree`, `setup`, `preflight`, `session`, `handoff`, `commit` (which commits from a client's plan and verifies branch commits and worktree cleanliness), and `integrate`; the packet a client reads; the workspace a role works in (`silo.luau`); and `register`, which adds every node a sprint uses. |
| `src/notes/` | Notes explaining the reasons behind code, kept in the target's planning and anchored to a path, a glob, or a symbol; the comments of Rust and Luau files, read line by line; and shared comment-policy helpers used by pack validation, baseline tools, and comment checking. |
| `src/brief/` | A brief representing one unit of work as a Markdown file, parsed and checked against the seven core fields while preserving non-core front matter entries in `extra`. |
| `src/planning/` | A target's planning layout, a brief's path from `queued/` to `active/` to its flat record, recursive record lookup and enumeration over `LookupTools`, and the record built from a run directory and rendered through a template. |
| `src/template/` | Templates in a subset of Mustache, used for a pack's record template. |
| `src/gates/` | The built-in gate library (`commands`, `ownership`, and `paths`), together with their built-in gate claims table (`comments`, `plan`, `commit-rules`, and `clearance` run as external check scripts backed by shared libraries). None reaches a harness. |
| `src/imports/` | Analysis of what a Luau file's requires reach, so deterministic nodes, gate nodes, and external check scripts are verified to reach no harness (and pure shared commit convention logic reaches neither runtime helpers nor any harness). |
| `workflows/` | `sprint.json`, driving one brief's work from its worktree to its record. |
| `schemas/` | Published JSON Schema Draft 2020-12 documents: the canonical glossary, the shared primitives schema, authoring and configuration format schemas (targets, pack manifests, document kinds, complete and partial roles, client launchers, policies, and standalone or override workflows), the catalog schema, the documents output schema, the findings schema, the workspace manifest and coordinate report schemas, live run progress and session event schemas (`run-event`, `active-runs`, and `session-event`), and handoff schemas under `handoffs/`, such as `change-facts`. |
| `packs/` | Context packs hosted centrally: `base`, the shared pack every project's pack can extend; standalone client packs (`antigravity`, `claude-code`, `codex`, and `gemini`), each declaring one or more launchers, optional stream reader and post-session report plug, pack-owned tests, and recorded stream fixtures; seatable check packs such as `versions` and `pins`; and `limen`, this repository's own pack holding the roles that own files in `limen`, its sprint workflow override, and its guardrail plug settings. External projects keep their own local packs inside their repositories' `.limen/` folders. |
| `examples/person/` | A person's layer: the voice one maintainer holds their commits to, and the length they hold an implementation comment to, in every repository. Nothing composes it unless asked; the tests compose it with neutral fixture packs. |
| `targets/` | Central target manifests hosted in this repository: `targets/limen.json`, describing Limen's checkout, pinned pack version, setup, standing checks, and integration strategy. External projects declare themselves inside their own checkout at `.limen/limen.json` beside a local pack. |
| `tests/` | Schema, schema-validator agreement, guardrails (`guards`), static analysis (`analyze-warnings`), markdown, glob, scope, workflow, work, silo, notes, and pull tests, `tests/only`, the confinement and handoff canaries, and their fixtures, including a scripted client in `fixtures/pull/`. |
| `docs/` | Reference documentation (`commands.md`, `workflows.md`, `schemas.md`, `packs.md`, `sprint.md`, `plugs.md`, `notes.md`, `documents.md`, `targets.md`, `workspaces.md`, `tests.md`), `runtimes.md` (the measured runtime matrix), and `conformance.md` (each frontier standard and its evidence). |
