# Lattice design

Lattice is a build system for Haskell, intended to replace cabal and stack for
the typical developer workflow. The command-line tool is `latti`. Both names
are working titles.

This document records what has been decided and why. It is the authoritative
statement of what Lattice is. `CLAUDE.md` covers how to work in this
repository. Items are grouped as **decided**, **proposed** (recommended in
discussion, not yet confirmed) and **open**. Dates mark when a decision was
made. Decisions are not reopened without a reason recorded here.

Inspirations, in order of how much they have shaped the design so far: Buck2,
uv, cargo. The theory follows *Build Systems à la Carte* (Mokhov, Mitchell,
Peyton Jones; ICFP 2018 and JFP 2020).

## 1. Scope

**Decided (2026-09-18).**

- Lattice builds cabal packages, meaning packages described by a `.cabal`
  file, **without using the Cabal library**. "The Cabal library" means the
  `Cabal` build library and the `Setup.hs` interface. See §7 for the
  two places Cabal code is still involved.
- Lattice builds stack projects. Lower priority than cabal packages.
- Lattice fetches packages from Hackage and snapshots from Stackage.
- Lattice is a **build system, not a package manager**. There is no
  `latti install`, just as there is no `uv install`. Running a tool from
  Hackage without installing it is in scope (§13).
- **Developer experience first.** Good defaults; when the user's intent is
  ambiguous, guess the most plausible reading rather than demand a flag.
- **Fast incremental builds** are a primary optimisation target.
- **Windows is a tier-1 target from day one.** In practice: Lattice's own code
  never relies on Unix-only features or semantics (§14).
- Lattice is not a drop-in replacement for cabal or stack, but supports
  largely the same features and the same day-to-day workflow.

## 2. Package model

**Decided.**

- The `.cabal` file is the package manifest. No new manifest format.
- Every component kind is supported as a build target: library, sublibraries
  (with visibility), executables, test suites (`exitcode-stdio-1.0`),
  benchmarks. `foreign-library` is deferred but not designed out.
- `hsc2hs`, C sources, `extra-libraries`, `pkgconfig-depends`, CPP,
  Template Haskell, and `build-tool-depends` (alex, happy, c2hs, …) are
  supported. Build tools are built from Hackage into the store like any
  other dependency and put on the PATH of the build that needs them.
- `mixins` for renaming and hiding are supported.
- **Backpack signatures are supported in the design**, implementation
  deferred. The one thing this requires now: the identity of a build target
  and of a store entry is a *unit*, meaning a component together with its
  instantiation, never a bare package or component. See §9.
- hpack (`package.yaml`) is read natively when stack support arrives, since
  most stack projects have no `.cabal` file checked in.

**Rationale.** Nearly every `.cabal` feature is in use on Hackage. The
exceptions worth cutting are the `detailed-0.9` test interface, which is
dead in practice, and (initially) foreign libraries.

## 3. Build types

**Decided (2026-09-18; revised 2026-10-13).**

| build-type | how Lattice builds it |
|---|---|
| `Simple` (or omitted) | natively: Lattice drives the compiler itself (§10) |
| `Configure` | natively, plus one *configure action*: Lattice runs the package's `configure` script and merges the `.buildinfo` it writes into the main library's and executables' build info |
| `Hooks` | natively, the package's hooks run through `latti-hooks` (proposed below); **Setup mode** until `latti-hooks` exists |
| `Custom` | **Setup mode**: compile the package's `Setup.hs` against the Cabal library in the store, then drive it through the `Setup` command-line interface (configure, build, copy, register), one component at a time where the Setup's Cabal allows it ("The Setup contract", below) |

**In one paragraph each (2026-10-13).** *Configure*: Lattice compiles
nothing for it. It runs `sh configure` with the closure's include and
library directories and the toolchain, reads the `.buildinfo` the script
writes, and builds in-library. Many Configure packages ship a `Setup.hs`
(`defaultMainWithHooks autoconfUserHooks`) for old tools; Lattice ignores
it, as cabal-install's in-library path does. Configure needs no
`setup-depends`, and the `.buildinfo` format has not changed; what varied
across Cabal versions is the argument list passed to `configure`, and
autoconf scripts warn about unrecognised `--with-*` options rather than
fail. The one guard is the general one: a `cabal-version` newer than
Lattice's parser is an error for any package. *Custom*: the author's
`Setup.hs`, compiled against the declared `setup-depends`, run as a
separate process through the Setup command line; each component is one
unit and one opaque action when the Setup's Cabal is 2.0 or newer, and
the whole package is one unit otherwise ("The Setup contract", below).
*Hooks*: the package has `SetupHooks.hs` and
no `Setup.hs`. Until `latti-hooks` exists, Lattice generates a one-line
`Setup.hs` calling `defaultMainWithSetupHooks setupHooks`, compiles it
with `SetupHooks.hs` against the declared `setup-depends` plus the
closure's `Cabal` (§17), and runs it exactly like a Custom Setup, so the
whole build is an external process. With `latti-hooks`, only the hooks
are external: Lattice builds the package in-library, per component and
per module, and the generated main becomes `hooksMain setupHooks`, a
hooks executable Lattice calls at the nine hook points. In that state
"runs as an external process" is true of the hooks, not of the build.

- Setup mode is intended for packages built into the store. A local
  workspace package may use it, with a warning naming the package and the
  build type, because it loses per-module builds, the worker and the watch
  loop.
- Cabal itself is an ordinary store dependency recorded in the lock. Default
  to the version shipped with the GHC in use; honour `setup-depends`.
- Lattice passes the component id and dependency unit ids into `Setup
  configure`, so unit identity and store keys remain Lattice's.

**Decided (2026-10-13). The Setup contract.** On paper, `build-type:
Custom` makes `Setup.hs` an arbitrary program, and a build tool may rely
on nothing beyond the `Setup` command-line interface. The contract in use
is narrower, and has been for a long time. With few exceptions, if any,
a Custom `Setup.hs` on Hackage is Cabal's `defaultMain` or
`defaultMainWithHooks` with a `UserHooks` value, and cabal-install itself
depends on that: `cabal
list-bin`, for one, reports where Setup's *build* put an executable, which
no interface promises (only the location after `copy` is promised).
Likewise, the Cabal manual reserves per-component builds for Simple and
Hooks, yet cabal-install builds Configure packages per component, and
haskell.nix has built Custom packages per component for years,
`cardano-node` among them, without trouble. Lattice takes the practice as
the contract. It aims to add what it can on top of the packages that
exist, and spends no effort on the Cabal/cabal-install separation where
that separation holds only on paper. Concretely:

- Lattice assumes `Setup.hs` is Cabal's main and accepts the command line
  of the Cabal in its setup closure: `--cid`, `--dependency`,
  `--exact-configuration`, `--package-db`, `--builddir`, component
  targets. A Setup that is not Cabal's is not supported (§15). cabal-install
  does not support one in practice either, so nothing in use is lost.
- **Per component.** When the Cabal in the setup closure is 2.0 or newer,
  the first with component targets and `--cid`, each component of a Custom
  package is a unit of its own, configured, built, copied and registered
  by its own Setup invocations. The actions stay opaque, but there is one
  per component rather than one per package, so store keys (§9), providers
  (§8) and target patterns (§13) see components, as they do for every
  other build type, and a Custom package's test suite is an action of its
  own. With an older Cabal the whole package is one unit, as before. Since
  `custom-setup` is required (below), the version is in the lock and the
  choice is deterministic.
- **The install location is the contract; the build directory is not.**
  Lattice reads a Setup-mode unit's outputs only from what `copy` and
  `register` produce in the directories Lattice passed in. It never looks
  inside Setup's build directory, so it never has to guess as `list-bin`
  does.
- `build-type: Make` is not supported (one package on Hackage, §15).

Still to verify (§16, item 9): some hooks reach across components at
configure time. `cabal-doctest`, the most common Custom Setup, writes a
module for the test suite from the library's configuration. Per-component
Setup mode is to be exercised on a `cabal-doctest` package (`PLAN.md`, M4)
before it is relied on. If a package's hooks turn out to need the whole
package configured at once, the fallback for that package is per-package
Setup mode; how such a package is recognised is part of the same question.

**Decided (2026-10-13). `custom-setup` is required.** A Custom or Hooks
package without a `custom-setup` stanza carrying `setup-depends` is
rejected, with an error naming the package and the fix. Lattice
synthesises no setup dependencies: no implicit `Cabal`, no legacy list of
boot packages for pre-1.24 Setup scripts, no Cabal version constraints
beyond the package's own bounds. The setup closure is therefore explicit
in the `.cabal` file and in the lock, and the planner knows two ways to
build a package, in-library or through the Setup its stanza describes. A
package whose `cabal-version` is newer than Lattice knows is an error for
the same reason, not an external Setup against a newer Cabal as
cabal-install attempts: Lattice's parser is fixed, so it could not have
read the file reliably. Cabal's manual requires the stanza for Custom and
Hooks, and `cabal check` has warned about its absence since
`cabal-version: 1.24` (2016). Evidence (local index of 2026-06-25, latest
version of each package): of 634 Custom packages, 282 lack the stanza;
all 282 declare a `cabal-version` below 1.24, before the stanza existed;
272 were last uploaded in 2017 or earlier; one has been uploaded since
2021 (`hruby-0.5.1.0`, 2023, `cabal-version: 1.10`). Nothing live is lost.

**Decided (2026-10-13). No minimum `cabal-version`.** Lattice builds a
package whatever `cabal-version` it declares, back to the oldest the
parser reads; only one newer than Lattice knows is an error (above).
Refusing everything below 2.0 was considered and rejected. Evidence (local
index of 2026-10-12, latest version of each package): 14,804 of 19,527
packages (76%) declare a `cabal-version` below 2.0, 4,233 of them uploaded
since 2021, and so do 61 of the 84 packages in `latti`'s own lock
(`QuickCheck`, `async`, `network`, `optparse-applicative`,
`hackage-security`, `zlib`, …): `cabal-version: >=1.10` dates the file's
template, not the code. Refusing only Custom packages below 2.0, which
would guarantee a Setup Cabal of 2.0 or later and so per-component Setup
mode, would cut 449 of 634 Custom packages, among them `xml-conduit`,
`ghc-paths`, `entropy`, `swagger2` and `openapi3`. Either cut would save
little: every old-syntax file is parsed anyway, so what would go is the
planner's whole-package fallback below `cabal-version: 1.8` and Setup
mode's per-package fallback. A minimum for workspace packages only, in the
manner of cargo's editions, was raised in the same discussion and not
adopted.

**Configure (revised 2026-10-13).** A Configure package is a Simple package
plus one action. Its inputs are the `configure` script, the toolchain and
the include and library directories of the dependency closure, taken from
the providers (§8); its output is the `<package>.buildinfo` file. The merge
applies to the main library and the executables only, as Cabal's does;
test suites and benchmarks are unaffected. `.buildinfo` is read with
`Cabal-syntax`'s parser through `cabal-parsing-description` (§7). The
action runs once per package, not once per component, and needs `sh` on
the search path, on Windows too (§14), exactly as Setup mode would have.
The provider of a Configure unit carries the `.buildinfo` artifact (§8):
what the script adds to `extra-libraries` and `ld-options` reaches the
registration record through it, and the dependents through the record. It
is cargo's `build.rs` for a `-sys` crate and a Buck2 genrule feeding a
library. Reasons for the revision: cabal-install runs Configure packages
in-library itself and compiles a Setup only for Custom; the action is
about 150 lines and needs nothing from `Cabal`; and `process`, a Configure
package `Cabal` depends on, otherwise needs a Setup executable, which puts
a Setup-mode package inside Cabal's own closure (it is why the setup
namespace rule in §5 was needed). Setup mode for Configure was in force
from 2026-09-18 to 2026-10-13; the prototype implemented it on the last
day and is to undo it (§17).

**Hooks: `latti-hooks` (proposed 2026-10-13).** The Hooks protocol as
Cabal 3.17 defines it: the build tool compiles a hooks executable from the
package's `SetupHooks.hs` against `Cabal-hooks` (which links `Cabal`), and
runs it once per hook call with two pipes and a hook name, exchanging
`Data.Binary` encodings of Cabal's own records (`LocalBuildInfo`,
`ConfigFlags`, `Component`, `TargetInfo`), with no schema and a handshake
that compares MD5 structure hashes of those records. cabal-install speaks
it in-library when the hashes match its own Cabal and falls back to a
Setup executable otherwise. A build tool that does not link the same Cabal
cannot speak it at all. Lattice therefore owns the wire:

- `latti-hooks-protocol`: Lattice's wire types for the nine hooks
  (version; pre- and post-configure package; pre-configure component;
  pre-build rules, run rule dependencies, run rule; post-build component;
  install component), a hand-written JSON codec and an explicit protocol
  version. Depends on boot libraries only. It is the only hooks package
  `latti` links, and the protocol is public.
- `latti-hooks`: the shim. Depends on the protocol package, `Cabal` and
  `Cabal-hooks`, and exports a `hooksMain` taking the package's
  `SetupHooks` value, so the generated main is the one line cabal-install
  writes, with our module in place of Cabal's. Built in the store once per
  Cabal version, against the Cabal the package's `SetupHooks.hs` is
  compiled with. It constructs Cabal's records from the unit, its flags,
  directories and programs and its dependencies' providers (the projection
  `Latti.Provider` makes today, §8 and §17, moves here) and translates the
  answers back. Cabal's records never leave this process; when Cabal
  changes them, only the shim changes.
- Transport: one process per unit build, requests and responses with ids
  over stdin and stdout; not one process per call, and no inherited
  descriptors (§14).
- Rule commands stay opaque: a static-pointer key plus the argument bytes,
  valid only for the executable that produced them, so the rule graph is
  keyed by that executable's hash. Lattice schedules the graph as ordinary
  actions (§8); the shim only runs commands.
- Configure, build, copy and register are not in the protocol; they are
  Lattice's. A Hooks package is a Simple package plus callbacks, and only
  the component diff and the pre-build rules change what is built.

Nothing is built until a Hooks package appears in a real plan.

**Rationale.** Over the latest version of every package in the Hackage index
(local copy dated 2026-06-25):

| build-type | packages |
|---|---|
| Simple or omitted | 18,558 |
| Custom | 633 |
| Configure | 57 |
| Hooks | 0 |
| Make | 1 |

Configure is rare but sits under `network`, `streamly`, `unix-time`,
`resolv` and several boot libraries, `process` among them. Custom is mostly
`cabal-doctest` (harmless) but also configure-time code generation (`gi-*`,
`ghc-paths`, `entropy`), so "treat Custom as Simple" is unsound in general,
and cabal-install too always compiles a Setup for it. Setup mode keeps
Cabal out of Lattice's own dependency tree and costs nothing for store
packages, which are built once per configuration.

**Verified (2026-10-08).** A `build-type: Hooks` package builds through a
`Setup.hs` calling the setup-hooks entry point: the `hooks` fixture under
`latti/test/projects` does, with `Cabal-hooks` as a setup dependency (§17).

## 4. Project model

**Decided (2026-09-18).**

- A project is a set of packages of three kinds: **local** (a path),
  **remote** (git, URL, tarball) and **by name only** (resolved from a
  package source). A solver fills in everything else from the project's
  package sources (§5). Configuration is therefore not purely
  constraint-based.
- A project need not contain a package. A project file listing only named
  packages is valid, and `latti run ghci` inside it sees those packages.
- **The project file is `cabal.project`, taken as a starting point only.**
  Lattice does not try to respect cabal-install's intent for the file. It
  reads the fields below with the semantics given here and nothing else;
  other fields are reported as unsupported. A native format may replace it
  later. To be revisited.
- **Fields read now: `packages:` and `with-compiler:`.**
  - `with-compiler:` selects the toolchain (§10).
  - `packages:` lists the project's packages, which are built and are the
    top-level targets. Each entry is a path or a URL; the scheme says where
    the package comes from. This one field replaces cabal's `packages`,
    `extra-packages` and `source-repository-package`.
    - a path to a directory holding a `.cabal` file (local);
    - `hackage:NAME`, a package by name from the index (replaces
      `extra-packages`);
    - a git URL (replaces `source-repository-package`);
    - a URL to a source tarball.
- **`dependencies:`** (experimental, name and semantics decided 2026-09-18,
  replacing an earlier `optional-packages:` redefinition). The project is
  treated as a virtual package and this field lists its direct
  dependencies. Entries use the same syntax as `packages:`. Each entry is
  resolved, locked, built and placed in the project environment that
  `latti run` exposes, so `latti run ghci` in a project with no packages
  sees them. Entries are project-level, so they sit above snapshots and the
  index in the source order (§5) and **shadow** same-named packages: a fork
  of `text` listed here replaces the ecosystem's `text` for the whole
  project. This covers cargo's `[patch]` and uv's project dependencies with
  one field. Entries are dependencies, not targets: their libraries and
  executables are built into the environment like any dependency's, their
  test suites and benchmarks are never built (§6), and they do not match
  target patterns. Cabal's `optional-packages` field is not read.
- **Fields to add later:** `constraints:`, `allow-newer:`, `allow-older:`,
  and the field narrowing the platforms the lock covers (§5).
- No project file and a single `.cabal` file in the directory means a
  one-package project.

**Proposed.**

- Entry syntax for `packages:` and `dependencies:`, borrowed from uv
  and pip: `git+https://HOST/REPO@REF#subdirectory=PATH`, with `@REF`
  optional (default branch) and the fragment optional (repository root);
  `hackage:NAME@VERSION` to pin a by-name package to a version;
  `https://…/NAME-VERSION.tar.gz` for a tarball. Globs in paths, as cabal
  allows, are undecided.
- Snapshots are sets of packages, not dependencies, so they do not belong
  in `dependencies:`. Naming a snapshot as a package source needs its own
  field, to be designed when snapshot support arrives.
- Fields not read are an error naming the field, not a warning. Until the
  field set stabilises, failing loudly is safer than a silently different
  build.

**Dropped from earlier drafts.** Reading `import`, `repository` stanzas,
`tests`, `benchmarks`, per-package `flags` and `ghc-options`,
`cabal.project.freeze` and `cabal.project.local`, and the special reading of
a Stackage `cabal.config` import. Any of these may return as the field set
grows, with semantics decided then.

## 5. Dependency resolution and the lock file

**Decided.**

- **`latti.lock`** exists, is generated automatically, and is meant to be
  committed. Its contents and the resolution that produces it are decided
  below (2026-10-10).
- Hackage support means the incremental `01-index.tar` fetch, metadata
  revisions, preferred and deprecated versions, tarball hash verification,
  and `index-state` for reproducibility. Full hackage-security verification
  is intended, priority to be decided.
- **A Stackage snapshot is a source of packages, not a source of
  constraints** (decided 2026-09-18). Packages come from an ordered list of
  *package sources*: the project's `packages:` entries, then its
  `dependencies:` entries in order (§4), then any snapshots, then the
  Hackage index. A name resolves to candidates from the first source that
  has it, so a project package **shadows** a snapshot package of the same
  name, and a snapshot package shadows the index. This
  is stack's model and cargo's `[patch]`, and uv's first-match index
  strategy. Rationale: replacing a package makes sense (a fork of `text`
  over the snapshot's `text`); replacing a constraint does not, since
  constraints intersect, and a snapshot-as-constraints model turns every
  override into an unsatisfiable conflict. A snapshot in its native form
  also carries flags, hidden packages and Hackage revision pins, which a
  `cabal.config` constraint list loses.
- With only a snapshot and no index as source, resolution is trivial and
  the solver is a check (stack's behaviour). With the index below the
  snapshot, the snapshot's version is tried first and the solver may reach
  into the index when constraints force it (the "snapshot as preference"
  behaviour, obtained from source ordering rather than a separate mode).
- Lattice has its own solver. The modular solver lives in cabal-install and
  was never available.
- **The solver is PubGrub** (decided 2026-09-18), extended for automatic
  flags and conditional dependencies. uv's implementation over multiple
  indexes is the closest reference. Automatic flags are modelled as
  decision variables (a flag as a pseudo-package with two versions whose
  dependencies are the branch's dependencies). PubGrub's incompatibility
  explanations become the text of `latti why` and of resolution errors.

**Decided (2026-10-10): universal resolution and the lock's contents.** An
initial decision, chosen to be cheap to revisit; what would reopen each part
is listed below.

- **One resolution covers every declared platform:** one version per
  package, one assignment of automatic flags, one compiler version.
  Platform conditionals (`os()`, `arch()`) resolve as the union of their
  dependencies; `impl()` is evaluated against the one compiler. A version
  that is not buildable on a declared platform is rejected like a version
  whose bounds do not fit, so a dependency on `unix` fails at lock time,
  naming the package and the platform, rather than at build time on a
  Windows machine.
- **No forking.** Where platforms ask for incompatible versions, resolution
  fails with an error naming the conditional. uv forks the resolution on
  disjoint environment markers; Hackage gives no reason to (evidence below).
- **Declared platforms** default to Linux, macOS and Windows on x86_64 and
  AArch64. A project-file field narrows the set, as uv's `environments`
  does; its name is decided with the rest of the field set (§4).
- **What the lock records.** A header: lock format version, compiler
  version, declared platforms, index state (and the snapshot with its hash,
  once snapshots arrive). Then one entry per package in the plan, local
  packages included: name, version, the package source it came from, the
  pin for that source, and its automatic flag assignment. Pins: for Hackage,
  the revision number, the hash of that revision's `.cabal` file and the
  tarball hash (revisions are why a version alone does not identify a
  package); for git, the commit; for a tarball URL, its hash; none for a
  path.
- **What it leaves out:** dependency edges, environment markers, forks,
  configured units and unit ids, the toolchain installation fingerprint
  (§10), the build profile. Each is derivable from the lock plus the pinned
  `.cabal` files, or differs between machines that share a lock. Adding a
  field later costs a format version bump; removing one is harder, hence the
  minimal start.
- **The lock is the committed subset of the resolved plan**, not a
  serialisation of the configured target graph: the configured graph also
  holds the toolchain, target platform and profile (§8), which differ
  between machines sharing one lock. The resolved plan is a key in the store
  (§11).
- **The lock is authoritative (2026-10-10).** With a lock, Lattice does not
  solve: the resolved plan is built from the lock alone. The edges, which the
  lock does not record, are recovered from the pinned `.cabal` files,
  finalised with the locked flags for the compiler and platform, as the
  solver itself forms them. The solver runs only when there is no lock.
  `--locked` also fails if the lock would change; planning from a lock can
  only drop entries the project no longer reaches. This replaces "its
  entries are preferences, as in cargo and uv", written earlier the same day
  and wrong twice over: a preference lets the solver move a locked package,
  so the lock pins nothing; and uv does not resolve at all when its lock
  satisfies the project. Implemented in `latti/` (`Latti.LockedPlan`): on
  this repository and on the `latti-projects` fixtures (Backpack, Custom and
  Hooks setups included), the plan built from the lock is byte for byte the
  solver's (`plan.json`, 127 units here). Both paths sort each package's
  dependency lists, since the solver's order is an accident of its search
  and the configure arguments of a `Setup` build follow it. A setup
  dependency is resolved as the solver resolves it, in the Setup's own
  namespace (2026-10-13): to the package installed with the compiler when
  one satisfies it, unless another setup dependency's locked closure
  already brings a version of that name in; lock-first resolution gave a
  Configure package that Cabal depends on the locked Cabal for its Setup,
  and a cycle (with Configure native, §3, that case no longer arises; the
  rule stands for every setup dependency).
- **A lock that does not fit the project is solved around (2026-10-10)**,
  as cargo and uv do, instead of being an error. Planning from the lock
  names each mismatch (a dependency with no locked or installed package, an
  automatic flag with no value, another compiler, a platform the lock does
  not cover), and the solver then runs with every locked package *held*:
  allowed only its locked version, from source, with its locked automatic
  flags. When it finds no plan, the held packages in its conflict set are
  released and it runs again, until it finds a plan or the conflict set
  holds no held package, in which case no change to the lock would help and
  the solver's error stands. A released package is still tried at its
  locked version first, because a conflict set names the packages on the
  path to a conflict as well as those in it. That ordering is the only
  preference in the design, and it applies only to packages the solver has
  had to release; with a lock that fits, nothing is solved. New packages
  come from the index at the lock's index state; moving the index state is
  `latti upgrade`'s job (proposed below). `--locked` never solves around the
  lock, and fails with the mismatches. An index that disagrees with a pin
  (another revision, another `.cabal` hash) is never solved around either,
  since then the lock or the index is wrong. This replaces "a lock that does
  not fit is an error", decided earlier the same day: with that rule,
  adding one dependency meant deleting the lock and moving every package.
  Implemented in `latti/` (`Latti.LockedPlan.resolveAroundLock`; the
  inherited solver now reports its conflict set). Checked on `with-split`:
  adding `splitmix` adds one entry and moves nothing; tightening `split`'s
  bound moves `split` only; requiring a newer `splitmix` releases `splitmix`
  alone, and `random` stays at its locked 1.2.1.3 although 1.3 is in the
  index.
- **The lock's index state is any instant up to the newest entry
  (2026-10-15).** Planning reads the index as of the lock's `index-state`,
  which need not be the timestamp of an entry: an instant between two
  entries means the earlier one, and the lock keeps the value as written,
  as uv's lock keeps the `exclude-newer` it was given. An instant past the
  newest entry of the local index is refused, naming both and asking for
  `latti update`: those entries are not on this machine yet, and planning
  at an older state would build something other than the lock describes.
  Both rules are cabal-install's for `index-state`, and the refusal is its
  code (`IndexUtils.dieIfRequestedIdxIsNewer`). A state written by hand,
  such as a project's upstream `index-state` carried into a lock
  (`harness/`), then works unchanged. This replaces a check of latti's own
  that compared the lock's state with the one planning landed on, and so
  also refused a lock whose state fell between entries. Implemented in
  `latti/` (`Latti.Orchestration.planProject`); `latti-projects` checks
  both cases on `backpack`.
- **The tarball is checked against the lock.** Before a package is
  unpacked, its tarball's SHA-256 must be the one the plan pins, which with
  a lock is the lock's `tarball-hash`. A different tarball fails the build
  and names both hashes.
- **The lock is written in the fields format (2026-10-10)**, the syntax of
  `.cabal` and `cabal.project` files, read with `latti-parsing`: header
  fields, then one `package NAME` section per entry. Values use Cabal's
  spelling (versions, `+flag -flag`, `ghc-9.12.4`, `x86_64-linux`); hashes
  are `sha256:` and 64 hex digits; the source is `hackage`, `path PATH`,
  `git URL` or `url URL`; local paths are relative to the project root with
  `/` on every platform. The output is canonical (packages sorted, fields in
  a fixed order), so regenerating a lock changes only the lines of packages
  that moved. Not TOML, which cargo and uv use because their manifests are
  TOML: ours are not, and the fields parser needs no new dependency. The
  reader is strict and refuses any other `lock-version` outright. Implemented
  as `Latti.Lock` in `latti/`, with `Cabal-syntax`'s types for names,
  versions and flags, as the rest of that package uses (§17).
- **A list of constraints is not a lock.** cabal's freeze file is
  re-solved under tighter bounds and records flags for the platform it was
  generated on. Rejected.

**Evidence (2026-10-10).** `platform-forks` (an executable in
`cabal-parsing-description`) evaluates each library's conditionals on every
platform and compares the dependencies, ranges and buildability, trying
every flag assignment (defaults plus single flips above eight flags). Index
of 2026-09-23: 153,822 `.cabal` files, 19,485 packages; 17,945 libraries at
their latest version, 142,913 over all versions. Platforms: the six above,
on GHC 9.12.4.

| verdict across the six platforms | latest | all versions |
|---|---|---|
| same requirements everywhere | 17,600 | 136,383 |
| extra dependencies only (`Win32`, `unix`) | 275 | 5,528 |
| ranges differ but intersect | 8 | 79 |
| one non-default flag assignment fits all | 6 | 136 |
| fork needed: disjoint ranges | 1 | 8 |
| fork needed: a flag must differ per platform | 0 | 0 |
| unbuildable on some platform | 25 | 193 |
| buildable nowhere | 30 | 586 |

- The one fork at latest versions is `claferIG` (`HaXml ==1.24` on Windows,
  `>=1.25.3` elsewhere), with no dependents. Across packages, platform
  specific requirements on the same dependency with disjoint ranges and
  disjoint platforms: 3 pairs, all on `base` or `time` bounds no current
  GHC satisfies.
- Coverage is the real problem: 94.1% of libraries build on all six
  platforms once dependencies are followed; about 690 build on Linux but not
  on Windows, almost all through an unconditional dependency on `unix`.
- Across GHC 9.4 to 9.12 on Linux: 8 forks at latest versions (33 over all
  versions, 10 packages). Three fork on `ghc` itself, which the compiler
  fixes; the rest (`changeset`, `darcs`, `gf`, `splint`,
  `verifiable-expressions`, `dataframe-hasktorch`) are real. One compiler
  per lock avoids them.
- Not modelled: system libraries (`pkgconfig-depends`, `extra-libraries`),
  so coverage problems are understated; transitive figures follow
  dependencies by name over latest versions.

**Revisit when:**

| deferred | reopen when |
|---|---|
| forking | a real project fails to lock because platforms disagree |
| several compilers in one lock | a project wants one lock across GHC versions; until then CI jobs for other compilers resolve without `--locked`, as cargo users do for MSRV jobs |
| dependency edges in the lock | lock diffs prove hard to review without them |
| per-platform flag assignments | a package needs one (none does today) |

**Rejected (2026-10-10).** Per-environment flag assignments recorded
alongside a universal lock, proposed earlier: no package on Hackage needs
one.

**Decided (2026-10-14): one solve per namespace, linked by preference.**
The solver sees one namespace at a time: one version per name and one
automatic flag assignment, which is the lock's model, and it answers with
a map from variable to value that becomes lock entries; `Latti.LockedPlan`
turns those into the plan, as it does for a lock today.

- **The main plan** is one solve: the local packages as roots, their
  `build-depends` and the `constraints:` of the project.
- **Setup dependencies and build tools are not solver goals of the main
  plan.** Each distinct `setup-depends` or `build-tool-depends` requirement
  set is its own solve, run only when the compiler's installed packages do
  not satisfy it. Its provider *prefers* the versions and flags the main
  plan chose, then installed instances, then the newest; a preference is
  the provider's choice of value, never an incompatibility, so it cannot
  make a solve fail, and a Setup or tool that genuinely needs another
  version gets it without touching the project's resolution. Every closure
  joins the lock as ordinary entries; the lock is keyed by package id, so
  two versions of one name across namespaces are representable, and
  `--locked` stays offline and reproducible. Resolution errors and `latti
  why` are per namespace.
- **Why no interaction beyond preference.** cabal-install solves every
  scope in one run with qualified goals and then links instances across
  scopes so one build serves both; that is the most intricate part of its
  solver, and it exists because its instances are keyed by scope. In
  Lattice a unit is content-addressed (§9): when two solves pick the same
  version, flags and dependencies, it is one unit and one build with no
  solver cooperation. Nothing needs identity across scopes: a `Setup.hs`
  never links against the project's libraries, a build tool's dependencies
  never reach the code it generates, and what does need one instance,
  Template Haskell and plugins, is `build-depends` in the main namespace.
  What a joint solve would add is coupling: a Setup wanting `Cabal >=
  3.14` or a tool pinned to an old `text` would constrain or fail the
  project for no reason, the cycle §8 recorded (2026-10-13) in another
  guise. cargo solves build-dependencies with the rest at one version per
  name and users meet exactly that friction; uv solves build dependencies
  apart and does not lock them at all, which is not reproducible. Lattice
  takes the separation and keeps the lock.
- **Installed packages.** The compiler's whole global package db is
  visible: the non-reinstallable packages are installed-only, every other
  installed package is preferred over a source build of a version that
  also fits, and an installed choice is not a lock entry, since the lock
  records sources only and the compiler id in its header implies the rest.
- **Platforms.** The first landing resolves for the host platform, as the
  prototype does; universal resolution (above) follows by passing the
  declared platforms to the same reduction.

**Decided (2026-10-19): a lock entry names the namespaces it belongs to.**
The lock records no edges, and planning recovers each one by taking the
locked version of the dependency's name that fits its range. With one
solve per namespace, a tool or a Setup may get `text-2.0` while the main
plan has `text-2.1`, and an edge whose range admits both cannot be
recovered from versions alone. So an entry that is not only in the main
plan says which namespaces it is in, and planning resolves each edge among
the entries of the depender's namespace.

- A namespace is named by its requirement set, as the solve is: `setup:`
  followed by a package's `setup-depends`, or `tools:` followed by the
  `build-tool-depends` of a package's enabled components, after flags,
  in either case sorted and printed canonically. Packages with the same
  set share the namespace, as they share the solve. A tool's own Setup and
  tools are namespaces by the same rule.
- An entry with no `for:` field is in the main plan only. Otherwise `for:`
  lists, one per line, every namespace the entry is in, `main` among them
  when it is. Most entries have no `for:`, since most setup and tool
  closures are the compiler's installed packages, which are not entries.
- This is the lock's format version 2. It records namespaces, not edges:
  the edges are still recovered from the pinned `.cabal` files, and the
  namespaces are what the recovery cannot derive once two solves disagree.
- Rejected: forcing a tool or Setup solve to take the main plan's version
  whenever it fits, which turns the preference above into a constraint and
  brings back the coupling it was chosen to avoid; and leaving the
  ambiguity an error, which a tool needing an older `text` would hit at
  once.

**Decided (2026-10-13): HTTP is in-process.** Lattice fetches the index,
tarballs and URL sources with one HTTP client in its own process,
`http-client` with `http-client-tls`, and runs no external program to do
it. There is no `http-transport` setting.

- cabal-install chooses among `curl`, `wget` and `powershell` on `PATH`,
  falling back to plain HTTP. It shells out because the `HTTP` package had
  no TLS and cabal-install's bootstrap wanted few dependencies. stack uses
  `http-client` in-process; cargo links libcurl as a library, never the
  `curl` program; uv and Buck2 use reqwest and hyper; Go uses `net/http`.
- Certificates come from the operating system's trust store on every
  platform, so a TLS-intercepting corporate proxy whose CA is installed
  works as it does for curl. Lattice honours `HTTPS_PROXY`, `HTTP_PROXY`,
  `NO_PROXY` and `SSL_CERT_FILE`, adding what the library does not do.
- One connection manager per run, shared by every fetch, with a limit on
  concurrent downloads. A cold build fetches hundreds of tarballs; one
  process per request means a new TLS handshake each time and no
  connection reuse.
- Reasons, beyond that: behaviour must not depend on which program comes
  first on `PATH` (the inherited `wget` transport cannot do range
  requests, and the last fallback cannot do HTTPS); Windows is tier 1
  (§14) and one client behaves the same everywhere; errors and progress
  (§13) need the status, the host, the certificate failure and the byte
  count, not an exit code and a headers file; and an in-process transport
  can be replaced by a fake one in tests.
- TLS is not the integrity boundary. The index is verified by
  hackage-security, and every pinned artifact by its hash in the lock
  (above); TLS protects the first fetch of an unpinned URL. So the choice
  of TLS implementation matters less than "use what the OS patches"
  suggests, which was the main argument for shelling out.
- Cost, accepted: proxy authentication beyond Basic (NTLM, Kerberos,
  SPNEGO), which curl supports, is not supported (§15). Such users run a
  local forwarding proxy (`px`, `cntlm`). If that proves a real barrier,
  the answer is cargo's, linking libcurl, not cabal's.

**Proposed.**

- Staging: snapshot-only resolution first, so builds run before the solver
  exists. Under the source model this is the degenerate case with no index
  source, so nothing is thrown away when the solver lands.
- `latti update` (refresh the index), `latti upgrade` (move locked
  versions).

## 6. Tests and benchmarks

**Decided (2026-09-18).**

- Test and benchmark dependencies of local packages are **always resolved
  and locked**. Never "when tests are enabled". A test suite with
  unsatisfiable bounds blocks locking the whole project, with an error
  naming the component and the bound. The escape hatch is
  `buildable: False` on that stanza.
- There is **no optional stanza concept**. Every component of every local
  package is a node of the target graph. `buildable: False` removes a node.
- `latti build` builds every target of the workspace packages, including
  test and benchmark executables, without running them. `latti test` builds
  and runs. Narrowing flags and target patterns exist for building less.
- Dependencies' own test suites and benchmarks are never resolved or built.
- A test-only dependency may influence a shared dependency's flag choice.
  Accepted: there is one plan per project and it is deterministic. Building
  two flag configurations of one package in one plan (cabal's qualified
  goals) is not done until there is a demonstrated need.

**Rationale.** Cabal's per-package "try to enable tests, back off silently"
yields plans that change with whether tests were requested and the notorious
"tests were not enabled by the solver" messages. Cargo locks
dev-dependencies unconditionally after learning this the hard way. uv
resolves and installs the dev group by default. Building tests on
`latti build` costs incremental time when a library interface changes, but
surfaces test compile errors when they are introduced, and editors typecheck
every component continuously anyway.

## 7. Where Cabal code is still involved

**Decided.** Two places, both quarantined, and one exception for types.

1. `cabal-parsing-description` depends on **`Cabal-syntax`** for the field
   grammars and the `GenericPackageDescription` type. This is the only
   package that parses with it, and apart from the exception in item 3 the
   only one that depends on it. Keep it that way; do not spread the
   dependency, and do not reimplement the value layer unless this is
   revisited. Whether `Cabal-syntax`'s *types* may serve as Lattice's
   package model above this package is open (§16, item 8).
2. The **`Cabal` library appears as source in the store**, as a dependency
   of Setup executables and of `latti-hooks`, the Hooks shim (§3). Lattice
   never links it; `latti` links `latti-hooks-protocol`, which does not
   depend on it.
3. **`latti-hackage` depends on `Cabal-syntax` for types only** (decided
   2026-10-21). Its derived index stores `pubgrub-cabal`'s `StoredRelease`,
   which is made of `Cabal-syntax` types (names, versions, ranges,
   conditions), and its codec has to name them. It parses nothing: every
   `.cabal` it stores is parsed by `cabal-parsing-description`, through
   `latti`. Like the prototype's (§17), the exception follows §16 item 8:
   answered (a), it is no exception; answered (b), the store's types change
   when `pubgrub-cabal`'s do.

## 8. Target graph and build graph

**Decided (2026-09-18).** Lattice adopts Buck2's distinction.

**Target graph.** Always statically known. Nodes are *configured units*: a
component of a package with its flag assignment, its Backpack instantiation,
the toolchain, the target platform and the build profile. Edges are
`build-depends`, `build-tool-depends` and `pkgconfig-depends` after
resolution. It is computed from `.cabal` files, the project file, the lock
and the toolchain description, with no compiler run. Conditional trees
(`os()`, `arch()`, `impl()`, flags) are resolved when the graph is
configured; they play the role Buck2 gives to configurations and platforms.
A unit's list of modules is static (`exposed-modules`, `other-modules`,
`hs-source-dirs`). One exception: a Hooks unit's pre-configure component
hook (§3) may add generated modules. The diff is settled before the unit's
module graph is extracted and is confined to the unit, so it is a dynamic
output in the sense below, not a new kind of edge.

**Build graph.** Analysis of one configured unit yields its actions: extract
the module graph, compile each module, link, write the package database
entry. Exactly one step is dynamic: the module graph, whose result decides
which compile actions exist. It is Buck2's *dynamic output*.

**Discipline.** Dynamism is confined inside a unit. A module compile may
depend on other modules of the same unit and on finished outputs of units the
target graph already names. It can never discover a new unit or a new edge
between units. Consequences: a missing `build-depends` is a static error
reported before compilation; unit cycles cannot appear at build time; the
target graph is scheduled topologically while a unit's interior is scheduled
by suspension.

**What the static target graph enables.**

- Query commands with no compiler run: `latti tree`, `latti why pkg`, a
  dry-run plan, target-pattern resolution, the flags an editor needs.
  Buck2's separate queries over target and action graphs map to a
  target-level `tree` and an action-level `plan`.
- Target patterns (`pkg:test:foo`, or `foo` meaning any executable so named)
  resolve by lookup.
- Buck2's execution-platform versus target-platform split covers
  cross-compilation and Lattice's GHC-side helpers (§10): the dependency
  plugin, the persistent worker, Setup executables and `alex` run on the
  execution platform; libraries build for the target platform.
- A Setup-mode unit (a component, or a whole package under a Cabal older
  than 2.0, §3) is one whose analysis yields one opaque action. A
  Configure unit's analysis yields the configure action (§3) in front of
  the usual ones; a Hooks unit's yields the rule actions its hooks
  executable reports, in front of the compiles that consume their outputs.

**Decided.** A target is a *configured* component: the same component under
two flag assignments is two nodes.

**Decided (2026-10-13). Analysis yields a provider; there is no configure
step.** Buck2's analysis of a target is a pure function of the target's
attributes and the *providers* of its dependencies, and its result is itself
a set of providers plus actions. Lattice adopts the same shape for a
configured unit.

- A unit's *provider* is what its dependents may know about it: unit id and
  package id, exposed modules with re-exports resolved, import and library
  directories (static and dynamic), the library name, include directories,
  `extra-libraries`, linker and C options, frameworks, the data directory,
  and its dependencies' providers. It is the content of a ghc-pkg
  registration record minus the ABI hash, which no dependent reads (GHC
  takes ABI hashes from interface files).
- A provider is computed before any action runs. For a unit Lattice builds,
  every field is a function of the target graph and the store layout: the
  directories come from the unit's store key (§9), the modules from the
  linked module shape, the dependencies from the graph's edges. For a
  pre-installed unit (a boot library) the provider is parsed from the
  package db snapshot the planner reads before solving (§5). That snapshot
  is part of the toolchain installation fingerprint (§10) and is immutable
  for the life of a plan; a dependent cannot tell a built provider from a
  pre-installed one.
- The register action takes the unit's own provider as input and writes the
  package db entry from it. The action does not produce the record; the
  record produces the action.
- The in-library build has no configure step. What cabal-install's
  `configure` does for a `Simple` package is either a re-derivation of what
  the planner decided (dependency selection, component and Backpack
  configuration, install directories, build-option downgrades, language and
  extension checks) or a fact about the machine (build tools on the search
  path, `pkg-config` queries), which belongs in the build environment,
  computed once. A Configure package's script is its own action (§3), not
  part of configure, so nothing dynamic remains.
- Where a provider has to carry an artifact instead of a value, it is the
  build-script shape, and it is confined: a `configure` script may add
  `extra-libraries` and `ld-options`, so a Configure unit's provider holds
  the `.buildinfo` its configure action writes, and the register action
  takes the provider and that artifact (revised 2026-10-13, §3). A
  Setup-mode unit's provider holds the registration file `Setup register`
  emits (its directories are still Lattice's, since Lattice passes them in,
  §3).

Consumers the provider has to satisfy, taken from the inherited build code:
`hsc2hs` and `c2hs` want the include directories of the dependency closure;
linking wants the library directories of the closure for rpaths and the
`rts` entry; a package with several libraries wants the earlier libraries'
records while building the later ones. None of these needs anything that is
not in the provider.

What this removed from the prototype (§17, 2026-10-13): the per-project
installed package index that `ProjectBuilding` kept in a shared variable
(one `ghc-pkg dump` at startup, an insert after every registration, a read
before every configure); the flattening of a plan node into `ConfigFlags`
and Cabal's `configureFinal` parsing it back; and the `setup-config` file
each unit wrote and re-read, since a `LocalBuildInfo` that is a function
of the plan need not be persisted. Until the build phases are replaced too,
the projection still produces a full `LocalBuildInfo`, because `Build`,
`Register`, `Install` and `Test` consume it; `latti/README.md` describes
`Latti.Provider`.

**Decided (2026-10-14). A unit's actions are first-order data.** The
analysis of a configured unit yields its actions as a value: a closed sum
type with a stable key per node (unit, component, kind, way); the
invocation as data rather than as argv (a GHC action keeps its options
record, from which its inputs and outputs are derived); inputs and
outputs as paths; and no closures anywhere, so that a plan can be
printed, compared, hashed and exported without being run. A Setup-mode
unit yields one opaque action per phase (§3). A dynamic output adds
edges, never nodes (revised later the same day; the first text gave it a
node kind with a named continuation). The module graph adds edges
between the per-module compile nodes. The C source `hsc2hs` or `c2hs`
may write for a module has a fixed name, so the node that compiles it
exists from the start, one per `.hsc` or `.chs` module, ordered after
that module's preprocess node, and is demanded only if the link node
gains its object as an input. The edges come from a *discovery* node: a
node that runs after its producers and writes a file of edges the
executor reads before scheduling what follows, Ninja's `dyndep`
(below). The module-graph plugin is the discovery node of M0; a scan of
the preprocessed sources is the one the prototype needs today. So the
graph has no dynamic node kind. Refined 2026-10-15: `hsc2hs` writes its
C file exactly when the source has a `#def` directive (its own `needsC`
test), so whether it does is a planning query over the source text, and
the file is a declared output of the preprocess node, not a candidate;
only `c2hs`, which decides from the C headers, needs the candidate node
and the discovery. Where nodes do come from running a
program, a test suite's `test-code-generators`, whose output lists
module names, and a Hooks unit's rules (§3), that program runs at
analysis time, before the graph exists, never during the build.
Ordering that is not a data dependency (Template Haskell needs the
compiler's own way built first) is an edge, never the order of a list.

The planner is a plain function of the concrete plan and the build
environment; it is not incremental. The plan is cheap to recompute, and
incrementality belongs to the executor (§11). What the inherited build
code reads from the file system while deciding what to run is classified
once into three kinds, none of them an action's business: a *planning
query*, resolved before the graph is built and recorded as a plan field
(which file is a component's main module and whether it is Haskell;
which sources need which preprocessor, and whether an `.hsc` has a
`#def`; where a program is on the unit's search path, above); a *dynamic output*, the node kind above; or a plain
function of the plan that happened to be written as IO (filtering
`extra-lib-dirs` by existence). The rebuilder (the engine's traces since
2026-10-21; cabal-install's package file monitors before) is the
executor's, wrapped around the actions, never inside them.

**Decided (2026-10-21). No incremental query layer; edges are paths.**
The write-up *Incremental computation, build systems, and inspectable
graphs* (2026-10-14) separates three responsibilities: an incremental
query engine for planning (Acar, Adapton, DICE), a symbolic graph
constructor (Chris Done's applicative-wired monad), and an executor
(*Build Systems à la Carte*). Lattice builds the executor (§11) and
neither of the other two now.

- *No query engine.* The planner is the plain function above. What
  cabal-install's `Rebuild` monad caches between runs is obsolete (the
  solver plan and the source hashes: the lock is the solver's output,
  §5, and a workspace unit's id has no source hash), cheap (the project
  file and the `.cabal` files), or a toolchain probe, which wants one
  memo keyed by the installation fingerprint (§10), not an engine. If
  planning time is ever measured to matter, the first remedy is a trace
  entry per unit's analysis, keyed by the digest of its plan node and the
  environment fingerprint, in the executor's own trace database (§11):
  analysis as a cached action, with no second mechanism.
- *Edges are paths.* A node's inputs and outputs are paths, and the graph
  is the producer-of-path relation over them, which is Ninja's and
  Buck2's shape and what the export (§13) proved complete. A symbolic
  `Value` applicative would be a second edge language saying the same
  thing, and the identity it leaves open is the key above.

**Proposed, later.** An internal eDSL in the applicative-wired shape, a
monad that registers nodes and an applicative that wires their outputs
into inputs, for the analysis to construct the graph with, if it reads
better than building the IR by hand. It would produce the same
first-order IR, with the paths derived from the wiring, and change
nothing in the executor.

**The proof that the graph is complete is that Ninja can run it (§13).**
A Ninja file is a first-order action graph and nothing else: rules with
a command line, build statements with explicit, implicit and order-only
inputs and outputs, pools, and one mechanism for dynamic edges. If
`ninja` runs the export with latti absent, then every action is a
command, every dependency is a file edge, and nothing is read from
ambient state. Ninja's `dyndep` is this section's discipline: a file
produced by a dependency may add implicit inputs and outputs to build
statements that already exist, one per explicit output, and may not add
a statement. So the per-module plan exports as one compile edge per
module from the static module list, with the object file explicit and
the interface and dynamic twins implicit, and one module-graph edge per
unit whose output is the dyndep file every compile edge names. Header
dependencies of C sources use Ninja's other mechanism, a dependency file
the C compiler writes. A stub header from a foreign export is an
implicit output of the module's compile edge, reported by the module
graph, which replaces Cabal's rule that every C file is compiled after
every Haskell module. The C source `c2hs` may write fits the same way
(`hsc2hs`'s is a declared output of its preprocess statement, above):
its compile statement exists per `.chs` module, with the source as an
input that no statement declares and an order-only dependency on the
preprocessed module, and the unit's discovery statement, run after
preprocessing, writes the dyndep file that gives the link statement the
object as an input, so the compile runs only when the source was
written. A statement cannot name as its dyndep a file produced after it
runs, which is why the preprocess statement does not declare the source
itself. The references: cabal
has no such value (`build-info.json` is a dump after the fact); cargo's
jobs are closures, with a serialised `--build-plan` on the side; Buck2's
analysis registers first-order actions with declared inputs and outputs,
`aquery` prints them, and execution is a separate phase; Go's `-n`
prints the commands without running them. Lattice wants Buck2's shape
and Go's `-n`.

**The action vocabulary (2026-10-14).** The node kinds a unit's analysis
may yield, each with what it runs, what it reads and what it writes,
taken from a pass over every spawn and file write in the inherited build
path; `latti/README.md` ("The build path, enumerated") maps each
inherited function to a kind. A key is (unit, component, kind, way), and
the source file as well for the per-file kinds. "Record" means the unit's
provider rendered as a package db entry (above); "closure" means the
records of the unit's dependency closure.

Per unit, before its components:

- *fetch*: download the pinned tarball and the pinned revision's `.cabal`
  file. Reads the URLs and the SHA-256s from the lock; writes the two
  files. A node only in the portable export (§13); `latti build` fetches
  in-process (§5).
- *unpack*: extract the tarball, write the revision's `.cabal` file over
  the one in it, and move a shipped `dist/` of preprocessed sources into
  the build directory. Reads the tarball and the revision text; writes
  the source tree.
- *configure*: Configure units, main library and executables only (§3).
  Runs `sh configure` in the build directory with the toolchain's C
  compiler and its flags as `CC`, `CFLAGS`, `CXX` and `CXXFLAGS`,
  `--host` when cross-compiling, the flag assignment as `CABAL_FLAG_*`
  variables and `extra-prog-path` on `PATH`. Reads the script and
  whatever the script reads; writes `<pkg>.buildinfo`, a second input
  of the unit's compile, link and register nodes.
- *setup compile*: Custom and Hooks units. Writes `setup.hs` (a copy of
  `Setup.hs`, `Setup.lhs` unlit, or the generated Hooks main beside a
  copy of `SetupHooks.hs`) and `setup_macros.h`; runs `ghc --make
  -threaded` against the setup closure's records and nothing else.
  Writes the `setup` executable.
- *setup phase*: Custom and Hooks units: one opaque node per Setup phase
  (configure, build, copy, register, test), the executable with its
  flags, build tools and `extra-prog-path` on `PATH`, data directories
  in the environment. The register phase writes the record file that the
  register node below takes in place of the provider.

Per component, in the package's component order:

- *autogen*: write `Paths_<pkg>.hs`, `PackageInfo_<pkg>.hs`,
  `cabal_macros.h`, and an empty `.hsig` per Backpack requirement, into
  the component's autogen directory. A pure function of the plan; the
  exporter writes them at export time (§13).
- *preprocess*: per module, and the main file, whose source is a `.hsc`,
  `.chs`, `.x`, `.y`, `.ly` or `.cpphs` file: `hsc2hs` (the C compiler
  as `--cc` and `--ld`, the include and library directories, libraries
  and options of the component and of the closure, `cabal_macros.h`
  force-included, through a response file), `c2hs` (the C compiler as
  its cpp), `alex -g`, `happy -agc` or cpphs. Reads the source and the
  headers it includes; writes `<Module>.hs` into the component build
  directory, with the module's `.hs-boot` copied beside it. `hsc2hs`
  writes `<Module>_hsc.c` and `<Module>_hsc.h` beside the module exactly
  when the source has a `#def`, read off the source at analysis
  (2026-10-15), so they are outputs of the node; `c2hs` may write
  `<Module>.chs.c`, which it decides from the C headers, so each `.chs`
  module has an extra-source node for that file from the start, and the
  discover node below says whether it is demanded. A test suite's `test-code-generators` run a build tool
  whose output names modules, so they run at analysis time (above),
  and the modules they write are ordinary inputs of the compile node.
- *discover*: per component with `.chs` modules, after its preprocess
  nodes: which of the candidate C sources `c2hs` wrote. Reads the
  component build directory; writes their paths, which the candidates'
  compile nodes and the link nodes name and read before they run: the
  candidate's object is an input of the link only if it was written. The
  one discovery of this vocabulary today; the module-graph node of M0 is
  the second, and the same kind.
- *compile*: per needed way, or per dynamic-too pair, one `ghc --make`
  (`-no-link` for anything but a library) over the component's modules
  and main file, with the closure's records as `-package-id`, the
  per-way interface and object suffixes, `-dynamic-too`, `-prof`,
  `-fPIC`, `-fhpc`, bytecode beside objects when wanted, the extensions,
  options, CPP includes, and the build tools' directories on GHC's own
  `PATH`, through a response file. Reads the sources, the autogen and
  preprocessed files, the `.hs-boot` files, the headers, the closure's
  interfaces; writes per module and way the interface and object, the
  dynamic twins, `.gbc` bytecode, `<Module>_stub.h` for a foreign
  export, and the HPC `.mix` files. The compiler's own way goes first
  when Template Haskell is used. After a dynamic-too pair with coverage
  on, the `.mix` directory is copied from the dynamic way to the vanilla
  one: a *copy* node. M0 replaces this node by one module-graph node and
  one compile node per module and way (§10); nothing above it changes.
- *compile extra source*: per C, C++, assembler, C-- or JavaScript
  source (JavaScript only for that backend), plus a non-Haskell main
  file; per needed way for a library, with the way's object suffix, and
  for the one wanted way otherwise: `ghc -c` with the C options and
  include directories of the component and of the closure, `-fPIC`,
  `-prof`, `-dynamic`. Reads the source and its headers, the stub headers
  of the compile node among them; writes the object.
- *link*: a library, per wanted way: the archive `libHS<unit>.a` through
  `ar` over every Haskell and extra object, with `HS<unit>.o` through
  `ld -r` beside it for GHCi when wanted, `-staticlib` through GHC when
  wanted, and the bytecode library through GHC when wanted; the profiled
  archive the same way; the shared library through `ghc -shared` over
  the dynamic objects, with the closure as `-package-id`, the
  component's libraries, library directories and frameworks, and rpaths
  from the closure's library directories, `$ORIGIN`-relative when
  relocatable; the profiled shared library the same way. An executable,
  test suite or benchmark: one `ghc --make` over the inputs of its
  compile node plus the linker options, the extra objects, `-no-hs-main`
  when there is no Haskell input and `-static` when fully static; writes
  `<builddir>/<name>/<name>`. A foreign library: `ghc -shared -fPIC
  -no-hs-main -flink-rts`, with `.def` files on Windows, written under a
  build name and renamed to its target name: a *rename* node.
- *register inplace*: per-package builds only (§3: a Custom package, or
  any package under a Cabal older than 2.0): a library's record with the
  ABI hash `inplace` written into the package's internal db, then
  `ghc-pkg recache`, so that the package's later components see it. A
  per-component build has no such node; the dependent unit's compile
  node names the record.

Per unit, after its components:

- *copy*: gone (2026-10-15): there is one build style and every unit's
  outputs land in its own directory, where its record points (§17).
  Cabal's copy had, per library: the interfaces per way,
  `extra-compilation-artifacts`, the archives, the shared libraries per
  flavour and per `extra-bundled-libraries` entry, the bytecode library,
  the `install-includes` headers. Per executable: the binary into `bin/`
  with its prefix and suffix. Per foreign library: the file, with
  versioned symlinks off Windows. Per package: `data-files` by glob into
  the data directory, license files into the doc directory. Then
  `cabal-hash.txt`, and the move of the image into the store under a
  lock. What survives: *install includes* and *install data files*, one
  copy node per file into the unit's `include/` and `data/`, from
  planning queries (the header lookup, the glob), so that a dependent
  sees exactly what an installed package would (§17); and *strip*, a
  node of its own over a binary or a static library when stripping is
  on.
- *abi hash*: store units: `ghc --abi-hash` over the library's modules,
  reading its interfaces; writes the hash into `abi-hash` in the
  component's build directory, which the register node reads
  (2026-10-15). No dependent reads it (above), so the node is a
  candidate for deletion, not export.
- *register*: write the record, `${pkgroot}`-relative when relocatable,
  into the unit's package db (§9) and `ghc-pkg recache`. Today: `ghc-pkg
  register` into a shared db, serialised by a lock, or the `.conf`
  written directly and recached when multi-instance. Reads the record,
  the ABI hash and a Configure unit's `.buildinfo`; writes `<unit>.conf`
  and `package.cache`.
- *test*: per enabled test suite: run `<builddir>/<name>/<name>` with the
  build tools on `PATH`, data directories in the environment,
  `HPCTIXFILE` when coverage is on, and the closure's library directories
  on the loader path for a dynamic executable; capture the output into
  `<dist>/test/<name>.log` and a package log; with coverage, `hpc sum`
  and `hpc markup` into `hpc/<way>/html`. Not a build node: `latti
  test`'s run step, a phony target in the export, whose outputs no node
  reads. The `detailed-0.9` interface is a non-goal (§15).

Not actions, and never nodes:

- *Toolchain probes*, run once when the build environment is made (§17,
  2026-10-12): `ghc --info`, `ghc --supported-languages`, `ghc-pkg dump`
  of the global db, the `ld -x` probe, which compiles and links a C file,
  the version probe of every known program, and the `pkg-config` queries
  (above).
- *Planning queries*, answered before the graph is built and recorded as
  plan fields: the main file and whether it is Haskell or C; which module
  has a preprocessor source, and which has an `.hs-boot`; which programs
  the unit's search path yields; whether an `extra-lib-dirs` entry
  exists; the `data-files` globs and the `install-includes` lookups.
- *The rebuilder's files*: the package file monitors, `setup.version`,
  the modification-time comparisons that the preprocessors and the
  extra-source compiles make, and GHC's own recompilation check. These
  wrap a node; none is inside one.
- *The executor's bookkeeping*: `plan.json`, build logs, the store commit
  under its lock, the serialisation of registrations, and the creation
  of package dbs (`ghc-pkg init`) and of build directories.

**Proposed.** Keep an *unconfigured* target graph as a first stage, answering
"what packages are in this workspace" without solving, for `latti add` and
`latti new`.

**Later.** If the dependency plugin is given a finder that answers from
`exposed-modules` in the target graph instead of from interface files on
disk, module-graph extraction moves into static analysis and the whole
workspace plans in one pass before anything compiles.

## 9. Store

**Decided (2026-09-18).** Lattice does not copy cabal's store.

- **Cache key is the action**, not the unit: compile this module with these
  interfaces, these flags and this toolchain fingerprint. The digest of the
  action names the output. A "built package" is a view assembled from cached
  actions, never a stored thing. (Go and Bazel/Buck2, not cabal or uv.)
- **The store is global and holds local packages too.** Switching branches
  costs nothing; jj workspaces of one repository share every compiled
  module; CI clones hit whatever is cached. **There is no per-project build
  directory** and no equivalent of `dist-newstyle`.
- What a command runs against is a small *environment*: a GHC package
  database whose entries point into the store, plus final binaries. `latti
  run` puts it on the PATH. Libraries need neither copies nor links;
  executables and build tools are hard-linked (works on NTFS on the same
  volume; no symlinks anywhere).
- **An environment is a store output (2026-10-14)**, named by the digest of
  its contents: the units it registers, the units it exposes, the binaries
  it links. It holds the package database, the GHC environment file and a
  `bin/` directory. Since it is a cheap view, each invocation gets exactly
  the environment it needs (§13): the closure of one executable, the whole
  workspace, the workspace plus `--with` packages. Each is cached like any
  other output and collected by age. Nothing in an environment can be stale,
  because a view holds only what was built for it. A project has no
  environment directory of its own; this refines the bullet above, which
  did not say where the environment lives, in the direction of "no
  per-project build directory". uv's `--with` overlays, cached by their
  requirements, are the precedent.
- **Garbage collection is automatic by age** (Go's model), with an explicit
  `latti cache clean`. Lock files of recently used projects act as implicit
  roots.
- **Each unit's registration is its own package db (2026-10-14).** The
  register action owns a db directory holding one entry, so its outputs
  have one writer, and a unit's compile actions name the dbs of their
  dependency closure through the response file. An environment, above,
  is still the one db a command sees; it is assembled from those
  entries. Reason: in a shared db every register action rewrites the one
  `package.cache`, which no action graph can express (Ninja refuses two
  producers of one output) and which the prototype serialised with a
  lock. nix's per-package dbs are the precedent.
- Toolchain fingerprint, flags, profile and target platform are inputs to
  the action digest, not directory layers.
- A Setup-mode unit is one coarse action whose output is a whole installed
  component, or a whole installed package under a Cabal older than 2.0
  (§3).
- Constructive traces (§11) make a shared remote cache a later addition, not
  a redesign.

**Rationale.** cargo caches sources globally but rebuilds every dependency
per project. uv and pnpm keep a global content-addressed store and hard-link
into per-project environments. Go caches every compile action, including the
user's own packages, invisibly, and trims by age. Cabal's store is global and
hashed but coarse (one entry per package configuration), never collected,
and local packages live in a throwaway directory. Stack shares only within a
snapshot.

## 10. Compilation

**Decided (2026-09-18).**

- **Per-module compilation from day one.** The build node is a module,
  hashed on its source, the interfaces of its imports and its flags. Early
  cutoff works at module granularity.
- **Lattice never calls `ghc --make`** (decided 2026-09-18). `--make` hides
  the dependency graph inside GHC, so the build system cannot see, cache or
  schedule it. Every compile is a single-module request, to the worker or
  to one-shot `ghc -c`. Consequences: interface directories of dependencies
  are passed explicitly; `.hs-boot` files are compiled as their own nodes
  (the module graph reports boot dependencies); Template Haskell in one-shot
  mode needs object code or bytecode of imported home modules, which the
  worker keeps loaded. `latti repl` is exempt, since an interactive session
  is not a build. Haddock driving GHC internally is not the build either.
- **Module graph extraction is done by GHC**, through a frontend plugin that
  runs GHC's own downsweep and emits the graph as JSON (per-module sources,
  imports, package dependencies, CPP options, preprocessor). Lattice never
  parses imports itself. Preprocessing (CPP, unlit, custom preprocessors) is
  therefore handled correctly. Reference: the out-of-tree packaging of GHC
  MR !11994 in the sibling `ghc-make-deps` checkout.
- **A persistent GHC worker** avoids per-module startup cost. Reference:
  MercuryTechnologies/ghc-persistent-worker, whose frontend plugin turns GHC
  into a server reading requests on stdin and answering on stdout, keeping
  loaded libraries and bytecode warm. **Lattice owns the worker pool and
  speaks the plugin's stdin/stdout protocol directly**, skipping that
  project's Unix-socket orchestrator and its client. Fallback is single-shot
  GHC with identical arguments. Template Haskell heavy code gains most.
- **GHC-side helpers are a core mechanism.** The dependency plugin, the
  worker plugin, Setup executables and `latti-hooks` are all Haskell packages
  that Lattice builds against the project's GHC into the store on first use,
  and runs on the execution platform. One implementation, one name.
- **Ordering.** GHC's finder classifies an import as home or external by
  locating an interface file, so a unit's module graph is extracted after
  its dependencies are built. See §8 "Later" for how to lift this.

**Toolchain abstraction (decided in direction, GHC-only in implementation).**
Multiple compilers are wanted, and Cabal's approach is rejected: one large
hard-coded module per compiler flavour; compiler conflated with target (the
JavaScript backend became a separate flavour); `impl()` names baked into
every `.cabal` file. Instead, a *toolchain* is a compiler plus a target
platform, described declaratively: how to query version and capabilities,
how to compile one module, how to link, output file extensions, package
database shape. GHC native, GHC→JavaScript and GHC→wasm are one compiler
with three targets. Per-module compilation shrinks the protocol to "compile
one module" and "link". `impl()` evaluation reads its flavour name from the
toolchain description. Realistic second compiler: MicroHs.

**Toolchain provisioning (decided).** Left to ghcup at the start; Lattice
may manage GHC later. Lattice still records the GHC version in the lock, and
a pinned version resolves through ghcup's lookup on a fresh machine. The
installation fingerprint is an input to action digests (§9), not part of the
lock, since it differs between machines sharing one lock (2026-10-10).

## 11. Build-system primitives

**Decided (2026-09-18).** The primitives follow *Build Systems à la Carte*.
In the paper's table Lattice is **cloud Shake**:

- **Tasks are monadic, but bounded.** Applicative over units (the target
  graph); monadic within a unit, with the only dynamic dependency being one
  fetch of the module graph (§8).
- **Rebuilder: constructive traces.** Verifying traces give early cutoff (a
  comment change alters the source hash but not the interface hash);
  constructive traces add the content-addressed cache of outputs keyed by
  input hashes, which is the store of §9. Deep constructive traces (Buck,
  Nix) are rejected because they trade early cutoff away.
- **Scheduler: suspending.** Monadic tasks rule out topological; suspending
  fits an in-process build with a thread per task and wastes no work on
  abandoned partial runs.

**Consequences, decided.**

- Keys are a closed, typed sum, serialisable and stable across runs: module
  interface, module object, unit library, resolved plan, downloaded tarball,
  index state, toolchain fingerprint, the `.cabal` file itself.
- Values hash. Interfaces hash by GHC's own ABI hash stored in the `.hi`
  file, so early cutoff agrees with GHC's recompilation logic. Objects hash
  by content.
- Multi-output tasks: one GHC invocation writes `.hi`, `.o` and their
  dynamic twins; handled with the `multi` partition construction.
- Self-tracking: the `.cabal` file, project file and toolchain are input
  keys; the task producing a unit's build tasks fetches and parses the
  `.cabal` file (the monadic self-tracking variant).
- Everything is a key, including resolution: the resolved plan is a value
  and `latti.lock` is its committed subset (§5, 2026-10-10); downloading a
  tarball is a task; the index state is an input.
- The module graph is recorded as a value the build depends on, never as
  ambient state, so adding an import is visible immediately.
- Traces persist on disk, shared with the output store, so a fresh clone
  starts warm.

**Decided (2026-10-21). What a compile reads, and when Lattice learns it.**
`ghc --make` cannot say in advance which files it will read, which is one
more reason it is not used (§10). With one compile per module, a module's
inputs fall into three classes, each known at a different time:

- *Before the build:* the module's source, from the static module list
  (`exposed-modules`, `other-modules`, `hs-source-dirs`, or the
  preprocessor's output), the generated modules, the flags, and the
  providers of the unit's dependencies.
- *After discovery:* the interfaces of the home modules it imports, its
  boot dependencies, and the files CPP `#include`s. All three come from the
  module-graph plugin, which runs GHC's own downsweep after CPP and, with
  `-include-cpp-deps`, reports each module's included files
  (`pm_extra_src_files`) in the `cpp` array of its JSON. They are edges
  added by the discovery node (§8), never nodes.
- *After the compile:* files Template Haskell declares through
  `addDependentFile`, which is also how `embedFile` and its kin declare
  theirs. They cannot be known until the splice runs. GHC records each one,
  with its hash, among the usages of the module's `.hi` file. Lattice reads
  them back after the compile and records them in the trace as *discovered
  inputs*, as Ninja's `deps = gcc` and Shake's `needed` do.

The output store looks a compile with discovered inputs up in two steps,
as Buck2's dep files and ccache's direct mode do: the digest of the inputs
known beforehand finds the list of paths the last compile discovered, and
the digest of those paths' contents, added to it, finds the outputs. A
first compile is never wrong, since there is nothing to hit; afterwards,
every file the compile declared is in its key. Verifying traces use the
same list. In the Ninja export (§13) the same inputs need a `depfile` per
compile edge, which GHC does not write; until a helper writes one from the
usages, the export does not track them.

What no build system catches without a sandbox: a splice that reads a file
through `runIO` without declaring it. Lattice does not support it; such a
module rebuilds only when something it declared changes. Lattice may warn
when a discovered input under the package directory is missing from
`extra-source-files`, since `sdist` would then drop it. Alternatives
rejected: declaring Template Haskell inputs in the `.cabal` file (no field
exists, and packages on Hackage would not fill it), and treating every
file under the package directory as an input of every module (one edit
rebuilds the unit).

**Decided (2026-10-21). The executor.** The primitives above, applied to
the action graph of §8, replace cabal-install's `Rebuild` monad, its
file monitors, its dry run and its two-level job control. It is M0's
engine, built in the prototype before per-module compilation
(`PLAN.md`, "Before M0: the executor").

- *One scheduler over the whole graph.* The paper's `Tasks` function is a
  lookup in the graph. A unit boundary is an ordinary edge (a dependent's
  compile reads the register node's db), so a dependent's modules compile
  while the dependency's test suite links. cabal-install schedules units
  topologically and runs a unit's phases in sequence; that is gone.
- *Suspending on STM.* One thread per demanded key, claim-or-wait on the
  key's state, so two demands of one key share one run; a job semaphore
  bounds the spawned processes.
- *The one monadic fetch* is the discovery node's edge file (§8): a node
  fetches its static inputs, then the edge file its graph entry names,
  then the inputs that file adds. The same mechanism as the export's
  `dyndep`, so the engine and Ninja cannot disagree about the graph.
- *Constructive traces, one per action.* A trace holds the digests of the
  static inputs, the discovered inputs with their digests, and the
  digests of the outputs; lookup is the two-step one above. A dependent's
  trace holds its producer's output digest (an interface by its ABI hash,
  anything else by content), which is early cutoff. Nothing is keyed by
  path and modification time, so there is no configure/build/register
  split and no `fileMonitorKeyValid`.
- *The store behind an interface.* The prototype's instance is the output
  path under its build directory; §9's is the action-keyed
  content-addressed store with materialisation a separate step. The
  engine is the same in both.
- *The dry run and the plan report* read the traces: which are invalid,
  and which input changed. That replaces `BuildStatusMap` and gives a
  better reason than it did.
- *The engine is its own package*, generic over the action type (what to
  run, its inputs, its outputs, its discovery edge, as a record of
  functions), with nothing of Cabal in it, so that M0's test, two clones
  sharing one store and the second build compiling nothing, has a home
  outside the prototype.
- *The `--make` compile node's inputs*, until per-module compilation:
  first the hashed source tree of a checkout (what the file monitor
  watches today; a tarball's hash is in the lock), then the module-graph
  plugin as the unit's discovery node, whose JSON names each module's
  imports and CPP includes, so the inputs are exact with `--make` still
  compiling. Per-module compiles then only split the node. Discovered
  Template Haskell inputs (above) come with the second step.

**Decided (2026-10-22). The prototype's discovery node is `ghc -M`.**
The second step above, as built (`PLAN.md`, "Before M0: the executor",
step 5). It applies to workspace units only; a tarball unit's sources
do not change under the build, since the lock pins its hash.

- *The discovery node is GHC's own `-M`, not the plugin.* GHC 9.12 runs
  `-M` with `-include-cpp-deps` and `-dep-makefile FILE`, takes the
  compile's own flags and module names, and writes, per module, its
  source, its CPP includes (the force-included macros header, the
  package's headers, `ghcversion.h`, system headers) and the interfaces
  of the home modules it imports. That is everything the `--make` node
  needs, and since it is a plain GHC command, no helper is built and the
  export needs none. The plugin was tried first and does not work as
  packaged: run as a frontend under GHC 9.12.2, its downsweep finds no
  home module, neither a module named on the command line nor one a file
  target imports, while `-M` with the same flags finds them all. Whether
  M0 needs the plugin's JSON (per-module options, package dependencies,
  preprocessor), or `-M`'s import edges suffice, is decided at M0; §10
  stands until then.
- *One discovery edge per component*, before its compile edges. It runs
  `ghc -M` with the first compile's flags, then turns the makefile into
  two files: the dyndep file every compile edge of the component names,
  adding the sources and CPP includes (the interfaces are dropped: they
  are the compile's own outputs), and a dependency file in Make's
  syntax, its own read set, so that it runs again when an included file
  changes. `latti build` does the conversion in-process; the export runs
  a `sh` script, which makes the paths absolute.
- *Template Haskell's files from interface dumps.* A workspace compile
  also gets `-ddump-hi -ddump-to-file -dumpdir DIR`. GHC writes the
  interface of each module it compiles, `addDependentFile` usages
  included, and leaves the dumps of modules it did not recompile, so
  the dumps are always every module's current usages, with no process
  after the compile. Dump flags are not in GHC's recompilation
  fingerprint. A dump is named after the module's source path as GHC
  found it, so the directory is padded below the component's build
  directory by as many components as the source paths have leading
  `..`, and the engine reads each module's dump where GHC wrote it, from
  the source the makefile names. A usage that is one of the edge's own
  outputs (the object of a home module a splice loaded) is dropped.
  `ghc --show-iface` per interface was the alternative: 0.07 s a module,
  every time the node runs. The cost is disk: latti's own library leaves
  120 MB of dumps, the static and the dynamic way's (measured
  2026-10-22). If that matters, a dump of the usages alone needs a GHC
  that writes one. The export does not track these (above).
- *C and C++ sources get the C compiler's dependency file*: `-MD -MF
  OBJ.d` through `-optc` or `-optcxx`, read after the compile. Its paths
  are relative to the package directory, where GHC runs the C compiler,
  and Ninja reads a depfile relative to its root, so the export names it
  only for a package at the root.
- *What keeps the source tree as an input:* the edges whose read set is
  still unknown: preprocessing (`hsc2hs` reads headers), a configure
  script, every Setup-mode edge, an extra source that is neither C nor
  C++, and a link with an `extra-lib-dirs` entry inside the package. The
  export marks them; links and Haskell and C compiles read only what
  they name or discover.
- *An edge between units is the dependency's db stamp too.* A dependent
  read a library only through its db's `package.cache`, and `ghc-pkg
  recache` writes the same cache when only the library's objects or
  interfaces changed, so the engine, comparing contents, cut the
  dependent's compiles and link off. Ninja, comparing times, did not.
  Within one package the source tree hid it, across packages it was
  there since the engine came. A registration now also writes
  `package.db.stamp` beside the db, the digests of everything it
  registers (the export touches it), and a dependent reads it with the
  cache. It is coarser than an interface's ABI hash: a dependent's
  `--make` runs again when only the library's objects changed, and
  GHC's own check then compiles nothing. M0's per-module traces make it
  exact.

Why not Shake, which has dynamic dependencies, typed oracles and early
cutoff: Shake keys its database by path and rule in a per-project
`.shake` directory, while §9 keys the store by action digest, globally,
with no project build directory; and its rules are closures, so a Shake
build cannot be the value the export is. The engine is the part of Shake
Lattice uses, over a graph it already has as data.

**Open.** Whether the unit of an action is one module or one module in all
its ways. The on-disk format of the trace database (likely a single embedded
database rather than a journal); the engine starts with an in-memory map
serialised on exit and the format is chosen after measuring.

**Later.** Cross-process or cross-machine task execution (an orchestrator
and builder protocol), which constructive traces make an addition rather
than a redesign.

## 12. Build profiles

**Proposed.** Profiles rather than a dozen independent flags: dev and
release, with profiling, `-split-sections`, static and dynamic as profile
attributes. Dependencies build at `-O1` in both profiles.

**Open.** Whether the dev profile builds local packages at `-O0`. It is the
largest single win for incremental build time and the largest departure
from cabal's default. Leaning yes.

## 13. Command surface

**Decided.**

- **The command-line interface follows the *Command Line Interface
  Guidelines* (<https://clig.dev>) (2026-10-13).** Every command, flag,
  message and exit code is checked against them; a departure is recorded
  here with its reason. In practice: human-readable output by default and
  a machine-readable form on request, primary output on stdout and
  messages on stderr, colour and progress only on a terminal and never
  under `NO_COLOR`, exit code zero only on success, standard flag names
  (`--help`, `--version`, `--quiet`, `--verbose`, `--dry-run`), no
  prompts when stdin is not a terminal, and error messages that say what
  went wrong and what to do about it. Jeff Dickey's *12 Factor CLI Apps*
  (2018) is the companion reference and adds three rules: flags rather
  than positional arguments wherever a command takes more than one kind
  of input, tabular output that fits the terminal width with
  `--columns`, `--no-headers` and `--no-truncate`, and configuration and
  cache under the platform's directories (XDG on Unix, the known folders
  on Windows, §14).
- **`latti run` is modelled on `uv run`, not `cabal run`.** It builds
  whatever the command needs, then executes an arbitrary command with
  workspace executables and build tools on the PATH and a GHC package
  environment pointing at the project's dependencies. `latti run my-exe`,
  `latti run ghci`, `latti run runghc Foo.hs` all work with no special
  cases. A workspace executable wins over a PATH command of the same name.
  `--with pkg` adds an ad hoc dependency.
- **`latti run` builds what the command needs, and no more (2026-10-14).**
  For a workspace executable: that executable's closure, including its
  `build-tool-depends`, whose executables also go on the PATH (cargo's
  latency). For any other command: the whole environment (uv's sync),
  meaning every workspace library and executable, the libraries every
  workspace component depends on, test suites and benchmarks included, and
  the `dependencies:` entries (§4). Test suites and benchmarks themselves
  are not built. Each is its own environment in the store (§9).
- **The environment exposes the workspace libraries, the direct library
  dependencies of every component of every workspace package, the
  `dependencies:` entries (§4) and the `--with` packages (2026-10-14).**
  Everything else in the closure is registered but hidden. For a workspace
  executable, whose environment is its closure, this means the workspace
  components in that closure. A dependency added to a package (`latti add
  text`) can then be imported in `latti run ghci`, whichever component it
  went to, which is what users expect. uv agrees: `uv add` then `uv run
  python -c "import pkg"` works, and `uv run` syncs the dev group, so test
  dependencies are importable too. uv goes further and exposes everything
  installed, transitive dependencies included, since Python has no package
  visibility; Lattice keeps GHC's discipline and stops at direct
  dependencies. Exposing fewer does not work: a GHC environment file hides
  every package it does not list, so without the direct dependencies even
  `base` is hidden and ghci has no Prelude. Accepted costs: two components
  depending on packages that export the same module make that module
  ambiguous in ghci, an error GHC reports only on import; and the
  environment builds the libraries test suites and benchmarks depend on,
  which §6 resolves and locks anyway and `latti build` has normally built
  already.
- Script header blocks (`cabal run script.hs` style) are a non-goal (§15,
  2026-10-13); `latti run runghc Foo.hs` inside a project covers the case.
- `latti build` and `latti test` as in §6.
- **`latti plan` prints the action graph, as JSON or as a Ninja build
  (2026-10-14).** It is the action-level query §8 names, the `aquery` to
  `tree`'s target level. `--format json` is the plan the §17 prototype
  writes as `plan.json`, extended with each unit's actions. `--format
  ninja` writes a directory holding `build.ninja` and the inputs the plan
  generates (autogen modules, the macros header, each unit's package db
  entry with `${pkgroot}` paths), and `ninja` builds it with latti
  absent. The flag spelling is settled against clig.dev when it is
  implemented. The export is per OS and GHC version, and portable:
  top-level Ninja variables for the compiler, `ghc-pkg`, `hsc2hs`, the C
  compiler and the source and output roots, defaulting to PATH lookup,
  with an optional included `vars.ninja` for overrides; compile outputs
  land where they are consumed, so there is no copy phase; no latti
  helper appears in any command, so actions carry no environment of
  their own. Sources are fetched by the graph: the lock pins each
  package's tarball hash and its `.cabal` revision hash (§5), and a fetch
  whose output is pinned by hash is an action in the sense of §9 (nix's
  fixed-output derivation, Buck2's `http_archive`). Two downloads per
  package, the tarball, unpacked with its `.cabal` file excluded, and the
  revision's `.cabal` file into the unpacked directory, so a revised and
  an unrevised package have the same shape. The hash is checked inside
  the download edge, to a temporary name renamed on success and deleted
  on failure, so the tarball exists only if it matched and nothing
  downstream (a `configure` script executes code) ever sees unverified
  bytes; a Ninja validation is the wrong tool for that check, since a
  validation by design does not order its consumers. Downloads run in a
  small pool. `curl` and `tar` are the tools on all three platforms
  (Windows ships both since 10 1803); the hash check is the one command
  that differs per platform, and Ninja runs commands through `sh -c` or
  `cmd /c`, so portability is the exporter's job, as it is CMake's. Test
  suites are a phony target in the `console` pool. Ninja is an export and
  an oracle, never the engine (§15).

  *Implemented (2026-10-15, `PLAN.md` step 7).* The spelling is `latti
  plan [--format json|ninja] [-o PATH] [TARGET...]`: `json` is the
  default and goes to standard output, or to the file `-o` names;
  `ninja` writes the directory `-o` names, `dist-latti/ninja` by default.
  `plan` reads the lock and never writes it, and fetches and unpacks the
  sources it needs, since the inventory of a component reads them. What
  the export looks like, settled while writing it: it runs from the
  project root (`ninja -f EXPORT/build.ninja`) and every path in it is
  relative to the root; each command changes into its unit's source
  directory, as the build runs it, and the paths under the root in its
  arguments are rewritten relative to that directory, which is why C
  header dependencies through `depfile` are not tracked (Ninja resolves
  a depfile's paths from its own directory). The tools are Ninja
  variables, set in a `vars.ninja` the exporter writes with the names
  latti found the programs by, less the compiler's version suffix
  (`ghc-pkg`, not `ghc-pkg-9.12.2`), for the user to edit; the
  compiler's library directory, which the boot packages' records point
  into and hsc2hs and the dynamic links name, is `ghc_libdir` in a
  separate `ghc.ninja`, the one file of the export that is the
  machine's and not committed. Two rules,
  with and without a response file, both `restat`, so a `ghc --make`
  that rewrote nothing does not cascade. The generated inputs are stored
  under the export, one directory per unit id, and copied into place by
  their edges; the registration is the copy of the `${pkgroot}` record
  into the unit's db and a `ghc-pkg recache`, and a dependent's compile
  reads the dependency's `package.cache`. A `configure` script and a
  Setup phase get the paths under the root absolute through a `root`
  variable the shell sets, because autoconf and Cabal refuse relative
  install directories; a Setup phase's output is a stamp. The export's
  `Paths_<pkg>` names its directories relative to the root (a committed
  export holds no absolute path), so the `<pkg>_datadir` variables are
  in the environment of every preprocessor run and test run, absolute
  through `root`; the build's `Paths_<pkg>` stays absolute (§17). A
  tarball is extracted with `tar -m`, so the sources are newer than the
  tarball, and the unpack edge declares as its outputs the files under
  the source directory that the package's edges read. A strip is a
  command of the edge that wrote its target, since Ninja has no in-place
  edit. The discovery of the C sources c2hs wrote is a generated `sh`
  script on every platform. The rpaths of a dynamic way under the root
  become relative, which is wrong at run time: the dynamic exclusion of
  §17 again. Checked on Linux: the six fixture projects and latti itself
  build from their exports, a second `ninja` has nothing to do, and the
  `test` target passes. Not checked: the Windows rendering (`cmd`
  quoting, `copy`, `certutil`), macOS's `shasum`, and c2hs.
- **Lattice edits the files it reads in place, never reformatting them
  (2026-10-09).** `.cabal` and `cabal.project` files are edited through a
  lossless syntax tree that `latti-parsing`'s own parser produces: every
  byte belongs to exactly one token, unchanged parts print byte for byte,
  new syntax copies the style of its neighbours, and every result is parsed
  again and checked before it is written. This is the `toml_edit` model that
  `cargo add` and `uv add` use, not cabal-add's position splicing or
  `cabal-fmt`'s reprinting. The API is specified in `latti-parsing/EXACT.md`
  and implemented there (2026-10-09). Rebuilt 2026-10-12: the grammar builds
  that tree directly, and trivia (whitespace, newlines, comments, the
  byte-order mark) are tokens in the tree, children of the node that spans
  them, as in rowan, rather than bytes attached to the neighbouring token;
  the tree stays typed, and `readFields` is a projection of it. An item also
  holds its indentation and the rest of its last line, so that it can be
  edited on its own.
  That layer covers the fields format only: a field is a name and a list of
  lines, names repeat freely and carry no meaning. Exact printing of a
  `GenericPackageDescription`, which `add` and `remove` need, is a separate
  step built on top of it.

- **Logging is contravariant; errors are values; a child process's streams
  are a value of their own (2026-10-14).** Code that has something to say
  takes a logger and emits a message; it never decides whether, where or
  how the message is shown. The logger is `co-log-core`'s `LogAction IO
  Message`, passed as an argument, and the sink is built once from the
  command line: it filters by severity and formats. The severities are
  `co-log-core`'s four, Debug, Info, Warning and Error. `-q`/`--quiet`
  shows Warning and Error, the default shows Info and up, `-v`/`--verbose`
  shows Debug and up. `-vv` also makes the tools Lattice runs verbose
  (`ghc -v`, `Setup -v3`) and `-q` makes them quiet (`ghc -v0`, which keeps
  their warnings); that tool chattiness is a plain configuration value and
  is never read off the logger. Messages go to
  stderr, one per line, unwrapped, with no timestamps, call stacks or
  output markers; colour and progress are the terminal sink's business, as
  above. An error is a plain exception that carries neither logger nor
  formatting: thrown where it happens, rendered once at the top, through
  the same sink, at Error. The streams of a child process are a separate
  value (`Stdio`), passed beside the logger and consumed by one spawn
  site. A process started during a build never inherits stdin, and its
  stdout and stderr go to one sink, so the log keeps the order the process
  wrote in; only `latti run` inherits the terminal. A build log is the
  logger fanned out to a file plus that file as the process sink. Holding
  a package's output in memory to show it only on failure is a further
  sink and changes nothing upstream. So is `--message-format json`
  (2026-10-14): one JSON object per line on stdout, where machine-readable
  output belongs; a plain message is `{"type": "message", "severity",
  "text"}`, and Lattice's own events, the plan and what happened to the
  lock, are objects with their fields, which the terminal renders as the
  lines cabal printed. Reason: cabal's `Verbosity` makes the producer decide
  threshold, format and destination at once, writes notices to stdout,
  stores the verbosity inside its exceptions, and shares its handles
  between messages and child output. The prototype inherited all of that
  (§17), and every rule in this bullet was blocked by it.
**Proposed (not yet reviewed as a whole).** `bench`, `check` (typecheck only, `-fno-code`),
`clean` (workspace environment only, never the store), `doc` (`--open`),
`new` and `init` (minimal templates), `add` and `remove` (edit
`build-depends` preserving formatting, through the editing layer above),
`update`, `lock` (implemented in `latti/`, 2026-10-10: plan and write
`latti.lock`, build nothing), `upgrade`, `tree`, `why`, `plan` (decided
2026-10-14, above),
`sdist`, `tool run` (the `uvx` analogue),
`--watch` on `build` and `test`, `--offline`, `--locked`,
shell completions. Cargo-like output: one line per
package, errors rendered once. `repl` and editor integration are proposed
below (2026-10-21).

**Proposed (2026-10-14): the rest of `latti run`.**

- *Arguments as uv, not cargo.* `latti run [OPTIONS] COMMAND [ARGS...]`:
  the first positional argument ends latti's options; `--` is accepted, not
  required. The command is arbitrary, so `latti run ghci -XOverloadedStrings`
  must work as typed.
- *Resolution, in order.* A command with a path separator runs as that
  path. Otherwise a target pattern naming an executable (§8): `foo` for
  any workspace executable so named, or `pkg:exe:foo`, or `pkg:test:foo`
  (a test suite run directly, to pass it filter arguments). Then
  executables of `dependencies:` and `--with` packages, then the PATH,
  with `.exe` appended on Windows (§14). Two workspace executables of one
  name are an error listing the qualified patterns. `latti run Foo.hs` is
  not special: it fails with the hint `latti run runghc Foo.hs`.
- *Variables.* `PATH` with the environment's `bin/` first;
  `GHC_ENVIRONMENT` pointing at the environment file (not
  `GHC_PACKAGE_PATH`, which breaks a cabal run inside the command);
  `<pkg>_datadir` for each workspace package, pointing at its source
  directory so that data files are read live, as `cabal run` does; on
  Windows, the closure's `extra-lib-dirs` on `PATH`, as cargo does.
  latti's own compiler invocations pass `-package-env -`, so a nested
  `latti run` ignores the outer environment.
- *Process.* Spawn and wait on every platform, as uv does, rather than
  replace the process, as cargo does on Unix. Windows has no `exec`, and
  latti must stay alive to hold a lease on the environment against
  collection by age (§9). Ctrl-C is left to the child (`delegate_ctlc` in
  `System.Process`, no `unix` dependency). Once the child runs, latti
  exits with its status, or 128+N if signal N killed it; failures before
  the spawn use latti's own codes.
- *Output.* stdout belongs to the command. Build progress goes to stderr,
  and nothing is printed when nothing is built (uv, not cargo's `Running`
  line).
- *No command.* Run the only executable of the package in the current
  directory, else of the workspace; otherwise list the executables on
  stderr and exit non-zero. No `default-run`: Lattice adds no manifest
  fields (§15).
- *Lock.* `run` locks when needed, as `build` does, and takes `--locked`,
  `--offline` and the profile flags. `--with` packages are resolved with
  the lock held fixed, so the project's own `text` is the one used, and are
  never written to the lock. Outside a project `latti run` is an error
  pointing at `latti tool run`, scoped when that is.
- *`run ghci` is not `repl`.* `latti run ghci` is ghci over built
  packages, uv's "python with the project installed". Loading workspace
  source with each component's flags is `latti repl`'s job.
- §12's open question (dev profile at `-O0`) is most visible through
  `latti run`.

**Proposed (2026-10-21): the session, `latti repl` and the editor helper.**
Not implemented. The experiments that closed its open questions are at the
end of this list.

- *One query, the session.* A session is a set of home units, one unit
  file of GHC arguments per home unit, and the package-db stack, computed
  by one module (`Latti.Session`) from the plan. `latti repl` and the
  editor helper are its two consumers, so the editor and the repl cannot
  disagree about flags.
- *Home units by GHC's closure rule.* No non-home dependency may depend,
  transitively, on a home unit. From the requested components, every unit
  on a dependency path between two home units is a home unit too, a
  dependency from a repository included (a project that overrides `text`
  and depends on `aeson` loads `aeson` from its unpacked source). This is
  cabal's rule (`cabal/doc/internal/multi-repl.md`); the alternative, a
  built `text`, loses live edits in exactly the case where `text` is being
  edited.
- *Build what is not home, and nothing of what is.* Every unit of the
  session's closure that is not home is built; of each home unit, the
  actions its compile depends on (autogen, preprocessing and the build
  tools it needs, C sources to objects) and not its compile. In the action
  graph (§8): the edges the home units' compile edges depend on, less the
  other home units' edges.
- *No promised units.* cabal configures a unit before its dependencies
  are built with `--promised-dependency`, a waiver of `Setup configure`'s
  check against the installed package db. Lattice has no configure step:
  a unit's provider exists before it is built (§8), so a session needs no
  promise.
- *Unit files.* Per home unit: the arguments of the component's compile
  action (§8), less what only a build needs (`--make`, the output
  directories, the way suffixes, `-O`, `-j`, `-v`), plus
  `-working-dir` the package directory, against which GHC resolves the
  relative source and include paths; `-this-package-name`, without which
  a `PackageImports` import of a home unit (`import "latti-parsing"
  Latti.Fields.Parser`) finds nothing; and `-hidden-module` for each of a
  library's `other-modules` and `-reexported-module` for each of its
  `reexported-modules`, so that a dependent home unit sees what an
  installed package would expose. `-this-unit-id` is the planned unit id
  and a `-package-id` names each direct dependency; GHC resolves one
  naming a home unit to that unit. The package-db stack is the non-home
  closure's per-unit dbs (§9), never a home unit's. GHC would pick the
  home unit over a built one of the same id anyway; leaving the db out
  keeps one unit from having two definitions in the session. A project
  unit's id has no source hash, so the home unit and the built unit have
  one id. Unit files are written under the project's cache, named by
  digest, so two calls give the same arguments byte for byte.
- *One way for the whole session.* Every unit must be compiled the same
  way: a unit given `-prof` or `-dynamic` makes the *other* units fail,
  reading `base`'s interfaces of the wrong way ("mismatched interface
  file profile tag"). `-O`, `-threaded`, `-fexternal-interpreter` and the
  extensions may differ per unit. A plan has one profile (§12), so the
  session checks this rather than arranging it.
- *Backpack.* An indefinite unit is a home unit like any other. A home
  unit that instantiates one needs cabal's model in the session: the
  indefinite unit, one definite unit per instantiation (the component
  again, with `-this-component-id` and `-instantiated-with`), and the
  implementing unit, all home; a dependent naming the instantiation as
  `sig[Str=impl:Str]` against the indefinite home unit is refused by GHC.
  That session typechecks with `-fno-code -fwrite-interface`; with object
  code or bytecode GHC 9.12.2 fails (`unknown unit`). So the editor helper
  supports Backpack, and `latti repl` refuses a session with an
  instantiation, naming it.
- *`latti repl [TARGET...]`* builds what the session needs and runs ghci
  with a `-unit @file` per home unit, the first target the active unit.
  GHCi takes the *last* `-unit` as the active one, so latti passes that
  unit last. The prompt sees the active unit's own modules only, not those of the
  home units it depends on, and of the commands `import`, evaluation,
  `:type` and `:reload` work while `:load` and `:module` are refused
  ("not supported (yet) in multi-mode", GHC 9.12.2): to evaluate in
  another component, start `latti repl` on it. With no target, the
  package in the current directory, its library active. On GHC before 9.4
  it loads one component. It is not `latti run
  ghci`: that is ghci over built packages, the project as its users see
  it, with no component's flags, no access to `other-modules`, and no
  `:reload` of project code. uv needs only `run python` because an
  editable install makes the environment the source; in Haskell a built
  library is a snapshot, which is why cabal (`repl`, `exec ghci`) and
  stack (`ghci`, `exec ghci`) both have two commands. Making `run ghci`
  load source would make ghci a special case of `run`; exposing only the
  flags leaves the build of the session's prerequisites to the user,
  which is cabal's failure mode.
- *The editor helper, `latti ide hie-bios [FILE]`.* A hie-bios `bios`
  program: it reads `HIE_BIOS_ARG`, `HIE_BIOS_OUTPUT` and `HIE_BIOS_DEPS`
  from the environment, so one `hie.yaml` (`cradle: {bios: {shell:
  "latti ide hie-bios"}}`) works under `sh` and `cmd.exe` (§14); without
  them it takes `FILE` and writes to stdout. It writes the session's
  `-unit @file` arguments for every file, so the whole project session is
  set up on the first load, and as dependencies the `.cabal` files,
  `cabal.project` and `latti.lock`. Locking is as in `build` (cargo's
  `metadata` writes `Cargo.lock` too). Files that belong to no component:
  the `Setup.hs` or `SetupHooks.hs` of a Custom or Hooks package gets the
  Setup unit's compile options, interactive; the `Setup.hs` of a Simple
  or Configure package is an error saying Lattice does not use it, since
  there is no `Cabal` in its plan to compile it against (§3); any other
  file gets the `latti run ghci` environment. A no-op plan of this
  repository takes about 0.5 s, and HLS asks once per session, not per
  edit.
- *Experiments (2026-10-21, GHC 9.12.2, HLS 2.14.0.0)*, on this
  repository's `latti-parsing` and `cabal-parsing-description` libraries,
  with unit files made by hand from `latti plan --format json`. GHC typechecks the two
  as home units (16 and 5 modules) with `latti-parsing`'s own db off the
  stack, and a change to `latti-parsing` reaches the dependent whether
  its db is on the stack or not. HLS, given a `bios` program that writes
  the two `-unit @file` pairs for any file, calls it once for files of
  both packages, makes one session with both units in place ("Making new
  HscEnv. In-place unit ids: [...]"), typechecks both in 3.7 s from an
  empty cache, and reports a renamed `latti-parsing` export as an error
  in `cabal-parsing-description` with nothing rebuilt. The way, Backpack
  and GHCi results are in the items above.

## 14. Windows rules

**Decided (2026-09-18).** Windows is tier 1. Rules for Lattice's own code,
plus a Windows CI job from the first commit:

- No symlinks in the store; hard links or copies.
- Short, shallow, hashed store paths (the 260-character limit is real).
- Always pass compiler arguments through response files.
- Spawn processes directly, never through a shell. Append `.exe` on lookup.
- Expect open files to be undeletable and unrenamable; retry on access
  errors (antivirus makes this worse).
- Wrap atomic replace once; use the wrapper everywhere.
- Enable virtual terminal sequences before printing colour.
- Assume a case-insensitive filesystem when mapping module names to paths.
- No dependency on the `unix` package in Lattice itself.
- Worker communication over stdio pipes, not Unix sockets (§10).

## 15. Non-goals

**Decided.**

- `latti install`.
- The `detailed-0.9` test-suite interface.
- Docker and nix integration in the stack sense. Do not fight nix (respect
  an externally provided GHC, support `--offline`); do not embed it.
- Compatibility with `dist-newstyle` or cabal's store layout. Stronger:
  there is no per-project build directory at all (§9).
- A new package manifest format (§2).
- A template marketplace for `latti new`.
- A `Setup.hs` that is not Cabal's `defaultMain` or `defaultMainWithHooks`
  (§3, "The Setup contract"). Allowed on paper, absent from Hackage, and
  not supported by cabal-install in practice either.
- `build-type: Make` (one package on Hackage).
- Scripts, meaning `cabal run script.hs` with a `{- cabal: -}` header block
  (decided 2026-10-13). `latti run runghc Foo.hs` inside a project, with
  `--with pkg` for an ad hoc dependency, covers the use. The prototype's
  support for it, cabal's `fake-package` placeholder and the `-x hs` input
  path in the GHC driver, is removed.
- External HTTP programs (`curl`, `wget`, `powershell`) and the
  `http-transport` setting, and with them proxy authentication beyond
  Basic: NTLM, Kerberos, SPNEGO (decided 2026-10-13, §5). A local
  forwarding proxy covers it.

- Ninja as the build engine (decided 2026-10-14). `latti plan --format
  ninja` (§13) is an export, an oracle for the executor and the way latti
  bootstraps (§17), and that is all. Ninja's rebuilder is modification
  times with `restat`, which gives early cutoff per file, but it has no
  content-addressed store, no action-keyed cache across checkouts and no
  remote cache, which are §9 and §11.

- Build tools bundled as `latti` subcommands, such as `latti hsc2hs`
  (decided 2026-10-15). Go ships `cgo` as `go tool cgo` because the Go
  distribution is its own toolchain; Lattice's toolchain is GHC, provided
  separately (§10). A bundled tool would break the export rule that no
  latti helper appears in a command (§13), so the bootstrap export would
  need latti to build latti (§17). It would also have no version for
  `build-tool-depends` to resolve against, and its identity in action
  digests would change with every latti release (§9). And it would help
  only latti users. If Lattice comes to maintain a replacement for an
  unmaintained tool (`hsc2hs`, `c2hs`, …), the replacement is its own
  package, published with its own version and built into the store on
  first use, like the helpers in §10 (cargo's `bindgen` and `cc` are
  crates for the same reason). Splitting `hsc2hs`'s
  generate-compile-run pipeline into separate actions is an action-graph
  question (§8), independent of who ships the tool. To run a tool by
  hand, `latti run hsc2hs …` puts build tools on the PATH (§13).

**Deferred, not cut.** `foreign-library`; native Hooks (`latti-hooks`,
§3); cross-compilation and non-native backends (the toolchain abstraction
keeps them possible); Backpack implementation; toolchain provisioning;
hpack; a native project file; remote cache and remote execution.

**Deprioritised entirely (decided 2026-09-18).** Publishing to Hackage.
When it does arrive, it is also the place where developers are told about
compatibility problems with Cabal, such as an `other-modules` list that
cabal would reject. Lattice does not warn about Cabal compatibility at build
time. Consequence, accepted: a package authored with Lattice may be
unbuildable by cabal until the author publishes or runs that check, which
matters in teams where some members use cabal.

## 16. Open questions

1. Dev profile at `-O0` for local packages (§12).
2. Snapshot-only resolution first, solver second (§5).
3. ~~Verify Hooks-via-Setup (§3).~~ Verified 2026-10-08 in the prototype;
   recorded in §3 on 2026-10-13.
4. Unit of a compile action: one module, or one module in all ways (§11).
5. Trace database format (§11).
6. Priority of full hackage-security verification (§5).
7. Review of the proposed command surface (§13).
8. **`Cabal-syntax` as the package model.** §7 confines `Cabal-syntax` to
   `cabal-parsing-description`, but the target graph, the solver and the
   lock all need a package-description model: names, versions, ranges,
   dependencies, flags, conditional trees. Two options. (a) `Cabal-syntax`'s
   *types* become Lattice's model and the quarantine is restated as "types
   yes, Cabal logic no". (b) `cabal-parsing-description` converts to
   Lattice's own types at its boundary and nothing above it imports
   `Cabal-syntax`. Fact bearing on it: `pubgrub-hs` already uses
   `Cabal-syntax` types throughout (package names, versions, ranges, flags,
   descriptions, conditional trees), so (b) means converting there too, and
   in `latti-hackage`'s store (§7, item 3).
   Must be settled before the target graph is built (`PLAN.md` M1).
9. Per-component Setup mode on a package whose hooks reach across
   components, `cabal-doctest` first (§3, "The Setup contract"; `PLAN.md`
   M4). To settle: whether it works unchanged, and if not, how a package
   that needs per-package Setup mode is recognised.

## 17. The `latti/` prototype

**Decided (2026-10-07).** The repository holds a prototype `latti`, built
from cabal-install's `ProjectPlanning` and `ProjectBuilding` with the rest of
cabal-install cut away. It is a temporary exception to this document, not a
change to it. It knowingly departs from §1 and §7 (it carries and runs
`Cabal`'s build code, and carries `cabal-install-solver`'s types, see
below), §9 (every
unit builds into the per-project `dist-latti/`; there is no store, see
2026-10-15 below) and §10 (it builds through the `Setup` interface, so
`ghc --make` runs per component). The decisions above stand. The prototype is a
base to replace piece by piece as the milestones in `PLAN.md` land.

Where the prototype follows this document: it reads the §4 subset of
`cabal.project` and rejects everything else; local test suites and benchmarks
are always enabled (§6); and every `.cabal` file goes through
`cabal-parsing-description`. `latti/README.md` lists every difference from
cabal-install.

**Decided (2026-10-10).** `latti/` is a ship of Theseus, not a throwaway.
The package is the long-lived home of the `latti` executable; what gets
replaced, plank by plank, is the code it inherited (the `Distribution.*`
modules), by Lattice's own (`Latti.*`). New pieces go into `latti/` as
`Latti.*` modules rather than into new packages, unless a piece has a
reason of its own to stand apart (as `latti-parsing` does, being a boot
package candidate). The first such piece is the lock (`Latti.Lock`, §5).
"Prototype" below means the inherited code still running, not the package.

**Decided (2026-10-08).** The prototype is no longer kept diffable against
cabal-install. Its planner was reorganised (2026-10-08) so that each planning
phase (solver output, project configuration, component dependencies,
identity and linking, instantiation, the per-invocation targets) attaches
its own data to the build graph when it becomes available, instead of
filling one large record through knot-tying and later rewrites;
`latti/README.md` describes the layers. Module names may still follow
cabal-install, but no effort is spent on keeping `diff` against upstream
small. Reason: the prototype is replaced piece by piece, and the staged
shape is the one the target graph of §8 needs.

**Decided (2026-10-08).** The prototype drops `repl` support entirely: the
repl targets, the in-memory build style, the multi-repl pruning and the
promised-dependency flags that exist only for it. `repl` stays proposed in
§13 and will be built on the new layers, not on this code.

**Decided (2026-10-09).** The prototype no longer depends on the `Cabal`
and `cabal-install-solver` packages. The modules it runs from them are
source in `latti/` (of `cabal-install-solver`, since 2026-10-21, only the
types the plan is made of: PubGrub replaced the modular solver, which was
deleted after a second comparison, `PLAN.md`), under their original names, cut down the same way the
cabal-install modules were: no other compilers, no `defaultMain`, no
package checker, no haddock, bench or sdist (`latti/README.md` lists what
was removed). The solver came along because it links `Cabal` itself and
its types have to agree with the builder's. The prototype's only dependency
from the Cabal family is `Cabal-syntax`. The departure from §1 and §7 is
therefore that the prototype *contains and runs* Cabal's build code, not
that it links the package. Reason: the whole build path is now in one place
and can be replaced function by function as the milestones land, instead
of behind a package boundary.

**Decided (2026-10-12).** The prototype's plan is pure. The elaborated plan
and its nodes hold what to build for one compiler and platform and nothing
about the machine: no program paths, no store or build directory, no
package db; the unit hash is a function of the node alone. The build
environment (configured programs, store, install-dir templates, package
dbs, scratch directory) is a separate value, built every run and never
cached, locked or serialised; it holds only what the machine provides. The
project's build directory is neither plan nor environment: it is project
configuration (the root and `--builddir`), and it is consumed in one place,
when the concrete plan is made (2026-10-13). A concrete plan, the pure plan
with each unit's directories and paths attached, is made once after
pruning and is what the dry run, the build and `plan.json` consume; the
builder reads the concrete plan and the environment and nothing else. This
is cargo's `Unit`/`CompilationFiles` split and the static target graph of
§8; it is what the per-module build graph will take as input.
`latti/README.md`, "The plan node", has the details.

**Decided (2026-10-14).** The prototype's logging is rebuilt as §13
says, not bridged: `Distribution.Verbosity` is deleted, `Latti.Logger` and
`Latti.Process` replace it, and every inherited function that took a
`Verbosity` takes a logger, a `Stdio`, or the tool verbosity level,
whichever it actually used. `PLAN.md` ("Before M0: logging") has the
steps. Reason: the record threaded through 405 signatures was the one
piece of inherited code that every new `Latti.*` module had to take on, and
the first piece whose replacement touches nothing in the design of §8 to
§11.

**Decided (2026-10-13).** The prototype's in-library build has no
configure step (§8). A unit's `LocalBuildInfo` is projected from its plan
node and the build environment by `Latti.Provider`, and the installed
package index it is built against holds the registration records of the
units in its dependency closure, computed from their nodes, or read off
the node for a pre-existing unit. Nothing is read from a package db at
build time, nothing is persisted between runs, and the only build-time
inputs are the unit's programs, found on its search path. `Configure`
packages therefore go through a Setup executable, as §3 decides and as
Custom and Hooks already did; the prototype had run them in-library, per
component, configuring the script into the main library only. What
`pkg-config` says about the plan's `pkgconfig-depends` is asked once, when
the build environment is made, and is part of it. The inherited configure
pipeline (`computePackageInfo`, `configureFinal`, the hooks runners, the
persisted build config) and `Distribution.Simple.ConfigureScript` were
deleted.

**Decided (2026-10-13, later the same day).** §3 was revised: Configure is
native, a configure action in front of a Simple build. The prototype is to
follow, as a separate step: the three planner changes that sent Configure
packages to Setup mode (the setup-script style, the per-package unit, the
implicit Cabal setup dependency) are undone, and the configure-script
action returns, as an action whose `.buildinfo` output is merged after the
projection of `Latti.Provider`, which stays pure; only the register action
of a Configure unit takes the artifact as a second input. Done the same
day: Configure units build in-library again, through Cabal's
`runConfigureScript`, with the `.buildinfo` read through
`cabal-parsing-description` and merged after the projection. One
departure remains: the units of the main library and of each executable
each run the script in their own build directory, as cabal-install does,
rather than once per package. Hooks packages
keep going through a Setup executable until `latti-hooks` exists. With
`custom-setup` required (§3), the implicit setup-dependency machinery goes
too: the implicit setup style, the synthesised default dependencies with
their legacy package list, the solver pass that adds them and the global
Cabal minimum and maximum constraints for Setup scripts, replaced by a
check that rejects a Custom or Hooks package without the stanza. One
addition is different in kind and stays, in a different form. A Hooks
package has no `Setup.hs`; the driver generates one, which imports
`Distribution.Simple` from `Cabal`. The package's `setup-depends` names
`Cabal-hooks`, which brings `Cabal` into the closure only transitively,
and the Setup compile exposes the direct setup dependencies alone, so the
import fails. cabal-install's answer is to prepend `Cabal` to every Hooks
package's `setup-depends` in the solver's input. That is not a guess about
the author's Setup script, which §3 forbids, but a dependency of code
Lattice generated; so it is kept, but moved out of the solver: the driver
takes the `Cabal` unit already present in the setup closure (the planner
walks that closure to find its version) and adds it to the compile's
package flags. No `Cabal` in the closure means `Cabal-hooks` is missing
from `setup-depends`, and the error says so. `latti-hooks` will be added
the same way, as a GHC-side helper from the store (§10), never as an
entry in the package's `setup-depends`. Done the same day: the
machinery is deleted, `checkCustomSetup` rejects a plan that uses a Custom
or Hooks package without the stanza, whether solved or read from the
lock, and the builder adds the closure's `Cabal` to a Hooks Setup
compile. With Configure in-library, only Custom and Hooks packages have a
Setup executable, so the shared cache of generic Setup executables went
too.

**Noted (2026-10-13).** The prototype builds a Custom package as one
per-package unit, as cabal-install does. Per-component Setup mode (§3) is
M4 work in `PLAN.md`, not a prototype change.

**Decided (2026-10-10).** The prototype keeps the Hackage index and
downloaded tarballs in its own package cache, `packages/` under its cache
root, and no longer shares cabal-install's (`$CABAL_DIR/packages` or its
XDG equivalent). Reason: the two
tools write the index cache (`01-index.cache`) in different formats, so
whenever both ran each rewrote the other's, warning on every switch. The
cost is one download of the index for latti alone.

**Decided (2026-10-14).** The prototype's builder is defunctionalised
into the action graph of §8, top down, and its export as Ninja (§13) is
how latti comes to build itself. The steps are in `PLAN.md` ("Before M0:
the action graph and self-hosting"). Facts the decision rests on: the
`latti` executable's Hackage closure under the current plan is 21
packages, all `Simple` but `network`, which is `Configure` and uses
`hsc2hs`; no Custom or Hooks package; no alex, happy or pkg-config. So
the bootstrap needs the configure action and hsc2hs preprocessing from
the first export, and never a Setup executable or the `Cabal` library;
the M4 check of the configure action on `network` moves forward with it.
What changes in the prototype beyond the IR: each unit registers into
its own package db (§9); the build-tool paths and data directories that
the GHC invocation carried as environment overrides go, since the
closure runs no build tool from Template Haskell and a committed export
can name no helper; the inplace and the install style both build into
their final directories, so there is no copy phase; `ghc --make` per
component stays until M0, as one node with every interface and object
as its outputs. `mise run bootstrap` becomes `ninja` on the committed
export for the host's OS and GHC version, and CI checks the fixpoint:
the export the bootstrapped latti produces must equal the committed one,
which proves the export fresh and the exporter deterministic, as the §9
digests need. That check is a Ninja validation on the link edge of
`latti`, which is what validations are for. *Implemented (2026-10-15,
`PLAN.md` step 8)* as a script instead, `bootstrap/check.sh`: the
export names its own directory in its header and its `include` line, so
the check copies the committed directory aside, has the bootstrapped
latti write the export over it from the committed `latti.lock`, and
compares the two; a validation inside the build file could not compare
a directory with itself. The committed export is the Linux one; the
Windows one has to be made on Windows.

**Decided (2026-10-15).** One build style, and no store in the prototype.
The two styles inherited from cabal-install, the store build (unpack
under scratch, build, copy an image, rename it into the store, register
into the store's db) and the inplace build (build in the project's
directory, register in place), become one: every unit, workspace package
or dependency, has a directory under the project's build directory,
builds in a `dist` inside it, and registers a record pointing at that
directory. A dependency's tarball is unpacked under the build directory
and built there as a checkout is. Gone with the distinction: the
unit-level store, its incoming directory, locks and `cabal-hash.txt`,
the copy phase and the image, the `Installed` improvement of the plan,
the `-inplace` unit ids and the `BuildStyle` field. Every unit id is the
hash of the same inputs as before; a workspace package has no source
hash, so its id is stable across edits, as `-inplace` was, and distinct
per configuration, as `-inplace` was not. Reasons: the distinction hid a
second build path, a second record shape and a second notion of being up
to date, and the store it served is not the §9 store, which is
action-keyed; a stand-in needs a completion protocol worth designing
once, with the real one. This is cargo's model for the interim: sources
cached globally (`packages/`), builds per project. The cost is a cold
build of every dependency per checkout; §9's global store stays the
destination, caching matters for usability and is to be designed well,
not here, and the cost measured on the self-host build is input to it.

The result of building a unit is the same whether its sources came from a
source distribution or from a checkout. A checkout may hold files the
distribution would not (a header beside a source, a data file not
listed), and cabal-install guards against them by building an sdist for
`cabal install`; latti guards in the record instead, so a checkout need
not be packed to be built. What a dependent sees of a unit is what an
installed package exposes and nothing more: the interfaces and libraries
in the unit's build directory, the `install-includes` headers copied into
the unit's `include/`, and the `data-files` copied by their globs into
the unit's `data/`, which `Paths_<pkg>` names. Nothing in a record points
into a source tree. The copies are actions with declared outputs (§8).

Records are relocatable: every path is `${pkgroot}`-relative, the unit's
db being inside the unit's directory, which the Ninja export needs, since
a committed export holds no absolute path. The pragmatic exclusions:
dynamic ways carry absolute rpaths (`$ORIGIN` only where Cabal supports
it), and `Paths_<pkg>` bakes absolute directories, overridden by
`<pkg>_datadir` in the environments latti makes. The index a unit is
compiled against holds the records with their paths resolved.
Setup-mode units keep their Setup phases, copy included, and the record
their Setup writes; they are M4's.

**Decided (2026-10-15).** A unit's directory is named by its unit id, and
every unit's directory is a sibling of the others:
`dist-latti/build/<unit>/`, where `<unit>` is the unit id with each hash
in it cut to 16 hex digits, as cargo names `deps/<crate>-<hash>`. Inside
it, `build/` holds what the compiler writes, `bin/` the executables, test
suites and benchmarks, beside `package.db/`, `include/`, `data/` and the
file monitors' `cache/`. So the executable `latti` is at
`dist-latti/build/latti-0.1.0.0-e-latti-1b0f6579f62fe782/bin/latti`, not
`dist-latti/build/x86_64-linux/ghc-9.12.2/latti-0.1.0.0/x/latti/build/latti/latti`
as cabal-install's layout had it. Reasons: the inherited layout nested
the directories of a package's other components inside its library's,
so a unit's directory, the `${pkgroot}` of its record, was not
self-contained and two units' outputs were not disjoint, which the Ninja
export needs. Its layers (platform, compiler, package, component kind,
optimisation, Backpack instance) are all inputs to the unit id's hash,
while other inputs (flags, options, dependencies) were in no layer, so
two configurations of a component shared one directory and rebuilt over
each other; named by the unit id, they coexist, as §9 wants of every
input ("inputs to the digest, not directory layers"). The hash is cut
because a unit's directory prefixes every object path inside it and
Windows limits paths to 260 characters (§14), the reason cabal-install
shortens its store's unit ids on Windows; the record keeps the full unit
id. An executable is linked into `bin/`, which is the unit's install
`bindir`, and not into Cabal's `build/<name>/<name>`, so it is where a
Setup's `copy` installs one (§3) and where a dependent's PATH points for
a build tool; with the executable outside `build/`, the component's
objects need no `<name>-tmp` directory to keep a module directory from
clashing with it (Cabal #9498). A Setup-mode unit's test suite or
benchmark, which `copy` never installs, is run from its Setup's
`build/<name>/<name>`. The cost is that a configuration no longer used
keeps its directory until `dist-latti` is removed; §9's collection by
age is the answer in the store. Whether to copy the project's executables
somewhere shorter, as cargo copies them up to `target/debug/`, is left
open.

**Noted (2026-10-15).** Per-unit package dbs (§9) are in the prototype
(`PLAN.md`, step 5). A store unit's db is `package.db` inside its store
directory, written into the incoming entry before the rename that
publishes the entry, so the store commit publishes files and registration
together and the store has no shared db; an inplace unit's is `package.db`
inside its build directory, in place of `dist-latti/packagedb`. The
register phase writes `<unit>.conf` and runs `ghc-pkg recache`, never
`ghc-pkg register`, which would check the record's dependencies against
the one db. A unit's compile stack is the compiler's global db, the
project's extra dbs, and the db of every unit in its dependency closure
that registers a library, through the response file; its own db is not on
it, since GHC refuses a db that does not exist and the register phase
comes last. The lock that serialised registrations is gone, and so is the
creation of dbs ahead of the build; `latti run`'s environment file lists
the same dbs for the plan it built. Two inherited pieces went as dead
code rather than as decisions: the inplace registration of a per-package
build's libraries into an internal `package.conf.inplace`, and the
package's own build tools on the build's path, because an in-library unit
is one component, or a package too old (`cabal-version` before 1.8) for
its executables to depend on its library or its build tools. The GHC
invocation's environment overrides went as decided above (2026-10-14),
and the per-unit program lookup stays in the interpreter, without them.
An inplace unit's registration monitor is keyed by its db and watches
it, so a db that is gone, or a build directory from before this change,
registers again;
a store written before this change has no per-unit dbs and must be
removed, since the prototype does not version its store.

**Noted (2026-10-13).** The prototype still fetches through cabal-install's
transports (`Distribution.Client.HttpUtils`): `curl`, `wget` or
`powershell` found on `PATH`, then plain HTTP. That departs from §5's
in-process HTTP decision; replacing it is a plank like any other.

## References

- *Build Systems à la Carte* (ICFP 2018) and *Build Systems à la Carte:
  Theory and Practice* (JFP 2020); reference implementation
  `snowleopard/build`. Sibling checkout `../build-systems-a-la-carte`.
- Buck2 documentation on target graph, analysis, action graph and dynamic
  outputs.
- MercuryTechnologies/ghc-persistent-worker.
- GHC MR !11994 (module dependency graph as JSON) as an out-of-tree frontend
  plugin. Sibling checkout `../ghc-make-deps`; experiments in `../ghc-deps`.
- Well-Typed, *An introduction to Cabal Hooks for package authors* (2025);
  Haskell Foundation tech proposal 060, *Replacing the Cabal Custom build
  type*.
- *Command Line Interface Guidelines*, <https://clig.dev> (§13).
- Jeff Dickey, *12 Factor CLI Apps* (2018),
  <https://jdxcode.medium.com/12-factor-cli-apps-dd3c227a0e46> (§13).
- uv (cache and `uv run` semantics), cargo (lock file, dev-dependencies,
  resolver v2 lesson), Go (build cache and trimming), pnpm (content-
  addressed store with hard links).
