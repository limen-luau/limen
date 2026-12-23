# A sprint

A sprint executes one brief on one target through `workflows/sprint.json`:

```sh
lune run limen work start <brief> [--policy chained]
lune run limen run sprint --input brief=<brief> --launcher claude-code [--input model=<model>] [--policy chained]
```

`limen work start` opens a run and prints the packet for its first agent node so
any agent client can work it through `limen work`. `limen run sprint --launcher`
starts a configured client automatically for each agent node.

## The brief

A brief is a Markdown file whose YAML front matter pins what the work runs
against, with `budget` and `allow` written as JSON:

```markdown
---
id: add-serving-scaler
target: recipe-box
role: engineer
base: main
workflow: sprint
budget: { "usd": 1, "turns": 20 }
allow: ["npm test"]
---

# Scale recipe servings automatically
```

The `# title` comes first after the front matter, and every brief requires one.
`id` uniquely names one unit of work; a brief whose `id` already matches a
record anywhere under the target's records directory (at the top level or
inside a nested subdirectory) is refused.

Core brief parsing validates only the seven fields needed to run work
(`allow`, `base`, `budget`, `id`, `role`, `target`, and `workflow`) so
execution stays independent of any planning methodology. Malformed core fields
fail parsing and report the offending field. Every other front matter entry
passes through without core validation and is preserved as string data in
`Brief.extra`, letting planning packs attach and validate custom metadata
fields on briefs. The brief Markdown parser (`markdown.parse`) accepts front
matter keys containing letters, digits, underscores, hyphens, and periods,
trims surrounding single or double quotation marks from single-line values, and
joins indented continuation lines into one newline-separated string so
hyphenated, dotted, and multiline pack metadata survives parsing intact.
Parsing indented multiline front matter values into structured arrays or nested
objects for extra brief fields is not built yet.

| Interface / Field | Signature / Shape | Default and behavior |
| :--- | :--- | :--- |
| `brief.parse` | Accepts a brief Markdown string and returns an optional parsed `Brief` plus a list of validation issue strings | No defaults for the seven required core fields (`allow`, `base`, `budget`, `id`, `role`, `target`, and `workflow`); stores every unowned front matter entry untouched in `Brief.extra` (empty map when none appear) |
| `Brief.extra` | Read-only string-to-string map on a parsed brief | Empty map when a brief contains only core-owned front matter fields; holds every non-core front matter entry as string data without core validation |
| `markdown.parse` | Accepts a Markdown source string and returns a parsed `Page` holding title, front matter map, ordered blocks, and code fences | Front matter map defaults to empty when no front matter block is present; captures keys containing letters, digits, underscores, hyphens, and periods, trims surrounding single or double quotes on single-line values, and strips leading and trailing whitespace on indented continuation lines before joining them with newline characters (stopping at blank or unindented lines) |

Every brief has six sections: `Read`, `Scope`, `Deferred`, `Traps`,
`Done when`, and `Flag`. Every fenced `sh` block under `Done when` is a command
the work must pass, executed with the target's environment in the role's
workspace: directly in the worktree for unrestricted roles, or inside a silo of
the files the role may read (which is a git repository containing only those
files, so commands calling `git` work there too). Brief `Done when` commands
are mandatory even when a target defines standing `checks`. Before any client
starts, `preflight` runs each `Done when` command on the unchanged base (target
standing checks do not run during preflight), where normal commands must pass.
A command that only the change can make pass, such as a test for new behavior,
uses `fail-to-pass` on its fence and must fail on the base instead:

````markdown
```sh fail-to-pass
node -e "const { scale } = require('./src/scaler'); if (scale(2, 4) !== 4) process.exit(1)"
```
````

A project with pre-existing findings, such as lint or type errors, can mark a
command `no-worse` and print the finding count on the last line of standard
output. Preflight records the base count, and the work passes when its count is
no higher, regardless of exit code. Both numbers appear in the gate summary and
run record. A `no-worse` command whose output does not end in a number stops
the run at preflight:

````markdown
```sh no-worse
grep -r TODO src | wc -l
```
````

`Flag` lists questions the work must answer before finishing. Each bullet item
(with any indented continuation lines) is one flag; a section with prose and no
list counts as one flag; an empty section raises none. The implementing client
answers each flag in its commit plan (see
[The commit plan](#the-commit-plan)), and the record displays each answer under
its flag.

`allow` lists the only shell commands the client may run, forbidding any git
command that writes. The packet lists them, and launchers that support command
allow lists (such as Claude Code and Antigravity) enforce exact matching
against them. The workflow fills the implementing node's budget from the
brief's `budget`, capping spend with `usd` and optionally turns with `turns`.
`limen brief validate` reports any missing field or section.

`limen brief check <brief> --target <id, target file, or project directory>`
validates a brief against its target without starting a run. Relative paths
resolve from the working directory, matching `limen run` and `limen work start`. It
fails when the brief names a different target, a role absent from the target's
pack or owning nothing in the target, a base commit missing from the checkout,
an invalid workflow, an empty or git-writing `Done when` block, or an `id`
that already matches a record anywhere under the target's records directory
(whether at the top level or inside a nested subdirectory). It also prints
non-failing notices when a brief is not in `queued/` or `active/`, when a
`Done when` command is absent from `allow`, when `budget` equals or exceeds the
workflow ceiling, or when `base` will be fetched from a remote first.

## Where briefs and records live

Each target keeps its own planning directory inside its checkout, declared in
its target manifest with these defaults.

| Field | Default | Holds |
| :--- | :--- | :--- |
| `planning.root` | `.artifacts` | Root planning directory, relative to the checkout |
| `planning.briefs` | `briefs` | `queued/` and `active/`, each holding briefs named `<id>.md` |
| `planning.records` | `records` | Completed records written flat as `<id>.md` at the top level (lookup, enumeration, and duplicate checks also scan nested subdirectories) |
| `planning.notes` | `notes` | Anchored rationale notes, including sprint-generated notes written on integration (see [notes.md](notes.md)) |

A brief starts in `queued/` and moves to `active/` when its run begins. A run
that integrates consumes the brief and writes its record directly inside
`records/` as `<id>.md`, holding the brief verbatim. Keeping newly written
records flat avoids methodology-specific folder grouping in core storage, while
recursive lookup and enumeration keep existing records organized in
subdirectories discoverable for listing and duplicate-identifier checks without
requiring migration. Any run that stops, fails, or is answered `stop` returns
the brief unchanged to `queued/` and leaves its record in the run directory as
`record.md` so the brief can run again. Projects should have git ignore their
planning root.

Record lookup and enumeration operate over a minimal read-only directory lookup
interface (`planning.LookupTools`) and require only a brief identifier rather
than a full parsed brief or write-capable filesystem tools.

| Interface | Signature | Default and behavior |
| :--- | :--- | :--- |
| `planning.LookupTools` | Read-only capability interface requiring `isFile(path) -> boolean`, `isDir(path) -> boolean`, and `listDir(path) -> string[]` | No default; callers must supply all three callbacks |
| `planning.recordsDir` | Accepts a checkout path string and a planning `Layout` | No default; returns the normalized path string to the target's records directory |
| `planning.record` | Accepts a checkout path string, a planning `Layout`, and any object providing a read-only `id` string | No default; always returns the flat Markdown record path directly inside the records directory |
| `planning.records` | Accepts `LookupTools`, a checkout path string, and a planning `Layout` | Returns an empty list when the records directory does not exist; otherwise returns lexicographically sorted path strings for every flat and nested Markdown record, matching the `.md` extension case-insensitively |
| `planning.findRecord` | Accepts `LookupTools`, a checkout path string, a planning `Layout`, and a brief identifier string | Returns `nil` when no matching record exists; checks the flat top-level location first before scanning subdirectories in sorted order (inspecting each directory's direct children before recursing deeper) and returns the first matching record path |

## The run

| Node | Does |
| :--- | :--- |
| `brief` | Reads the brief, resolves the target (walking upward from the brief for the closest `.limen/limen.json` and falling back to `targets/` by id), verifies that the target `id` matches the brief's `target`, rejects any brief `id` that already matches a record at the top level or inside a nested subdirectory of the target's records directory, records the resolved target location on the run, and moves the brief to `active/` |
| `worktree` | Resolves the target worktrees root via the environment lookup (`~/.limen/worktrees/<target-id>/<run-id>` by default using `USERPROFILE` then `HOME`, or checkout-relative `target.worktrees` with `{id}` expanded), creates missing parent folders, and creates a git worktree of the target at the brief's base on a `limen/<id>` branch (failing without creating anything when both home variables are unset or blank and `target.worktrees` is omitted); if the target declares a `fetch` remote, fetches first and branches from the remote's commit for `base` |
| `setup` | Runs the target's setup steps in the worktree (filtering `paths` steps by tracked files owned by the brief's role) and records git-ignored outputs in the run's setup pin for reuse in role workspaces |
| `preflight` | Runs each `Done when` command on the unchanged base in the brief role's workspace and stops before any client starts if expectations fail (target standing checks do not run during preflight) |
| `implement` | Agent session as the brief's role with its `allow` list and `budget` (`allowNoChange` omitted, so closing untouched without a commit plan fails); judged by `commands`, `ownership`, `paths`, `comments`, and `plan` |
| `commit` | Commits from the client's commit plan (or accepts a clean `nothing` plan), deletes the spent plan, and verifies that at least one commit exists ahead of base on the run branch with no modified or untracked files outside `.limen/` |
| `condense` | Agent session as the brief's role in a folder holding only its `inputs`, the diff, and the brief, producing a `change-facts` handoff (version `0.2.0`, whose decisions may carry code anchors) judged by `anchors` and `clearance`, with decision anchors stripped before `clearance` and delivery to `document` |
| `document` | Agent session as `technical-writer` with `allowNoChange: true`, given the handoff and no earlier node records (`history: "none"`) while reading persisted run state for any recorded worktree before deriving the default location; judged by `paths` and `document-plan` |
| `commit-docs` | Commits from the writer's plan (or completes cleanly with no new commit when the worktree is untouched, with or without a commit plan file, because the upstream `document` node sets `allowNoChange: true`), deletes the spent plan when present, verifies that at least one prior commit exists ahead of base with no uncommitted edits outside `.limen/`, and routes to `commit-rules` on pass or `review` on failure |
| `commit-rules` | Gate checking every non-merge commit ahead of base against the composed commit policy; routes to `review` on both pass and fail |
| `review` | Human node to accept, revise, or stop; under `--policy chained`, accepts automatically when all gates passed |
| `integrate` | Applies the target's integration strategy to move accepted work toward the target's base branch |
| `record` | On integration, validates each anchored decision against tracked files and blobs in git's object store at the integrated commit, writes one Markdown note per decision with at least one resolving anchor into the target checkout's notes directory (creating the folder lazily, omitting broken anchors, skipping decisions with zero resolving anchors, and skipping note creation with the cause recorded when no planning folder exists or no integrated commit is readable), pins written notes, dropped anchors, skipped decisions, and skip reasons, writes the run record into the target's planning (or into the run directory otherwise), retires the run's worktree (backing up uncommitted changes into `runs/<id>/uncommitted/` when dirty), and deletes its `limen/<id>` branch if its tip is already contained in base |

Any node that fails for good routes to `review`. `record` is the workflow's
`finally` node, guaranteeing every run ends with a record. Failed `setup` or
`preflight` stops the run before any client spends money. Every command run
during `setup`, `preflight`, `commands`, and command-list gates records full
verbatim stdout and stderr in `logs/<node>-<attempt>-<n>.log` inside the run
directory (see [workflows.md#command-logs](workflows.md#command-logs)).
`limen run --resume <id> --stop` closes a waiting run through `record` the same
way.

### Recheck, retry, and send-back

`limen run --resume <id> --recheck <node> --note <why>` re-runs every check of a
failed agent node on its workspace as it stands, with no new attempt, client,
or spend. Use it when a check or environment was at fault rather than the
agent's work. It is refused unless the run is paused, the node's last attempt
failed a check (rather than timing out or exhausting budget), and the workspace
matches how that attempt left it. Each attempt close records the workspace
commit, changed files, and a hash of those changes; if an attempt record lacks
a saved fingerprint, recheck compares the files its checks found changed and
notes that in the record. If all checks pass, the run proceeds to the node's
`next`; otherwise it stays paused. Either way, the record logs the recheck with
who requested it, the note, the Limen commit it ran at, and before-and-after
check results.

`limen run --resume <id> --retry <node> --note <why>` opens a new visit of a
failed agent node from the question its failure led to, for work cut short by a
denied command or transient error. Its first attempt numbers past the node's
last attempt, carries the previous findings and the note (naming who gave it
and the target node), and obeys visit limits, retry limits, and spend ceilings.
Because a retry note records no originating review, it applies strictly to that
named target node and clears once the first agent opens. Passing `--launcher`
starts the client immediately. It is refused unless the run waits on a person,
the node's last visit failed, and nothing other than that node's own checks
passed afterward. The record logs the retry on the question entry with who
asked, the note, the Limen commit, and the opened attempt.

`limen run --resume <id> --note "<message>"` steers an active agent node paused
waiting for a client, such as after a stopped or timed-out session. Given
non-blank text, it opens a fresh attempt on that node while keeping all
uncommitted edits and untracked files in the worktree intact, logs an
`attempt.noted` event immediately before `attempt.started`, embeds the message
in the new packet under the same earlier unaccepted attempt heading and sender
attribution style used for review send-backs, and launches any named or
remembered client against that fresh attempt. The note applies exclusively to
that single attempt without carrying into later retries or downstream nodes,
and opening the attempt enforces normal attempt-opening and budget checks.
Resuming without `--note` continues the open attempt without opening another or
logging `attempt.noted`; standalone notes are refused without mutating run
state when the run is finished, stopped, or waiting on a person, when the note
text is blank, or when combined with `--stop` or a client closing a node.
`--retry` applies only to runs awaiting a person and refuses agent nodes
awaiting a client (see
[workflows.md#resuming-an-agent-node-with-a-note](workflows.md#resuming-an-agent-node-with-a-note)).

Answering a review with a looping option such as `revise` and non-blank
`--note "<text>"` carries that guidance through the entire reopened cycle,
surviving unchanged across intermediate deterministic and gate nodes (`commit`,
`commit-docs`, `commit-rules`, and checks) so every agent node on the path back
to that review sees why the work was sent back. In a sprint, sending work back
to `implement` delivers the note to `implement`, `condense`, and `document`,
with each packet naming who wrote the note, which node received the send-back,
and which review initiated it so downstream agents understand why they received
guidance addressed to an earlier stage. Omitting `--note` or passing blank text
routes to the review's configured revise target without carrying a message;
forward choices such as `accept` record any note beside the answer without
passing it to downstream agents, entering any human review or stopping the run
clears the carried message, and `record` (the `finally` node) never receives
it.

Adding `--to <node>` to `--answer <option>` sends a run back from a human
question to a specific earlier agent node that has already run, overriding the
workflow's default target for that send-back answer. The answer must be one
that loops back to the question, and the run must wait on a person rather than
a client. The chosen node opens a new visit, every downstream node and gate
runs again, and any non-blank note travels to every agent node executed before
the next review. Choosing a node earlier than the workflow's default can affect
work built by later nodes; the record records the answer, target node,
reviewer, and note (rendering as `revise to document, answered by ...`).
Automated policies never send a run back or attach carried messages.

When a human send-back note quotes commands outside the run's permitted
command list, Limen prints an advisory warning listing the disallowed commands
alongside the permitted alternatives, appends an `answer.warned` event to
`events.jsonl` right after `answer.given`, and renders it under `Warnings` in
`report.md` without blocking the transition or withholding the note (see
[workflows.md#send-back-command-warnings](workflows.md#send-back-command-warnings)).
Reopened non-handoff agent packets at packet version `9` or later also include guidance
under their commands listing explaining that commands outside the list are
rejected by the client and instructing the agent to note that in its commit
plan instead of halting.

When a node opens after earlier visits already committed plans, its packet
lists those commits under "Already committed" and instructs the agent to commit
only new changes made on top of them. Unless the agent node sets
`allowNoChange: true`, an empty `commits` list requires a non-empty `nothing`
reason on a clean worktree (see [The commit plan](#the-commit-plan)).

## Clients

Agent nodes do not hardcode a client. Reaching an agent node, the run writes
the attempt's packet into the run directory and pauses, just as at a `human`
node. Whenever the attempt has an existing workspace directory on disk (a
worktree, handoff directory, or silo), Limen also writes the rendered packet to
`.limen/local/run/packet.md` inside that workspace and ensures git ignores the
enclosing `.limen/` metadata folder. Because long packets carrying embedded
guides can exceed command-output display caps in automated clients, causing
truncation or blocked paging attempts, materializing the packet in the
workspace lets a client's file-reading tool retrieve the entire document
intact.

Launched clients receive a shared prompt built by `launch.prompt` directing
them to open `.limen/local/run/packet.md` with their file-reading tool and follow
its instructions, with `limen work show` as the fallback if file access fails.
All launchers share that prompt builder and the relative packet path constant
(`workflow.PACKET` and `launch.PACKET`) without per-client launcher changes,
and any launcher lacking file-reading support relies on the `limen work show`
fallback. On every new attempt, Limen refreshes `.limen/local/run/packet.md` so
retries include rejection feedback from failed checks, replacing the earlier
copy in a reused worktree or writing a fresh copy inside a newly allocated
silo. Because `.limen/` is self-ignored by git and excluded from ownership and
path-boundary checks, creating or reading `.limen/local/run/packet.md` keeps the
working tree clean and never registers as work output.

The packet is plain Markdown containing the role, workspace, brief sections,
notes anchored to readable files, embedded Markdown guides from `reads.pack`,
the target's composed pack layers, and seated packs, any incoming handoff, any
active reviewer send-back, retry,
or client resume note, allowed commands, checks with their claims (using a gate
node's declared `claim`, built-in claims for built-in gates, or a generic
exit-zero fallback for script gates without `claim`), output file locations for
the commit plan or handoff, and the finishing command. It names no client and
no client-specific tools. Rendering deterministically from `packets/*.json`,
`.limen/local/run/packet.md` and `limen work show` emit identical bytes matching
the hash in `awaiting.json`, and `limen work show` prints the packet verbatim for
manual sessions as well as serving as the launched-client fallback. Packets are
written whole without trimming or dividing oversized content; shortening or
splitting long packets across multiple documents is not built yet.

`limen work done` closes the node: Limen gathers what the client left, runs the
node's checks, commits or validates outputs, records the visit, and advances
the workflow. It then prints what comes next: the same node with feedback if a
check failed and retries remain, the human question to answer, the final run
status, or an instruction to stop when the next node belongs to a fresh client.
An invalid handoff fails schema validation before closing, naming the field and
keeping the node open. `--note "<text>"` attaches a note for reviewers; the
packet's Commands section documents the flag and every character forbidden
inside it.

`limen work show` with no run argument finds the run whose open workspace matches
the current working directory. `limen work files <run> [<folder>]` lists paths
the node's role may read inside its workspace in sorted order from the root (or
filtered to `<folder>`), never listing forbidden files or read-only
`environment` files present for builds. In siloed workspaces, it includes files
inside provided git-ignored setup outputs without requiring an owning role
whenever a target read pattern reaches them literally, keeping unreached
outputs hidden (see
[Isolated workspaces and copy-back](#isolated-workspaces-and-copy-back)).
`limen work remove <run> <path>...` deletes files or folders inside the open
workspace for write-capable nodes, providing deletion for hardened clients
whose file tools only edit and write (moving a file is writing the new copy and
removing the old path). It refuses paths leaving the workspace, absolute paths,
`.git`, and `.limen` or anything inside it; ownership of removed paths is judged
by the `ownership` gate. `limen work resume <run>` continues a run waiting on a
person (`--answer <option>`) or interrupted mid-way. Work subcommands that
forward a note also resolve and attach the operator's sender identity.

### Embedded guides

Because agents work inside isolated workspaces where external pack folders may
be inaccessible, packets embed role Markdown guides listed in a role's
`reads.pack`, pack guides declared in `guides` across the target's composed
pack layers, and active Markdown guides declared in `guides` by packs seated
for the target directly into context:

- **Role guides (`reads.pack`):** Before opening a packet or session, each
  entry in `reads.pack` (defaulting to empty) resolves across active pack
  layers, including project-local packs with higher layers overriding lower
  ones at the same pack-relative path. Both literal paths and `*` / `?`
  wildcards are supported. Matches within a wildcard sort lexicographically,
  and duplicates across entries appear once in encounter order. Every literal
  path must exist in at least one active pack layer, and every wildcard must
  match at least one file; missing entries or unmatched wildcards fail node
  opening before writing a packet or starting a session, naming the role, pack,
  and unresolved entry. Only files ending in `.md` or `.markdown`
  (case-insensitive) are embedded; non-Markdown entries are checked for
  existence and excluded from rendering.
- **Target pack guides (`guides`):** Every agent step (coding sessions, siloed
  writing, and handoffs) receives all guides declared in `guides` across the
  target's composed pack layers, including any active personal layer on the
  target. Target pack guide collection is generic across all pack layers with
  no pack-specific rules: higher layers override lower ones by guide
  identifier, and a project that replaces a lower layer's role still inherits
  lower-layer guides. Because `base` declares a `reuse` guide (advising authors
  to use existing helpers first, wait for a third similar case before
  abstracting, and explain deliberate duplication in handoffs), every session
  and handoff packet for a target extending `base` contains a `Guides` section
  and at least one entry in `sources.guides` even when the role lists no
  Markdown files and no extra packs are seated.
- **Seated pack guides:** Every agent step (coding sessions, siloed writing,
  and handoffs) receives all active guides from each pack seated for that
  target, loaded without personal user layers so individual overrides cannot
  leak into project-seated guidance (see
  [packs.md#seated-packs](packs.md#seated-packs)). Extending layers reusing a
  guide identifier override the earlier entry in place, and seat `off`
  exclusions filter after layer composition so disabling an identifier
  suppresses whichever layer's definition prevailed without exposing shadowed
  lower-layer text. Because opening an agent packet loads seated packs
  immediately, seat errors such as pinned version mismatches, missing guides,
  or unknown `off` exclusions abort before the agent session begins; version
  drift occurring after packet creation is still rejected during post-work
  command checks.
- **Ordering, deduplication, and normalization:** Role guides, target pack
  guides, and seated guides are embedded verbatim with no truncation,
  converting CRLF line endings to LF and stripping trailing newlines. Embedded
  guides appear under a level-2 `Guides` heading between the task section and
  the handed-over section in fixed order: role guides first, each under a
  level-3 heading naming its pack-relative path; composed target pack guides
  next, in bottom-to-top layer order, each under a level-3 heading combining
  the owning layer pack identifier, a slash, and the guide identifier
  (`<pack>/<id>`); and seated guides last, in seat-key and manifest order, each
  under a level-3 `<pack>/<id>` heading. Deduplication omits any duplicate
  guide matching a role guide by pack and file, matching another target pack or
  seated guide by pack and guide identifier or file, or coming from a seated
  pack that is already one of the target's composed pack layers when that guide
  identifier is already present. An unrelated seated pack outside the target's
  pack layers may declare the same guide identifier as a target pack layer
  without suppression, and both guides appear under their respective
  `<pack>/<id>` headings. Combined seated guide byte size
  (`sources.seatedGuidesBytes`) totals seated pack guides alone (excluding
  target pack guides) and appears only in structured packet provenance, never
  inside rendered Markdown. When zero role guides, zero target pack guides, and
  zero active seated guides exist, the `Guides` section is omitted.
- **Clearance interaction:** Embedding a guide in a receiver role's packet does
  not cause `clearance` to reject a handoff that avoids repeating restricted
  terms from that guide.

On-demand guide loading, enforcing a byte or token budget on embedded guides,
scoping seated guides to specific agent roles, parameterizing seated guide text
from seat settings, a provenance byte-count summary for target pack guides
parallel to `sources.seatedGuidesBytes`, and printing combined guide byte
totals inline in rendered Markdown are not built yet.

### Packet rules and versioning

Packets express two validation rules in plain English derived directly from the
modules owning the underlying limits (`launch.ANYTHING` and `clearance.RUN`,
which is `8` words):

- **Finishing command `--note` characters:** The Commands section documents
  `--note` and lists every prohibited character computed from `launch.ANYTHING`
  by `launch.forbids`. `launch.forbids` parses negated bracketed character
  classes (returning an empty list and omitting the prohibited-character clause
  if that syntax is absent). Matching pairs for parentheses, braces, angle
  brackets, square brackets, and line breaks group under one name when both
  members appear, while lone members keep individual names. Common punctuation
  and escaped tab, newline, and carriage return characters map to English
  labels, with unmapped characters rendered in double quotes. Hyphens and
  non-whitespace escapes are treated as literals rather than regex ranges or
  shorthands.
- **Clearance verbatim-copy guidance:** Handoff nodes guarded by `clearance`
  instruct the agent not to repeat `clearance.RUN` consecutive words from
  material hidden from the recipient, generated by `clearance.copyRule` (using
  singular wording for `1` and plural for any other count, with generic hidden
  input examples). Non-handoff and unchecked handoff nodes omit this guidance.
  At packet open, check membership inspects each configured check's runner name
  for `clearance`, storing `false` explicitly when absent so workflow overrides
  that remove `clearance` suppress the rule cleanly; fallback rendering checks
  by check identifier and claim text.
- **Handoff decision-anchor guidance:** Whenever a handoff node's configured
  schema defines decision anchors (such as `change-facts` version `0.2.0`),
  the packet automatically includes instructions asking the sender to supply
  relative path, glob, or symbol anchors on code-explaining decisions and omit
  them on other decisions, while still forbidding file paths elsewhere in the
  handoff. Inspecting the schema keeps packet rendering reusable for handoff
  formats that do not carry code anchors.
- **Exact-form command invocation:** Packets at version `10` or later, or with
  an unspecified version, print each brief-permitted command verbatim on its
  own indented line without bullets or backticks for direct copying, alongside
  a client-neutral notice instructing agents to invoke commands strictly as
  printed from the workspace root because alternate slash styles, invocation
  operators, or directory changes are rejected. The exact-form notice appears
  even on packets that list only built-in workflow commands because built-in
  commands are equally subject to literal client matching, and its wording
  avoids naming any client, tool, or shell. For byte-for-byte replay fidelity,
  stored packets pinned to version `9` or earlier keep bulleted command
  formatting and omit the exact-form directive.

The packet format version (`nodes.PACKET`) is `11`. Opened packets record
`noteForbids` (the active `launch.ANYTHING` pattern), `handoff.clearance` on
handoff nodes (`clearance.RUN` when guarded by `clearance`, or `false` when
absent), optional `guides` when role Markdown guides resolve, optional
`packGuides` when composed target pack layers declare guides, optional
`seatedGuides` when active seated guides apply, optional `told` when
an active send-back, retry, or client resume note applies (carrying sender
identity `by`, message text `note`, optional target node id `to`, and optional
originating review id `from`), and a top-level `sources` object holding provenance for
every assembled part (see [Packet provenance](#packet-provenance)). Stored
version `10` packets render identically without target pack guides or seated
guides. When `told`
is absent, `nodes.render` omits the reviewer-note section. When `told` is
present, `nodes.render` formats the reviewer-note line with both target node
and originating review when both `to` and `from` are set, with target node
alone when `from` is absent (such as client resume notes, retry notes, or
checkpoints without an originating review), or with single-stage wording when stored packets carry
neither `to` nor `from`. On reopened non-handoff packets at version `9` or
later or with an unspecified packet version, `nodes.render` appends one
guidance line under the commands listing explaining that unlisted commands are
rejected by the client and instructing the agent to note that in its commit
plan instead of halting, leaving initial packets, handoff packets, and version
`8` or earlier packets untouched. For replay fidelity, `nodes.render` omits
both rule clauses on stored version 1 through 4 packets unless `noteForbids` or
`handoff.clearance` is explicitly present, while version 5 and later and
unversioned packets fall back to active defaults (`launch.ANYTHING`, and
`clearance.RUN` unless checks are listed without `clearance`).

| Interface | Type / Signature | Default and behavior |
| :--- | :--- | :--- |
| `workflow.PACKET` | `string` | `".limen/local/run/packet.md"`; workspace-relative path where Limen writes each attempt's rendered packet when an existing workspace directory is present on disk |
| `launch.PACKET` | `string` | `".limen/local/run/packet.md"`; shared workspace-relative packet path used by the launcher prompt builder |
| `launch.prompt` | `(show: string) -> string` | Builds the prompt sent to launched clients, directing them to open `.limen/local/run/packet.md` with their file-reading tool and falling back to running `show` when file access fails |
| `limen work show` | CLI subcommand (`limen work show [<run>]`) | Writes the active attempt's rendered packet verbatim to stdout for manual sessions and serves as the fallback command when the workspace packet file is unreadable |
| `launch.forbids` | `(pattern?: string) -> string[]` | Defaults to `launch.ANYTHING`; converts a negated bracketed character class into readable English labels |
| `clearance.copyRule` | `(run?: number) -> string` | Defaults to `clearance.RUN` (`8`); emits singular wording for `1` and plural for any other count |
| `nodes.PACKET` | `number` | Integer packet format version (`11`), supporting embedded target pack guides and seated guides while keeping stored version `10` rendering unchanged |
| `nodes.render` | `(packet: Packet) -> string` | Renders packet data to Markdown with version-gated fallback defaults, excluding all provenance fields from `sources` (including `seatedGuidesBytes`). Renders role guides from `guides` first under level-3 path headings, composed target pack guides from `packGuides` next under level-3 `<pack>/<id>` headings, and seated guides from `seatedGuides` last under level-3 `<pack>/<id>` headings. At version `10` or later, or when the packet version is omitted, prints each brief-permitted command verbatim on its own indented line without bullets or backticks and emits the client-neutral exact-form invocation notice (even when only built-in workflow commands are present); packets pinned to version `9` or earlier keep bulleted command formatting and omit the exact-form notice. Omits the reviewer-note section when `told` is absent, formatting it with target node and originating review when both are set, target node alone when `from` is absent, or single-stage wording when neither is present. Appends one client-rejection guidance sentence beneath the commands listing on reopened non-handoff packets at version `9` or later or when packet version is unspecified, leaving initial packets, handoff packets, and version `8` or earlier packets unchanged |
| `Packet.noteForbids` | optional `string` | Set to `launch.ANYTHING` on opened packets and as fallback on version 5+ and unversioned packets; omitted on versions 1 through 4 unless explicitly set |
| `Packet.handoff.clearance` | optional `number` or `false` | Set to `clearance.RUN` when `clearance` applies and `false` when absent; version 5+ and unversioned packets default to `clearance.RUN` unless checks are listed without `clearance` |
| `Packet.guides` | optional array of guide records | Present when Markdown guides resolve from `reads.pack`, each holding a pack-relative path and text; omitted when zero role Markdown guides resolve |
| `Packet.packGuides` | optional array of target pack guide records | Present when composed target pack layers declare guides, ordered bottom-to-top by layer; each entry holds `pack`, `id`, `path`, `claim`, and `text`; omitted from packet JSON when target pack layers declare no guides |
| `Packet.seatedGuides` | optional array of seated guide records | Present when active seated guides apply to the target, ordered by seat key and manifest order; each entry holds seat key, owning layer pack identifier, guide identifier, pack-relative path, claim, and full guide text; omitted when no active seated guides exist |
| `Packet.told` | optional reviewer-note record | Absent when no active send-back, retry, or client resume message applies; holds sender identity (`by`), message text (`note`), optional target node id (`to`, set to the agent node identifier for client resume notes), and optional originating review id (`from`) |
| `Packet.sources` | provenance object | Always present on version 7 and later packets; holds provenance for workflow, target, layers, role, policies, guides, seated guide byte total, checks, seats, schema, and launcher (see [Packet provenance](#packet-provenance)) |

### Packet provenance

Packet data records (`packets/<node>-<attempt>.json`, format version `11`)
include a top-level `sources` object recording where every assembled part of
the packet came from. Rendered Markdown packets (`packets/<node>-<attempt>.md`,
`.limen/local/run/packet.md`, and `limen work show`) omit all provenance fields so
agent instructions stay focused on the task, while reviewers and external tools
can inspect the composed layer stack and detect later disk edits by comparing
stored SHA-256 digests against files on disk.

Every pack manifest, role, policy, guide, target manifest, and handoff schema
is hashed from the exact in-memory bytes read when parsing or embedding it,
preventing a race where a file changes on disk between loading its content and
computing its digest. To keep provenance records portable across machines,
pack-origin entries store paths relative to their declaring layer directory
instead of host-specific absolute paths, while each layer's absolute directory
appears once in `sources.layers` (and each seated pack's directory and layer
chain in `sources.seats`). A local viewer combines a layer's `folder` with an
entry's relative `file` to re-hash files on disk; because `sources.target.file`
and layer `folder` values reflect host locations normalized at runtime,
cross-machine viewers need local path mapping when re-hashing files outside a
pack layer.

Session packets record the workflow, target, composed pack layers, active role,
applied policies, embedded Markdown guides (role, target pack, and seated),
node checks, seated packs, and client launcher. Handoff packets include the
same shared provenance plus the handoff output schema under `sources.schema`,
omitting unused `policies`, omitting `guides` when no guides are embedded, and
omitting `seatedGuidesBytes` when no active seated guides apply. Whenever a layer, role, role layer, policy, guide,
launcher, seated pack, or seated check comes from an installed external pack
declared in `target.sources`, its provenance entry also records the normalized
`source` string and full git `commit` SHA from `.limen/limen.lock`; entries from
bundled and local packs omit both fields. Repository-sourced packet inputs that
originate outside pack layers, such as project notes and run briefs, are not
cataloged under `sources`.

- **Roles and policies:** Because roles and policies can be patched across
  multiple pack layers, `sources.role` records both the winning layer and the
  full ordered `layers` chain, and `sources.policies` maps each applied policy
  kind to its contributing layers from base upward so auditors can trace
  overrides and detect edits in any contributing file. Only policies actively
  carried by the node appear in `sources.policies`: commit rules (`commits`)
  appear on write-profile session nodes, and comment rules (`comments`) appear
  when the node carries the `comments` check.
- **Guides:** `sources.guides` lists embedded Markdown guides in packet order:
  role guides first (with each guide's winning layer), then composed target
  pack guides (each recording `id`, `pack`, `version`, layer-relative `file`,
  `sha256`, `bytes`, optional `source` and `commit` when drawn from an
  installed pack, and no `seat` field), then seated guides (adding `seat`).
  Targets extending `base` carry at least one entry in `sources.guides` from
  `base`'s `reuse` guide even when the role lists no Markdown files and no
  extra packs are seated. Non-Markdown files listed in `reads.pack` are
  verified for existence without being embedded, so their origins and hashes do
  not appear in `sources.guides`. When seated guides are embedded,
  `sources.seatedGuidesBytes` sums the byte lengths of embedded seated pack
  guide texts alone (excluding target pack guides) in structured provenance
  metadata, keeping rendered Markdown untouched.
- **Checks and seated packs:** Because different checks resolve against
  different roots, `sources.checks` classifies every node check as `builtin`,
  `workflow`, `target`, or `seated`. Built-in checks and target-declared
  command checks have no pack-owned source script to hash independently and
  record only `id` and `kind`, with target checks covered indirectly by
  `sources.target.sha256`. Workflow command-list checks record a root-relative
  `file` and `sha256` only when their command invokes a script via the `{limen}`
  placeholder; arbitrary external commands record only `id` and `kind`. Target
  and seated check entries in `sources.checks` are populated only when the node
  carries the `commands` check, whereas seated pack summaries
  (`sources.seats`) are populated whenever seated checks or seated guides apply
  and carry each seat's configured `off` list when set. Each seated check
  hashes the first script referenced inside its layer directory via `{pack}`,
  falling back to the layer manifest digest when no bundled script is
  referenced.
- **Launcher and client instructions:** When a run starts with a pack-declared
  launcher, Limen pins the declaring pack (`pack`, `packVersion`, layer-relative
  `file`, and `sha256`) onto `harness` in `run.json`, falling back to pack
  lookup at packet open if a run's `harness` record omits those fields. When a
  run starts with a custom or fixture harness lacking a pack-declared launcher,
  `sources.launcher` records only the client `id`. Client instruction files
  outside the launcher definition are not duplicated under `sources` because
  the run's `harness` record already lists upward instruction files and user
  configuration locations.

| Field | Presence | Shape and rules |
| :--- | :--- | :--- |
| `packet` | Always present | Integer packet format version (`11`) |
| `sources` | Always present on version 7 and later packets | Top-level provenance object on packet data records |
| `sources.workflow` | Always present | Object with `id` (string) and `version` (string) naming the active workflow |
| `sources.target` | Omitted when the run resolves no target | Object with normalized target manifest location `file` (string) and hex digest `sha256` (string) |
| `sources.layers` | Omitted when no pack composition is loaded | Array of composed layer objects ordered lowest to highest, each with `id` (string), `version` (string), absolute directory `folder` (string), optional `person` (`true` for the personal layer), and optional `source` (normalized string) and `commit` (full git SHA) when drawn from an installed external pack |
| `sources.role` | Omitted when no role is resolved from the loaded pack | Object with `id` (string), winning layer `pack` (string), `version` (string), layer-relative `file` (string), `sha256` (string), optional `source` and `commit` when the winning layer is an installed pack, and `layers` (array of contributing layer origin objects in composition order, each with optional `source` and `commit` for installed packs) |
| `sources.policies` | Omitted when the packet carries no policies, including handoff packets | Map from policy kind string (such as `commits` or `comments`) to an array of contributing layer entries ordered lowest to highest, each with `pack`, `version`, layer-relative `file`, `sha256`, and optional `source` and `commit` when drawn from an installed pack |
| `sources.guides` | Omitted when no guides are embedded | Ordered array of embedded Markdown guide origins: role guides (`pack`, `version`, layer-relative `file`, `sha256`, and optional `source` and `commit`), then composed target pack guides (`id`, `pack`, `version`, layer-relative `file`, `sha256`, `bytes`, optional `source` and `commit`, and no `seat` field), then seated guides (adding `seat`) |
| `sources.seatedGuidesBytes` | Omitted when no seated guides are embedded | Integer summing the byte lengths of embedded seated pack guide texts only (excluding target pack guides); recorded only in structured provenance and never inside rendered Markdown |
| `sources.checks` | Always present (empty array when a node has no checks) | Array of check provenance objects, each with `id` (string) and `kind` (`builtin`, `workflow`, `target`, or `seated`); `workflow` entries add optional root-relative `file` and `sha256`, and `seated` entries add `seat`, `pack`, `version`, layer-relative `file`, `sha256`, and optional `source` and `commit` when drawn from an installed pack |
| `sources.seats` | Omitted when no seated checks or seated guides apply | Array of loaded seat summary objects populated whenever seated checks or seated guides are present, each with `seat` (string), `pack` (string), `version` (string), absolute directory `folder` (string), optional configured `off` list, optional `source` and `commit` for installed packs, and `layers` (lowest-first layer array, with optional `source` and `commit` on installed layers) |
| `sources.schema` | Present on handoff packets; omitted on session packets | Object with root-relative `file` (string) and hex digest `sha256` (string) for the handoff output schema |
| `sources.launcher` | Omitted when the run has no client harness metadata | Object with client `id` (string) and optional declaring-pack `pack` (string), `version` (string), layer-relative `file` (string), `sha256` (string), and optional `source` and `commit` when declared by an installed pack |
| `run.json` `harness` | Optional fields omitted when started without a pack-declared launcher | Run client metadata object carrying optional `pack` (string), `packVersion` (string), layer-relative `file` (string), and `sha256` (string) pinned at run creation |

A user-facing viewer or command-line interface for displaying or querying
packet provenance is not built yet, so consumers inspect packet JSON records
directly.

### What holds whatever the client does

Correctness does not rely on a client obeying its packet:

- **Writes** are checked after the node closes by `ownership` across all files
  changed ahead of base, and committed strictly by the system from the commit
  plan. Any commit a client makes directly is undone at close while keeping its
  changes for gates and the plan.
- **Reads** for restricted roles are confined by construction rather than by
  client read allow rules, because tool-level read rules inside a working
  directory do not stop a client from reading sibling files, and starting
  inside a git repository exposes git status, branch names, recent commits, and
  parent instruction files. Limen creates per-run temporary silos, handoff
  workspaces, and commit message files under a `limen` folder in system temporary
  storage outside any git repository, copying only the files the role may read
  and refusing the workspace if any ancestor directory holds `.git` or a client
  instruction file. On close, only owned changes and the commit plan copy back
  into the worktree; newly created files matching the worktree's git ignore
  rules stay behind without failing the attempt, while any other disallowed
  change is named and left behind, failing the attempt.
- **Closing** is enforced by the launcher if a client exits without running
  `limen work done`, so checks always run.

A materialized workspace prevents a client from discovering unlisted files in
its working directory, not from opening an arbitrary path elsewhere on the
machine (which requires an operating system sandbox). The `paths` gate audits
every path named by tool calls, which requires a launcher with a configured
`reader`; when no reader parses a session's output, `paths` notes that nothing
was audited.

#### Isolated workspaces and copy-back

Whether an agent session runs inside an isolated silo or directly in the
worktree is decided from git-tracked files alone. Unrestricted roles operate
directly in the worktree without isolation overhead, copy-back, or ignore
filtering.

When a role is restricted, Limen populates its isolated workspace from the
worktree's live non-ignored files, enforcing the role's read patterns over that
live set. Uncommitted non-ignored files created by an earlier attempt appear in
later retries or revisions with their saved contents intact, while new files
outside the role's read scope stay excluded. Read-only `environment` files are
discovered from the same live non-ignored worktree files so read-only edit
checks during copy-back stay aligned with the workspace contents; they follow
their own inclusion rules and are not filtered by role `forbids.paths`.

When copying candidate git-ignored setup `outputs` into a silo, silo creation
enforces the active role's target `forbids.paths` patterns so forbidden setup
files never reach disk inside the workspace. Candidate setup output selection
is separate from forbid filtering, which governs only which files are
materialized from outputs offered to the silo. Planning (`silo.plan`) clones
the role's target-specific forbidden glob list onto the silo plan so later
plan changes cannot alter the role definition; making `forbids` optional on
the plan preserves compatibility for callers constructing a plan directly
without forbids while letting planned builds enforce them automatically.

Forbidden globs are evaluated against paths rooted at the worktree. Any
single-file setup output matching a forbidden glob is skipped. Directory setup
outputs are walked recursively one entry at a time (stripping the trailing
slash before joining child names), copying only directories and regular files
while skipping forbidden regular files and silently ignoring other filesystem
entry kinds such as symlinks. Destination subdirectories are created lazily
right before writing a permitted file, avoiding empty directory shells for
fully forbidden subtrees and letting silo building detect when a folder output
yields zero copied files. Only setup outputs that produce at least one copied
file are returned from `silo.build` and added to the silo's local git exclude
list, keeping `git status` clean without recording omitted outputs; when a
folder output contains both permitted and forbidden files, its output name is
returned and excluded locally while forbidden files remain absent from disk.
Scope resolution, `limen work files`, environment matching, and silo
setup-output filtering all share the precompiled multi-glob helpers in
`src/scope/` (`glob.compileAll` and `glob.matchesAny`), ensuring identical
forbid semantics so materialized setup files agree with what `limen work files`
permits for the role.

In a siloed workspace, `limen work files` hides git-ignored setup `outputs` by
default because most setup outputs hold installed dependencies that roles with
broad read globs do not intend to browse. Generated outputs also have no
natural author role, so treating them like tracked repository files would cause
ownership validation to reject legitimate generated reading material. To keep
ownership enforcement strict on repository files without blocking readable
setup artifacts, Limen identifies the setup outputs actually provided to the silo
(using the same provided-output calculation that populates it, taking
materialized entries into account) and separates them from non-output files
before running ownership and exposure validation.

Non-output files inside the silo, including stray untracked files outside
provided setup outputs, go through strict ownership validation first; if any
non-output file lacks an owning role, validation fails and `limen work files`
returns no listing. Once non-output files pass, Limen inspects the provided setup
outputs independently without requiring an owning role. Rather than adding a
separate visibility switch that could drift from a role's scope, Limen decides
which provided outputs appear directly from the role's target read patterns
(`reads.targets`): naming an output by its literal leading segments before any
wildcard unlocks that output, while catch-all globs and patterns with leading
wildcards keep runtime dependencies hidden. Inside an unlocked output, Limen
walks regular files and nested directories (skipping entries whose normalized
name is empty) and keeps only files matching the specific read globs that
literally reached that output minus `forbids.paths`. Eligible output files are
deduplicated, merged with the readable non-output files, sorted, and filtered
by any requested subfolder.

Wildcard characters (`*` and `?`) end the literal leading portion of a read
pattern, and matching compares complete path segments rather than character
prefixes so a longer folder name sharing starting characters never exposes a
shorter output directory. Because non-forbidden setup outputs copied into a
silo for command execution stay hidden whenever no pattern reaches them by a
literal leading prefix or a file misses the reaching glob, a silo on disk can
hold setup files that do not appear in `limen work files`, and querying a hidden
output directory reports no readable files underneath it; files excluded by
`forbids.paths` are skipped during silo creation and never appear on disk.
Ownership bypass applies exclusively to provided setup outputs inside siloed
`limen work files` listings: unsiloed worktree listings and direct read-boundary
validation require an owning role for every file, and copy-back, ownership
checks, ignored-file reporting, and verification gates keep setup outputs
excluded regardless of listing visibility. Explicitly declaring ownership or
exposure rules for generated setup outputs, surfacing generated outputs in
packet workspace summaries, silo repository status, inputs, and notes,
excluding completely forbidden outputs during candidate selection before
copying, applying role forbids to target `environment` files, and copying
non-regular, non-directory entries such as symlinks inside folder setup outputs
are not built yet.

| Interface or output kind | Default | Materialization and listing rules |
| :--- | :--- | :--- |
| `glob.compileAll` | None | Accepts an array of glob pattern strings and returns an array of compiled glob objects; shared by scope resolution, `limen work files`, environment matching, and silo setup-output filtering |
| `glob.matchesAny` | Returns `false` when the compiled pattern array is empty | Accepts an array of compiled glob objects and a relative path string, returning `true` if any pattern matches |
| `silo.Plan.forbids` | Absent when omitted (treated as an empty array by `silo.build`) | Optional array of glob pattern strings naming paths forbidden to the role within the target |
| `silo.plan` | Populates `forbids` as an empty array when the role defines no forbidden paths for the target | Accepts runtime tools, target definition, active role, all pack roles, and worktree directory; returns a silo plan with cloned `forbids` or an error |
| `silo.build` | Treats an omitted `forbids` field on the plan as an empty array | Accepts runtime tools, a silo plan, source worktree directory, new silo destination directory, and candidate setup output names; filters candidate setup outputs against `plan.forbids` and returns the subset of outputs with at least one copied file (added to the silo's local git exclude list) or an error message |
| `limen work files <run> [folder]` | Lists all readable files from the workspace root in sorted order when `folder` is omitted; setup outputs hidden unless literally reached | Validates ownership on non-output files first, then merges deduplicated files from unlocked provided setup outputs without checking ownership, sorts the combined paths, and filters by `folder` when given; reports no readable files when querying a hidden output directory |
| Directory setup output (trailing `/`) | Copied into silos with `forbids.paths` filtering; hidden in silo listings | Silo creation walks directories and regular files recursively (stripping the trailing slash to match worktree-relative paths against `forbids.paths`, skipping forbidden files and non-regular entries, creating destination subdirectories lazily before writing an allowed file, and excluding the output in local git exclude only when at least one file is copied). Unlocked in `limen work files` without requiring an owning role when a role's target read pattern has literal leading segments matching every segment of the output directory followed by at least one deeper segment; a pattern naming only the directory itself with no segment below it keeps the directory hidden |
| Single-file setup output (no trailing `/`) | Copied into silos unless matched by `forbids.paths`; hidden in silo listings | Skipped during silo creation (and omitted from copied outputs and local git exclude) when its worktree-relative path matches `forbids.paths`. Unlocked in `limen work files` without requiring an owning role only when a role's target read pattern names that exact file literally, with identical segments, zero wildcards, and no extra segments |
| Role target reads (`reads.targets`) | Empty list (no provided setup outputs included) | Per-target list of glob patterns; `*` or `?` terminates literal leading segments (so leading wildcards never unlock an output), whole-segment comparison prevents prefix collisions, and only files matching the specific globs that literally reached an output are included |
| Role target forbids (`forbids.paths`) | Empty list (no setup output files excluded) | Per-target list of glob patterns evaluated against worktree-relative paths; excludes matching paths from silo setup-output materialization and readable listings (including files inside directory setup outputs), without filtering target `environment` files |

When a restricted write workspace closes, copy-back transfers owned changes to
the worktree. If a follow-up attempt deletes or renames a previously provided
owned file, copy-back removes the previous path from the worktree so only the
updated result remains, skipping removal safely if that file is already absent
from the worktree.

During copy-back, files newly created during the attempt (absent when the silo
opened) are checked in bounded batches against the main worktree's git ignore
rules rather than the isolated workspace. Evaluating against the worktree
enforces authoritative repository ignore rules even when ignore configuration
lies outside the role's read scope, while batching keeps command argument sizes
within platform limits. Newly created files matching those rules stay behind
in the silo instead of entering the worktree or failing ownership checks,
keeping temporary build or cache artifacts out of the worktree where later
isolated attempts cannot see or remove them. If querying the worktree's git
ignore rules hits an unexpected error, newly created files in that batch are
treated as unignored.

Ignore filtering applies strictly to newly created files; changes to previously
provided files and read-only `environment` files follow ownership and read-only
rules, and setup-generated `outputs` stay excluded from copy-back, ownership
refusal, and ignored-file reporting. Any ignored files already present in a
worktree are not removed automatically and require manual cleanup. Skipped
ignored files do not fail the attempt and are recorded in the write node's
details object, including alongside refused entries when another failure
occurs, so reviewers can see what stayed behind when diagnosing failed checks.

| Node detail field | Default | Type and behavior |
| :--- | :--- | :--- |
| `ignored` | Omitted when no newly created files match the worktree's git ignore rules | Optional alphabetically sorted list of relative path strings inside a write node's details object recording newly created files skipped by git-ignore filtering during copy-back |

### Launchers

A launcher starts one client in a node's workspace and is defined as data in a
pack's `launchers` map (launcher schema `0.3.0`). Supported agent clients ship
as standalone client packs (`antigravity`, `claude-code`, `codex`, and
`gemini`), each declaring one or more launchers while `base` declares none.
Keeping each client in its own pack decouples client CLI flag and output format
updates from `base`, and allowing multiple launchers inside one pack (such as
`antigravity` declaring both its stream launcher `antigravity` and the opt-in
ACP launcher `antigravity-acp`) lets a pack expose alternate protocols without
duplicating pack directories.

Client pack discovery scans the workspace `packs/` directory and Limen's built-in
`packs/` directory, recognizing a pack as a client pack when its manifest
declares a launcher matching its directory name and discovering every launcher
declared inside those client packs (`schema.load.clientLauncher` and
`schema.load.clientLaunchers`). Installing or loading client packs from
arbitrary locations outside those two directories is not built yet.

When `--launcher <id>` resolves a launcher, Limen checks the brief target's
composed pack (including the personal layer) first, checks the personal layer
directly when no brief exists, and falls back to the matching launcher across
standalone client packs, preferring workspace packs over built-in packs.
Project packs and personal layers can therefore override a client's flags or
reader without editing bundled client packs, while bundled client packs stay
available by default. Every visible client pack also feeds cross-client safety
checks: deterministic nodes refuse executables from every client pack launcher
(collected by `harness.programs`), and upward instruction checks aggregate
instruction file lists across all client packs.

```json
{
  "id": "claude-code",
  "command": ["claude", "-p", "{prompt}", ["--max-turns", "{turns}"], "--allowedTools", "Edit", "Write", "{allow}"],
  "allow": ["Bash({command})", "PowerShell({command})"],
  "hardening": ["--restricted", "--strict-mcp-config", "--disable-slash-commands"],
  "spend": true,
  "reader": ["lune", "run", "{pack}/reader.luau"]
}
```

| Field | Holds |
| :--- | :--- |
| `command` | Executable and arguments. Expands `{prompt}` (the shared prompt built by `launch.prompt` to read `.limen/local/run/packet.md` with `limen work show` as fallback), `{workspace}`, `{run}`, `{model}`, `{usd}`, `{turns}`, and `{seconds}`. A standalone `{allow}` element expands to one argument per allowed command across every template in `allow`; `{allowJson}` inside an argument expands to the JSON array of allowed commands. A nested string list is omitted whole when any placeholder inside it has no value |
| `protocol` | Optional protocol mode: `stream` (default, running the client with line-oriented stdout and an optional `reader`) or `acp` (Agent Client Protocol JSON-RPC 2.0 messaging over standard input and output) |
| `hardening` | Additional arguments narrowing what the client can reach; `limen run --bare` omits them |
| `unhardened` | Replacement arguments used when `--bare` omits `hardening`, for clients whose hardening flags also enable non-interactive execution |
| `matches` | Command allow-list matching mode: `glob` (default, where `*` matches anything and each allowed command is provided as written, with path arguments in double quotes, and in single quotes) or `regex` (literal text, path words bare or single/double quoted, other double quotes optional, and `*` excluding command separators and substitutions such as `;`, `|`, `&`, and `$(`) |
| `slashes` | `either` for clients that rewrite path separators, allowing `/` in allowed commands to match `\` as well |
| `spend` | Boolean indicating whether the client reports monetary spend toward `limits.usd` |
| `reader` | Optional non-empty array of non-empty strings naming the stream reader command for `stream` launchers; `{pack}` expands to the declaring pack directory, and a leading `lune` substitutes the active Lune executable under Lune. Omitting `reader` on a stream launcher leaves output unparsed; `acp` launchers emit neutral session events directly without a reader |
| `report` | Optional non-empty array of non-empty strings naming a post-session reporting command run once after a client session finishes; `{pack}` expands at load time to the declaring pack directory and `{home}` expands at runtime via the environment lookup (`USERPROFILE` before `HOME`). Omitting `report` runs no post-session reporting command |
| `stdin` | Optional template string written to the client's standard input |
| `upward`, `config` | Files and directories the client reads as instructions from its working directory and ancestors, plus its user configuration folder. Aggregated across all client packs via `workspace.upwardOf` so any worktree or workspace under any client's instruction file is refused (removing a newly created worktree when rejected). Tilde-prefixed `config` entries expand against both the active home and the Windows OS profile (`HOMEDRIVE` plus `HOMEPATH`) when available, deduplicated case-insensitively and preserved unexpanded when neither is set, so home-based worktrees and Windows temporary workspaces both allow declared client configuration directories while rejecting stray instruction files |

`limen run --launcher <id>` starts a client for each agent node and waits for it.
Before spawning the client, the launcher verifies that no file occupies the
target raw transcript slot or, when the launcher configures a `reader` or uses
ACP, the matching numbered session event log slot under `sessions/`, writes
the JSON metadata header line, emits `session.started` with the relative
transcript path and optional requested `model`, and writes output and neutral
session events as updates arrive for live inspection (see
[workflows.md#live-run-events](workflows.md#live-run-events)). On the opening
launched agent session of a run, Limen pins `launcher` and optional non-empty
`model` once on `run.json` and emits `run.pinned`, omitting the `model` pin
when no model was selected and never mutating those pins on subsequent nodes or
retries so run pins capture the opening execution environment while each
`session.started` record captures any per-session model differences. If the
client runs past the node's wall time, Limen terminates it, records the session
as timed out, and keeps the node open for resume. Wall time equals
`budget.seconds`, else one minute per turn with a two-minute minimum, else one
hour; a launcher passing `{seconds}` to the client gets a 30-second grace
period to stop on its own, and still records a timeout if it does. The run
record captures each launched session's launcher id, requested model (rendered
in the `Requested` column between `Launcher` and `Reported`, falling back to
`client default` when no model was passed), reported answering models (rendered
in the `Reported` column before `MCP servers`, falling back to `not reported`
when absent), MCP servers, spend, turns, ending status, and initial tool list.

The launcher guards its child output reading loop so an error raised while
reading or handling client output cancels any active wall-time timer, closes any
attached stream reader, and terminates and reaps the child process before
re-throwing the original error intact without adding a wrapper prefix. Child
termination and reaping during error teardown are themselves error-trapped so
cleanup errors on an already-exited process never hang the runtime or mask the
root read-loop error.

If a client's stream ends in a non-interruption error before taking a turn, Limen
records the error message, skips checks and retry advancement, and keeps the
same attempt open for resume. A client that ends with a non-interruption error
after taking turns is judged on what it left.

Model selection checks four sources in order (`launch.model`) so model names
never carry over silently between incompatible clients while targets can still
declare per-launcher defaults:

1. An explicit resume override (`--input model=<name>` passed on resume).
2. The run's `model` input, only when the active launcher matches the launcher
   that initiated the run (switching to a different launcher bypasses the run
   input because model names are client-specific).
3. The active launcher's entry in `target.models` (see
   [targets.md#project-local-targets](targets.md#project-local-targets)).
4. None (`nil`), omitting `{model}` so the client chooses its own default.

Empty string values are rejected for `target.models` entries and
`session.started` `model` fields; omitted values indicate absence. Each session
logs its chosen model on `session.started` (omitted when none), and the run
record records both what each session requested (`Requested`, displaying
`client default` when unspecified) and which answering models were reported
(`Reported`, displaying `not reported` when absent).
On Lute, which lacks streaming subprocess spawning and child termination,
`limen run --launcher` and external stream readers are refused; `limen work` runs
on both runtimes.

#### Agent Client Protocol (ACP)

A launcher that sets `"protocol": "acp"` runs through `harness.runAcp`, speaking
Agent Client Protocol JSON-RPC 2.0 over standard input and output instead of
spawning a separate stream reader process. The runner starts the client,
performs protocol initialization, opens a workspace session with an empty MCP
server list and empty client capabilities, and sends the prompt. Any
unsupported client-directed JSON-RPC request receives method-not-found error
`-32601`. Because opening an ACP session on real clients can take roughly a
minute, initialization and session creation run under an independent startup
timeout (`harness.ACP_STARTUP_TIMEOUT`, `180` seconds by default and
overridable through `launch.Options.acpStartupTimeout`) that does not consume
the turn wall-time budget.

Protocol updates translate directly into neutral session events conforming to
`session-event` schema `0.3.0`. To let live viewers tail the event log mid-turn
without seeing per-chunk fragmentation or partial writes, consecutive reply and
reasoning chunks coalesce in place into single growing `text` or `thought`
events and the event log flushes atomically through a temporary file and rename
after every update. Plans emit status-tagged `plan` entries (defaulting omitted
entry status to `pending`), tool updates emit `call` and `result` events, and
usage updates emit `usage` events recording token counts and optional cost.
Only USD-denominated cost updates contribute to reported session cost, and
launchers declaring `"spend": false` (such as `antigravity-acp`) report zero
spend as subscription-covered.

Permission prompts from the client are answered directly and logged as
`permission` events. Under hardening (`bare` false), Limen applies default-deny
confinement:

- **Command execution prompts** are checked with `launch.commandMatcher`, the
  same whole-command regular expression matcher used by stream launchers so
  shell-chaining and path-separator rules stay consistent across both
  protocols. Matching commands receive one-time approval only when the client
  offers an `allow-once` option; chained commands, unmatched commands, and
  prompts lacking an `allow-once` option (such as `allow-always` alone) are
  denied so one approval cannot widen future permissions.
- **Edit, delete, and move prompts** require at least one concrete path, and
  every path referenced across tool locations and input fields is canonicalized
  and verified to resolve inside the workspace before receiving one-time
  approval. Tilde paths, parent-directory escapes, empty path lists, and other
  tool kinds (including read and search prompts) are rejected.

Without hardening (`--bare`), all permission prompts are approved.

When a turn reaches its wall-time limit, Limen sends a cancel notification and
waits through a brief grace interval (`harness.ACP_CANCEL_GRACE`, `2` seconds
by default and overridable through `launch.Options.acpCancelGrace`) before
forcibly terminating the child process and reporting a timeout; normal exit
allows `1` second after closing standard input. ACP execution requires
bidirectional subprocess spawning on the host runtime and is unavailable on
Lute. Forwarding run or node model selection over ACP, advertising client
filesystem or terminal capabilities, recording extra protocol metadata or
update types (initialization agent details, available models or modes, non-text
content blocks, prompt-result token usage, or available-commands, mode-change,
and user-message updates), aggregating rejected ACP permissions into `done`
refusal lists, permitting read or search tool prompts under hardening, ACP
launchers for other clients, and loading or resuming existing ACP sessions are
not built yet.

#### Interrupted sessions

Agent sessions cut short by transient network errors, dropped connections, or
unavailable or overloaded services are distinguished from ordinary failures and
consume no attempt. Transient outages leave half-finished work that does not
reflect agent quality, so skipping evaluation preserves attempts while
increasing backoff gives brief outages time to clear. When an interruption
occurs before any turn completes, interruption handling takes precedence over
the unstarted classification (clearing the unstarted flag) so the launcher
retries automatically rather than halting immediately.

If a launcher attaches a stream reader, no timeout occurred, and the reader
process itself succeeded, a client exit without a `done` event is also
classified as interrupted because abrupt stream drops or crashes often
terminate a client before it can emit a final result record. Every client
paired with a reader must therefore emit a `done` event upon normal completion;
launchers without a reader cannot detect silent exits as interruptions.

After an interruption, the launcher deletes any stale completion marker left in
the session workspace so incomplete output is never evaluated as finished,
skips checks, keeps the same attempt open, records the interruption and wait
duration on the session log, rewrites the run report immediately, and retries
up to twice on that attempt (three tries per launch invocation) after 5-second
and 15-second waits. If every retry within one launch invocation ends in an
interruption, the CLI exits with status `1` and leaves the node open on that
attempt awaiting manual resumption (`limen run --resume <id>`), matching
unstarted-session handling without spending attempts. Resuming manually starts
a fresh retry allowance while preserving earlier interruption records. If the
runner process itself terminates mid-session, resuming the run or finishing
work records the orphaned active session as interrupted with zero elapsed
seconds, forwards its launched `model` to the interrupted client completion
record, and preserves its partial transcript and partial session event log
intact on disk so the next session advances to the next numbered slot rather
than appending. User-configurable retry counts and wait intervals
are not built yet, though programmatic callers can override backoff delays
through `launch.Options.retryWaits`.

#### Bundled client launcher notes

- **`claude-code`:** Hardening enables `--restricted` (blocking user
  auto-memory folders under `~/.claude/projects/`, user plugins, and file
  writes outside the worktree), `--strict-mcp-config` (blocking account MCP
  connectors), and `--disable-slash-commands` (blocking user skills and slash
  commands). Because those flags do not disable parent instruction discovery
  (`CLAUDE.md` and `AGENTS.md`), Limen checks every directory above the workspace
  or worktree, normalizing home-expanded client configuration paths so declared
  client configuration folders inside home (such as `~/.claude` above
  home-based worktrees and Windows temporary workspaces) are reported rather
  than refused because the hardening flags suppress their settings, while stray
  instruction files in home fail the check and remove the new worktree. Without
  `--restricted`, Claude Code creates an
  auto-memory directory under `~/.claude/projects/` for the working directory.
- **`gemini`:** Runs Gemini CLI headless with `--approval-mode yolo` for
  unattended tool execution; gates serve as the boundary. Hardening disables
  extensions (`-e none`) and allows only a nonexistent MCP server name. It
  omits Gemini CLI's `--sandbox` container because that container hides `limen`
  and the run directory, preventing the client from closing its node.
- **`antigravity`:** Runs Antigravity CLI headless. Hardening uses
  `accept-edits` mode (auto-approving edits while asking before commands, which
  headless mode refuses unless matched by a regex allow rule covering either
  path separator, optional quoting, and blocking `;`, `|`, `&`, and `$(` inside
  `*`). Any disallowed or chained command ends the turn so gates judge what
  was left. Unhardened mode uses `--dangerously-skip-permissions`. Neither mode
  disables web search, subagents, scheduling, messaging, workflows, or external
  reads; gates serve as the boundary. Its terminal sandbox is omitted because
  on Windows it blocks PowerShell and `limen` from starting while failing to
  block external writes. It reads `AGENTS.md`, `GEMINI.md`, `.agents/`, and
  `.agent/` up to the repository root plus `~/.gemini/GEMINI.md`. Its stream
  reader records the conversation identifier on initialization (`Init.session`),
  and its launcher configures a post-session `report` plug invoked with
  `{pack}` and `{home}` placeholders that inspects the local conversation log
  under home to report distinct answering models in first-use order. To prevent
  path traversal from external stream data, the plug rejects any conversation
  identifier containing characters outside ASCII letters, digits, and hyphens,
  returning an empty JSON object without accessing the filesystem. Missing
  conversation logs or sessions without an initialization event likewise return
  an empty JSON object with exit status `0` rather than failing.
- **`antigravity-acp`:** Opt-in ACP launcher declared beside `antigravity` in
  the `antigravity` pack (`protocol: "acp"`, command `agy acp`, `regex`
  matching, `either` slash normalization, `spend: false`, and the pack's
  post-session `report` plug). No target defaults to ACP, and `antigravity-acp`
  defines no model flag so its sessions use the client's default model.

### Stream readers

A pack supplies a stream parser through `launcher.reader` without registering
code in Limen's core harness. Expanding `{pack}` lets packs bundle readers beside
their launcher manifests, and substituting the active Lune binary for a leading
`lune` under a Lune host keeps Luau readers portable across installations.

For each session whose `stream` launcher declares `reader`, Limen spawns one
isolated long-lived reader subprocess running in lock-step over stdin and
stdout, preserving stateful per-session tracking (such as Antigravity tool
calls and Gemini turn counts) while isolating sessions. Each line of client
stdout writes to the reader's stdin, and the reader replies with one stdout
line containing a JSON array of normalized event objects (or `[]`). Closing the
reader's stdin at session end signals clean shutdown.

As each transcript line is parsed, Limen streams the reader's events
incrementally into a dedicated neutral, newline-delimited JSON session event
log beside the raw transcript under `sessions/` (conforming to `session-event`
schema `0.3.0`). Each logged entry pairs one of the six stream event kinds
(`init`, `text`, `call`, `result`, `scratch`, `done`) with a UTC ISO 8601 `at`
timestamp and a 1-based per-session `seq` counter, marking every list field as
a JSON array so empty collections encode as `[]` rather than `{}` (ACP sessions
write all ten kinds of `session-event` schema `0.3.0` directly without a reader
subprocess). Adjacent `text` fragments produced within a single transcript line
merge into one logged entry on disk so heavily fragmented streams stay at or
below the raw transcript line count, while cross-line `text` entries, all other
event kinds, and the unmerged in-memory event list passed to internal workflow
handling stay untouched. Stream launchers without a configured `reader` produce
only a raw transcript and never create a session event log. Before launching,
Limen refuses to overwrite an existing numbered session event log slot, matching
the raw transcript collision guard; on interruption, partial event logs stay
intact and subsequent attempts write to the next numbered slot.

Both per-line replies and shutdown after stdin closes enforce a timeout
defaulting to 10 seconds before forced termination. Start failures, early
exits, malformed or non-array output, and timeouts abort the session naming the
reader, record the failure, and keep the workflow node open. External stream
readers require subprocess spawning and are unavailable on Lute.

Core workflow and launcher logic remains client-agnostic: all client-specific
parsing, optional `init` model and session identifier extraction, and
post-session telemetry lookup live strictly inside client packs. A reader's
`init` event may include an optional non-empty `model` string (`Init.model`)
naming the model reported by the client stream and an optional non-empty
`session` string (`Init.session`) carrying the client conversation or session
identifier, omitting either when absent or empty and never fabricating an
unknown value. Among bundled client packs, `antigravity`, `claude-code`, and
`gemini` ship stream readers targeting Antigravity CLI 1.5, Claude Code
stream-JSON, and Gemini CLI 0.36 respectively (each reporting `Init.model` when
present and omitting it when absent or empty, with `antigravity` also recording
`Init.session`), while `codex` leaves output unparsed, emits no session event
log, and performs no interruption detection. Antigravity and Gemini streams
omit spend and MCP server lists (recorded as unreported), and Antigravity
streams omit tool calls made inside nested subagents. Every agent node reaches
its client through a launcher and its pack's reader; plain function agent
implementations are refused.

The `antigravity`, `claude-code`, and `gemini` readers classify transient
infrastructure failures from each client's error fields (such as fallback error
arrays in `claude-code` and structured result errors in `gemini`) and flag
`interrupted` on the `done` event alongside the reported error message.
Timeouts, exhausted turn or spend budgets, disallowed commands, and model or
tool refusals are excluded so only infrastructure faults trigger automatic
retries. All three readers match socket and transport phrases
case-insensitively (`broken pipe`, `epipe`, `socket hang up`, `unexpected eof`,
`disconnect`, `connection`, `econnaborted`, `econnreset`, and `econnrefused`)
and network or capacity phrases (`enotfound`, `network`, `ehostunreach`,
`enetunreach`, `bad gateway`, `overloaded`, and `unavailable`), while
`claude-code` and `gemini` also match `fetch failed` (omitted in
`antigravity`). Because matching relies on heuristic substrings, novel
transient phrasing can be missed and unrelated errors containing a matched term
can trigger a retry.

#### Permission refusals and retry feedback

When a client terminates after a policy-denied command or tool invocation
without a timeout, interruption, exhaustion, or unstarted failure, a stream
reader can set an optional `refused` boolean on its `done` event together with
optional deduplicated `refusedCommands` and `refusedPaths` lists in first-seen
order. Live event logging combines `refused` with a case-insensitive fallback
check on non-ok failure reason text to classify `session.ended` outcomes as
`refused` (see [workflows.md#live-run-events](workflows.md#live-run-events)).

Among bundled client packs, only the `antigravity` stream reader currently
sets `refused` directly and parses tool-call permission errors into
`refusedCommands` and `refusedPaths`; other client packs emit no refusal lists
and rely on reason-text matching. The `antigravity` reader inspects only the
first line of a failed tool error message matching unsandboxed command or
file-read permission-denial prefixes, preferring an exact prefix match against
the tool input command or path parameter before falling back to quote-delimited
extraction so commands containing internal double quotes or colons are not
truncated. When denied actions end a session and recognized permission errors
were captured, the failure reason appends a single-line deduplicated summary
capped at three named entries (`refused.MAX_SUMMARY`) plus a count of any
remaining items. Streams that end with denied actions but carry no recognized
permission-error tool messages keep the generic refusal reason and omit
`refusedCommands` and `refusedPaths`.

Workflow runs propagate `refused`, `refusedCommands`, and `refusedPaths` to
session records, session summaries, checkpoints, and session-ended checkpoint
events while preserving the full deduplicated lists, append the capped summary
to failed node outcomes, and escape pipe characters in recorded session end
reasons when building tabular Markdown report records so refused shell
pipelines do not corrupt report tables.

On retry after a permission refusal, packet feedback prepends each blocked path
and command ahead of existing attempt failure feedback so the next attempt sees
the exact rejected invocation first. For each refused command, Limen pairs
formatting near-misses with the exact permitted command line from the packet by
normalizing outer whitespace, a leading ampersand invocation operator,
backslashes to forward slashes, stripped quotes, and collapsed spaces.
Placeholder templates and argument-accepting built-in commands match only when
the variable portion contains no shell chaining operators (semicolon, pipe, or
ampersand), ensuring compound or unrelated commands are not mapped onto an
allowed entry; refused commands prefixed with a directory change or chained
shell statements do not match an allowed line and are reported as absent from
the allowed list. Extending permission-refusal extraction to client readers
outside `antigravity` or to tool categories beyond unsandboxed command
execution and file-read denials, aggregating rejected ACP permission prompts
into `done` refusal lists, suggesting exact equivalents for refused commands
prefixed with a directory change or chained shell statements, and
automatically rewriting and executing rejected commands on an agent's behalf
are not built yet.

#### Post-session reporting

Clients can silently substitute or fall back to another model mid-conversation,
and some client streams omit answering model identity altogether. Rather than
hardcoding client storage directories or log parsers in core code, a launcher
can declare an optional `report` command (`Launcher.report`, launcher schema
`0.3.0`) that executes once after each client session completes. Core harness,
schema, planning, and workflow layers stay client-neutral and never name any
client or client storage location; home-relative conversation log lookup lives
solely inside client packs.

Before executing the report command through `harness.runReport`, Limen expands
`{pack}` at load time to the declaring pack directory and `{home}` at runtime
through an injectable environment lookup (`launch.Options.env`, defaulting to
runtime environment access). Home resolution checks `USERPROFILE` before
`HOME`, converts backslashes into forward slashes, and strips trailing slashes;
if `{home}` is required when neither variable is defined, reporting records an
error rather than guessing a directory. Limen writes the session's normalized
events to the report process's standard input as newline-delimited JSON
(sending empty standard input when a stream launcher configures `report`
without a `reader`) and parses one JSON object from standard output carrying an optional
`models` list of distinct non-empty answering model names ordered by first
appearance. Keeping an ordered list rather than a single value exposes both
the original and any fallback models invoked during one conversation. Duplicate
names are deduplicated while retaining first-seen order, and empty model arrays
normalize out so `reported` is omitted rather than persisted empty. When no
models can be determined (such as a missing conversation log or a session that
ended without an initialization event), a report plug outputs an empty JSON
object (`{}`) with exit status `0`, reserving exit status `2` for bad
arguments or invalid input.

Post-session reporting is strictly non-fatal because telemetry lookup is
secondary to completed work and local logs may lag stream closure or stay
absent for unstarted sessions. Spawn failures, runtimes lacking subprocess
spawning, missing home variables, timeouts (defaulting to
`harness.REPORT_TIMEOUT`, `10` seconds, and overridable via
`launch.Options.reportTimeout`), non-zero exit statuses, empty output,
non-object JSON, or malformed model lists are stored in `reportError` on the
session record, checkpoint summary, and `session.ended` event without failing
the session. Successful model findings are stored in `reported` on the same
records.

Run records separate what was asked from what answered by showing `Requested`
and `Reported` columns, escaping pipe characters in reported model names and
report error text so Markdown tables stay intact. Whenever an explicit model
was requested and at least one reported answering model does not match it, Limen
surfaces a mismatch warning in `report.md` and in a `Warnings` section ahead of
`Decisions` in the run record so silent model fallbacks stand out beside review
outcomes. Client-default sessions emit no mismatch warning. Post-session report
plugs for bundled client packs other than `antigravity`, and retrying or
waiting briefly when a local conversation log finishes flushing to disk after
stream closure, are not built yet.

| Interface | Signature / Contract | Default and behavior |
| :--- | :--- | :--- |
| `Launcher.protocol` | Optional string enum (`stream` or `acp`) under launcher schema `0.3.0` | Defaults to `stream`; `acp` runs Agent Client Protocol JSON-RPC 2.0 messaging over standard input and output |
| `launcher.reader` | Optional array of one or more non-empty strings specifying the reader command for `stream` launchers | Omitted by default (stream client output stays unparsed); `{pack}` expands to declaring pack directory; leading `lune` substitutes active Lune binary under Lune |
| `launcher.report` | Optional array of one or more non-empty strings specifying the post-session report command (launcher schema `0.3.0`) | Omitted by default (no post-session reporting command runs); expands `{pack}` at load time and `{home}` at runtime via `USERPROFILE` before `HOME`; works with or without `launcher.reader` (receiving empty stdin when a stream launcher omits `reader`) |
| Post-session report plug CLI | Reads newline-delimited JSON stream event objects on stdin and writes one JSON object on stdout with an optional `models` array of distinct non-empty strings | Outputs `{}` with exit status `0` when models are undetermined or logs are absent; exits `2` on bad arguments or invalid input |
| Client packs | Standalone packs (`antigravity`, `claude-code`, `codex`, `gemini`) declaring one or more launchers each | Discovered from workspace `packs/` and built-in `packs/`, scanning all client packs for every declared launcher id; `antigravity` declares both `antigravity` (stream) and opt-in `antigravity-acp` (ACP), `antigravity`, `claude-code`, and `gemini` include stream readers with interruption classification, `antigravity` also ships a post-session `report` plug, and `codex` leaves output unparsed |
| `antigravity-acp` launcher | Client launcher in the `antigravity` pack with `protocol: "acp"`, command `agy acp`, `regex` matching, `either` slash normalization, `spend: false`, and post-session reporting | Opt-in only; not default for any target and defines no model flag |
| `--launcher` | CLI option selecting a launcher identifier | No default; resolves from target composed pack and personal layer, then personal layer directly when no brief exists, then matching launcher across client packs (workspace before built-in) |
| Reader subprocess protocol | Lock-step line exchange over stdin and stdout: one client stdout line in, one stdout line with a JSON array of events out; closing stdin ends reader | 10-second per-line response and shutdown timeout; errors abort session naming reader, record failure, and keep node open. Every client paired with a reader must emit a `done` event upon normal completion |
| Session event log | Neutral newline-delimited JSON log beside the raw transcript under `sessions/` conforming to `session-event` schema `0.3.0` (`at`, 1-based `seq`, `kind`, kind-specific payload) across ten event kinds (`init`, `text`, `call`, `result`, `scratch`, `done`, `thought`, `plan`, `usage`, `permission`) | Not created when a `stream` launcher defines no `reader`; always written for reader-backed stream launchers and ACP launchers. Stream sessions merge adjacent intra-line `text` events on disk only while keeping cross-line `text` and in-memory events unmerged; ACP sessions coalesce consecutive `text` or `thought` chunks in place and flush atomically after every update. Encodes empty list fields as JSON arrays, fails launch if the numbered slot already exists, and preserves partial logs across interruptions |
| `Init.model` | Optional non-empty string field on the reader `Init` payload representing the model reported by the client stream | `nil` and omitted when the client stream omits or leaves the model empty; pack readers never fabricate an unknown model |
| `Init.session` | Optional non-empty string field on the reader `Init` payload carrying the client conversation or session identifier (`session-event` schema `0.3.0`) | `nil` and omitted when the client stream provides no session identifier |
| `SessionEvent (thought)` | Object with `at`, `seq`, `kind` (`thought`), and `text` (string) | Emitted when ACP reasoning chunks arrive; consecutive chunks coalesce in place |
| `SessionEvent (plan)` | Object with `at`, `seq`, `kind` (`plan`), and `entries` (array of `{ content: string, status: non-empty string, priority?: non-empty string }`) | Entry `status` defaults to `pending` when omitted by the client |
| `SessionEvent (usage)` | Object with `at`, `seq`, `kind` (`usage`), non-negative integer `used` and `size`, and optional `cost` (`{ amount: non-negative number, currency: non-empty string }`) | `cost` omitted when absent; only USD-denominated cost updates contribute to reported session cost, and launchers with `spend: false` report zero spend |
| `SessionEvent (permission)` | Object with `at`, `seq`, `kind` (`permission`), `paths` (string array), `decision` (`allow` or `reject`), and optional `id`, `tool`, `toolKind`, `command`, `optionId`, `reason` | Rejects under hardening unless matched by `launch.commandMatcher` with `allow-once` or canonicalized workspace-scoped edit, delete, or move paths; approves all prompts when hardening is disabled |
| `launch.commandMatcher` | `(allow: string[], either?: boolean) -> ((command: string) -> boolean)` shared whole-command regex matcher used by stream and ACP launchers | `either` defaults to `false`; setting `true` matches `/` and `\` interchangeably |
| `launch.model` | `(run, launcher, override?, target?) -> (string?, string)` resolving the session model and human-readable reason across resume override, matching starting-launcher run input, `target.models[launcher]`, or none | Returns `nil` when no resume override, matching run input, or target fallback exists |
| `Event (done).interrupted` | Optional boolean field on the harness `done` event | Omitted (`nil`) unless a client reader classifies the result as interrupted |
| `Event (done).refused` | Optional boolean field on the harness `done` event | Omitted (`nil`) unless a command or tool refusal occurred without timeout, interruption, exhaustion, or unstarted failure |
| `Event (done).refusedCommands`, `Event (done).refusedPaths` | Optional string arrays on the harness `done` event | Omitted (`nil`) when no refusals were captured; hold unique refused commands and file-read paths in first-seen order |
| `ClientSession.interrupted` | Optional boolean field on workflow `ClientSession` | Omitted (`nil`) unless the session ended due to an interruption |
| `ClientSession.refused`, `ClientSession.refusedCommands`, `ClientSession.refusedPaths` | Optional boolean `refused` and optional string arrays `refusedCommands` and `refusedPaths` on session records, summaries, and session-ended checkpoint events | Omitted (`nil`) when no refusals occurred; `refused` marks termination after a policy-denied command or tool refusal without timeout, interruption, exhaustion, or unstarted failure, and the lists preserve full deduplicated entries |
| `ClientSession.reported` | Optional `Reported` object with an optional non-empty `models` array of distinct non-empty strings ordered by first appearance, persisted on session records, checkpoint summaries, and `session.ended` events | Omitted (`nil`) when no answering models were reported |
| `ClientSession.reportError` | Optional non-empty string persisted on session records, checkpoint summaries, and `session.ended` events when post-session reporting fails | Omitted (`nil`) when reporting succeeds or no report command is configured |
| `ClientSession.wait` | Optional number field on workflow `ClientSession` giving seconds waited before retrying | Omitted (`nil`) when not interrupted or when no retry followed |
| `refused.MAX_SUMMARY` | Integer constant | `3`; maximum number of refused items named inline in single-line summaries before summarizing the remainder as a count |
| `refused.normalize` | `(command: string) -> string` | No default (`command` required); returns a canonicalized comparison string normalizing outer whitespace, a leading ampersand invocation operator, backslash-to-forward-slash conversion, stripped quotes, and collapsed spaces |
| `refused.matchCommand` | `(command: string, allowed: string[]) -> string?` | No default (both arguments required); returns the matching allowed command string or `nil`, rejecting shell chaining operators (semicolon, pipe, or ampersand) in variable portions of placeholder templates and argument-accepting built-in commands |
| `refused.matchPacket` | `(command: string, packet: Packet) -> string?` | No default (both arguments required); returns the matching allowed command line from a packet mapping or `nil` |
| `refused.summarize` | `(commands?: string[], paths?: string[]) -> string?` | `nil` arguments are treated as empty lists; returns a bounded single-line deduplicated summary or `nil` when both lists are empty |
| `refused.feedback` | `(commands?: string[], paths?: string[], packet: Packet) -> string[]` | `nil` lists are treated as empty; returns retry feedback lines for each blocked path and command (pairing matched commands with the exact permitted line), or an empty list when nothing was refused |
| `launch.RETRY_WAITS` | Frozen list of numbers specifying retry backoff delays in seconds | `5` seconds before the first retry, then `15` seconds before the second retry |
| `launch.Options.retryWaits` | Optional list of numbers overriding retry backoff delays in seconds | Falls back to `launch.RETRY_WAITS` (`5` then `15` seconds) |
| `launch.Outcome.interrupted` | Optional string identifying the node left open after all retries were interrupted | Omitted (`nil`) unless every retry on a node was interrupted |
| `launch.Options.readerTimeout` | Optional positive number of seconds per reader response line | Defaults to 10 seconds |
| `launch.Options.reportTimeout` | Optional positive number of seconds overriding the post-session report wait limit during workflow execution | Falls back to `10` seconds (`harness.REPORT_TIMEOUT`) |
| `launch.Options.acpStartupTimeout`, `acpCancelGrace` | Optional numeric fields in seconds overriding the ACP handshake timeout and post-cancellation termination grace interval | Delegate to `harness.ACP_STARTUP_TIMEOUT` (`180` seconds) and `harness.ACP_CANCEL_GRACE` (`2` seconds) |
| `launch.Options.env` | Optional lookup function taking an environment variable name and returning a string or `nil`, used when expanding `{home}` | Falls back to runtime environment lookup |
| `harness.openReader` | Starts a stream reader subprocess from command array and optional settings (`name`, `timeout`, `cwd`, `env`), returning `{ read, close }` or an error reason | `timeout` defaults to 10 seconds (`harness.READER_TIMEOUT`); `name` defaults to joined command |
| `harness.runAcp` | `(options: AcpOptions) -> AcpResult` driving one ACP session over stdin/stdout (`program`, `args`, `workspace`, `prompt`, `transcriptPath`, `eventsPath`, `limit`, plus optional `env`, `timestamp`, `startupTimeout`, `cancelGrace`, `bare`, `matchCommand`) | `startupTimeout` defaults to `180` seconds, `cancelGrace` to `2` seconds, normal exit grace to `1` second, `bare` to `false`, and `timestamp` to UTC clock |
| `harness.ACP_STARTUP_TIMEOUT` | Numeric constant in seconds for ACP initialization and session creation | `180` |
| `harness.ACP_CANCEL_GRACE` | Numeric constant in seconds waited after sending a turn cancel notice before terminating the child process | `2` |
| `harness.runReport` | Runs a post-session reporting command given an argument list, a list of normalized stream events, and optional settings (`name`, `timeout`, `cwd`, `env`, `processEnv`), returning a `Reported` object or an error message string | `timeout` defaults to `harness.REPORT_TIMEOUT` (`10` seconds); `env` defaults to runtime environment access |
| `harness.REPORT_TIMEOUT` | Numeric constant giving the standard wait limit in seconds before terminating an unresponsive post-session reporting process | `10` |
| `harness.programs` | Returns lowercased executable basenames (without Windows suffix) gathered from every client pack launcher, optionally for a custom packs directory | Uses built-in `packs/` directory and caches the resulting set |

## Integration

A target manifest's `integrate` field chooses how accepted work reaches its
base branch.

| Strategy | Does |
| :--- | :--- |
| `branch` | Default. Leaves the run's branch intact and prints the merge command without moving the target |
| `fast-forward` | Fast-forwards the base branch to the run's head only when no worktree with `base` checked out (including the main checkout) holds tracked modifications; otherwise leaves the branch intact and notes why in the record |
| `pull-request` | Declared in schema, refused at the run's first node because publishing is an outward action behind a human decision |

## The commit plan

Clients never commit directly. Per-run internal state inside a worktree or
workspace lives under `.limen/local/run/`, holding the rendered attempt packet
(`packet.md`), commit plan (`commits.json`), completion marker, outgoing
handoff, and incoming `handoffs/<sender>.json` files. Everything under `.limen/`
is self-ignored by git and excluded from status fingerprints, commits, gates
(including `ownership` and `paths`), silo sync, and `limen work remove`. Run-time
`.limen/` folders inside worktrees contain no `limen.json` and are ignored by
upward target discovery; because git-ignored `.limen/` directories are absent
from worktrees, workflows reuse the target location captured at brief intake.

When work finishes, the client writes `.limen/local/run/commits.json`:

```json
{ "commits": [{ "message": "feat: add serving scaler", "files": ["src/scaler.js"] }] }
```

When a session has no edits to commit, it writes an empty `commits` list with a
non-empty `nothing` reason:

```json
{ "commits": [], "nothing": "The existing documentation already covers this change." }
```

The `nothing` reason appears in the run record. Steps omitting `allowNoChange`,
including `implement`, enforce strict plan checks and fail if closed untouched
without a commit plan or without a non-empty `nothing` reason. An agent step
that sets `"allowNoChange": true` (such as `document` in
`workflows/sprint.json`) succeeds on an untouched worktree even when no commit
plan file is written or when a zero-commit plan omits `nothing` entirely; in
that outcome, the agent step records a concise no-change summary, the plan gate
passes, and the downstream commit step completes cleanly without creating a new
commit and removes `.limen/local/run/commits.json` only when it exists on disk.
Supplying an empty or whitespace-only string for `nothing` is rejected even
under `allowNoChange`.

Whenever pending edits exist in the worktree, omitting the commit plan or
submitting a zero-commit plan fails regardless of `allowNoChange`. Plan
verification checks for pending edits before checking the `nothing` field and
enumerates every modified entry in its refusal so the agent sees what remains
uncommitted. In the deterministic `commit` step, upstream no-change eligibility
is detected by tracing backward along `next` links across intervening `gate`
nodes only (any other intermediate node kind stops the search). Whether closing
from an explicit `nothing` plan or an allowed planless no-change step, `commit`
fails if the run branch has zero commits ahead of base (even on a clean tree)
and succeeds only when at least one prior commit already exists ahead of base
with no modified or untracked files outside `.limen/`.

When a brief raises flags, the brief-driven session answers every flag in its
commit plan using `"version": 2` and an `answers` array matching the packet's
flag numbers:

```json
{
  "version": 2,
  "commits": [{ "message": "feat: add serving scaler", "files": ["src/scaler.js"] }],
  "answers": [
    { "flag": 1, "found": "Only docs/scaling.md lists default serving counts.", "evidence": "grep -rn servings docs/ printed docs/scaling.md:3" }
  ]
}
```

`found` states what was discovered and `evidence` cites how (a file path and
line, a command and output, or `"none found"` with the search run). Answering
that work remains undone counts as a deferral and is recorded as written. The
`plan` gate checks file coverage (ignoring `.limen/`, enumerating every modified
entry when a dirty worktree lacks a valid plan, and requiring a non-empty
`nothing` reason on a clean tree unless the snapshot sets
`allowNoChange: true`) and refuses unanswered brief flags (including during an
allowed planless zero-edit close), granting another attempt. Commit message
policy enforcement runs in the `commit` step and `commit-rules` gate; `plan`'s
pass summary reports commit count, single-commit file coverage, and answered
flag count without claiming message policy compliance. Brief flag answers
displayed in run records are captured from the commit plan when a write-profile
agent session closes on a brief-driven node. A plan omitting `version` is
version 1 (no flag answers), valid when no flags exist, and `commit` accepts
either version.

Before creating any commit, the deterministic `commit` step validates every
message against the composed commit policy, checks that every changed file
belongs to exactly one commit, and rejects unchanged files. It then creates
each commit in order from its listed files, deletes the spent plan (removing
the plan file conditionally during no-change commits only when it exists on
disk), and verifies that at least one commit sits ahead of base with no
modified or untracked files outside `.limen/`. Failing either post-commit check fails the
step with details of remaining changes. The `commit` step, `commit-rules` gate,
and `limen commits check` share one pure policy evaluator (see
[packs.md](packs.md)).

Changes left by a failed attempt remain in the worktree for the next attempt of
the same node. The next attempt's packet lists them under "What earlier
attempts left" with the attempt number, stating they are the attempt's to keep,
revise, or undo and that its plan commits whatever remains changed. A failed
attempt in an isolated silo leaves only files its role owns; later retries and
revisions receive those uncommitted non-ignored files within the role's read
scope with their saved contents intact, and deleting or renaming one removes
the prior path from the worktree on copy-back. Files committed by other nodes,
pre-existing changes, and files the role may not read are omitted. Each packet
records hashes of uncommitted files at open so subsequent packets identify
which attempt left each file; if a prior packet lacks hashes, the next packet
notes only that an earlier attempt left each file.

A packet's "Committing" section renders dynamically from the target's composed
commit policy, listing its layers, each rule in plain English with its reason,
a compliant example message, and the nothing-to-commit option. Unmapped checks
list their id and message, and forbidden patterns render by their `detail`
field so packets never name specific clients.

## The gates

| Gate | Fails when |
| :--- | :--- |
| `commands` | Before running verification commands, re-executes in the worktree (using the worktree environment) every target `setup` step declaring `paths` globs that match a file edited during the attempt (uncommitted worktree edits or attempt commits), in declared order while preserving each step's original positional identifier; setup steps without `paths` run only during initial setup and never re-execute here. Halts on the first non-zero exit (failing immediately with the step identifier and captured output) or on any non-ignored worktree modification left behind by re-execution (tracked edits, new untracked non-ignored files, or deletions outside `.limen/`, failing immediately and listing the sorted paths), skipping all verification commands and checks in either case. When a rerun finishes cleanly, merges new git-ignored paths into the run's pinned setup `outputs`, supplies them to silo construction, and persists them immediately on the run for retries and later siloed nodes even if silo construction or verification fails (failed or dirty reruns do not update pins, and disappeared paths are not pruned). Next runs brief `Done when` commands in the role's workspace (mandatory even when target `checks` or `seats` exist; a brief with zero `Done when` commands fails immediately): directly in the worktree for unrestricted roles and roleless runs, or inside a temporary silo of readable files for restricted roles (deleted immediately after `Done when` finishes). Then runs all applicable target standing `checks` in the full worktree with worktree environment variables, followed by every active check declared by packs in `seats` (after applying any seat `off` exclusions) in alphabetical seat-key order in the same worktree and environment. When a simple `Done when` command matches an applicable target standing check identically in executable, arguments, and normalized working directory (compared case-insensitively on Windows), the gate executes it once and surfaces that single pass or failure under both; commands containing shell operators, redirections, globs, variable or command expansions, comments, tilde prefixes, or leading environment assignments are never deduplicated, and restricted-role `Done when` commands inside a silo run independently because their working folder differs from the worktree. Target checks with `paths` globs run only when the attempt modified a matching file; checks without `paths` always run. Non-concurrent target standing checks run sequentially first in declared order, then eligible `concurrent: true` checks launch together when at least two exist and the runtime supports spawning child processes with cooperative scheduling (otherwise running sequentially), with each check writing an isolated command log, sibling concurrent checks finishing even when one fails, and outcomes reported by identifier in declared order. Applicable target checks run to completion, pass strictly on exit `0` (baseline-relative modes are unsupported), and capture at most the trailing 40 lines of combined stdout and stderr on failure (scanned backward from the end of each stream). Seated checks resolve strictly offline without personal layers from Limen's bundled `packs/` catalog (for `limen/` keys), from `.limen/local/packs/<id>/` via `.limen/limen.lock` (for bare keys declared in `target.sources`), or from `.limen/local/packs/@<library>/<pack>/` via `.limen/limen.lock` (for library keys whose `@<library>` is declared in `target.sources`, verifying that the recorded lockfile `tag` matches `<pack>/v<major>.<minor>.<patch>`), enforce `requires.limen` helper API compatibility, reject missing packs, `@limen` library references, lockfile or tag mismatches, undeclared bare or library seat keys, unknown `off` exclusions, or id/version mismatches naming both versions, provision `@limen` alias resolution on both Lune and Lute without editing pack or authored files (restoring or refreshing the stamped local isolated helper API copy and Luau alias configuration inside `.limen/local/` for installed packs, and staging bundled and non-exempt external packs without nested git metadata beside an isolated helper copy outside Limen's tree in a run-scoped staging folder or a run-keyed OS temporary folder when the run directory sits inside Limen's tree, replacing slashes with hyphens in temporary staging directory names formed from pack identifiers and sharing one staged copy across checks from one seat and pack layer within a gate run), and run active checks (omitting any check whose identifier appears in the seat's `off` list) using a settings JSON file written beside the snapshot outside the worktree; when a seated check includes `{findings}` in its run arguments, Limen stages a run-directory path outside the worktree, treats a missing file as a no-op, validates any written file against the findings schema after exit (discarding malformed JSON or schema violations, emitting a one-line diagnostic in `findings` and feedback, and failing the check even on exit `0`), retains valid reports in `logs/` beside the check log across both passing and failing exits using node id, attempt number, and check id (adding the seat slug on collision), and records the run-relative path in optional `findingsFile` on the seated check result (see [packs.md#seated-packs](packs.md#seated-packs)). When a run directory is configured, every executed setup rerun step, `Done when` command, target standing check, and seated check writes full verbatim stdout and stderr to `logs/<node>-<attempt>-<n>.log` inside the run directory (skipped setup steps and standing checks produce no log file), records its relative log location in details alongside executed command text and exit code on setup steps and seated checks, and appends a parenthesized log location note to failing summaries and feedback while keeping bounded failure excerpts (2000 bytes for `Done when`, 40 lines for setup reruns and standing checks; see [workflows.md#command-logs](workflows.md#command-logs)). Fails on any failing or dirty setup rerun, failing `Done when` command, non-zero target check, or non-zero/unstarted seated check, blocking commits and routing to `review`. Summaries report each re-executed setup step (omitting rerun messaging when none matched) and tally brief commands, target checks, and seated checks separately (omitting seated execution totals when none run), appending total and per-seat excluded check counts whenever any seated check is disabled through `off`, even when zero seated checks execute (excluding guide-only parts adds no excluded-check count); for siloed roles, summaries label `Done when` with the silo and target/seated checks with the worktree, separating failed clauses with semicolons, while unrestricted roles omit location labels. Details record `workspace` (`"silo"` or `"worktree"`), `checksWorkspace` (`"worktree"`), `setup` (empty array when no setup step matched), optional `setupOutputs` (omitted when no new git-ignored paths appear), optional `changed` (omitted unless a setup rerun fails cleanliness), `checks` array, `seated` array (empty when none run), and optional `seatedOff` array pairing each seat key with its excluded check identifiers (omitted when no seated checks are excluded) |
| `ownership` | Any file changed ahead of base lies outside the role's `owns` globs |
| `commit-rules` | External command-list gate script in `workflows/sprint.json` (accepting one version-1 snapshot argument; exiting `0` when all non-merge commits ahead of base satisfy the composed commit policy, `1` with findings on stdout when violated, or `2` with stderr diagnostics on execution error). Shares the pure commit evaluator with `limen commits check` and `commit` |
| `paths` | Any tool call reported by a client's stream reader (allowed or refused) named a path outside its worktree or workspace. Because allow-list wildcards over commands taking path flags (such as `-F <path>`, `--pathspec-from-file`, or `--manifest-path`) cannot block external reads on their own, `paths` inspects file tools, redirects, existing files or folders, new paths inside existing folders, wildcards reaching existing folders, flag values, quoted and unquoted command substitutions, and unresolvable paths. Null devices (`/dev/null`, `NUL`) and search patterns naming nothing in any existing folder do not fail. Calling a project tool declared through target `bin` by its bare name passes cleanly, whereas invoking the same binary through an explicit external absolute path fails as a workspace escape (see [targets.md#tool-directories](targets.md#tool-directories)) |
| `anchors` | Gate check on `condense` alongside `clearance`. Verifies every decision anchor in the handoff against tracked files in the sprint worktree and declared symbols before documentation and review, using the same path, glob, and `#Symbol` syntax and declaration rules as `limen notes check` (see [notes.md](notes.md)). Fails to `review` reporting both the decision label and every unresolved anchor when any target matches nothing |
| `clearance` | External command-list gate script in `workflows/sprint.json` (accepting one version-1 snapshot argument; exiting `0` when clean, `1` with stdout findings on violation, or `2` with stderr diagnostics on error). Inspects the judged attempt's pending handoff before falling back to a previously accepted handoff, with decision `anchors` stripped beforehand (and before delivery to `document`) so repository paths never reach the documentation writer while decision and reason prose remains subject to clearance. Treats every tracked file outside the receiver's readable scope as restricted whenever no sender input manifest (`seen`) was captured. Fails when a handoff carries a path or term forbidden to its receiver, or `8` consecutive words copied from restricted sender inputs (the brief, diff parts, transcripts, or files recorded in `inputs`). Because `condense` reads the brief, details written in the brief that are not forbidden paths, forbidden terms, or 8-word copies of restricted text can pass into the handoff. Embedding a guide in a receiver's packet does not cause `clearance` to reject a handoff that avoids restricted terms from that guide |
| `comments` | External command-list gate script in `workflows/sprint.json` (accepting one version-1 snapshot argument; exiting `0` when clean, `1` with stdout findings on violation, or `2` on invalid snapshot or `git` error). Inspects only newly added comment lines in modified or untracked Rust and Luau files (skipping other languages and `.limen/`), leaving untouched pre-existing blocks passing even when unrelated lines in the same file change. Fails when an added comment line names a milestone, sprint, step, or ADR, matches the commit policy's `planning-references` rule, or belongs to an implementation comment, opening module header, or doc comment block whose full resulting length exceeds the composed comment policy's active `implementation-lines`, `module-lines`, or `doc-lines` cap (where `doc-lines` checks only non-public declarations unless `public` is `true`). Adding even one line to an existing block subjects its full resulting length to the cap, emitting at most one finding per offending block at its first added line with its location, size, cap, and advice to relocate rationale into a note. Passing runs summarize active caps, or note that no comment block cap is configured when none of the three length rules is active (see [notes.md#comments-and-comment-baselines](notes.md#comments-and-comment-baselines)) |
| `plan`, `document-plan` | External command-list gate script in `workflows/sprint.json` (accepting one version-1 snapshot argument under snapshot schema `0.3.0`; exiting `0` on pass, `1` with stdout findings on refusal, or `2` with stderr diagnostics on error). Ignores `.limen/`, checks for pending worktree edits before inspecting `nothing`, and refuses a missing or zero-commit plan whenever edits exist while enumerating every modified entry. On a clean worktree, requires a commit plan with a non-empty `nothing` reason unless the snapshot sets `allowNoChange: true` (as `document` does in `workflows/sprint.json`), in which case omitting the plan file or omitting `nothing` in a zero-commit plan passes while an empty or blank `nothing` string is rejected. Verifies single-commit coverage of every changed file and answers for every brief flag (even during an allowed planless zero-edit close), and leaves message policy checks to `commit` and `commit-rules` |

Four sprint checks (`comments`, `plan`/`document-plan`, `commit-rules`, and
`clearance`) run as standalone external scripts in `workflows/sprint.json` with
explicit `claim` strings, backed by shared libraries (with pure shared commit
convention logic carrying no runtime-helper or harness dependency). Like all
command-list gates, they write full stdout and stderr to `logs/` when a run
directory is configured and record their executed command text, exit status,
and relative log location in node details and `Command logs` sections without
appending an inline log note to summary or feedback text. The built-in gate
registry (`NAMES`) and its frozen claims table (`CLAIMS`, shared with planning
records) hold three built-in gates (`commands`, `ownership`, and `paths`) to
keep execution and boundary enforcement inside the engine. Branch commit
existence and worktree cleanliness are verified by `commit` itself. The `limen`
pack registers four reusable guardrail plugs as additional gates in its sprint
override (see [plugs.md](plugs.md)).

## The record

`record` builds `record.json` through `record.build` (accepting a workflow
`View` and self path string) strictly from the run's files: a core brief
summary free of planning-methodology fields, inputs, pins, every visit, each
gate's last result, agent claims extracted from final answers beside those
results, handoffs, setup steps and preflight commands with results, brief flags
paired with answers captured from the commit plan at write-profile session
close, every human answer with its note, `interruptions` (a list of objects
holding `node`, `attempt`, `launcher`, `reason`, and `wait` description,
defaulting to an empty list), failed command logs gathered from recorded
visits in visit order and deduplicated by relative log location (unlike
`report.md`, which also includes failed checks from an active in-progress
node), and sprint-generated `notes` (with any `dropped` anchors), `skippedNotes`,
and any optional `notesSkipped` reason.
When gathering interruptions, `record` reads dedicated interruption
lists from closed agent node details when present and falls back to scanning
session records for interrupted entries so open or legacy runs remain visible.
On accepted, integrated sprints, `record` gathers anchored decisions from
recorded handoffs in sorted sender order and validates every anchor against
tracked files and blobs in git's object store at the integrated commit
(checking the recorded integration target first, then the integration head,
then the last recorded commit SHA) using the same rules as `limen notes check`
rather than reading the local checkout directory. When at least one anchor
resolves, `record` creates one Markdown note inside the target checkout's notes
directory (never inside the run's temporary worktree) keeping only resolving
anchors while recording omitted anchors and drop reasons. When no anchor
resolves, no note file is written and the decision is recorded as skipped with
its original anchors and drop reasons. The notes directory is created lazily
only when at least one decision has a surviving anchor, existing note files are
never overwritten, note creation is skipped without invoking git when the
target neither configures `planning` nor already has the default planning
directory in its checkout, and note writing is skipped with the cause recorded
when no integrated commit is recorded or its tree cannot be read (see
[notes.md#sprint-generated-notes](notes.md#sprint-generated-notes)). Stopped or
unintegrated runs emit no notes, and unanchored decisions stay solely in the
handoff. Record notices summarize the written note count and append counts for
dropped anchors on written notes and skipped decisions whenever non-zero; when
no integrated commit is available or readable, a notice states that no notes
were written and gives the reason. Written note metadata, dropped-anchor lists,
skipped decisions, and any skip reason are stored in run pins before rendering
so `record.json` and the rendered Markdown record rebuild deterministically
from saved run state alone.
It then renders `record.json` through the template named in `target.record`
(defaulting to `record`) and writes the Markdown record directly into the
target's `records/` directory as `<id>.md` on integration, or into the run
directory otherwise.

`base`'s default template opens with the brief identifier summary line and
displays the outcome, inputs, work and commits,
checks, flags and answers (or unanswered markers), claims, steps, launched
clients (with `Requested` and `Reported` model columns placed between
`Launcher` and `MCP servers`, displaying each session's requested model or
`client default` when unspecified alongside distinct reported answering models
in first-use order or `not reported` when absent, escaping pipe characters in
reported model names and report error text so Markdown tables stay intact), an
`Interruptions` section (omitted when the `interruptions` list is empty), a
`Command logs` section (omitted when no failed command has a recorded log)
listing each failed command's node identifier, optional check or step label,
single-line command text, optional exit status, and relative log location, an
`Uncommitted changes` section (omitted when no uncommitted tracked edits or
non-ignored untracked files exist upon worktree retirement) listing the saved
folder, `tracked.patch` when present, `untracked` folder when present, and each
copied untracked file, setup and preflight, a `Warnings` section (omitted when
empty) listing any discrepancies where an explicitly requested model differs
from a reported answering model, decisions (immediately following `Warnings`),
a single `Notes` section (omitted when nothing was written or skipped) listing
created notes with indented `Dropped anchor <anchor>: <reason>` bullets beneath
any note that omitted unresolvable anchors, skipped decisions rendered as
`Skipped: <decision> (<anchors>)` with indented `Dropped anchor` bullets below
(emitting one `Notes` heading even when every anchored decision is skipped), or
a run-level skip reason when note writing was skipped, and the brief verbatim.
Templates use a Mustache subset: `{{name}}` (escaped for Markdown tables),
`{{{name}}}` (raw), and `{{#name}}`, `{{^name}}`, `{{/name}}` sections. A
higher pack layer's template of the same name overrides `base`'s.

| Record or pin field | Default | Contents |
| :--- | :--- | :--- |
| `record.notes` | Empty list (`[]`) | Array of created note entries persisted via run pins, each holding `id`, `path`, `decision`, resolving `anchors`, formatted anchor text, and optional `dropped`; rendered under the `Notes` heading in Markdown run records |
| `record.notes[].dropped` | Omitted | Optional array of `{ anchor: string, reason: string }` entries naming anchors omitted from a written note and why each failed validation; rendered as indented `Dropped anchor <anchor>: <reason>` bullets beneath the note |
| `record.skippedNotes` | Empty list (`[]`) | Array of `{ decision: string, anchors: { string }, anchorsText: string, dropped?: { anchor: string, reason: string }[] }` entries for anchored decisions whose anchors all failed validation; rendered under the `Notes` heading as `Skipped: <decision> (<anchors>)` with indented `Dropped anchor` bullets below |
| `record.notesSkipped` | Omitted | Optional string explaining why note creation was skipped for the run (such as no planning folder configured on the target, or no integrated commit available or readable); persisted via run pins and rendered under the `Notes` heading when present |
| `pins.notes.skippedDecisions` | Omitted | Optional array of `{ decision: string, anchors: { string }, dropped: { anchor: string, reason: string }[] }` records persisted in run pins so `record.skippedNotes` and the rendered `Notes` section rebuild deterministically from saved run state |

The record date is pinned into `run.json` before rendering so `record.json` and
the rendered Markdown regenerate byte for byte from the run directory. Gate
descriptions use the gate node's declared `claim` when set, else look up
`record.CLAIMS` exclusively for the three built-in gates (`commands`,
`ownership`, and `paths`), and fall back to a generic exit-zero description for
script gates omitting `claim`.

## Worktree retirement and managing runs

Retaining a git worktree after every run accumulates heavy build outputs under
`~/.limen/worktrees/` (or the target's configured `worktrees` folder) across many
sprints, whereas the run's `limen/` branch preserves committed work compactly and
can be checked out again whenever needed. When a run finishes or stops and runs
`record`, Limen retires its worktree while keeping its `limen/` branch. In contrast,
initial setup hazard cleanup removes both the newly created worktree and its
empty branch when setup fails a hazard check.

### Uncommitted backups and branch cleanup

Git refuses to remove a dirty worktree without force, and forcing removal
directly would lose unsaved work from stopped or interrupted runs. Before
retiring a dirty worktree, Limen backs up uncommitted edits into an `uncommitted`
folder inside the run directory (`runs/<id>/uncommitted/`), skipping `.limen`
internal metadata and git-ignored files so build artifacts and internal files
are neither diffed nor copied:

- Tracked diffs against `HEAD`, including binary files, are written to
  `tracked.patch`.
- Non-ignored untracked files are copied into an `untracked` subfolder
  mirroring their relative directory hierarchy.

If backing up uncommitted edits fails for any reason, Limen aborts retirement,
leaves the worktree intact on disk, and reports the error rather than
force-removing the directory. Saved backup locations are persisted on the run
during both record-time retirement and retroactive pruning via `limen runs prune`
so run records and later inspections accurately report saved edits regardless
of when retirement occurred. When uncommitted changes are saved, the run record
renders an `Uncommitted changes` section naming the saved folder,
`tracked.patch` when present, the `untracked` folder when present, and each
copied untracked file; clean worktrees omit the section.

Whenever a run's `limen/` branch head is already contained in the target's base
branch and differs from the base branch itself, Limen deletes the branch during
retirement or pruning because keeping a landed or empty branch preserves no
extra history. Branches with unmerged commits ahead of base are preserved. When
a run does not specify a base branch, base resolution falls back to the
checkout's current symbolic branch, then `main`, `master`, or `HEAD`.

All git operations for worktree inspection, backup, retirement, pruning, and
reopening enable long-path support so deep Windows directory trees do not break
cleanup. On Windows, git can unregister a worktree while leaving its folder
behind with a non-empty directory error even with long paths enabled. Whenever
git unregisters a worktree and its directory remains on disk, Limen deletes that
leftover folder directly; if removal succeeds, no warning is printed, and a
warning naming the folder appears only if the directory still persists
afterward.

### Inspecting, pruning, and reopening runs

Three CLI commands manage runs and local `limen/` branches for a target:

```sh
lune run limen runs [--target <target>]
lune run limen runs prune [--target <target>]
lune run limen runs open <run-id> [--target <target>]
```

`limen runs` prints a table sorted ascending by run identifier showing `ID`,
`BRIEF`, `OUTCOME`, `BRANCH`, commits `AHEAD`, `IN-BASE` status, and `WORKTREE`
presence (with dashes for missing fields and `yes` or `no` for flags) for every
run and orphan `limen/` branch belonging to the target, or a no-runs notice when
none exist. It shares run directory resolution and lightweight run loading with
`limen coordinate` and status plug indexing: it scans an explicit runs directory
when supplied, otherwise the `runs` folder under `LIMEN_HOME` when set, otherwise
the user home Limen `runs` directory combined with the workspace `runs` directory
without duplicates, reading each run's manifest, checkpoint, and optional
awaiting state without loading full node records and deduplicating by non-empty
run identifier across directories. It checks recorded run directories, active
git worktrees, and
`~/.limen/worktrees/<target-id>/<run-id>` when a home directory is available
(using `USERPROFILE` then `HOME`), tolerating unset or blank home environment
variables without error so active and recorded runs stay inspectable in minimal
environments. Reusing the run standing labels used elsewhere in Limen, it
classifies entries as `accepted`, `stopped`, `waiting`, `client`, `unfinished`,
or `orphan`. Local `limen/` branches that lack a matching run record appear with
the `orphan` outcome so you can inspect, reopen, or clean up merged leftovers
after manual cleanup or interrupted work. Listing, pruning, and orphan
reopening inspect only local branches with the `limen/` prefix and ignore every
branch outside that namespace.

`limen runs prune` retires worktrees of ended runs and removes merged local
`limen/` branches that no longer have a worktree, including merged orphan
branches. It never modifies active or paused runs (`waiting`, `client`, or
`unfinished`) and never deletes a branch that is still checked out in any
worktree. It prints each action taken, or prints a notice and exits `0` when
nothing requires pruning; if any retirement or branch deletion fails, it exits
with status `1`.

`limen runs open <run-id>` recreates a retired worktree checked out to its
branch, reusing the run's recorded worktree directory when present and
otherwise deriving `~/.limen/worktrees/<target-id>/<run-id>` (via `USERPROFILE`
then `HOME`) or the checkout-relative `target.worktrees` location (see
[targets.md#worktrees](targets.md#worktrees)). When no run record matches, it
resolves an orphan `limen/` branch in the target using `--target` or inferred
target resolution and places its worktree under the target's default or
configured worktrees root. Reopening restores only committed branch contents
and fails with exit code `2` without creating anything if default home
resolution fails (both `USERPROFILE` and `HOME` unset or blank with no
`target.worktrees` override), or if the branch no longer exists, is already
checked out elsewhere, the destination worktree directory already exists, or
the run lacks target checkout and worktree details.

| Interface | Signature | Default and behavior |
| :--- | :--- | :--- |
| `limen runs` | `lune run limen runs [--target <target>]` | Infers the target from a seated `.limen/limen.json` above the working directory, a matching central target checkout, or the sole central target; checks recorded directories, active git worktrees, and `~/.limen/worktrees/<target-id>/<run-id>` when home is available while tolerating missing `USERPROFILE` and `HOME` without error; prints a table sorted by run identifier of `ID`, `BRIEF`, `OUTCOME` (`accepted`, `stopped`, `waiting`, `client`, `unfinished`, or `orphan`), `BRANCH`, `AHEAD`, `IN-BASE`, and `WORKTREE` (dashes for missing fields, `yes` or `no` for flags) for runs and orphan local `limen/` branches, or a no-runs notice |
| `limen runs prune` | `lune run limen runs prune [--target <target>]` | Uses the same target resolution as `limen runs`; retires worktrees of ended runs (saving uncommitted backups and persisting metadata), deletes merged local `limen/` branches lacking worktrees when distinct from base, leaves `waiting`, `client`, and `unfinished` runs and checked-out branches untouched, prints each action or a notice and exits `0` when clean, and exits `1` if any retirement or branch deletion fails |
| `limen runs open` | `lune run limen runs open <run-id> [--target <target>]` | No default run id; `--target` is omitted and used only to resolve an orphan local `limen/` branch when no run record matches. Reuses the run's recorded worktree directory when present or derives `~/.limen/worktrees/<target-id>/<run-id>` (or checkout-relative `target.worktrees`) via the runtime environment, restores committed branch contents only, and exits `2` without creating anything if default home resolution fails without a `target.worktrees` override, or if the branch is missing, already checked out elsewhere, the destination directory exists, or the run lacks target checkout and worktree details |
| `--target` | `--target <id or directory>` | Omitted by default; target-scoped commands infer the target from the working directory or central targets and exit with status `2` when no target can be inferred or multiple central targets exist without `--target` |
| `Uncommitted changes` record section | Rendered in Markdown run records under an `Uncommitted changes` heading | Omitted when no uncommitted tracked edits or non-ignored untracked files exist upon worktree retirement; lists the saved `uncommitted` folder, `tracked.patch` when present, `untracked` folder when present, and each copied untracked file |

Combining multiple accepted, unlanded run branches onto a shared integration
branch, reporting disk usage for remaining worktrees, and automatically
reapplying saved `tracked.patch` files or restoring copied untracked files
during `limen runs open` are not built yet.
