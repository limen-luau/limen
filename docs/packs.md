# Packs and layers

A project refines what jig provides without copying it. Each pack declares the
packs it extends, lowest first and pinned to a version, such as
`"extends": ["base@0.2.0"]`. Extended packs resolve against jig's `packs/`
folder (even when the extending pack lives locally inside a project's `.jig/`
folder) and compose recursively. Every pack composes in this order:

1. `base`, the starting point for every project: `engineer` and
   `technical-writer` roles, the base commit policy, and the default record
   template.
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
| A pack check | A higher layer declaring the same check `id` replaces the lower entry in place, and `{pack}` resolves to the folder of whichever layer declared that check |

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
agent packets (see [sprint.md#embedded-guides](sprint.md#embedded-guides)).

If a layer cannot be found, validation reports an error naming both the missing
layer and whatever depended on it, such as a role field or a patched policy
rule.

## Role scope rules

`src/scope/` enforces four boundary rules across every pack and target.
`jig scope check` checks the first; `jig validate` checks the rest for a pack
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
inside the boundary minus `forbids.paths`. Tracked files always come from
`git ls-files` rather than a directory walk, so git-ignored directories are
excluded.

## A person's layer

Personal rules, such as commit body length or summary voice, belong in a pack
outside every repository. Jig lays it over `base` and below the product pack in
every pack it composes, located the way git finds global configuration.

| Source | Used when |
| :--- | :--- |
| `JIG_PERSON` | Set to a pack directory path, or set to empty to disable any person layer |
| `$XDG_CONFIG_HOME/jig/person`, else `~/.config/jig/person` | Contains a `pack.json` |

A person's layer extends nothing because it sits in the same slot under every
project. It can add, patch, or remove rules like any layer. Working without a
person layer is normal; every pack composes and validates without one.
`jig validate` applies it when present, and a sprint run pins it as `person` or
`none`. `examples/person/` provides a starter layer:

```sh
JIG_PERSON=examples/person lune run jig validate packs/jig
```

## A target's layer

A target manifest names one pack, either an `id@version` reference resolved
from jig's `packs/` folder or, inside a project-local `.jig/jig.json`, a
`./`-prefixed relative path to a local pack under `.jig` (see
[targets.md#project-local-targets](targets.md#project-local-targets)). When one
target needs roles, policies, or workflow overrides of its own, give it a pack
that extends the product pack (or `base`) and point the target manifest at it.
Target manifests never hold inline overrides; like Kustomize overlays, every
layer is a pack composed by the same rules and validated by `jig validate`.
Project-local `./` packs do not pin a version on the target itself, though any
`extends` entries inside them resolve and version-check against jig's `packs/`
folder.

`jig validate` on a pack verifies its schema, composed layers, policies, roles,
and boundaries, printing its identity, version, and role count. It resolves
central targets from jig's installation root rather than the caller's working
directory and tolerates a missing central `targets/` folder so standalone packs
validate cleanly.

## Seated packs

A target manifest or `.jig/jig.json` can seat reusable check packs through an
optional `seats` map without copying pack files into the repository. Seat keys
begin with `jig/` followed by a lowercase hyphenated pack identifier, resolving
from jig's bundled `packs/` catalog. External namespaces, local seat paths,
remote installation, and lockfiles are not built yet.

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
| `settings` | Yes | JSON object passed to the pack's checks; empty objects are allowed, while arrays and primitives are rejected |
| `notes` | No | Non-empty string when supplied |

Omitting `seats` or supplying an empty object seats no packs. Exact version
pinning keeps upgrades explicit and prevents silent drift. Seated packs always
load without personal user layers so checks behave consistently across
machines. Both `jig validate` and the `commands` gate resolve every declared
seat from jig's bundled `packs/` catalog and reject missing packs, unsupported
namespaces, manifest identifier mismatches, and version mismatches while naming
both expected and actual versions.

A pack manifest (schema `0.2.0`) can declare an optional ordered `checks` list
that runs whenever a target seats that pack. When present, `checks` must be
non-empty and contain unique check identifiers within the manifest.

| Field | Required | Rules |
| :--- | :--- | :--- |
| `id` | Yes | Lowercase hyphenated identifier, unique within one manifest |
| `claim` | Yes | Non-empty string stating what passing guarantees |
| `run` | Yes | Non-empty array of non-empty command argument strings |

When a seated pack extends lower pack layers, a higher layer declaring the same
check `id` replaces the lower entry in place. Before launching a check, jig
expands three placeholders anywhere inside each argument in `run`, leaving
arguments without placeholders unchanged.

| Placeholder | Expands to |
| :--- | :--- |
| `{pack}` | Absolute directory of the pack layer that declared the check, so inherited checks locate scripts bundled with their declaring layer |
| `{snapshot}` | Absolute path to the version-1 run snapshot JSON file |
| `{settings}` | Absolute path to the per-check JSON settings file written beside the run snapshot outside the worktree |

In a sprint's `commands` gate, seated checks run after brief `Done when`
commands and applicable target standing `checks`, ordered alphabetically by
seat key for determinism. Every check declared by a seated pack runs
unconditionally; selecting or skipping individual checks inside a seated pack
is not built yet. Seated checks share the full worktree directory and worktree
environment variables with target standing checks and never run inside a
read-restricted role silo. Because worktrees hold no project seat
configuration, jig writes each check's `settings` object to a dedicated JSON
file beside the run snapshot outside the worktree, keeping the worktree clean
and preventing scripts from reading untracked project folders.

| Exit status | Outcome | Summary and findings |
| :--- | :--- | :--- |
| `0` | `passed` | Standard output line one is the summary (falling back to `<id> passed` when blank); remaining non-empty stdout lines are findings |
| `1` | `failed` | Standard output line one is the summary (falling back to `<id> failed` when blank); remaining non-empty stdout lines are findings |
| Any other exit or launch failure | `error` | Summary is `the check could not run`; non-empty standard error lines are findings |

Separating exit `1` rule findings on standard output from execution errors on
standard error keeps rule violations distinct from broken scripts or missing
tools. Any seated check that exits non-zero or fails to start fails the
`commands` gate and blocks commit. Gate summaries tally seated checks
separately from brief commands and target standing checks (omitting seated
totals when none run and naming failed seat and check identifiers on failure).
Gate details record every result in a `seated` array (empty when none run)
carrying `seat`, `id`, `claim`, `ok`, `status`, optional `code`, `summary`,
`findings`, and the settings file path.

### The versions pack

The bundled `versions` pack (`0.1.0`) is a standalone seatable pack with no
inherited packs, no roles, and no embedded project names. It validates declared
manifest versions across TOML and JSON documents under either `semver` or the
four-part dotted `cargo-build` scheme through two checks, `versions-agree` and
`bump-follows-commits`, and ships a standalone JSON-emitting `scheme` CLI
alongside a reusable `schemes` library. Version pack checks require Lune
whenever any configured manifest uses TOML, because Lute lacks native TOML
decoding and raises an unsupported error (see [runtimes.md](runtimes.md)). Each
check reads configuration solely from its settings JSON document and inspects
manifests solely inside the target worktree, never reading a project's `.jig/`
folder.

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
| `declared` | Yes | Non-empty array of `{ "file", "key" }` entries. Each `file` is a relative worktree path using forward slashes only, disallowing drive roots, leading slashes, backslashes, and `..` traversal, and ending in `.toml` or `.json` regardless of case. Each `key` is a non-empty dotted path with no empty segments descending strictly through nested key-value tables to a string value |

Dotted keys address nested key-value tables unambiguously, so stepping through
any array or TOML table array aborts with an explicit finding naming the array
segment rather than guessing an index. Reading version values nested inside
TOML arrays of tables is not built yet.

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
agree. Under `semver`, it compares exact raw version strings including build
metadata so formatting or metadata drift is caught; under `cargo-build`, it
compares parsed cores so three-part and four-part entries with equal cores
agree while dynamic build counters vary.

`bump-follows-commits` enforces manifest agreement first and then confirms that
the declared version meets or exceeds the bump implied by Conventional Commits
after the newest version tag reachable on `HEAD` ancestry. Scoping tag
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
forbid references to private planning (for example, `jig`'s pack adds a rule
forbidding planning references). `examples/person/` adds a 6-line body limit,
forbids dashes as punctuation, and enforces the imperative mood. Every finding
names its rule:

```sh
$ lune run jig commits check main~3..main --target ../project
1a2b3c4 feat: add request retry handling
    header: a feat names its scope, as feat(<scope>): ...
3 commit(s) in main~3..main, 1 breaking the commit policy of base and project
```

`jig commits check` exits `1` when any commit breaks the policy, making it
usable in git hooks. Merge commits are skipped, matching commitlint. The
`commit-rules` check script, `jig commits check`, and the deterministic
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

A pack's `policies.comments` controls what the `comments` gate checks on
implementation comments added during a run, layered rule by rule in the same
way as the commit policy. Its check is `implementation-lines`: an
implementation comment block may run to at most `max` consecutive lines.

```json
{ "id": "comments", "version": "0.1.0", "rules": [{ "id": "implementation-lines", "check": "implementation-lines", "max": 6 }] }
```

`base` sets no line limit so comment length stays a personal or project choice;
`examples/person/` sets `max` to `6`. Without a layer setting a limit, the
`comments` gate enforces only its planning-reference check.
