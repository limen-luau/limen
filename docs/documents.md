# Typed documents

Context packs can define typed Markdown document kinds so a repository can
validate structured documents, cross-document references, relative body links,
and derived statuses beneath its target planning directory without building any
planning methodology into jig. Core tooling defines no built-in document kinds
and no planning methodology terminology; every kind comes exclusively from
packs.

## Defining document kinds

A pack declares document kinds through the optional `kinds` socket in
`pack.json` (pack manifest schema `0.5.0`), mapping lowercase hyphenated kind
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
schema `0.2.0`:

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
| `extends` | No | Pinned parent kind reference formatted as `<pack>/<kind>@<version>` (omitted when the kind does not specialize another) |
| `key` | No | Non-empty string naming the front matter field holding each document's scalar identity key (inherited from the parent kind when extending; omitted when the kind has no key) |
| `references` | No | Map from front matter field name to `{ "kind": "<pack>/<kind>", "many"?: boolean }` where `kind` is a qualified kind identifier and optional boolean `many` defaults to `false` for single-key references (merged with inherited parent references when extending) |
| `status` | No | Non-empty array of non-empty command strings defining a status plug with `{pack}`, `{document}`, and `{index}` placeholders (inherited from the parent kind preserving the declaring pack folder when extending; omitted when no status plug applies) |
| `description` | No | Optional summary of the kind (omitted when absent) |
| `template` | No | Optional pack-relative path to a template asset (omitted when absent; checked for existence at pack load time) |
| `guide` | No | Optional pack-relative path to a guide asset (omitted when absent; checked for existence at pack load time) |

Jig audits every declared kind eagerly during pack loading and `jig validate`
instead of waiting until documents are checked, surfacing broken or
incompatible kinds before a target creates documents of those kinds. Loading
fails immediately on malformed JSON, invalid front matter schemas, non-object
root schemas, duplicate section headings, missing `template` or `guide` assets,
cyclic inheritance, or invalid specializations. Front matter schemas must pass
jig's Draft 2020-12 checker (see [schemas.md](schemas.md)); keywords that
checker does not support, such as `format`, are refused at pack load time, and
a fuller validator supporting those keywords is not built yet.

## Specialization, layering, and seated packs

A kind can specialize a parent kind by setting `extends` to a pinned
`<pack>/<kind>@<version>` reference. Specialization resolves across any pack
participating in a target, spanning the primary pack's layer stack and all
seated packs together with their layers. Cross-pack specialization works both
from a target's primary or local pack into a seated pack and between separate
seated packs regardless of seat key order. Specialization links use plain pack
identifiers paired with kind names and exact versions, and the target must
activate the referenced pack at that matching kind version; library-prefixed
pack identifiers are not built yet. Specialization establishes a true subtype
relationship so every document satisfying the child kind also satisfies its
parent, CLI filters targeting the parent kind automatically include documents
of any descendant kind (including cross-pack descendants), and cross-document
references targeting the parent kind accept documents of any specialized
descendant kind.

| Aspect | Specialization narrowing rule |
| :--- | :--- |
| Front matter properties | Must keep every base property and every base `required` key |
| Value constraints | Cannot widen `type`, `enum`, `const`, string length bounds, numeric bounds, array rules, object bounds, or logical combinators; string length, array size, and object property count checks apply identically across pack boundaries and name both the child kind and the base reference on failure |
| Structural predicates | Verifies finite `const` and `enum` values against the base schema and requires exact equality for base regex `pattern`, `oneOf`, `not`, and `if` predicates rather than attempting semantic equivalence proofs |
| Sections | Must preserve every base section heading in the same relative order and cannot make a required base section optional |
| Identity key | Inherited from the parent kind when omitted; cannot change an inherited `key` field name |
| References | Merges with inherited parent references; may add new reference fields or narrow an inherited reference target kind to a subtype of the base target, and cannot flip `many` between single and list cardinality |
| Status plug | Inherited from the parent kind when omitted, keeping `{pack}` bound to the originating pack layer that declared the plug even across pack boundaries, or replaced by the child kind's own `status` command |

Allowing a specialized child kind to narrow an inherited reference's target
kind to a subtype while forbidding key field changes and cardinality flips
preserves Liskov substitutability so every specialized document stays valid
wherever a base kind is accepted. Binding `{pack}` to the originating pack
layer that declared an inherited status plug keeps script arguments relative to
the declaring pack working even when a child kind specializes it from another
pack. Requiring exact equality on base `pattern`, `oneOf`, `not`, and `if`
clauses guarantees subtype safety without a general schema subsumption solver,
though altered predicates are rejected even when a human could verify the
specialized rule is strictly tighter.

Across inherited layers of one pack, a higher layer may override an existing
kind identifier only by extending that exact lower-layer
`<pack>/<kind>@<version>` reference or by specifying a strictly higher semantic
version. Requiring either explicit specialization or a version bump prevents
accidental silent replacement across layers while supporting both
backwards-compatible specialization and deliberate version updates. Overriding
via a version bump skips specialization narrowing checks regardless of whether
the bump is major, minor, or patch.

When a target loads (during `jig validate`, `jig docs`, `jig catalog --target`,
the `commands` gate, and agent session or handoff opening), jig gathers the
primary pack and all seated packs together before resolving kinds. Single-pack
loading without seats cannot satisfy references to external seated packs unless
kind resolution is deferred until all participating packs are loaded (see
[schemas.md#interfaces](schemas.md#interfaces)). Disabling guides or checks
through a seat's `off` exclusions leaves that seat's document kinds active and
available for specialization and validation.

Qualified kind names must stay consistent across every active pack and layer.
Identical duplicates coming from shared base layers deduplicate and harmonize
by version and content digest, synchronizing resolved ancestors, keys,
references, and status plugs across every pack view, whereas differing versions
or digests for the same qualified `<pack>/<kind>` fail validation. Validation
also rejects inactive base packs, version mismatches, missing base kinds,
multi-pack inheritance cycles, and widened schema constraints, reporting both
participating kinds or packs (and full cycle chains) in each diagnostic. When a
specialization chain crosses multiple packs, jig identifies the nearest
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
pack, and a reference targeting a base kind accepts documents of any
specialized descendant kind, including cross-pack descendants.

Validation verifies that every referenced target kind exists in the active
registry and declares a `key`. Unknown target kinds, keyless target kinds,
missing keys, ambiguous duplicate keys in the target keyspace, and mismatched
cardinality (such as a list where a single key is expected, or a scalar where a
list is expected) all fail validation. Renaming or renumbering a referenced
document breaks key references and relative body links pointing to it until
referencing documents are updated. When a multi-key reference field contains
both valid and missing keys, only resolved paths appear in the document's
`references` map while missing entries emit validation errors, so consumers
reading failing `jig docs check --format json` output must handle partial
lists.

### Relative Markdown body links

Validation inspects relative Markdown links inside each typed document's body
to catch broken links inside the target planning directory. It checks inline
links (`[label](target)`), image links (`![alt](target)`), and reference-style
link definitions (`[id]: target`) while ignoring fenced code blocks, HTML
comments, and inline code spans.

External URLs, fragment-only anchors (`#heading`), root-absolute targets
(`/path`), and relative links traversing above the document root are ignored.
Before checking file existence, jig strips query strings and fragments from
each target path and retries the percent-decoded path when the literal path is
absent.

## Status plugs

A kind can declare a `status` plug so document status is derived dynamically
from the document corpus and target run history rather than hand-edited in
front matter. Whenever a document's kind directly or via inheritance declares a
status plug, any `status` entry in front matter (including `null`) fails
validation with an error naming the plug. Jig strips that forbidden `status`
field before running front matter schema validation so the kind's schema does
not emit redundant rejection messages.

A status plug is a command array whose entries may contain three placeholders:

| Placeholder | Expands to |
| :--- | :--- |
| `{pack}` | Directory of the originating pack layer that declared the status plug, even when inherited across packs by a specialized kind |
| `{document}` | Path to the matched document being evaluated |
| `{index}` | Path to the temporary per-command JSON index file |

Jig executes a status plug once per matched document per command in the target
checkout with the target's environment variables, running synchronously without
an execution timeout. Installed packs under `.jig/local/packs/` use `@jig`
helper API files provisioned in place inside the target's `.jig/local/` area,
while local or bundled packs requiring the `@jig` helper API are staged in a
temporary directory removed after the command so local pack source trees stay
untouched (see
[packs.md#provisioning-jig-across-pack-locations](packs.md#provisioning-jig-across-pack-locations)).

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
document, jig builds and writes the `{index}` JSON file lazily at most once per
command (only when at least one status plug executes) and deletes it when the
command completes. Every discovered document across the full corpus appears in
the index even when the command filters output with `--kind`.

| Index field | Rules and contents |
| :--- | :--- |
| `version` | Payload format integer `1` |
| `target` | Target identifier |
| `root` | Normalized planning root path |
| `documents` | All discovered typed documents, each carrying `path`, `file`, `kind`, `version`, `title`, `key`, `fields` (with empty front matter arrays serialized as JSON arrays `[]`), and resolved `references` |
| `runs` | Target runs sorted by `id` (empty array when no runs match the target), each holding `id`, `briefId`, `briefPath`, flattened brief front matter (core fields alongside top-level `Brief.extra` entries, with the `extra` container key omitted and core fields taking precedence on collisions), `started`, `outcome`, `integration`, and `closed` |

Target runs included in `runs` are filtered to the current target by checkout
path, target configuration location, or target identifier and root, excluding
unrelated targets. Each run's brief front matter flattens custom fields from
`Brief.extra` to the top level alongside the core brief fields while omitting
the internal `extra` container key, letting planning packs inspect and validate
custom brief attributes directly at top level with core properties taking
precedence over any identically named key in `extra`. Setting the optional
`JIG_HOME` environment variable directs status-plug index run collection
exclusively to its `runs` subdirectory; when `JIG_HOME` is unset, jig scans
both the user profile configuration `runs` directory and the tool root `runs`
directory.

A formally published JSON schema for the version-1 status plug index payload is
not built yet. Because the index carries metadata and run summaries rather than
full documents or histories, status plugs cannot inspect document body text,
level-2 section headings, validation problems, detailed per-node run records or
event streams, or git commit history beyond recorded integration fields.

## Authoring typed documents

Typed documents live beneath a target's planning directory (`planning.root` in
the target manifest, defaulting to `.artifacts` inside the target checkout).
Discovery scans Markdown files recursively beneath that directory while
skipping Git metadata folders.

Only Markdown files whose leading triple-dash (`---`) YAML front matter
includes a `kind` entry act as typed documents. Markdown files without a `kind`
key, such as informal notes or anchored notes (see [notes.md](notes.md)), are
skipped during discovery and validation so existing repositories can adopt
typed documents incrementally without disrupting legacy Markdown files.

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
| `kind` | Yes | Qualified `<pack>/<kind>` identifier active on the target; stored documents require the qualified form to stay resilient to multi-pack collisions |
| `version` | Yes | Exact semantic version string matching the active kind's `version` |
| `title` | No | Display title; when absent from front matter, the first level-1 Markdown heading supplies the display title if present |
| `status` | Forbidden with status plug | Rejected (including `null`) whenever the kind directly or via inheritance declares a status plug; allowed as a regular field only on kinds without a status plug |
| Kind-specific fields | Per kind `schema` | Validated against the active kind's front matter JSON Schema, including any field named by `key` or `references` |

Jig verifies the envelope keys (`kind` and `version`) separately and strips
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
each accepting `--format text` (the default) or `--format json`:

```sh
lune run jig docs list <target> [--kind <id>] [--format text | json]
lune run jig docs show <target> <document> [--format text | json]
lune run jig docs check <target> [--kind <id>] [--format text | json]
```

| Command | Arguments | Default and behavior |
| :--- | :--- | :--- |
| `jig docs list` | `<target> [--kind <id>] [--format text \| json]` | Defaults to `text` with no kind filter. Text mode lists matched typed documents beneath the target planning directory as tab-separated relative location, kind (annotated inline with its nearest foreign ancestor `<pack>/<kind>` when inherited from an external pack, omitted for root kinds and same-pack specializations), version, optional derived status word (omitted for kinds without a status plug), and optional title. JSON mode prints version-1 JSON matching the published documents output schema (version `0.2.0`) with `problems` omitted |
| `jig docs show` | `<target> <document> [--format text \| json]` | Defaults to `text`; requires a target and a document location resolved relative to the planning root, checkout root, or as a full location. Text mode displays path, kind, optional `base` metadata row (naming the nearest foreign ancestor `<pack>/<kind>` when inherited from an external pack, omitted for root kinds and same-pack specializations), version, optional title, optional key, optional derived status with parenthesized detail, fields, optional resolved references, and sections (omitting base, key, status, and references when absent). JSON mode prints version-1 JSON matching the published documents output schema (version `0.2.0`) with `problems` omitted |
| `jig docs check` | `<target> [--kind <id>] [--format text \| json]` | Defaults to `text` with no kind filter and skips running status plugs in text mode so routine checks stay fast and structural. Validates schemas, sections, key uniqueness, references, relative body links, and forbidden written `status` fields; exits `0` when clean or `1` when problems exist. JSON mode runs status plugs and prints version-1 JSON matching the published documents output schema (version `0.2.0`) with top-level and per-document `problems` arrays |

Because default text-mode `jig docs check` skips status plugs, broken status
plugs surface through `jig docs list`, `jig docs show`, or
`jig docs check --format json`.

Kind filtering via `--kind <id>` is polymorphic: listing or checking a base
kind automatically includes documents of any descendant kind specializing it
(including cross-pack descendants), while discovery still indexes the full
corpus so cross-kind references resolve. CLI filters accept either a qualified
`<pack>/<kind>` name or a bare `<kind>` identifier. A bare name succeeds only
when it is unique across all packs active on the target; when multiple active
packs define the same bare name, the command exits with status `1` and prints
every matching qualified candidate.

Passing `--format json` to `list`, `show`, or `check` emits a version-1 JSON
document conforming to the published socket-layer documents output schema
(version `0.2.0`; see
[schemas.md#documents-output-schema](schemas.md#documents-output-schema)).
Each document entry carries an optional `baseKind` string formatted as
`<pack>/<kind>` naming the nearest ancestor declared outside the kind's own
pack, omitted for root kinds and same-pack specializations. Top-level and
per-document `problems` arrays appear only for `check` and are omitted for
`list` and `show`.

### Rendering and JSON interfaces

| Interface | Signature | Default and behavior |
| :--- | :--- | :--- |
| `docs.renderList` | `(items, statuses?, registry?) -> list of display lines` | `registry` defaults to `nil` (no base annotations rendered). Appends an inline base annotation when a kind inherits from an external pack |
| `docs.renderShow` | `(document, status?, key?, references?, loadedKind?) -> list of display lines` | `loadedKind` defaults to `nil` (base row omitted). Emits a `base` metadata row when `loadedKind` inherits from an external pack |
| `docs.buildJson` | `(targetId, items, analysis, statuses, problems?, registry?) -> DocumentsOutput` | `registry` defaults to `nil` (`baseKind` omitted from emitted records). Builds the version-1 `DocumentsOutput` payload (schema version `0.2.0`), setting optional `baseKind` to `<pack>/<kind>` for the nearest foreign ancestor when a kind inherits from another pack |

Concrete planning kinds, kind schema version conversions, per-seat planning
directories, and importing existing planning document sets are not built yet.
