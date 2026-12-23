# Typed documents

Context packs can define typed Markdown document kinds so a repository can
validate structured documents beneath its target planning directory without
building any planning methodology into jig. Core tooling defines no built-in
document kinds and no planning methodology terminology; every kind comes
exclusively from packs.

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
    "proposal": "kinds/proposal.json"
  }
}
```

Each referenced JSON file holds one document kind definition conforming to kind
schema `0.1.0`:

```json
{
  "version": "0.1.0",
  "description": "A short design proposal for the project",
  "schema": {
    "type": "object",
    "required": ["status"],
    "additionalProperties": false,
    "properties": {
      "status": { "type": "string", "enum": ["draft", "accepted", "archived"] }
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
`<pack>/<kind>@<version>` reference. Specialization establishes a true subtype
relationship so every document satisfying the child kind also satisfies its
parent, and CLI filters targeting the parent kind automatically include
documents of any descendant kind. A kind's `extends` reference resolves within
the pack's own inheritance chain; extending a kind declared exclusively in a
separate seated pack is not built yet.

| Aspect | Specialization narrowing rule |
| :--- | :--- |
| Front matter properties | Must keep every base property and every base `required` key |
| Value constraints | Cannot widen `type`, `enum`, `const`, string length bounds, numeric bounds, array rules, object bounds, or logical combinators |
| Structural predicates | Verifies finite `const` and `enum` values against the base schema and requires exact equality for base regex `pattern`, `oneOf`, `not`, and `if` predicates rather than attempting semantic equivalence proofs |
| Sections | Must preserve every base section heading in the same relative order and cannot make a required base section optional |

Requiring exact equality on base `pattern`, `oneOf`, `not`, and `if` clauses
guarantees subtype safety without a general schema subsumption solver, though
altered predicates are rejected even when a human could verify the specialized
rule is strictly tighter.

Across inherited layers of one pack, a higher layer may override an existing
kind identifier only by extending that exact lower-layer
`<pack>/<kind>@<version>` reference or by specifying a strictly higher semantic
version. Requiring either explicit specialization or a version bump prevents
accidental silent replacement across layers while supporting both
backwards-compatible specialization and deliberate version updates. Overriding
via a version bump skips specialization narrowing checks regardless of whether
the bump is major, minor, or patch.

When a target loads, kinds from its primary pack and all seated packs merge
into one registry. Identical kind definitions deduplicate by version and
content hash so shared pack dependencies work cleanly across seats, whereas
conflicting definitions for the same qualified `<pack>/<kind>` fail target
loading rather than creating silent ambiguity.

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
status: draft
---

# Quarter-cup rounding rule

## Summary

Round scaled ingredient quantities to quarter-cup increments.

## Tradeoffs

Keeps measurements practical in a home kitchen while trading away exact gram
precision.
```

| Front matter field | Required | Rules |
| :--- | :--- | :--- |
| `kind` | Yes | Qualified `<pack>/<kind>` identifier active on the target; stored documents require the qualified form to stay resilient to multi-pack collisions |
| `version` | Yes | Exact semantic version string matching the active kind's `version` |
| `title` | No | Display title; when absent from front matter, the first level-1 Markdown heading supplies the display title if present |
| Kind-specific fields | Per kind `schema` | Validated against the active kind's front matter JSON Schema |

Jig verifies the envelope keys (`kind` and `version`) separately and strips
them before front matter schema checking unless the kind's schema explicitly
references them under `properties` or `required`. Separating envelope metadata
from payload validation lets kind authors set `"additionalProperties": false`
cleanly without repeating `kind` and `version` declarations in every kind
schema.

Typed documents use a built-in YAML-subset front matter parser supporting
scalars, quoted strings, numbers, booleans, `null` or tilde (`~`), and flow or
indented block lists and mappings. Multiline YAML block scalars, anchors or
aliases, and trailing comments after unquoted scalars are not supported.

Section checking scans only level-2 Markdown headings (`##`) outside backtick
or tilde fenced code blocks and HTML comments, so headings inside code examples
or comments never trigger false matches. Validation rejects missing required
headings, duplicate declared headings, and out-of-order declared headings while
permitting extra undeclared level-2 headings alongside declared sections.
Disallowing undeclared level-2 headings in a kind definition is not built yet.

## Checking and inspecting documents

Three CLI subcommands list, inspect, and validate typed documents for a target:

```sh
lune run jig docs list <target> [--kind <id>]
lune run jig docs show <target> <document>
lune run jig docs check <target> [--kind <id>]
```

| Command | Arguments | Default and behavior |
| :--- | :--- | :--- |
| `jig docs list` | `<target> [--kind <id>]` | Without `--kind`, lists every typed document beneath the target planning directory as tab-separated relative location, kind, version, and optional title |
| `jig docs show` | `<target> <document>` | No defaults; requires a target and a document location resolved relative to the planning root, checkout root, or as a full location, showing that document's fields and headings |
| `jig docs check` | `<target> [--kind <id>]` | Without `--kind`, validates every typed document beneath the target planning directory; exits `0` with a summary count or exits `1` printing one diagnostic line per problem |

Kind filtering via `--kind <id>` is polymorphic: listing or checking a base
kind automatically includes documents of any descendant kind specializing it.
CLI filters accept either a qualified `<pack>/<kind>` name or a bare `<kind>`
identifier. A bare name succeeds only when it is unique across all packs active
on the target; when multiple active packs define the same bare name, the
command exits with status `1` and prints every matching qualified candidate.

Concrete planning kinds, cross-document links, status hooks, schema version
migrations, and legacy document import are not built yet.
