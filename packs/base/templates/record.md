{{! The default record: a run as its trace shows it, rendered from record.json. }}
# {{title}}

{{outcome.ended}}, closed {{run.closed}}. Run `{{run.id}}` of {{run.workflow}}, {{run.policy}}, for the brief `{{brief.id}}`. {{integration.summary}} {{outcome.costText}}.

## Inputs

| Input | Value |
| :--- | :--- |
{{#inputs}}
| `{{name}}` | {{value}} |
{{/inputs}}

## Work

{{#work.branch}}
{{brief.target}}, as {{brief.role}}, on `{{work.branch}}` from `{{work.baseShort}}`.
{{/work.branch}}
{{^work.branch}}
No worktree was made.
{{/work.branch}}

{{#work.commits}}
- `{{short}}` {{subject}}
{{/work.commits}}
{{^work.commits}}
No commit was made.
{{/work.commits}}
{{#uncommitted}}

## Uncommitted changes

Uncommitted changes from the worktree were saved in the run directory under `{{dir}}`.
{{#patch}}
- Tracked edits patch: `{{patch}}`
{{/patch}}
{{#untrackedDir}}
- Untracked files under `{{untrackedDir}}`:
{{/untrackedDir}}
{{#untracked}}
  - `{{.}}`
{{/untracked}}
{{/uncommitted}}

## Checks

| Claim | Gate | Result |
| :--- | :--- | :--- |
{{#gates}}
| {{claim}} | `{{id}}` | {{result}}: {{summary}} |
{{/gates}}
{{^gates}}
| Nothing | No gate ran | |
{{/gates}}
{{#flags.1}}

## Flags

Each flag the brief raised, with the answer the work's commit plan gave it beneath. Whether an answer answers the flag or defers it is for the reader to judge.

{{/flags.1}}
{{#flags}}
- Flag {{number}}: {{flag}}
{{#answered}}
  - Found: {{found}}
  - Evidence: {{evidence}}
{{/answered}}
{{^answered}}
  - **Unanswered**
{{/answered}}
{{/flags}}
{{#claims.1}}

## Claims beside checks

Each sentence of the agent's final answer that names what a gate checks, found by keyword, beside that gate's result.

| Gate | Result | What the agent said | |
| :--- | :--- | :--- | :--- |
{{/claims.1}}
{{#claims}}
| `{{gate}}` | {{result}} | {{said}} | {{#contradicted}}**Contradicted**{{/contradicted}} |
{{/claims}}

## Steps

| # | Node | Kind | Result | Summary |
| :--- | :--- | :--- | :--- | :--- |
{{#nodes}}
| {{n}} | `{{id}}` | {{kind}}{{#asCheck}}, as a check{{/asCheck}} | {{status}} | {{summary}} |
{{/nodes}}
{{#setup.1}}

## Setup

Each step of the target's setup, run in the worktree before any session.

| Node | Step | Result |
| :--- | :--- | :--- |
{{/setup.1}}
{{#setup}}
| `{{node}}` | `{{command}}` | {{status}} |
{{/setup}}
{{#preflight.1}}

## Preflight

Each Done when command, run on the unchanged base in the workspace the role works in, before any session.

| Node | # | Command | Expected | Result | Where |
| :--- | ---: | :--- | :--- | :--- | :--- |
{{/preflight.1}}
{{#preflight}}
| `{{node}}` | {{index}} | `{{command}}` | {{expected}} | {{result}} | {{workspace}} |
{{/preflight}}
{{#packets.1}}

## Packets

Each agent node's packet, as the run gave it to a client, by its hash.

{{/packets.1}}
{{#packets}}
- `{{node}}`, attempt {{attempt}}: `{{sha256}}`
{{/packets}}
{{#clients.1}}

## Clients

Each client a launcher started, as it reported itself.

| Node | Attempt | Launcher | Requested | Reported | MCP servers | Spent | Turns | Ended |
| :--- | ---: | :--- | :--- | :--- | :--- | ---: | ---: | :--- |
{{/clients.1}}
{{#clients}}
| `{{node}}` | {{attempt}} | {{launcher}} | {{model}} | {{reported}} | {{servers}} | {{spent}} | {{turns}} | {{ended}} |
{{/clients}}
{{#tooled.1}}

The tools each client said it had when it started.

{{/tooled.1}}
{{#tooled}}
- `{{node}}`, attempt {{attempt}}, {{count}}: {{names}}
{{/tooled}}
{{#interruptions.1}}

## Interruptions

Each session cut off before it finished, with the reader's reason and the wait before the next try.

{{/interruptions.1}}
{{#interruptions}}
- `{{node}}`, attempt {{attempt}} ({{launcher}}): {{reason}}; {{wait}}.
{{/interruptions}}
{{#rechecks.1}}

## Rechecks

Each failed agent node a person had judged again: its checks, run once more on
its workspace as its last attempt left it, with no new attempt and no client.

{{/rechecks.1}}
{{#rechecks}}
- `{{node}}`, attempt {{attempt}}, asked by {{by}}, at commit `{{commit}}` of the framework: {{note}}
  - Before: {{before}}
  - Again: {{after}}
  - The workspace was found as the attempt left it by {{compared}}.
{{/rechecks}}
{{#retries.1}}

## Retries

Each failed agent node a person had tried again from the question its failure
led the run to: a new attempt, given what its last attempt failed on.

{{/retries.1}}
{{#retries}}
- `{{node}}`, as attempt {{attempt}}, from `{{at}}`, asked by {{by}}, at commit `{{commit}}` of the framework: {{note}}
{{/retries}}
{{#found.1}}

## What failed or was retried

{{/found.1}}
{{#found}}
- {{.}}
{{/found}}
{{#logs.1}}

## Command logs

Each failed command's full output in the run folder.

{{/logs.1}}
{{#logs}}
- `{{node}}`, {{#label}}{{label}}: {{/label}}`{{command}}`{{#exitPart}}{{exitPart}}{{/exitPart}}: `{{log}}`
{{/logs}}
{{#handoffs.1}}

## Handoffs

{{/handoffs.1}}
{{#handoffs}}
- `{{from}}` handed `{{to}}` a `{{schema}}`.
{{/handoffs}}
{{#notes.1}}

## Notes

Each anchored decision written as a note in the target's notes folder.

{{/notes.1}}
{{#notes}}
- `{{path}}`: {{decision}} (`{{anchorsText}}`)
{{#dropped}}
  - Dropped anchor `{{anchor}}`: {{reason}}
{{/dropped}}
{{/notes}}
{{#skippedNotes.1}}
{{^notes.1}}

## Notes
{{/notes.1}}

Decisions skipped because none of their anchors resolved.

{{/skippedNotes.1}}
{{#skippedNotes}}
- Skipped: {{decision}} (`{{anchorsText}}`)
{{#dropped}}
  - Dropped anchor `{{anchor}}`: {{reason}}
{{/dropped}}
{{/skippedNotes}}
{{#notesSkipped}}

## Notes

No notes were written: {{notesSkipped}}.
{{/notesSkipped}}
{{#warnings.1}}

## Warnings

{{/warnings.1}}
{{#warnings}}
- {{.}}
{{/warnings}}

## Decisions

{{#answers}}
- {{question}} **{{option}}**, {{how}}.{{#note}} Note: {{note}}{{/note}}
{{/answers}}
{{^answers}}
No question was asked.
{{/answers}}

## The brief

{{{brief.fence}}}
{{{brief.text}}}
{{{brief.fence}}}
