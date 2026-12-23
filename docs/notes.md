# Notes

The reasons behind code belong beside it rather than inside it. A note is a
Markdown file inside a target's planning directory, stored under `notes/`
inside `planning.root` unless `planning.notes` names another folder, with YAML
front matter listing what the note explains:

```markdown
---
anchors:
  - src/scaler.rs#scale_servings
  - docs/recipes/*.md
---

Why the rounding rule keeps fractional servings at quarter-cup steps.
```

An anchor is a forward-slash relative file path, a glob, or `path#Symbol`.
Sharing one anchor syntax and resolution rule across manually written notes and
sprint-generated notes ensures every note passes `limen notes check` and matches
future work packets. Symbols are located from language declarations rather than
comment mentions:

- **Rust:** `fn`, `struct`, `enum`, `trait`, `impl`, `mod`, `const`, `static`,
  and `type`.
- **Luau:** `function`, `local function`, `local Name =`, and `export type`.

| Front matter field or syntax | Required | Rules and defaults |
| :--- | :--- | :--- |
| `anchors` | Yes | List of anchor strings (`1` to `300` UTF-8 characters each) using forward-slash relative paths or globs. Absolute paths, Windows drive letters, backslashes, `.` or `..` segments, brackets, braces, and partial `**` segments are rejected. An optional `#Symbol` suffix accepts only ASCII letters, digits, and underscores, requires a single concrete file rather than a glob, and must match an actual declaration |
| `run` | No | Optional scalar string holding the originating sprint run identifier; parsed alongside `anchors`, omitted on manually authored notes, and emitted on sprint-generated notes |
| `brief` | No | Optional scalar string holding the originating brief identifier; parsed alongside `anchors`, omitted on manually authored notes, and emitted on sprint-generated notes |

`limen notes check` fails whenever an anchor matches nothing, catching renamed or
moved symbols instead of letting notes go stale.

During a sprint, a client receives the notes anchored to files its role may
read inside its work packet, and the packet lists `limen notes for` so the client
can query the notes on any individual file. Nothing is written into the target
repository to deliver notes.

## Sprint-generated notes

Accepted sprints save anchored rationale from `change-facts` handoffs as
repository notes automatically. Because `condense` already reads the diff and
brief to summarize why changes were made, carrying optional code anchors on its
decisions preserves rationale without adding an extra agent turn. Decisions
that explain process or documentation boundaries rather than specific code omit
`anchors` and stay solely inside the handoff record without creating notes.

During `condense`, a dedicated `anchors` gate checks every decision anchor
against tracked files in the sprint worktree and declared symbols before
documentation and review, catching broken targets early against the same file
tree that integration will land. Anchors are stripped before `clearance` checks
and before delivery to `technical-writer` so repository paths never cross the
writer boundary while exact targets remain saved in the recorded handoff (see
[sprint.md#the-gates](sprint.md#the-gates)).

When a sprint is accepted and integrated, `record` gathers anchored decisions
from recorded handoffs in sorted sender order and validates every anchor before
writing any note into the target checkout's notes directory (`planning.root`
and `planning.notes`), never inside the run's temporary worktree. Waiting until
integration succeeds prevents stopped or unintegrated sprints from leaving
orphaned rationale files in the target checkout, and sharing one internal
anchor-validation routine with `limen notes check` guarantees that every written
note passes `limen notes check` even when a workflow omits the `anchors` gate.

Validation inspects tracked files and blobs directly in git's object store at
the run's integrated commit rather than reading the local checkout directory,
so branch integrations, concurrent local edits, or unmerged base-branch state
cannot skew results. To resolve the integrated commit, `record` checks the
recorded integration target first, then the integration head, then the last
recorded commit SHA. Across decisions in one record pass, it reuses a prebuilt
file-presence lookup map and caches git blob reads so overlapping paths and
symbols avoid redundant table construction and duplicate git subprocesses.
Validation rejects three cases: a path or glob matching no tracked file reports
that it names no file, a symbol attached to a glob is rejected because symbols
need one concrete file, and a missing symbol reports that the file lacks that
declaration.

When at least one anchor on a decision resolves, `record` writes one Markdown
note keeping only the resolving anchors and lists each omitted anchor beneath
that note in the run record with its failure reason. Each generated note places
`anchors`, `run`, and `brief` in plain YAML front matter above the decision
heading and reason, linking the note back to its originating sprint without
changing the note format:

```markdown
---
anchors:
  - src/scaler.rs#scale_servings
run: 20260412T183000Z-a1b2c3
brief: add-serving-scaler
---

# Round scaled servings to quarter-cup steps

Quarter-cup increments match standard kitchen measuring tools without losing
recipe balance.
```

When no anchor on a decision resolves, `record` writes no note file and lists
the decision as skipped under the record's `Notes` heading with its original
anchors and drop reasons. The notes directory is created lazily only when at
least one decision has a surviving anchor, so runs where every anchored
decision is skipped leave no stray empty folder behind and emit one `Notes`
heading in the record. If no integrated commit is recorded or its git tree
cannot be read, note writing is skipped with the cause recorded.

Different sprints or similarly worded decisions can produce identical titles,
so filename allocation never overwrites an existing note file. When a target
neither configures a `planning` section in its target manifest nor already has
the default planning directory in its checkout, `record` skips note creation
without invoking git rather than creating unexpected directories and records
the skip reason on the run record. Record notices summarize the written note
count and append counts for dropped anchors on written notes and skipped
decisions whenever non-zero; when no integrated commit is available or
readable, a notice states that no notes were written and gives the reason.
Written note metadata, dropped-anchor lists, skipped decisions, and skip
reasons are persisted in run pins so JSON and Markdown run records rebuild
deterministically from saved run state alone (see
[sprint.md#the-record](sprint.md#the-record)).

| Behavior | Rule |
| :--- | :--- |
| Trigger | Runs during `record` only after acceptance and integration; stopped or unintegrated runs emit no notes, and decisions without `anchors` never create notes |
| Anchor validation | Queries git's object store at the integrated commit (recorded integration target, else integration head, else last recorded commit SHA) instead of the working tree, reusing one tracked-file presence map and cached blob reads per record pass. Rejects paths or globs matching no tracked file, symbols attached to a glob, and symbols absent from the file |
| Filtering and skipping | Written notes keep only resolving anchors while omitted anchors appear beneath the note in the record with each drop reason; decisions with zero resolving anchors write no file and appear as skipped under `Notes`; missing or unreadable integrated commits skip note writing with the cause recorded |
| Destination | Target checkout planning area using configured `planning.root` and `planning.notes` (never the run worktree); created lazily only when at least one decision has a surviving anchor; skipped without invoking git and with a recorded reason when the target neither configures `planning` nor already has the default planning directory in its checkout |
| Filename slug | Lowercase hyphenated slug of the decision text capped at `64` characters, preferring a hyphen boundary of at least `16` characters, falling back to the brief identifier or `note` when no alphanumeric characters remain |
| Collisions | Never overwrites an existing Markdown file; appends sequential numeric suffixes starting at `-2` (`<slug>-2.md`, `<slug>-3.md`, and so on) |

### Anchor-resolution interfaces

The internal anchor-validation routine shared by `limen notes check` and the
record stage returns both concise failure reasons for record bullets and
prefixed diagnostics for CLI checks through these interfaces:

| Interface | Signature / Shape | Default and behavior |
| :--- | :--- | :--- |
| `notes.resolveAnchors` | `({ string }, { string }, (string) -> string, { [string]: boolean }?) -> ResolvedAnchors` | Partitions a decision's anchor strings into `kept` and `dropped` against a tracked file list and file-reading callback using the same rules as `limen notes check`. When the optional tracked-file presence map is omitted, builds one from the tracked file list |
| `notes.DroppedAnchor` | `{ anchor: string, reason: string }` | Pairs one rejected anchor string with its concise validation failure reason |
| `notes.ResolvedAnchors` | `{ kept: { string }, dropped: { DroppedAnchor } }` | Holds the surviving `kept` anchor strings and rejected `dropped` anchor entries returned by `notes.resolveAnchors` |

A writer review stage to edit generated notes before saving them, repairing
existing notes that hold unresolvable anchors, a retrofit workflow to extract
over-limit code comments into anchored notes, and representing sprint-generated
notes as typed document kinds through a planning pack are not built yet.

## Comments and comment baselines

The `comments` gate prevents rationale and planning references from creeping
into source files. Only Rust and Luau source files are analyzed; files in other
languages are skipped by comment parsing, gate enforcement, and baseline
reporting. Any comment line added ahead of `base` in Rust or Luau cannot name a
milestone, sprint, step, or ADR (or match the commit policy's
`planning-references` rule), and an added comment line cannot leave a block
longer than the active cap set by the pack's `policies.comments` across all
three comment categories: `implementation-lines`, `module-lines`, and
`doc-lines` (see [packs.md#the-comment-policy](packs.md#the-comment-policy)).
Shared comment-policy helpers live in `src/notes/`, keeping pack validation,
`limen notes baseline`, and the external `comments` check script aligned on one
implementation.

Comment parsing classifies lines into three categories:

- **Implementation comments:** Regular comments inside code, capped when
  `implementation-lines` is active.
- **Opening module headers:** A file's opening comment block before any code,
  capped when `module-lines` is active. In Rust, inner doc comments (`//!`,
  `/*! */`) and ordinary comments starting a file count as module headers,
  whereas an opening outer doc comment (`///` or `/** */`) before any code or
  inner comment stays classified as an item doc comment because it documents the
  following declaration rather than the enclosing module. In Luau, leading file
  pragmas beginning with `--!` followed by a letter (such as `--!strict` or
  `--!native`) are excluded from parsed comments and from opening module
  headers, even when separated from the header by a blank line, because
  compiler directives are not module prose and should not consume the header
  budget or keep a following opening block from counting as a module header.
- **Doc comments:** `///`, `//!`, `/** */`, and `/*! */` in Rust, and `---` in
  Luau, capped when `doc-lines` is active. By default, `doc-lines` checks only
  non-public declarations so internal rationale does not migrate into private
  doc comments while public API reference material stays uncapped; setting
  `public` to `true` on `doc-lines` caps public declarations as well.

Neither doc comments nor module headers may name a plan.

### Public declaration boundaries

To keep comment checking fast with no extra parser dependencies, `doc-lines`
identifies public declarations through lightweight line-level heuristics rather
than a full syntax parser. These heuristics cover standard Rust and Luau export
patterns while leaving clearly bounded edges for unconventional exports.

| Language | Counts as public | Counts as non-public |
| :--- | :--- | :--- |
| Rust | A doc block whose first non-blank line after any intervening bracketed attributes starts with unrestricted `pub` followed by whitespace. Attribute scanning tracks multi-line bracket nesting while skipping string literals and end-of-line comments | Private declarations and visibility-restricted forms such as `pub(crate)` or `pub(super)` |
| Luau | A doc block whose first non-blank line after optional `@` attributes is an `export type` or a function on the module's returned table (via dot, colon, or dotted field assignment). The returned table is detected from unindented top-level `return` statements of a non-keyword identifier (with optional comment, type cast, or semicolon) or a `table.freeze` call wrapping that identifier; when multiple unindented top-level returns appear, the last one determines the exported table | Local functions, non-exported types, functions on tables other than the returned module table, non-function values assigned to the returned table, and all doc blocks when a file returns an anonymous table literal or arbitrary expression |

### Gate enforcement and baselines

The `comments` gate inspects only newly added comment lines in modified or
untracked Rust and Luau files (skipping other languages and `.limen/`), so
untouched pre-existing over-limit blocks continue passing even when unrelated
lines in the same file change. Adding even one line to an existing comment
block subjects the entire resulting block length to its applicable cap. Each
offending block fails at most once, anchored at its first added line, naming
its location, size, and cap while advising the author to relocate rationale
into a note. Passing runs summarize active caps, or note that no comment block
cap is configured when none of the three length rules is active and no planning
vocabulary appears.

`limen notes baseline` reports what a target already contains in Rust and Luau
files, counting planning references, block totals, length bands, and over-limit
tallies separately for doc comments, module documentation, and implementation
comments. Baseline reporting reflects the target's resolved comment policy,
printing no limit for any category lacking a configured cap and counting only
non-public doc blocks toward the doc over-limit tally whenever `doc-lines` is
configured without `public` enabled. A retrofit workflow for relocating
pre-existing over-limit comment blocks into notes is not built yet.

### Comment-policy interfaces

| Interface | Signature / Value | Default and behavior |
| :--- | :--- | :--- |
| `comments.MODULE_LINES` | String constant | Always evaluates to `"module-lines"`, naming the check identifier for opening module headers |
| `comments.DOC_LINES` | String constant | Always evaluates to `"doc-lines"`, naming the check identifier for doc comments |
| `comments.limits` | `(policy?: Policy) -> Limits` | Returns an empty record when the policy is absent or has no active length rules; returns optional `implementation`, `module`, and `doc` numbers plus optional `docPublic` boolean (`false` whenever `doc-lines` omits `public`) |
| `comments.limit` | `(policy?: Policy) -> number?` | Wrapper around `comments.limits` returning the active `implementation-lines` cap, or `nil` when no active implementation cap is configured |
| `comments.publicDocBlocks` | `(path: string, text: string, lines: CommentLine[]) -> map` | Returns a map of doc block identifiers attached to public declarations, or an empty map when the language is unsupported or no doc blocks exist |
| `comments.findings` | `(path: string, text: string, added: map, limits?: number \| Limits, vocabulary: string[]) -> string[]` | Returns violation message strings; applies no length caps when the fourth argument is `nil`, caps implementation blocks alone when given a bare number, or applies all active caps from a `Limits` record |
| `comments.validate` | `(policy: Policy) -> string[]` | Returns an empty list when every rule is valid, or diagnostic strings whenever a rule names an unrecognized check, supplies an invalid line threshold, or uses a misplaced or non-boolean `public` flag |
