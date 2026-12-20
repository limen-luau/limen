# Decisions

Choices about ownership and boundaries that the code enforces but cannot
explain. Each says what was chosen and why, so it can be revisited on its
reasons rather than rediscovered.

## The rules

`src/scope/` enforces four rules. `lune run jig scope check` runs the first;
`lune run jig validate` runs the rest for a pack and every target pinned to it.

1. **Every tracked file has exactly one owning role.** A file no role owns is a
   gap; a file two roles own is an overlap. Both fail, naming the file. There is
   no precedence such as "most specific wins": precedence would let a broad
   glob in one role silently lose files to another, so no single role file
   would show its whole scope. An overlap is fixed with narrower globs.
2. **A role reads only what it owns plus what other roles expose.** A `reads`
   glob that reaches any file outside that boundary fails, naming the glob, the
   first files it reaches, their owner and the rule. This holds even when the
   role's forbidden paths would remove the same files: a role that asks for
   `host/**` is wrong whether or not something else stops it.
3. **A role exposes only what it owns.** Otherwise any role could widen every
   other role's boundary by exposing a path it does not own.
4. **A role names only targets pinned to its pack.** A glob keyed to any other
   target is never checked against a file, so it would pass unread.

Forbidden paths are applied last: `scope.reads` returns what the role's `reads`
names, inside its boundary, minus its forbidden paths.

Tracked means `git ls-files` in the target's checkout, never a directory walk,
so ignored files (`.artifacts/`, `target/`, `node_modules/`) are not counted.

## Where roles live: project-local configuration

External project targets and packs have been removed from this central
repository, leaving only `targets/jig.json`, the shared `packs/base/` pack, and
`packs/jig/`. Each external project now owns its target manifest
(`.jig/jig.json`) and local pack (extending `base`) inside its own checkout,
drafted by `jig init <repository>`.

> Historical record: the sections below preserve the original product-specific
> ownership decisions from when `packs/dew`, `packs/aether`, and
> `packs/dew-platform` were hosted centrally in this repository before layering
> over `packs/base/` and project-local `.jig/` folders were introduced.

### Original per-product pack layout (historical)

`packs/dew`, `packs/aether` and `packs/dew-platform`, each holding every role
that owns something in its target. `extends` stays empty. A role id that appears
in two packs, such as `technical-writer`, names the same kind of seat, not
shared data.

Why not a base pack that product packs extend:

- **A charter is product specific even when its name recurs.** A role has one
  `audience` and one forbidden vocabulary. Dew's technical writer writes for
  people building applets and must not say `guest` or `display list`; Aether's
  writes for people building interfaces with a framework. One shared file would
  have to blur both.
- **Licenses gate where context flows.** dew-platform is closed. A shared role
  file spanning it and the public repositories would put the closed product's
  paths and charter into a pack every public target loads.
- **Layering needs a merge rule that is not decided yet.** Whether a product
  pack can override a base role, and how, needs its own test. An additive base
  now would fix a rule that layering would then have to break.

The cost is repetition: `release-and-infrastructure` appears in all three packs
with near-identical charters, and `spec-steward` and
`independent-applet-developer` in two. Those are the first candidates for a base
pack once layering has a merge rule.

## The role list

Nine roles, from the premise's ten candidates.

| Role | Packs | Owns |
| :--- | :--- | :--- |
| `engine-engineer` | dew | `host/`, `crates/`, the Rust workspace, `types/`, the generated `docs/interface/classes.md`, and the three scripts that serve the engine (`fetch_api_surface`, `smoke`, `verify_boundaries`) |
| `framework-engineer` | aether | `src/`, `packages/`, `tests/`, `stories/`, the pesde manifest and lock, and Aether's two engineering records in `docs/` |
| `platform-engineer` | dew-platform | `src/`, `migrations/`, `.sqlx/`, the Rust manifest and lock, `.env.example`, `README.md` |
| `spec-steward` | dew, aether | Dew's `docs/spec/` and `gallery/`; Aether's `conformance/` |
| `technical-writer` | dew, aether | Dew's learner docs, `README.md` and its images; Aether's `README.md` and its images |
| `docs-site-engineer` | dew | `site/` |
| `internal-applet-developer` | dew | `dashboard/`, `quickpanel/` |
| `independent-applet-developer` | dew, aether | `examples/` in each |
| `release-and-infrastructure` | all three | CI workflows, toolchain pins, ignore files, licenses, the contributor guide, Aether's changelog, dew-platform's container and deploy files |

How the list differs from the premise's:

- **No product engineer.** The premise places product engineering on the future
  desktop product, which is not a target. In the three targets, every path it
  could own already has an owner: the shipped applets are the internal applet
  developer's, and the contract is the engine engineer's (below). A role created
  with nothing to own would be a name, not a boundary.
- **No upstream contributor.** Its work lives in vide and vello, which are not
  targets, and it is outside this work's scope.
- **Framework engineer added** for Aether, where the engine engineer's charter
  does not fit: Aether is a Luau framework that runs on any host, not a host.
- **Spec steward owns the evidence, not just the text.** Dew's `gallery/` and
  Aether's `conformance/` are what decide whether an implementation is correct.
  Giving them to the role that implements would let one role change both the
  code and the oracle that judges it. The engine and framework engineers read
  them because the spec steward exposes them.
- **Examples belong to the independent applet developer**, in both products.
  Examples show what someone outside the project can build with only the public
  contract, so they are written from that seat, and that role is forbidden
  Dew's `host/` and `crates/`.

### Root files

Root files are where a catch-all would be easiest to slip in. The release and
infrastructure role owns each by name (`LICENSE`, `NOTICE`, `CLA.md`,
`CONTRIBUTING.md`, `.gitignore`, `.luaurc`, `rokit.toml`, `.claude/`), never
by a root `*` glob, under one charter: how the repository is built, checked,
licensed and released. A new root file is therefore unmapped until someone
decides its owner. `.github/` is split: `workflows/` is release and
infrastructure's, `assets/` holds README images and is the technical writer's.

## Who owns `types/`: the engine engineer

**Open in the premise, decided here, and worth the user's review.**

`types/` is the public contract the docs depend on. Both files describe what
the engine does rather than what anyone wishes it did:

- `types/datamodel.d.luau` is generated by
  `host/src/bin/generate_datamodel_types.rs`, from the reflection database and
  `host/src/datamodel/extensions.rs`, and CI fails when it is stale.
- `types/desktop.d.luau` is written by hand, but its header says that when it
  disagrees with `host/src/capabilities.rs`, `services.rs` and `applets.rs`,
  the host is right and this file is stale.

So the only role able to make either file true is the one owning the code it
describes. Giving `types/` to a product role would separate the contract from
that code, and every engine change would need a second role to follow it.

The engine engineer exposes `types/**`, so every role that builds on the
contract reads it without reading the engine. The cost: nobody but the engine
engineer can propose a contract change by editing the contract. If the
contract should lead the engine instead of describing it, this flips to a
product role, and the engine engineer reads `types/` as an exposed input.

## Generated files

**A generated file is owned by the role whose work it describes**, not by the
role that owns its generator. The check that fails when it is stale falls on
the change that made it stale, and that change is usually the owner's.

| File | Generated by | Describes | Owner |
| :--- | :--- | :--- | :--- |
| Dew `docs/interface/classes.md` | `host/src/bin/datamodel_surface.rs --markdown` | Which classes the engine supports | `engine-engineer`, exposed so the writer and docs site read it |
| Dew `types/datamodel.d.luau` | `host/src/bin/generate_datamodel_types.rs` | The engine's DataModel | `engine-engineer` |
| Dew `examples/README.md` | Its table, by `dew compat`; the rest is prose | The examples, and whether each runs | `independent-applet-developer` |
| dew-platform `.sqlx/*.json` | `cargo sqlx prepare`, from queries in `src/` | The platform's queries | `platform-engineer` |
| Each `Cargo.lock` and `pesde.lock` | The package manager | The dependencies of the manifest beside it | The manifest's owner |

`examples/README.md` is the one where the rule has a cost. The table measures
the examples, but the tool that measures them is the engine's. An engine change
that alters what `dew compat` reports leaves the table stale, and the
regenerated file belongs to another role. That is a cross-role change, made in
order, which is the case for one owner rather than a reason against it.

`gallery/README.md` carries a coverage figure copied from `gallery-coverage`,
not written by it, so it is not generated; it is the spec steward's with the
rest of `gallery/`.

## Aether and dew-platform charters are thin

Their roles exist to own every path, so their audiences are short and their
forbidden paths and vocabulary are mostly empty. Each target's boundaries
already hold through the rules above. The charter detail is written when a pack
is built to generate work in that target.
