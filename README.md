# limen

Limen runs AI coding agents on a repository without trusting them to stay in
bounds. When an agent works unrestricted inside a checkout, it can read files
meant for another role, edit outside its area, skip checks, or write messy
commits directly to your branch.

Limen separates work into resumable workflow steps with hard boundaries. Each
role owns a strict partition of tracked files and reads only what it owns plus
what other roles expose. Agents work in isolated git worktrees or read-limited
silos, never commit directly, and hand their changes over as a commit plan that
gates check before limen makes the commits and pauses for your review. Everything
about your project stays inside your own repository's hidden `.limen/` folder.

## What you need installed

- **Git**, on your `PATH`.
- **Rokit**, to install limen's pinned Luau toolchain from the limen repository
  root:

```sh
rokit install
```

This installs Lune, Lute, and `luau-lsp`. Lune is the primary runtime because
Lute cannot spawn streaming subprocesses or run launchers; see
[docs/runtimes.md](docs/runtimes.md).

- **An agent client**, if you want limen to launch sessions automatically. Limen
  ships client packs for `antigravity`, `claude-code`, `codex`, and `gemini`,
  using whichever CLI is installed on your `PATH`. You can also drive any
  client manually through `limen work`.

## Set up your project

Suppose you maintain a small recipe site at `../recipe-box`. From the limen
repository root, initialize it:

```sh
lune run limen init ../recipe-box
```

`limen init` inspects the files git tracks in `../recipe-box` and drafts a hidden
`.limen/` folder inside that repository, adding `.limen/` to the repository's local
git exclude file without touching `.gitignore`:

- **`../recipe-box/.limen/limen.json`**: your target manifest. It sets `id` to
  `recipe-box`, points `pack` at `./recipe-box`, sets `integrate` to `branch`,
  and fills in detected `setup` steps and standing `checks` (such as `npm test`
  from `package.json`, `cargo test` from `Cargo.toml`, or `rokit install` from
  `rokit.toml`).
- **`../recipe-box/.limen/recipe-box/`**: your project-local pack, extending
  limen's shared `base` pack. It partitions every tracked file between two roles:
  `technical-writer` owns `docs/` and top-level Markdown files, and `engineer`
  owns the rest.

Each drafted file includes a `review` list of things to check. Validate the
drafted target and verify that every tracked file has exactly one owner:

```sh
lune run limen validate ../recipe-box
lune run limen scope check ../recipe-box
```

When you are ready to customize, edit `.limen/recipe-box/` to refine role
boundaries, add commit or comment policies, or seat bundled check packs like
`limen/versions` or `limen/pins` in `.limen/limen.json`. To pull in external packs from
single-pack git repositories or multi-pack library repositories (`@<library>`),
declare them in `sources` in `.limen/limen.json` and install them with
`lune run limen install ../recipe-box`. Inspect available pack sockets,
discovered packs, document kinds, and your target's composed layers and seats
at any time with `lune run limen catalog --target ../recipe-box`.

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
lune run limen brief validate ../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md
lune run limen brief check ../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md --target ../recipe-box
```

## Run the sprint workflow

The `sprint` workflow takes one brief from a clean worktree to a reviewed
branch. Start it with a bundled launcher so limen invokes the client for each
agent step automatically:

```sh
lune run limen run sprint --input brief=../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md --launcher claude-code
```

To drive any client by hand instead, start the run in manual mode:

```sh
lune run limen work start ../recipe-box/.artifacts/briefs/queued/add-serving-scaler.md
```

Manual mode prints a short prompt instructing your client to run
`limen work show <run>`, follow the packet it prints, and close the step with
`limen work done <run>`.

As the sprint runs, limen moves the brief from `queued/` to `active/`, creates a
worktree under `~/.limen/worktrees/<target-id>/<run-id>` on a `limen/<id>` branch,
runs target `setup` and `preflight`, and opens
the `implement` step. The agent edits files and writes its commit plan and flag
answers to `.limen/local/run/commits.json`. Limen then runs every gate (`commands`,
`ownership`, `paths`, `comments`, and `plan`), commits the planned changes
itself, runs `condense` to build a checked `change-facts` handoff for
`technical-writer`, lets the writer update documentation from that handoff
alone, validates every commit message against the commit policy, and pauses at
`review`.

Every step checkpoints to `runs/<id>/`, so an interrupted run resumes where it
left off with `lune run limen run --resume <id>`. To steer a run paused on a
client-waiting agent step with fresh guidance while keeping worktree edits
intact, pass `--note "<message>"` to `limen run --resume <id>`. Each run also
appends live progress events to `runs/<id>/events.jsonl` and lists unfinished
runs in `runs/active.json` for external viewers (see
[docs/workflows.md#live-run-events](docs/workflows.md#live-run-events)).

## Answer the review

When the sprint pauses at `review`, inspect what ran, what the gates checked,
and how the agent answered your flags:

```sh
lune run limen run show <id>
```

Then answer the review question:

```sh
lune run limen run --resume <id> --answer accept
```

Accepting runs `integrate` using your target's strategy (`branch` by default,
which leaves the `limen/<id>` branch ready to merge without moving `main`),
consumes the brief, saves any anchored rationale decisions as notes in
`../recipe-box/.artifacts/notes/`, and writes the full Markdown run record into
`../recipe-box/.artifacts/records/`.

If something needs another pass, send it back with a note (optionally targeting
an earlier step with `--to <node>`):

```sh
lune run limen run --resume <id> --answer revise --note "Round zero servings to zero instead of throwing."
```

To abandon a waiting run and still write its record, run:

```sh
lune run limen run --resume <id> --stop --note "Superseded by a larger parser change."
```

Stopping or failing returns the brief untouched to `queued/` and keeps the
record inside `runs/<id>/`. For unattended runs, pass `--policy chained` to
accept automatically when every gate passes, or use `limen queue run` to work
through a target's `queued/` folder in parallel.

When a run finishes or stops and writes its record, limen retires its worktree
while keeping its `limen/<id>` branch, backing up any uncommitted edits into
`runs/<id>/uncommitted/` before removal and deleting the branch automatically
once its commits are contained in the base branch. Inspect runs and branches
for a target with `lune run limen runs`, recreate a retired worktree on its
branch with `lune run limen runs open <id>`, or clean up retired worktrees and
merged branches with `lune run limen runs prune` (see
[docs/sprint.md#worktree-retirement-and-managing-runs](docs/sprint.md#worktree-retirement-and-managing-runs)).

To track multiple repositories together without modifying any checkout, list
them in `limen-workspace.json`, validate the workspace with
`lune run limen workspace check`, and inspect active runs, waiting reviews,
accepted unlanded branches, queued briefs, and typed document totals with
`lune run limen coordinate` (see [docs/workspaces.md](docs/workspaces.md)).

## Reference

| Page | Covers |
| :--- | :--- |
| [docs/commands.md](docs/commands.md) | Complete CLI reference, option rules, and repository layout |
| [docs/workflows.md](docs/workflows.md) | Node kinds, external gate commands and snapshots, overrides, run directories, command logs, live run and session events, and queues |
| [docs/schemas.md](docs/schemas.md) | JSON Schema Draft 2020-12 validator, ECMA-262 regex engine, published schemas (including document kinds, documents output, catalog, findings, workspace, coordinate, and session-event schemas), and agreement tests |
| [docs/packs.md](docs/packs.md) | Pack layering, document kinds, the read-only pack catalog (`limen catalog`), external single-pack and library sources and `limen install`, the `@limen` pack helper API and `requires.limen`, role scope rules, person layers, seated packs, the `versions` and `pins` packs, and commit/comment policies |
| [docs/sprint.md](docs/sprint.md) | Brief format, sprint nodes, recheck/retry/send-back, packets, embedded guides, launchers, stream readers, ACP sessions, post-session reporting, commit plans, gates, records, and worktree retirement |
| [docs/plugs.md](docs/plugs.md) | Reusable guardrail plugs (`layers`, `neutrality`, `schema-conventions`, `ownership-coverage`) and wrapper scripts |
| [docs/notes.md](docs/notes.md) | Anchored notes, sprint-generated rationale notes, Rust and Luau symbol lookups, comment baselines, and doc comment rules |
| [docs/documents.md](docs/documents.md) | Pack-defined document kinds, per-seat document folders, identity keys, cross-document references, relative link checking, status and import plugs, specialization and narrowing rules, typed Markdown documents, legacy document import, and `limen docs` commands |
| [docs/targets.md](docs/targets.md) | `limen init`, `limen install`, project-local `.limen/limen.json` targets, discovery, `sources`, `worktrees`, `models`, setup, `bin`, `environment`, `fetch`, and standing `checks` |
| [docs/workspaces.md](docs/workspaces.md) | Multi-target `limen-workspace.json` manifests, read-only validation with `limen workspace check`, and text or JSON coordination reporting with `limen coordinate` |
| [docs/tests.md](docs/tests.md) | Test runners, fixture isolation, pack tests, and live integration canaries |
| [docs/runtimes.md](docs/runtimes.md) | Measured Lune and Lute runtime capability matrix and adapter differences |
| [docs/conformance.md](docs/conformance.md) | Conformance table against frontier standards |
