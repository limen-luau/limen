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

An anchor is a file path, a glob, or `path#Symbol`. Symbols are located from
language declarations:

- **Rust:** `fn`, `struct`, `enum`, `trait`, `impl`, `mod`, `const`, `static`,
  and `type`.
- **Luau:** `function`, `local function`, `local Name =`, and `export type`.

`jig notes check` fails whenever an anchor matches nothing, catching renamed or
moved symbols instead of letting notes go stale.

During a sprint, a client receives the notes anchored to files its role may
read inside its work packet, and the packet lists `jig notes for` so the client
can query the notes on any individual file. Nothing is written into the target
repository to deliver notes.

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
`jig notes baseline`, and the external `comments` check script aligned on one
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
untracked Rust and Luau files (skipping other languages and `.jig/`), so
untouched pre-existing over-limit blocks continue passing even when unrelated
lines in the same file change. Adding even one line to an existing comment
block subjects the entire resulting block length to its applicable cap. Each
offending block fails at most once, anchored at its first added line, naming
its location, size, and cap while advising the author to relocate rationale
into a note. Passing runs summarize active caps, or note that no comment block
cap is configured when none of the three length rules is active and no planning
vocabulary appears.

`jig notes baseline` reports what a target already contains in Rust and Luau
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
