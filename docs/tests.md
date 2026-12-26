# Test suite

`lune run tests/run [--jobs <n>]` runs the full suite from a single shared
registry covering all core modules (including pack-and-target validation) and
automatically discovered tests from installed client packs. Passing `--jobs <n>`
(or `--jobs=<n>`) shards modules across up to `<n>` isolated child processes.
`lune run tests/only <name>` runs one core test module or one installed pack's
test suite (`<pack-id>` or `pack:<name>`, with no default target). Keeping one
shared registry guarantees that serial runs, sharded runs, and single-module
runs cover the exact same set of test modules.

## Output, timing report, and failure summary

Both `tests/run` and `tests/only` delegate check reporting, timing collection,
failure summary tracking, and protected module execution to one shared suite
runner so full-suite and single-module runs produce identical output and error
handling across both Lune and Lute. Passing checks begin with `pass` followed
by two spaces, failing checks begin with `FAIL` followed by two spaces, and
detail lines are indented with six spaces.

Every full suite run appends a timing report after all checks finish: a
heading, per-module elapsed durations ordered longest to shortest, and an
overall total. When checks fail in either `tests/run` or `tests/only`, a
compact failure summary appears before the failure tally and the process exits
with status `1`. Each summary entry combines the module name, check label, and
detail text on one line, collapsing embedded line breaks to single spaces and
truncating detail text at 160 characters.

Timing lines and failure-summary lines are indented and never begin with the
status prefixes used by automated result counters, keeping timing output
compatible with scripts that tally passing and failing check lines.

### Uncaught module errors and shared runner

The shared runner executes each test module inside an error trap so a crashing
module registers as a failure instead of aborting or stalling the run. When a
module throws an uncaught error, the runner extracts the first non-empty line
of the stringified error (or a placeholder message if blank), emits a single
`FAIL` line pairing the module name with that line, adds the failure to the
summary, records the module's elapsed duration, and continues to any remaining
modules before exiting with status `1`. Extra lines and stack traces beyond the
first non-empty line are omitted so uncaught crashes keep the one-line format
expected by automated result counters.

`tests/only` also traps errors raised while loading the requested module and
prints the failure summary; in `tests/run`, upfront module imports execute
outside the shared runner, so error trapping applies while running loaded
module functions. Both entrypoints wrap post-suite shared fixture cleanup in an
error trap and silently suppress cleanup errors so partial state left by a
crashing module cannot suppress timing output, failure summaries, or a nonzero
exit code.

Constructing a runner accepts optional `print`, `clock`, and `initialModule`
overrides so regression tests can drive the same runner logic in memory and
inspect captured output without spawning external processes.

| Runner interface | Signature and behavior | Default |
| :--- | :--- | :--- |
| `runner.new` | Accepts an optional options table with `print`, `clock`, and `initialModule` fields and returns a `Runner` | `print` uses runtime output, `clock` uses runtime clock, and `initialModule` defaults to `suite` |
| `runner.firstLine` | Accepts an unknown error value and returns its first non-empty line as a single-line string | Returns a placeholder string indicating no error message when the converted text contains no non-empty line |
| `Runner.run` | Accepts a module name string and a module callback receiving a `Report` function; returns `true` whenever the module returns normally (even if checks inside it failed) and `false` only when the module throws an uncaught error | Required parameters |
| `Runner.report` | Accepts a boolean outcome, a label string, and a detail string; emits a formatted result line and records failures under the active module name | Required parameters |
| `Runner.recordTiming` | Accepts a module name string and elapsed seconds number; appends an entry to recorded timings | Required parameters |
| `Runner.failures` | Takes no arguments and returns the current failure count | Starts at `0` |
| `Runner.failedChecks` | Takes no arguments and returns a list of failure summary strings | Starts empty |
| `Runner.timings` | Takes no arguments and returns a list of timing objects with `name` and `seconds` fields | Starts empty |
| `runner.leakedWorktrees` | `(homeDir: string) -> list of strings`; inspects the `.limen/worktrees` location under `homeDir` (treating a regular file there as a leak and checking up to one nested directory level beneath it) and returns every leaked entry | Returns an empty list when the worktrees location under `homeDir` is absent or contains no entries |
| `runner.checkHomeWorktrees` | `(suite: Runner, homeDir: string) -> boolean`; checks `homeDir` with `runner.leakedWorktrees`, records a `home-worktrees-guard` result on `suite` (reporting any leaked entries on failure), and returns whether the guard passed | Records a passing `home-worktrees-guard` check and returns `true` when no leaked entries exist |

## Sharded execution and timing cache

Both `tests/run` and the Lune-hosted Lute suite wrapper accept `--jobs <n>` or
`--jobs=<n>` (defaulting to `1`) to shard test modules across isolated
single-module child processes. Invalid values for `--jobs`, including zero,
negative numbers, decimals, non-numeric strings, or a missing value, exit
immediately with status `2`.

Each sharded worker runs one module in its own child process with a unique
temporary home directory and scratch identifier, eliminating cross-module
filesystem collisions. Workers buffer all output until each child exits so
lines never interleave across concurrent processes. Passing `--jobs` greater
than `1` directly to `tests/run` under Lute is unsupported and exits with
status `2` because Lute lacks child process spawning; sharded Lute runs go
through the Lune-hosted Lute suite wrapper, which always captures child output
through pipes rather than redirecting to files because Lute hangs when printing
directly to a file. Limen's own target configuration runs both test suite checks
concurrently with four workers apiece.

To minimize worker tail latency, sharded runs schedule modules slowest-first
using a per-runtime timing cache updated atomically after every full run.
Missing, empty, or malformed timing caches never abort a run and fall back
cleanly to registration order. Setting `LIMEN_TEST_MODULES` to a comma-separated
list of module names restricts which registered modules the test runners
execute; partial runs filtered by `LIMEN_TEST_MODULES` do not overwrite saved
timings.

Each sharded worker watches its child on a background loop for two kinds of
timeout, polled on a short fixed interval. A silence window, 240 seconds by
default, resets whenever the child writes a line to either standard output or
standard error; once a child goes quiet that long, the run fails and names the
affected module as having produced no output. `tests/run` and the
Lune-hosted Lute suite wrapper also give each child a 1800-second ceiling on
its total running time, independent of how much it prints, and fail the run
under a separate label naming that ceiling once a child runs that long
overall. Because both checks are polled rather than fired the instant a
threshold is crossed, the actual stop can lag the configured limit by a small
fraction of a second. Strict completion accounting records spawn errors,
worker exceptions, either kind of timeout, missing terminal status lines,
inconsistent exit codes, and any listed module that failed to run as explicit
named failures so crashed, hung, or dropped workers cannot silently bypass
test coverage.

## Self-contained fixtures and runtime efficiency

The suite runs entirely on neutral fixtures so it passes in any isolated clone
or worktree without depending on external project targets, packs, or sibling
checkouts. Full verification of pack layering, person-layer composition, commit
and comment policies, scope boundaries, target checks, and repository-local
`limen init` (drafting `.limen/limen.json` and a local pack, updating the local git
exclude list without touching tracked ignore files, and refusing overwrites or
invalid git trees) uses neutral fixtures. Shared framework tests use neutral
fixture client packs, passthrough readers, and dynamically loaded neutrality
lists to verify launcher templating, pack override precedence, quoting safety,
reader lifecycle, and withholding without hardcoding real client or project
names. Client-specific tests (launcher, quoting, program-refusal, upward-file,
and reader checks) and stream fixtures live inside their owning client
packs and are discovered automatically by `tests/run` and `tests/only` whenever
an installed pack follows the pack test convention. Interrupted and refusal stream fixtures in client packs
are constructed synthetically to match each client's stream shape until live
interrupted streams are captured. Automated ACP verification (covering
handshake, live mid-turn persistence, chunk coalescing, permission decisions,
timeouts, and slow startup) runs exclusively against a deterministic,
file-synchronized local scripted JSON-RPC stdio agent and never invokes
external agent clients, requires credentials or network access, or alters
client configuration.

Before executing suites, `tests/run` creates an isolated temporary directory
and assigns it to `HOME` and `USERPROFILE` through `Runtime.setEnv`, leaving
all other environment variables shared with the host. Serial, single-module
(`tests/only`), and sharded invocations all assert before loading or running
any test module that both home environment variables and the resolved worktree
root fall inside the allocated temporary home folder, refusing to execute any
module if that preflight check fails. Verifying home isolation upfront ensures
an accidental removal of the home redirect cannot let suites pass while
mutating the user's real home directory. Setting
`LIMEN_TEST_SKIP_HOME_REDIRECT=1` suppresses temporary home redirection
specifically when testing enforcement of that preflight guard. Redirecting
those two home variables keeps external runs writing worktrees in your real
user home from interfering with the suite while catching any test that leaks a
worktree into the default home location. Test fixtures configure explicit
checkout-relative `worktrees` paths, tests that explicitly require a home
directory receive it through injected environment lookup functions rather than
relying solely on process globals, and sprint fixtures append any non-empty
planning root to their repository-local git exclude list so git staging is
independent of user-global ignore configuration. After all suites finish,
`tests/run` runs `home-worktrees-guard` against the temporary home directory
through `runner.checkHomeWorktrees` and deletes that temporary directory on a
best-effort basis, suppressing removal errors.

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
of skipping when subprocess control is absent. Launcher, live streaming transcript, ACP session execution, budget-ceiling,
retry, and spawned-client timer-cleanup tests that require spawning and
terminating external client processes skip on runtimes without bidirectional
subprocess spawning and termination support, such as Lute (printing a skip
notice when spawning is unavailable, while still running pure command-matcher
checks). Client pack tests exercising reader processes or self-timing launchers
likewise skip when the host runtime cannot spawn subprocesses.

The `guards` suite runs automatically inside `tests/run` and standalone via
`lune run tests/only guards`. It tests all four guardrail plugs on fixtures,
default no-settings behavior, worktree settings resolution, this repository,
the `check-imports` and `check-neutrality` wrappers, the `limen` sprint workflow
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
| `--jobs` | `--jobs <n>` or `--jobs=<n>` on `tests/run` and the Lute suite wrapper accepting a positive integer worker limit; invalid values or `--jobs` greater than `1` directly under Lute exit with status `2`. Sharded workers go idle after 240 seconds of silence by default, and `tests/run` and the Lute suite wrapper also stop a child after 1800 seconds total regardless of output | `1` (serial in-process execution) |
| `LIMEN_TEST_MODULES` | Environment variable holding a comma-separated list of test module names to restrict which modules the test runners execute; filtered partial runs do not overwrite saved timings | Unset (all registered core and pack test modules run) |
| `LIMEN_TEST_SKIP_HOME_REDIRECT` | Environment variable set to `1` to suppress temporary home redirection when testing enforcement of the home isolation preflight check | Unset (temporary home redirection is active) |
| `tests/only` | `only <name>` accepting a core test module name, an installed pack identifier, or explicit `pack:<name>` | None |
| `pack:<name>` | Module selector argument accepted by `tests/only` alongside core module names to invoke a discovered pack's test suite explicitly | None |
| `home-worktrees-guard` | Automated post-suite verification step in `tests/run` (via `runner.checkHomeWorktrees` and `runner.leakedWorktrees`) inspecting the `.limen/worktrees` location inside the suite's isolated temporary home directory, treating a regular file there as a leak and checking up to one nested directory level beneath it | Runs automatically on every full suite run, passing only when the worktrees location is absent or empty and failing with every leaked entry reported otherwise |
| `analyze-warnings` | Registered test suite entry point invoking a reporter callback with assertion status, description, and diagnostic detail | None |
| `tests/canary` (`confinement.run`) | `(report: Report, options?: { launcher?, model?, bare? }) -> number`; CLI accepts optional `--launcher <id>`, `--model <model>`, and `--bare` | First installed client pack alphabetically, client default model (`model` omitted), and hardening enabled (`bare = false`) |
| `tests/canary --handoff` (`delivery.handoff`) | `(report: Report, options?: { launcher?, model? }) -> number`; CLI accepts optional `--launcher <id>` and `--model <model>` | First installed client pack alphabetically and client default model (`options` omitted) |
| `tests/pull-live` | CLI accepts optional `--launcher <id>`, `--model <model>`, and `--bare` | First installed client pack alphabetically, client default model, and hardening enabled (pass `--bare` to disable hardening) |

Per-module timeout limits during serial single-process runs, parallelizing test
cases within a single test module, selective test execution based on changed
files, isolating test suite environment variables beyond `HOME` and
`USERPROFILE`, and replacing the hand-written schema validation suites are not
built yet.
