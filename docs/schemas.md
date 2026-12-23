# Schemas

`src/schema/` provides a standalone JSON Schema Draft 2020-12 validator, an
ECMA-262 regular expression engine, and loaders for published schemas under
`schemas/`. Neither the validator nor the regex matcher uses external packages,
and both behave identically on Lune and Lute.

The validator is fail-closed. Before validating any value, it compiles and
audits the entire schema graph, including unreferenced `$defs` entries, so a
schema cannot silently carry unenforced rules. Schema defects and data failures
never mix: when a schema fails audit, `schema.checker.check` skips data
validation and returns `nil` for value issues alongside explicit schema errors.
Any keyword outside the supported Draft 2020-12 set is refused anywhere in the
schema, and root metadata (`$id`, `$schema`, `layer`, `version`) is refused
inside subschemas, naming both location and keyword.

## Supported keywords and Luau values

| Keyword | Behavior |
| :--- | :--- |
| `type` | Accepts `object`, `array`, `string`, `number`, `integer`, `boolean`, `null`, or a list of types. `number` and `integer` reject `NaN` and infinite values |
| `const`, `enum` | Structural JSON value equality |
| `minLength`, `maxLength` | Non-negative integer UTF-8 code-point bounds for strings; malformed UTF-8 input is rejected |
| `pattern` | Unanchored match using the ECMA-262 regex subset below |
| `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum` | Finite numeric bounds for numbers and integers (inclusive or strict); reject `NaN` and positive or negative infinity even when `type` is omitted |
| `minItems`, `maxItems`, `items`, `uniqueItems` | Array length bounds, item validation, and boolean uniqueness check using structural JSON value equality (matching `const` and `enum`, so equivalent numbers such as `1` and `1.0`, nested structures, and objects with differently ordered keys count as duplicates) |
| `properties`, `required`, `additionalProperties`, `minProperties`, `maxProperties`, `propertyNames`, `patternProperties` | Object key-count bounds (non-negative integers), key validation (`propertyNames`), regex-keyed value rules (`patternProperties`, compiled with the same engine as `pattern`), and member validation. Pattern-matched keys also satisfy `additionalProperties`, and extra disallowed properties report a uniform not-allowed message |
| `allOf`, `anyOf`, `oneOf`, `not` | Logical composition over booleans or subschemas (`allOf`, `anyOf`, and `oneOf` require non-empty arrays: every branch, at least one branch, or exactly one branch must pass; `not` passes when its subschema fails) |
| `if`, `then`, `else` | Conditional branching over booleans or subschemas (`then` runs when `if` passes, `else` when `if` fails). A bare `if` without `then` or `else`, or a standalone `then` or `else` without `if`, is refused as a schema error |
| `$ref` | Non-empty URI or fragment reference resolving local JSON Pointers, glossary references, and cross-document schemas by full URI or relative URI (relative references require a base `$id` on the referring document). Never performs network requests; sibling keywords and structural recursion work |
| `$defs`, `title`, `description` | Local definitions (all audited, used or not) and annotations |
| `$id`, `$schema`, `layer`, `version` | Root-only metadata; rejected inside any subschema |

Boolean subschemas (`true` to allow unconditionally, `false` to forbid) work in
every subschema position: `items`, `additionalProperties`, `propertyNames`,
`patternProperties` values, logical combinators, and conditional branches.
Keyword arguments are validated upfront during audit (non-negative integers for
`minLength`, `minProperties`, and `maxProperties`; finite numbers for numeric
bounds; booleans for `uniqueItems`; non-empty arrays of booleans or schema
objects for `allOf`, `anyOf`, and `oneOf`). Refusing standalone `if` and orphan
`then` or `else` clauses is stricter than the JSON Schema specification so
authoring mistakes fail early instead of turning into silent no-ops.

Cross-document `$ref` targets resolve strictly from the active document, the
glossary, and the schema map supplied by the caller or directory loader,
indexed by full schema URI or relative key. Missing targets, missing base `$id`
values for relative references, dangling pointers, and non-object targets fail
audit. Unguarded reference loops that return to the same schema node directly
or solely through logical or conditional combinators without stepping into an
object property or array element are rejected statically during compilation.
Valid structural recursion is guarded at runtime by tracking active
value-schema pairs so mutually recursive schemas terminate safely even on
cyclic tables.

Diagnostics are deterministic: reported array indices and composition branch
positions are 1-based, and object `properties` and `patternProperties` keys are
checked in sorted alphabetical order. Nested composition failures tag issues
with branch identifiers joined with `/`, and `oneOf` failures report the exact
match count and matching branch names.

Deferred Draft 2020-12 keywords are refused as schema errors naming both
keyword and location: anchors (`$anchor`, `$dynamicRef`), defaults and formats
(`default`, `format`), dependencies (`dependentSchemas`, `dependentRequired`),
array containment and positional checks (`contains`, `prefixItems`), and
unevaluated-member guards (`unevaluatedItems`, `unevaluatedProperties`).

After JSON decoding in Luau, an empty array and an empty object share the same
empty table. The validator accepts an empty table for both array and object
schemas and rejects it for primitives, while non-empty arrays, string-keyed
objects, and mixed or sparse tables never cross-match. Declaring `type`
disambiguates whether array rules (such as `minItems`) or object rules (such as
`required`) run on an empty table. In `oneOf`, an empty table matches both
unconstrained array and object branches unless an enclosing `type` settles its
kind or branch rules distinguish them; the validator propagates an inferred
array-or-object kind from enclosing `type` declarations (direct, via `$ref`,
`allOf`, or a passing `if`) into nested composition checks so settled empty
tables are not double-counted while genuinely ambiguous schemas stay flagged.

## Regular expressions

`pattern` and `patternProperties` keys use a pure-Luau unanchored Unicode
ECMA-262 subset rather than Lua patterns, refusing unsupported syntax instead
of falling back to loose matching. Supported syntax covers literals,
non-newline `.`, `^` and `$` anchors, positive and negated character classes
with ranges, digit/word/space shorthands, escapes, capturing and non-capturing
groups, alternation, and greedy or lazy quantifiers. Single-character
repetitions run iteratively, and zero-width group repeats stop once the minimum
count is met, avoiding stack overflow on long strings and infinite recursion
on nullable repeated groups.

Unsupported or malformed syntax (lookarounds, named captures, backreferences,
octal escapes, word boundaries, Unicode properties, `\x`, `\u`, and `\c`
escapes, quantified anchors, reversed ranges, and unclosed tokens) fails during
schema audit as a schema error naming the pattern.

## Published schemas and the glossary

Published schemas under `schemas/` follow four root metadata conventions:

- `$schema`: the official JSON Schema Draft 2020-12 meta-schema URI
  (`schema.checker.DRAFT`).
- `$id`: a lowercase ASCII `schema:/` URI (`schema.checker.ID_PREFIX`) matching
  the schema's relative path, with no `..`, `//`, `#`, or standalone word
  `limen`. Using `schema:/` keeps identifiers decoupled from the framework name
  while giving nested schemas a valid base URI for relative glossary
  references.
- `version`: a three-part numeric version (`major.minor.patch`).
- `layer`: a glossary layer (`socket`, `plug`, or `seat`, never `pack`).

The canonical glossary (published at `schema.checker.GLOSSARY_ID`, version
`0.1.0`, layer `socket`) exclusively defines the `layer` enum (`plug`, `seat`,
`socket`) and the four core architectural term constants (`pack`, `plug`,
`seat`, `socket`) in its `$defs`. Other published schemas reference it for
layer validation and are refused if they redefine any of those five terms,
including when validated with a caller-supplied schema map.

`schema.load.schemas` reads all published schemas in a directory in a first
pass before validating each schema against the full collection in a second
pass, so sibling references and mutually recursive published schemas resolve
regardless of load order.

Published under these rules in the `socket` layer are the canonical glossary,
`schemas/handoffs/change-facts.json` (version `0.2.0`), a shared common
primitives schema (version `0.3.0`), seven
authoring and configuration format schemas covering targets (version `0.10.0`),
pack manifests (version `0.6.0`), document kinds (version `0.4.0`), roles
(complete charters and partial layer overlays), client launchers (version
`0.3.0`), policies, and workflows (standalone graphs and override documents,
version `0.2.0`), the gate snapshot schema (version `0.3.0`), the findings
document schema (version `0.2.0`) for seated pack checks, the documents output
schema (version `0.3.0`) describing version-1 `limen docs --format json` output,
the workspace manifest schema and coordinate report schema (each version
`0.1.0`), three live run and session observability schemas covering per-run
event logs (`run-event`, version `0.7.0`), the runs-level active index
(`active-runs`), and per-session neutral event logs (`session-event`, version
`0.3.0`), and the catalog schema (version `0.5.0`) describing version-1
`limen catalog` JSON output. Among the authoring and observability schemas
without an explicit version above, each is at version `0.1.0`. Packaging layers
for plugs, seats, and packs, along with other run-side formats (briefs, plans,
and run records), a versioned JSON schema for the version-1 lockfile, and a
formal schema for the version-1 status plug index payload, are not built yet. Runtime validation relies on the hand-written Luau validators in
`src/schema/`, while `limen catalog` reads the published pack schema on demand to
derive fillable pack sockets dynamically. An agreement test suite wired into
`tests/run` (and invocable alone as `agreement`) verifies parity between the
published schemas (including the catalog schema) and their Luau validators.

## Authoring and configuration format schemas

External JSON Schema Draft 2020-12 validators can check seven authoring and
configuration formats without running `limen`: targets, pack manifests, document
kinds, roles (both complete charters and partial layer overlays), client
launchers, policies, and workflows (both standalone graphs and override
documents as written on disk before inheritance composition). All seven format schemas and one shared common primitives library are published
in the `socket` layer: the target schema is at version `0.10.0`, the pack
manifest schema is at version `0.6.0`, the document kind schema is at version
`0.4.0`, the common primitives and client launcher schemas are at version
`0.3.0`, the workflow schema is at version `0.2.0`, and the remaining schemas
are at version `0.1.0`.

They stay vendor-neutral and project-neutral, declare no schema-level defaults,
and stay inside the lookaround-free ECMA-262 regular expression subset
supported internally. Most format schemas reject undeclared properties at both
top and nested levels, while policy rule objects stay open to arbitrary extra
properties so each policy kind's runtime evaluator can define its own rule
parameters and Lua pattern strings (the top-level policy object remains
closed). Disallowed path prefixes, forbidden wildcard characters, and invalid
double-star placement are expressed with negation subschemas (`not`) rather
than regex lookarounds so third-party Draft 2020-12 validators and the internal
checker evaluate them identically.

### Common primitives

The published format schemas reference one shared primitives definition library
(version `0.3.0`, layer `socket`) via cross-schema `$ref` so shared value rules
are defined once and stay aligned across formats (`idList` and
`nonNegativeNumber` are reused across the pack, policy, and workflow schemas).
Its reusable shapes carry no default values and include library-qualified pack,
source, seat, kind, and check identifier definitions that forbid the reserved
`limen` library prefix (`@limen`).

| Primitive | Rule |
| :--- | :--- |
| `nonEmptyString` | Any string with at least one character |
| `id` | Lowercase ASCII segments starting with a letter and joined by single hyphens |
| `idList` | Non-empty array of `id` entries (at least one entry) |
| `nonNegativeNumber` | Any finite numeric value zero or above |
| `version` | Three dot-separated unsigned integers |
| `versionRange` | Complete three-part numeric semantic version range expression accepting exact `major.minor.patch` versions or `=`, `>`, `>=`, `<`, `<=`, `^`, and `~` comparators combined by space AND and `||` OR with no blank branches, outer spaces, tabs, line breaks, or shorthand forms |
| `packRef` | A flat `<id>` or library-qualified `@<library>/<pack>` identifier (forbidding `@limen`) and a semantic version joined with `@` |
| `relativePath` | Forbids leading or trailing slashes, empty segments, drive-letter prefixes, backslashes, and bare `.` or `..` components, while allowing dotfiles |
| `relativeFile` | Follows `relativePath` rules and excludes wildcards |
| `jsonFile` | Follows `relativeFile` rules and must end with `.json` |
| `directory` | Accepts either a single `.` for the root or a valid `relativePath` |
| `siblingPath` | Permits upward `..` traversal while refusing backslashes, drive prefixes, and leading separators |
| `glob` | Follows `relativePath` rules while forbidding brace expansions, character-class brackets, and `**` attached to other characters in a segment (`**` is valid only as a whole segment). Keeping globs to `*`, `?`, and whole-segment `**` with no `..` or absolute paths ensures every role's `reads` glob selects files deterministically and stays inside its root when materializing a workspace |
| `targetGlobs` | Maps valid target identifiers (`id`) to non-empty `glob` arrays |

The workflow schema defines its own dedicated workflow identifier primitive
instead of reusing the stricter common `id`, permitting consecutive or trailing
hyphens to preserve exact verdict parity with the runtime workflow validator.

### Format contracts

None of the object contracts declare schema-level defaults; omitted fields in
the partial role overlay and workflow override definitions defer to lower
layers or base graphs during composition.

| Format | Required fields | Optional fields and notable constraints |
| :--- | :--- | :--- |
| Target (v`0.10.0`) | `id`, `pack` | `path` (optional in the schema to support `.limen/limen.json`, where omitting it defaults to the enclosing project directory; standalone target files stored elsewhere require an explicit `path`), `bin`, `checks`, `env`, `environment`, `fetch`, `integrate` (`branch`, `fast-forward`, or `pull-request`), `models`, `planning` (`briefs`, `notes`, `records`, `root`), `record`, `review`, `seats`, `setup`, `sources`, `worktrees`. `pack` accepts a flat `<id>@<version>` reference, a library-qualified `@<library>/<pack>@<version>` reference (forbidding `@limen`), or a `./`-prefixed relative path under `.limen` (forward slashes only, non-empty segments after `./`, no `.`, `..`, backslash, trailing slash, or Windows drive-letter prefix). `sources` maps flat pack identifiers (`id`) or library keys (`@<library>`, without a pack segment and forbidding `@limen`) to non-empty single-line strings without outer whitespace naming git URLs or repository paths. `models` maps valid launcher identifiers (`id`) to non-empty model name strings (empty string values are rejected, while an empty `models` map is permitted). `bin` is an optional non-empty array of non-empty directory strings using forward slashes on all operating systems (backslashes and Windows drive-relative prefixes such as `C:` or `C:tools` are forbidden; entries are absolute or relative to the repository checkout without worktree placeholder expansion). `worktrees` is an optional checkout-relative path template string with `{id}` replaced by the target identifier, always joined against the checkout directory without tilde expansion or standalone absolute-root handling (an empty string counts as configured and resolves to the checkout directory itself; when omitted, limen resolves run worktrees to `~/.limen/worktrees/<target-id>/<run-id>` via `USERPROFILE` then `HOME` and fails with no fallback if neither is set; see [targets.md#worktrees](targets.md#worktrees)). `fetch` remote names start with an ASCII alphanumeric and allow alphanumerics, dots, hyphens, or underscores. Setup steps require `cwd` and `run` with optional `paths` and reject `concurrent`; standing `checks` entries require `id` (identifier), `cwd` (relative directory or `.`), and `run` (non-empty string array) with optional `paths` (non-empty glob array) and optional boolean `concurrent` (default `false`; non-boolean values are rejected). `seats` maps `limen/<pack-id>` keys (lowercase hyphenated pack identifiers under the bundled `limen` namespace), bare pack identifiers (`id`, valid during target loading only when declared in `sources`), or library-qualified `@<library>/<pack>` keys (forbidding `@limen/<pack>`, valid during target loading only when `@<library>` is declared in `sources`) to objects requiring a three-part semantic `version` and a JSON object `settings`, with optional `off` (`idList`, naming guides, checks, or paired parts of that seated pack to exclude) and optional non-empty `notes`; empty `seats` maps and empty `settings` objects are allowed. `env` keys start with an ASCII letter or underscore, continue with ASCII alphanumerics or underscores, and map to non-empty strings. `bin`, `environment` lists, `checks`, step or check `run` command arrays, step or check `paths` filters, seat `off` lists, and `review` lists must be non-empty when set (an empty `bin`, `checks`, or `off` array fails validation); top-level `setup`, `env` maps, `models` maps, `seats` maps, and `planning` objects may be empty |
| Pack manifest (v`0.6.0`) | `id`, `version`, `extends`, `roles` | `id` accepts either a flat identifier (`id`) or a library-qualified `@<library>/<pack>` identifier (forbidding `@limen/<pack>`); `extends` lists pinned flat or library-qualified pack references (`packRef`). Optional fields are `checks`, `guides`, `kinds`, `launchers`, `policies`, `remove` (optional `roles` list only), `requires` (optional object allowing only optional `limen` matching `versionRange`), `review`, `templates`, and `workflows`. Additional properties are disallowed at top level and inside `checks`, `guides`, `remove`, and `requires`. Required arrays plus optional `kinds`, `launchers`, `policies`, `remove`, `requires`, `templates`, and `workflows` containers may be empty; `checks`, `guides`, `review` lists, and `remove.roles` (`idList`) must be non-empty when set. Each `checks` entry requires `id` (identifier), `claim` (non-empty string), and `run` (non-empty array of non-empty strings whose curly-brace tokens are validated against `{pack}`, `{snapshot}`, `{settings}`, and `{findings}` at pack load time, rejecting unknown or cross-socket placeholders with no escape syntax for literal brace pairs), and duplicate check identifiers within one manifest are rejected. Each `guides` entry requires `id` (identifier), `path` (pack-relative file path without wildcards or parent-directory traversal, ending with a case-insensitive `.md` or `.markdown` suffix), and `claim` (non-empty single-line string containing no line breaks), and duplicate guide identifiers within one manifest are rejected. `kinds`, `launchers`, `policies`, and `workflows` map valid identifiers to JSON files (`jsonFile`), whereas `templates` maps valid identifiers to non-wildcard relative files (`relativeFile`) |
| Document kind (v`0.4.0`) | `version`, `schema`, `sections` | `extends` (`<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>`, forbidding `@limen`), `key` (non-empty string naming the front matter scalar identity key field), `references` (map from front matter field name to `{ kind, many? }` where `kind` is a qualified `<pack>/<kind>` or `@<library>/<pack>/<kind>` identifier forbidding `@limen` and optional boolean `many` defaults to `false`), `status` (non-empty array of non-empty command strings accepting `{pack}`, `{document}`, and `{index}` placeholders), `import` (non-empty array of non-empty command strings accepting `{pack}`, `{source}`, and `{output}` placeholders), `description`, `template`, and `guide` (each omitted when absent). `version` is a three-part semantic version; `schema` is a JSON Schema Draft 2020-12 object whose root describes an object; `sections` is an ordered array of objects requiring `heading` and boolean `required` with optional `description`. Eager pack loading additionally checks front matter schemas against the built-in Draft 2020-12 checker (refusing unsupported keywords such as `format`), validates every curly-brace token in `status` (`{pack}`, `{document}`, `{index}`) and `import` (`{pack}`, `{source}`, `{output}`) command arguments against each socket's permitted placeholders (rejecting unknown or cross-socket placeholders with no escape syntax for literal brace pairs), rejects duplicate section headings and cyclic inheritance (including multi-pack cycles across active seats), verifies `template` and `guide` assets exist, and enforces specialization narrowing (forbidding changes to an inherited `key` field name, single/list reference cardinality flips, or non-subtype reference retargeting while permitting subtype narrowing across single-pack layers and active seated packs) and cross-layer override rules (see [documents.md](documents.md)) |
| Role (complete charter) | `id`, `label`, `audience`, `owns`, `exposes`, `reads` (requiring `pack` and `targets`), `forbids` (requiring `paths` and `vocabulary`) | Built on top of the internal `part` definition so unknown keys stay banned in both modes without duplicating property shapes. Empty maps and empty `pack` or `vocabulary` lists are valid under settled-type handling, while every named target key in a target-glob map requires a valid target identifier and a non-empty glob list |
| Role overlay (`part` definition) | `id` | Closed internal definition named `part` within the role schema. Optional `audience`, `exposes`, `forbids` (optional `paths` and `vocabulary`), `label`, `owns`, and `reads` (optional `pack` and `targets`) may be omitted to defer to lower pack layers during composition, while unknown keys remain forbidden at every level |
| Client launcher (v`0.3.0`) | `id`, `command`, `spend` | `allow`, `config`, `description`, `hardening`, `matches` (`glob` or `regex`), `protocol` (`stream` or `acp`; defaults to `stream` at runtime), `reader` (non-empty array of non-empty strings), `report` (non-empty array of non-empty strings), `slashes` (`either`), `stdin`, `unhardened`, `upward` (`name`, `what`). `spend` must be boolean. `command` arrays must be non-empty; each item in `command`, `hardening`, or `unhardened` is a non-empty string or a non-empty string list; `hardening`, `unhardened`, and `upward` arrays may be empty. `allow` lists must be non-empty with every entry containing `{command}` |
| Policy | `id`, `version`, `source`, `rules` | Closed top-level object with semantic `version` and optional `remove` (`idList`, omitted when unset). `rules` may be empty; each rule requires `id`, accepts optional `check` and boolean `off` (both omitted when unset), and stays open to arbitrary extra properties so each policy kind's evaluator can define kind-specific fields and Lua patterns |
| Workflow (standalone, v`0.2.0`) | `id`, `version`, `start`, `nodes` | Standalone branch of a top-level exclusive union separating standalone graphs from override documents before composition. Optional `description`, `inputs`, `limits`, `report`, and `finally` are omitted when unset. `nodes` is a non-empty array of typed nodes (`deterministic`, `gate`, `agent` with `retries` `0` through `2`, safe relative `inputs`, and optional boolean `allowNoChange`, or `human` with chained policy); `gate` `run` accepts either a workflow identifier string or a non-empty array of non-empty command strings, while `deterministic` and `agent` nodes require identifier strings; optional non-empty `claim` strings are allowed exclusively on `gate` nodes; optional boolean `allowNoChange` is allowed exclusively on `agent` nodes (rejected on `deterministic`, `gate`, and `human` nodes and for non-boolean values); `history` accepts only literal `none`. Workflow identifiers allow consecutive or trailing hyphens, and `limits.visits` allows fractional numbers of at least `1`, matching runtime validator verdicts |
| Workflow (override, v`0.2.0`) | `extends` | Override branch of the top-level exclusive union; disallows `nodes` so `extends` cannot mix with a standalone node array. Optional `id`, `version`, `description`, `inputs`, `start`, `finally`, `limits`, `report`, `patch` (map of partial node updates with dedicated partial patch definitions for nested `budget`, `handoff`, and chained policy updates, allowing `run` as a command argument list and optional non-empty `claim` strings exclusively on gate nodes, and optional boolean `allowNoChange` exclusively on agent nodes, inherited from the base workflow when omitted), `add` (node array), and `remove` (id array) are omitted when unset; `patch`, `add`, and `remove` may be empty |

### Validator agreement and Luau-only rules

An extensible, format-driven parity test suite runs inside `tests/run` and
standalone as `lune run tests/only agreement`. Driven by a declarative table of
format descriptors covering published authoring and configuration
formats, it runs parity, witness, all-field, extra-key, and recursive
field-omission checks (loading repository workflows when resolving overrides).
Whole-tree format schema and shared primitive glossary validation run in the
dedicated `guards` test suite (see [tests.md](tests.md)).

- **Parity checks** hold every published schema and its runtime Luau validator
  to identical accept or refuse verdicts across repository documents, invalid
  fixtures, composed pack roles, and edge cases.
- **Drift and omission checks** run typed all-field fixtures (two partial-role
  fixtures for full and sparse overlays, and complete fixtures covering every
  field of the authoring formats), injected extra-key checks, and recursive
  removals of required and optional properties so both checkers agree on every
  declared property, unknown key, and field omission. The omission walker
  traverses matching exclusive union (`oneOf`) branches and honors declared
  optional omissions that deliberately exercise registered validator-only
  rules, verifying that intentional graph breaks are accepted by the schema and
  rejected by the validator.
- **Validator-only rules** catalog constraints that single-document Draft
  2020-12 schemas cannot express, each paired with a concrete witness that
  passes schema checks while failing runtime validation:
  - *Pack filesystem and cross-layer invariants:* confirming that listed files
    (including declared `guides` paths) exist on disk inside the pack folder,
    validating cross-layer identifier, removal, or extension integrity, and
    checking `requires.limen` compatibility against the active `@limen` helper API
    version across direct, extended, personal, and seated pack loads.
  - *Complete role target-key coupling:* ensuring every dynamic target key
    present in `owns` also appears under `reads.targets`.
  - *Policy evaluator and multi-layer composition rules:* validating Lua pattern
    syntax in `forbid` rules, confirming evaluator `check` names and
    kind-specific rule fields, and checking unique per-layer rule ids,
    lower-layer targets for patches omitting `check`, and valid non-overlapping
    removals.
  - *Workflow graph, registry, and cross-file invariants:* verifying unique
    node ids, existing edge targets, full reachability from `start` or
    `finally`, visit limits on directed cycles, exclusive `gate` or
    `deterministic` targets for agent `checks`, alignment of human options with
    transitions and chained policy choices, symmetric ordered handoffs,
    registered node implementations for built-in string `run` names or report
    renderers, disk presence of handoff schemas, and runtime resolution of
    braced `role` and `budget` placeholders.
  - *Workflow override composition invariants:* verifying acyclic existing base
    targets, valid disjoint `patch` and `remove` ids, non-renaming patches,
    non-colliding additions, and composed graph validity.

Standalone target schema checks inspect only document structure and syntax;
verifying that every `bin` entry exists on disk as a directory, refusing
relative `./` `pack` paths pointing inside `.limen/local/` (case-insensitively),
confirming that bare `seats` keys and library `@<library>/<pack>` pack pins,
extensions, and seat keys have matching entries in `sources`, verifying that
every identifier in a seat's `off` list matches a declared guide or check in
the composed seated pack, and validating installed packs inside
`.limen/local/packs/` offline against `.limen/limen.lock` (including matching library
`tag` entries) happen during target and seat loading (see
[targets.md#tool-directories](targets.md#tool-directories) and
[packs.md#external-pack-sources](packs.md#external-pack-sources)).

Reading published schemas at runtime instead of hand-written Luau validators is
not built yet; even with schema-driven runtime validation, cross-file,
filesystem, registry, Lua pattern, and graph composition invariants require
runtime checks.

## Live run progress schemas

Three published JSON Schema Draft 2020-12 definitions in the `socket` layer
specify limen's live run and session observability files so external viewers in
any language can validate run events, active-run snapshots, and neutral
per-session event streams without importing engine code (see
[workflows.md#live-run-events](workflows.md#live-run-events)). All three
schemas forbid undeclared properties (`additionalProperties: false`) at every
level and accept UTC ISO 8601 timestamps with optional fractional seconds,
while limen writes whole-second precision. Each published schema is mirrored by a
hand-written runtime validator in `src/schema/`.

| Schema | Version and layer | Runtime validator | Contract |
| :--- | :--- | :--- | :--- |
| `run-event` | `0.7.0`, `socket` | `runEvent` | Closed `oneOf` union across all seventeen event variants (`run.started`, `run.resumed`, `run.pinned`, `node.opened`, `attempt.noted`, `attempt.started`, `session.started`, `session.ended`, `checks.started`, `check.passed`, `check.failed`, `answer.awaited`, `answer.given`, `answer.warned`, `node.closed`, `run.finished`, and `run.stopped`). Every line requires `at` (UTC ISO 8601), `run` (non-empty string), `seq` (integer >= `1`), and `kind`, plus kind-specific fields; `run.pinned` requires `node` (workflow identifier) and `pins` (non-empty map from non-empty string keys to `PinValue`, accepting booleans, finite numbers, and strings including empty strings, `0`, and `false`, while rejecting empty keys, list-indexed tables, `null`, `NaN`, infinities, lists, and nested objects; `pins` is absent on all other event kinds); `attempt.noted` requires `node` (workflow identifier), `attempt` (integer >= `1`), `by` (`person`), `name` (non-empty string), and `note` (non-empty string) and forbids unknown properties; `session.started` accepts an optional `transcript` relative path confined inside the run directory (forbidding absolute paths and parent-directory traversal segments) and an optional non-empty `model` string capturing the requested model passed to the client (rejecting empty strings and omitted when no model was passed); `session.ended` accepts an optional `reported` object holding an optional non-empty `models` array of distinct non-empty strings ordered by first appearance (omitted when no answering models are reported) and an optional non-empty `reportError` string capturing a post-session reporting failure reason (omitted when reporting succeeds or no report command is configured); `checks.started` requires `node` and `attempt` (integer >= `1`); `answer.warned` requires `node` (workflow identifier), `warning` (non-empty string), `commands` (non-empty array of non-empty strings), and `allowed` (non-empty array of non-empty strings), accepts an optional destination node identifier `to`, and rejects unknown properties; `summary` allows empty strings while identifiers, launcher, reason, question, option, sender name, note, and warning fields require non-empty strings; and `answer.awaited` requires at least one option. Logs omitting `session.started` `model` or `session.ended` `reported` and `reportError`, or containing no `run.pinned`, `attempt.noted`, or `answer.warned` records, are valid under version `0.7.0` |
| `active-runs` | `0.1.0`, `socket` | `activeRuns` | Closed schema for version `1` `runs/active.json` snapshots requiring `version` (integer `1`), `updated` (UTC ISO 8601), and `runs` (array of closed `activeRun` entries with required `id`, `workflow`, `state` in `working`, `waiting-for-client`, or `awaiting-answer`, `seq` >= `1`, `at`, and `dir`, plus optional `target`, `brief`, and `node`) |
| `session-event` | `0.3.0`, `socket` | `sessionEvent` | Closed schema validating newline-delimited neutral session event entries across ten event kinds (`init`, `call`, `result`, `text`, `scratch`, `done`, `thought`, `plan`, `usage`, and `permission`). Every entry requires `at` (UTC ISO 8601), `seq` (positive integer starting at `1`), and `kind`, plus kind-specific payload fields with no unexpected properties. On `init`, both `model` and `session` (carrying the client conversation or session identifier) are optional non-empty strings (empty strings are rejected; each is omitted when absent). `thought` carries `text` (string); `plan` carries `entries` (array of objects with `content` string, non-empty `status` string, and optional non-empty `priority` string); `usage` carries non-negative integer `used` and `size` token counts and optional `cost` (non-negative `amount` number and non-empty `currency` string, omitted when absent); `permission` carries `paths` (string array), `decision` (`allow` or `reject`), and optional `id`, `tool`, `toolKind`, `command`, `optionId`, and `reason`. Every serialized list field encodes empty collections as JSON arrays rather than empty objects. Logs omitting `init` `session` or containing only a subset of event kinds are valid under version `0.3.0`, and no session event log is created when a stream launcher defines no reader |

In the runtime validator, `RunEventKind` includes `run.pinned` and `RunEvent`
carries an optional `pins` mapping from non-empty string keys to `PinValue`
that is absent on every other event kind. Keeping `run.pinned` optional in any
log preserves compatibility across runs that emit no qualifying scalar pins.

## Catalog schema

A published JSON Schema Draft 2020-12 catalog schema (version `0.5.0`) paired
with a matching built-in validator and agreement test coverage specifies the
machine-readable document written by `limen catalog --format json` (see
[packs.md#pack-catalog](packs.md#pack-catalog)). Publishing a versioned
contract lets downstream tools parse catalog output reliably while keeping
schema validation consistent across checkers.

| Shape | Required fields | Optional fields and rules |
| :--- | :--- | :--- |
| Catalog root | `version` (integer `1`), `sockets`, `packs`, `kinds`, `matrix` | `target` (omitted when `--target` is not supplied); `kinds` is an empty array when no discovered pack defines any kinds |
| Socket entry | `id` (non-empty string), `description` (string) | `description` is an empty string when the pack schema property lacks one; entries are sorted alphabetically by `id` |
| Pack entry | `id` (flat `<id>` or library-qualified `@<library>/<pack>`, forbidding `@limen`), semantic `version`, `location`, `origin` (`bundled`, `packs`, `target-local`, or `target-installed`), `extends` (array, empty when unused), `contributions` | `summary` (non-empty string, omitted when no readme paragraph exists) and `kindBases` (map from declared kind identifier to `<pack>/<kind>` or `@<library>/<pack>/<kind>` identifying the nearest foreign ancestor kind; omitted when none of the pack's kinds inherit from an external pack, and empty maps are omitted); entries are sorted by `id`, then `version`, then `location` |
| Pack contributions | `roles` (array of `{ id, label }`), `checks` (array of `{ id, claim }`), `guides`, `kinds`, `launchers`, `policies`, `templates`, `workflows` | Optional string arrays for custom pack-schema sockets (omitted when empty); built-in sockets default to empty arrays (`kinds` is empty for packs declaring no kinds) |
| Kind entry (`CatalogKind`) | `id` (pack-qualified `<pack>/<kind>` or `@<library>/<pack>/<kind>`, forbidding `@limen`), semantic `version` (`major.minor.patch`), `plugs` (`CatalogKindPlugs`) | `key` (`CatalogKindKey`, omitted when the kind has no identity key), `extends` (pinned `<pack>/<kind>@<version>` or `@<library>/<pack>/<kind>@<version>`, omitted when absent), and `description` (non-empty string, omitted when absent); extra properties and empty strings fail validation; entries sort by `id`, then `version`, then pack location without collapsing duplicates across distinct pack locations |
| Kind key (`CatalogKindKey`) | `field` (non-empty string), `inherited` (boolean) | Closed object; empty `field` strings and extra properties fail validation |
| Kind plugs (`CatalogKindPlugs`) | None (empty object when neither plug is active) | Closed object allowing only optional `status` and optional `import` keys mapped to `CatalogPlugOrigin` (`"declared"` or `"inherited"`); extra properties fail validation |
| Matrix row | `id`, `version`, `location`, `sockets` (map from each catalog socket identifier to a boolean) | Each socket maps to `false` unless that pack copy contributes at least one item to it; rows match the pack sort order |
| Target view | `id`, `file`, `pack`, `layers` (array of `{ id, version, location, person }` in validation order), `seats` (array of `{ key, version, settings }`, empty when no seats are declared) | `person` is a boolean marking any active person layer; `seats` are sorted by `key`, and `settings` holds sorted top-level setting key names only |

## Findings schema

A published JSON Schema Draft 2020-12 findings document schema (version
`0.2.0`, `socket` layer) specifies the structured JSON reports that seated pack
checks write to `{findings}` (see [packs.md#seated-packs](packs.md#seated-packs)
and `@limen/findings` in
[packs.md#pack-helper-api-and-compatibility](packs.md#pack-helper-api-and-compatibility)).
Both the root object and every finding entry forbid undeclared properties so
downstream tools can rely on one strict report shape. The seated check runner
validates every written findings file against this schema after the check exits,
failing the check if the file contains malformed JSON or schema violations.

| Shape | Required fields | Optional fields and rules |
| :--- | :--- | :--- |
| Findings root | `version` (integer `1`), `check` (qualified check id: `<pack>/<check>`, `<namespace>/<pack>/<check>`, or library-qualified `@<library>/<pack>/<check>`, forbidding `@limen/<pack>/<check>`), `findings` (array of finding items, may be empty) | No additional properties allowed; locked to format version `1` |
| Finding item | `path` (non-empty string), `rule` (lowercase hyphenated rule id), `message` (non-empty string), `severity` (`error`, `warning`, or `info`), `added` (boolean marking whether the finding falls on an added line) | Optional `line` (positive integer `>= 1`, omitted when a finding applies to an entire target rather than a single line); no additional properties allowed |

## Documents output schema

A published JSON Schema Draft 2020-12 documents output schema (version `0.3.0`,
`socket` layer) specifies the version-1 JSON payload printed by
`limen docs list`, `limen docs show`, and `limen docs check` when passed
`--format json` (see [documents.md](documents.md)). Publishing a self-contained
schema lets downstream viewers and automation consume document metadata,
cross-root resolved references, level-2 section outlines, derived statuses,
validation diagnostics, and seat audit notices without parsing Markdown files
directly.

| Shape | Required fields | Optional fields and rules |
| :--- | :--- | :--- |
| Documents root | `version` (integer `1`), `target`, `documents` (array of document entries) | `problems` (top-level array of problem diagnostics, included only for `limen docs check` and omitted for `list` and `show`) and `notices` (optional top-level array of non-empty notice strings emitted only by `limen docs check` when at least one notice applies; omitted when empty and never emitted by `list` or `show`) |
| Document entry | `path` (non-empty slash-separated logical identifier relative to the document's own root, prepended with `<seat-key>/` for seat-folder documents, including `@<library>/<pack>/` for library seats) | Carries optional `kind` (`<pack>/<kind>` or `@<library>/<pack>/<kind>`), `baseKind` (`<pack>/<kind>` or `@<library>/<pack>/<kind>` identifying the nearest ancestor declared outside the kind's own pack; omitted for root kinds and same-pack specializations), `version`, `title`, and `key` (non-empty string or finite number when present), `fields` (with empty front matter arrays serialized as JSON arrays `[]` rather than empty objects), `references` (map of resolved cross-root logical document identifiers; when a multi-key reference field contains both valid and missing keys, only resolved paths appear while missing entries emit validation errors), level-2 `sections` with `line`, optional derived `status` (see [documents.md#status-plugs](documents.md#status-plugs)), and optional per-document `problems` (included only for `limen docs check` and omitted for `list` and `show`) |

## Workspace and coordinate schemas

Two JSON Schema Draft 2020-12 definitions specify multi-target workspaces and
coordination output: the workspace manifest schema (version `0.1.0`) for
`limen-workspace.json`, and the coordinate report schema (version `0.1.0`) for
version-1 `limen coordinate --format json` output (see
[workspaces.md](workspaces.md)). Keeping both contracts closed and modeling
each target entry in coordinate output as an `ok`-discriminated union lets
coordinators inspect per-target health directly even when one target fails to
load.

| Schema / shape | Required fields | Optional fields and rules |
| :--- | :--- | :--- |
| Workspace manifest (v`0.1.0`) | `targets` (non-empty array of target entry objects) | Extra properties are forbidden at top and entry levels |
| Workspace target entry | `path` (non-empty string naming a project folder or direct target manifest) | `id` (expected target identifier string, checked against each target's declared `id`); relative paths resolve from the workspace folder |
| Coordinate report root (v`0.1.0`) | `version` (integer `1`), `targets` (array of loaded or failed target records preserving workspace entry order) | `workspace` path string (omitted in single-target mode); emitted as a single-line JSON object |
| Coordinate loaded target | `ok` (`true`), `id`, `path`, `checkout`, `running`, `waiting`, `unlanded`, `queued` | `documents` array (omitted when active packs declare no kinds; empty array when kinds exist without documents); `running`, `waiting`, `unlanded`, and `queued` are empty arrays when no items exist |
| Coordinate failed target | `ok` (`false`), `path` (configured path), `error` (reason string) | `id` (omitted unless declared in the workspace entry or parsed from the target manifest prior to failure) |
| Coordinate run and document entries | `running`: `id`, `standing` (`unfinished` or `client`); `waiting`: `id`, `node`, `question`, `resume`; `unlanded`: `id`; `documents`: `kind`, `total` | `running` optional `node`, `brief`, `attempt`, `started`; `waiting` defaults `node` to `unknown` and `question` to `awaiting answer` with optional `options`, `brief`, `started`; `unlanded` optional `brief`, `branch`, `base`, `head`, `merge` (defaulting to recorded command or fast-forward `git merge`), `note`; `documents` optional `byStatus` map (omitted when no statuses derive) |

## Handoff schemas

`schemas/handoffs/change-facts.json` (version `0.2.0`, `socket` layer)
specifies the structured handoff produced by `condense` in a sprint. Each
decision entry supports an optional `anchors` array so code-explaining
decisions can carry exact repository targets for sprint-generated notes while
non-code decisions omit them (see [notes.md#sprint-generated-notes](notes.md#sprint-generated-notes)).
The published JSON Schema agrees with both `handoff.check` and the built-in
validator.

| Field | Required | Rules and default |
| :--- | :--- | :--- |
| `decisions[].anchors` | No | Omitted on decisions that do not explain code. When present, must hold between `1` and `20` valid anchor strings (empty lists fail validation) |
| Anchor string | Per item | `1` to `300` UTF-8 characters specifying a forward-slash relative path or glob. Rejects absolute paths, Windows drive letters, backslashes, `.` or `..` segments, brackets, braces, and partial `**` segments. An optional `#Symbol` suffix accepts only ASCII letters, digits, and underscores and requires a single concrete file rather than a glob |

## Interfaces

| Interface | Role |
| :--- | :--- |
| `schema.checker.check(schema, value, options?)` | Audits `schema` first; returns `(nil, schemaErrors)` if refused, otherwise `(valueIssues, {})`. `options` (`schema.CheckerOptions`: `glossary`, `path`, `published`, `root`, `schemaRoot`, `schemas`) defaults to `root = "value"`, `schemaRoot = "schema"`, `published = false`, and `schemas` omitted (resolving only the root schema and glossary). Callers checking schemas with external `$ref`s directly must supply the decoded schema collection in `options.schemas` (indexed by full schema URI or relative key), because automatic directory discovery is performed only by `load.schemas` |
| `schema.checker.validateSchema(schema, options?)` | Audits a schema document alone without checking any data value; accepts the same `options` including optional `schemas` |
| `schema.checker.validatePublished(schema, glossary, relPath?, schemas?)` | Audits a published schema against root metadata conventions, `$id` path matching, glossary layers, and reserved term ownership, returning a list of schema error strings (`relPath` omitted labels root as `"schema"`; `schemas` omitted resolves only self and glossary) |
| `schema.checker.validateGlossary(glossary)` | Audits the glossary itself for published conventions plus the required `$defs` entries (`layer`, `pack`, `plug`, `seat`, `socket`) |
| `schema.regex.compile(pattern)` / `test(pattern, text)` | Compiles an ECMA-262 subset pattern to `(matcher?, err?)`, or compiles and tests `text`, returning `(nil, err)` when refused |
| `schema.load.glossary(dir)` / `schemas(dir)` | Loads and audits the glossary in a schemas directory, or loads the glossary and all JSON schemas under `dir` in two passes (loading every file before validating each against the full collection), returning `(schemas?, issues)` |
| `schema.load.pack(directory, options?)` | Composes a pack with its layer chain and optional person layer (`nil` when absent), returning `(LoadedPack?, issues)`. `options.deferKinds` defaults to `false` (resolving kinds immediately for that pack); setting `deferKinds = true` defers kind resolution until `resolveKinds` runs. `LoadedPack` exposes the pack definition, layer chain, optional person layer, composed roles, policies, templates, workflow overrides, launchers, document kinds, `declaredKinds` (list of `schema.DeclaredKind`), and composed guides with content and origin metadata |
| `schema.load.packFor(target, options?)` | Loads the primary pack for `target`, returning `(LoadedPack?, issues)`. `options.deferKinds` defaults to `false`; delegates to `activePacks` automatically whenever `target` configures seats and deferral is not requested |
| `schema.load.seats(target, options?)` | Loads all seated packs for `target`, returning `(LoadedSeat[]?, issues)`. `options.deferKinds` defaults to `false`, loading each seat with deferred kind checks and running `resolveKinds` across all loaded seats together so cross-seat kind inheritance succeeds regardless of seat key order. Loaded seats expose filtered active guides and checks alongside an `off` record splitting excluded guide and check identifiers |
| `schema.load.activePacks(target, options?)` | Gathers the target's primary pack and all seated packs together before resolving kinds across the combined list, returning `(schema.ActivePacks?, issues)`. `options` defaults to empty and falls back to bundled packs when `packs` is omitted and no workspace packs folder exists |
| `schema.load.resolveKinds(packs)` | Takes a required list of `LoadedPack` values and returns a list of issue strings. Resolves cross-pack and same-pack kind specialization, enforces schema narrowing and cycle checks, and harmonizes identical duplicate kind records from shared layers while rejecting differing versions or content digests |
| `schema.ActivePacks` / `schema.DeclaredKind` | Exported record types: `ActivePacks` holds `pack` (`LoadedPack`), `seats` (list of `LoadedSeat`), and `packs` (combined list of primary and seated packs); `DeclaredKind` holds `entry` (`LoadedKind`) and `label` (diagnostic label string) |
| Runtime schema validators | Native hand-written validators exposing `role`, `rolePart`, `policy`, `pack`, `target`, `launcher`, `snapshot`, `runEvent`, `sessionEvent`, and `activeRuns`, alongside the built-in catalog validator; authoritative at execution time while published JSON Schemas are checked by tests |
| `schema.load.clientLauncher(packsDir, id)` / `clientLaunchers(packsDir)` | Looks up one client launcher by identifier across all client packs under `packsDir`, returning `(Launcher?, issues, FileOrigin?)` (`nil` and empty issues when unmatched), or gathers a map from launcher identifier to `Launcher` across every client pack under `packsDir` |
| `schema.validate.sessionEvent(value, path?)` | Runtime validator mirroring `session-event` schema `0.3.0`, accepting an unknown value and optional path prefix (default `"sessionEvent"`), returning a typed `SessionEvent` or `nil` together with a list of validation error strings; enforces strict object fields with no unexpected properties, valid UTC ISO 8601 timestamps, positive integer `seq` starting at `1`, non-empty strings for optional `init` `model` and `session`, and structured payloads for `thought`, `plan`, `usage`, and `permission` |
| `SessionEvent` schema types | Exported type definitions `SessionEventKind`, `SessionTool`, `SessionMcpServer`, `SessionInit`, and `SessionEvent` mirroring the `session-event` schema (`0.3.0`) across all ten event kinds; optional fields default to `nil` |
| `schema.validate.snapshot(value, root?)` | Runtime validator mirroring gate snapshot schema `0.3.0`, accepting an unknown value and optional root label (default `"snapshot"`), returning a validated version-1 gate snapshot object or `nil` together with any validation issues; accepts only payload version `1`, allows optional boolean `allowNoChange` (omitted unless the target agent step enables it), forbids unknown properties, and rejects empty strings for `plan`, `flags` entries, or `seen` input directory as well as invalid `receiver` node identifiers |
| `handoff.check(schema, value, glossary?)` | Checks a handoff payload through the shared schema validator with value root `"handoff"`, returning schema errors or value issues |
