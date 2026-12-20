# Conformance with frontier practice

Each standard this repository holds itself to, the system it comes from, the
command that produces the evidence, and what that command gave on 2026-10-15
at Dew `d3e61b9`. A row with nothing built behind it says so; it is not met.

| Standard | Exemplar | Command | Result | Status |
| :--- | :--- | :--- | :--- | :--- |
| Context served on demand over MCP, not pasted | Stripe Toolshed, Uber MCP Gateway | none (removed) | Historically verified with the MCP Inspector and `ctx serve`, which has since been removed; session isolation now relies on workspace materialization and siloed Git repositories, and workers receive context and notes through work packets and `jig notes` commands | Removed |
| Harness-neutral execution | Spotify Xirp | Criterion 6: the Surfaces run with a second harness | One harness is implemented, Claude Code. The interface in `src/harness/` is built for a second, and nothing outside it names Claude Code | Not built yet |
| Deterministic and agentic nodes, separated | Stripe blueprints, Shopify Roast | `lune run scripts/check-imports`; `lune run tests/run` | "checked 1 deterministic and gate node module(s): none reaches a harness", exit 0. The tests pass: a deterministic node's context has no harness, its tools refuse to start `claude`, a gate module requiring the harness fails `check-imports`, and an agent node declaring 3 retries is refused, so the cap is 2 | Met |
| Validation before judgement | Google migrations, Airbnb | `lune run tests/run`; `lune run jig checks <target> --checkout <directory>` | The standalone oracle subsystem has been removed and replaced by top-level target `checks` executed through a shared workspace helper: on every sprint, the `commands` gate automatically runs applicable target checks right after brief `Done when` commands (blocking commits and routing to review on any non-zero exit), and `jig checks` runs setup and standing checks manually outside the target's primary checkout | Met |
| Feedback that an optimizer can use | DSPy GEPA | none (removed) | Automated prose metrics, reference bands, and house prose constraint checks have been removed; Dew's voice and content-flow rules survive as readable Markdown guides in `packs/dew/guides/` | Removed |
| Layered, pinned context | Kiro steering, Renovate presets, Kustomize | none yet | A target pins a pack version (`targets/dew.json` names `dew@0.2.0`), and every pack declares `extends`, empty in all three. Nothing composes base, product and target, so no test shows a target's override winning | Not built yet |
| Portable packaging | Agent Skills | none yet | Nothing exports pack guides or role charters as a skill folder | Not built yet |
| Ownership as data | Backstage, CODEOWNERS | `lune run jig scope check` | Aether 316, Dew 299 and dew-platform 35 tracked files, each mapped to exactly one role: 0 unmapped, 0 owned twice, exit 0 | Met |

Three of eight rows are met by active checks, two were removed with the MCP
context service and prose calibration stack, and three remain unbuilt in this
snapshot.
