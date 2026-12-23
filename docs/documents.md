# Typed documents

Context packs can define typed Markdown document kinds so a repository can
validate structured documents, cross-document references, relative body links,
and derived statuses across its default document root and active seat folders
without building any planning methodology into limen. Core tooling defines no
built-in document kinds and no planning methodology terminology; every kind
comes exclusively from packs.

## Defining document kinds

A pack declares document kinds through the optional `kinds` socket in
`pack.json` (pack manifest schema `0.6.0`), mapping lowercase hyphenated kind
identifiers to pack-relative JSON files:

```json
{
  "id": "recipe-box",
  "version": "0.1.0",
  "extends": ["base@0.2.0"],
  "roles": ["roles/engineer.json", "roles/technical-writer.json"],
  "kinds": {
    "recipe": "kinds/recipe.json",
    "proposal": "kinds/proposal.json"
  }
}
```

Each referenced JSON file holds one document kind definition conforming to kind
schema `0.4.0`:

```json
{
  "version": "0.1.0",
  "description": "A short design proposal for the project",
  "key": "id",
  "references": {
    "recipe": { "kind": "recipe-box/recipe" },
    "related": { "kind": "recipe-box/proposal", "many": true }
  },
  "status": ["lune", "run", "{pack}/status/proposal.luau", "{document}", "{index}"],
  "import": ["lune", "run", "{pack}/import/proposal.luau", "{source}", "{output}"],
  "schema": {
    "type": "object",
    "required": ["id", "recipe"],
    "additionalProperties": false,
    "properties": {
      "id": { "type": "string", "minLength": 1 },
      "recipe": { "type": "string", "minLength": 1 },
      "related": {
        "type": "array",
        "items": { "type": "string", "minLength": 1 }
      }
    }
  },
  "sections": [
    { "heading": "Summary", "required": true, "description": "What is proposed" },
    { "heading": "Tradeoffs", "required": false }
  ],
  "template": "templates/proposal.md",
  "guide": "guides/proposal.md"
}
```

| Field | Required | Rules |
| :--- | :--- | :--- |
| `version` | Yes | Three-part semantic version string (`major.minor.patch`) |
| `schema` | Yes | JSON Schema Draft 2020-12 object whose root describes an object, validating kind-specific front matter fields |
| `sections` | Yes | Ordered array of section objects, each requiring `heading` (level-2 heading text) and boolean `required` with optional `description`; duplicate headings are rejected |
| `extends` | No | Pinned parent kind reference formatted as `<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>` (forbidding `@limen`; omitted when the kind does not specialize another) |
| `key` | No | Non-empty string naming the front matter field holding each document's scalar identity key (inherited from the parent kind when extending; omitted when the kind has no key) |
| `references` | No | Map from front matter field name to `{ "kind": "<pack>/<kind>", "many"?: boolean }` where `kind` is a qualified `<pack>/<kind>` or `@<library>/<pack>/<kind>` identifier (forbidding `@limen`) and optional boolean `many` defaults to `false` for single-key references (merged with inherited parent references when extending) |
| `status` | No | Non-empty array of non-empty command strings defining a status plug whose curly-brace tokens are validated against `{pack}`, `{document}`, and `{index}` at pack load time (inherited from the parent kind preserving the declaring pack folder when extending; omitted when no status plug applies) |
| `import` | No | Non-empty array of non-empty command strings defining an import plug whose curly-brace tokens are validated against `{pack}`, `{source}`, and `{output}` at pack load time (inherited from the parent kind preserving the declaring pack folder when extending; omitted to use built-in front matter envelope injection) |
| `description` | No | Optional summary of the kind (omitted when absent) |
| `template` | No | Optional pack-relative path to a template asset (omitted when absent; checked for existence at pack load time) |
| `guide` | No | Optional pack-relative path to a guide asset (omitted when absent; checked for existence at pack load time) |

Limen audits every declared kind eagerly during pack loading and `limen validate`
instead of waiting until documents are checked, surfacing broken or
incompatible kinds before a target creates documents of those kinds. Loading
fails immediately on malformed JSON, invalid front matter schemas, non-object
root schemas, duplicate section headings, missing `template` or `guide` assets,
unrecognized or cross-socket curly-brace placeholders in `status` or `import`
commands, cyclic inheritance, or invalid specializations. Front matter schemas must pass
limen's Draft 2020-12 checker (see [schemas.md](schemas.md)); keywords that
checker does not support, such as `format`, are refused at pack load time, and
a fuller validator supporting those keywords is not built yet.

## Specialization, layering, and seated packs

A kind can specialize a parent kind by setting `extends` to a pinned
`<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>` reference
(forbidding the reserved `limen` library name). Specialization resolves across
any pack participating in a target, spanning the primary pack's layer stack and
all seated packs together with their layers. Cross-pack specialization works
both from a target's primary or local pack into a seated pack and between
separate seated packs regardless of seat key order. The target must activate
the referenced pack at that matching kind version. Specialization establishes a
true subtype relationship so every document satisfying the child kind also
satisfies its parent, CLI filters targeting the parent kind automatically
include documents of any descendant kind (including cross-pack descendants),
and cross-document references targeting the parent kind accept documents of any
specialized descendant kind.

| Aspect | Specialization narrowing rule |
| :--- | :--- |
| Front matter properties | Must keep every base property and every base `required` key |
| Value constraints | Cannot widen `type`, `enum`, `const`, string length bounds, numeric bounds, array rules, object bounds, or logical combinators; string length, array size, and object property count checks apply identically across pack boundaries and name both the child kind and the base reference on failure |
| Structural predicates | Verifies finite `const` and `enum` values against the base schema and requires exact equality for base regex `pattern`, `oneOf`, `not`, and `if` predicates rather than attempting semantic equivalence proofs |
| Sections | Must preserve every base section heading in the same relative order and cannot make a required base section optional |
| Identity key | Inherited from the parent kind when omitted; cannot change an inherited `key` field name |
| References | Merges with inherited parent references; may add new reference fields or narrow an inherited reference target kind to a subtype of the base target, and cannot flip `many` between single and list cardinality |
| Status plug | Inherited from the parent kind when omitted, keeping `{pack}` bound to the originating pack layer that declared the plug even across pack boundaries, or replaced by the child kind's own `status` command |
| Import plug | Inherited from the parent kind when omitted, keeping `{pack}` bound to the originating pack layer that declared the plug even across pack boundaries, or replaced by the child kind's own `import` command |

Allowing a specialized child kind to narrow an inherited reference's target
kind to a subtype while forbidding key field changes and cardinality flips
preserves Liskov substitutability so every specialized document stays valid
wherever a base kind is accepted. Binding `{pack}` to the originating pack
layer that declared an inherited status or import plug keeps script arguments
relative to the declaring pack working even when a child kind specializes it
from another pack. Requiring exact equality on base `pattern`, `oneOf`, `not`,
and `if` clauses guarantees subtype safety without a general schema subsumption
solver, though altered predicates are rejected even when a human could verify
the specialized rule is strictly tighter.

Across inherited layers of one pack, a higher layer may override an existing
kind identifier only by extending that exact lower-layer
`<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>` reference or
by specifying a strictly higher semantic version. Requiring either explicit specialization or a version bump prevents
accidental silent replacement across layers while supporting both
backwards-compatible specialization and deliberate version updates. Overriding
via a version bump skips specialization narrowing checks regardless of whether
the bump is major, minor, or patch.

When a target loads (during `limen validate`, `limen docs`, `limen catalog --target`,
the `commands` gate, and agent session or handoff opening), limen gathers the
primary pack and all seated packs together before resolving kinds. Single-pack
loading without seats cannot satisfy references to external seated packs unless
kind resolution is deferred until all participating packs are loaded (see
[schemas.md#interfaces](schemas.md#interfaces)). Disabling guides or checks
through a seat's `off` exclusions leaves that seat's document kinds active and
available for specialization and validation, and never suppresses typed
documents stored in that seat's folder.

Qualified kind names must stay consistent across every active pack and layer.
Identical duplicates coming from shared base layers deduplicate and harmonize
by version and content digest, synchronizing resolved ancestors, keys,
references, status plugs, and import plugs across every pack view, whereas
differing versions or digests for the same qualified kind fail validation. Validation
also rejects inactive base packs, version mismatches, missing base kinds,
multi-pack inheritance cycles, and widened schema constraints, reporting both
participating kinds or packs (and full cycle chains) in each diagnostic. When a
specialization chain crosses multiple packs, limen identifies the nearest
ancestor declared outside the child kind's own pack as its foreign base in
document listings, document details, catalog summaries, and JSON outputs,
omitting base annotations and fields for root kinds and same-pack
specializations.

## Identity keys, references, and body links

Typed documents can declare stable identity keys and link to one another
through structured front matter references as well as relative Markdown links.
Discovery and cross-document analysis always inspect the full document corpus
even when a command filters output by `--kind`, keeping cross-kind references
resolvable.

### Identity keys

Setting `key` on a kind designates one front matter field as each document's
scalar identity key. A scalar key must be either a non-empty string or a finite
number. Numeric keys and string keys occupy separate namespaces and never
collide or match across types, so `1` and `"1"` are distinct values.

Key uniqueness spans the highest ancestor kind declaring a key together with
all descendants specializing it across active packs, rather than isolating each
specialized kind. Because references targeting a base kind match documents of
specialized descendant kinds, sharing one keyspace across an inheritance family
guarantees unambiguous target resolution and ensures base and specialized
documents cannot reuse the same key.

### Cross-document references

Setting `references` on a kind maps front matter field names to target kinds
with single (`many: false`, the default) or list (`many: true`) cardinality.
References resolve across the target's primary pack and every active seated
pack, and across the default document root and all active seat folders in every
direction. A reference targeting a base kind accepts documents of any
specialized descendant kind, including cross-pack descendants, and resolved
targets carry each document's logical identifier (unprefixed for default-root
documents and prefixed with `<seat-key>/` for seat documents).

Validation verifies that every referenced target kind exists in the active
registry and declares a `key`. Unknown target kinds, keyless target kinds,
missing keys, ambiguous duplicate keys in the target keyspace, and mismatched
cardinality (such as a list where a single key is expected, or a scalar where a
list is expected) all fail validation. Renaming or renumbering a referenced
document breaks key references and relative body links pointing to it until
referencing documents are updated. When a multi-key reference field contains
both valid and missing keys, only resolved paths appear in the document's
`references` map while missing entries emit validation errors, so consumers
reading failing `limen docs check --format json` output must handle partial
lists.

### Relative Markdown body links

Validation inspects relative Markdown links inside each typed document's body
strictly within that document's own root directory: its seat folder for seat
documents, or the default document root for default-root documents. Checking
links within each document's own root lets intra-seat and sibling relative
links inside seat folders resolve naturally while keeping broken link reports
scoped with the seat prefix. Validation checks inline links (`[label](target)`),
image links (`![alt](target)`), and reference-style link definitions
(`[id]: target`) while ignoring fenced code blocks, HTML comments, and inline
code spans.

External URLs, fragment-only anchors (`#heading`), root-absolute targets
(`/path`), and relative links traversing above the document's own root are
ignored. Before checking file existence, limen strips query strings and fragments
from each target path and retries the percent-decoded path when the literal
path is absent. Broken relative links in seat documents report the
seat-prefixed target. Because relative Markdown links validate strictly within
each document's own root, cross-root links between seat folders and the default
document root must use keyed front matter references rather than relative
Markdown links.

## Status plugs

A kind can declare a `status` plug so document status is derived dynamically
from the document corpus and target run history rather than hand-edited in
front matter. Whenever a document's kind directly or via inheritance declares a
status plug, any `status` entry in front matter (including `null`) fails
validation with an error naming the plug. Limen strips that forbidden `status`
field before running front matter schema validation so the kind's schema does
not emit redundant rejection messages.

A status plug is a command array whose entries may contain three placeholders.
Every curly-brace token inside `status` arguments is validated at pack load
time against this socket's permitted set, rejecting unrecognized or
cross-socket placeholders with an error naming the socket and its permitted
placeholders, with no escape syntax for literal brace pairs. Placeholder
expansion runs in a single pass per argument so substituted values containing
curly-brace sequences are never re-expanded.

| Placeholder | Expands to |
| :--- | :--- |
| `{pack}` | Directory of the originating pack layer that declared the status plug, even when inherited across packs by a specialized kind |
| `{document}` | Logical identifier of the matched document being evaluated (unprefixed for default-root documents and prefixed with `<seat-key>/` for seat-folder documents) |
| `{index}` | Path to the temporary per-command JSON index file |

Limen executes a status plug once per matched document per command in the target
checkout with the target's environment variables, running synchronously without
an execution timeout. Installed packs under `.limen/local/packs/` (both flat and nested
`@<library>/<pack>`) use `@limen` helper API files provisioned in place inside
the target's `.limen/local/` area, while local or bundled packs requiring the
`@limen` helper API are staged in a temporary directory removed after the command
(replacing slashes with hyphens in temporary staging directory names formed
from pack identifiers) so local pack source trees stay untouched (see
[packs.md#provisioning-limen-across-pack-locations](packs.md#provisioning-limen-across-pack-locations)).

Strictly read-only commands such as `limen coordinate` run status plugs in
read-only mode so no local runtime helpers are written inside a target
directory, instantiating the status plug runner only when discovered documents
actually use a status plug. In read-only mode, local status plugs whose target
has not yet provisioned local runtime helpers cannot derive statuses until a
writable command provisions them (see [workspaces.md](workspaces.md)).

Each status plug must print one strict JSON object to standard output with no
additional properties:

| Field | Required | Rules |
| :--- | :--- | :--- |
| `status` | Yes | Non-empty, whitespace-free single-word status string |
| `detail` | No | Optional explanatory string (omitted when absent) |

Any spawn error, non-zero exit status, or malformed stdout payload degrades to
status `unknown` with an explanatory `detail` without failing the command.
Degrading plug failures keeps document inspection and validation resilient when
an external script errors or misbehaves.

### Status plug index

To avoid repeating document discovery and run-history collection for every
document, limen builds and writes the `{index}` JSON file lazily at most once per
command (only when at least one status plug executes) and deletes it when the
command completes. Every discovered document across the default document root
and all active seat folders appears in the index even when the command filters
output with `--kind`.

| Index field | Rules and contents |
| :--- | :--- |
| `version` | Payload format integer `1` |
| `target` | Target identifier |
| `root` | Normalized planning root path |
| `documents` | All discovered typed documents across the default root and active seat folders, each carrying `path` (its logical identifier, prefixed with `<seat-key>/` for seat documents), `file`, `kind`, `version`, `title`, `key`, `fields` (with empty front matter arrays serialized as JSON arrays `[]`), and cross-root resolved `references` |
| `runs` | Target runs sorted by `id` (empty array when no runs match the target), each holding `id`, `briefId`, `briefPath`, flattened brief front matter (core fields alongside top-level `Brief.extra` entries, with the `extra` container key omitted and core fields taking precedence on collisions), `started`, `outcome`, `integration`, and `closed` |

Target runs included in `runs` come from the shared target run query
implementation: limen resolves an explicit runs directory if supplied, otherwise
the `runs` subdirectory under `LIMEN_HOME` when set, otherwise the user home limen
`runs` directory combined with the workspace `runs` directory without
duplicates. It inspects lightweight run views (manifest, checkpoint, and
optional awaiting state) without loading full node records, deduplicates runs
by non-empty run identifier across resolved directories, filters runs to the
current target by checkout path, target configuration location, or target
identifier and root, and sorts ascending by run identifier. Each run's brief
front matter flattens custom fields from `Brief.extra` to the top level
alongside the core brief fields while omitting the internal `extra` container
key, letting planning packs inspect and validate custom brief attributes
directly at top level with core properties taking precedence over any
identically named key in `extra`.

A formally published JSON schema for the version-1 status plug index payload is
not built yet. Because the index carries metadata and run summaries rather than
full documents or histories, status plugs cannot inspect document body text,
level-2 section headings, validation problems, detailed per-node run records or
event streams, or git commit history beyond recorded integration fields.

## Authoring typed documents

Typed documents live in two places: beneath a target's default document root
(`planning.root` in the target manifest, defaulting to `.artifacts` inside the
target checkout), and inside active seat folders under `.limen/seats/`. Keeping
project seat documents beside `.limen/limen.json` co-locates them with project
configuration, while giving standalone target manifests stored outside the
checkout a predictable `.limen/seats/` location inside the checkout. Existing
briefs, records, and notes live under the default document root.

Each active seat stores its typed Markdown documents inside a subfolder of
`.limen/seats/` matching its exact seat key with no version segment: one
directory level for a bare flat sourced seat key, a nested child folder beneath
`@<library>/` for a library seat key, or a child folder beneath `limen/` for a
bundled seat key. Prepending the seat key and a slash to every seat-folder
document's logical identifier prevents collisions when multiple seats hold
identically named relative files and keeps seat ownership explicit across
listings, inspection, validation, cross-root references, status indexing, and
JSON output. Default-root documents retain their slash-separated relative path
without a prefix.

| Location or rule | Layout and behavior |
| :--- | :--- |
| Default document root | `planning.root` in the target manifest (default `.artifacts` inside the checkout); documents keep their slash-separated path relative to this root |
| Seat folders root | `seats/` directly beside `.limen/limen.json` for project targets, or `<checkout>/.limen/seats/` for standalone target files stored outside the checkout |
| Flat sourced seat folder | `.limen/seats/<pack-id>/` matching the bare seat key verbatim with no version segment; document identifiers take the form `<pack-id>/<relative-path>` |
| Library sourced seat folder | `.limen/seats/@<library>/<pack>/` matching the library seat key verbatim with no version segment; document identifiers take the form `@<library>/<pack>/<relative-path>` |
| Bundled seat folder | `.limen/seats/limen/<pack-id>/` matching the bundled `limen/<pack-id>` seat key verbatim with no version segment; document identifiers take the form `limen/<pack-id>/<relative-path>` |
| Discovery and git | Scans Markdown files recursively across the default root and active seat folders while skipping Git metadata. Filesystem traversal finds seat folders even when `.limen/` is excluded from git, and run worktrees created from git never receive copies of seat folders |
| Ordering | Discovered documents across all roots sort lexicographically by logical identifier, breaking ties by full underlying location |
| Seat `off` exclusions | Suppress only guides and checks; never disable a seat's document kinds or typed documents stored in its seat folder |

Only Markdown files whose leading triple-dash (`---`) YAML front matter
includes a `kind` entry act as typed documents. Markdown files without a `kind`
key, such as informal notes or anchored notes (see [notes.md](notes.md)), are
skipped during discovery and validation so existing repositories can adopt
typed documents incrementally without disrupting legacy Markdown files, and fail
inspection if passed explicitly to `limen docs show`.

Every document placed inside a seat folder must use a kind defined by that
seat's pack or extending one via inheritance from any active pack. Allowing
specialized descendants from other active packs lets project-local or companion
packs customize a seated pack's base kinds while keeping those customized
documents organized in the owning seat folder. Using a kind unrelated to that
seat fails validation while naming the document, qualified kind, seat key, and
pack.

Seat folder auditing catches mistyped, stale, or orphaned directories without
blocking teams that seat a pack before creating its documents:

- **Unmatched seat folders fail validation.** Any directory inside `seats/`
  (ignoring Git metadata and regular files) that matches no active seat key
  fails `limen docs check`. The built-in `limen` scope folder and scope prefixes
  present among active seats (such as `@<library>`) are checked one level
  deeper and fail if empty or holding unknown subfolders; an abandoned custom scope folder with no active
  seats under that prefix is reported once at the scope directory level rather
  than per nested child folder.
- **Missing seat folders emit non-failing notices.** An active seated pack
  defining at least one document kind without a seat folder produces a
  non-failing notice (`notice: ...` in text output, or an entry in the
  top-level `notices` array in validation JSON output) and still lets
  validation exit `0` when no problems exist. Seated packs that define no
  document kinds emit no notice.

Running `limen docs check` with `--kind` still audits every seat folder and
reports unmatched-folder problems and missing-folder notices across all active
seats regardless of the kind filter. Seat audit problems and notices format
folder references using the conventional hidden `.limen` directory name.

```markdown
---
kind: recipe-box/proposal
version: 0.1.0
title: Quarter-cup rounding rule
id: prop-1
recipe: sourdough-loaf
related: []
---

# Quarter-cup rounding rule

## Summary

Round scaled ingredient quantities for [sourdough-loaf](recipes/sourdough-loaf.md)
to quarter-cup increments.

## Tradeoffs

Keeps measurements practical in a home kitchen while trading away exact gram
precision.
```

| Front matter field | Required | Rules |
| :--- | :--- | :--- |
| `kind` | Yes | Qualified `<pack>/<kind>` or `@<library>/<pack>/<kind>` identifier active on the target (forbidding `@limen`); stored documents require the qualified form to stay resilient to multi-pack collisions |
| `version` | Yes | Exact semantic version string matching the active kind's `version` |
| `title` | No | Display title; when absent from front matter, the first level-1 Markdown heading supplies the display title if present |
| `status` | Forbidden with status plug | Rejected (including `null`) whenever the kind directly or via inheritance declares a status plug; allowed as a regular field only on kinds without a status plug |
| Kind-specific fields | Per kind `schema` | Validated against the active kind's front matter JSON Schema, including any field named by `key` or `references` |

Limen verifies the envelope keys (`kind` and `version`) separately and strips
them before front matter schema checking unless the kind's schema explicitly
references them under `properties` or `required`. Separating envelope metadata
from payload validation lets kind authors set `"additionalProperties": false`
cleanly without repeating `kind` and `version` declarations in every kind
schema.

Typed documents use a built-in YAML-subset front matter parser supporting
scalars, quoted strings, numbers, booleans, `null` or tilde (`~`), and flow or
indented block lists and mappings. Empty front matter arrays serialize as JSON
arrays (`[]`) rather than empty objects in both the status plug index and JSON
command output. Multiline YAML block scalars, anchors or aliases, and trailing
comments after unquoted scalars are not supported.

Section checking scans only level-2 Markdown headings (`##`) outside backtick
or tilde fenced code blocks and HTML comments, so headings inside code examples
or comments never trigger false matches. Validation rejects missing required
headings, duplicate declared headings, and out-of-order declared headings while
permitting extra undeclared level-2 headings alongside declared sections.
Disallowing undeclared level-2 headings in a kind definition is not built yet.

## Checking and inspecting documents

Three CLI subcommands list, inspect, and validate typed documents for a target,
each accepting `--format text` (the default) or `--format json` (see
[Importing legacy documents](#importing-legacy-documents) for
`limen docs import`):

```sh
lune run limen docs list <target> [--kind <id>] [--format text | json]
lune run limen docs show <target> <document> [--format text | json]
lune run limen docs check <target> [--kind <id>] [--format text | json]
```

| Command | Arguments | Default and behavior |
| :--- | :--- | :--- |
| `limen docs list` | `<target> [--kind <id>] [--format text \| json]` | Defaults to `text` with no kind filter. Scans both the default document root and active seat folders (including nested `.limen/seats/@<library>/<pack>/`), sorting results lexicographically by logical identifier (unprefixed for default-root documents and `<seat-key>/<relative-path>` for seat documents). Text mode lists matched typed documents as tab-separated logical identifier, kind (annotated inline with its nearest foreign ancestor when inherited from an external pack, omitted for root kinds and same-pack specializations), version, optional derived status word (omitted for kinds without a status plug), and optional title. JSON mode prints version-1 JSON matching the published documents output schema (version `0.3.0`) with `problems` and `notices` omitted |
| `limen docs show` | `<target> <document> [--format text \| json]` | Defaults to `text`; requires a target and a document reference. Matches explicit arguments against exact active seat key prefixes from longest to shortest (including `@<library>/<pack>/`) and accepts bare pack name shorthand `<pack>/<doc>` when unambiguous among active packs (failing with all sorted matching qualified candidates on collision) before checking default-root, checkout-relative, configuration-relative, and direct paths, preventing shorter seat keys from shadowing longer or scoped keys while allowing inspection by logical prefixed identifier, bare pack shorthand, or checkout-relative path. Untyped Markdown files lacking a `kind` front matter field fail inspection. Text mode displays path, kind, optional `base` metadata row (naming the nearest foreign ancestor when inherited from an external pack, omitted for root kinds and same-pack specializations), version, optional title, optional key, optional derived status with parenthesized detail, fields, optional cross-root resolved references, and sections (omitting base, key, status, and references when absent). JSON mode prints version-1 JSON matching the published documents output schema (version `0.3.0`) with `problems` and `notices` omitted |
| `limen docs check` | `<target> [--kind <id>] [--format text \| json]` | Defaults to `text` with no kind filter and skips running status plugs in text mode so routine checks stay fast and structural. Validates schemas, sections, key uniqueness, cross-root references, per-root relative body links, forbidden written `status` fields, seat kind ownership, and seat folder matching. Emits `notice: ...` lines for kind-bearing active seats lacking a seat folder; exits `0` when no problems exist (even with notices) or `1` when any problem exists. JSON mode runs status plugs and prints version-1 JSON matching the published documents output schema (version `0.3.0`) with top-level and per-document `problems` arrays and an optional top-level `notices` array (omitted when empty) |

Because default text-mode `limen docs check` skips status plugs, broken status
plugs surface through `limen docs list`, `limen docs show`, or
`limen docs check --format json`.

Kind filtering via `--kind <id>` is polymorphic: listing or checking a base
kind automatically includes documents of any descendant kind specializing it
(including cross-pack descendants), while discovery still indexes the full
corpus so cross-kind references resolve. CLI filters accept a library-qualified
`@<library>/<pack>/<kind>` identifier, a `<pack>/<kind>` identifier (which also
serves as a bare pack name shorthand matching `@<library>/<pack>/<kind>` when
only one active pack has bare name `<pack>`), or a bare `<kind>` identifier. A
bare kind name succeeds only when it is unique across all packs active on the
target, and a bare pack shorthand `<pack>/<kind>` fails listing all sorted
matching qualified candidates whenever multiple active packs share that bare
pack name, even if only one colliding active pack defines that kind.

Passing `--format json` to `list`, `show`, or `check` emits a version-1 JSON
document conforming to the published socket-layer documents output schema
(version `0.3.0`; see
[schemas.md#documents-output-schema](schemas.md#documents-output-schema)).
Each document entry carries a required `path` string holding its logical
identifier (prepended with `<seat-key>/` for seat documents) and an optional
`baseKind` string formatted as `<pack>/<kind>` or `@<library>/<pack>/<kind>`
naming the nearest ancestor declared outside the kind's own pack, omitted for
root kinds and same-pack specializations. Top-level and per-document `problems` arrays appear only for
`check` and are omitted for `list` and `show`; the optional top-level `notices`
array appears only for `check` when at least one notice applies, and is omitted
when empty or outside validation.

### Output examples

Suppose `recipe-box` holds one proposal under its default planning root
(`.artifacts/proposals/quarter-cup.md`), one review inside a sourced seat
folder (`.limen/seats/audit-checks/reviews/q1.md`), and one guide inside a
bundled seat folder (`.limen/seats/limen/handbook/guides/safety.md`). In
`limen docs list` text output, columns are separated by tabs and sorted
lexicographically by logical identifier:

```text
audit-checks/reviews/q1.md	audit-checks/review	0.1.0	Quarterly kitchen audit
limen/handbook/guides/safety.md	handbook/guide	0.1.0	Oven safety checklist
proposals/quarter-cup.md	recipe-box/proposal	0.1.0	Quarter-cup rounding rule
```

Passing `--format json` to `limen docs list` emits the same logical identifiers
in each document record's `path` field, with `problems` and `notices` omitted:

```json
{
  "version": 1,
  "target": "recipe-box",
  "documents": [
    {
      "path": "audit-checks/reviews/q1.md",
      "kind": "audit-checks/review",
      "version": "0.1.0",
      "title": "Quarterly kitchen audit",
      "key": "rev-1",
      "fields": { "id": "rev-1" },
      "sections": []
    },
    {
      "path": "limen/handbook/guides/safety.md",
      "kind": "handbook/guide",
      "version": "0.1.0",
      "title": "Oven safety checklist",
      "fields": {},
      "sections": []
    },
    {
      "path": "proposals/quarter-cup.md",
      "kind": "recipe-box/proposal",
      "version": "0.1.0",
      "title": "Quarter-cup rounding rule",
      "key": "prop-1",
      "fields": { "id": "prop-1" },
      "sections": []
    }
  ]
}
```

When an active seated pack declares at least one document kind without a folder
under `.limen/seats/`, `limen docs check` prints a non-failing line prefixed with
`notice: ` in text mode (or populates the top-level `notices` array in JSON
mode) and still exits `0` when no problems exist.

### Rendering and JSON interfaces

| Interface | Signature | Default and behavior |
| :--- | :--- | :--- |
| `docs.renderList` | `(items, statuses?, registry?) -> list of display lines` | `registry` defaults to `nil` (no base annotations rendered). Appends an inline base annotation when a kind inherits from an external pack |
| `docs.renderShow` | `(document, status?, key?, references?, loadedKind?) -> list of display lines` | `loadedKind` defaults to `nil` (base row omitted). Emits a `base` metadata row when `loadedKind` inherits from an external pack |
| `docs.buildJson` | `(targetId, items, analysis, statuses, problems?, registry?) -> DocumentsOutput` | `registry` defaults to `nil` (`baseKind` omitted from emitted records). Builds the version-1 `DocumentsOutput` payload (schema version `0.3.0`), setting optional `baseKind` to `<pack>/<kind>` or `@<library>/<pack>/<kind>` for the nearest foreign ancestor when a kind inherits from another pack |

## Importing legacy documents

`limen docs import` converts legacy Markdown files under a source directory into
validated typed documents inside a target's seat folder while leaving every
source file untouched:

```sh
lune run limen docs import <target> <folder> --as <kind> [--to <seat>] [--dry-run]
```

| Argument or option | Default | Rules |
| :--- | :--- | :--- |
| `<target>` | Required | Target identifier, standalone target file, or project directory containing `.limen/limen.json` |
| `<folder>` | Required | Existing source directory, resolved directly or relative to the target checkout; missing paths or regular files fail cleanly |
| `--as <kind>` | Required | Single kind identifier resolved through the target's active kind registry, accepting `@<library>/<pack>/<kind>`, `<pack>/<kind>` (including bare pack shorthand when unambiguous among active packs, failing with sorted qualified candidates on collision even if only one colliding active pack defines that kind), or unambiguous bare `<kind>`; omitting `--as` or passing it more than once prints command usage and exits `1` |
| `--to <seat>` | Sole matching active seat | Optional destination seat overriding the seat folder, accepting an exact active seat key (`@<library>/<pack>`, `limen/<pack>`, or `<pack>`) or an unambiguous bare pack name `<pack>` (failing with sorted qualified candidates on collision); fails on unknown seat keys |
| `--dry-run` | `false` | Runs conversion and full validation without creating folders or writing files in the destination seat folder, emitting the identical report and exit status |

One invocation imports a single kind via `--as`, so cross-kind imports are
performed in separate runs rather than combined in one command. `limen docs import`
writes plain text to standard output and rejects `--format` and `--kind`.

When `--to` is omitted, limen picks the sole active seat declaring the requested
kind, falling back to the sole active seat declaring an ancestor kind it
specializes. Automatically selecting a unique match keeps single-seat commands
concise and supports local specialized kinds seated through their base pack,
while requiring `--to` whenever zero or multiple active seats match prevents
silent misrouting.

Limen scans `<folder>` recursively in sorted order, processing only files with a
Markdown extension (matched case-insensitively) and skipping Git metadata
directories. Source files are strictly read-only and are never modified or
deleted. Valid converted documents keep their relative directory layout inside
the destination seat folder. Whenever a destination file or directory already
exists in the seat folder, limen skips it before conversion and never overwrites
it, making migrations safely retryable without clobbering manual edits.

### Import plugs and built-in injection

A kind definition (kind schema `0.4.0`) may declare an optional `import`
property holding a non-empty array of non-empty command strings. Specialized
kinds inherit their parent kind's `import` plug when they omit `import`, with
`{pack}` remaining bound to the originating pack layer that declared the plug
so base converters keep access to base pack assets.

When a direct or inherited `import` plug is configured, limen runs it once per
non-colliding source file, expanding three placeholders anywhere inside its
command arguments in a single pass per argument so substituted values
containing curly-brace sequences are never re-expanded. Pack loading validates
every curly-brace token inside `import` arguments against this socket's
permitted placeholders, rejecting unrecognized or cross-socket placeholders
with an error naming the socket and its permitted set, with no escape syntax
for literal brace pairs:

| Placeholder | Expands to |
| :--- | :--- |
| `{pack}` | Directory of the originating pack layer that declared the import plug, even when inherited across packs by a specialized kind |
| `{source}` | Absolute path to the read-only source Markdown file |
| `{output}` | Path to a temporary file where the plug must write the converted Markdown document |

Import plugs share the status plug runtime contract: each invocation runs in
the target checkout directory with the target's configured environment
variables, receives the provisioned `@limen` helper API in place inside
`.limen/local/` for installed packs or in a temporary isolated staging directory
(replacing slashes with hyphens in directory names formed from pack
identifiers) for local and bundled packs, and cleans up all temporary staging
and scratch directories when the command finishes. A plug succeeds by writing the converted
Markdown document to `{output}` and exiting `0`; exiting `0` without creating
`{output}`, failing to spawn, or exiting non-zero fails that file and records
standard error lines as the failure reason (falling back to standard output
lines or the exit code when standard error is empty).

When a kind has neither a direct nor an inherited `import` plug, limen applies
built-in front matter envelope injection instead. Built-in injection sets
`kind` and `version` in YAML front matter (replacing the first occurrence and
dropping duplicate `kind` or `version` entries when present) while preserving
every other front matter field, body text, and original line-ending style so
legacy Markdown documents already matching a kind's schema migrate without
custom scripts or formatting churn.

### Validation, dry runs, and report output

Every converted output must declare a front matter `kind` matching or
specializing the requested `--as` kind and pass full `limen docs check`
validation before anything is written: front matter schema, required and
ordered level-2 sections, scalar keys, key uniqueness, cross-document
references, and relative Markdown body links.

Cross-document analysis evaluates existing target documents together with the
surviving candidates in the current import batch. Pending batch destinations
are exposed as virtual files during body-link validation so relative links
between sibling files in one batch validate cleanly without writing to the seat
folder prematurely. Because dropping one invalid candidate can break keys,
references, or body links relied on by sibling candidates, limen drops failing
files and re-runs cross-document analysis iteratively until the valid set
stabilizes. Only after validation stabilizes does a live run write surviving
valid files to the seat folder, leaving every failing candidate unwritten so
committed files never immediately fail `limen docs check`.

Passing `--dry-run` still runs any configured `import` plug in temporary
scratch storage (cleaned up afterward) and executes the full iterative
validation pass, but creates no folders or files in the target seat folder and
emits the exact same report and exit status as a live run so migrations can be
previewed safely before writing.

`limen docs import` exits `0` when zero files fail and `1` when any file or
argument fails. Standard output lists sorted plain-text sections in order:
written entries, skipped entries with reasons, failed entries with indented
reasons, and a final summary reporting kind, seat, written, failed, and skipped
counts. Whenever every error on a failed document is an unresolved front matter
reference, limen tags that entry as `only missing reference`; combining a missing
reference with any structural, schema, section, key, or body-link error omits
that tag.

### Ordering interdependent kinds

Because each `limen docs import` invocation handles one kind, import independent
or referenced target kinds before kinds that reference them. For example, in
`recipe-box`, import `recipe-box/recipe` documents before importing
`recipe-box/proposal` documents that reference them:

```sh
lune run limen docs import ../recipe-box legacy/recipes --as recipe-box/recipe --dry-run
lune run limen docs import ../recipe-box legacy/recipes --as recipe-box/recipe
lune run limen docs import ../recipe-box legacy/proposals --as recipe-box/proposal
```

If you import a dependent kind before its target kind exists, the
`only missing reference` label separates ordering gaps from malformed content.
Once you import the missing referenced kind, re-running `limen docs import` on
the dependent folder skips every previously written file and imports the
remaining documents cleanly. Mutually referencing kinds that form a cross-kind
reference cycle cannot bootstrap in a single command because each run imports
one kind and leaves failing files unwritten, so cyclic pairs require manual
staging.

Concrete planning kinds, structured JSON output for `limen docs import`,
single-command bootstrapping for cross-kind reference cycles, upgrading typed
documents between versions of the same kind, and relocating briefs, records,
and notes from the default document root into seat folders are not built yet.
