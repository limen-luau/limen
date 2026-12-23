# Packs and layers

A project refines what Limen provides without copying it. Each pack declares the
packs it extends, lowest first and pinned to an exact version, such as
`"extends": ["base@0.2.0"]` or `"extends": ["@company/web@1.0.0"]` (splitting
pinned references on the final `@`). Extended packs resolve against Limen's
bundled `packs/` folder or against installed external packs declared in the
target's `sources` map, composing recursively through direct and transitive
`extends` chains. Every pack composes in this order:

1. `base`, the starting point for every project: `engineer` and
   `technical-writer` roles, the base commit policy, the `reuse` guide, and
   the default record template.
2. The person's layer, when present: personal rules shared across every
   repository you work in.
3. The product's pack, extending `base`.
4. A pack for one target of the product, when that target needs its own rules.

Later layers win by identifier.

| Item | How a later layer refines it |
| :--- | :--- |
| A role | Overlaid on the matching lower-layer role as a JSON merge patch, so a project can set `owns` and `reads` while inheriting base's label and forbidden vocabulary. The composed role must be complete |
| A policy | Patched rule by rule: a rule naming `check` adds a rule or replaces the rule of that id, a rule omitting `check` patches only the fields it names, and `"off": true` suspends a rule. Patching an id that no lower layer defines is an error |
| A template, workflow override, or launcher | Replaced whole by a later layer's entry of the same name |
| A pack file in `reads.pack` | Replaced by a later layer's file at the same pack-relative path |
| A pack check | A higher layer declaring the same check `id` replaces the lower entry in place, and `{pack}` resolves to the execution directory of whichever layer declared that check |
| A pack guide | A higher layer declaring the same guide `id` replaces the lower entry in place, and guides share one identifier namespace with pack checks |
| A document kind | A higher layer may override a lower-layer kind identifier only by specializing that exact `<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>` reference (preserving base fields, required keys, inherited key field name, reference cardinalities and target subtypes, headings, ordering, and constraints) or by raising its semantic version |

A layer can also remove items from lower layers. In `pack.json`,
`"remove": { "roles": ["engineer"] }` removes a role; in a policy file,
`"remove": ["body-line-length"]` removes a rule. A project pack whose
specialized role owns its code removes `base`'s `engineer` this way. Removing
an identifier that no lower layer defines, or one that the same layer also
provides, is an error so typos fail immediately. To suspend a rule so a higher
layer can re-enable it later, set `"off": true` instead of removing it.

Roles can list pack-relative file paths or wildcard patterns (`*`, `?`) in
`reads.pack` (defaulting to an empty list) to include plain Markdown authoring
guides. Matching Markdown guides (`.md` or `.markdown`, case-insensitive)
resolve across the active pack's layers, including project-local packs with
higher layers overriding lower ones, and are embedded directly in the role's
agent packets. A pack manifest can also declare pack-level Markdown guides in
its `guides` array; every guide declared across a target's composed pack layers
(including any active personal layer) is embedded generically in every session
and handoff packet for that target in bottom-to-top layer order after role
guides and before seated guides, with higher layers overriding lower ones by
guide identifier. Because pack-level guides attach to the pack rather than to a
single role definition, projects that replace a lower layer's role still
inherit lower-layer guides. `base` declares a `reuse` guide through this
mechanism so every target extending `base` advises authors to use existing
helpers first, wait for a third similar case before abstracting, and explain
deliberate duplication in handoffs (see
[sprint.md#embedded-guides](sprint.md#embedded-guides)).

If a layer cannot be found, validation reports an error naming both the missing
layer and whatever depended on it, such as a role field or a patched policy
rule.

## Role scope rules

`src/scope/` enforces four boundary rules across every pack and target.
`limen scope check` checks the first; `limen validate` checks the rest for a pack
and every target pinned to it:

1. **Every tracked file has exactly one owning role.** A file with no owner is
   a gap, and a file with two owners is an overlap; both fail and name the
   file. There is no precedence rule such as "most specific wins", because
   precedence would hide which files a broad glob loses to another role.
   Overlaps are resolved with narrower globs.
2. **A role reads only what it owns plus what other roles expose.** Any `reads`
   glob reaching outside that boundary fails and names the glob, the reached
   files, their owner, and the rule. This holds even if `forbids.paths` would
   exclude the same files.
3. **A role exposes only what it owns.** Otherwise one role could widen every
   other role's boundary by exposing files outside its own scope.
4. **A role names only targets pinned to its pack.** A glob keyed to an
   unpinned target would never be checked against real files.

Forbidden paths apply last: `scope.reads` returns the files matched by `reads`
inside the boundary minus `forbids.paths`, and direct boundary validation and
unsiloed worktree listings strictly require every file to have an owning role.
Scope resolution, `limen work files`, environment matching, and silo
setup-output filtering all share the precompiled multi-glob helpers in
`src/scope/` (`glob.compileAll` and `glob.matchesAny`), ensuring identical
`forbids.paths` semantics everywhere. Tracked files always come from
`git ls-files` rather than a directory walk, so git-ignored directories are
excluded. When populating siloed workspaces, Limen enforces `forbids.paths` on
candidate git-ignored setup outputs (leaving target `environment` files
governed by their own inclusion rules), skipping forbidden single-file outputs
and forbidden regular files inside directory outputs without creating empty
folders. In siloed workspaces, `limen work files` enforces ownership strictly on
non-output files first, then uses a role's target read patterns
(`reads.targets`) to include files from provided setup outputs without
requiring an owning role when a pattern names the output by literal leading
segments before any wildcard, keeping only files matched by those reaching
globs and not excluded by `forbids.paths` (see
[sprint.md#isolated-workspaces-and-copy-back](sprint.md#isolated-workspaces-and-copy-back)).

## A person's layer

Personal rules, such as commit body length or summary voice, belong in a pack
outside every repository. Limen lays it over `base` and below the product pack in
every pack it composes, located the way git finds global configuration.

| Source | Used when |
| :--- | :--- |
| `LIMEN_PERSON` | Set to a pack directory path, or set to empty to disable any person layer |
| `$XDG_CONFIG_HOME/limen/person`, else `~/.config/limen/person` | Contains a `pack.json` |

A person's layer extends nothing because it sits in the same slot under every
project. It can add, patch, or remove rules like any layer. Working without a
person layer is normal; every pack composes and validates without one.
`limen validate` applies it when present, and a sprint run pins it as `person` or
`none`. `examples/person/` provides a starter layer:

```sh
LIMEN_PERSON=examples/person lune run limen validate packs/limen
```

## A target's layer

A target manifest names one pack, either a pinned reference (`<id>@<version>`
or `@<library>/<pack>@<version>`) or, inside a project-local `.limen/limen.json`,
a `./`-prefixed relative path to a local pack under `.limen` outside
`.limen/local/` (see
[targets.md#project-local-targets](targets.md#project-local-targets)). Relative
`./` pack paths are rejected case-insensitively on normalized paths whenever
they point inside `.limen/local/`, during both installation and pack loading and
even when no external `sources` are declared. A flat `<id>@<version>` reference
resolves from `.limen/local/packs/<id>/` via `.limen/limen.lock` when that pack id is
declared in `target.sources`, and from Limen's bundled `packs/` folder otherwise.
A library-qualified `@<library>/<pack>@<version>` reference resolves from
`.limen/local/packs/@<library>/<pack>/` via `.limen/limen.lock`, requires a matching
`@<library>` entry in `target.sources` even when `target.sources` is otherwise
absent, forbids the reserved `limen` library name, and never resolves as a
bundled pack.
When one target needs roles, policies, or workflow overrides of its own, give
it a pack that extends the product pack (or `base`) and point the target
manifest at it. Target manifests never hold inline overrides; like Kustomize
overlays, every layer is a pack composed by the same rules and validated by
`limen validate`. Project-local `./` packs do not pin a version on
the target itself, though their `extends` entries resolve and version-check
recursively against installed packs declared in `target.sources` and Limen's
bundled `packs/` folder, while also permitting direct extensions to resolve an
unlocked sibling pack directory. Inside a local library repository checkout on
disk, extending a sibling library pack probes a sibling folder matching the
bare pack name and verifies both its declared `@<library>/<pack>` identifier
and pinned version. Direct sourced target packs likewise compose any transitive
sourced or bundled extensions.

`limen validate` on a pack verifies its schema, composed layers, policies, roles,
boundaries, and declared document kinds (including front matter schemas,
referenced assets, and specialization chains), printing its identity, version,
and role count. It resolves
central targets from Limen's installation root rather than the caller's working
directory and tolerates a missing central `targets/` folder so standalone packs
validate cleanly.

## External pack sources

Targets can use external packs maintained in single-pack git repositories or
multi-pack library repositories alongside bundled and local packs.

- **Single-pack repositories** keep `pack.json` at the repository root with a
  flat `id` and publish version `X.Y.Z` as a genuine git tag named `vX.Y.Z`
  pointing to a valid commit whose root manifest passes pack validation and
  declares that exact `id` and `version`.
- **Multi-pack library repositories** store one pack in each top-level
  directory `<pack>/`, with `<pack>/pack.json` declaring the full
  library-qualified identifier `@<library>/<pack>` and its version, and release
  each pack independently via a genuine git tag named
  `<pack>/v<major>.<minor>.<patch>`. Plain `v<major>.<minor>.<patch>` tags and
  tags belonging to other folders are rejected without altering any existing
  lockfile, and manifests inside a library pack directory carrying a flat `id`
  are refused during installation.

Requiring genuine release tags prevents silently installing moving branches or
mislabeled tags; branch names matching a tag pattern without an actual tag ref
are rejected, and only exact version pins are accepted.

Library names and pack names must each be lowercase ASCII words joined by
single hyphens. Library source keys accept only `@<library>` without a pack
segment, while library pack identifiers, seat keys, and pinned references
require `@<library>/<pack>` (and `@<library>/<pack>@<major>.<minor>.<patch>`
for pins, split on the final `@`). The library name `limen` is reserved across
source keys (`@limen`), pack identifiers (`@limen/<pack>`), pack references, seat
keys, kind identifiers, kind references, and check identifiers so it never
collides with the built-in `@limen` pack helper require alias. Bundled packs use
flat identifiers and `limen/<pack-id>` seat keys.

To pull external packs into a target, declare an optional `sources` map in
`.limen/limen.json` (target schema `0.10.0`) mapping each single-pack `<id>` or
multi-pack `@<library>` key to its git URL or repository path, and reference
the topmost packs from the target's `pack` pin, its local pack's `extends`
list, or its `seats` map. Every unbundled pack reachable directly or
transitively must have a matching `<id>` or `@<library>` entry in the target's
own `sources` map (even when `target.sources` is otherwise absent for a library
pack), because individual packs cannot declare repository sources for their
dependencies and library packs never resolve as bundled packs; keeping fetch
locations in the target manifest governs every remote explicitly without
changing the pack manifest schema. A layered target only needs to extend or pin
the topmost pack while listing every unbundled upstream source in
`target.sources`:

```json
{
  "id": "recipe-box",
  "pack": "./recipe-box",
  "sources": {
    "company-base": "https://example.com/packs/company-base.git",
    "@company": "https://example.com/packs/company-library.git"
  },
  "seats": {
    "@company/audit-checks": {
      "version": "1.2.0",
      "settings": {}
    }
  }
}
```

Then fetch and lock every direct and transitive sourced pack with:

```sh
lune run limen install ../recipe-box
```

`limen install` traverses the dependency graph depth-first from the target's
`pack` pin, local pack `extends` list, and `seats`, recursively following parent
`extends` entries across local packs, direct sourced target packs, and sourced
seat packs. For each sourced pack, Limen looks up the exact release tag remotely
(`v<X.Y.Z>` for a single-pack source or `<pack>/v<X.Y.Z>` for a library pack)
before shallow cloning rather than reading the repository's working branch,
keeping installs deterministic even when upstream repositories hold newer
untagged commits and rejecting plain version tags or sibling tags on library
repositories before touching disk state. Temporary shallow clones are cached
per repository and resolved commit rather than per library, so sibling packs
pinned to different commits clone separately while packs tagged on the same
commit share one clone. Clones and extracted pack files are staged under short
numbered directories with git long-path support enabled so deep repository
paths install reliably on Windows. Each pack is checked that its tag points to
a valid commit and that its manifest passes validation with the exact expected
`id` (requiring `@<library>/<pack>` for library packs and refusing flat ids)
and `version`, then hashed across every installed file path and content
(excluding git metadata). Shared diamond dependencies pinned to matching
versions are fetched once, and staged entries are sorted alphabetically by pack
identifier before updating disk state so `limen.lock` bytes stay identical
regardless of parent extension or seat declaration order.

Only after every direct and transitive pack succeeds does `limen install` unpack
each pack without git metadata into `.limen/local/packs/<id>/` for single-pack
sources or nested `.limen/local/packs/@<library>/<pack>/` (extracting only that
pack's top-level directory) for library packs, materialize an isolated copy of
the published `@limen` helper modules beside a host-managed Luau alias
configuration inside `.limen/local/` (without modifying pack or project-authored
files), and write `.limen/limen.lock` atomically directly inside `.limen/`. Recursive
fetching halts on
the first graph, validation, or git error encountered rather than collecting
every error across the tree in one pass, and any failure leaves earlier
installed files and the existing `limen.lock` untouched. A project's `.limen/`
folder can be versioned as its own repository, so placing rebuildable downloads
inside `.limen/local/packs/` lets teams ignore only `.limen/local/` while keeping
`.limen/limen.json`, authored project packs (including `.limen/packs/`), and
`.limen/limen.lock` versioned outside it. `.limen/local/` is wholly disposable and
rebuildable: wiping it breaks offline resolution until `limen install` runs
again, reproducing identical lockfile contents and composed layers. Downloaded
packs are never written into `.limen/packs/`. After updating `.limen/local/packs/`
and `.limen/limen.lock`, `limen install` prunes any matching folder at
`.limen/packs/<id>/` (or `.limen/packs/@<library>/<pack>/`) for a locked identifier
only when that folder holds a `pack.json` declaring that exact identifier and
does not overlap the target's own pack directory. It never deletes the target's
own local pack directory even when its identifier matches a locked external
pack, never removes folders in `.limen/packs/` that lack a `pack.json` or declare
a different identifier, and preserves all other authored packs. Packs installed
earlier that are no longer reachable from the dependency graph remain in
`.limen/local/packs/` rather than being removed automatically.

Depth-first traversal tracks an active ancestry stack, a completed-pack set,
and a first-seen version registry to catch graph errors with full provenance:

- **Missing sources:** Referencing an unbundled flat pack or any library pack
  omitted from `target.sources` (missing `<id>` or `@<library>`, even when
  `target.sources` is otherwise absent) fails installation and reports the
  requesting chain, one-based extension position, and missing pack identifier
  with its version. Library packs never resolve as bundled packs. For a local
  pack's direct `extends` entries, an unlocked sibling pack directory remains
  allowed without a `sources` entry; inside a local library repository checkout
  on disk, extending a sibling library pack probes a sibling folder matching
  the bare pack name and checks both declared `id` and `version`.
- **Version conflicts:** Every pack identifier may be pinned to only one
  version across the entire direct and transitive dependency graph. Pinning one
  pack to mismatched versions across any two points halts installation, naming
  the disputed pack, both requested versions, and the origin or full
  arrow-separated ancestry path and one-based extension position for each
  requester.
- **Extension cycles:** Self-extensions and multi-pack cycles, including
  transitive chains returning to the target's local pack, are detected and
  refused with the loop path rather than looping.
- **Local pack boundaries and install overlaps:** Relative `./` target pack
  paths must stay outside `.limen/local/` (checked case-insensitively on
  normalized paths during both installation and pack loading, even when no
  external `sources` are declared) so authored packs are never lost when
  `.limen/local/` is wiped. In addition, if any direct or transitive sourced pack
  destination under `.limen/local/packs/` overlaps the target's own relative
  pack directory (identical, ancestor, or descendant, compared
  case-insensitively), `limen install` aborts without modifying disk state.
- **Empty sourced graphs:** When a target references no sourced packs,
  `limen install` leaves a missing `limen.lock` absent or clears an existing
  `limen.lock` to an empty `packs` object. Targets without `sources` produce no
  `limen.lock` and no `source` or `commit` provenance.

Once installed, `limen validate`, seats, checks, and workflow runs compose every
direct and transitive sourced layer strictly offline through `.limen/limen.lock`
across local packs, direct sourced target packs, and sourced seat packs,
recording `source` and `commit` provenance for every nested sourced layer
without ever invoking git or contacting external repositories. During offline
loading, non-sourced flat `extends` entries declared by a sourced pack resolve
against Limen's bundled `packs/` folder rather than sibling directories in
`.limen/local/packs/`, preventing installed packs from accidentally loading
unrelated cached packs. A copy inside `.limen/local/packs/<id>/` or
`.limen/local/packs/@<library>/<pack>/` counts as installed only when
`.limen/limen.lock` lists it, its `pack.json` matches the expected `id` and
`version`, its full file-tree SHA-256 (excluding git metadata) matches the
lockfile alongside the locked normalized source, and for library packs its
recorded lockfile `tag` matches `<pack>/v<major>.<minor>.<patch>`. Offline
resolution never falls back to `.limen/packs/`; if `limen.lock` is missing or
malformed, `.limen/local/` has been wiped, a copy exists only under
`.limen/packs/`, a library pack's recorded `tag` does not match its pinned
version, or any direct or nested sourced pack is missing, mismatched, partial,
or altered on disk, offline loading aborts immediately with a single actionable
error prompting you to run `limen install` for that target directory rather than
cascading errors through upper layers. Once loaded, every role ownership,
policy, guide, check, and seat rule applies identically to installed and
bundled packs.

| Interface / File | Default | Shape and rules |
| :--- | :--- | :--- |
| `limen install` | None (`<target dir>` required); uses Limen's built-in bundled packs directory | `lune run limen install <target dir>`; recursively fetches direct and transitive unbundled extensions from exact `v<version>` tags (flat sources) or `<pack>/v<version>` tags (library sources) using `target.sources`, looks up exact tags remotely before shallow cloning once per repository and resolved commit, stages under short numbered directories with git long-path support, deduplicates matching diamonds, sorts entries by pack id, verifies manifest `id` and `version` and hashes files, unpacks into `.limen/local/packs/<id>/` or `.limen/local/packs/@<library>/<pack>/` without git metadata, writes an isolated `@limen` helper API copy beside a host-managed Luau alias configuration inside `.limen/local/`, writes `.limen/limen.lock` atomically, and removes matching copies in `.limen/packs/` whose `pack.json` declares a locked identifier and does not overlap the target's own pack |
| Programmatic install bundled packs option | Limen's built-in bundled packs directory when omitted | Optional string parameter on the programmatic install entry point overriding the bundled packs directory used when distinguishing bundled extensions from unbundled sourced packs |
| `limen validate` | None (`<target dir>` required) | `lune run limen validate <target dir>`; composes and verifies direct and transitive sourced pack layers and seats strictly offline from `.limen/local/packs/` against `.limen/limen.lock` digests, recorded commits, and library `tag` entries without falling back to `.limen/packs/`, checks `requires.limen` host API compatibility across all loaded layers and seats, and reports any missing, partial, tampered, or mismatched install with one error advising `limen install` |
| `target.pack` | Required; no default | Reference to a local `./`-prefixed relative pack directory under `.limen` outside `.limen/local/` (checked case-insensitively on normalized paths during installation and loading even without `sources`) or a pinned `<id>@<version>` or `@<library>/<pack>@<version>` pack (forbidding `@limen`); both local and direct sourced target packs resolve transitive sourced extensions during install and offline loading |
| `target.sources` | Empty when omitted (flat referenced packs resolve as bundled or local packs; library packs always require an `@<library>` entry) | Optional map in `limen.json` (schema `0.10.0`) from flat pack `<id>` or library key `@<library>` (without a pack segment; `@limen` is forbidden) to a non-empty single-line git URL or filesystem path without outer whitespace, required for every unbundled pack reached directly or transitively. Non-URL filesystem paths normalize Windows backslashes to forward slashes, while git URLs stay verbatim; relative paths resolve from the target's `.limen` directory |
| `target.seats` | Empty when omitted | Optional map of seat entries (`limen/<pack-id>`, flat `<id>`, or library `@<library>/<pack>`, forbidding `@limen/<pack>`) pinned to pack versions; sourced seat packs resolve transitive sourced extensions during install and offline loading |
| `pack.extends` | Empty list when a pack extends no parent pack | Pack manifest list of parent references formatted as `<id>@<version>` or `@<library>/<pack>@<version>` (forbidding `@limen`) with exact semantic versions, listed lowest first |
| Release tag | None (exact tag required per pinned version) | Genuine git tag `v<X.Y.Z>` on a single-pack repository pointing to a valid commit whose root `pack.json` passes validation and declares matching `id` and `version`, or `<pack>/v<X.Y.Z>` on a library repository whose `<pack>/pack.json` declares `@<library>/<pack>` and `version` `X.Y.Z` (plain `v<X.Y.Z>` tags and tags for other folders are rejected) |
| `.limen/local/packs/<id>/` and `.limen/local/packs/@<library>/<pack>/` | Created and replaced by `limen install` | Installed external pack directory layout (flat for single-pack sources, nested under `@<library>/` for library packs); wholly disposable, rebuildable, and meant to be git-ignored via `.limen/local/`; install destinations must not overlap (identical, ancestor, or descendant, case-insensitively) the target's own relative pack directory |
| `.limen/packs/` | Authored with the project | Project-authored pack directory layout; versioned outside `.limen/local/` and never populated with downloaded packs |
| `.limen/limen.lock` | Absent until `limen install` runs for a target referencing sourced packs | Versioned JSON file directly inside `.limen/` holding `version` (`1`) and a `packs` map keyed alphabetically by pack `id` (deterministic regardless of seat declaration order) for all direct and transitive sourced packs, where each entry stores `id`, `version`, normalized `source`, full git `commit` SHA, content `sha256`, and optional string `tag` (`<pack>/v<major>.<minor>.<patch>`, emitted and checked only for library packs and omitted for flat-source entries) |

Version ranges and automatic version negotiation, upstream packs declaring
repository sources for their own dependencies, editable working-copy pack links
without tagging each revision, a shared pack registry, aggregating multiple
graph errors in a single install pass, automatic cleanup of obsolete
directories under `.limen/local/packs/` after a pack id is no longer reachable,
a published JSON schema for the version-1 lockfile, assigning a library name to
Limen's bundled packs, deprecation warnings for flat identifiers, and placing
other rebuildable artifacts (such as cached data and run exchange artifacts)
inside `.limen/local/` are not built yet.

## Pack helper API and compatibility

Pack checks can use a narrow, versioned host helper API through the `@limen`
Luau alias on both Lune and Lute without bundling a copy of Limen or reaching
internal framework modules. The published helper API carries its own semantic
version (`0.2.0`) independent of Limen's version, so Limen can evolve internal
commands and orchestration without invalidating compatible external packs.

The `@limen` alias resolves strictly to the eight published modules (`@limen`,
`@limen/version`, `@limen/runtime`, `@limen/glob`, `@limen/commits`, `@limen/changes`,
`@limen/comments`, and `@limen/findings`). Private host aliases, internal Limen
modules, and upward traversal from `@limen` fail on both Lune and Lute for
installed and bundled packs alike, and repository import-layer rules keep the
published helper API isolated from Limen's orchestration engine, gate runner,
workspace tooling, harness adapters, and schema loading internals.
`@limen/commits` works strictly over plain policy tables and intentionally omits
loaded-pack policy lookup and internal check tables so pack scripts stay
decoupled from Limen's pack loader, and `@limen/comments` is provisioned as a
standalone copy exposing only its public frozen export table while omitting
private internal helpers.

| Module | Default | Exports and types |
| :--- | :--- | :--- |
| `@limen` | `version` is `0.2.0` | Frozen module table exposing `version` (string), `runtime`, `glob`, `commits`, `changes`, `comments`, and `findings`, plus exported types `Runtime`, `Glob`, `CommitMessage`, `CommitEntry`, `CommitPolicy`, `AddedLine`, `FileStatus`, `ChangedFile`, `ChangeCommit`, `ChangeSet`, `CommentKind`, `CommentLine`, `FindingSeverity`, `Finding`, and `FindingsDocument` |
| `@limen/version` | `0.2.0` | Returns the semantic version string of the published pack helper API |
| `@limen/runtime` | Provisioned automatically to pack checks on both Lune and Lute | Cross-runtime adapter for Lune and Lute offering filesystem, subprocess, HTTP, JSON, hashing, argument, and input-output operations, plus exported types `ExitStatus`, `RunResult`, `Child`, `SpawnOptions`, `Request`, `Response`, `Server`, `RequestOptions`, `Capability`, and `Runtime` |
| `@limen/glob` | Provisioned automatically to pack checks on both Lune and Lute | Path-glob matcher for forward-slash relative paths supporting single-segment `*`, single-character `?`, and whole-segment `**` wildcards, plus exported type `Glob` |
| `@limen/commits` | Provisioned automatically to pack checks on both Lune and Lute | Frozen Conventional Commits module offering `parse`, `logArgs`, `entries`, `validate`, `findings`, `check`, `log`, `describe`, and `example` on plain policy tables, plus exported types `Policy`, `Rule`, `Finding`, `Message`, `Entry`, and `Broken` |
| `@limen/changes` | Provisioned automatically to pack checks on both Lune and Lute | Inspects non-binary changed files (with 1-based added lines across committed, staged, unstaged, and untracked edits) and non-merge commits since a base revision, offering `files`, `commits`, and `read` |
| `@limen/comments` | Provisioned automatically to pack checks on both Lune and Lute | Standalone Rust and Luau comment reader offering `language`, `lines`, `kind`, and `blocks`, returning `nil` from `language` and `lines` for unsupported file types |
| `@limen/findings` | Provisioned automatically to pack checks on both Lune and Lute | Structured findings document builder and writer offering `VERSION`, `document`, `add`, `encode`, and `write` |

### Changes, comments, and findings helpers

Pack checks that inspect edits, source comments, or structured findings use
`@limen/changes`, `@limen/comments`, and `@limen/findings` instead of invoking git
directly or hand-formatting JSON reports.

`@limen/changes` diffs the base revision directly against the working tree and
merges untracked non-ignored files so checks inspect the exact same committed,
staged, unstaged, and untracked edits that the `commands` gate judges. It
requires the `git` executable and a valid base revision, skips tracked binaries
(via `numstat` or binary patch markers) and untracked files containing a null
byte within their leading 8000 bytes, and excludes the worktree's internal
`.limen/` metadata directory. File results sort lexicographically by path, report
1-based line numbers in the current working-tree file with CRLF normalized to
LF, populate `oldPath` solely for renames (treating copies as `added`), and
supply an empty `added` array for deleted files and empty untracked files.
Commit inspection skips merge commits, covers only committed history between
`base` and `head` without including uncommitted edits, normalizes CRLF to LF,
and strips trailing whitespace from commit bodies.

`@limen/comments` extracts comment lines from Rust and Luau files with `doc`,
`module`, or `implementation` kinds and block grouping. Unsupported file types
return `nil` from `language` and `lines` rather than throwing an error so
multi-language checks can skip unrecognized files cleanly.

`@limen/findings` builds, appends to, encodes, and writes version-1 findings
documents without performing schema validation itself; validation runs when the
seated check gate collects `{findings}` output or when a document is validated
explicitly against the published findings schema (see
[schemas.md#findings-schema](schemas.md#findings-schema)).

| Interface | Signature | Default and behavior |
| :--- | :--- | :--- |
| `@limen/changes.files` | `(worktree: string, base: string, globs?: string[]) -> (ChangedFile[]?, string?)` | Omitting `globs` or passing an empty list includes every non-binary changed file outside `.limen/`. Each `ChangedFile` holds `path`, optional `oldPath` (renames only), `status` (`"added"`, `"modified"`, `"renamed"`, `"deleted"`, or `"untracked"`), and `added` list of `{ line, text }` entries |
| `@limen/changes.commits` | `(worktree: string, base: string, head?: string) -> (ChangeCommit[]?, string?)` | `head` defaults to `HEAD` when omitted or empty. Returns non-merge commits between `base` and `head`, each holding `sha`, `subject`, trimmed `body`, and combined `message` |
| `@limen/changes.read` | `(worktree: string, base: string, globs?: string[], head?: string) -> (ChangeSet?, string?)` | `globs` defaults to all non-binary changed files; `head` defaults to `HEAD`. Returns a `ChangeSet` holding `files` and `commits` |
| `@limen/comments.language` | `(path: string) -> string?` | No default (`path` required). Returns the recognized language identifier for Rust or Luau paths, or `nil` for unsupported paths |
| `@limen/comments.lines` | `(path: string, text: string) -> CommentLine[]?` | No default (`path` and `text` required). Returns `CommentLine` entries with `kind` (`"doc"`, `"module"`, or `"implementation"`) and block numbers, or `nil` for unsupported languages |
| `@limen/comments.kind` | Re-exported comment-kind classifier | Classifies comment lines as `"doc"`, `"module"`, or `"implementation"` |
| `@limen/comments.blocks` | Re-exported comment block grouper | Groups comment lines into consecutive blocks |
| `@limen/findings.VERSION` | Integer constant | `1`, identifying the findings document format version |
| `@limen/findings.document` | `(checkId: string, items?: Finding[]) -> FindingsDocument` | `items` defaults to an empty JSON array; returns a `FindingsDocument` with `version` `1`, `check` set to `checkId`, and a shallow-cloned `findings` list |
| `@limen/findings.add` | `(doc: FindingsDocument, item: Finding) -> Finding` | Appends a shallow copy of `item` (requiring `path`, `rule`, `message`, `severity`, `added`, and optional `line`) to `doc.findings` and returns the appended `Finding` |
| `@limen/findings.encode` | `(doc: FindingsDocument) -> string` | Returns canonical single-line JSON with empty `findings` encoded as an empty JSON array (`[]`) |
| `@limen/findings.write` | `(path: string, doc: FindingsDocument) -> ()` | Creates missing parent folders and writes the encoded JSON followed by a newline |

Comment extraction for languages beyond Rust and Luau and reporting metrics or
measurements for tracking budgets and trends are not built yet.

### Provisioning `@limen` across pack locations

Both Lune and Lute resolve ancestor Luau alias configurations consistently, so
Limen provisions `@limen` automatically without editing installed pack files,
external pack directories, or project-authored files. Keeping generated alias
configurations and copied helper modules outside pack trees preserves verified
SHA-256 lockfile digests and leaves project checkouts untouched.

Every provisioned `@limen` target is a self-contained directory containing only
the published helper modules placed outside Limen's repository tree beside a
generated Luau alias configuration. Keeping the helper copy outside Limen's tree
ensures upward traversal from `@limen` reaches no private framework code on
either runtime. Each provisioned helper copy stores a version and
content-digest stamp; whenever that stamp is absent, the helper API version or
any helper file content differs, or a helper file is missing, Limen replaces the
entire helper directory and removes obsolete files.

- **Installed packs** under `.limen/local/packs/` (both flat `<id>/` and nested
  `@<library>/<pack>/`) resolve `@limen` from a host-maintained local helper copy
  and Luau alias configuration inside the target's `.limen/local/` directory.
  `limen install` writes both before writing `.limen/limen.lock`, and the `commands`
  gate repairs or refreshes them before running installed pack checks.
- **Bundled packs and external packs needing `@limen`** execute from an isolated
  run-scoped staged copy placed beside a self-contained helper copy and
  generated alias configuration outside Limen's tree, omitting nested git
  metadata during staging and replacing slashes with hyphens when forming
  temporary staging directory names from pack identifiers so library-qualified
  pack identifiers never create unintended nested directories. Whenever the run
  directory itself sits inside Limen's repository tree, Limen places that staging
  folder inside a run-keyed OS temporary folder instead so upward traversal
  still reaches no private files. Multiple checks belonging to one seat and
  pack layer share a single staged copy within one gate execution, and `{pack}`
  expands to that staged directory. Document kind status and import plugs
  follow the same model: installed packs use the helper copy provisioned in
  place inside `.limen/local/`, while local or bundled packs requiring `@limen` are
  staged in a temporary directory removed when the command finishes.
- **Exempt non-`@limen` external packs** residing outside both Limen's tree and
  `.limen/local/` execute directly in place without staging whenever an
  enclosing Luau alias configuration already exists without a `limen` mapping
  and none of the pack's scripts mention `@limen`, preserving the pack's own
  alias table.

### Declaring compatibility with `requires.limen`

A pack manifest (schema `0.3.0` and later) may include an optional `requires` object
declaring the `@limen` helper API versions the pack supports. Validating version
ranges in pure Luau during every pack load path catches incompatibilities early
with actionable diagnostics before any check script runs. Compatibility is
enforced on direct pack loads, inherited layers via `extends`, personal layers,
seated packs, and `limen validate`; every rejection reports the pack identifier
and version, the declared range, and the active helper API version. Packs
depending on `@limen/changes`, `@limen/comments`, or `@limen/findings` must declare
compatibility with API version `0.2.0` (such as `^0.2.0`).

| Field | Default | Rules |
| :--- | :--- | :--- |
| `requires` | Omitted (no host API compatibility requirement) | Optional pack manifest object allowing only the optional `limen` property; an empty `requires` object is valid, while any unknown host key fails validation. Treated by `limen catalog` as non-socket metadata |
| `requires.limen` | Omitted (accepts any active helper API version) | Optional semantic version range string requiring complete three-part numeric versions (`major.minor.patch`) with no leading or trailing spaces, no tabs or line breaks, and no shorthand forms. Combines exact versions or `=`, `>`, `>=`, `<`, `<=`, `^`, and `~` comparators by space AND and `||` OR with no blank branches. Caret prefixes cap upgrades at the next leftmost non-zero increment (nonzero major allows minor or patch, zero major with nonzero minor allows patch, and double-zero locks patch), while tilde prefixes allow only patch bumps |

Managing external third-party packages required by an individual pack beyond
host-supplied `@limen` utilities and declaring host compatibility keys in
`requires` beyond `limen` are not built yet.

## Seated packs

A target manifest or `.limen/limen.json` (target schema `0.10.0`) can seat reusable
packs declaring checks, Markdown guides, or both through an optional `seats`
map without copying pack files into the repository. Bundled seats use keys
prefixed with `limen/` followed by a lowercase hyphenated pack identifier and
resolve from Limen's bundled `packs/` catalog; external flat-source seats use a
bare pack identifier declared in `target.sources` and resolve offline from
`.limen/local/packs/<id>/` via `.limen/limen.lock`; external library seats use a
library-qualified `@<library>/<pack>` key whose `@<library>` is declared in
`target.sources` and resolve offline from `.limen/local/packs/@<library>/<pack>/`
via `.limen/limen.lock` (forbidding `@limen/<pack>`). Using a bare pack identifier
not declared in `target.sources` is refused during loading, directing you to
the bundled `limen/`-prefixed key form, and referencing a library seat without a
matching `@<library>` entry in `target.sources` is refused. Other
slash-prefixed seat namespaces beyond `limen/` and local seat paths are not built
yet.

```json
{
  "seats": {
    "limen/example-pack": {
      "version": "0.1.0",
      "settings": { "strict": true },
      "off": ["optional-part"],
      "notes": "Enforce repository rules from the bundled pack"
    }
  }
}
```

| Field | Required | Rules |
| :--- | :--- | :--- |
| Seat key | Yes | `limen/<pack-id>` for a bundled pack, bare `<pack-id>` when `<pack-id>` is declared in `target.sources`, or `@<library>/<pack>` when `@<library>` is declared in `target.sources` (where library and pack names are lowercase hyphenated identifiers and `@limen/<pack>` is forbidden); other namespaces, invalid identifiers, or undeclared keys fail validation or loading |
| `version` | Yes | Exact three-part semantic version matching the seated pack manifest |
| `settings` | Yes | JSON object passed to the pack's checks; empty objects are allowed, while arrays and primitives are rejected |
| `off` | No | Optional non-empty list of valid identifiers naming guides, checks, or paired guide-and-check parts of the composed seated pack to exclude (omitted keeps all guides and checks active); any identifier absent from the composed pack aborts seat loading while citing the target, seat key, and unknown identifier |
| `notes` | No | Non-empty string when supplied |

Omitting `seats` or supplying an empty object seats no packs. Exact version
pinning keeps upgrades explicit and prevents silent drift. Seated packs always
load without personal user layers so checks behave consistently across machines
and individual user guides never leak into or override project-seated guidance.
`limen validate`, `limen docs`, `limen catalog --target`, agent packet creation, and
the `commands` gate gather the target's primary pack together with every
declared seat and any transitive sourced or bundled layers they extend strictly
offline from Limen's bundled `packs/` catalog or from `.limen/local/packs/` via
`.limen/limen.lock` (checking lockfile `tag` entries for library packs), rejecting
missing packs, unsupported namespaces, `@limen` library references, undeclared
bare or library seat keys, lockfile or tag mismatches, tampered nested packs,
manifest identifier mismatches, missing guides, unknown `off` exclusions, and
version mismatches while naming both expected and actual versions. Gathering
primary and seated packs together lets document kinds specialize across the
primary pack and any seated packs regardless of seat key order, and excluding
guides or checks through `off` leaves that seat's document kinds and any typed
documents stored in its `.limen/seats/<seat-key>/` folder (including nested
`.limen/seats/@<library>/<pack>/` folders for seated library packs) active (see
[documents.md](documents.md)). Because opening
an agent packet loads seated packs immediately, seat errors abort before the
agent session begins; version drift occurring after packet creation is still
rejected during post-work command checks.

A pack manifest (schema `0.6.0`) can declare optional ordered `guides` and
`checks` lists. Declared `guides` take effect both across a target's composed
pack layers and whenever a target seats that pack, while `checks` run whenever
a target seats that pack. When present, each list must be non-empty, forbid
unrecognized keys on its entries, and contain unique identifiers within the
manifest (repeating an identifier within the same manifest fails validation
while citing the pack or seat and duplicated identifier).

Guides and checks share one identifier namespace per pack, so a guide and a
check with the same identifier form one pack part. A convention that instructs
agents beforehand and verifies results afterward can use one shared name,
letting a seat suppress both together with a single entry in `off`. Extending
layers that reuse a guide or check `id` override the earlier entry in place,
and seat `off` exclusions filter after layer composition so disabling an
identifier suppresses whichever layer's definition prevailed without exposing
shadowed lower-layer text. Loaded packs expose composed guides with their
content and origin metadata, and loaded seats expose filtered active guides and
checks alongside an `off` record splitting excluded guide and check
identifiers.

| `guides` field | Required | Rules |
| :--- | :--- | :--- |
| `id` | Yes | Lowercase hyphenated identifier, unique within one manifest |
| `path` | Yes | Pack-relative Markdown path resolving inside the pack folder with no wildcards or parent-directory traversal and a case-insensitive `.md` or `.markdown` suffix; missing files or unsupported suffixes abort loading while citing the pack or seat and path |
| `claim` | Yes | Non-empty single-line string containing no line breaks stating what following the guide establishes |

Every agent step (coding sessions, siloed writing, and handoffs) receives all
active guides from each pack seated for that target, embedded verbatim without
truncation in the packet's `Guides` section after any role guides and composed
target pack guides (see [sprint.md#embedded-guides](sprint.md#embedded-guides)).
When a seated pack is also one of the target's composed pack layers and that
guide identifier is already supplied by the target's composed guides, it
appears once rather than duplicating; an unrelated seated pack may reuse the
same guide identifier and both appear under their own headings.

| `checks` field | Required | Rules |
| :--- | :--- | :--- |
| `id` | Yes | Lowercase hyphenated identifier, unique within one manifest |
| `claim` | Yes | Non-empty string stating what passing guarantees |
| `run` | Yes | Non-empty array of non-empty command argument strings whose curly-brace tokens are validated against `{pack}`, `{snapshot}`, `{settings}`, and `{findings}` at pack load time |

Check, status, and import plugs share one placeholder registry, validator, and
expander. Pack loading validates every curly-brace token inside `checks[].run`
arguments against the four permitted check placeholders below, rejecting
unrecognized or cross-socket placeholders immediately with an error naming the
socket and its permitted placeholders. There is no escape syntax for literal
curly-brace pairs inside plug command arguments. Before launching a seated
check, Limen expands recognized placeholders in a single pass per argument so
substituted values containing curly-brace sequences are never re-expanded,
leaving arguments without placeholders unchanged.

| Placeholder | Expands to |
| :--- | :--- |
| `{pack}` | Execution directory of the pack layer that declared the check: the installed directory for local installed packs, the original directory for exempt non-`@limen` external packs, or an isolated staged copy outside Limen's tree beside a self-contained `@limen` helper copy and generated alias configuration for bundled and other external packs |
| `{snapshot}` | Absolute path to the version-1 run snapshot JSON file |
| `{settings}` | Absolute path to the per-check JSON settings file written beside the run snapshot outside the worktree |
| `{findings}` | Optional. Absolute staging path inside the run directory outside the worktree where the check may write a structured JSON findings report |

In a sprint's `commands` gate, active seated checks (every check declared by a
seated pack whose identifier is not listed in its seat `off` list) run after
brief `Done when` commands and applicable target standing `checks`, ordered
alphabetically by seat key for determinism. Seated checks share the full
worktree directory and worktree environment variables with target standing
checks and never run inside a read-restricted role silo. Because worktrees hold
no project seat configuration, Limen writes each check's `settings` object to a
dedicated JSON file beside the run snapshot outside the worktree, keeping the
worktree clean and preventing scripts from reading untracked project folders.
Scoping seated guides to specific agent roles, parameterizing seated guide text
from seat settings, escaping literal curly-brace sequences in plug command
arguments, and disabling an individual extended-layer entry independently of
the composed pack's winning identifier from a seat are not built yet.

Findings collection activates only when `{findings}` appears in a seated
check's `run` arguments. Staging the file inside the run directory outside the
worktree prevents checks from accidentally committing findings output, and
treating an absent file as a normal no-op leaves silent checks unaffected with
no findings file saved. When a check writes a file to `{findings}`, the runner
validates it against the published findings schema (version `0.2.0`; see
[schemas.md#findings-schema](schemas.md#findings-schema)) after the check
exits. Valid reports are preserved in the run `logs/` folder beside the check
log regardless of whether the check exited `0` or non-zero, because failing
checks are the primary source of structured findings. Saved reports are named
using the node id, attempt number, and check id, adding the seat slug when a
filename collision occurs so multiple seats sharing a check id never overwrite
each other. Downstream consumers should locate saved reports through the seated
check result's `findingsFile` field rather than hardcoding the log filename
pattern. If the staged file holds malformed JSON or violates the findings
schema, the runner discards the staged file, omits `findingsFile`, emits a
one-line diagnostic in `findings` and feedback, and fails the check even when
its exit status was `0`.

| Exit status | Outcome | Summary and findings |
| :--- | :--- | :--- |
| `0` | `passed` | Standard output line one is the summary (falling back to `<id> passed` when blank); remaining non-empty stdout lines are findings |
| `1` | `failed` | Standard output line one is the summary (falling back to `<id> failed` when blank); remaining non-empty stdout lines are findings |
| Any other exit or launch failure | `error` | Summary is `the check could not run`; non-empty standard error lines are findings |

Separating exit `1` rule findings on standard output from execution errors on
standard error keeps rule violations distinct from broken scripts or missing
tools. Any seated check that exits non-zero or fails to start fails the
`commands` gate and blocks commit. When a run directory is configured, each
seated check writes full verbatim standard output and standard error to
`logs/<node>-<attempt>-<n>.log` inside the run directory and appends a
parenthesized log location note to failing summaries and feedback (see
[workflows.md#command-logs](workflows.md#command-logs)). Gate summaries tally
seated checks separately from brief commands and target standing checks
(omitting seated execution totals when none run and naming failed seat and
check identifiers on failure), and append total and per-seat excluded check
counts whenever any seated check is disabled through `off`, even when zero
seated checks execute; excluding guide-only parts adds no excluded-check count.
Gate details record every executed result in a `seated` array (empty when none
run) carrying `seat`, `id`, `claim`, `ok`, `status`, optional `code`,
`summary`, `findings`, the executed command text, the settings file path, the
optional relative log location, and optional `findingsFile` (giving the
run-relative path in the run `logs/` directory where a validated findings
report was kept, omitted when `{findings}` is unused, no file is written, or
validation fails), plus an optional `seatedOff` array of objects pairing each
seat key with its excluded check identifiers (omitted when no seated checks are
excluded).

### The versions pack

The bundled `versions` pack (`0.1.0`) is a standalone seatable pack with no
inherited packs, no roles, and no embedded project names. Its manifest declares
`requires.limen` (`^0.1.0 || ^0.2.0`), and its scripts depend strictly on `@limen` alongside
their own local modules, with no imports from private host aliases. It validates declared
manifest versions across TOML and JSON documents under either `semver` or the
four-part dotted `cargo-build` scheme through two checks, `versions-agree` and
`bump-follows-commits`, and ships a standalone JSON-emitting `scheme` CLI
alongside a reusable `schemes` library. It supports single-version
repositories, multi-package repositories where independently versioned units
live in separate directories, and hybrid repositories combining both in one
configuration. Checks strictly verify version agreement and bump sufficiency
without modifying manifests or creating git tags, and they require Lune
whenever any configured manifest uses TOML because Lute lacks native TOML
decoding and raises an unsupported error (see [runtimes.md](runtimes.md)). Each
check reads configuration solely from its settings JSON document and inspects
manifests solely inside the target worktree, never reading a project's `.limen/`
folder.

```json
{
  "seats": {
    "limen/versions": {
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
| `scheme` | Yes | `"semver"` or `"cargo-build"`. Shared across all units and any top-level `declared` entries |
| `build` | Required for `cargo-build`; optional for `semver` | `"commits"` (total commits in `HEAD` ancestry in repository mode, or path-filtered commits touching each unit's directory in unit mode) or `"release-count"` (all git tags reachable from `HEAD` in repository mode, or reachable valid tags matching each unit's prefix in unit mode). Shared across all scopes; omitting `build` or supplying an unknown value under `cargo-build` exits with status `2` |
| `declared` | Required when `units` is omitted; optional otherwise | Non-empty array of `{ "file", "key" }` entries resolved from the repository root. Can be combined with `units`; omitting both top-level `declared` and `units` exits with status `2`. Each `file` is a relative worktree path using forward slashes only, disallowing drive roots, leading slashes, backslashes, and `..` traversal, and ending in `.toml` or `.json` regardless of case. Each `key` is a non-empty dotted path with no empty segments descending strictly through nested key-value tables to a string value |
| `units` | Required when `declared` is omitted; optional otherwise | Array of unit rule objects (`glob`, `declared`, `tag`) for multi-package repositories. Omitting `units` runs repository-wide mode using top-level `declared` entries only |
| `units[].glob` | Required on each unit rule | Worktree-relative directory glob supporting single-segment wildcards (`*`, `?`) and recursive multi-segment wildcards (`**`). Forbids empty segments, `.` segments, and `..` traversal; trailing separators are stripped, non-directory entries and hidden `.git` and `.limen` folders are skipped, and matched folders run in sorted lexicographical order |
| `units[].declared` | Required on each unit rule | Non-empty array of `{ "file", "key" }` entries following the same path, `.toml` or `.json`, and dotted-key rules as top-level `declared`, resolved relative to each matched unit directory |
| `units[].tag` | Required on each unit rule | Non-empty, whitespace-free tag prefix template string; every `{name}` placeholder expands literally to the matched unit's leaf directory name |

Dotted keys address nested key-value tables unambiguously, so stepping through
any array or TOML table array aborts with an explicit finding naming the array
segment rather than guessing an index. Reading version values nested inside
TOML arrays of tables is not built yet.

#### Multi-package units

When a repository holds independently versioned packages in separate folders,
configure `units` with one or more directory glob rules, either alone or
alongside top-level `declared` entries for root artifacts:

```json
{
  "seats": {
    "limen/versions": {
      "version": "0.1.0",
      "settings": {
        "scheme": "semver",
        "units": [
          {
            "glob": "packages/*",
            "declared": [
              { "file": "package.json", "key": "version" }
            ],
            "tag": "{name}-v"
          }
        ]
      }
    }
  }
}
```

Each matched directory becomes a unit named after its final path segment, and
every configured scope runs to completion in sorted lexicographical order so a
single check run reports every failing unit at once. Summary and finding lines
for each unit are prefixed with its unit name to isolate failures to the
package that caused them. Because `{name}` always expands literally to the leaf
directory name, folder names containing punctuation expand safely without
pattern escaping, though identically named folders under separate parent trees
collide if they share the same tag template.

Worktree layout issues discovered while resolving units fail the check with
exit status `1` so they report together with version findings in one pass,
while invalid settings fail with exit status `2`. A check fails with status `1`
if any unit rule matches no directories, if more than one rule matches the same
directory, or if two resolved units expand to the same tag prefix.

Both `semver` and `cargo-build` support prereleases and core-only ordering.
Version strings must be non-empty and free of whitespace; core numbers, numeric
prerelease parts, and the fourth `cargo-build` part must be base-ten integers
without leading zeros, while prerelease labels in both schemes and `semver`
build labels allow only ASCII letters, digits, and hyphens. Under
`cargo-build`, plus-prefixed (`+`) build metadata is rejected; inputs may omit
the fourth dotted build segment so repositories storing three-part versions in
manifests or git tags work cleanly, while four-part versions are emitted
whenever a build number is computed or supplied.

`versions-agree` validates every declared manifest entry and verifies that they
agree. When `units` is configured, it checks agreement inside each unit
independently (and at repository scope when top-level `declared` is also set),
allowing packages to hold distinct versions. Under `semver`, it compares exact
raw version strings including build metadata so formatting or metadata drift is
caught; under `cargo-build`, it compares parsed cores so three-part and
four-part entries with equal cores agree while dynamic build counters vary.

`bump-follows-commits` enforces manifest agreement first and then confirms that
each scope's declared version meets or exceeds the bump implied by Conventional
Commits after its newest version tag reachable on `HEAD` ancestry. Scoping tag
discovery to tags merged into `HEAD` prevents higher tags on unmerged branches
from inflating the expected bump, and caching merged tag and commit lookups
once per run keeps multi-package repositories fast. In repository-wide mode,
discovery accepts at most one optional leading `v` prefix, prefers the closest
decorated reachable tag, and breaks same-commit ties by highest version then
lexicographical tag order. In unit mode, discovery walks date-ordered decorated
commits merged into `HEAD` to locate each unit's newest tag whose exact literal
prefix is followed immediately by a valid version under the active scheme,
breaking same-commit ties by highest parsed version. Requiring an exact literal
prefix plus strict version parsing prevents one package's tag from matching
another package whose name is a leading substring, though skewed commit
timestamps across merged branches can affect which commit's tag is chosen when
multiple commits carry tags for the same unit. Commit inspection for a unit
filters history with native git pathspecs scoped to that unit's current
directory, so commits touching only files outside the folder (such as shared
internal libraries or root workspace files) never trigger a bump for that unit.
If no matching reachable version tag exists for a scope, that scope passes with
an explanatory notice.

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
`release-count`) and count in its output. With `commits`, repository-wide mode
counts full `HEAD` ancestry while unit mode counts path-filtered commits
touching that unit's current directory (which can differ from release tools
that count repository-wide commits, follow folder renames, retain simplified
merge commits, count from a baseline, or include shared dependency changes).
With `release-count`, repository-wide mode tallies all git tags reachable in
`HEAD` history regardless of version validity, whereas unit mode counts only
reachable tags merged into `HEAD` that match the unit's prefix and parse as
valid versions so unrelated tags and other packages' releases do not inflate a
unit's build number.

Both checks accept a version-1 snapshot JSON document or repository directory
as their first argument and a settings JSON location (resolved relative to the
worktree when not absolute) as their second argument. They exit `0` on success,
`1` on manifest, version, agreement, unit-resolution, or insufficient-bump
findings printed to standard output, and `2` on bad arguments, invalid settings
or snapshot, missing TOML capability, or git errors printed to standard error.

| Interface | Arguments / Exports | Output and defaults |
| :--- | :--- | :--- |
| `versions-agree` check | `<snapshot \| dir> <settings-json>` | Both arguments required. Validates internal agreement independently per resolved unit (and at repository scope when top-level `declared` is set), writing summary and finding lines to stdout (prefixed with unit names in unit mode); exits `0`, `1`, or `2` |
| `bump-follows-commits` check | `<snapshot \| dir> <settings-json>` | Both arguments required; passes a scope with a notice when no matching version tag is reachable from `HEAD`. Evaluates each resolved unit against path-filtered commits since its newest reachable prefixed tag (plus optional repository scope), writing summary, manifest findings, driving commits, and `cargo-build` source count to stdout; exits `0`, `1`, or `2` |
| `scheme` CLI `parse` | `<scheme> parse <version>` | All three arguments required. Prints one-line JSON with `scheme`, `raw`, `version`, `core`, `major`, `minor`, `patch`, `prerelease`, and optional `build`; exits `0`, `1`, or `2` |
| `scheme` CLI `compare` | `<scheme> compare <versionA> <versionB>` | All four arguments required. Prints one-line JSON with `scheme`, `a`, `b`, `order` (`-1`, `0`, or `1`), and `relation` (`lt`, `eq`, or `gt`); exits `0`, `1`, or `2` |
| `scheme` CLI `next` | `<scheme> next <version> <impact> [--build <n>]` | `impact` is `none`, `patch`, `minor`, or `major`; optional `--build` is a non-negative integer. Prints one-line JSON with `scheme`, `current`, `impact`, `next`, `core`, and `build`. When `--build` is omitted, `cargo-build` keeps its current numeric build or defaults to `0`, while `semver` carries over build metadata solely when `impact` equals `none`; exits `0`, `1`, or `2` |
| `schemes` library | Exports types `Version`, `PrereleaseId`, `Scheme`, `Impact`, validators `isScheme`, `isImpact`, parsers `parse`, `parseTag`, formatters `format`, `formatCore`, ordering helpers `compare`, `relation`, and advancement `next` | Pure Luau library. Optional `build` parameter on `next` defaults to `nil` (`cargo-build` keeps its current numeric build or falls back to `0`; `semver` keeps build solely when `impact` equals `none`) |

The standalone `scheme` CLI exits `0` with a single JSON line on success, `1`
when parsing a malformed version or computing an invalid bump, and `2` for bad
flags, unrecognized actions, or invalid scheme or impact names. Per-unit
versioning schemes, non-glob unit discovery, relative-path tag placeholders,
manifest editing, git tag creation, a `contract-bumped` check, changelog or
release-note authoring, and an automated release workflow are not built yet.

### The pins pack

The bundled `pins` pack (`0.1.0`) is a standalone seatable check pack with no
parent extensions, no roles, and no project-specific identifiers. Its manifest
declares `requires.limen` (`^0.1.0 || ^0.2.0`), and its scripts depend strictly on `@limen`
alongside their own local modules, with no imports from private host aliases. It runs one
check, `pins-agree`, to verify local commit-pin consistency across pesde TOML
manifests, their adjacent lockfiles, and locally installed peers inside a
repository. `pins-agree` operates strictly offline (never contacting a network,
fetching external repositories, invoking pesde, or resolving locked git tree
identifiers to commits) and requires Lune's built-in TOML decoder so manifests
and quoted lockfile graph keys containing spaces and punctuation parse
accurately; running under Lute terminates immediately with exit code `2`
explaining that TOML support requires Lune (see [runtimes.md](runtimes.md)).
The check reads configuration solely from its settings JSON document and
inspects manifests, adjacent lockfiles, and local package stores solely inside
the target worktree.

```json
{
  "seats": {
    "limen/pins": {
      "version": "0.1.0",
      "settings": {
        "manifests": ["pesde.toml", "packages/*/pesde.toml"],
        "allow": [
          { "repo": "example/shared-lib", "revs": ["a1b2c3d", "e4f5a6b"] }
        ]
      }
    }
  }
}
```

| Setting | Required | Rules |
| :--- | :--- | :--- |
| `manifests` | Yes | Non-empty array of non-empty relative glob patterns matching pesde TOML manifests inside the worktree, forbidding absolute prefixes, backslashes, and parent-directory (`..`) traversal. Literal paths without wildcards fail if no matching manifest exists, and matching zero manifests overall also fails |
| `allow` | No | Optional array of cross-manifest split exemptions (defaulting to an empty list, permitting no splits). Each entry requires a non-empty `repo` string and a non-empty `revs` array of non-blank commit strings. Applies strictly to agreement between different manifests and never excuses adjacent lockfile or installed peer mismatches |

Manifest parsing, lockfile reading, and installed-store resolution live in a
dedicated reader module separate from agreement checking so additional package
managers can plug in beside pesde without altering the core check. During
recursive manifest discovery, `pins-agree` skips version-control, Limen metadata,
Node dependency, and pesde package container or store directories so wide
recursive globs can be configured safely without pulling installed dependency
manifests into workspace agreement checks. Across every matched manifest, it
collects entries under `dependencies`, `dev_dependencies`, and
`peer_dependencies` that declare both non-empty `repo` and `rev` strings (plus
an optional relative `path` string for monorepo sub-packages), skipping
version-range and registry-only entries.

`pins-agree` enforces three consistency rules:

- **Cross-manifest agreement:** Every manifest pinning the same normalized
  repository must specify one commit revision unless `allow` explicitly covers
  every observed revision. Repository comparison trims whitespace and strips
  trailing slashes, trailing `.git` suffixes, and case-insensitive GitHub HTTP
  or HTTPS prefixes so shorthand `owner/repo` notation and full GitHub URLs map
  to one key, while non-GitHub hosts retain their host prefix. Normalization
  preserves letter casing and strips only the GitHub host prefix, so case
  differences or shorthand versus full URLs on non-GitHub hosts remain distinct
  keys. Commit strings compare literally after trimming whitespace, so mixing
  short and full hashes for the same commit across manifests reports a
  disagreement. Multiple `allow` entries referencing the same normalized
  repository combine their permitted revision lists, and every observed
  revision of a split repository must appear in the combined list for the split
  to pass. Unauthorized splits exit `1` naming the repository, revisions, and
  manifests.
- **Adjacent lockfile agreement:** Whenever a pesde lockfile exists beside a
  discovered manifest, every direct git pin in the manifest must correspond to
  a direct git entry in that lockfile sharing the same alias, normalized
  repository, and commit revision. Comparison is bidirectional by alias so both
  unlocked manifest pins and stale lockfile aliases left behind after removing
  a pin from the manifest are caught, and when multiple entries share an alias
  across dependency groups both sides must match on repository and revision.
  Repository comparison uses the same normalization as cross-manifest checks,
  equating shorthand names with full repository URLs including trailing `.git`
  suffixes, while dependency kind and optional subpath fields are not
  cross-checked against the manifest. Mismatched repositories or revisions,
  manifest aliases missing from the lockfile, and stale lockfile aliases exit
  `1` while naming the manifest, alias, lockfile, and differing values. `allow`
  exemptions never waive a discrepancy between a manifest and its own adjacent
  lockfile, because an approved multi-version split between separate manifests
  is intentional whereas a lockfile mismatch always signals a stale lockfile or
  an unapplied pin edit.
- **Installed peer agreement:** Whenever a pinned dependency is installed
  locally inside the consuming manifest's own folder, any commit-pinned peer it
  declares that the consumer manifest also pins must match the consumer's
  commit, exiting `1` on conflict. `allow` exemptions apply strictly to
  cross-manifest splits and never suppress peer mismatches between an installed
  package and its direct consumer. Commit-pinned peers that the consumer
  manifest does not pin at all are skipped, while unreadable installed
  manifests fail the check.

Lockfile verification compares only direct git dependencies, identifying them
by either a git reference type or the presence of repository or revision fields
in the direct specifier so git pins are still validated even when package
reference metadata is omitted. Registry dependencies and transitive graph
entries without a direct specifier are ignored. Because pesde lockfile entries
record git tree identifiers rather than commit hashes, `pins-agree` checks the
direct specifier's recorded repository and revision instead of resolving a tree
identifier back to a commit, keeping verification deterministic and completely
offline. Lockfiles are decoded exclusively through the runtime's TOML parser
so quoted graph keys with spaces and version suffixes parse accurately. Both
flat single-level graph tables (combined package-and-version keys) and
two-level nested graph tables (package tables containing version tables) are
supported, with direct entries structured as arrays of an alias string, a
specifier table with non-empty string repository and revision fields, and an
optional dependency kind string. Missing lockfiles emit an informational note
on standard output and still pass (matching uninstalled packages so
repositories without generated lockfiles are not blocked), and a valid pesde
lockfile header with no graph table is accepted as having zero locked entries.
Invalid TOML, direct git entries with missing or empty repository or revision
strings, non-array direct entries, graph nesting deeper than two levels, and
unrecognized lockfile layouts without a graph table (such as importer-based or
package-list formats) all fail cleanly rather than passing silently.

Installed dependency lookup stays strictly inside each consuming manifest's own
folder rather than sharing installs across sibling folders, because each
manifest manages its own local package container and an install elsewhere does
not establish which peer commit a consumer loads. Lookup prioritizes the
package container matching the manifest's target environment (`roblox`,
`roblox_server`, `luau`, or `lune`) before falling back to the remaining
containers, and resolves each package in three tiers: generated linker modules
first (covering both string-require and Roblox instance-chain linkers), direct
store layout patterns second, and a bounded four-level scan inside the hidden
pesde package store last using heuristic matching including 7-character
hexadecimal commit-prefix comparisons. Because installing packages belongs to
workspace setup rather than pin validation, dependencies that are not installed
locally emit informational notes on standard output instead of failing the
check. Package-store discovery follows observed pesde conventions rather than a
formal specification, so a pesde upgrade changing container layouts or linker
syntax can cause installed packages to appear as uninstalled notes.

`pins-agree` accepts a version-1 snapshot JSON document (requiring `version`
`1` and a non-empty `worktree` field) or a repository directory as its first
argument, and a settings JSON location (resolved relative to the worktree when
not absolute) as its second argument. Passing runs exit `0` with a single-line
status summary on standard output reporting manifest, repository,
allowed-split, and installed-package counts alongside checked and absent
lockfile counts (omitting the lockfile clause when no manifests are evaluated),
followed by informational note lines for uninstalled dependencies and each
manifest lacking a lockfile. Rule violations exit `1` with findings on standard
output, and invalid arguments, bad settings or snapshots, or missing TOML
decoding exit `2` on standard error.

| Interface | Arguments / Shape | Output and defaults |
| :--- | :--- | :--- |
| `pins` pack | Seatable check pack (`0.1.0`) with no roles, no parent extensions, and one check (`pins-agree`) | Not seated unless configured in `seats` on a target |
| `pins-agree` check | `<snapshot \| dir> <settings-json>` | Runs whenever `limen/pins` is seated; both arguments required. Automatically verifies adjacent lockfiles alongside cross-manifest and installed peer rules, writing a passing summary (including checked and absent lockfile counts when manifests are evaluated), findings, and missing-lockfile or uninstalled-dependency notes to stdout (exits `0` or `1`), or operational errors to stderr (exits `2`) |
| `manifests` setting | Non-empty array of safe relative glob patterns matching pesde TOML manifests | Required; no default |
| `allow` setting | Optional array of `{ "repo", "revs" }` exemption objects | Defaults to an empty list; applies strictly to cross-manifest revision splits and never exempts a manifest from matching its own adjacent lockfile or installed peers |
| Commit-pinned dependency entry | TOML table entry under `dependencies`, `dev_dependencies`, or `peer_dependencies` with non-empty string `repo` and `rev` fields and optional relative `path` | Entries lacking both `repo` and `rev` strings are ignored |
| Pesde lockfile input | TOML lockfile beside a manifest holding a flat or two-level nested graph table whose direct entries are arrays of alias string, specifier table with non-empty repository and revision strings, and optional dependency kind string | Optional per manifest; absent lockfiles skip lockfile verification with an informational note, and a valid pesde header with no graph table counts as zero locked entries |

Verifying that a lockfile's recorded git tree identifier corresponds to the
pinned commit hash, cross-checking optional lockfile dependency kind or subpath
fields, supporting lockfile formats without a graph table, checking whether
pinned commits are up to date with upstream remotes, and supporting
commit-pinning package managers beyond pesde are not built yet.

## The commit policy

A pack's `policies.commits` declares commit rules as data, each naming the
check that evaluates it.

| Check | Fails a message when |
| :--- | :--- |
| `header` | Its subject is not `<type>(<scope>): <summary>`, its type is not in `types`, its scope is not in `scopes`, or it omits the scope and its type is not in `scopeOptional` |
| `header-length` | Its subject is longer than `max` characters |
| `body-lines` | Its body has more than `max` lines that are not trailers |
| `body-line-length` | A body line is longer than `max` characters |
| `forbid` | It matches any entry in `patterns`, each a Lua pattern paired with the `detail` string reported in findings |
| `ascii` | It contains a non-ASCII byte |
| `dashes` | It uses a dash as punctuation outside inline `code` |
| `summary-words` | Its summary starts with a word in `notImperative` or `declarative` |

`base` enforces Conventional Commits with commitlint's types and a header
length limit of 100, forbids trailers or footers naming a tool or model, and
requires ASCII. A project's layer can narrow types, list valid scopes, and
forbid references to private planning (for example, `limen`'s pack adds a rule
forbidding planning references). `examples/person/` adds a 6-line body limit,
forbids dashes as punctuation, and enforces the imperative mood. Every finding
names its rule:

```sh
$ lune run limen commits check main~3..main --target ../project
1a2b3c4 feat: add request retry handling
    header: a feat names its scope, as feat(<scope>): ...
3 commit(s) in main~3..main, 1 breaking the commit policy of base and project
```

`limen commits check` exits `1` when any commit breaks the policy, making it
usable in git hooks. Merge commits are skipped, matching commitlint. The
`commit-rules` check script, `limen commits check`, and the deterministic
`commit` step share one pure commit convention evaluator (with no dependency on
runtime helpers or harnesses) so all three agree on every commit range. In that
shared module, `commits.parse` parses a raw commit message string into a
`Message` record holding `subject`, `body` lines, optional `kind`, `scope`, and
`summary` fields, `raw` text, and a `breaking` boolean (defaulting to `false`
unless an exclamation mark precedes the subject colon or a breaking-change
footer line is present). `commits.entries` parses git log text formatted with
`logArgs` into an array of `Entry` records pairing each commit `sha` with its
parsed `Message`, returning an empty array when the log contains no entries.

## The comment policy

A pack's `policies.comments` caps comment block lengths across implementation
comments, opening module headers, and doc comments in Rust and Luau files,
layered rule by rule in the same way as the commit policy. Setting separate
caps per category keeps long rationale inside anchored notes rather than source
comments while letting packs tune module headers and doc comments independently
(see [notes.md#comments-and-comment-baselines](notes.md#comments-and-comment-baselines)).

| Check | Default | Fields and rules |
| :--- | :--- | :--- |
| `implementation-lines` | Unconfigured (no cap unless set by a pack) | Caps implementation comment blocks. Requires `max` (a whole number of at least `1`), allows optional boolean `off`, and rejects `public` |
| `module-lines` | Unconfigured (no cap unless set by a pack) | Caps opening module comment headers before any code. Requires `max` (a whole number of at least `1`), allows optional boolean `off`, and rejects `public` |
| `doc-lines` | Unconfigured (no cap unless set by a pack); `public` defaults to `false` when omitted | Caps doc comment blocks. Requires `max` (a whole number of at least `1`), allows optional boolean `public` and optional boolean `off`. By default (`public` omitted or `false`), checks only non-public declarations so public API documentation stays uncapped; setting `"public": true` caps public declarations as well |

```json
{
  "id": "comments",
  "version": "0.1.0",
  "rules": [
    { "id": "implementation-lines", "check": "implementation-lines", "max": 6 },
    { "id": "module-lines", "check": "module-lines", "max": 20 },
    { "id": "doc-lines", "check": "doc-lines", "max": 12 }
  ]
}
```

Exempting public doc comments by default keeps internal rationale from
migrating into private doc comments without truncating public API reference
material. Policy validation accepts only these three check names and rejects
unknown checks, non-integer or below-one `max` thresholds, non-boolean `public`
values, and `public` set on `implementation-lines` or `module-lines`. Rules
marked `"off": true` are skipped when resolving active caps.

`base` sets no line limits so comment length stays a personal or project
choice; `examples/person/` sets `implementation-lines` `max` to `6`. Without a
layer activating any of the three length rules, the `comments` gate enforces
only its planning-reference check and passes with a summary noting that no
comment block cap is configured.

## Document kinds

A pack manifest (schema `0.6.0`) can declare an optional `kinds` socket mapping
lowercase hyphenated kind identifiers to pack-relative JSON kind definitions
(kind schema `0.4.0`), omitted when a pack defines no document kinds. Core
tooling defines no built-in document kinds or planning methodology terminology;
every kind comes exclusively from packs.

Each kind sets a semantic `version`, an optional `extends` parent reference
(`<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>`, forbidding
`@limen`), a Draft 2020-12 front matter JSON `schema` (whose root must be an
object), ordered level-2 Markdown `sections` (`heading`, boolean `required`,
and optional `description`), optional scalar identity `key`, optional
cross-document `references` (`kind` as `<pack>/<kind>` or
`@<library>/<pack>/<kind>` and optional boolean `many`), optional `status` and
`import` plug command arrays, and optional `description`, `template`, and
`guide` assets. Pack loading and `limen validate` audit every kind eagerly
rather than waiting for documents to be checked, rejecting malformed JSON,
invalid front matter schemas (including keywords unsupported by the built-in
checker, such as `format`), non-object root schemas, duplicate section
headings, missing `template` or `guide` assets, unrecognized or cross-socket
curly-brace placeholders in `status` or `import` commands, cyclic inheritance,
and invalid specializations.

Across inherited layers of one pack, a higher layer may override an existing
kind identifier only by specializing that exact lower-layer
`<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>` reference
(narrowing its front matter schema, preserving its inherited key field name,
reference cardinalities, headings, and order, and retargeting inherited
references only to subtypes of the base target) or by raising its semantic
version, which skips specialization checks.
When a target loads, Limen gathers its primary pack and all seated packs together
before resolving kinds into one registry. A kind can specialize any base kind
declared in the primary pack's layer stack or in any seated pack and its layers
irrespective of seat key order, and disabling guides or checks through a seat's
`off` exclusions leaves that seat's kinds and any typed documents in its seat
folder under `.limen/seats/` active. All single-pack semantics
carry over across pack boundaries: schema narrowing checks, inherited keys and
references, `{pack}` directory binding on inherited status and import plugs to
the originating base pack, shared key uniqueness across an inheritance
hierarchy, polymorphic base-kind filtering, and references accepting cross-pack
descendants. Identical duplicates from shared base layers harmonize by version
and content digest across every pack view, whereas inactive base packs, version
mismatches, missing base kinds, conflicting duplicate definitions, multi-pack
cycles, and widened schema constraints fail validation while naming both
participating kinds or packs. See [documents.md](documents.md) for the kind
definition format, specialization rules, identity keys, references, relative
link checks, status and import plugs, typed Markdown document authoring,
importing legacy Markdown files, and `limen docs` commands.

## Pack catalog

`limen catalog` prints an on-demand overview of pack sockets, discovered packs
and their contributions, defined document kinds, a socket coverage matrix, and
an optional target view to standard output:

```sh
lune run limen catalog [--packs <directory>]... [--target <directory-or-id>] [--pack <pack-or-qualified-id>] [--format markdown | json]
```

Generating the catalog on demand from live schemas, manifests, and readmes
keeps output accurate as packs evolve instead of relying on cached or
hand-maintained inventories that drift out of date. The command is strictly
read-only: it creates, modifies, or deletes nothing in the workspace, pack
repositories, or target directories. By default it prints Markdown covering
bundled packs with no target section; passing `--format json` prints a
version-1 JSON document conforming strictly to the published catalog schema
(version `0.5.0`; see [schemas.md#catalog-schema](schemas.md#catalog-schema)).

| Option | Default | Rules |
| :--- | :--- | :--- |
| `--packs <directory>` | None (only bundled packs are scanned unless `--target` is also passed) | Repeatable; takes one search directory path per occurrence to scan recursively for packs |
| `--target <directory-or-id>` | None (target layers and seats are omitted) | Single occurrence; accepts a target directory or target identifier, adds the target's local and installed packs to discovery, and includes the target composition view |
| `--pack <pack-or-qualified-id>` | Unset (includes all discovered packs and kinds) | Filters catalog output to one pack using either an exact `@<library>/<pack>` identifier or a bare pack name `<pack>`. When `--target` is supplied, prioritizes active target packs and falls back to all discovered packs only when none match in the target; fails listing all sorted qualified candidates when multiple matching packs share a bare pack name |
| `--format markdown \| json` | `markdown` | Single occurrence; accepts only `markdown` or `json` |

Passing unknown options, missing option arguments, repeated `--target` or
`--format` flags, or any format besides `markdown` or `json` fails with exit
code `2` and usage output on standard error. Missing search directories,
unreadable or malformed pack manifests lacking required `id` or `version`
fields, or invalid targets fail with exit code `1` and diagnostics on standard
error.

### Sockets and discovery

Sockets come dynamically from the published pack schema rather than a fixed
table, so any fillable property added to the pack manifest schema appears
automatically in socket listings, coverage matrix columns, and JSON output.
Pack metadata and layering properties (`id`, `version`, `extends`, `remove`,
`requires`, and `review`) are filtered out through a fixed exclusion list;
every remaining property in the pack schema, including `guides`, becomes a
fillable socket. Sockets are sorted alphabetically by identifier.

Discovery recursively scans bundled packs, every extra directory passed with
`--packs`, and a target's authored local and installed packs when `--target` is
given. Origins are classified as `bundled`, `packs`, `target-local`, or
`target-installed`. Separating authored pack folders from disposable downloads
removes ambiguity when classifying target packs: entries inside `.limen/packs/`
(alongside the target's own local pack) are always classified as
`target-local`, whereas directories inside `.limen/local/packs/<id>/` and nested
`.limen/local/packs/@<library>/<pack>/` are tagged `target-installed` only when
`.limen/limen.lock` lists them, their `pack.json` matches the locked `id` and
`version`, their full file-tree SHA-256 matches the lockfile, and for library
packs their recorded lockfile `tag` matches `<pack>/v<major>.<minor>.<patch>`.
Partial, tampered, unlocked, tag-mismatched, or stray folders placed inside
`.limen/local/packs/` are excluded from catalog results. Locations inside the
invocation working directory are displayed relative to it, while external
locations appear as normalized absolute paths.

Packs sharing an identifier at separate locations are never merged: each copy
appears separately in the pack list and coverage matrix with its own location,
origin, and version. Keeping copies separate preserves visibility when the same
pack identifier exists both as a source checkout and as an older pinned copy
installed inside a target. Identical directory paths are deduplicated
case-insensitively, and both packs and coverage matrix rows are sorted by
identifier, then version, then location.

### Pack details, kinds, matrix, and target view

Each pack entry reports its identifier, semantic version, location, origin,
extended pack list, optional summary, and per-socket contributions. Summaries
are taken from the first sentence of the first paragraph of each pack's readme
rather than a manifest description field, skipping headings, inline code
periods, and common abbreviations; packs without a readme or paragraph omit the
summary.

Contributions list role entries (`id` and `label`), check entries (`id` and
`claim`), guides, document kinds (`kinds`), and launcher, policy, template, and
workflow names. In Markdown output, each pack with declared kinds prints a
`Kinds` bullet and omits that line when the pack declares none. Whenever a
declared kind inherits from an external pack, Markdown output annotates that
kind inline with its nearest foreign ancestor (`<pack>/<kind>` or
`@<library>/<pack>/<kind>`), and JSON
output records that mapping in the pack entry's optional `kindBases` object;
root kinds and same-pack specializations display no base annotation and are
omitted from `kindBases` (with empty maps omitted). When `--target` is passed,
`limen catalog` loads the target's primary pack and seated packs together to
resolve foreign bases across the active pack graph; when run without
`--target`, it infers cross-pack bases by traversing local manifests along
same-pack links only, without validating whether referenced external packs are
active or following transitive links across multiple external packs. Because
partial role overlays often customize ownership or reading rules without
repeating a human-readable label, `limen catalog` reads each role definition and
walks extended lower layers to inherit omitted role labels, falling back to the
raw role identifier if an extended layer is unreachable. Guide contributions
are indexed from declared manifest `guides` paths alongside guides inferred
from each pack's role reading rules and pack Markdown files: wildcard patterns
match Markdown files inside that pack, and literal references are included when
present locally or absent from extended lower layers. Custom
sockets added to the pack schema outside the eight built-in sockets are
summarized generically from manifest values (such as array entries or object
keys) rather than interpreting referenced external files automatically.

The `Kinds` section sits between `Packs` and `Matrix` in Markdown output and
enumerates every document kind defined by discovered packs in a six-column
table (`Kind`, `Version`, `Key`, `Extends`, `Plugs`, and `Description`),
leaving absent optional values blank and displaying `No kinds found.` when no
discovered pack defines any kinds. Inherited identity keys and inherited
`status` or `import` plugs carry an `(inherited)` suffix so readers can tell at
a glance which attributes come from an ancestor kind, while a child kind that
overrides an ancestor plug reports that plug as declared without the suffix.
Packs declaring no kinds add zero rows to the table and zero entries to the
JSON `kinds` array.

To resolve inherited keys and plugs consistently both with and without
`--target` while still surfacing kinds from packs that fail full loading,
`limen catalog` resolves kinds in three stages: reusing already-resolved target
packs (including seated and locally installed target packs), batch-loading
non-target packs with deferred kind resolution so cross-pack references across
discovered pack directories resolve together, and falling back to reading
validated kind definitions with a cycle-safe ancestor lookup map when full pack
loading fails. Inheritance flags compare resolved attributes against each
kind's own raw declaration, running fallback ancestor traversal only when
resolved ancestors are empty or the kind was read raw. Without `--target`,
cross-pack inheritance inspects only packs discovered during the catalog run;
when a non-target pack fails full loading or extends a base kind outside
discovered pack directories, fallback traversal guards against reference cycles
and stops quietly, omitting unresolved inherited keys or plugs without emitting
a warning. Entries sort deterministically by qualified identifier, then
semantic version, then pack location, preserving separate entries when distinct
pack locations define the same kind so multi-location comparisons match the
pack list and coverage matrix.

The coverage matrix lists every discovered pack copy alongside a boolean flag
for each catalog socket, marking a socket `true` when that pack contributes at
least one item to it and `false` otherwise.

When `--target` is passed, output includes a target view showing the target
identifier, manifest file path, configured pack reference, composition layers,
and seated packs. Layers follow the exact lowest-to-highest order used during
validation, marking any active person layer with a `person` boolean in JSON and
a distinct kind label in Markdown. Seats are sorted by seat key and report only
their pinned version and alphabetized top-level setting key names, omitting
setting values so summaries stay concise without exposing verbose configuration
payloads.

| JSON section | Default | Shape and rules |
| :--- | :--- | :--- |
| Root object | `target` omitted when `--target` is not provided; `kinds` is `[]` when no discovered pack defines any kinds | Requires `version` (integer `1`), `sockets`, `packs`, `kinds`, `matrix`, and optional `target`; agrees with the published catalog schema (`0.5.0`) and built-in validator |
| Socket entry | `description` is `""` when the pack schema property has none | Object with non-empty string `id` and string `description` |
| Pack entry | `summary` omitted without a readme paragraph; `extends` is `[]` when unused; `kindBases` omitted when none of the pack's kinds inherit from an external pack | Object with `id` (flat `<id>` or library-qualified `@<library>/<pack>`, forbidding `@limen`), semantic `version`, `location`, `origin` (`bundled`, `packs`, `target-local` for authored packs including `.limen/packs/`, or `target-installed` for lock-verified entries inside `.limen/local/packs/`), optional non-empty `summary`, `extends` list, `contributions`, and optional `kindBases` map from declared kind identifier to `<pack>/<kind>` or `@<library>/<pack>/<kind>` identifying the nearest foreign ancestor kind (empty maps omitted) |
| Pack contributions | Built-in sockets default to `[]`; custom socket keys omitted when empty | Object requiring `roles` (`id` and `label`), `checks` (`id` and `claim`), `guides`, `kinds` (empty array for packs declaring no kinds), `launchers`, `policies`, `templates`, and `workflows`, plus optional string arrays for custom pack-schema sockets |
| Kind entry (`CatalogKind`) | Optional `key`, `extends`, and `description` omitted when absent; `plugs` is `{}` when neither `status` nor `import` is active | Closed object with required pack-qualified `id` (`<pack>/<kind>` or `@<library>/<pack>/<kind>`, forbidding `@limen`), semantic `version` (`major.minor.patch`), and `plugs` (`CatalogKindPlugs`, allowing only optional `status` and `import` keys mapped to `"declared"` or `"inherited"`), plus optional `key` (`CatalogKindKey`, closed object with non-empty `field` string and `inherited` boolean), optional pinned `extends` (`<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>`), and optional non-empty `description` string; empty strings for `key.field` or `description` and extra properties fail validation; sorted by `id`, then `version`, then pack location without collapsing duplicates across locations |
| Matrix row | Every socket maps to `false` without a contribution | Object with `id`, `version`, `location`, and `sockets` mapping each catalog socket identifier to a boolean |
| Target view | `seats` is `[]` when the target declares no seats | Object with `id`, `file`, `pack`, `layers` (each with `id`, `version`, `location`, and `person` boolean), and `seats` (each with `key`, `version`, and sorted `settings` key list) |

Manifest description fields, per-kind front matter schemas, section lists, and
references metadata in catalog entries, and catalog viewers outside standard
output are not built yet.
