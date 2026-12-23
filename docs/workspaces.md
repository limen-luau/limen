# Workspaces and coordination

A workspace groups one or more target repositories in a `limen-workspace.json`
manifest so you can validate every project together with `limen workspace check`
and inspect runs, queued briefs, unlanded branches, and typed document counts
across all of them with `limen coordinate`.

Both commands are strictly read-only. They never resume runs, merge branches,
alter git references, change project or workspace files, or provision local
plug helper files inside any target directory.

## The workspace manifest

Create `limen-workspace.json` in a parent folder or standalone directory to list
the targets you coordinate together. Entries may point to either a project
folder containing a seated `.limen/limen.json` manifest or a direct target manifest
file, letting one workspace span mixed seated and central target layouts
without extra configuration. Relative entry paths resolve from the directory
holding the workspace manifest.

```json
{
  "targets": [
    { "path": "./recipe-box", "id": "recipe-box" },
    { "path": "../pantry-api/.limen/limen.json" }
  ]
}
```

The manifest conforms to workspace schema version `0.1.0` and forbids unknown
properties at both top and entry levels (see
[schemas.md#workspace-and-coordinate-schemas](schemas.md#workspace-and-coordinate-schemas)).

| Field | Required | Rules and default |
| :--- | :--- | :--- |
| `targets` | Yes | Non-empty array of target entry objects (at least one entry is required); preserves display order in coordinate output |
| `targets[].path` | Yes | Non-empty string giving a relative or absolute project folder containing a seated manifest or a direct target manifest file; relative paths resolve from the workspace folder |
| `targets[].id` | No | Expected target identifier string; when set, checked against the target's declared `id` |

## Checking a workspace

Validate a workspace manifest and every target it lists before coordinating:

```sh
lune run limen workspace check [<path>]
```

`<path>` may point to either a folder holding `limen-workspace.json` or a direct
workspace manifest file. When `<path>` is omitted, limen inspects
`limen-workspace.json` in the current working directory.

`limen workspace check` validates the manifest structure and confirms that every
entry resolves to a target, matches any expected `id`, has an existing checkout
directory, loads its active packs and document kinds, and declares a unique
target `id` across the workspace.

| Exit code | Meaning |
| :--- | :--- |
| `0` | The workspace manifest and every listed target are valid |
| `1` | Schema or target failure, including duplicate target ids, missing paths, id mismatches, missing checkouts, or pack and kind errors |
| `2` | Invalid usage, including unknown options, repeated options, or unexpected positional arguments (writes usage text to stderr) |

## Coordinating across targets

Inspect active work across a workspace or a single target with:

```sh
lune run limen coordinate [--format text | json] [--workspace <path>]
```

When `--workspace` is supplied, limen reads either `limen-workspace.json` inside
that folder or that direct manifest file. When `--workspace` is omitted, limen
checks only the current working directory for `limen-workspace.json` and does not
search parent folders, so running inside a nested project directory beneath a
workspace root reports that project alone rather than walking upward to an
enclosing workspace. If no `limen-workspace.json` exists in the current working
directory, `limen coordinate` falls back to single-target resolution, walking
upward for a seated `.limen/limen.json` manifest before checking central targets.

One broken checkout or missing path must not hide healthy targets from a
coordinator. When the workspace manifest itself is valid, `limen coordinate`
reports per-target load failures inline while still printing healthy targets in
workspace order and exiting `0`. Unlike `limen workspace check`, `limen coordinate`
does not reject duplicate target ids in a workspace file.

| Option or exit code | Default and behavior |
| :--- | :--- |
| `--format text \| json` | Defaults to `text`; selects plain text or single-line JSON output (report version `1`, coordinate schema version `0.1.0`) |
| `--workspace <path>` | Omitted by default; accepts a folder containing `limen-workspace.json` or a direct workspace manifest file |
| Exit `0` | Output rendered cleanly, including workspaces where individual targets fail to load |
| Exit `1` | The workspace manifest itself is invalid |
| Exit `2` | Invalid usage (unknown options, repeated options, or unexpected positional arguments, with usage text on stderr) or no workspace and no enclosing target found |

## What coordination reports

For each loaded target, `limen coordinate` inspects run storage, git ancestry,
queued briefs, and typed documents. Targets with no runs or queued briefs
succeed with empty sections.

- **Run discovery:** Coordination uses the shared target run query
  implementation: it scans an explicit runs directory if supplied, otherwise
  the `runs` folder under `LIMEN_HOME` when set, otherwise the user home limen
  `runs` directory combined with the workspace `runs` directory without
  duplicates. To avoid unnecessary disk reads across multiple targets, it
  inspects lightweight run views (manifest, checkpoint, and optional awaiting
  state) without loading full node records, deduplicates runs by non-empty run
  identifier across resolved directories, matches runs to each target by
  checkout path, manifest location, or target identifier and root, and sorts
  runs ascending by identifier.
- **Active runs (`running`):** Lists runs whose standing is `unfinished` or
  `client` (waiting on an agent client), along with any active node, brief
  identifier, attempt number, and start time. Stopped, failed, or canceled runs
  are omitted from coordinate output, and active runs cannot be distinguished
  from stalled or orphaned processes.
- **Human-gated runs (`waiting`):** Lists runs paused for a person, reporting
  the waiting node (defaulting to `unknown`), the question (defaulting to
  `awaiting answer`), the ready-to-run `resume` command, and any available
  options, brief identifier, and start time.
- **Accepted unlanded runs (`unlanded`):** Compares each accepted run's
  recorded integration head against the target's base branch using git
  ancestry, printing the branch, base, head commit, and merge command
  (defaulting to the recorded integration command or a fast-forward
  `git merge`). Guessing whether work landed without a verified commit SHA
  risks silently dropping unmerged changes, so accepted runs lacking a recorded
  integration head, missing their commit object, or naming an unresolvable base
  branch remain listed with a descriptive note for manual confirmation.
  Unlanded detection verifies git ancestry only and does not report dirty
  working trees, unpushed commits, or whether a merge will succeed without
  conflicts.
- **Queued briefs (`queued`):** Lists queued brief identifiers sorted
  ascending. Machine inspection cannot determine priority, readiness, or
  dependencies among queued briefs, so they appear only as alphabetically
  sorted identifiers.
- **Typed documents (`documents`):** Summarizes document totals by kind and
  derived status whenever a target's active packs declare document kinds.
  Targets whose active packs declare no kinds omit the `documents` field and
  text section completely so output stays uncluttered; targets whose packs
  declare kinds without matching documents report an empty `documents` array.
  To avoid needless repository scans, limen instantiates the status plug runner
  only when discovered documents actually use a status plug, and runs it in
  read-only mode so it never provisions local runtime helpers inside a target
  directory. In read-only mode, local status plugs whose target has not yet
  provisioned local runtime helpers cannot derive statuses until a writable
  command provisions them (see
  [documents.md#status-plugs](documents.md#status-plugs)).

## Text and JSON output

In default text mode (`--format text`), `limen coordinate` prints an optional
workspace header (omitted in single-target mode) followed by one block per
target containing sections for `running`, `waiting` (with a resume line),
`accepted not landed` (with a 7-character head commit and merge line),
`queued`, and optional `documents` totals (omitted when active packs declare no
kinds). Empty sections display `none`, and targets that fail to load appear as
inline error lines while healthy targets still print.

In JSON mode (`--format json`), `limen coordinate` emits a single-line JSON
object conforming to coordinate schema version `0.1.0` (see
[schemas.md#workspace-and-coordinate-schemas](schemas.md#workspace-and-coordinate-schemas)).
Modeling each target entry as an `ok`-discriminated union preserves schema
validity while letting callers inspect per-target health directly.

| Shape | Required fields | Optional fields and defaults |
| :--- | :--- | :--- |
| Report root | `version` (`1`), `targets` (array in workspace entry order) | `workspace` path string (omitted in single-target mode) |
| Loaded target | `ok` (`true`), `id`, `path`, `checkout`, `running`, `waiting`, `unlanded`, `queued` | `documents` array (omitted when active packs declare no kinds; empty array when kinds exist without documents); empty arrays when no runs or queued briefs exist |
| Failed target | `ok` (`false`), `path` (configured path), `error` (reason string) | `id` (omitted unless declared in the workspace entry or parsed from the target manifest prior to failure) |
| `running[]` | `id`, `standing` (`unfinished` or `client`) | `node`, `brief`, `attempt`, `started` |
| `waiting[]` | `id`, `node` (defaults to `unknown`), `question` (defaults to `awaiting answer`), `resume` | `options`, `brief`, `started` |
| `unlanded[]` | `id` | `brief`, `branch`, `base`, `head`, `merge` (defaults to recorded command or fast-forward `git merge`), `note` |
| `documents[]` | `kind`, `total` | `byStatus` map (omitted when no statuses derive) |

Workspace synchronization commands for cloning or pulling target repositories
and metadata are not built yet. A dedicated coordinator role and guide
consuming coordinate JSON are not built yet.
