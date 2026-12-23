# Targets

A target describes one repository that Limen runs workflows against: its checkout
path, pack, external pack sources, worktree location, per-launcher model
defaults, tool directories, setup steps, standing checks, seated packs,
planning layout, and integration strategy.

## Initializing a new target

`limen init` drafts a target manifest and a project-local pack directly inside a
repository's hidden `.limen/` folder from the files git tracks there:

```sh
lune run limen init <repository> [--id <identifier>]
```

Drafted files always go inside `<repository>/.limen/`. `--id` defaults to a
lowercase hyphenated slug derived from the repository directory name.

Initialization requires both a valid git working tree (where git can list
tracked files and resolve the repository's local git exclude path) and the
shared `base` pack at Limen's installation root; missing either fails
initialization. Re-running `limen init` on an already initialized repository is
refused without overwriting if either `.limen/limen.json` or the drafted local pack
directory already exists.

What `limen init` writes inside `<repository>/.limen/`:

- **Target manifest (`.limen/limen.json`):** Declares `id`, a relative local `pack`
  reference pointing to the drafted local pack named after the target id,
  `integrate` defaulting to `branch`, detected `setup` steps and standing
  `checks` (omitting `checks` when none are detected), and `review` notes.
  Because the manifest lives inside the checkout itself, it omits `path`.
  Detected commands include `cargo test` for a `Cargo.toml`, the `test`,
  `build`, and `lint` scripts from a `package.json` at the root or one folder
  down (using the package manager named by its lockfile), and `rokit install`
  in `setup` before them for a `rokit.toml`.
- **Local pack:** Extends the installed shared `base` pack version and outputs
  only `id`, `version`, `extends`, `roles`, and `review`. Its roles partition
  all tracked files so every tracked file has one owner, assigning `docs/` and
  top-level Markdown files to `technical-writer` and remaining tracked files to
  `engineer`. Each drafted file lists items for human review in `review`, which
  `limen validate` prints.
- **Local git exclude entry:** Appends a `.limen/` exclusion rule to the
  repository's local git exclude file when no matching rule (with or without
  leading or trailing slashes) is already present, inserting a leading newline
  first if the file lacks a trailing newline. Tracked ignore files such as
  `.gitignore` are never created or modified, keeping `git status` clean.

Limen's own repository is the only target hosted centrally, at `targets/limen.json`
(pinned to `limen@0.2.0`), with its pack in `packs/limen/` alongside `packs/base/`,
bundled client packs, and seatable packs such as `versions` and `pins`. External projects
keep their target and pack inside their own `.limen/` folder. Limen's standing `checks` run its analyzer, import check, and tests (running both
test suite checks concurrently with four workers apiece); its pack overrides
`sprint` to run the four guardrail plugs (`layers`, `neutrality`,
`schema-conventions`, and `ownership-coverage`) on `implement` with failures
routing to `review` (see [plugs.md](plugs.md)); its writer may not read source
files; and its planning lives in its ignored `.artifacts/` directory.

## Project-local targets

Projects declare themselves inside their own checkout at `.limen/limen.json` beside
a project-local pack, storing nothing in Limen itself. A project's `.limen/` folder
can be versioned as its own repository with `.limen/local/` as the sole
disposable, rebuildable directory to git-ignore; authored configuration
(`.limen/limen.json`), project packs (including `.limen/packs/`), seat document
folders (`.limen/seats/`), and `.limen/limen.lock`
stay outside `.limen/local/` so teams version them together. Target schema version `0.10.0` supports optional `path`, `./`-prefixed local
pack paths, single-pack and multi-pack library `sources`, per-launcher
`models`, bundled and sourced `seats` (with per-seat `off` exclusions), project
tool directories in `bin`, and concurrent standing `checks`:

- **`target.path`:** Optional inside `.limen/limen.json` (defaulting to the
  directory enclosing `.limen`, and resolved relative to that directory when
  set). Standalone target files stored elsewhere require an explicit `path`.
- **`target.pack`:** Required with no default. Accepts a flat `<id>@<version>`
  reference, a library-qualified `@<library>/<pack>@<version>` reference
  (splitting on the final `@` and forbidding `@limen`), or a `./`-prefixed
  relative path under `.limen`. Flat references resolve offline from
  `.limen/local/packs/<id>/` via `.limen/limen.lock` when that pack id is declared in
  `target.sources`, or from Limen's bundled `packs/` folder otherwise; library
  references resolve offline from `.limen/local/packs/@<library>/<pack>/` via
  `.limen/limen.lock`, require a matching `@<library>` entry in `target.sources`
  even when `target.sources` is otherwise absent, and never resolve as bundled
  packs. A local pack path must start with `./`, use forward slashes only,
  contain non-empty segments with no `.`, `..`, backslash, trailing slash, or
  Windows drive-letter prefix, and stay outside `.limen/local/` (enforced
  case-insensitively on normalized paths during both installation and pack
  loading, even when no external `sources` are declared) so authored packs are
  never lost when `.limen/local/` is wiped. Local `./` packs do not pin a version
  on the target manifest, though their `extends` entries resolve and
  version-check recursively against installed packs declared in
  `target.sources` and Limen's bundled `packs/` folder, while also allowing
  direct extensions to resolve an unlocked sibling pack directory (and probing
  a sibling folder matching the bare pack name with matching `@<library>/<pack>`
  id and version inside local library checkouts). Direct sourced target packs
  likewise resolve transitive sourced and bundled extensions during
  `limen install` and offline loading.
- **`target.sources`:** Optional map (empty when omitted) linking flat pack
  `<id>` keys (single-pack repositories) or `@<library>` keys (multi-pack
  library repositories, without a pack segment and forbidding `@limen`) to git
  URLs or repository paths (absolute or relative to `.limen`). Every unbundled
  flat pack and every library pack reached directly or transitively from
  `pack`, local pack `extends`, or `seats` must have a matching `<id>` or
  `@<library>` entry here (even when `target.sources` is otherwise absent for a
  library pack); individual packs cannot declare sources for their
  dependencies. Running `limen install <target dir>` resolves exact `v<version>`
  tags (for flat sources) or `<pack>/v<version>` tags (for library packs)
  remotely before shallow cloning once per repository and resolved commit,
  verifies manifest ids (requiring `@<library>/<pack>` for library packs) and
  versions, unpacks packs into `.limen/local/packs/<id>/` or nested
  `.limen/local/packs/@<library>/<pack>/`, writes an isolated copy of the
  published `@limen` helper modules beside a host-managed Luau alias
  configuration inside `.limen/local/`, writes `.limen/limen.lock` directly inside
  `.limen/` (including the optional `tag` field on library pack entries) for
  strictly offline resolution, and prunes any matching folder in `.limen/packs/`
  whose `pack.json` declares a locked identifier and does not overlap the
  target's own pack (see
  [packs.md#external-pack-sources](packs.md#external-pack-sources)). Wiping
  `.limen/local/` breaks offline resolution until `limen install` runs again, and
  offline resolution never falls back to `.limen/packs/`.
- **`target.models`:** Optional map (absent by default) associating valid
  launcher identifiers with non-empty model name strings. Because model
  identifiers are client-specific and cannot be inferred across clients, this
  map lets a target set a fallback model per launcher whenever neither an
  explicit resume override nor a matching run `model` input applies, leaving
  unlisted launchers on the client's own default (see
  [sprint.md#launchers](sprint.md#launchers)). Empty string values are
  rejected, while an empty `models` map is permitted.
- **`target.seats`:** Optional map seating bundled packs (`limen/<pack-id>`),
  externally sourced flat packs (bare `<pack-id>` declared in
  `target.sources`), or externally sourced library packs (`@<library>/<pack>`
  whose `@<library>` is declared in `target.sources`, forbidding `@limen/<pack>`)
  without copying pack files into tracked repository directories; each seat may
  include an optional `off` list naming guides, checks, or paired
  guide-and-check parts to exclude after layer composition, and sourced seat
  packs also resolve transitive sourced and bundled extensions during
  `limen install` and offline loading (see
  [packs.md#seated-packs](packs.md#seated-packs)). Document kinds declared by
  the target's primary pack and all seated packs load and resolve together into
  one registry so kinds can specialize across the primary pack and any seated
  packs regardless of seat key order (even when a seat excludes guides or
  checks through `off`), harmonizing identical definitions from shared layers
  by version and content digest while failing target loading on conflicting
  versions or digests, inactive base packs, multi-pack cycles, or invalid
  cross-pack specializations. Each active seat can also store typed Markdown
  documents in a matching subfolder under `.limen/seats/` (including nested
  `.limen/seats/@<library>/<pack>/` for seated library packs, or under
  `<checkout>/.limen/seats/` for standalone target files stored elsewhere) with
  no version segment, and seat `off` exclusions never suppress seat documents
  (see [documents.md](documents.md)).
- **`target.bin`:** Optional non-empty list of project tool directories
  prepended to the executable search path in worktrees and restricted silos
  (see [Tool directories](#tool-directories)).

### Discovery and run persistence

Starting from a brief or supplied project directory, Limen walks upward through
parent folders for the closest `.limen/limen.json`, falling back to Limen's
`targets/` folder by identifier when none exists above:

- Upward traversal skips any `.limen` folder lacking `limen.json`, so per-run
  metadata folders inside worktrees never mask an ancestor project manifest.
- At brief intake, Limen checks that the discovered `.limen/limen.json`'s `id`
  matches the brief's `target`, refusing mismatches and reporting both ids
  during workflow intake and launcher lookup.
- Limen records the resolved target location on the run at brief intake so later
  nodes, checks, launcher lookups, and resumes reuse it without walking upward
  from a worktree (where git-ignored `.limen` folders do not exist).
- If a run's stored target location moves or disappears before resume, resuming
  stops with an error naming that missing location rather than falling back to
  `targets/`. Runs whose state omits a stored target location fall back to
  `targets/` by target identifier.

### CLI target resolution

CLI commands run without a brief accept a project directory containing
`.limen/limen.json` alongside target identifiers and standalone target files.

| Interface | Signature | Default and behavior |
| :--- | :--- | :--- |
| `.limen/limen.json` | Project-local target JSON document (schema `0.10.0`) in a checkout's `.limen` folder | Optional; when absent upward, falls back to Limen's `targets/` folder by id |
| `target.path` | Relative path string; optional inside `.limen/limen.json` (relative to enclosing folder), required in standalone target files | Directory enclosing `.limen` when omitted inside `.limen/limen.json` |
| `target.pack` | Pinned `<id>@<version>` or `@<library>/<pack>@<version>` reference (forbidding `@limen`) or `./`-prefixed relative path under `.limen` outside `.limen/local/` | Required; no default. Relative `./` paths pointing inside `.limen/local/` are refused case-insensitively during installation and pack loading even when `sources` is omitted; library packs require a matching `@<library>` entry in `target.sources` and never resolve as bundled packs; both local and direct sourced target packs resolve transitive sourced extensions during install and offline loading |
| `target.sources` | Optional map from flat pack `<id>` or library key `@<library>` (without a pack segment; `@limen` forbidden) to a non-empty single-line git URL or repository path trimmed of outer whitespace | Empty when omitted (flat packs resolve as bundled or local packs; library packs always require an `@<library>` entry); required for every unbundled pack reached directly or transitively. Non-URL backslashes normalize to forward slashes and relative paths resolve from `.limen` |
| `target.models` | Optional map from valid launcher identifier keys to non-empty model name strings | Absent by default (falls back to client default unless overridden by a resume override or matching run `model` input); empty maps are permitted, while empty string values are rejected |
| `target.seats` | Optional map keyed by `limen/<pack-id>` (bundled), bare `<pack-id>` (declared in `target.sources`), or `@<library>/<pack>` (`@<library>` declared in `target.sources`; `@limen/<pack>` forbidden) to `{ version, settings, off?, notes? }` | Omitted or empty seats no packs; bundled and sourced seats, including transitive sourced extensions, resolve strictly offline without personal layers, optional non-empty `off` lists exclude named guides, checks, or paired parts after composition without suppressing document kinds or seat documents, and each active seat can store typed Markdown documents under `.limen/seats/<seat-key>/` (including nested `.limen/seats/@<library>/<pack>/`) |
| `limen init` | `init <repository> [--id <identifier>]` | Identifier defaults to a lowercase hyphenated slug of the repository folder name; writes `.limen/limen.json` and a local pack extending `base` inside `.limen/`, appends `.limen/` to local git exclude without touching tracked ignore files, and refuses to overwrite existing files |
| `limen install` | `install <target dir>` | No default; requires a target directory. Recursively fetches direct and transitive sourced packs reached from `pack`, local pack `extends`, or `seats` from exact `v<version>` tags (flat sources) or `<pack>/v<version>` tags (library sources) using `target.sources` and Limen's built-in bundled packs, resolves exact tags remotely before shallow cloning once per repository and resolved commit, stages under short numbered directories with git long-path support, rejects plain or sibling tags on library repos, missing sources, flat manifest ids in library directories, version conflicts, relative `./` pack paths inside `.limen/local/`, path overlaps (identical, ancestor, or descendant, case-insensitively) between `.limen/local/packs/` and the target's own relative pack directory, and cycles without altering disk state, deduplicates matching diamonds, validates and hashes atomically, unpacks into `.limen/local/packs/<id>/` or nested `.limen/local/packs/@<library>/<pack>/` without git metadata, writes an isolated `@limen` helper API copy beside a host-managed Luau alias configuration inside `.limen/local/`, writes `.limen/limen.lock` directly inside `.limen/` sorted by pack id with optional `tag` on library entries (or leaves a missing lock absent and clears an existing lock to an empty `packs` object when no sourced packs are referenced), and prunes matching folders in `.limen/packs/` only when a locked entry matches their `pack.json` identifier without overlapping the target's own pack |
| `limen catalog` | `catalog [--packs <directory>]... [--target <directory-or-id>] [--pack <pack-or-qualified-id>] [--format markdown \| json]` | Defaults to Markdown covering bundled packs and their document kinds with no target section; `--packs` is repeatable to scan extra directories, `--target` adds the target's authored local packs (including `.limen/packs/`, tagged `target-local`) and lock-verified installed packs inside `.limen/local/packs/` (tagged `target-installed`, omitting unlocked, tag-mismatched, partial, or tampered folders) plus its validation-order layers and seats, `--pack` filters by exact `@<library>/<pack>` or bare `<pack>` (prioritizing active target packs when `--target` is passed and falling back to all discovered packs only when none match in the target, failing with sorted qualified candidates on collision), and `--format` selects `markdown` or `json` (see [packs.md#pack-catalog](packs.md#pack-catalog)) |
| `limen validate` | `validate <pack-folder \| target-json \| project-folder> [--files <list>]` | Validates a directory as a target only when `.limen/limen.json` sits directly inside it; otherwise validates it as a pack without walking upward. Pack validation eagerly audits every declared document kind (front matter schemas, referenced assets, and specialization chains), resolves central targets from Limen's installation root and tolerates a missing central `targets/`. Target validation gathers the primary pack and all seated packs together before resolving document kinds (checking cross-pack specialization, multi-pack cycles, inactive base packs, version mismatches, and conflicting definitions), composes and verifies direct and transitive sourced pack layers and seats strictly offline from `.limen/local/packs/` against `.limen/limen.lock` digests, recorded commits, and library `tag` entries without falling back to `.limen/packs/`, refusing absent, wiped, partial, outdated, tag-mismatched, or altered direct or nested installs (including copies kept in `.limen/packs/`) with a single error prompting `limen install`, and rejects missing packs, missing guides, unknown seat `off` exclusions, relative `./` pack paths inside `.limen/local/`, unsupported namespaces, `@limen` library references, undeclared bare or library seat keys, id mismatches, version mismatches naming both versions, and incompatible `requires.limen` helper API ranges across direct, extended, personal, and seated packs |
| `limen scope check` | `scope check [id \| target-json \| project-folder] [--files <list>] [--pack <folder>]` | Without a target argument, checks only central targets in Limen's `targets/` folder (`targets/limen.json`) and skips external project checkouts |
| `limen brief check` | `brief check <brief-file> --target <id, target file, or project directory>` | No default; `--target` is required |
| `limen commits check` | `commits check <git-range> --target <id, target file, or project directory>` | No default; `--target` is required |
| `limen checks` | `checks <id, target file, or project directory> --checkout <worktree-directory>` | No default; both target and `--checkout` are required; refuses running directly inside the project's primary checkout |
| `limen docs list` | `docs list <target> [--kind <id>] [--format text \| json]` | Defaults to `text` with no kind filter. Lists typed Markdown documents across the default document root and active seat folders under `.limen/seats/` (including nested `.limen/seats/@<library>/<pack>/`), sorted lexicographically by logical identifier (unprefixed for default-root documents and `<seat-key>/<relative-path>` for seat documents), as tab-separated identifier, kind (annotated inline with its nearest foreign ancestor when inherited from an external pack), version, optional derived status word (omitted for kinds without a status plug), and optional title, or prints version-1 JSON matching the published documents output schema (version `0.3.0`, with optional `baseKind`, and `problems` and `notices` omitted). `--kind` filters polymorphically across descendant kinds (including cross-pack descendants) and accepts `@<library>/<pack>/<kind>`, `<pack>/<kind>` (including bare pack shorthand when unambiguous among active packs, failing with sorted qualified candidates on collision even if only one colliding active pack defines that kind), or unambiguous bare `<kind>` (see [documents.md](documents.md)) |
| `limen docs show` | `docs show <target> <document> [--format text \| json]` | Defaults to `text`; requires a target and a document reference resolved against exact active seat key prefixes longest key first (including `@<library>/<pack>/`) and unambiguous bare pack shorthand `<pack>/<doc>` (failing with sorted qualified candidates on collision) before checking default-root, checkout-relative, configuration-relative, and direct paths (untyped Markdown files lacking `kind` fail inspection). Displays path, kind, optional `base` row (naming the nearest foreign ancestor when inherited from an external pack), version, optional title, optional key, optional derived status with parenthesized detail, fields, optional cross-root resolved references, and level-2 headings (omitting base, key, status, and references when absent), or prints version-1 JSON matching the published documents output schema (version `0.3.0`, with optional `baseKind`, and `problems` and `notices` omitted) |
| `limen docs check` | `docs check <target> [--kind <id>] [--format text \| json]` | Defaults to `text` with no kind filter, skipping status plugs during text-mode checks. Validates schemas, sections, key uniqueness, cross-root references, per-root relative Markdown body links, forbidden written `status` fields, seat kind ownership, and seat folder matching across the full document corpus with polymorphic `--kind` filtering (accepting full library-qualified ids, `<pack>/<kind>` shorthands, or unambiguous bare kinds); prints `notice: ...` lines for kind-bearing seats lacking a seat folder and exits `0` when no problems exist (even with notices) or `1` when any problem exists. Passing `--format json` runs status plugs and emits version-1 JSON (schema version `0.3.0`) including top-level and per-document `problems` arrays and an optional top-level `notices` array (omitted when empty) |
| `limen docs import` | `docs import <target> <folder> --as <kind> [--to <seat>] [--dry-run]` | Required target, source folder (resolved directly or relative to the target checkout), and single `--as` kind (accepting `@<library>/<pack>/<kind>`, `<pack>/<kind>` including bare pack shorthand, or unambiguous bare `<kind>`); `--to` defaults to the sole active seat declaring that kind or a base kind it specializes and accepts an exact seat key or an unambiguous bare pack name `<pack>` (failing with sorted qualified candidates on collision), and `--dry-run` defaults to `false`. Converts legacy Markdown files through the kind's direct or inherited `import` plug (or built-in front matter envelope injection), validates candidates iteratively with full `docs check` rules against existing target documents and batch peers, preserves relative paths inside the seat folder without modifying sources or overwriting existing destinations, prints a sorted plain-text report (identical with `--dry-run`; rejects `--format` and `--kind`), and exits `0` when zero files fail or `1` on any failure (see [documents.md#importing-legacy-documents](documents.md#importing-legacy-documents)) |
| `limen notes` | `notes <for \| check \| baseline> <id, target file, or project directory> [path] [--notes <folder>]` | Uses the target's configured notes directory unless `--notes` overrides it |
| `limen queue run` | `queue run --target <id, target file, or project directory>... --parallel <count> --launcher <launcher-id>` | No default; at least one `--target` is required |
| `limen runs` | `runs [--target <id or directory>]` | `--target` omitted by default; infers the target from a seated `.limen/limen.json` above the working directory, a matching central target checkout, or the sole central target, exiting with status `2` when missing or ambiguous. Checks recorded directories, active git worktrees, and `~/.limen/worktrees/<target-id>/<run-id>` when home is available, tolerating missing `USERPROFILE` and `HOME` without error |
| `limen runs prune` | `runs prune [--target <id or directory>]` | Uses the same target resolution as `limen runs`; retires worktrees of ended runs and removes merged local `limen/` branches lacking worktrees, printing a notice and exiting `0` when nothing needs pruning or `1` if any retirement or deletion fails |
| `limen runs open` | `runs open <run-id> [--target <id or directory>]` | No default run id; `--target` is omitted and used only when resolving an orphan `limen/` branch with no matching run record. Reuses the run's recorded worktree directory when present or derives `~/.limen/worktrees/<target-id>/<run-id>` (or checkout-relative `target.worktrees`) via the runtime environment, exiting with status `2` if home resolution fails without a `target.worktrees` override, or if the branch is missing, already checked out elsewhere, the destination directory exists, or the run lacks target checkout and worktree details |
| `limen workspace check` | `workspace check [<path>]` | Read-only validation defaulting to `limen-workspace.json` in the current working directory when `<path>` is omitted; `<path>` accepts a folder or direct manifest file. Exits `0` when valid, `1` on schema or target errors (including duplicate target ids, missing paths, id mismatches, missing checkouts, or pack and kind errors), and `2` on invalid usage (see [workspaces.md](workspaces.md)) |
| `limen coordinate` | `coordinate [--format text \| json] [--workspace <path>]` | Strictly read-only inspection defaulting to `text` format and checking only the current working directory for `limen-workspace.json` without searching parent folders before falling back to single-target resolution (walking upward for a seated `.limen/limen.json` before checking central targets). Exits `0` on rendered output (reporting per-target load errors inline), `1` on an invalid workspace file, and `2` on invalid usage or missing workspace and target (see [workspaces.md](workspaces.md)) |

Placing other rebuildable artifacts inside `.limen/local/` (such as cached data
and run exchange artifacts), nested git repositories under
`.limen`, separate charter and scope files, automatic external project discovery
in no-argument `limen scope check`, and upward `.limen/limen.json` lookup from
subdirectories in `limen validate` are not built yet.

## Worktrees

By default, Limen places each run's git worktree under
`~/.limen/worktrees/<target-id>/<run-id>` and automatically creates any missing
parent folders. Keeping default worktrees inside a dedicated directory under
the user's home folder avoids cluttering parent project directories and
editors while keeping every target's runs grouped by target identifier.

To locate the user's home directory, Limen checks `USERPROFILE` first and falls
back to `HOME` only when `USERPROFILE` is unset or blank. `USERPROFILE` takes
priority over `HOME` on every platform whenever both hold non-empty values.
If both variables are unset or blank and the target declares no `worktrees`
override, worktree creation and unrecorded or orphan run opening fail without
creating any directory, citing both variable names and advising you to set
either variable or configure `target.worktrees`. Refusing missing home
variables rather than guessing a fallback prevents runs from creating worktrees
in an unintended location. Run listing (`limen runs`) tolerates missing home
variables without error, inspecting active git worktrees and any worktree
directory already stored in run state so you can still inspect active and
recorded runs in minimal environments.

Setting `worktrees` on a target overrides the home default so a project can
choose its own worktree layout and run even when home environment variables
are unavailable. The value is a checkout-relative path template string whose
`{id}` placeholder expands to the target identifier, always joined against
the checkout directory rather than expanded from a tilde or treated as an
absolute root. Setting `worktrees` to an empty string counts as configured
rather than omitted and resolves to the checkout directory itself. Absolute
paths and tilde expansion in `target.worktrees` are not built yet.

Runs whose persisted state already records a worktree directory continue
operating in that directory untouched across steps (including handoff-only
steps that start with empty shared state, which read persisted run state for
a recorded worktree before deriving the default location) and when reopened
with `limen runs open`. Runs lacking a recorded worktree directory and orphan
`limen/` branches without a `target.worktrees` override resolve under
`~/.limen/worktrees/<target-id>/<run-id>`.

Upward ancestor hazard checks normalize home-expanded client configuration
folder paths and treat home-based worktrees and temporary workspaces
identically. Because Windows system temporary folders reside inside the
operating system user profile even when `HOME` and `USERPROFILE` point
elsewhere, `workspace.upwardOf` expands tilde-prefixed client configuration
locations against both the active home and the Windows OS profile formed from
`HOMEDRIVE` concatenated with `HOMEPATH`, deduplicating matches
case-insensitively and keeping the unexpanded entry when neither is set.
Declared client configuration directories inside those locations pass, whereas
stray client instruction files fail the check and remove the newly created
worktree.

| Interface / Field | Signature | Default and behavior |
| :--- | :--- | :--- |
| `target.worktrees` | Optional checkout-relative path template string with `{id}` replaced by the target identifier | Omitted by default, resolving the target root to `~/.limen/worktrees/<target-id>` (each run at `~/.limen/worktrees/<target-id>/<run-id>`) via `USERPROFILE` then `HOME`. When set, takes precedence over the home default even without home variables, always joins against the checkout directory without tilde expansion or absolute-root handling, and treats an empty string as configured (resolving to the checkout directory itself) |
| `USERPROFILE` and `HOME` | Environment variables inspected in priority order (`USERPROFILE` before `HOME`) to locate the user home directory | No fallback directory when both are unset or blank; worktree creation and unrecorded or orphan run opening fail with an error citing both names unless `target.worktrees` is configured, while `USERPROFILE` wins whenever both are non-empty on any platform |
| `workspace.worktreesOf` | Takes a checkout directory string, a target record containing `id` and optional `worktrees`, and an optional environment lookup callback | Resolves to `<home>/.limen/worktrees/<target-id>` when `target.worktrees` is omitted, returning the normalized worktrees root string or `nil` paired with an error message. Callers that omit the environment lookup callback cannot resolve the home default and receive `nil` paired with an error unless `target.worktrees` is set |
| `workspace.upwardOf` | `(launchers: map of launcher definitions, env?: lookup function) -> (list of upward names, list of config directories)` | Aggregates upward instruction names and client configuration directories across `launchers`, expanding tilde-prefixed configuration entries against both the active home and the Windows OS profile (`HOMEDRIVE` plus `HOMEPATH`) when available, deduplicating case-insensitively, and preserving the unexpanded entry if neither is set |
| `worktree` node | Deterministic workflow step resolving the target worktrees root via the tool environment lookup | Creates missing parent folders and opens the per-run worktree at `~/.limen/worktrees/<target-id>/<run-id>` when `target.worktrees` is omitted, or under the checkout-relative `target.worktrees` root when set; fails without creating anything when home resolution fails |
| `runs.open` | Run operation attaching to or recreating a run's worktree | Uses the recorded worktree directory when present; otherwise derives `~/.limen/worktrees/<target-id>/<run-id>` (or checkout-relative `target.worktrees`) via the runtime environment, returning `nil` paired with an error if default home resolution fails |
| `runs.list` | Run listing operation querying the runtime environment when checking default worktree locations | Checks recorded directories, active git worktrees, and `~/.limen/worktrees/<target-id>/<run-id>` when home is available; tolerates unset or blank `USERPROFILE` and `HOME` without error |

## Setup, environment, fetch, and checks

A target manifest's top-level `setup` (optional; omitted when no setup steps
run) holds the steps a checkout needs before commands run, such as installing
dependencies. Each setup step requires `cwd` and `run` with optional `paths`,
and target validation rejects the `concurrent` property on setup entries
because setup actions often modify shared workspace files or rely on earlier
steps completing. Concurrent execution of target setup commands is not built
yet. A shared workspace helper in `src/workspace/` executes both setup and
standing checks across sprint worktrees and manual `limen checks`, forwarding
`env` (with `{worktree}` expanded to the worktree directory) and applying glob
`paths` filtering.

Setup steps run in declared order and halt on the first non-zero exit,
capturing at most the trailing 40 lines of combined stdout and stderr scanned
backward from the end of each stream. When a run directory is configured, each
executed setup step during initial setup or `commands` gate reruns writes full
verbatim stdout and stderr to `logs/<node>-<attempt>-<n>.log` inside the run
directory, records its exit code and relative log location on the step result,
and appends a parenthesized log pointer to failing summaries and feedback,
while skipped steps produce no log file (see
[workflows.md#command-logs](workflows.md#command-logs)). How `paths` filters a
step depends on when setup runs. During initial sprint setup,
steps without `paths` always run and steps with `paths` run when their globs
match any tracked file the brief's role owns. Before evaluating verification
commands in the `commands` gate, only steps declaring `paths` that match a file
edited during the attempt (either uncommitted worktree edits or attempt
commits) re-execute in the worktree using the worktree environment. Keeping
pathless steps to initial setup avoids repeating one-off bootstrap work on
unrelated edits while still refreshing installed dependencies whenever an
attempt changes a manifest or lockfile. During manual `limen checks`, nothing is
skipped.

Any setup step that leaves git-visible modifications fails the run or gate so
setup side effects are never mistaken for agent work. Around `commands` gate
reruns, Limen compares git-visible non-ignored statuses and file content hashes
before and after execution (excluding `.limen/`), failing immediately with the
modified paths and skipping verification if any tracked edit, untracked
non-ignored file, or deletion appears. A failing rerun step also fails the gate
immediately with its original positional identifier and captured output without
running `Done when` commands, standing checks, or seated checks.

Git-ignored artifacts created by setup, such as installed packages, are
recorded in the run's pinned setup `outputs` list (directory entries ending
with a trailing slash and single-file entries without one) and copied into
siloed workspaces rather than re-running setup in non-git workspaces. During
silo creation, Limen enforces the active role's target `forbids.paths` globs
against worktree-relative paths, skipping forbidden single-file outputs and
forbidden regular files inside directory outputs without creating empty
subdirectories, and adding only outputs that copied at least one file to the
silo's local git exclude list. Setup outputs stay excluded from copy-back,
ownership refusal, ignored-file reporting, and verification gates. In siloed
workspaces, provided setup outputs appear in `limen work files` listings without
requiring an owning role when a role's target read pattern identifies an output
through literal leading segments before any wildcard, listing only files
matched by those reaching globs and not excluded by `forbids.paths`; unreached
outputs stay hidden, while non-output silo files, unsiloed worktree listings,
and direct boundary checks require every file to have an owning role (see
[sprint.md#isolated-workspaces-and-copy-back](sprint.md#isolated-workspaces-and-copy-back)).
When a `commands` gate setup rerun finishes cleanly,
any new git-ignored paths it creates are merged into pinned setup `outputs`,
supplied immediately to silo construction for `Done when`, and saved on the run
right away so retries and later siloed nodes (such as a siloed documentation
step) observe them even if silo construction or verification later fails. A failed or dirty rerun returns
before updating pins, leaving any ignored artifacts produced by earlier steps
of that rerun in the worktree without rolling them back or pinning them.
Disappeared paths stay in pinned `outputs` rather than being pruned, and setup
output contents are not inspected or validated. Automatic mid-session setup
re-execution inside an active agent workspace is not built yet, because agents
can run allowed commands in their own workspace during a session.

`environment` lists files that commands need inside a read-restricted role's
workspace even though the role may not read them, such as toolchain manifests.
Limen resolves `environment` files from the worktree's live non-ignored files so
read-only tracking stays aligned with the live file set copied into the
isolated workspace; they follow their own inclusion rules and are not filtered
by role `forbids.paths`. They are copied into the workspace read-only: editing
one fails the attempt (outside git-ignore filtering), and they never appear in
packets, notes, or `limen work files`.

`fetch` names a git remote (such as `origin`) that a sprint fetches before
creating its worktree, branching from and pinning the remote's commit for
`base` rather than the checkout's local branch. Without `fetch`, the run
branches from the checkout's local `base`.

Top-level `checks` declares a target's standing verification commands. Omitting
`checks` runs none; declaring an empty array fails validation. Each check
requires `id` (identifier), `cwd` (relative directory or `.`), and `run`
(non-empty string array), plus optional `paths` (non-empty glob array) and
optional boolean `concurrent` (defaulting to `false`; non-boolean values fail
validation).

Non-concurrent standing checks finish first in declared order so fast static
checks and order-sensitive checks complete predictably before heavy test suites
contend for CPU. Eligible checks with `"concurrent": true` then launch together
whenever at least two exist and the active runtime supports spawning child
processes with cooperative scheduling; otherwise those checks run sequentially.
Each check writes its own isolated command log, sibling concurrent checks run
to completion even if one fails (while any failure fails the gate), and
outcomes report by identifier in declared order.

- **Automatic execution in sprints:** On every sprint, the `commands` gate
  first re-executes in the worktree every target `setup` step whose `paths`
  match a file edited during the attempt, halting before verification if a step
  fails or leaves non-ignored worktree changes. It then runs brief `Done when`
  commands (mandatory even when target `checks` or `seats` exist). For a
  restricted role, `Done when` runs inside a temporary silo of readable files
  built with the refreshed pinned setup outputs, matching preflight and agent
  work, and Limen deletes that silo immediately afterward. Target standing
  `checks` then run against the complete worktree with worktree environment
  variables, followed by every active check declared by seated packs (after
  applying any seat `off` exclusions) in alphabetical seat-key order (see
  [packs.md#seated-packs](packs.md#seated-packs)).
  Unrestricted roles and roleless runs execute both stages directly in the
  worktree. When a simple `Done when` command matches an applicable target
  standing check identically in executable, arguments, and normalized working
  directory (compared case-insensitively on Windows), the gate executes it once
  and surfaces that single pass or failure under both through the standing
  checks runner's `reused` map. Commands containing shell operators,
  redirections, globs, variable or command expansions, comments, tilde
  prefixes, or leading environment assignments are never deduplicated because
  those constructs can change command semantics or side effects. Because a
  restricted role executes `Done when` commands inside an isolated silo
  directory rather than the worktree, the working folders differ from worktree
  checks, so matching commands run independently. A target check with `paths`
  runs only when the attempt modified a matching file; checks without `paths`
  always run. All applicable target checks run to completion (non-concurrent
  checks sequentially in declared order, then eligible concurrent checks
  together when at least two exist and the runtime supports process spawning
  with cooperative scheduling), pass strictly on exit `0` (baseline-relative
  modes are unsupported), and capture at most the trailing 40 lines of combined
  stdout and stderr on failure (scanned backward from the end of each stream).
  When a run directory is configured, every executed standing check writes full
  verbatim stdout and stderr to `logs/<node>-<attempt>-<n>.log` inside the run
  directory (skipped checks produce no log file), records its exit code and
  relative log location on the check result, and appends a parenthesized log
  location note to failing summaries and feedback. Any non-zero exit fails
  `commands`, blocks commits, and routes the sprint to `review` naming the
  failing step or check ids. Running target standing checks during `preflight`
  is not built yet.
- **Manual execution with `limen checks`:** Runs a target's setup and standing
  checks in a separate worktree:

  ```sh
  lune run limen checks limen --checkout ~/.limen/worktrees/limen/<run-id>
  ```

  Both target and `--checkout` are required, and `limen checks` refuses to run
  inside the target's primary checkout (including project directories holding
  `.limen/limen.json`). The target must declare at least one setup step or standing
  check; setup runs first and halts before checks on failure. Because manual
  runs have no changed-file set, `paths` filters skip nothing and every check
  runs.

When setup steps re-execute at the `commands` gate, the gate summary reports
each re-executed step by its original positional identifier; when no setup step
matches the attempt's edits, the summary omits rerun messaging. Whenever any
seated check is disabled through a seat's `off` list, the summary appends total
and per-seat excluded check counts even when zero seated checks execute, while
excluding guide-only parts adds no excluded-check count. For siloed
roles, `commands` gate summaries label `Done when` outcomes with the silo and
target and seated check outcomes with the worktree, separating failed clauses
with semicolons so callers and reviewers can distinguish stages without comma
ambiguity. Unrestricted roles and roleless runs omit location labels.

| Interface / Field | Default | Role |
| :--- | :--- | :--- |
| `setup[].paths` | Omitted | Optional glob list on a target setup step; omitted steps run only during initial setup and never re-execute at `commands`, while steps with `paths` match role-owned tracked files at initial setup and attempt-edited files at `commands`. Setup entries always run sequentially and reject `concurrent` |
| `checks[].concurrent` | `false` | Optional boolean property on a target standing check entry under target schema `0.10.0` (non-boolean values fail validation). Sequential checks finish first in declared order, then eligible concurrent checks launch together when at least two exist and the runtime supports spawning with cooperative scheduling, keeping isolated logs and declared-order reporting |
| Standing checks `reused` option | Omitted (all applicable checks execute) | Optional map from check identifier to a precomputed step outcome accepted by the standing checks runner so the `commands` gate reuses results from matching simple `Done when` commands |
| `gates.commands` | None | Accepts a gate context and returns `{ ok, summary, details, feedback }` (plus updated setup pins when a clean rerun creates new git-ignored paths), re-executing matching `paths`-filtered setup steps in the worktree before evaluating `Done when` in the role workspace and target standing checks plus seated pack checks in the full worktree |
| `details.workspace` | `"worktree"` | Records where `Done when` commands ran (`"silo"` or `"worktree"`) |
| `details.checksWorkspace` | `"worktree"` | Records where target standing checks and seated pack checks ran |
| `details.setup` | `[]` | Ordered array of per-step execution records for every setup step that re-executed at the gate, preserving each step's original positional identifier and carrying optional exit code and relative log location fields (omitted for skipped steps or when no run directory is configured); empty when no setup step matched the attempt's edits |
| Workspace step logging option | No callback supplied | Optional log writer callback accepted by setup, rerun, and standing check options in `src/workspace/`; omitted when running without a run directory |
| `details.setupOutputs` | Omitted | Array of new git-ignored paths created during a setup rerun; omitted when re-execution introduces no new git-ignored paths |
| `details.changed` | Omitted | Sorted array of non-ignored worktree paths modified, added, or deleted by a setup rerun when that rerun fails the cleanliness check; omitted otherwise |
| Pinned setup `outputs` | Ignored paths from initial setup (empty when none) | List named `outputs` within the run's setup pin recording git-ignored directory entries (ending with a trailing slash) and single-file entries (without a trailing slash) copied into siloed workspaces with role `forbids.paths` filtering (skipping forbidden single files and forbidden regular files inside directories without creating empty folders, and recording only outputs that copied at least one file in the silo's local git exclude list). Excluded from copy-back, ownership refusal, ignored-file reporting, and verification gates; hidden from silo `limen work files` listings unless literally reached by a role's target read pattern, in which case matching files not excluded by `forbids.paths` appear without requiring an owning role; expands automatically when a clean `commands` gate setup rerun creates new git-ignored paths |

### Tool directories

Projects often rely on shared or locally built utilities that live outside
ephemeral worktrees. Calling those binaries through external absolute paths
fails the `paths` gate as a workspace escape. Declaring their folders in
top-level `bin` lets briefs, standing checks, workflow commands, and agent
sessions invoke project utilities by bare name without relaxing path-boundary
enforcement.

Whenever Limen runs standing checks, workflow commands, or agent sessions in a
worktree or restricted silo, it prepends the resolved `bin` directories in
their listed order ahead of any search path configured in `target.env`, while
keeping the host search path active at startup at the end. Ranking `bin` first
lets project tools take precedence over both target environment defaults and
global installations while keeping essential host utilities reachable. When
`bin` is omitted, Limen does not synthesize a search path variable and keeps the
inherited startup search path unless `target.env` sets one.

Platform formatting adapts automatically so shells and direct subprocesses read
the search path properly across operating systems. On Windows, Limen emits a
single `Path` variable with semicolon delimiters and backslash paths, folding
any `target.env` search path keys that differ only in letter case in
alphabetical key order. On Unix systems, Limen emits `PATH` with colon delimiters
and forward-slash paths, merging only an uppercase `PATH` key from
`target.env`. Both shell-wrapped workflow commands and direct non-shell
executable runs (such as standing checks) resolve bare tool names through this
search path, invoking Windows batch scripts through the command interpreter
when needed (see [runtimes.md](runtimes.md)). Calling a declared tool by bare
name passes the `paths` gate, whereas invoking the same binary through an
explicit external absolute path still fails as a workspace escape.

Relative `bin` entries resolve against the repository checkout root (including
for project-local `.limen/limen.json` manifests) rather than against a worktree,
and entries do not expand worktree placeholders such as `{worktree}`. Target
manifests always write `bin` entries with forward slashes for portability, and
Limen converts them to native separators at runtime. Standalone schema checks
inspect only document structure and syntax; verifying that every listed entry
exists on disk as a directory happens during target loading, where missing
folders and regular files abort loading and report each failing item by its
one-based index.

| Interface / Field | Default | Rules and behavior |
| :--- | :--- | :--- |
| `target.bin` | Omitted (no extra directories prepended) | Optional non-empty array of non-empty directory path strings (empty arrays, non-arrays, non-strings, and blank strings are rejected). Every entry must use forward slashes between segments on all operating systems (backslashes and Windows drive-relative notation such as `C:` or `C:tools` are forbidden), resolves as absolute or relative to the repository checkout root without placeholder expansion, and must exist on disk as a directory when the target loads |
| Worktree executable search path (`Path` on Windows, `PATH` on Unix) | Unmodified inherited startup search path unless set in `target.env` | Ordered list combining resolved `bin` directories first, any `target.env` search path second, and the inherited startup search path last, joined by `;` with backslash paths on Windows or `:` with forward-slash paths on Unix |

Declaring individual tool names, pinning specific binary versions, and tool
directories created only after target `setup` steps execute are not built yet.

### Environment and setup tips

On Windows, linking a Rust target from Git Bash inside a Visual Studio
developer environment can fail with `extra operand`: when `VCINSTALLDIR` is
set, `rustc` selects the first `link.exe` on `PATH`, and Git Bash places
coreutils `/usr/bin/link.exe` ahead of MSVC (whereas Git Bash without a
developer environment locates MSVC via Visual Studio setup, and `cmd` puts MSVC
first). Setting `CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER` to `rust-lld` in
`target.env` links reliably from every shell because `rust-lld` ships inside
the `rustc` component and `rustc` places that directory first on the linker's
`PATH`.

Similarly, a target whose fresh worktrees require installed packages before
building can run package installation in `setup`, restore any lockfiles whose
line endings the installer rewrites so `git status` stays clean, and list
toolchain pin files in `environment` so restricted roles still build against
the pinned toolchain.
