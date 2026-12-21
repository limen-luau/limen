# Test suite

`lune run tests/run` runs the full suite, including automatically discovered
tests from installed client packs. `lune run tests/only <name>` runs one core
test suite or one installed pack's test suite (with no default target).

## Output, timing report, and failure summary

Every full suite run appends a timing report after all checks finish: a
heading, per-module elapsed durations ordered longest to shortest, and an
overall total. When checks fail, a compact list naming each failing check and
its module appears before the failure tally.

Timing lines and failure-summary lines are indented and never begin with the
status prefixes used by automated result counters, keeping timing output
compatible with scripts that tally passing and failing check lines.

## Self-contained fixtures and runtime efficiency

The suite runs entirely on neutral fixtures so it passes in any isolated clone
or worktree without depending on external project targets, packs, or sibling
checkouts. Full verification of pack layering, person-layer composition, commit
and comment policies, scope boundaries, target checks, and repository-local
`jig init` (drafting `.jig/jig.json` and a local pack, updating the local git
exclude list without touching tracked ignore files, and refusing overwrites or
invalid git trees) uses neutral fixtures. Shared framework tests use neutral
fixture client packs, passthrough readers, and dynamically loaded neutrality
lists to verify launcher templating, pack override precedence, quoting safety,
reader lifecycle, and withholding without hardcoding real client or project
names. Client-specific tests (launcher, quoting, program-refusal, upward-file,
and reader checks) and stream fixtures live inside their owning client
packs and are discovered automatically by `tests/run` and `tests/only` whenever
an installed pack follows the pack test convention. Interrupted and refusal
stream fixtures in client packs are constructed synthetically to match each
client's stream shape until live interrupted streams are captured.

The suite keeps runtime low while preserving fixture coverage through four
techniques:

- **Per-process fixture template and shared read-only run:** Each test process
  caches one prepared fixture template (cloned on demand) and reuses one
  read-only accepted sprint run across modules. Temporary directories for both
  are removed automatically when `tests/run` or `tests/only` exits. Any test
  that mutates run state, workspace files, or records creates its own isolated
  fixture, and record round-trip checks compare regenerated output in memory
  instead of writing to disk.
- **In-memory execution and direct validation:** Workflow steps execute in
  memory and deterministic validators are called directly unless CLI parsing,
  launcher spawning, or multi-stage routing is under test, and focused suites
  skip unrelated stages.
- **Streamlined launcher test client:** Launcher and queue tests that do not
  exercise the `work` CLI use a streamlined test client that reads active
  packet data directly and writes completion markers, avoiding nested shell
  spawns per simulated turn while exercising real launcher spawning, reporting,
  and budget caps.
- **Trimmed concurrency pacing:** Artificial sleeps and polling intervals in
  concurrency tests are kept short, launcher interruption retry tests pass
  zero-second `launch.Options.retryWaits` overrides instead of waiting on the
  production 5-second and 15-second backoff delays, and locked queue runners
  terminate right after verifying lock refusal, while behavioral timeouts such
  as wall-clock session limits keep their real semantics.

## Runtime coverage, pack tests, and live runners

Flag-answering workflow tests execute in memory on both Lune and Lute instead
of skipping when subprocess control is absent. Launcher, live streaming
transcript, budget-ceiling, and retry tests that require spawning and
terminating external client processes skip on runtimes without subprocess
termination support, such as Lute. Client pack tests exercising reader
processes or self-timing launchers likewise skip when the host runtime cannot
spawn subprocesses.

The `guards` suite runs automatically inside `tests/run` and standalone via
`lune run tests/only guards`. It tests all four guardrail plugs on fixtures,
default no-settings behavior, worktree settings resolution, this repository,
the `check-imports` and `check-neutrality` wrappers, the `jig` sprint workflow
override, and whole-tree published schema and glossary checks. The
`analyze-warnings` suite runs in `tests/run` and standalone via
`lune run tests/only analyze-warnings`, testing the shared static analysis
classifier (`isLogLine`, `classifyLine`, `collect`, and `formatSummary`; see
[runtimes.md#type-checking](runtimes.md#type-checking)) without spawning
`luau-lsp`. Schema-checker unit tests live in `schema`, and validator parity
tests live in `agreement` (which loads repository base workflows when checking
overrides). Installed client packs following the pack test convention run
automatically in `tests/run` and individually via
`lune run tests/only <pack-id>`.

Live client integration runners (`tests/run --live`, `tests/canary`, and
`tests/pull-live`) are opt-in and excluded from the default suite. Omitting
`--launcher` picks the alphabetically first installed client pack and leaves
model selection to that client. `tests/pull-live` does not add client installer
directories to `PATH`, so the chosen client binary must already be reachable on
`PATH`; pass flags or set `PATH` manually when targeting a specific client,
model, or binary location.

| Runner / Interface | Signature or flags | Default |
| :--- | :--- | :--- |
| `tests/only` | `only <name>` accepting a core test suite name or an installed pack identifier | None |
| `analyze-warnings` | Registered test suite entry point invoking a reporter callback with assertion status, description, and diagnostic detail | None |
| `tests/canary` (`confinement.run`) | `(report: Report, options?: { launcher?, model?, bare? }) -> number`; CLI accepts optional `--launcher <id>`, `--model <model>`, and `--bare` | First installed client pack alphabetically, client default model (`model` omitted), and hardening enabled (`bare = false`) |
| `tests/canary --handoff` (`delivery.handoff`) | `(report: Report, options?: { launcher?, model? }) -> number`; CLI accepts optional `--launcher <id>` and `--model <model>` | First installed client pack alphabetically and client default model (`options` omitted) |
| `tests/pull-live` | CLI accepts optional `--launcher <id>`, `--model <model>`, and `--bare` | First installed client pack alphabetically, client default model, and hardening enabled (pass `--bare` to disable hardening) |

Running Lune and Lute test suites concurrently and replacing the hand-written
schema validation suites are not built yet.
