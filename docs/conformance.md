# Conformance with frontier practice

Each standard limen holds itself to, the system it comes from, the command that
produces the evidence, and what that command reports. Run any command from the
repository root to see the evidence for yourself. A row with nothing built
behind it says so; it is not met.

| Standard | Exemplar | Command | Result | Status |
| :--- | :--- | :--- | :--- | :--- |
| Client-neutral execution | Spotify Xirp | `lune run tests/only clients`; `lune run scripts/check-neutrality` | Every client is a pack with one or more launchers and optional stream reader and post-session report processes. Four ship with limen: `antigravity`, `claude-code`, `codex` and `gemini`. The neutrality check refuses a client's name anywhere outside its own pack | Met |
| Deterministic and agentic nodes, separated | Stripe blueprints, Shopify Roast | `lune run scripts/check-imports`; `lune run tests/run` | Deterministic nodes, gates and conventions may not reach a client: the `deterministic-and-gates` layer rule refuses the import, and the check reports no violations. An agent node is capped at two retries | Met |
| Validation before judgement | Google migrations, Airbnb | `lune run tests/only target-checks` | A target's standing `checks` run on every sprint in the `commands` gate, after the brief's `Done when` commands and over the whole worktree, and any failure sends the attempt back before review | Met |
| Layered, pinned context | Kiro steering, Renovate presets, Kustomize | `lune run tests/only layering` | A project's pack extends `base` at a pinned version, a person's layer and a target's layer compose over it, and the tests show an upper layer's rule winning and a removal taking effect | Met |
| Ownership as data | Backstage, CODEOWNERS | `lune run limen scope check limen` | Every tracked file maps to exactly one role: 0 unmapped, 0 owned twice | Met |
| Context served on demand over MCP | Stripe Toolshed, Uber MCP Gateway | none | Not adopted. A session receives its context in a work packet built for its role, and notes through `limen notes`, so what a role may not read never reaches it | Not adopted |
| Feedback an optimizer can use | DSPy GEPA | none | Not adopted. A project's voice rules are guides in its own pack, given to the roles that write | Not adopted |
| Portable packaging | Agent Skills | none | Nothing exports a pack's guides or role charters as a skill folder | Not built |

Five of eight rows are met by commands anyone can run, two describe
practices limen does not adopt and why, and one is not built.
