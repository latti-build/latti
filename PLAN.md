# Lattice implementation plan

What has to be built, in what order, and what already exists. `DESIGN.md`
says what Lattice is; this file says how we get there. Milestones are
ordered by what each one proves, not by the final layering of the code.
Dated 2026-09-18; update as milestones land or the order changes.

## 1. Inventory

Existing pieces, all sibling checkouts of this repository unless noted.

| piece | where | state | gap for Lattice |
|---|---|---|---|
| `.cabal` → `GenericPackageDescription` | this repository | done; identical to Cabal on all 199,633 Hackage files | none |
| exact printing and editing of the fields format | `latti-parsing` (`EXACT.md`, 2026-10-09; rebuilt 2026-10-12 with the parser building the lossless tree directly, trivia as tokens, `readFields` a projection; cursors and XPath-style paths added 2026-10-12, §15) | done; byte-for-byte round trip, edit laws, cursor laws and style checks on every Hackage file | the package-description layer on top (`latti add`, `latti remove`), which knows each field's value syntax |
| PubGrub solver | `../pubgrub-hs` | split into `pubgrub` (the solver over any domain) and `pubgrub-cabal` (the cabal domain); solves real Hackage packages; automatic flags searched on request; constraint seeds and the conflict set of a failure; `build-tool-depends` and `setup-depends` carried for a namespace solve of their own with a preference (all as of 2026-10-19); less memory than cabal on every measured problem | no public sublibraries; one source, not an ordered list; host platform only; being integrated into `latti/` (§3, "the solver in `latti/`") |
| Hackage index reader | inside `pubgrub-hs`; its derived index copied into `latti-hackage` (2026-10-21) | reads the cached `01-index.tar`; every release parsed once into a CBOR derived index. In latti, `latti update` extends the store with every revision and the solver reads releases from it; `pubgrub-hs` keeps its own copy until latti is published | latti's other index access is still the inherited `IndexUtils`, which reads through `hackage-security`; should become its own package over `haskell-tuf` |
| TUF client | `../haskell-tuf` | four packages (`tuf-core`, `tuf-repository`, `tuf-client`, `tuf-hackage`), 251 tests, one scenario per attack in the specification | never run against real Hackage; interoperability with python-tuf metadata untested |
| module graph | `../ghc-make-deps` | GHC frontend plugin emitting the graph as Makefile and JSON (out-of-tree GHC MR !11994); pinned to `ghc ^>= 9.12`; as a frontend it finds no home module by name until it sets `ghcMode = MkDepend` itself (found and checked 2026-10-26, `DESIGN.md` §10) | bundled in `latti` and the discovery edge on a dynamic GHC 9.12 (2026-10-26, "Before M0: the dependency plugin" below); left: `MIN_VERSION_ghc` for more versions, a static build, the JSON read at M0 |
| build-system primitives | `../build-systems-a-la-carte` | the `build` reference library; an experimental framework with Shake-like and Buck2-like systems and a cross-process orchestrator | nothing production-shaped |
| persistent worker | not checked out; MercuryTechnologies/ghc-persistent-worker | frontend plugin serving compile requests over stdin/stdout, plus a Unix-socket orchestrator and client we will not use | a client for the plugin protocol and a pool |
| `Setup` driving | `../build-env` | reference for computing, fetching and building a plan into a package database through `Setup` | our own driver for Setup mode |
| prototype `latti` | `latti/` in this repository (2026-10-07) | `build`, `test`, `update` on cabal-install's planner and builder; builds itself and runs its tests | runs Cabal's build code, carried as source (`DESIGN.md` §17); per-component `Setup` builds, not per-module; `latti.lock` written when planning solves, and planned from without solving (2026-10-10); the plan is pure and a concrete plan adds the build environment after pruning (2026-10-12); the unit record and the component actions are data (`Latti.Analysis`, `Latti.Action`, steps 2 and 3 of "Before M0" below, 2026-10-15), interpreted by `UnpackedPackage` and `Latti.Execute`; each unit registers into a package db of its own (step 5, 2026-10-15); step 6 makes one build style under the project's build directory with no store; the Ninja export and the bootstrap from it are to come |

## 2. Pieces to build

Numbered for reference; the order here is not the build order (see §3).

1. **Build engine.** The à la carte core (`DESIGN.md` §11): typed keys,
   monadic tasks bounded per unit, suspending parallel scheduler,
   constructive-trace rebuilder, content-addressed output store,
   multi-output actions, self-tracking, persistent traces, cancellation and
   error propagation. Inputs discovered after an action runs (Template
   Haskell's dependent files, from the `.hi` usages) and the two-step
   lookup they need in the store (`DESIGN.md` §11, 2026-10-21).
2. **Toolchain layer.** GHC discovery and fingerprinting via `ghc --info`;
   one-shot compile and link invocations through response files; package
   database writing; the mechanism that builds a GHC-side helper against
   the project GHC into the store (the plugin and the worker are the first
   two). Designed for more than one compiler, implemented for GHC
   (`DESIGN.md` §10).
3. **Module graph driver.** Build the bundled dependency plugin against
   the project GHC (`DESIGN.md` §10), invoke it for one unit, parse its
   JSON, emit compile actions; `ghc -M` for a GHC outside its range. This
   is the one dynamic output (`DESIGN.md` §8).
4. **Worker pool.** Client for the worker plugin's stdin/stdout protocol,
   pool sizing, one worker pool per toolchain, one-shot fallback.
5. **Package sources.** Local paths; git; tarball URLs; the Hackage index
   over `haskell-tuf`; later Stackage snapshots in their native form.
   Tarball fetching and hashing. The ordered source list with shadowing
   (`DESIGN.md` §5).
6. **Solver integration.** `pubgrub-hs` from proof of concept to solver:
   flags as decision variables, `build-tool-depends` and `setup-depends`,
   sublibraries, ordered sources, and one resolution for every declared
   platform with buildability on each as a constraint (`DESIGN.md` §5,
   2026-10-10). Output is the resolved plan, from which piece 7 configures
   the target graph. Lock file read and write, the lock being the plan's
   committed subset; `--locked`.
7. **Project and target graph.** Read `packages:` and `with-compiler:`;
   parse entry schemes; resolve conditionals into configured units; compute
   edges; target patterns.
8. **Setup mode, the configure action, `latti-hooks`.** Setup mode, for
   Custom: compile `Setup.hs` against Cabal from the store; drive
   configure, build, copy, register with our component and unit ids, one
   component at a time when that Cabal is 2.0 or newer (`DESIGN.md` §3,
   "The Setup contract"); read outputs only from `copy` and `register`. The
   configure action, for Configure: run the script with the closure's
   include and library directories, merge `.buildinfo` (`DESIGN.md` §3).
   `latti-hooks` and its protocol, for Hooks, when a Hooks package appears
   in a real plan.
9. **Environment and `latti run`.** Environments as store outputs named
   by their contents (`DESIGN.md` §9, 2026-10-14): a package database
   pointing into the store, a GHC environment file exposing the workspace
   libraries, the direct dependencies of every workspace component,
   `dependencies:` and `--with` packages, hard-linked binaries.
   One per invocation shape (an executable's closure, the whole
   workspace, plus `--with`). Command resolution, PATH and variable
   assembly, spawn with a lease, exit status (`DESIGN.md` §13).
10. **CLI.** `build`, `test`, `run`, `tree`, `why`, `plan` with
    `--format json` and `--format ninja` (`DESIGN.md` §13, 2026-10-14);
    output rendering; `--message-format json`.
11. **Repository layout and CI.** Several packages in this repository (the
    engine, the toolchain layer, sources, the CLI; the solver stays in its
    own repository until its interface settles). Windows CI from the first
    commit that has code.

## 3. Milestones

Each milestone names what it proves and when it is done.

### M0. Engine spike

**Proves** the primitives on real GHC output: dynamic output, early cutoff,
the content-addressed store, persistence of traces.

**Scope.** Compile a multi-module Haskell program with no package
dependencies beyond GHC's boot libraries, per module, through the engine.
The module graph comes from the plugin (piece 3, minimal); compiles are
one-shot `ghc -c` through response files (piece 2, minimal); outputs land in
a global store (piece 1). No `.cabal` reading, no linking beyond one
executable, no worker.

**Shape.** The engine is `latti-engine`, built before M0 against the
prototype's action graph ("Before M0: the executor", below), in
`Build.System.cloudShake`'s shape: a `Key` GADT indexed by value type;
`Task` in the paper's form over `Monad`, here a lookup in the graph with
one monadic fetch for the discovery edge; a `Store` interface; a
suspending scheduler on threads and STM; constructive traces that survive
the process. M0 adds the content-addressed file area behind the `Store`
interface, with values that are digests, bytes in the store and
materialisation a separate cheap step, and splits the compile node per
module.

**Questions it must answer.**

- How a file-valued key behaves: fetch returns a digest; the store holds
  the bytes; materialisation is separate.
- Whether the ABI hash in a `.hi` file gives early cutoff in practice:
  change a comment and nothing downstream runs; change a type and exactly
  the importers run.
- What multi-output looks like when GHC writes `.hi` and `.o` together, and
  whether "one module in all ways" is one action or several (`DESIGN.md`
  §16, item 11).
- What the trace database must store and how fast it must be, before
  choosing WiredTiger, SQLite or a plain log. Start with an in-memory map
  serialised on exit; decide after measuring (`DESIGN.md` §16, item 12).
- Whether the module graph fits as one key whose value is the graph, or
  needs special treatment.
- How cancellation and error reporting flow through suspension.

**Done when** the spike builds `latti-parsing` module by module, twice from
two clones sharing one store, and the second build compiles nothing. Both
runs on Linux and Windows.

### M1. One local package

**Proves** the target graph and the native build of a `Simple` package.

**Scope.** A project with one `.cabal` package whose dependencies are all
GHC boot libraries. Configured units from the description with conditionals
resolved (piece 7); library compiled and its package database entry written
into the environment (pieces 2, 9); executable linked; test suite built and
run (`DESIGN.md` §6). `latti build`, `latti test`, `latti run EXE`,
building only the executable's closure into its own environment in the
store, and `latti run ghci` against the workspace library and the boot
libraries (`DESIGN.md` §9, §13).

**Done when** `latti-parsing` builds and its golden suite passes under
`latti`, with no `cabal` involved.

### M2. Dependencies from a snapshot

**Proves** package sources, the store for dependencies, the environment,
and `latti run` as `uv run`, without a solver.

**Scope.** `packages:` with paths and `hackage:NAME`; the Hackage index as a
source; a snapshot as the resolution (the degenerate case of `DESIGN.md`
§5); tarball fetch and hash; store packages built with the same engine;
`latti run ghci` seeing the environment, with `dependencies:` and `--with`
packages exposed and their executables on the PATH; the lease that keeps
an environment from collection while a command runs; the Windows library
path. Setup mode is not yet needed if
the chosen test project avoids Custom dependencies.

**Done when** `cabal-parsing-description` builds under `latti` against a
snapshot, with `Cabal-syntax` coming from a source rather than a sibling
checkout.

### Before M0: the lock in `latti/` (2026-10-10)

Brought forward from M3, since the lock's contents are decided (`DESIGN.md`
§5) and the planner in `latti/` already has every pin. Two steps:

1. **Format** (done 2026-10-10). `Latti.Lock`: types, canonical rendering,
   a strict reader, and the `lock` test suite.
2. **Wiring** (done 2026-10-10). Without a lock, planning solves and writes
   `latti.lock` (`Latti.Locking`), declaring only the host platform, since
   the inherited solver resolves for one. With a lock, planning does not
   solve: `Latti.LockedPlan` builds the solver's plan from the lock, and
   the tarball hashes come from it, and each tarball is checked against
   its hash before unpacking. A lock that does not fit the project is
   solved around (`resolveAroundLock`), holding every locked package the
   solver does not have to release. `latti lock`, `--locked`, and lock
   steps in `latti-projects`.

M3 then replaces the solver and widens the declared platforms; the format,
and planning from a lock, stay.

### Before M0: logging in `latti/` (2026-10-14)

Decided in `DESIGN.md` §13 and §17: contravariant logging on `co-log-core`,
errors as plain exceptions rendered once, and a child process's streams as
a value of their own. Each step is one commit that builds and passes
`cabal test all` and `latti-projects`; the output captured before the
first step, at every verbosity, is the regression check.

1. **Decisions and plan** (done 2026-10-14). This section and the §13 and
   §17 entries.
2. **`Latti.Logger` and `Latti.Process`** (done 2026-10-14). The logger, its sinks and the
   `log*` helpers; `Stdio`, `runProcess`, `captureProcess` and
   `withBuildLog`; `co-log-core` as a dependency. `Main` reads `-q`, `-v`
   and `-vv`.
3. **Replace `Distribution.Verbosity`** (done 2026-10-14, with 4 to 6 as one commit). Delete it; every `Verbosity`
   becomes a `Logger`; `notice`, `info`, `debug` and `warn` become the
   `log*` helpers; the formatting flags and the metadata code go.
   `VerbosityLevel` survives only as the tool-chattiness value in the
   setup flags, which removes `verbosityHack` and the `SetupCompat`
   scrubbing.
4. **Errors** (done 2026-10-14). No `VerboseException`; `dieWithException` and `die'` lose
   their logger; `annotateIO`, `exceptionWithMetadata` and both
   `dieNoWrap`s go; `Main`'s handler renders through the logger.
5. **The sites that read the level** (done 2026-10-14). `lessVerbose` becomes a local
   `cfilter`; `>= Verbose` tests become an explicit flag or two messages at
   two severities; `silent` becomes the null logger; tool-flag sites read
   the level from the configure flags; `LogProgress` and the solver fold
   write to the logger.
6. **`Stdio`** (done 2026-10-14). `VerbosityHandles` becomes `Stdio` where it is already
   explicit; the `rawSystem*` family and `compatWithCreateProcess` collapse
   into `runProcess` and `captureProcess`; `withLogging` becomes
   `withBuildLog`; build-time spawns are detached from stdin.
7. **The `*Verbose` helpers** (done 2026-10-14). `createDirectoryIfMissingVerbose`,
   `createDirectoryVerbose` and `copyFileVerbose` are gone in favour of
   `System.Directory`'s; the install helpers keep their logger. The
   parameters that the refactor left dead, about fifty, are removed with
   their callers, except in clauses and callbacks whose type is fixed.
8. **Compare with the captured output** (done 2026-10-14: forty runs, the
   same exit codes, and at the default level the same messages, on stderr)
   and fix every difference that is not an intended one (stream, wrapping,
   dropped dumps).
9. **Typed events** (done 2026-10-14). `Message` has `Plan` and `Lock`
   events for what `Latti.*` reports, rendered by the terminal as before
   and by `--message-format json` as objects on stdout.

Steps 3 to 6 landed as one commit: the build code reconstructs its
`Verbosity` from the setup flags and the handles, so neither half compiles
without the other.

### Before M0: `latti run` in `latti/` (2026-10-14)

Done 2026-10-14. `Latti.Run` has the parts of `DESIGN.md` §13 that do not
depend on the store: argument handling, what the program is, what to build
for it, the PATH, `GHC_ENVIRONMENT` and data-dir variables, spawning with
`delegate_ctlc`, and the exit status. Steps in `latti-projects` check it.
The environment is a file under `dist-latti/`, named by its digest, over
the dbs of the units the plan built (one per unit since 2026-10-15); M1 and
M2 replace that with environments as store outputs, and add the lease,
`--with` and `dependencies:`.

### Before M0: the action graph and self-hosting in `latti/` (2026-10-14)

Decided in `DESIGN.md` §8, §9, §13, §15 and §17: a unit's actions are
first-order data, `latti plan` exports them as JSON and as Ninja, and
latti bootstraps from the committed export. The write-up *Incremental
computation, build systems, and inspectable graphs* (2026-10-14) is the
background; its incremental query engine is not built here. Each step is
one or more commits that build and pass `cabal test all` and
`latti-projects`; nothing changes what `latti build` produces until
step 5.

1. **Vocabulary** (done 2026-10-14). Every spawn and file write in the
   build path, with inputs and outputs, written down before code: the
   node kinds in `DESIGN.md` §8 ("The action vocabulary"), and every
   inherited function mapped to its kind and to the step that replaces
   it in `latti/README.md` ("The build path, enumerated").
2. **The unit record** (done 2026-10-14). `Latti.Analysis.UnitBuild`:
   source, setup mode, configure, build, install and test steps, each
   holding what the phase is given; `analysePlan` makes one per unit
   after the dry run; `rebuildTarget` and the two style functions in
   `UnpackedPackage` interpret it, through one `Runner`; `--dry-run -v`
   and `--message-format json` print each unit's steps. The default
   output is unchanged, checked against the previous binary. Two
   differences: a store unit unpacks under `tmp/src-<unit id>/` rather
   than a random directory, and a Hooks package whose setup closure
   lacks Cabal is refused by the analysis, so by a dry run too.
3. **The component actions** (done 2026-10-15). `Latti.Action`: a closed
   sum type of the per-component kinds, invocation as data (a GHC step
   keeps its `GhcOptions`), inputs and outputs as paths.
   `Latti.Analysis.Component.componentActions`: from the projected
   `LocalBuildInfo` and the target to the list, autogen, preprocess,
   compiles, extra sources, links, inplace registration; what Cabal's
   `buildComponent` and `GHC.build` decided, as a value.
   `Latti.Execute.execute` runs one; `InLibrary.build` is latti's driver
   over the two. `Modules`, `ExtraSources` and `Link` are pure functions
   to steps; Cabal's `build_setupHooks`, `buildComponent`, `GHC.Build`,
   `Build.Inputs` and `ShowBuildInfo` are gone. Two kinds wait for
   step 4: preprocess is one opaque step per component, and the C source
   `hsc2hs` or `c2hs` may write is a candidate `CompileExtra` step with
   its object listed apart in the link steps, the executor checking what
   was written. Differences: a `detailed-0.9` test suite is refused (a
   non-goal, `DESIGN.md` §15); `test-code-generators` run at analysis,
   before preprocessing; the main file is looked up before preprocessing,
   so a preprocessable `main-is` is predicted rather than found; a
   candidate's object goes last in an archive, not first among the C
   objects; `build-info.json` is never written; "Building" is logged
   before "Preprocessing". Checked: `cabal test latti`, all six
   `latti-projects`, and latti building itself.
4. **The impure sites** (done 2026-10-15). `Latti.Analysis.Sources`:
   the inventory of a component's sources, the one function that reads
   the source tree before building: the main file, the modules with a
   preprocessable source and which preprocessor, an `.hs-boot` beside
   it, whether an `.hsc` has a `#def`, and the `test-code-generators`,
   run there. `componentActions` is a pure function of it. Preprocessing
   is one `Preprocess` action per source, its invocation as data
   (`Latti.Invocation`; `Distribution.Simple.PreProcess` keeps the
   argument computation and loses its closures and its driver), with
   `CopyFile` for the hs-boot; the rebuilder's "output newer than
   source" check is the executor's. `hsc2hs`'s C file is a declared
   output, since hsc2hs writes it exactly when the source has a `#def`
   (DESIGN.md §8, refined 2026-10-15); `c2hs`'s is a candidate, settled
   by one `Discover` action per component that writes which were
   written, named and read by the candidate's compile and by the links.
   The ABI hash is an `AbiHash` action of a store unit's library,
   writing `abi-hash` in the build directory, which the registration
   reads. The `extra-lib-dirs` existence filter and the rpath
   canonicalisation are gone; `Latti.Analysis` is pure, the Setup db
   paths being absolute already. Untested paths: `c2hs`, `happy` and
   `cpphs` (not on this machine; `alex` and `hsc2hs` are exercised by
   the self-host build). Left to step 5 with the build-tool paths: the
   per-unit program lookup (`unitProgramDb`).
5. **Per-unit package dbs** (done 2026-10-15; `DESIGN.md` §9, §17). The
   one step that changes what `latti build` does. `ConcreteUnit` has its
   own db (`unitPackageDB`: `package.db` inside a store unit's directory,
   or inside an inplace unit's build directory) and a stack of the
   environment's dbs plus the own db of every registering unit in its
   dependency closure, which is what its compiles, its Setup and its
   `Setup configure` see. The register phase writes `<unit>.conf` into
   the own db and recaches it; a store unit's db is written inside the
   incoming entry and published by the entry's rename, so the store has
   no shared db, no register lock, and no db is created ahead of the
   build. `latti run`'s environment file lists the built plan's dbs.
   Gone as dead code: the inplace registration of a per-package build's
   libraries and the package's internal build tools on the build's path
   (an in-library unit is one component, or a pre-1.8 package); gone as
   decided (`DESIGN.md` §17, 2026-10-14): the build-tool directories on
   GHC's `PATH` and the data-dir variables in every program's
   environment, so `ghcInvocation` is a pure function of its options.
   The per-unit program lookup (`unitProgramDb`) stays where the unit is
   projected, without those overrides; it is a planning query in IO, and
   moving it ahead of the graph is M0's. The registration file monitor
   of an inplace unit is keyed by its db and watches it, so an old build
   directory registers again on the next build; a store from before this step has no per-unit
   dbs and must be removed.
6. **One build style; copy, register, test** (done 2026-10-15;
   `DESIGN.md` §17). Every unit builds in its own directory under the
   project's build directory, `dist-latti/build/<unit>/`, named by its
   unit id with the hash cut short, its executables in its `bin/`
   (2026-10-15), a dependency's tarball unpacked there;
   the store, the copy phase, the `Installed` plan nodes, the
   `-inplace` ids and `BuildStyle` go, and every unit id is hashed. The
   record is one shape, `${pkgroot}`-relative, pointing at the unit's
   build directory, its `include/` of copied `install-includes` and its
   `data/` of copied `data-files`, which `Paths_<pkg>` names; the copies
   are per-file actions from planning queries. The in-library register
   phase writes the unit's own records, with no Setup round trip and no
   ABI hash. `Strip` is a step after a link when stripping is on. The
   test run is a per-unit record of executables, arguments, environment
   and log paths that latti runs, with coverage markup still Cabal's.
   Setup-mode units keep Setup's phases and record. Tarball units skip
   the per-file source monitors: their tarball hash is in the
   configuration monitor's key.
7. **The exporter** (done 2026-10-15 on Linux; `DESIGN.md` §13,
   "Implemented"). `latti plan [--format json|ninja] [-o PATH]
   [TARGET...]`: `Latti.Export` computes the action graph of the whole
   plan as data (every unit's edges, from the fetch of its tarball to
   its test runs), `Latti.Export.Ninja` writes `build.ninja`,
   `vars.ninja` and the generated inputs, `Latti.Export.Json` writes
   `plan.json` with each unit's edges. Fetch edges with the hash checked
   in the download, `${pkgroot}` records registered by `ghc-pkg
   recache`, tests as a phony target in the console pool, Setup phases
   as stamped edges. Acceptance met on Linux: `latti-projects` exports
   every fixture in a fresh copy, builds it with `ninja`, checks a second
   `ninja` has nothing to do and `ninja test` passes, and runs the
   executables; latti itself builds from its export, and the latti that
   `ninja` built writes a byte-identical export, which is step 8's
   fixpoint check. Windows waits for CI (step 8 and §14).
8. **Bootstrap** (done 2026-10-15 on Linux). `latti.lock` is committed
   and `bootstrap/x86_64-linux-ghc-9.12.2/` holds the export of
   `latti:exe:latti` from it; `bootstrap/bootstrap.sh`, behind `mise run
   bootstrap`, picks the export for the machine's GHC, runs `ninja` on
   it and copies the binary into `.local/bin`; `bootstrap/export.sh`
   rewrites the export and `bootstrap/check.sh` builds from it and
   checks the bootstrapped latti writes it back unchanged, which the
   `bootstrap` workflow runs on every push. The check regenerates and
   compares rather than running as a Ninja validation on the link edge:
   the export names its own directory in two lines, so the comparison
   is of the directory before and after, which a validation inside the
   build file cannot do. The Windows export waits for a Windows machine
   with GHC, `ninja` and an MSYS2 `sh` to make the first one; the
   workflow then gains a Windows job.

M0's engine then takes the action graph as its input, and the Ninja
export of the per-module plan (static compile edges, one dyndep edge per
unit from the plugin's JSON) is its oracle: the engine's build and the
Ninja build of one plan must agree.

### Before M0: the executor in `latti/` (2026-10-21)

Decided in `DESIGN.md` §8 and §11 (2026-10-21): the executor of §11 is
built now, over the action graph, and replaces cabal-install's `Rebuild`
monad, `FileMonitor`, `PackageFileMonitor`, `rebuildTargetsDryRun` with
its `BuildStatusMap`, and `JobControl`; no incremental query layer is
built, and the graph constructor was left for later (taken up
2026-10-26, "Before M0: the graph constructor" below). Each step is one
or more commits that build and pass `cabal test all` and
`latti-projects`. The oracles: `latti-projects` still finds a second
build up to date, `latti build --dry-run` lists the same units (its
reasons change), and the export is unchanged.

1. **`latti-engine`** (done 2026-10-21). A new package, nothing of Cabal in it: `Key`,
   `Digest`, `Trace`; the suspending scheduler on STM with a job
   semaphore; the constructive-trace rebuilder with the two-step lookup
   for discovered inputs; the `Store` interface; the trace database as
   an in-memory map serialised on exit. Generic over the action type
   through a record of functions: run it, its static inputs, its
   outputs, its discovery edge, how to read the edges the discovery
   wrote, and how to read its discovered inputs after it ran. A test
   suite over a toy graph: early cutoff, a discovery edge, two demands
   of one key sharing one run, failure stopping dependents and nothing
   else, and a trace surviving a restart.
2. **The engine runs the export graph** (done 2026-10-21; revised the
   same day from "one graph joined from the unit kinds and the
   components' actions, run by `Latti.Execute`"). The graph `latti
   build` runs is the one `latti plan` exports: `Latti.Export.planGraph`
   already has every unit's edges, from a Configure unit's script to its
   test runs, with the unit edges through the per-unit dbs, and Ninja
   proved it complete. A second assembly would have been a second thing
   to keep in step with it. `Latti.Build` gives the engine the edges as
   actions (key: the first output; the dyndep file as the discovery
   edge), interprets each edge's commands in-process (a program through
   `Latti.Process`, with its response file and environment; the writes,
   copies and stamps; the dyndep file in Ninja's syntax), and turns the
   edges' outcomes into the units' for the failure report. `latti build`
   still fetches and unpacks in-process before the graph is made, so
   the fetch and unpack edges stay the export's. A workspace unit's
   whole source tree is an input of its edges that run a program over
   it, as the file monitor watched it, until step 5; a tarball's hash
   is in the lock. A test run's stamp is removed before the build, so
   tests run every time, as cabal runs them.
   `Orchestration.buildSelected` is now: analyse, sources, graph, load
   the traces, `checkGraph` for the plan report (a unit's reason is its
   first stale edge's), `buildGraph`, save the traces
   (`dist-latti/cache/traces`), report. Left for step 3: the inherited
   builder is dead code.
3. **Delete the builder** (done 2026-10-21). Gone: `ProjectBuilding`
   (`rebuildTargets`, `rebuildTargetsDryRun`, `rebuildTarget`, the
   async downloads), `InstallPlan.execute`, `buildUnpackedPackage` and
   its phases, `InLibrary.build`, `Latti.Execute`, `Latti.Test`,
   `PackageFileMonitor`, `SourceFiles`, both `SrcDist`s, the dry-run
   status types and `ProjectPlanOutput`'s project status. Kept:
   `UnpackedPackage`'s `unitProgramDb` and the Setup executable's
   options, `InLibrary`'s configure action and targets, which the
   export reads; the unpacking moved to `Latti.Build.unpackSources`.
   `RebuildMonad`, `FileMonitor` and `Glob` stay until step 4, since
   `ProjectPlanning` still caches through them. Two things the deleted
   test phase did are not edges yet: the package log of a test run and
   the `hpc markup` report.
4. **Planning without `Rebuild`** (done 2026-10-21). The six
   `rerunIfChanged` caches of `ProjectPlanning` (`config-2`, `compiler`,
   `programs`, `solver-plan`, `source-hashes`, `elaborated-plan`) are
   gone, with `RebuildMonad`, `FileMonitor` and `Glob`; the project file,
   the `.cabal` files, the index and the plan are read and computed every
   run. The toolchain probes (`configCompiler`, the version of every
   known program, `ghc-pkg dump` of the project's dbs, `pkg-config`) are
   `Latti.Toolchain`, one record in `dist-latti/cache/toolchain` under a
   fingerprint: the settings that choose the programs, and a stamp of
   every file and directory the answer came from (the programs found,
   the search path's directories, the package dbs, the `pkg-config`
   directories). Measured on the `with-split` fixture, up to date: 2.8 s
   when the toolchain is probed, 1.5 s when it is read; where the rest
   goes (the index read, the graph, the traces) is the next thing to
   measure. The old cache files under `dist-latti/cache` are dead and
   may be deleted.
5. **The module graph as discovery node** (done 2026-10-22; revised the
   same day from "the plugin as discovery node", `DESIGN.md` §11). The
   plugin, run as a frontend under GHC 9.12.2, finds no home module (the
   cause, found 2026-10-26, is in `DESIGN.md` §10), and
   GHC's own `ghc -M -include-cpp-deps -dep-makefile` does what this
   step needs, so a workspace unit's component has one discovery edge
   running it with the first compile's flags. Its makefile becomes the
   dyndep file of the component's compiles, the modules' sources and
   CPP includes, and a depfile of its own, so that it runs again when an
   include changes (`Latti.Depfile`; a `sh` script in the export). The
   compiles dump their interfaces, whose `addDependentFile` usages are
   the Template Haskell inputs read after the compile; C and C++
   sources write the C compiler's dependency file. The hashed source
   tree stays only on the edges whose read set is still unknown
   (preprocessing, configure, Setup, other extra sources, a link with a
   library directory in the package). Found on the way: a dependent read
   a library only through its db's `package.cache`, which is the same
   when only the library's objects or interfaces change, so the engine
   cut its compiles and link off; within one package the source tree
   hid it, across packages it was there since step 2. A registration now
   writes a stamp of its inputs beside the db, which dependents read.
   Checked: the `discovered` fixture of `latti-projects` (a CPP header,
   a file a splice declares, a C header, each rebuilding the library
   and relinking the executable; an edit to a file nothing reads up to
   date), its export (the two headers tracked, the splice's file not,
   as decided), and the `depfile` suite.

M0 then splits a workspace component's compile node per module (a
dependency keeps its `--make` node, `DESIGN.md` §10, 2026-10-26), on the
graph constructor ("Before M0: the graph constructor" below), and puts
the content-addressed store behind the `Store` interface.

### Before M0: the dependency plugin in `latti/` (2026-10-26)

Done 2026-10-26, as decided in `DESIGN.md` §10 the same day; the
departures are in §17. The discovery edge of executor step 5 runs the
plugin in place of `ghc -M` where the compiler can run it.

- **The source.** `latti/helpers/Latti/Plugin/MakeDeps.hs`: the three
  live modules of `ghc-make-deps` in one, GHC's licence in its header,
  with three changes: the session's mode is `MkDepend`, the makefile is
  the one `-dep-makefile` names, and the JSON goes to the file the
  frontend option names. ASCII, so that its bytes are its characters.
- **`Latti.Plugin`.** The source, embedded by a Template Haskell splice
  with `addDependentFile` (`template-haskell` joins the library's
  dependencies), and the names a build uses: module, package and unit id
  `latti-make-deps`, its boot packages, and `pluginSupported` (GHC 9.12,
  `GHC Dynamic`).
- **The edges.** `Latti.Export.dependencyPlugin`, the graph's
  `graphHelpers`, under `dist-latti/helpers/latti-make-deps/`: write the
  source, compile it with `-shared -dynamic -hisuf dyn_hi -osuf dyn_o`
  against the boot packages by id (taken from the installed `ghc`'s
  record, through the new `envInstalled`), write its record, recache its
  db. They are in the graph only when a discovery edge reads them. The
  discovery edge loads it with `-package-db`, `-plugin-package` and
  `--frontend`, in the dynamic way in place of the compile's (`-dynamic`
  after `-static -dynamic-too` only warns), and reads the db's cache and
  the library.
- **The build and the export.** `Latti.Build` runs the helper edges with
  the units', a helper's output on the terminal, and a helper's failure
  reported by each unit that waited on it; the dry run says "dependency
  plugin rebuilt". The Ninja export stores a generated input under the
  build directory at its path below it, so that no path of the export
  names `dist-latti`, which projects ignore at any depth: the plugin's
  source would otherwise never have been committed.

Left: the `MIN_VERSION_ghc` range and the CI that compiles it per GHC;
the static build, for Windows; reading the JSON, which M0 does; the plugin
in the store.

### Before M0: the graph constructor in `latti/` (2026-10-26)

Decided in `DESIGN.md` §8 the same day: a unit's analysis makes its nodes
through an eDSL that declares outputs, binds them and hands back
artifacts, instead of building the IR by hand; the departure is in §17.
It comes before the per-module split because the split multiplies the
places where a consumer recomputes a producer's path. Each step is one
or more commits that build and pass `cabal test all` and
`latti-projects`. The oracle for steps 2 and 3 is that nothing moves:
`latti plan --format json` and the Ninja export are byte-identical on the
`latti-projects` fixtures, and `mise run bootstrap-check` passes; the
coarse wiring of today (every compile reads every preprocessed and
generated module of its component) is reproduced exactly, and tightened
only by the split. A difference in the export is a finding to explain,
not to accept.

1. **The constructor** (done 2026-10-26). `Latti.Path`: a `RelPath`,
   segments that are never absolute and never climb, and a `Rooted`
   path, a root value and a `RelPath`, resolved against a layout only
   at the boundary (`DESIGN.md` §8, rooted paths, the same day).
   `Latti.Analysis.Graph`: the monad, generic in the root type and in
   what a node runs; `Artifact` with its constructor not exported;
   outputs declared as rooted paths, the root their owner, and readable
   as artifacts before they are bound; `source`; `action`, which binds
   its outputs, and `ghcAction`, which also checks the options' input
   files. The nodes keep their paths rooted; the analysis is run with
   the `Layout`, through which the checks compare. Its checks, collected
   and reported together: an output declared and not bound, or bound
   twice; a source under a directory that holds outputs, whatever root
   names it; a GHC action whose options name an input file that is not
   among its explicit or implicit inputs. An output outside its owner
   cannot be written. Nothing uses either yet. Their suites are `path`
   (what a relative path accepts, per platform) and `graph` (a case per
   check). The root type and the layout of the project's build
   directory are step 2's.
2. **The components through it.** Done for the nodes (2026-10-26):
   `Latti.Export.componentNodes` makes a component's nodes in the
   monad in place of `componentEdges`. Every step's outputs are declared
   first, the by-kind groups (generated, preprocessed, compiled, extra)
   are those outputs' artifacts, and a path a step names becomes an
   artifact where it enters (`artifactAt`): the output declared there,
   one of `c2hs`'s candidates (`Latti.Analysis.Graph.candidate`), for a
   Configure unit a file its script wrote, or a source, which the check
   refuses under the unit's directory. The configure action is made in
   the unit's analysis after the components, binding what they read
   under the unit's directory that nothing declares, the old rule; its
   edge still goes first. Stripping is a field of the link and archive
   steps (`Strip` is gone). The roots are the unit's directory, its
   sources, and a whole path from code that does not root yet
   (`Unrooted`); the nodes' paths are resolved back into the edges.
   Checked: the JSON and Ninja exports of latti and of every fixture
   are byte-identical but for the configure fixture's JSON, whose
   `.buildinfo` path lost a `/./` (it came unnormalised from
   `findHookedPackageDesc`; a rooted path is normalised, and Ninja
   rendered it relative already). Done for the edges (2026-10-26): the
   graph's types (`Graph`, `UnitGraph`, `Edge`, `Command`, `Run`,
   `Program`, `Discovered`) take their path type as a parameter.
   `planGraph` gives `Rooted Root`, the roots being the project, the
   build directory, each unit's directory, each package's sources, and a
   file of the machine whole (`Unrooted`); `resolveGraph` gives the build
   and the JSON export absolute paths, and the Ninja renderer writes a
   statement's paths from their root's directory, worked out once per
   root, and stores a generated input by its root. The edges are still
   made from absolute paths and rooted in `planGraph` by the deepest root
   each lies under (`rootIn`), in that one place; a unit's analysis
   roots through the same roots. Checked: the Ninja exports of latti
   and of every fixture are byte-identical to the previous step's, and
   the JSON ones differ only where a path lost a `/.` or a trailing
   separator.

   Commands as values (decided 2026-10-26, `DESIGN.md` §8, brought
   forward from *Later*), before the steps are rooted, since a step then
   holds its command rather than its `GhcOptions`. Done 2026-10-26 but
   for the steps, which still hold their `GhcOptions` until they are
   rooted; the extra C options of a workspace C source's depfile (`-MD
   -MF`) are still text in its `GhcOptions`, so that the export's
   argument order stays as it was. Checked: the fixtures' Ninja exports
   are byte-identical; latti's own differs by the new module and by
   `-isrc/` spelled `-isrc` for hsc2hs, whose `hs-source-dirs` has a
   trailing separator; the JSON ones write an argument's paths absolute.
   The `cmd` suite covers `Latti.Cmd`:

   - `Latti.Cmd`: an argument as text and tagged paths (input, output,
     path), polymorphic in the path type like the graph; rendering a path
     relative to a directory or absolute.
   - `Run`'s arguments and response-file arguments are `Cmd`s. The
     vendored `renderGhcOptions` becomes `ghcArgs`, emitting a path
     piece wherever it interpreted a path: the input files tagged as
     inputs, `-o` as an output, the directories and dbs as paths;
     `renderGhcOptions` is `ghcArgs` rendered, for its other caller. The
     extra flags the export adds (the plugin's db, the makefile, the dump
     directory) are pieces too, and so are the paths of `ar`, `ld -r`,
     `strip`, `ghc-pkg recache` and the plugin's compile.
   - `latti build` renders a path relative to the directory the program
     runs in, as the export does; the JSON export writes it absolute.
     The Ninja renderer keeps its search for the root only for text that
     still holds paths: a preprocessor's invocation, which Cabal's code
     builds as strings, and the Setup and configure arguments, which are
     absolute by contract.
   - The constructor's check: every input piece among the action's
     inputs, every output piece among its outputs, for any command, in
     place of `ghcAction`'s over the options record.

   Checked as before: the Ninja exports byte-identical; the JSON ones
   differ where an argument's path is now written absolute.

   The steps (done 2026-10-27). The vendored GHC build modules yield
   `Distribution.Simple.GHC.Build.Steps.GhcStep`, the options record and
   Cabal's paths; `Latti.Analysis.Component` turns each into a
   `Latti.Action.Step`, which holds its command and, as fields, what the
   command line does not say (its outputs, its interface dumps, a C
   source's dependency file, whether it reads the source tree). What
   `Latti.Export` added to a workspace unit's options moved there with
   it, told by `Discovery` which plugin the unit may load: the module
   graph is a step, `Depend`; the depfile flags are path pieces, in two
   new `GhcOptions` fields rendered where the text options were.
   `Latti.Export` reads nothing of `GhcOptions`. `Step` takes its path
   type as a parameter, and `componentNodes` roots a component's steps
   with one `fmap` where they enter, Cabal naming a path relative to the
   package directory or absolute; the unit's analysis keys its outputs
   and artifacts by rooted path, and resolves them only for the
   commands. Checked: with the steps holding commands, the previous
   latti and this one write byte-identical exports of the same tree;
   rooted, twenty descriptions of latti's export and the hooks fixture's
   lose a leading `./` (`hsc2hs ./Network/Socket/Types.hsc`, a source
   under `hs-source-dirs: .`), a description naming a source by its
   rooted path, which is normalised.

   Left of step 2: the paths are rooted by the deepest root they lie
   under (`rootIn`), at that boundary, since Cabal's code names the unit's
   build directory relative to the package, like its sources; the
   analysis makes rooted paths itself once latti's code names the build
   directory (step 5). The inventory (`Latti.Analysis.Sources`) keeps its
   `SymbolicPath`s, since its reader is the vendored code, which would
   only turn rooted paths back; it moves with step 5. The providers' paths
   are step 3's. The preprocessors' invocations are still text, built in
   the vendored `PreProcess`; building them as commands is what lets the
   Ninja renderer stop searching a preprocessor's arguments for the
   root.
3. **The units through it.** Providers carry artifacts (the db stamp,
   the interface and library directories, a Configure unit's
   `.buildinfo`), and `ctxImplicit` and `ctxOrderOnly` go. The unit
   edges (fetch, unpack, configure, the Setup phases, registration, the
   test runs) and the helpers' edges are made in the monad. The
   configure edge's extra outputs are declared: the files under the
   unit's directory that the analysis-time run of the script wrote, in
   place of what the components read there that no edge wrote.
4. **Discovery files checked.** The executor refuses a path in a
   discovery edge's file that is neither a declared artifact nor a
   source, where today it would be taken for a source: a path under an
   output directory that no node writes. The export is unaffected. A case
   in the engine's suite over a toy graph shows the error.

5. **Rooted paths in the rest of `Latti.*`** (CLAUDE.md, "Paths carry
   their root"). What steps 2 to 4 leave holding a `FilePath` past the
   boundary: `Latti.Build`'s interpreter, `Latti.ConcretePlan`,
   `Latti.Toolchain`, `Latti.Locking`, `Latti.Depfile`,
   `Latti.Analysis.Sources`. And `latti-engine`, whose rules and traces
   key paths as absolute `FilePath`s: rooted keys would make a trace
   independent of where the project and the build directory are, which
   the store's relocatability (`DESIGN.md` §16, item 7) wants; whether
   the engine takes the root type as a parameter is decided there.

Left: collecting an action's inputs from its command rather than
checking them (`DESIGN.md` §8, *commands are values*, *Later*); typed artifacts
(interface, object, db) if the untyped ones let a wrong kind through;
`OsPath` in place of `FilePath` under `Latti.Path` and at the
boundaries.

### Before M0: the solver in `latti/` (2026-10-19)

Brought forward from M3, as the lock was: the lock-first planner is the
seam the decided solver design needs (`DESIGN.md` §5, 2026-10-14), and
`pubgrub-hs` now has automatic-flag search, constraint seeds, conflict
sets and setup and build-tool dependencies as other namespaces'. The
inherited modular solver goes; `pubgrub` and `pubgrub-cabal` replace it,
as path packages from `../pubgrub-hs` until how `latti` depends on them is
settled, which happens before anything is pushed.

1. **What `pubgrub-hs` owes** (done 2026-10-19, in `pubgrub-hs`). `Cabal-syntax`
   3.18; the reduction from a `GenericPackageDescription` to a `Release`
   in the library, not only in its bridge; test-suite and benchmark
   dependencies on request, per package, for local packages (`DESIGN.md`
   §6); `buildable:` under a flag.
2. **`Latti.Solve`** (done 2026-10-19). A release source over the descriptions `latti`
   already reads from its index, the compiler's installed packages and
   pkg-config, with the local packages as roots. The answer is an
   assignment (version and automatic flags per package), which becomes
   lock entries, and `Latti.LockedPlan.planFromLock` builds the plan from
   them: solving and reading a lock end in one way of building a plan.
   `resolveAroundLock` keeps its loop, holding lock entries as constraint
   seeds and releasing those in PubGrub's conflict set. Each distinct
   `setup-depends` and `build-tool-depends` requirement set the compiler's
   installed packages do not satisfy is a solve of its own, preferring the
   main plan's choices. Host platform only, as decided. The lock goes to
   format version 2, whose entries name the namespaces they are in
   (`DESIGN.md` §5, 2026-10-19), and `planFromLock` resolves each edge
   within the depender's namespace.
3. **The old solver as oracle, once** (run 2026-10-19). Before it is
   deleted, both solve this repository, every `latti-projects` fixture and
   the `hls` harness, and the locks are compared. A difference is allowed
   when both answers are valid; each one is explained. Result: this
   repository (98 packages) and every fixture give the same lock apart
   from `for:`. `hls` (248 packages) differs in one: `open-browser`
   0.4.0.0 for 0.3.0.1, because `preferred-versions` deprecates 0.4.0.0
   and `pubgrub-cabal` does not read it; whether Lattice honours Hackage
   deprecations is open. PubGrub takes 30 s on `hls` against 6.7 s, in
   its core (version comparison, unit propagation); with `pubgrub-hs`.
   Run again 2026-10-21, before the deletion, with the derived index and
   `pubgrub-hs`'s speed work, the modular solver called in the same
   process on the same `DepResolverParams` as PubGrub, every project from
   a lock holding only its index state: this repository (102 packages)
   and every fixture give the same packages, versions and automatic
   flags; `hls` (248) differs in `open-browser` alone, as before. The
   solve takes 4.8 s on `hls` against the modular solver's 3.8 s (medians
   of three); on the smaller projects it is below the noise of a run.
4. **Deletion** (done 2026-10-21). `Distribution.Solver.Modular*` (27
   modules, about 5,700 lines), the types only it read, the solver half
   of `Distribution.Client.Dependency` and the solver settings of the
   project configuration are gone; resolution errors are PubGrub's
   proofs. The rest of `Distribution.Solver.Types.*` (17 modules) stays as
   the plan's types until the target graph (piece 7) replaces them. The
   comparison of step 3 can be run again from the revision before the
   deletion. Open: whether Lattice honours Hackage deprecations
   (`preferred-versions`), which the modular solver read as preferences
   and PubGrub does not.

M3 then adds what this leaves: universal resolution over the declared
platforms, public sublibraries, ordered sources, `constraints:` and
`latti why`.

### Before M0: the session, `latti repl` and the editor helper in `latti/` (2026-10-21)

Draft, not started. Proposed in `DESIGN.md` §13 (2026-10-21), after the
experiments recorded there: a multiple-home-unit session made from the
plan, `latti repl` and `latti ide hie-bios` as its two consumers. The
prototype's inherited code stays as it is where the session can use it;
everything new is `Latti.*`. Each step is one or more commits that build
and pass `cabal test all`, `latti-projects` and `mise run
bootstrap-check`; a step that adds modules to `latti.cabal` rewrites the
bootstrap export in the same commit, since the module list is in the
plan. Nothing changes what `latti build` produces, except step 1, which
makes it wait for another latti on the same project.

**What exists.** The compile of a component is data: the `Compile`
action of `Latti.Action` holds its command (since 2026-10-27; the
`GhcOptions` it is rendered from is the vendored
`Distribution.Simple.GHC.Build.Steps.GhcStep`'s), made by
`Latti.Analysis.Component.componentActions` from the unit's projected
`LocalBuildInfo` (`Latti.Provider.localBuildInfo`) and the inventory of
its sources (`Latti.Analysis.Sources.inventory`). Two callers make that
list today, each its own way: `InLibrary.build`, from the build flags,
and `Latti.Export.inLibraryGraph`, from the unit record. The inherited
`GhcOptions` has `ghcOptUnitFiles` (`-unit @file`) and the Backpack
fields, and lacks `-working-dir`, `-this-package-name`, `-hidden-module`
and `-reexported-module`. `Latti.Run` has the spawn, the exit status and
the environment file a fallback needs. Two latti processes on one project
are not serialised: nothing locks `dist-latti/`.

0. **Questions left open by the experiments** (scratch, no code in the
   repository; a day). Each answer goes into `DESIGN.md` §13, and steps 4
   to 6 follow it. With hand-made unit files, as in the 2026-10-21
   experiments:
   - what ghcide does with a file that no unit of the returned session
     contains (a script, a Simple package's `Setup.hs`): whether it
     reports it, adds it to some unit, or breaks the session. This
     decides whether the helper returns one session for every file or a
     different answer for those files;
   - a library, its test suite and an executable of one package as three
     home units (`with-split`): several units with a `Main`, and a
     package's components depending on its own library;
   - Template Haskell in one home unit that runs code from another, in
     HLS and in `ghci`;
   - C sources in a home library, their objects given on the command
     line, used through Template Haskell and from the GHCi prompt; and a
     C source that includes a `foreign export` stub, which exists only
     after the Haskell compile;
   - HLS over the `backpack` fixture's session (typechecks in GHC; HLS
     untested);
   - what HLS does when the bios program fails, and whether it reloads
     when a file in `HIE_BIOS_DEPS` changes after a failure: a `.cabal`
     file being edited fails to parse half of the time;
   - the interpreter's way: whether a session on this machine's dynamic
     GHC loads the dependencies' shared libraries as built (`-static
     -dynamic-too`), and what fails if a dependency was built without
     them.

1. **A lock on the project's build directory.** `latti` takes an
   exclusive lock on a file in `dist-latti/` for as long as it plans or
   builds, and says so when it waits ("Waiting for another latti on this
   project"), as cargo does on its build directory. An editor runs the
   helper while the user runs `latti build`; without the lock both build
   the same unit into the same directory. `GHC.IO.Handle.Lock` (`hLock`)
   in `base` works on Windows too. `latti run` holds it while it builds,
   not while the program runs. Every command but `update` takes it:
   even a dry run writes `plan.json`, and `latti plan` unpacks sources,
   so no command only reads. A decision of its own: recorded in `DESIGN.md` §9
   before the code, with the store's locking in mind (the store will need
   one per output, not per project).

2. **The missing GHC flags.** `GhcOptions` gains `ghcOptWorkingDir`,
   `ghcOptThisPackageName`, `ghcOptHiddenModules` and
   `ghcOptReexportedModules`, rendered by `renderGhcOptions` for GHC 9.4
   and later. A test in `cabal test` renders each and checks the
   arguments. Nothing sets them yet. Response-file quoting: a unit file is
   a response file, so arguments go through the same escaping as
   `runGHCWithResponseFile`'s (`escapeArgs`), with a test for a path with
   a space, which every Windows home directory with a full name has.

3. **One function from a unit to its components' actions.** Factor out
   of `InLibrary.build` and `Latti.Export.inLibraryGraph` the function
   both compute: a concrete in-library unit, its providers and its
   programs to the `LocalBuildInfo` (with the configure action's
   `.buildinfo` merged for a Configure unit), and per component, in build
   order, its `TargetInfo`, inventory and actions. The builder, the
   export and the session (step 5) call it. A refactor: the export of
   this repository and of every fixture is unchanged, which
   `bootstrap-check` and `latti-projects` show.

4. **`Latti.Session.Select`: the home units.** A pure function over the
   plan's unit graph (an adjacency map and what each unit is, so that its
   tests need no plan): given the requested components, the home units by
   GHC's closure rule (every unit on a path between two home units is
   home), and the reasons a session cannot be made, each naming the unit:
   - a unit the rule makes home that has no actions: a pre-existing unit
     of the compiler's db, or a Custom or Hooks package, which builds
     through its Setup executable. Such a package of the project is built
     like a dependency instead, and its own files get no flags (step 6
     says so to the editor);
   - for `repl` only, an instantiation of an indefinite unit (code
     generation fails, `DESIGN.md` §13).

   The requested components: for the helper, every component of every
   project package that builds in-library, test suites and benchmarks
   included (§6); for `repl`, its targets. A unit from a repository the
   rule makes home is shown in the plan printout as such ("home: depends
   on `text`, which is a project package"). Tests: the `p → q → r`
   example of GHC's guide, a project override with dependents from a
   repository, a Custom package on a path between two home units,
   Backpack.

5. **`Latti.Session`: the session made and written.** From the plan and
   the home units:
   1. *Build what is not home.* The direct non-home dependencies of the
      home units, libraries and `build-tool-depends` executables, are
      the targets of `buildSelected`, unchanged: by the closure rule their
      closure contains no home unit. A unit from a repository that is
      home has its sources fetched and unpacked (`Latti.Plan.ensureSources`).
   2. *Prepare each home unit.* Step 3's function, then every action
      before the component's `Compile` (autogen, preprocessing, the
      `.hs-boot` copies, `Discover`), run by `Latti.Execute.execute`,
      and the extra sources as step 0 found they must be. Nothing is
      compiled. Every step is the build's own action, so the rebuilder
      that skips a preprocessed module that is up to date applies.
   3. *The unit file.* The `Compile` step's `GhcOptions` (the vendored
      `GhcStep`'s, before it is rendered) with the mode,
      the output directories, the way and its suffixes, the optimisation
      level, the job count and the verbosity removed; `-working-dir` the
      unit's package directory; `-this-package-name` the package name
      the unit's provider registers (for a sublibrary, as its record
      names it, which step 0 or a fixture settles); `-hidden-module` for
      each module a library does not expose, `other-modules` and
      autogen modules among them, and `-reexported-module` for each
      reexport; the package-db stack without any home unit's own db.
      Rendered, escaped, and written to `dist-latti/cache/session/`
      under its digest, so an unchanged session is the same files.
   4. *The checks.* One way for the session: the interpreter's, with
      the dependencies built in it (step 0's last question).

   The result, `Session`, is the home units, in order, with their unit
   files, and for each source file of a home component, the unit it
   belongs to. `latti plan` gains nothing: the session is not an action
   graph.

6. **`latti ide hie-bios [FILE]`.** A new command group, `ide`, with
   one command, following `cli-guidelines`. The file is `HIE_BIOS_ARG`,
   else the argument; the arguments go to `HIE_BIOS_OUTPUT`, else to
   standard output; the dependencies (every project `.cabal` file,
   `cabal.project`, `latti.lock`) go to `HIE_BIOS_DEPS` when it is set,
   written before planning, so that a `.cabal` file that fails to parse
   is still watched. Messages go to standard error, which HLS logs. The
   lock is written as `build` writes it, so a second call finds it
   unchanged and HLS does not reload for it. The answer by file:
   - in a home unit: the session, `-unit @file` per home unit;
   - the `Setup.hs` of a Custom package, or the `SetupHooks.hs` of a
     Hooks one, in the project: the Setup executable's compile options
     (`setupCompileOptions`), interactive, with the setup closure built
     and the setup macros header written, naming the package's own file
     rather than the copy the build compiles;
   - a file of a Custom or Hooks package's components: an error saying
     latti builds that package through its Setup and cannot give its
     flags;
   - the `Setup.hs` of a Simple or Configure package: an error saying
     latti does not use it;
   - any other file: what step 0 found. Either the session, or the
     `latti run ghci` environment as flags (the environment file's dbs and
     `-package-id`s), with the file as the target.

   With GHC before 9.4 the answer is the owning component's flags alone.
   The repository's `README.md` gains the `hie.yaml`, and the `with-ghc:`
   line a project with `with-compiler:` needs. `latti ide init`, which
   would write that file, waits until the two lines prove too few.

7. **`latti repl [TARGET...]`.** Targets as `build` takes them; with
   none, the package in the current directory, its library first, as
   `latti run` picks its program. Build the session for those components
   (step 5), then run `ghc --interactive` with the unit files, the first
   target's unit last, since GHCi makes the last `-unit` the active one.
   An instantiation of an indefinite unit is refused, naming it. The
   spawn, the Ctrl-C handling and the exit status are `latti run`'s,
   moved into one function both use. With GHC before 9.4, the first
   target alone, with its flags.

8. **Tests.** `cabal test`: step 2's rendering and step 4's selection.
   `latti-projects`:
   - `with-split`: `latti ide hie-bios` on a library module, the test
     suite's main and the executable's main gives one session; `ghc
     --make -fno-code` with those arguments succeeds; an edit to the
     library that breaks the test suite fails that compile with nothing
     rebuilt; a module the test suite imports from the library's
     `other-modules` fails, as it fails `latti build`; `latti repl` with
     a script on standard input evaluates a library function and exits
     with ghci's status;
   - `configure`: the session sees what the `.buildinfo` adds;
   - `custom` and `hooks`: `Setup.hs` and `SetupHooks.hs` get flags
     that typecheck them; a file of the package's library gets step 6's
     error;
   - `backpack`: the helper's session typechecks; `latti repl` refuses,
     naming the instantiation;
   - a new fixture, `multi`: two packages, one importing the other with
     `PackageImports`, a sublibrary, `reexported-modules`, a C source,
     and Template Haskell that crosses units;
   - a new fixture for the closure rule: a project package that
     overrides a Hackage package another dependency of the project
     depends on, so the session makes that dependency home.

   A local script, `harness/hls-session` (not CI, like the harnesses),
   runs `haskell-language-server` headless over a fixture and over this
   repository with `hie.yaml` pointing at the helper, and checks that every
   file loads.

9. **Dogfooding and documentation.** This repository gets a `hie.yaml`
   using the helper, once step 8 passes on it. `latti/README.md` lists
   the two commands with their departures from `DESIGN.md`, and the
   session's place among the build directory's caches. If the user
   decides, the `DESIGN.md` §13 entry moves from proposed to decided.
   The Windows VM runs step 8's fixtures once it has GHC; `-working-dir`
   with drive letters and the `shell:` form under `cmd.exe` are what is
   untested there.

The session is a consumer of the plan and the actions, so M0 changes its
internals and not its interface: once the engine schedules modules,
"every action before the compile" becomes "every action the home units'
module compiles depend on", and the unit files stay as they are.

### M3. Solver and lock

**Proves** resolution, `latti.lock`, and explanations.

**Scope.** `pubgrub-hs` integrated with flag search, build-tool and setup
dependencies, sublibraries and ordered sources (piece 6). `latti.lock`
written and honoured; `--locked`; `latti why` and resolution errors from
PubGrub's proofs. `constraints:`, `allow-newer:`, `allow-older:` join the
project file.

**Done when** a project with a real dependency conflict gets a readable
proof, and a locked project builds identically on a second machine.

### M4. Worker, Setup mode, TUF

**Proves** the remaining infrastructure.

**Scope.** Worker pool (piece 4) with measured gain on a Template Haskell
heavy package; per-component Setup mode on a `cabal-doctest` package
(Custom, `DESIGN.md` §16 item 10); the configure action (piece 8) on
`network` moved to the self-hosting work before M0 (2026-10-14), since the
bootstrap closure contains it;
Hooks-via-Setup was checked in the prototype on 2026-10-08;
Hackage index through `haskell-tuf` against the real repository.

**Done when** a Custom package builds through per-component Setup mode, the worker beats one-shot
on the chosen package, and the index updates through TUF.

### Across all milestones

- Windows CI runs on every change once code exists; a Windows failure blocks
  a milestone.
- The CLI grows with each milestone rather than as a milestone of its own.
- `DESIGN.md` is updated when a milestone changes a decision or answers an
  open question.

## 4. Decisions the plan forces

- **`Cabal-syntax` as the package model** (`DESIGN.md` §16, item 2). Pieces
  6 and 7 need names, versions, ranges, dependencies and conditional trees.
  `pubgrub-hs` already uses `Cabal-syntax`'s types for all of these. Either
  those types become Lattice's model, or `cabal-parsing-description`
  converts at its boundary and nothing above it sees them. Needed before
  M1 starts piece 7.
- **Trace store backend** and **action granularity per module** are
  answered by M0 rather than decided up front.
- **Repository layout** is fixed at the start of M0, since the engine is the
  first new package.
