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
back into source files. Any comment line added ahead of `base` in Rust or Luau
cannot name a milestone, sprint, step, or ADR (or match the commit policy's
`planning-references` rule), and an added implementation comment cannot extend
a block beyond the length set by the pack's comment policy. Shared
comment-policy helpers live in `src/notes/`, keeping pack validation,
`jig notes baseline`, and the external `comments` check script aligned on one
implementation.

Doc comments (`///`, `//!`, `/** */`, and `/*! */` in Rust; `---` in Luau)
document an API and have no length limit. A file's opening comment block before
any code documents the module, like `//!` in Rust, a top-of-file docstring in
Python, or a comment preceding Go's `package` line, and likewise has no length
limit. Neither doc comments nor module headers may name a plan.
`jig notes baseline` reports what a target already contains, counting planning
references and block lengths separately for doc comments, module documentation,
and implementation comments.
