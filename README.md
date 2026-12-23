# jig

Jig runs AI coding agents on a repository without trusting them to stay in
bounds. When an agent works unrestricted inside a checkout, it can read files
meant for another role, edit outside its area, skip checks, or write messy
commits directly to your branch.

Jig separates work into resumable workflow steps with hard boundaries. Each
role owns a strict partition of tracked files and reads only what it owns plus
what other roles expose. Agents work in isolated git worktrees or read-limited
silos, never commit directly, and hand their changes over as a commit plan that
gates check before jig makes the commits and pauses for your review. Everything
about your project stays inside your own repository's hidden `.jig/` folder.

## What you need installed

- **Git**, on your `PATH`.
- **Rokit**, to install jig's pinned Luau toolchain from the jig repository
  root:

```sh
rokit install
```

This installs Lune, Lute, and `luau-lsp`. Lune is the primary runtime because
Lute cannot spawn streaming subprocesses or run launchers; see
[docs/runtimes.md](docs/runtimes.md).

- **An agent client**, if you want jig to launch sessions automatically. Jig
  ships client packs for `antigravity`, `claude-code`, `codex`, and `gemini`,
  using whichever CLI is installed on your `PATH`. You can also drive any
  client manually through `jig work`.

## Set up your project

Suppose you maintain a small recipe site at `../recipe-box`. From the jig
repository root, initialize it:

```sh
lune run jig init ../recipe-box
```

`jig init` inspects the files git tracks in `../recipe-box` and drafts a hidden
`.jig/` folder inside that repository, adding `.jig/` to the repository's local
git exclude file without touching `.gitignore`:

- **`../recipe-box/.jig/jig.json`**: your target manifest. It sets `id` to
  `recipe-box`, points `pack` at `./recipe-box`, sets `integrate` to `branch`,
  and fills in detected `setup` steps and standing `checks` (such as `npm test`
  from `package.json`, `cargo test` from `Cargo.toml`, or `rokit install` from
  `rokit.toml`).
- **`../recipe-box/.jig/recipe-box/`**: your project-local pack, extending
  jig's shared `base` pack. It partitions every tracked file between two roles:
  `technical-writer` owns `docs/` and top-level Markdown files, and `engineer`
  owns the rest.

Each drafted file includes a `review` list of things to check. Validate the
drafted target and verify that every tracked file has exactly one owner:

```sh
lune run jig validate ../recipe-box
lune run jig scope check ../recipe-box
```

When you are ready to customize, edit `.jig/recipe-box/` to refine role
boundaries, add commit or comment policies, or seat bundled check packs like
`jig/versions` or `jig/pins` in `.jig/jig.json`. To pull in external packs from
single-pack git repositories or multi-pack library repositories (`@<library>`),
declare them in `sources` in `.jig/jig.json` and install them with
`lune run jig install ../recipe-box`. Inspect available pack sockets,
discovered packs, document kinds, and your target's composed layers and seats
at any time with `lune run jig catalog --target ../recipe-box`.

## Write your first brief

A brief is a Markdown file describing one unit of work. By default, briefs live
in `.artifacts/briefs/queued/` inside your project checkout (add `.artifacts/`
to `.gitignore`). Create
`../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md`:

````markdown
---
id: add-serving-scaler
target: recipe-box
role: engineer
base: main
workflow: sprint
budget: { "usd": 1, "turns": 20 }
allow: ["npm test"]
---

# Scale ingredient quantities by serving count

## Read

`src/scaler.js` and `tests/scaler.test.js`.

## Scope

Add a `scale(amount, servings)` helper that scales ingredient amounts from a
two-serving base recipe and rounds to quarter-unit steps.

## Deferred

Metric unit conversion.

## Traps

Keep `scale` pure with no DOM dependencies.

## Done when

```sh fail-to-pass
npm test
```

## Flag

- Does any doc page list a hardcoded two-serving default?
````

Every `sh` block under `Done when` runs before any agent starts (in `preflight`)
and again after the agent finishes. Marking a block `fail-to-pass` asserts that
it fails on the unchanged `base` commit and passes after the change. Items
under `Flag` are questions the agent must answer with evidence in its commit
plan. `allow` lists the only shell commands the agent may run, never a git
command that writes.

Check the brief format and verify it against `recipe-box` before spending
anything:

```sh
lune run jig brief validate ../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md
lune run jig brief check ../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md --target ../recipe-box
```

## Run the sprint workflow

The `sprint` workflow takes one brief from a clean worktree to a reviewed
branch. Start it with a bundled launcher so jig invokes the client for each
agent step automatically:

```sh
lune run jig run sprint --input brief=../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md --launcher claude-code
```

To drive any client by hand instead, start the run in manual mode:

```sh
lune run jig work start ../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md
```

Manual mode prints a short prompt instructing your client to run
`jig work show <run>`, follow the packet it prints, and close the step with
`jig work done <run>`.

As the sprint runs, jig moves the brief from `queued/` to `active/`, creates a
worktree under `~/.jig/worktrees/<target-id>/<run-id>` on a `jig/<id>` branch,
runs target `setup` and `preflight`, and opens
the `implement` step. The agent edits files and writes its commit plan and flag
answers to `.jig/local/run/commits.json`. Jig then runs every gate (`commands`,
`ownership`, `paths`, `comments`, and `plan`), commits the planned changes
itself, runs `condense` to build a checked `change-facts` handoff for
`technical-writer`, lets the writer update documentation from that handoff
alone, validates every commit message against the commit policy, and pauses at
`review`.

Every step checkpoints to `runs/<id>/`, so an interrupted run resumes where it
left off with `lune run jig run --resume <id>`. To steer a run paused on a
client-waiting agent step with fresh guidance while keeping worktree edits
intact, pass `--note "<message>"` to `jig run --resume <id>`. Each run also
appends live progress events to `runs/<id>/events.jsonl` and lists unfinished
runs in `runs/active.json` for external viewers (see
[docs/workflows.md#live-run-events](docs/workflows.md#live-run-events)).

## Answer the review

When the sprint pauses at `review`, inspect what ran, what the gates checked,
and how the agent answered your flags:

```sh
lune run jig run show <id>
```

Then answer the review question:

```sh
lune run jig run --resume <id> --answer accept
```

Accepting runs `integrate` using your target's strategy (`branch` by default,
which leaves the `jig/<id>` branch ready to merge without moving `main`),
consumes the brief, saves any anchored rationale decisions as notes in
`../recipe-box/.artifacts/notes/`, and writes the full Markdown run record into
`../recipe-box/.artifacts/records/`.

If something needs another pass, send it back with a note (optionally targeting
an earlier step with `--to <node>`):

```sh
lune run jig run --resume <id> --answer revise --note "Round zero servings to zero instead of throwing."
```

To abandon a waiting run and still write its record, run:

```sh
lune run jig run --resume <id> --stop --note "Superseded by a larger parser change."
```

Stopping or failing returns the brief untouched to `queued/` and keeps the
record inside `runs/<id>/`. For unattended runs, pass `--policy chained` to
accept automatically when every gate passes, or use `jig queue run` to work
through a target's `queued/` folder in parallel.

When a run finishes or stops and writes its record, jig retires its worktree
while keeping its `jig/<id>` branch, backing up any uncommitted edits into
`runs/<id>/uncommitted/` before removal and deleting the branch automatically
once its commits are contained in the base branch. Inspect runs and branches
for a target with `lune run jig runs`, recreate a retired worktree on its
branch with `lune run jig runs open <id>`, or clean up retired worktrees and
merged branches with `lune run jig runs prune` (see
[docs/sprint.md#worktree-retirement-and-managing-runs](docs/sprint.md#worktree-retirement-and-managing-runs)).

To track multiple repositories together without modifying any checkout, list
them in `jig-workspace.json`, validate the workspace with
`lune run jig workspace check`, and inspect active runs, waiting reviews,
accepted unlanded branches, queued briefs, and typed document totals with
`lune run jig coordinate` (see [docs/workspaces.md](docs/workspaces.md)).

## Reference

| Page | Covers |
| :--- | :--- |
| [docs/commands.md](docs/commands.md) | Complete CLI reference, option rules, and repository layout |
| [docs/workflows.md](docs/workflows.md) | Node kinds, external gate commands and snapshots, overrides, run directories, command logs, live run and session events, and queues |
| [docs/schemas.md](docs/schemas.md) | JSON Schema Draft 2020-12 validator, ECMA-262 regex engine, published schemas (including document kinds, documents output, catalog, findings, workspace, coordinate, and session-event schemas), and agreement tests |
| [docs/packs.md](docs/packs.md) | Pack layering, document kinds, the read-only pack catalog (`jig catalog`), external single-pack and library sources and `jig install`, the `@jig` pack helper API and `requires.jig`, role scope rules, person layers, seated packs, the `versions` and `pins` packs, and commit/comment policies |
| [docs/sprint.md](docs/sprint.md) | Brief format, sprint nodes, recheck/retry/send-back, packets, embedded guides, launchers, stream readers, ACP sessions, post-session reporting, commit plans, gates, records, and worktree retirement |
| [docs/plugs.md](docs/plugs.md) | Reusable guardrail plugs (`layers`, `neutrality`, `schema-conventions`, `ownership-coverage`) and wrapper scripts |
| [docs/notes.md](docs/notes.md) | Anchored notes, sprint-generated rationale notes, Rust and Luau symbol lookups, comment baselines, and doc comment rules |
| [docs/documents.md](docs/documents.md) | Pack-defined document kinds, per-seat document folders, identity keys, cross-document references, relative link checking, status and import plugs, specialization and narrowing rules, typed Markdown documents, legacy document import, and `jig docs` commands |
| [docs/targets.md](docs/targets.md) | `jig init`, `jig install`, project-local `.jig/jig.json` targets, discovery, `sources`, `worktrees`, `models`, setup, `bin`, `environment`, `fetch`, and standing `checks` |
| [docs/workspaces.md](docs/workspaces.md) | Multi-target `jig-workspace.json` manifests, read-only validation with `jig workspace check`, and text or JSON coordination reporting with `jig coordinate` |
| [docs/tests.md](docs/tests.md) | Test runners, fixture isolation, pack tests, and live integration canaries |
| [docs/runtimes.md](docs/runtimes.md) | Measured Lune and Lute runtime capability matrix and adapter differences |
| [docs/conformance.md](docs/conformance.md) | Conformance table against frontier standards |
