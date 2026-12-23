# Guardrail plugs

Four repository guardrails ship as reusable, settings-driven plugs: **import
layering** (`layers`), **framework neutrality** (`neutrality`), **published
schema conventions** (`schema-conventions`), and **role ownership coverage**
(`ownership-coverage`). Every plug is framework-neutral and contains no
project-specific names, folder layouts, or baselines; repository-specific
configuration lives in JSON settings files so any repository can adopt the same
checks.

## Common invocation, settings, and exit codes

Each plug accepts an optional target directory, a version-1 workflow snapshot
file, or no arguments (inspecting the current working directory), alongside an
optional settings JSON path:

- **Snapshot input:** Must be a valid JSON object at version `1` carrying a
  non-empty worktree path.
- **Settings resolution:** Relative settings paths resolve inside the inspected
  repository or snapshot worktree and never fall back to Limen's installation
  root. Absolute settings paths are accepted.
- **No-settings behavior:** Invoking a plug without a settings file skips
  repository-specific checks, exits `0`, and states on line one that no
  settings were provided and no repository-specific checks ran.
- **Exit codes and output:**
  - `0` on pass or no-settings skip.
  - `1` on rule violations, printing a summary on line one followed by findings.
  - `2` on invalid input or configuration (invalid snapshot, missing settings
    file, malformed JSON, or invalid setting types).

## The four plugs

| Plug | Settings and flags | Defaults and behavior |
| :--- | :--- | :--- |
| `layers` | Optional settings JSON with `skip` (directory names), `extensions` (file extensions), and `rules` (`files` globs, optional `exclude`, `forbidAliases`, `forbidReach`, `exceptReach`, `allowReach`, `id`, and `reason`) | Defaults to inspecting the current directory with zero rules and exiting `0` with a no-settings notice. In settings, `skip` defaults to Git metadata, `extensions` defaults to Luau and Lua, `rules` defaults to empty, and omitted rule `id` values receive a numbered fallback; an empty `rules` list also exits `0`. Inspects imports through the shared specifier parser rather than raw line matching, catching both bare aliases and subpaths while omitting source line numbers. Under Limen's layering settings, `.limen` is skipped alongside version-control, scratch, and runs folders, standalone check packs (`versions` and `pins`) may not depend on private host aliases, and the published `@limen` helper API stays isolated from Limen's orchestration engine, gate runner, workspace tooling, harness adapters, and manifest loading internals |
| `neutrality` | Optional settings JSON with `groups` (or flat single-group `names`, `scope`, `exclude`, `allowed`, `allowedFor`), `strip` words, `commentPrefixes`, `exampleMarks`, fallback `against` ref, and `baseline` counts, plus optional `--against <ref>` Git-reference flag | Defaults to inspecting the current directory with empty rules and exiting `0` (empty lists and baseline, `--` comments, example phrases `e.g.`, `for example`, and `such as`, and no `against` ref). Scans tracked files, untracked non-ignored files, and snapshot-listed changes in Git repositories (or walks directories outside Git), skipping Git metadata, local runtime folders, and the active settings file when it lies inside the scanned root. Normalizes CRLF line endings before scanning, strips configured standalone self-names first, matches configured words as case-insensitive whole words bounded by alphanumeric and underscore characters, and ignores comment lines carrying configured example phrases unless disabled for a group. Baseline counts must be non-negative integers; violations occur when matches exceed the baseline, when stale baseline counts exceed actual matches, or when the baseline grows relative to the comparison Git ref. Resolves the comparison ref in order: CLI `--against`, snapshot base commit, then settings `against`. Baseline growth checking runs only for relative settings paths; absolute paths or missing reference baselines skip growth checks silently |
| `schema-conventions` | Optional settings JSON with `dir` naming the published schema directory to validate against published schema conventions and its glossary | Defaults to inspecting the current directory with no schema directory (exiting `0` with a no-settings notice); omitting or emptying `dir` also skips checks. Treats a missing configured schema directory as a rule violation (exit `1`) rather than a configuration error (`2`) |
| `ownership-coverage` | Optional settings JSON with `pack` (pack directory path) and optional `target` identifier | Defaults to inspecting the current directory with no pack configured (exiting `0` with a no-settings notice); omitting or emptying `pack` skips validation and exits `0`. Loads packs without personal layer composition, exits `1` if pack loading fails, and defaults `target` to the loaded pack identifier when omitted. Inspects git-tracked files and, given a version-1 snapshot with pending worktree changes, adds newly created untracked files and removes deleted files before verifying every file has exactly one owner |

## Neutrality groups and repository settings

Different categories of terms require different scopes, exemptions, and
baselines. Neutrality settings accept a `groups` array so one file can separate
project names, client names, and toolchain names under distinct rules. Flat
single-list settings are also supported and evaluate as a single group built
from top-level `names`, `scope`, `exclude`, `allowed`, and `allowedFor`.

| Field | Default | Rules |
| :--- | :--- | :--- |
| `groups` | Single group from top-level `names`, `scope`, `exclude`, `allowed`, and `allowedFor` | Optional array of group objects, each holding `id`, `names`, and optional `scope`, `exclude`, `allowed`, `allowedFor`, `strip`, `commentPrefixes`, and `exampleMarks` |
| `group.scope` | All candidate files | Optional list of file, directory, or glob patterns restricting scanned paths |
| `group.exclude` | Empty list | Optional list of file, directory, or glob patterns omitted from scanning |
| `group.allowed` | Empty list | Optional list of path or glob patterns permitting matched words, expanding `{name}` to the matched word |
| `group.allowedFor` | Empty map | Optional map from word (case-insensitive) to path or glob patterns permitting that word, supporting `{name}` |
| `group.exampleMarks` | Inherits top-level `exampleMarks`, falling back to built-in example markers | Optional list of phrases exempting comment lines as examples; an empty list disables comment exemptions for the group |

Matching is case-insensitive and bounded to whole words around alphanumeric and
underscore characters, avoiding false positives inside longer identifiers.
`allowedFor` complements generic `{name}` patterns when a client alias,
executable name, or internal folder lives inside an owning client pack whose
directory name differs from the matched word. The scanner automatically
excludes the active neutrality settings file whenever its resolved path sits
inside the scanned repository root.

Limen's own neutrality settings define three groups:

- **`projects`:** Scans every file, documentation included, with `exampleMarks`
  set to an empty list so a project name cannot appear even in an example, and
  requires an empty baseline.
- **`clients`:** Scans every file outside `README.md` and `docs/`, where the
  bundled client packs are named, with the same empty `exampleMarks` and
  baseline, and permits each client's names and aliases only inside its own
  client pack; client jargon such as the two-word phrase `slash commands` is
  matched while the plain word `slash` remains allowed so client-neutral
  instructions can describe path separators.
- **`toolchains`:** Scans `src/`, plugs, `workflows/`, `schemas/`, and
  `packs/base/` against a shrinking baseline.

## Shared neutrality module, wrappers, and sprint override

Core neutrality scanning, counting, comparison, baseline validation, pruning,
and encoding live in a shared pure convention module with no runtime I/O or
harness dependencies, reused by the `neutrality` plug, wrapper helpers, and
tests. It exports defaults `DEFAULT_COMMENT_PREFIXES` (`--`) and
`DEFAULT_EXAMPLE_MARKS` (`e.g.`, `for example`, `such as`), types `File`,
`Hit`, `Counts`, `Config`, and `Group`, baseline helpers `count`, `compare`,
`prune`, `validateBaseline` (treating `nil` as empty), and `encodeBaseline`,
plus these group and scanning interfaces.

| Interface | Signature | Behavior |
| :--- | :--- | :--- |
| `neutrality.matchesPath` | `(pattern: string, path: string) -> boolean` | Tests whether a file path matches a single file, directory, or glob pattern |
| `neutrality.matchesAny` | `(patterns: optional list of strings, path: string) -> boolean` | Tests whether a file path matches any pattern in the list |
| `neutrality.groups` | `(config: Config) -> list of Group` | Resolves configured `groups` or wraps flat top-level settings as one group |
| `neutrality.inScope` | `(group: Group, path: string) -> boolean` | Checks whether a candidate file path falls within a group's `scope` and outside its `exclude` list |
| `neutrality.scan` | `(files: list of File, config: Config) -> list of Hit` | Scans candidate files across all resolved groups and returns every unpermitted whole-word hit |
| `neutrality.encodeSettings` | `(settings: table, baseline: Counts) -> string` | Serializes a neutrality settings table and baseline counts into deterministic JSON |

Two wrapper scripts delegate to the `layers` and `neutrality` plugs:

- **`scripts/check-imports`:** Accepts an optional repository directory
  (defaulting to the current working directory) and invokes `layers` with local
  Limen layer settings inside the inspected directory when present, falling back
  to the framework installation's bundled settings.
- **`scripts/check-neutrality`:** Accepts an optional repository directory
  (defaulting to the current working directory), optional `--against` Git ref
  (defaulting to `main`), and optional `--prune` flag (off by default),
  preferring local Limen neutrality settings when present and falling back to
  bundled settings. `--prune` rewrites the full neutrality settings JSON with
  deterministic formatting via `neutrality.encodeSettings` before invoking the
  plug. Its helper loads names and scopes lazily from Limen's neutrality
  settings, and its baseline decoder accepts either a full settings object or a
  bare count map with integer validation.

The `limen` pack registers a sprint workflow override extending `sprint` that
appends `layers`, `neutrality`, `schema-conventions`, and `ownership-coverage`
as gates on `implement` with explicit verification claims and `review` routing
on failure. The base `sprint` workflow does not include these gates.

## Limitations and open boundaries

- Packaging the four guardrail plugs into seatable packs is not built yet; they
  are hosted directly in the framework and wired through `limen`'s sprint
  override.
- Static type analysis (`scripts/analyze`) stays a target standing check rather
  than a reusable plug because repositories use different type checkers.
- Baseline pruning is available through `scripts/check-neutrality --prune`
  rather than directly on the `neutrality` plug.
- Neutrality baseline growth checks against Git history do not run when an
  absolute settings path is given.
- Forbidden alias findings from `layers` omit source line numbers because
  checking uses the shared import specifier parser.
- `README.md` and `docs/` stay excluded from Limen's `clients` group because
  bundled client pack names appear in documentation.
- Extending toolchain neutrality enforcement beyond core framework, workflow,
  schema, base pack, and plug areas is not built yet.
