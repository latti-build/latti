# Lattice implementation plan

The work that remains, in order. `DESIGN.md` says what Lattice is; this
file says how we get there. Milestones are ordered by what each one
proves, not by the final layering of the code. An item is deleted when it
lands; the code and the commit history record what is done.

## 1. Inventory

Existing pieces, all sibling checkouts of this repository unless noted,
and what each still lacks for Lattice.

| piece | where | gap for Lattice |
|---|---|---|
| exact printing and editing of the fields format | `latti-parsing` (`EXACT.md`) | the package-description layer on top (`latti add`, `latti remove`), which knows each field's value syntax |
| PubGrub solver | on Hackage, from `../pubgrub-hs`: `pubgrub`, the solver over any domain, and `pubgrub-cabal`, the cabal domain; `latti/` resolves with them | no public sublibraries; one source, not an ordered list; host platform only |
| Hackage index reader | inside `pubgrub-hs`; its derived index copied into `latti-hackage` | `pubgrub-hs` keeps its own copy, in step with `latti-hackage`, until latti is published; latti's other index access is the inherited `IndexUtils`, which reads through `hackage-security` and should become its own package over `haskell-tuf` |
| TUF client | `../haskell-tuf`: `tuf-core`, `tuf-repository`, `tuf-client`, `tuf-hackage` | never run against real Hackage; interoperability with python-tuf metadata untested |
| module graph | `../ghc-make-deps`, bundled in `latti` as the discovery edge on a dynamic GHC 9.12 (`DESIGN.md` §10) | `MIN_VERSION_ghc` for more versions than `^>= 9.12`; a static build; the JSON read at M0 |
| persistent worker | not checked out; MercuryTechnologies/ghc-persistent-worker: a frontend plugin serving compile requests over stdin/stdout, plus a Unix-socket orchestrator and client we will not use | a client for the plugin protocol and a pool |
| `Setup` driving | `../build-env`, a reference for computing, fetching and building a plan into a package database through `Setup` | our own driver for Setup mode |
| prototype `latti` | `latti/` in this repository | carries Cabal's build code as source (`DESIGN.md` §17); one `ghc --make` compile per workspace component, not per module; no store: every unit builds under the project's build directory, `.latti/build/` |

## 2. Pieces to build

Numbered for reference; the order here is not the build order (see §3).
Where part of a piece exists, the item says so and lists what is left.

- [ ] **1. Build engine.** The à la carte core (`DESIGN.md` §11).
  `latti-engine` has the suspending parallel scheduler, the
  constructive-trace rebuilder with the two-step lookup in the store for
  inputs discovered after an action runs (Template Haskell's dependent
  files, from the `.hi` usages), multi-output actions, error propagation
  and persistent traces, and planning tasks with their runner
  (`DESIGN.md` §11, "Planning tasks"). Left: typed keys, monadic tasks
  bounded per unit, the traces and kept values of planning tasks, the
  content-addressed output store, self-tracking, cancellation, and a
  digest per path kind (an interface by its ABI hash).
- [ ] **2. Toolchain layer.** GHC discovery and fingerprinting via `ghc
  --info`; one-shot compile and link invocations through response files;
  package database writing; the mechanism that builds a GHC-side helper
  against the project GHC into the store (the plugin and the worker are
  the first two; `latti/` builds the plugin under the project's build
  directory). Designed for more than one compiler, implemented for GHC
  (`DESIGN.md` §10).
- [ ] **3. Module graph driver.** `latti/` builds the bundled dependency
  plugin against a dynamic GHC 9.12 and runs it as a workspace
  component's discovery edge, with `ghc -M` where it cannot run
  (`DESIGN.md` §10). Left: parse its JSON and emit a compile action per
  module. This is the one dynamic output (`DESIGN.md` §8).
- [ ] **4. Worker pool.** Client for the worker plugin's stdin/stdout
  protocol, pool sizing, one worker pool per toolchain, one-shot fallback.
- [ ] **5. Package sources.** Local paths; git; tarball URLs; the Hackage
  index over `haskell-tuf`; later Stackage snapshots in their native form.
  Tarball fetching and hashing. The ordered source list with shadowing
  (`DESIGN.md` §5).
- [ ] **6. Solver integration.** `latti/` resolves with `pubgrub-hs`, for
  the host platform: flags as decision variables, `build-tool-depends` and
  `setup-depends` as solves of their own, the lock as the plan's committed
  subset, read and written, and `--locked`. Left: public sublibraries,
  ordered sources, and one resolution for every declared platform with
  buildability on each as a constraint (`DESIGN.md` §5). Output is the
  resolved plan, from which piece 7 configures the target graph.
- [ ] **7. Project and target graph.** `latti/` reads `packages:` (paths
  and `hackage:NAME[@VERSION]`), `with-compiler:`, `constraints:` and
  `allow-newer:` (`Latti.ProjectFile`), as planning tasks
  (`Latti.Workspace`), resolves conditionals into configured units,
  computes the edges, and resolves target patterns (`Latti.Targets`).
  Left: the stages after the first as planning tasks ("Planning in the
  engine"); the git and tarball entry schemes in
  `packages:` (fetched by piece 5), `dependencies:`, `allow-older:`, and
  the field narrowing the declared platforms (`DESIGN.md` §4).
- [ ] **8. Setup mode, the configure action, `latti-hooks`.** Setup mode,
  for Custom: compile `Setup.hs` against Cabal from the store; drive
  configure, build, copy, register with our component and unit ids, one
  component at a time when that Cabal is 2.0 or newer (`DESIGN.md` §3,
  "The Setup contract"); read outputs only from `copy` and `register`.
  The configure action, for Configure: run the script with the closure's
  include and library directories, merge `.buildinfo` (`DESIGN.md` §3);
  `latti/` runs it for `network`, which its own closure contains.
  `latti-hooks` and its protocol, for Hooks, when a Hooks package appears
  in a real plan.
- [ ] **9. Environment and `latti run`.** `latti/` has `latti run`'s
  command resolution, PATH and variable assembly, spawn and exit status
  (`DESIGN.md` §13), over an environment file under `.latti/`. Left:
  environments as store outputs named by their contents (`DESIGN.md` §9):
  a package database pointing into the store, a GHC environment file
  exposing the workspace libraries, the direct dependencies of every
  workspace component, `dependencies:` and `--with` packages, hard-linked
  binaries; one per invocation shape (an executable's closure, the whole
  workspace, plus `--with`); the spawn with a lease.
- [ ] **10. CLI.** `latti/` has `build`, `test`, `run`, `plan` with
  `--format json` and `--format ninja`, and `--message-format json`
  (`DESIGN.md` §13). Left: `tree`, `why`, output rendering.
- [ ] **11. Repository layout and CI.** `latti-engine` is a package of its
  own. Left: the toolchain layer, sources and the CLI as packages in this
  repository (the solver stays in its own repository until its interface
  settles), and the Windows CI that builds with latti: CI builds and runs
  `cabal test all` on Windows, but neither the bootstrap nor
  `latti-projects` runs there ("The Windows export").

## 3. Milestones

Each milestone names what it proves and when it is done. The work in
`latti/` under "Before M0" comes first. Its sections are in order, and
so are the items of a section: an item needs nothing that comes after
it. Where an item waits for something outside this file, or holds
nothing up, its section says so.

The order puts first the changes that other work is written against: a
type every later item holds, the shape of the graph between units, the
unit that analysis reads, the tasks planning is made of. Done late, each
is done over in whatever was built on the old shape. They are the first
three sections, and within them the items down to the one named:

1. The graph constructor: the two path types, the unit edges made
   through the constructor, and what a dependent reads of a unit.
2. Planning in the engine: Lattice's own configured unit, then the
   stages as tasks, with their traces.
3. The dependency plugin: what it reports of a module's imports from
   other units, which M0's per-module split reads, and its static build,
   which M0 needs on Windows.

What comes after in those sections, and the four sections after them,
holds nothing of that up. It is work that stays the same size whenever
it is done: a rendering, a check, a measurement, a feature on top. It
goes on beside the first three sections, and is taken in the order
given unless a machine or a need puts one at hand.

### Before M0: the graph constructor in `latti/`

Partial in `DESIGN.md` §8: a unit's analysis makes its nodes through an
eDSL that declares outputs, binds them and hands back artifacts, instead
of building the IR by hand; the departure is in §17. It comes before the
per-module split because the split multiplies the places where a
consumer recomputes a producer's path. A component's nodes and the
graph's edges are made through it (`Latti.Analysis.Graph`), with rooted
paths (`Latti.Path`) and commands as values (`Latti.Cmd`); the unit
edges are not.

Each item is one or more commits that build and pass `cabal test all`
and `latti-projects`. For "`OsPath` in the two path types", "The units
through it" and "The preprocessors' invocations as commands" the oracle
is that nothing moves: `latti plan --format json` and the Ninja export
are byte-identical on the `latti-projects` fixtures, and `mise run
bootstrap-check` passes; the coarse wiring (every compile reads every
preprocessed and generated module of its component) is reproduced
exactly, and tightened only by the split. A difference in the export is
a finding to explain, not to accept.

The section comes first because the executor and planning build on its
paths: "`OsPath` in the two path types" changes the engine's path, which
the engine's no-op check and the traces of planning tasks then hold.
Its first three items are the ones other sections wait for: the path
types, the unit edges, which a unit's analysis as a task is made of, and
what a dependent reads of a unit, which decides the export that every
later item is checked against and the edges M0's split adds to. Of the
two after them, the first holds up one item of "text and order", and the
second nothing. "Rooted paths in the rest of `Latti.*`" waits for the
store's
relocatability (`DESIGN.md` §16, item 5), which decides the engine's
keys, and holds up only "The build graph kept in the engine's form".
The three items after it hold nothing up.

- [ ] **`OsPath` in the two path types** (`DESIGN.md` §14, *Paths, text
  and order*). `Latti.Path`'s segments become `OsString`s and `resolve`
  gives an `OsPath`. `Latti.Engine.Path` becomes a newtype over
  `OsPath`, in place of its own UTF-8 of a `FilePath`; `latti-engine`'s
  rules, digests and traces take it, and reach the file system through
  `System.Directory.OsPath` and `System.File.OsPath`. Literals are made
  with `unsafeEncodeUtf`, and `filepath`'s lower bound rises to a
  version that has it. Where the
  export or a trace took its order from the order of paths, the order is
  stated. It comes first so that every item below makes paths of the
  type that stays; until its own item, a caller converts at the call.
- [ ] **The units through it.** Providers carry artifacts (the db stamp,
  the interface and library directories, a Configure unit's
  `.buildinfo`), with their paths rooted, and `ctxImplicit` and
  `ctxOrderOnly` go. The unit edges (fetch, unpack, configure, the Setup
  phases, registration, the test runs) and the helpers' edges are made
  in the monad. The configure edge's extra outputs are declared: the
  files under the unit's directory that the analysis-time run of the
  script wrote, in place of what the components read there that no edge
  writes.
- [ ] **What a dependent reads of a unit** (`DESIGN.md` §8; the
  departure is in §17). After "The units through it", whose unit edges
  it changes. Unlike the items above it moves the export, which is
  committed again with each step; the oracle is that `ninja` and `latti
  build` still build every `latti-projects` fixture and this repository
  from it, and that `mise run bootstrap-check` passes. Each step its own
  commit:
  - The register edge reads the record alone, and a stamp edge per
    unit, after its links and installs, takes `package.db.stamp`'s
    readers. Every dependent still reads a stamp, so nothing else
    moves.
  - A closure edge per component: the response file of the closure's
    `-package-db` and `-package-id` arguments and the stamp of its
    records, read by the component's module graph, compiles and links
    in place of the records and of the arguments in each edge's own
    response file.
  - The module graph's edge reads the closure edge's outputs and no
    unit's stamp, so a workspace's module graphs are extracted before
    anything compiles. A `latti-projects` case: with a dependency's
    compile made to fail, its dependent's module graph is still written.
  - A link reads the libraries of its closure.

  A workspace component's `--make` node reads its closure whole, as a
  dependency's does. The per-module split (M0) is what gives a module's
  compile the interfaces it imports from other units, and the stamps
  only when it runs splices; it reads them from the plugin's JSON
  ("Imports from other units, and splices", below).
- [ ] **The preprocessors' invocations as commands.** They are text,
  built in the vendored `Distribution.Simple.PreProcess`. As commands,
  they let the Ninja renderer stop searching a preprocessor's arguments
  for the root; it then searches only the Setup and configure arguments,
  which are absolute by contract.
- [ ] **Discovery files checked.** The executor refuses a path in a
  discovery edge's file that is neither a declared artifact nor a
  source, which it takes for a source today: a path under an output
  directory that no node writes. The export is unaffected. A case in the
  engine's suite over a toy graph shows the error.
- [ ] **Rooted paths in the rest of `Latti.*`** (CLAUDE.md, "Paths carry
  their root"). The analysis makes rooted paths itself, in place of
  `componentNodes` rooting where it enters each path of a step that the
  constructor is given, from the unit's own roots (`rootStepPath`), and
  making the others absolute (`stepFilePath`), and of `rootGraph`
  rooting every path
  of the graph for the Ninja export by the deepest root it lies under
  (`rootIn`), because Cabal's code names the unit's build directory
  relative to the package, like its sources. The inventory (`Latti.Analysis.Sources`)
  leaves `SymbolicPath` with it; its reader is the vendored code, which
  would only turn rooted paths back. The other modules that hold a
  `FilePath` past the boundary: `Latti.Build`'s interpreter,
  `Latti.ConcretePlan`, `Latti.Toolchain`, `Latti.Locking`,
  `Latti.Depfile`. A module that moves holds no `FilePath` afterwards
  (`DESIGN.md` §14): rooted paths within, and an `OsPath` where it meets
  the file system. With them go the paths edited as `String`s
  (`Latti.Plan`'s `relativeOrSame`, which strips the root and a `/`; the
  prefix tests of `Latti.Export`; "is under" in `Latti.Export`,
  `Latti.Run` and `Latti.Path`); `Latti.Depfile` reading the bytes of
  the files GHC writes paths in, of which `Latti.Build` decodes a
  makefile by the locale and an interface dump as UTF-8; and
  `Latti.Lock`'s `SourcePath`, a path as written,
  with `/` on every platform, and not a path of the platform.
  `latti-hackage`'s store moves with `pubgrub-hs`'s copy, which it is
  kept in step with. And `latti-engine`, whose rules and traces key
  absolute paths: rooted keys would make a trace independent of
  where the project and the build directory are, which the store's
  relocatability (`DESIGN.md` §16, item 5) wants; whether the engine
  takes the root type as a parameter is decided there.
- [ ] **The inherited code's paths as `OsPath`** (`DESIGN.md` §14, §17).
  The `Distribution.*` modules in `latti/` name `FilePath` in 52 of
  their 134 modules and `SymbolicPath` in 26. They move to `OsPath` as
  `Latti.*` does, from the modules `Latti.*` calls inwards, rather than
  staying on `FilePath` behind a conversion. What stays is what
  `Cabal-syntax`'s types hold, `SymbolicPath` and the description's
  fields, converted where each is read.
- [ ] **Inputs from the command.** Collect an action's inputs from its
  command rather than checking them (`DESIGN.md` §8, *commands are
  values*, *Later*).
- [ ] **Typed artifacts** (interface, object, db), if the untyped ones
  let a wrong kind through.

### Before M0: planning in the engine in `latti/`

Partial in `DESIGN.md` §8 and §11 ("Planning tasks"): planning is tasks
in the engine, in four stages, and the departure is in §17. It lands
stage by stage, as the inherited code of a stage is replaced by
Lattice's own, written as tasks; a stage is not wrapped in a task while
its code still reads the file system by itself. `latti-engine` has the
task layer (`Latti.Engine.Task`): keys, inputs, a task as rounds of
declared needs, and a runner that claims or waits for a key and fetches
a round concurrently, with no trace and no kept value. The first stage's
reading, the project file and the workspace `.cabal` files, is tasks
(`Latti.Workspace`).

Each item but the last leaves the exports byte-identical (`mise run
export-diff`), and is measured as the engine's check is ("The engine's
no-op check", below). The share is of the allocation of a no-op `latti
build`. Of the graph
constructor's items, above, "Traces and kept values", the oracle and
"The lock and the toolchain as inputs" need "`OsPath` in the
two path types", so that a file input's key and what the traces keep
are of the path type that stays (`Latti.Engine.Task` reads its inputs
by `FilePath`); a unit's analysis needs "The units through it"; and the
build graph needs "Rooted paths in the rest of `Latti.*`", and waits
with it.

Lattice's own configured unit comes first, before any trace: it is
plain code, a function of the resolved plan and the configured package
models, and needs no task to be written. Everything that reads a unit
is written against it, the analysis, the session and the stages below
as tasks, so each is written once, and it takes the place of the
inherited planner's node. The stages are then wrapped as tasks in their
own order, each needing the one before it to be a task.

- [ ] **Lattice's own configured unit**, made from the resolved plan and
  the configured package model, in place of
  `ElaboratedConfiguredPackage`: the planner configures every package
  with the model, but still builds each node with `ProjectPlanning`'s
  elaboration (the component graph, Cabal's Backpack configure and
  linking) over the `PackageDescription` rendered from it (`DESIGN.md`
  §17). The unit ids stay exactly as they are. It holds its modules,
  sources and options as data, with rooted paths (`DESIGN.md` §8): the
  analysis renders each command from it, in place of a `GhcOptions`
  made for each action, and the session's unit files (step 5, below)
  are rendered from the same value. It is also what the target-level
  record would print (`DESIGN.md` §16, item 19), which is not built
  here.
- [ ] **Traces and kept values.** A verifying trace per task: round by
  round, the keys it fetched with the digests of their values, and the
  digest of its own value; a trace that stands gives the value's digest
  without computing it. A value is serialised by its key's codec,
  hashed in that form and kept by key and digests, in the engine's
  database until its format is settled (`DESIGN.md` §16, item 10); a
  key without a codec computes every run. A file input digests from the
  engine's stamp cache, without being read. `latti`'s own version is an
  input of every task. The engine's suite, over a toy set of keys: a
  second run computes nothing; an edit computes again what it reaches
  and nothing else; a task that computes the same value stops its
  dependents; a file that appears where one was looked for is seen.
- [ ] **The oracle in `latti-projects`.** After an edit to each kind of
  input that planning reads through the engine, the plan the engine
  brought up to date and a plan made with no traces write the same JSON
  and Ninja exports. It starts with the project file and a workspace
  `.cabal` file, and every item below that makes a stage a task adds its
  inputs: the lock, the compiler, a source added where a module is
  looked for.
- [ ] **The lock and the toolchain as inputs.** The lock read
  as an input. The toolchain's probe as an input digested by the
  installation's fingerprint, in place of `Latti.Toolchain`'s memo and
  its file: a no-op `latti build` once probed the toolchain again,
  rewriting `.latti/cache/toolchain` and opening about 5,400 files
  instead of about 290, because the memo is probed again when any
  directory on `PATH` changes, and which stamp changed is not known; a
  trace names the input that changed. The registers: the compiler the
  command line or the project file names, the target platform, the
  flags, the profile.
- [ ] **Resolution as a task** (`DESIGN.md` §8), between the workspace
  and the configured target graph: its value is what the lock records,
  read from the lock when it fits (`Latti.LockedPlan`) and solved
  otherwise (`Latti.Solve`), with the index entries it reads as inputs
  in place of the inherited `IndexUtils`. The lock is written from the
  value by the command, not by the task.
- [ ] **The configured target graph as a task**, over Lattice's own
  configured unit, above, in place of `ProjectPlanning`'s: a tenth for
  resolving and elaborating, a twelfth for Cabal's `LocalBuildInfo`. Its
  value is the configured units and their
  edges, and it reads the resolution, the registers and the models of
  the pinned revisions. Reading the pinned `.cabal` files is a fortieth,
  the package model parsing them: a pinned revision's model is a
  function of its hash, and storing it in the derived index
  (`DESIGN.md` §16, item 18) parses none.
- [ ] **A unit's analysis as a task.** The inventory of a component's
  sources (`Latti.Analysis.Sources`) from the listings of its source
  directories, as inputs, in place of a `doesFileExist` per candidate:
  the planner looks 6,155 module files up for `latti:exe:latti`, 5,394
  of which find nothing. The other reads of an analysis as inputs: an
  `.hsc` source's text for `#def`, `Setup.hs` or `Setup.lhs`, what
  `pkg-config` says. One task per configured unit, its value the unit's
  provider and actions, so that units that do not depend on each other
  are analysed in parallel; its function is the one step 3 of the
  session, below, factors out of `Latti.Export.inLibraryGraph`. A
  Configure unit is the exception: its script runs while the graph is
  made (`DESIGN.md` §17), which no task can do. It stays outside the
  tasks until its provider carries the `.buildinfo` as an artifact
  (`DESIGN.md` §8) or programs at analysis time are settled (§16,
  item 4).
- [ ] **The build graph kept in the engine's form.** The last stage's
  value is the graph as the engine holds it, in `Path` form with its
  command digests, so that a no-op run checks planning's inputs, reads
  that one value and runs the engine's check, and plans nothing. A
  graph stored with `String` paths is not it: decoding one costs a
  fifth to a third of planning it. "Rooted paths in the rest of
  `Latti.*`" of the graph constructor, above, a fifteenth, decides the
  form with the store's relocatability.
- [ ] **The export plans itself again.** `build.ninja` gets a generator
  rule that runs `latti plan --format ninja`, with a dependency file of
  planning's inputs, so that an export follows its project without the
  fixpoint check of `mise run bootstrap-check` being the only guard.

### Before M0: the dependency plugin in `latti/`

The discovery edge runs the bundled dependency plugin in place of `ghc
-M` where the compiler can run it: GHC 9.12, dynamic (`DESIGN.md` §10;
the departures are in §17). Reading the plugin's JSON is M0's, and M0's
split needs the first item for a component with dependencies, and the
second on Windows, where the usual GHC is static. The other two hold
nothing up.

- [ ] **Imports from other units, and splices** (`DESIGN.md` §10). The
  JSON names, per module, the modules of other units it imports, with
  the interface each is read from, and whether `TemplateHaskell` or
  `QuasiQuotes` is on for it. Its `packages` field is empty for a
  module that imports a package of which only the record exists. The
  `ghc -M` fallback passes `-include-pkg-deps` for the first, and has
  every module run splices. Needed by the per-module split (M0) for a
  component with dependencies ("What a dependent reads of a unit",
  above).
- [ ] **The static build**, for Windows.
- [ ] **More GHC versions.** The `MIN_VERSION_ghc` range in the plugin's
  source, and the CI that compiles it per GHC.
- [ ] **The plugin in the store**, in place of
  `.latti/helpers/latti-make-deps/`.

### Before M0: the action graph and self-hosting in `latti/`

`latti plan` exports the plan's action graph as JSON and as Ninja
(`DESIGN.md` §8, §13), and latti bootstraps from the committed export on
Linux; the `bootstrap` job checks on every pull request and push to
main that the bootstrapped latti writes the export back unchanged.

The one item left needs a Windows machine, holds nothing up, and goes on
beside the rest; its last part waits for universal resolution (M3). It
is the first of the sections beside the others because what it finds
costs more the later it is found (`DESIGN.md` §16, item 13).

- [ ] **The Windows export.** latti's own export builds on Windows with
  `ninja`, from a lock solved there (`DESIGN.md` §13, "The Windows
  rendering"). Left, on a Windows machine with GHC, `ninja` and an MSYS
  `sh`:
  - `latti-projects` there: every fixture exported, built and tested
    with `ninja`, which is what checks the rendering of a Setup-mode
    unit, a Hooks unit, a preprocessor's data directory and a test run.
  - `latti build`, the engine's own run of the graph, which has not
    been run on Windows at all.
  - `bootstrap.sh`, `export.sh` and `check.sh` under an MSYS `sh`.
  - The committed export and its job in the `bootstrap` workflow. The
    export is made with `--locked`, and `latti.lock` covers the host's
    platform only, so this waits for a lock that covers Windows
    (`DESIGN.md` §5, universal resolution; §16, item 2): on Windows
    the plan adds `temporary` and `zlib-clib`.

  Done when the workflow's fixpoint check passes on Windows
  (`DESIGN.md` §14).

### Before M0: the executor in `latti/`

`latti build` runs the exported action graph through `latti-engine`
(`DESIGN.md` §8, §11), in place of cabal-install's builder and file
monitors. Neither item changes a shape that other work holds: the first
adds edges, and the second makes the engine's check cheaper, with one
part that waits for "`OsPath` in the two path types", above.

- [ ] **The rest of a test run.** The package log of a test run and the
  `hpc markup` report, which cabal-install's test phase wrote, as edges.
- [ ] **The engine's no-op check** (`DESIGN.md` §8, §11; the departure
  is in §17). In this repository a no-op build
  takes about 0.7 s and 1.3 GB for `latti build latti:exe:latti`, and
  1.4 s and 2.6 GB for `latti build`, every workspace component; most
  of it is planning ("Planning in the engine", above), and a quarter of
  the allocation of a no-op `latti build` is the engine's check: reading
  the traces, a twentieth; making the engine's graph, a twelfth;
  checking it, a tenth. Planning aside, a no-op of `latti:exe:latti`
  computes about 0.2 s in the engine, and of the workspace about 0.5 s;
  Ninja parses the bootstrap export, loads its log and stats its files
  in about 50 ms. Each item is measured after it lands, with both
  commands, by instructions (`perf stat -e instructions:u`) and by
  allocation: over ten runs a no-op `latti build` takes from 1.2 s to
  2.0 s here, and its instructions vary by a hundredth of a percent.
  Each its own commit:
  - Each file stamped once a run, with one call: `fileDigest` reads a
    file's modification time and its size apart, and remembers
    neither, 18,406 stats over 9,848 paths for `latti:exe:latti`,
    where Ninja makes 4,305.
  - Commands digested without rendering each as a `String`: a
    twenty-fifth.
  - The graph in the engine's `Path` from the analysis on, in place of
    `FilePath`s converted for the engine every run.
  - Each path stored once in the traces: paths are 11.6 MB of their
    17 MB, of which 1.0 MB distinct.

  What remains is the walk of each component's source directories for
  its inputs, 484 directory reads and 1,072 stats for
  `latti:exe:latti`. The planner reads the same directories for its
  inventory ("A unit's analysis as a task", above), and one listing is
  to serve both.

### Before M0: the session, `latti repl` and the editor helper in `latti/`

A draft. Open in `DESIGN.md` §13, after the experiments recorded
there: a multiple-home-unit session made from the plan, `latti repl` and
`latti ide hie-bios` as its two consumers. The prototype's inherited code
stays as it is where the session can use it; everything new is
`Latti.*`. Each step is one or more commits that build and pass `cabal
test all`, `latti-projects` and `mise run bootstrap-check`; a step that
adds modules to `latti.cabal` rewrites the bootstrap export in the same
commit, since the module list is in the plan. Nothing changes what
`latti build` produces, except step 1, which makes it wait for another
latti on the same project.

It holds nothing up, and meets the sections above in two places. Step
3's function is the one "A unit's analysis as a task" is made of,
whichever lands first. Step 5's unit files are rendered from the
compile step's `GhcOptions`, and from Lattice's own configured unit once
that item has landed (`DESIGN.md` §8, §13).

**What exists.** The compile of a component is data: the `Compile` step
of `Latti.Action` holds its command, rendered from the `GhcOptions` of
`Latti.Analysis.GhcStep.GhcStep`, made by
`Latti.Analysis.Component.componentActions` from the unit's options
(`Latti.Analysis.UnitOptions.unitOptions`), its projected
`LocalBuildInfo` (`Latti.Provider.localBuildInfo`) and the inventory of
its sources (`Latti.Analysis.Sources.inventory`). One caller makes that
list, `Latti.Export.inLibraryGraph`, from the unit record; `latti build`
runs the graph the export makes. The inherited `GhcOptions` has
`ghcOptUnitFiles` (`-unit @file`) and the Backpack fields, and lacks
`-working-dir`, `-this-package-name`, `-hidden-module` and
`-reexported-module`. `Latti.Run` has the spawn, the exit status and the
environment file a fallback needs. Two latti processes on one project
are not serialised: nothing locks `.latti/`.

- [ ] **0. Questions left open by the experiments** (scratch, no code in
  the repository; a day). Each answer goes into `DESIGN.md` §13, and
  steps 4 to 6 follow it. With hand-made unit files, as in the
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

- [ ] **1. A lock on the project's build directory.** `latti` takes an
  exclusive lock on a file in `.latti/` for as long as it plans or
  builds, and says so when it waits ("Waiting for another latti on this
  project"), as cargo does on its build directory. An editor runs the
  helper while the user runs `latti build`; without the lock both build
  the same unit into the same directory. `GHC.IO.Handle.Lock` (`hLock`)
  in `base` works on Windows too. `latti run` holds it while it builds,
  not while the program runs. Every command but `update` takes it: even
  a dry run writes `plan.json`, and `latti plan` unpacks sources, so no
  command only reads; the traces and kept values of planning tasks are
  written by every command too. A decision of its own: recorded in `DESIGN.md` §9
  before the code, with the store's locking in mind (the store will need
  one per output, not per project).

- [ ] **2. The missing GHC flags.** `GhcOptions` gains
  `ghcOptWorkingDir`, `ghcOptThisPackageName`, `ghcOptHiddenModules` and
  `ghcOptReexportedModules`, rendered by `ghcArgs` for GHC 9.4 and later.
  A test in `cabal test` renders each and checks the arguments. Nothing
  sets them yet. Response-file quoting: a unit file is a response file,
  so arguments go through the response-file escaping of
  `Latti.ResponseFile` (`escapeResponseFileArg`), with a test for a path with
  a space, which every Windows home directory with a full name has.

- [ ] **3. One function from a unit to its components' actions.** Factor
  out of `Latti.Export.inLibraryGraph` the function from a concrete
  in-library unit, its providers and its programs to the
  `LocalBuildInfo` (with the configure action's `.buildinfo` merged for
  a Configure unit) and the unit's options, and per component, in build order, its
  `TargetInfo`, inventory and actions. The export, and through it the
  build, and the session (step 5) call it. A refactor: the export of this
  repository and of every fixture is unchanged, which `bootstrap-check`
  and `latti-projects` show.

- [ ] **4. `Latti.Session.Select`: the home units.** A pure function over
  the plan's unit graph (an adjacency map and what each unit is, so that
  its tests need no plan): given the requested components, the home
  units by GHC's closure rule (every unit on a path between two home
  units is home), and the reasons a session cannot be made, each naming
  the unit:
  - a unit the rule makes home that has no actions: a pre-existing unit
    of the compiler's db, or a Custom or Hooks package, which builds
    through its Setup executable. Such a package of the project is built
    like a dependency instead, and its own files get no flags (step 6
    says so to the editor);
  - for `repl` only, an instantiation of an indefinite unit (code
    generation fails, `DESIGN.md` §13).

  The requested components: for the helper, every component of every
  project package that builds in-library, test suites and benchmarks
  included (`DESIGN.md` §6); for `repl`, its targets. A unit from a
  repository the rule makes home is shown in the plan printout as such
  ("home: depends on `text`, which is a project package"). Tests: the `p
  → q → r` example of GHC's guide, a project override with dependents
  from a repository, a Custom package on a path between two home units,
  Backpack.

- [ ] **5. `Latti.Session`: the session made and written.** From the plan
  and the home units:
  1. *Build what is not home.* The direct non-home dependencies of the
     home units, libraries and `build-tool-depends` executables, are the
     targets of `buildSelected`, unchanged: by the closure rule their
     closure contains no home unit. A unit from a repository that is
     home has its sources fetched and unpacked
     (`Latti.Build.ensureSources`).
  2. *Prepare each home unit.* Step 3's function, then every action
     before the component's `Compile` (autogen, preprocessing, the
     `.hs-boot` copies), run through `latti-engine` as
     `latti build` runs them, and the extra sources as step 0 found they
     must be. Nothing is compiled. Every step is the build's own action,
     so the rebuilder that skips a preprocessed module that is up to date
     applies.
  3. *The unit file.* The `Compile` step's `GhcOptions` (the
     `GhcStep`'s, before it is rendered) with the mode, the output
     directories, the way and its suffixes, the optimisation level, the
     job count and the verbosity removed; `-working-dir` the unit's
     package directory; `-this-package-name` the package name the unit's
     provider registers (for a sublibrary, as its record names it, which
     step 0 or a fixture settles); `-hidden-module` for each module a
     library does not expose, `other-modules` and autogen modules among
     them, and `-reexported-module` for each reexport; the package-db
     stack without any home unit's own db. Rendered, escaped, and written
     to `.latti/cache/session/` under its digest, so an unchanged
     session is the same files.
  4. *The checks.* One way for the session: the interpreter's, with the
     dependencies built in it (step 0's last question).

  The result, `Session`, is the home units, in order, with their unit
  files, and for each source file of a home component, the unit it
  belongs to. `latti plan` gains nothing: the session is not an action
  graph.

- [ ] **6. `latti ide hie-bios [FILE]`.** A new command group, `ide`, with
  one command, following `cli-guidelines`. The file is `HIE_BIOS_ARG`,
  else the argument; the arguments go to `HIE_BIOS_OUTPUT`, else to
  standard output; the dependencies (every project `.cabal` file,
  `cabal.project`, `latti.lock`) go to `HIE_BIOS_DEPS` when it is set,
  written before planning, so that a `.cabal` file that fails to parse
  is still watched; they are the inputs of planning's first two stages
  ("Planning in the engine"), and come from there once those are
  tasks. Messages go to standard error, which HLS logs. The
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
  - any other file: what step 0 found. Either the session, or the `latti
    run ghci` environment as flags (the environment file's dbs and
    `-package-id`s), with the file as the target.

  With GHC before 9.4 the answer is the owning component's flags alone.
  The repository's `README.md` gains the `hie.yaml`, and the `with-ghc:`
  line a project with `with-compiler:` needs. `latti ide init`, which
  would write that file, waits until the two lines prove too few.

- [ ] **7. `latti repl [TARGET...]`.** Targets as `build` takes them; with
  none, the package in the current directory, its library first, as
  `latti run` picks its program. Build the session for those components
  (step 5), then run `ghc --interactive` with the unit files, the first
  target's unit last, since GHCi makes the last `-unit` the active one.
  An instantiation of an indefinite unit is refused, naming it. The
  spawn, the Ctrl-C handling and the exit status are `latti run`'s,
  moved into one function both use. With GHC before 9.4, the first
  target alone, with its flags.

- [ ] **8. Tests.** `cabal test`: step 2's rendering and step 4's
  selection. `latti-projects`:
  - `with-split`: `latti ide hie-bios` on a library module, the test
    suite's main and the executable's main gives one session; `ghc
    --make -fno-code` with those arguments succeeds; an edit to the
    library that breaks the test suite fails that compile with nothing
    rebuilt; a module the test suite imports from the library's
    `other-modules` fails, as it fails `latti build`; `latti repl` with
    a script on standard input evaluates a library function and exits
    with ghci's status;
  - `configure`: the session sees what the `.buildinfo` adds;
  - `custom` and `hooks`: `Setup.hs` and `SetupHooks.hs` get flags that
    typecheck them; a file of the package's library gets step 6's error;
  - `backpack`: the helper's session typechecks; `latti repl` refuses,
    naming the instantiation;
  - a new fixture, `multi`: two packages, one importing the other with
    `PackageImports`, a sublibrary, `reexported-modules`, a C source,
    and Template Haskell that crosses units;
  - a new fixture for the closure rule: a project package that overrides
    a Hackage package another dependency of the project depends on, so
    the session makes that dependency home.

  A local script, `harness/hls-session` (not CI, like the harnesses),
  runs `haskell-language-server` headless over a fixture and over this
  repository with `hie.yaml` pointing at the helper, and checks that
  every file loads.

- [ ] **9. Dogfooding and documentation.** This repository gets a
  `hie.yaml` using the helper, once step 8 passes on it.
  `latti/README.md` lists the two commands with their departures from
  `DESIGN.md`, and the session's place among the build directory's
  caches. If the user agrees, the `DESIGN.md` §13 entry moves from
  open to implemented. The Windows VM runs step 8's fixtures once it has
  GHC; `-working-dir` with drive letters and the `shell:` form under
  `cmd.exe` are what is untested there.

The session is a consumer of the plan and the actions, so M0 changes its
internals and not its interface: once the engine schedules modules,
"every action before the compile" becomes "every action the home units'
module compiles depend on", and the unit files stay as they are.

### Before M0: text and order in `latti/`

Text has four types by what it is, independent errors accumulate in a
`Validation`, and no order comes from a map's keys unless the code says
so (`DESIGN.md` §14, *Paths, text and order*; the
departure is in §17). The items are independent of each other, and none
changes an export.

- [ ] **Terminal text as `Text`.** `Latti.Process` decodes a line of a
  process's output to `Text` and unpacks it to a `String`, which
  `Latti.Console` and `Latti.Logger` pack again to render. A message, a
  status and a line are `Text` from where they are made.
- [ ] **Arguments and the environment as `OsString`s.** `Latti.Cmd`'s
  text pieces, and the arguments and environment of `Latti.Invocation`
  and `Latti.Run`; a `String` only in `Latti.Process`, where `process`
  takes one. After "The preprocessors' invocations as commands".
- [ ] **Files written whole as builders.** The Ninja export, which makes
  `build.ninja` as a list of `String`s (`Latti.Export.Ninja`); the
  generated modules and `cabal_macros.h` (`Latti.Analysis.Autogen`);
  response files; and JSON, in place of cabal-install's `String` encoder
  (`Distribution.Client.Utils.Json`).
- [ ] **Values with a type.** A fetch's hash as `Latti.Lock`'s `Sha256`
  (`fetchSha256`); a git commit and a URL; a program's name
  (`unitProgramPaths`, `keyProgramPaths`, `graphPrograms`); an edge's
  rule as a sum type, in place of `Latti.Build` telling a failed
  configure from a failed test by the rule's name and the start of its
  description.
- [ ] **Errors with a type.** `Latti.Solve`, `Latti.LockedPlan`,
  `Latti.Analysis`, `Latti.Targets`, `Latti.Locking` and the package
  model's parser return `Either String`. Each gets an error type and one
  renderer, as `ProjectFileError`, `LockError` and `AnalysisError` have.
- [ ] **Errors accumulated in a `Validation`.** `Validation (NonEmpty e)`
  from `Latti.Package.Validation`, with conversions to and from `Either`
  added to it, in place of `Either [e]`: `Latti.Lock`'s `Check`, an
  applicative of its own, and `parseLock`; `parseProjectFile`;
  `Latti.Targets`' `traverseCollect` and the selections;
  `Latti.LockedPlan`'s `collect` and its `Either [LockProblem]`;
  `runAnalysis`; and `Latti.Workspace` and `workspacePackage`, which
  turn the model's `Validation` back into an `Either` to keep it. Not
  `Latti.Engine.Rules`' cycle, a list that is one error, which gets a
  type.
- [ ] **Field values parsed from their bytes.** `Latti.Lock`,
  `Latti.ProjectFile` and `Latti.Targets` decode a value to a `String`
  to split it, each with a `splitOn` of its own. They parse the bytes,
  as `latti-package` does, where the value's type is Lattice's; a
  `Cabal-syntax` type is still read through its `Parsec` class, from a
  `String`.
- [ ] **Orders stated.** Every place an export, the lock, a digest or a
  message takes its order from the keys of a map or a set is found. It
  sorts by a comparison it names, or a comment says that the keys' order
  is the one wanted and why.
- [ ] **The check.** CI refuses `FilePath`, and an import of
  `System.FilePath`, `System.Directory` or `System.Process`, outside a
  listed set of modules in `Latti.*`, `latti-engine` and
  `latti-hackage`. The list starts as the modules that have them and
  shrinks as the items above and the path items land; what is left at
  the end is the modules that call a library taking a `String`.

### M0. Engine spike

**Proves** the primitives on real GHC output: dynamic output, early cutoff,
the content-addressed store, persistence of traces.

**Scope.** Compile a multi-module Haskell program with no package
dependencies beyond GHC's boot libraries, per module, through the engine.
The module graph comes from the plugin's JSON (piece 3, minimal); compiles
are one-shot `ghc -c` through response files (piece 2, minimal); outputs
land in a global store (piece 1). No `.cabal` reading, no linking beyond
one executable, no worker.

**Shape.** The engine is `latti-engine`, which runs the prototype's
action graph on a suspending scheduler (threads and STM) with
constructive traces that survive the process. M0 brings it to
`Build.System.cloudShake`'s shape: a `Key` GADT indexed by value type;
`Task` in the paper's form over `Monad`, here a lookup in the graph with
one monadic fetch for the discovery edge; a `Store` interface with the
content-addressed file area behind it, with values that are digests,
bytes in the store and materialisation a separate cheap step. It also
splits a workspace component's compile node per module, on the graph
constructor; a dependency keeps its `--make` node (`DESIGN.md` §10). The Ninja export of
the per-module plan (static compile edges, one dyndep edge per unit from
the plugin's JSON) is the oracle: the engine's build and the Ninja build
of one plan must agree.

- [ ] **Done when** the spike builds `latti-parsing` module by module,
  twice from two clones sharing one store, and the second build compiles
  nothing. Both runs on Linux and Windows.

**Questions it must answer.**

- How a file-valued key behaves: fetch returns a digest; the store holds
  the bytes; materialisation is separate.
- Whether the ABI hash in a `.hi` file gives early cutoff in practice:
  change a comment and nothing downstream runs; change a type and exactly
  the importers run.
- What multi-output looks like when GHC writes `.hi` and `.o` together, and
  whether "one module in all ways" is one action or several (`DESIGN.md`
  §16, item 9).
- What the trace database must store and how fast it must be, before
  choosing WiredTiger, SQLite or a plain log. `latti-engine` keeps an
  in-memory map serialised on exit; decide after measuring (`DESIGN.md`
  §16, item 10).
- Whether the module graph fits as one key whose value is the graph, or
  needs special treatment.
- Whether an action's key and a planning key (`Latti.Engine.Task`) are
  one `Key` type behind one scheduler and one `Store`, or two layers
  that share the trace database; a planning task that fetches an
  action's output (`DESIGN.md` §16, item 4) needs the first.
- How cancellation and error reporting flow through suspension.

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

- [ ] **Done when** `latti-parsing` builds and its golden suite passes
  under `latti`, with no `cabal` involved.

### M2. Dependencies from a snapshot

**Proves** package sources, the store for dependencies, the environment,
and `latti run` as `uv run`, without a solver.

**Scope.** `packages:` with paths and `hackage:NAME`; the Hackage index as a
source; a snapshot as the resolution (the degenerate case of `DESIGN.md`
§5); tarball fetch and hash; store packages built with the same engine;
`latti run ghci` seeing the environment, with `dependencies:` and `--with`
packages exposed and their executables on the PATH; the lease that keeps
an environment from collection while a command runs; the Windows library
path. Setup mode is not yet needed if the chosen test project avoids
Custom dependencies.

- [ ] **Done when** `cabal-parsing-description` builds under `latti`
  against a snapshot.

### M3. Solver and lock

**Proves** resolution, `latti.lock`, and explanations.

**Scope.** `latti/` resolves with `pubgrub-hs` for the host platform,
with flag search and build-tool and setup dependencies, writes and
honours `latti.lock`, takes `--locked`, and reports resolution errors as
PubGrub's proofs. M3 adds universal resolution over the declared
platforms, public sublibraries and ordered sources (piece 6), and `latti
why`. `allow-older:` and the field narrowing the declared platforms
join the project file.

- [ ] **Done when** a project with a real dependency conflict gets a
  readable proof, and a locked project builds identically on a second
  machine.

### M4. Worker, Setup mode, TUF

**Proves** the remaining infrastructure.

**Scope.** Worker pool (piece 4) with measured gain on a Template Haskell
heavy package; per-component Setup mode on a `cabal-doctest` package
(Custom, `DESIGN.md` §16 item 8); Hackage index through `haskell-tuf`
against the real repository.

- [ ] **Done when** a Custom package builds through per-component Setup
  mode, the worker beats one-shot on the chosen package, and the index
  updates through TUF.

### Across all milestones

- A milestone's done-when holds on Windows too, in CI; a Windows failure
  blocks the milestone.
- The CLI grows with each milestone rather than as a milestone of its own.
- `DESIGN.md` is updated when a milestone changes a decision or answers an
  open question.

## 4. Decisions the plan forces

- **Trace store backend** and **action granularity per module**
  (`DESIGN.md` §16, items 9 and 10) are answered by M0 rather than
  decided up front. The backend holds the kept values of planning tasks
  too.
- **Repository layout.** `latti-engine` is a package of its own; where the
  toolchain layer, sources and the CLI go is fixed at the start of M0.
- **Whether Lattice honours Hackage deprecations** (`preferred-versions`,
  `DESIGN.md` §16, item 16). The index reader parses them and
  `pubgrub-cabal` does not consult them; the modular solver read them as
  preferences. It is the one difference between the two on the `hls`
  harness: `open-browser` 0.4.0.0 for 0.3.0.1.
