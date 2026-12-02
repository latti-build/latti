# latti (prototype)

A command-line build tool built around cabal-install's planner,
`Distribution.Client.ProjectPlanning`, the parts of the `Cabal` library
latti's build runs, and the parts of `cabal-install-solver` the plan is
typed in. Everything else in those three packages is cut away or
replaced with something smaller. All of it is source in this package:
the only package of the Cabal family it depends on is `Cabal-syntax`.

This package is a **prototype**, and it contradicts several decisions in
[`DESIGN.md`](../DESIGN.md) on purpose:

- it carries the `Cabal` library's build code as source, and runs it, and
  the types of `cabal-install-solver`, which its plan is made of (§1, §7);
- it compiles each component with one `ghc --make` per way, workspace
  packages included (§10);
- every unit, workspace package or dependency, builds under the project's
  `.latti/` directory, and there is no store (§9).

Those decisions still stand. The package itself stays: its inherited code is
replaced piece by piece by Lattice's own `Latti.*` modules, and new pieces go
in as such modules ("Is it the design?", below). The inherited code is
not the design.

## Using it

```console
latti build [OPTIONS] [TARGET...]   # build; no targets = every component of every workspace package
latti test  [OPTIONS] [TARGET...]   # build and run test suites
latti run   [OPTIONS] [PROGRAM [ARGS...]]  # build what PROGRAM needs, then run it
latti plan  [OPTIONS] [TARGET...]   # write what build would run: --format json (stdout) or ninja (a directory)
latti lock  [OPTIONS]               # write latti.lock; build nothing
latti update                        # refresh the Hackage index
```

Targets are `PKG`, `PKG:lib`, `PKG:NAME` or `PKG:KIND:NAME`, with KIND one of
`lib`, `flib`, `exe`, `test`, `bench`. The options are `-q`, `-v`, `-vv`,
`-j[N]`, `-w PATH`, `--dry-run`, `--locked`, `--keep-going`, `--offline`,
`--color auto|always|never` and `--message-format json`. `latti --help`
lists them. Messages go to stderr, styled on a terminal (`DESIGN.md` §13,
"Terminal output"); `-q` keeps only warnings and errors, and quiets the tools too, `-v`
adds what latti is doing, and `-vv` also makes the tools verbose. With
`--message-format json` every message is one JSON object on stdout instead
(see [Logging](#logging)). While `build` or `test` runs on a terminal, the
bottom of the screen is a live area with the last lines of each running
GHC; a dependency's output goes to its log, and the end of that log is
printed if it fails.

**`latti run`** follows `DESIGN.md` §13. Options go before the program, and
everything after it is the program's. A program with a path separator runs
as it is; a name of a project executable, or a target naming an executable
or a test suite (`PKG:exe:NAME`, `PKG:test:NAME`), is that component, built
with its closure; anything else is looked up on the PATH, after building
the libraries and executables of every workspace package and the libraries
their test suites and benchmarks depend on. With no program, the only
executable of the package in the current directory runs, or else the only
one of the project. The program runs with the built executables first on
the PATH, `GHC_ENVIRONMENT` naming a package environment that exposes the
workspace packages' libraries and the direct dependencies of their
components and nothing else, and a `<pkg>_datadir` variable per package
with data files. latti's messages go
to standard error, none when there is nothing to build, and latti exits
with the program's status (128+N if signal N killed it). Departures from
`DESIGN.md`, until the §9 store exists: the environment file is written under
`.latti/cache/environments/`, named by its digest, and lists the
package db of every unit the plan built; nothing holds a lease on it;
there is no `--with`.

**The lock.** Planning without `latti.lock` in the project root runs the
solver and writes the lock. Planning with one does not solve: the plan is
built from the lock (`DESIGN.md` §5), at the lock's index state, so a
`latti update` changes nothing until the lock is deleted. The index state
may be any instant up to the newest entry of the local index, and the lock
keeps it as written; one past that is refused with a request to run
`latti update`, as cabal-install refuses such an `index-state`. A lock
that does
not fit the project (a dependency it lacks, a bound it breaks, another
compiler) is solved around: the solver holds every locked package at its
version and releases only those in its conflict set, and the lock is
rewritten with what moved. `--locked` fails instead of solving around the
lock or writing it; `--dry-run` only says what would change. Each tarball
is checked against the lock's hash before it is unpacked. The lock declares
only the platform latti runs on, since the solver resolves for that one
(`TASK-29`).

**`latti plan`** writes the action graph of the targets (`DESIGN.md` §8,
§13), without building: every unit's edges, from the fetch of its
tarball to the runs of its test suites, with their inputs and outputs as
files and their commands as programs with arguments. `--format json`,
the default, is `plan.json` with each unit's `edges`, on standard output
or in the file `-o` names, with absolute paths and the programs where
latti found them. `--format ninja` writes a Ninja build into the
directory `-o` names (`.latti/ninja` by default): `build.ninja`,
`vars.ninja` with the tools as variables, `ghc.ninja` with this
machine's compiler library directory, and the inputs the plan
generates (`Paths_<pkg>`, `cabal_macros.h`, each unit's `${pkgroot}`
package db entry). Outside `ghc.ninja` it holds no absolute path, and
it runs from the project root, `ninja -f .latti/ninja/build.ninja`, with
latti absent: the
sources are fetched by `curl` with the hash checked in the download,
unpacked by `tar`, built, registered with `ghc-pkg recache`, and `ninja
test` runs the test suites. `plan` reads the lock and never writes it,
and fetches and unpacks the sources it needs, since the inventory of a
component reads them. See `DESIGN.md` §13 for what the export looks
like and what it does not do.

latti looks for `cabal.project` in the current directory and then in each
parent, stopping at the home directory. If it finds none, the project is the
package in the current directory.

## What it reads, and where it writes

**Project file.** A subset of `cabal.project`, read by `Latti.ProjectFile` on
this repository's `latti-parsing`:

| field | meaning |
|---|---|
| `packages:` | a directory with one `.cabal` file, a `.cabal` file, or `hackage:NAME[@VERSION]` |
| `with-compiler:` | the GHC to use; `-w` on the command line wins |
| `constraints:` | as in cabal-install |
| `allow-newer:` | as in cabal-install |
| `allow-older:` | as in cabal-install |

Any other field or section is an error that names it and its line. So are
globs, URLs and quoted entries in `packages:`. This follows `DESIGN.md` §4.
There are no conditionals, no `import:`, no `cabal.project.local` or
`.freeze`, and no `~/.config/cabal/config`.

**`.cabal` files.** Read into Lattice's package model by `latti-package`
(`Latti.Package.Read`, `DESIGN.md` §2): workspace packages, every entry
of the Hackage index and a Configure package's `.buildinfo`. The library
and the executable hide `Cabal-syntax`'s parser of a `.cabal` file
(`mixins: Cabal-syntax hiding (Distribution.PackageDescription.Parsec)`)
and do not depend on `cabal-parsing-description`, so the compiler holds
every reader to the model. The one exception is the derived index, which
`latti update` extends with `pubgrub-cabal`'s reduction of
`cabal-parsing-description`'s reading, in a library of its own,
`latti:cabal-reduce` (`Latti.DerivedIndex.Reduce`).

**Directories.**

| what | where |
|---|---|
| Hackage index and tarballs | `packages/` under `$LATTI_CACHE_DIR`. Never cabal's package cache: the two tools write its index cache in different formats, and each would rewrite the other's if they shared it. `latti update` downloads the index there |
| build logs of dependencies | `logs/COMPILER/UNIT/` under `$LATTI_CACHE_DIR`, default `~/.cache/latti`, one file per edge (`ghc-4.log`), so that edges of one unit running at once never share a file |
| what a build keeps between runs | `.latti/cache/`: `plan.json`, `planning` (planning's tasks, the toolchain's probe among them, `Latti.Planning`), `traces` (the engine's, of the actions, `Latti.Build`) and `environments/` (`latti run`'s) |
| every unit's build | `.latti/` in the project root: the project's packages and every dependency alike ("Is it the design?"). A dependency's tarball is unpacked under `.latti/src/`; each unit builds in its own directory, `.latti/build/<unit>/`, named by its unit id, which holds its `build/`, its executables in `bin/`, its `package.db`, its `include/` of copied `install-includes` and its `data/` of copied `data-files`: `latti` itself is `.latti/build/latti-0.1.0.0-e-latti-<hash>/bin/latti`. There is no store |

## The package model at the solver's boundary

`Latti.Package.Solver` converts Lattice's package model (`latti-package`,
`DESIGN.md` §2) to what the solver reads of a release, `pubgrub-cabal`'s
`StoredRelease`, with every name, version, range and condition in
`Cabal-syntax`'s types:

```haskell
toStoredRelease :: Package -> StoredRelease
```

The solver reads it (`Latti.Solve`) for a release the derived index has
no stored form of, such as a workspace package or a release
`allow-newer:` or `allow-older:` relaxed. The derived index stores `toStored` of
`cabal-parsing-description`'s reading (`Latti.DerivedIndex.Reduce`;
whether it stores the model instead is TASK-104).

The trees it makes are not the file's. A component's unconditional
blocks are its root, and every other block is a branch under its guard,
the conjunction of the conditions on its path. Each component but the
main library is put under the condition that it is buildable, which is
what `Cabal-syntax`'s `addBuildableCondition` gives `toStored`; the main
library's `buildable` stays on its nodes. A range is the one cabal reads
from the text the model kept, so `^>=` stays `MajorBoundVersion` and
`== 1.4.*` becomes `>= 1.4 && < 1.5`. The build tools are the model's
`build-tool-depends`, which hold the legacy `build-tools` the parser
translated, but those of the package itself. A foreign library is not in
the model (`DESIGN.md` §15), so it contributes nothing to `srOthers`.

### Is it what the solver reads of cabal's description?

`solver-differential` reads every `.cabal` file of a corpus with
`latti-package` and converts it, and reads it with `Cabal-syntax`
(through `cabal-parsing-description`) and reduces it with `toStored`, as
the derived index does. It compares the two by what the solver reads,
not by the shape of the trees: on the four platforms and compilers of
`model-differential`, with each flag at its default, each automatic flag
searched and every flag searched, and with no optional stanza, with the
test suites and with the benchmarks, the guarded dependencies
(`componentDepsStored`), the guarded build tools
(`componentToolsStored`) and the guarded reasons the library cannot be
built (`unbuildableStored`, with no `pkg-config` module present, so that
every `pkgconfig-depends` is a reason). Two of these agree when every
dependency, tool or reason holds under the same flags on both sides: a
search for an assignment under which one side's guards hold and the
other's do not finds none. The flags, the manual flags and the
`setup-depends` are compared as they are.

```console
$ cabal run solver-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar

  patched by Cabal-syntax, read as written by the model: 4
  patched by Cabal-syntax, refused by the model: 26
  refused by the model's path rule: 3
  same: 202142
  same, but for a foreign library, which the model leaves out: 72

$ cabal run solver-differential -- ../cabal

  refused by Cabal-syntax, read by the model: 154
  refused by both: 119
  refused by the model's path rule: 37
  same: 6749
  same, but for a foreign library, which the model leaves out: 21
```

Every file both read gives the solver the same, but for these. A file
with a foreign library is compared with cabal's release without it, and
gives the solver the rest the same: 72 revisions of 10 packages of the
index (`perceptual-hash`, `toysolver`, `dataframe`, …), and the cabal
repository's tests of foreign libraries. For those, a solve with the
model leaves out what only the foreign library depends on, which
Lattice does not build. Of the 57 revisions `Cabal-syntax` reads only
after patching them, the model refuses 26 and reads the others as
written (`latti-package`'s README); for 4 of those the solver would read
something else, and the test requires that the model of cabal's patched
bytes gives the solver what cabal's description does. The path rule's
refusals are those of `model-differential`. The index takes about four
minutes, on one core.

Before `cabal-version: 3.0` cabal reads a `pkg-config` range as one of
its own and keeps its intervals. The model, and the conversion, keep its
operators, which `pkg-config` answers alike for every installed version
of numbers and dots; the test gives the model's range cabal's intervals,
by cabal, as `model-differential` does.

The test sees a wrong conversion. Over the cabal repository, putting no
component under its buildability makes 36 files differ, keeping the
package's own build tools 58, and both together with `^>=` read as
`>=` 232.

## Is it cabal-install?

No. It is cabal-install's planner and builder with a different front end. The
differences are deliberate:

- **Tests and benchmarks of workspace packages are always enabled** (`DESIGN.md`
  §6). They are solver constraints. A test suite whose dependencies cannot be
  satisfied makes planning fail; it is not silently dropped. The escape hatch
  is `buildable: False`.
- **`hackage:NAME` packages are targets.** A bare `latti build` builds their
  libraries and executables too. They build like any dependency, and their
  test suites are never built.
- **One build style, no store** ("Is it the design?"). Every unit,
  workspace package or dependency, builds in its own directory under
  `.latti/`, from its checkout or its unpacked tarball, and registers a
  record pointing there; nothing is copied into an image and nothing is
  installed anywhere. What a dependent sees of an in-library unit is what
  an installed package would expose: the built libraries, the
  `install-includes` copied into the unit's `include/`, the `data-files`
  copied into its `data/`, and nothing from the source tree, so a package
  built from a checkout and the same package built from its sdist look
  the same to a dependent. Its records are `${pkgroot}`-relative. A
  Custom or Hooks unit's record is the one its Setup writes into the
  unit's db with `register --inplace --gen-pkg-config`, which latti does
  not rewrite. Every unit id is a hash of the same inputs, cut to 16 hex
  digits on every platform, where cabal-install has a form per platform
  (`DESIGN.md` §8); a workspace package has no source hash, so its id is
  stable across edits.
  cabal-install builds local packages inplace with `-inplace` ids and
  everything else into a global store through a copy phase. Dependencies
  are rebuilt per project, cargo's model, until the §9 store exists.
- **Setup methods.** Simple and Configure packages run in-library, and
  in-library there is no configure step: the `LocalBuildInfo` the build
  phases consume is a projection of the configured unit (`Latti.Provider`,
  `DESIGN.md` §8). A Configure unit adds one action in front of its build,
  which runs the package's `configure` script with Cabal's
  `runConfigureScript`, reads the `.buildinfo` it writes with the package
  model (`latti-package`) and merges it into the projection with Cabal's
  merge (`DESIGN.md` §3). As in cabal-install, the units of the main
  library and of each executable run it, each in its own build directory;
  `DESIGN.md` §3 has it run once per package. The provider a Configure
  unit's dependents see does not include the `.buildinfo`; the record it
  registers does, and GHC links from the registered record. Custom and
  Hooks packages go through a Setup executable. cabal-install runs Hooks
  packages through the `hooks-exe` protocol, which latti does not have.
- **`custom-setup` is required** for Custom and Hooks packages (`DESIGN.md`
  §3). A plan that uses one without the stanza is refused after solving,
  naming the package and the fix; latti adds no setup dependencies of its
  own. cabal-install fills them in.
- **Package dbs.** Each unit registers into a db of its own, `package.db`
  inside its directory, and a unit is built against the dbs of its
  dependency closure, through the response file (`DESIGN.md` §9).
  cabal-install registers every store unit into one `package.db` per
  compiler and every inplace unit into `dist-newstyle/packagedb`, under a
  lock. A `latti run` environment lists the dbs of the units it built.
- **Configuration defaults are fixed.** The compiler is GHC. The only
  repository is hackage.haskell.org, verified with hackage-security against
  the root keys cabal-install ships. The solver settings are cabal-install's
  defaults.
- **Commands.** Only `build`, `test`, `run`, `plan`, `lock` and `update`;
  `run` is `uv run`'s, not cabal-install's (see above), and `plan` is
  Buck2's `aquery` and Go's `-n`, which cabal-install lacks. There are no
  directory, file or module targets, no build reports, no `cabal.project`
  writing, and no `repl`, `haddock`, `exec`, `install` or `freeze`.
- **Output.** The plan printout and failure reports are simplified
  (`Latti.Orchestration`). When a build fails, the report points at the log
  instead of printing it inline.
- **Planning keeps the toolchain, the workspace, the resolution and the
  configured units.**
  cabal-install caches the parsed project, the configured compiler and
  programs, the solver's plan and the elaborated plan between runs, each
  under a file monitor. latti makes the action graph every run, and the
  lock holds the solver's output. What it keeps is
  `.latti/cache/planning`, the engine's database of planning tasks,
  which so far are the project file and the workspace `.cabal` files as
  read, the toolchain's probe, whether the lock fits them, and the
  configured units of the lock's resolution (`Latti.Planning`,
  `Latti.Workspace`, `Latti.Toolchain`, `Latti.Resolution`,
  `Latti.TargetGraph`); and `.latti/cache/traces`, the
  engine's traces of the actions (`Latti.Build`). The planning tasks are
  computed again by another `latti` executable; the traces do not record
  the executable that made them, and have a format number, a file of
  another format being dropped.

## Is it the design?

Not yet. Section numbers (§N) in this section are `DESIGN.md`'s.

The repository holds the `latti` executable as a package built from
cabal-install's planner (`ProjectPlanning`) and Cabal's build code, with
the rest of cabal-install cut away; `latti-engine` runs the build in
place of cabal-install's builder (below). It is a ship of Theseus, not a throwaway: the
package is the long-lived home of the executable, and what gets replaced,
plank by plank, is the code it inherited (the `Distribution.*` modules)
by Lattice's own (`Latti.*`). New pieces go into `latti/` as `Latti.*`
modules rather than into new packages, unless a piece has a reason of its
own to stand apart (as `latti-parsing` does, being a boot package
candidate, and `latti-engine` does, being generic). "Prototype" means the
inherited code, not the package. Its departures from `DESIGN.md` are
temporary exceptions, not changes to it; the backlog's tasks remove
them. The sections after this one list every difference from
cabal-install.

### Where it follows the design

- Every `.cabal` and `.buildinfo` file it plans with is read by the
  package model (§2, §7). The only dependency from the Cabal family is
  `Cabal-syntax`, whose `.cabal` parser
  (`Distribution.PackageDescription.Parsec`) the library and the
  executable hide (`mixins`), so the compiler holds them to the model;
  the derived index's reading is a library of its own (below).
- It reads the §4 fields of `cabal.project` (`Latti.ProjectFile`) and
  rejects every other field and every section; workspace test suites and
  benchmarks are always enabled (§6).
- The lock (§5): `Latti.Lock`, `Latti.LockedPlan` (the authoritative
  lock), `Latti.Solve` (solving around it), `Latti.Namespace`, the
  index-state rule, the tarball check, and PubGrub (`pubgrub` and
  `pubgrub-cabal`, from Hackage) as the solver. The index is verified
  with hackage-security (§5).
- The plan is pure. Its units hold what to build for one compiler and
  platform and nothing about the machine; a unit's id is a function of
  the plan alone. The build environment (configured
  programs, install-dir templates, package dbs, scratch directory, what
  `pkg-config` said) is a separate value that is never locked. The
  project's build directory is project configuration, consumed when the
  concrete plan is made; the builder reads the concrete plan, the
  environment, and from the layout only the project root and the build
  directory, which root the graph's paths and hold the traces. This is cargo's `Unit`/`CompilationFiles` split and the static
  target graph of §8.
- Providers and no configure step (§8): a unit's `LocalBuildInfo` is
  projected from its unit and the build environment by
  `Latti.Provider`; nothing is read from a package db at build time and
  nothing is persisted between runs. Not carried over from cabal-install:
  the per-project installed package index kept in a shared variable, the
  flattening of a plan node into `ConfigFlags` and Cabal's
  `configureFinal`, the `setup-config` file and the inherited configure
  pipeline. While the inherited build code remains, the projection
  produces a full `LocalBuildInfo`, because the inherited code the
  export calls (the configure script's invocation, the choice of the
  components to build) and `Register`
  consume it. A component's actions are not among them: its inventory,
  its generated files, its preprocessors' invocations and its compile,
  extra-source and link steps (`Latti.Analysis.Sources`, `Autogen`,
  `Preprocess`, `Compile`, `ExtraSources`, `Link`) read the component
  as the unit holds it and the unit's setting
  (`Latti.Analysis.Setting`), made from the unit, the build
  environment, the unit's programs and its dependencies' providers; of
  the build information of its components (`Latti.ComponentBuildInfo`),
  only how each component is linked (`Latti.Analysis.Linked`).
- Configure is native (§3): units build in-library through Cabal's
  `runConfigureScript`, with the `.buildinfo` read by the package model
  (`Latti.PackageDescription`) and merged by Cabal's
  `updatePackageDescription` after the projection, which stays pure.
- `custom-setup` is required (§3): the implicit setup-dependency
  machinery (the implicit setup style, the synthesised default
  dependencies with their legacy package list, the solver pass that adds
  them, the global Cabal minimum and maximum constraints for Setup
  scripts, the shared cache of generic Setup executables) is not carried
  over; in its place `checkCustomSetup` rejects a plan that uses a Custom
  or Hooks package without the stanza, solved or read from the lock; the
  builder adds the closure's `Cabal` to a Hooks Setup compile.
- Logging (§13): rebuilt, not bridged. Cabal's `Verbosity` is not
  carried over: `Distribution.Verbosity` keeps only `VerbosityLevel`, how
  chatty the tools latti runs are, and `Latti.Logger` and
  `Latti.Process` replace the rest. Every inherited function that takes
  a `Verbosity` upstream takes a logger, a `Stdio`, or the tool
  verbosity level, whichever it uses. Bridged, it
  would be the one piece of inherited code that every new `Latti.*`
  module has to take on.
- The action graph (§8): the builder is defunctionalised into
  first-order actions, top down, and `latti plan --format ninja` exports
  them (§13). Each unit registers into its own package db (§9); the GHC
  invocation carries no build-tool paths or data directories as
  environment overrides, since the closure runs no build tool from
  Template Haskell and a committed export can name no helper; the
  per-unit program lookup stays in the interpreter.
- The executor (§11): `latti-engine` replaces the `Rebuild` monad, the
  package file monitors, the dry run and the two-level job control; the
  module graph is the discovery edge of each workspace component, from
  the bundled dependency plugin (§10) or `ghc -M`, interface dumps carry
  Template Haskell's inputs, and the C compiler's dependency files carry
  headers.
- Scripts (§15) and `repl` are not carried over, nor are the repl
  targets, the in-memory build style, the multi-repl pruning and the
  promised-dependency flags that serve only `repl`. `repl` is to be
  rebuilt on the session (§13), not on that code.
- The planner is staged: each planning phase (solver output, project
  configuration, component dependencies, identity and linking,
  instantiation, the per-invocation targets) attaches its own data to
  the build graph when it becomes available, instead of filling one large
  record through knot-tying and later rewrites, as cabal-install's does.
  Module names may follow cabal-install, but no effort is spent on
  keeping `diff` against upstream small; the staged shape is the one the
  target graph of §8 needs.

### Where it departs, and what replaces each departure

- **It contains and runs Cabal's build code** (§1, §7). The modules it
  runs from `Cabal` are source in `latti/`, under their original names,
  cut down the same way as the cabal-install modules (no other
  compilers, no `defaultMain`, no package checker, no haddock, bench or
  sdist); of `cabal-install-solver`, only the types the plan is made of.
  The departure is that the package *contains and runs* that code, not
  that it links the package: the whole build path is in one place and is
  replaced function by function as the milestones land. `Cabal` is built
  from source as a Setup dependency under the project's build directory,
  not in a store (§7, §9). Replaced plank by plank, starting with the
  per-module build of workspace packages (`TASK-15`).
- **The inherited code reads the model through a rendered description**
  (§2, §7). A source package carries the package model
  (`Latti.Package.Read`): a workspace package's errors and its warning
  are the model's; a release of the index has its model parsed when
  read, a pinned one as the index by version reads it; `allow-newer:`
  and `allow-older:` relax it (`Latti.Relax`). Resolution, the lock and
  the planner read the model: the solver reads its conversion
  (`Latti.Package.Solver`) where the derived index has no stored form; a
  package's namespaces, the plan built from a resolution or a lock and
  the plan's check read the package as the model configures it; the
  planner configures each package of the plan for the solver's flags,
  the platform and the compiler, and reads the build type, the
  `cabal-version`, whether there are test suites or benchmarks and a
  component's `pkgconfig-depends` from the configured package; and
  writing the lock reads a package's revision and automatic flags from
  the model. A package's component graph and what each component
  includes are made from the configured package too
  (`Latti.ComponentGraph`, `Latti.ComponentIncludes`), for the planner
  and for the provider, and mix-in linking and instantiation are
  latti's own (`Latti.MixinLinking`, `Latti.Instantiation`), though
  linking reads a component's modules off the description. The rest of
  the planner (the program arguments the unit id hashes) and, after it,
  the `LocalBuildInfo` of `Latti.Provider` and the build information of
  its components (`Latti.ComponentBuildInfo`) read the
  `PackageDescription` rendered from the configured package
  (`Latti.PackageDescription`), once per package.
  The one `.cabal` reading by `Cabal-syntax` left is the derived index's:
  `latti update` stores `pubgrub-cabal`'s reduction of
  `cabal-parsing-description`'s reading, in a library of its own,
  `latti:cabal-reduce` (§7, TASK-104). The lock and the plan name
  `Cabal-syntax`'s types. The configured units (`Latti.Unit`) are
  Lattice's own, made from the resolved plan by `Latti.Unit.Make` (see
  [The configured units](#the-configured-units)), and target selection,
  the pruning to targets (`Latti.Prune`), the lock, the concrete plan,
  the providers, the analysis, the exports, the build and `plan.json`
  read them. The resolved plan they are made from is Lattice's own
  too (`Latti.Resolved`), built from the resolution by
  `Latti.LockedPlan`. A component's
  modules, sources and options are data in the unit, from the package
  model, and the analysis reads them: the inventory of its sources, its
  generated files, its preprocessors' invocations and its GHC commands
  (`Latti.Analysis.Ghc`). After planning the rendered description is
  read by `Latti.ComponentBuildInfo` and the `LocalBuildInfo` of
  `Latti.Provider` alone, which stay, with what the export takes from
  that record: how the components are linked, the registration records,
  the configure script's invocation and which components a
  whole-package unit builds; the unit carries the description for
  them. The steps of a component still spell their paths, relative to
  the package's sources or absolute, and the export roots them
  (`TASK-48`, `TASK-130`). A test suite's `code-generators` are not run: the
  package model does not hold the field.
  `description-differential` compares
  it with `finalizePD`'s on every field the model holds, over the
  packages this repository pins, every revision in the index
  (2026-11-09) and the cabal repository, on four platforms and
  compilers and with each automatic flag flipped. No file disagrees;
  they differ only where the model's form is not cabal's. A path cabal
  keeps as written (`src/`, `./src`) is rendered in the model's form:
  7,382 revisions, and `alex` and `hsc2hs` among the pinned packages,
  whose export already writes `-isrc` and `data/AlexTemplate.hs`. A
  value one block repeats, which cabal keeps when no other block holds,
  the model never keeps: 876 revisions. The ranges of a
  dependency named in nested blocks are intersected in cabal's order but
  not its nesting: 18 revisions. The descriptive fields, the licence (as
  `Cabal-syntax`'s parser reads the model's text at the file's
  `cabal-version`), `x-revision` (as the lock, the plan JSON and the
  Ninja export read it), a main library's `exposed` and the `build-tools`
  entries naming no executable are compared with the rest. A
  `detailed-0.9` test suite (491) is rendered unsupported, which its one
  reader refuses as it refuses the suite itself. The fields the model
  does not hold are left at their defaults (next item).
- **The inherited readers of a field the model does not hold see none**
  (§2). Of those a reader acts on: `Latti.Provider`'s check that the
  compiler supports a component's extensions sees `default-extensions`
  and not `other-extensions` (20,622 revisions in the index), so a
  component listing one GHC lacks is planned and fails where a module
  uses it; `js-sources` (140), which the analysis compiles for the
  JavaScript backend only, are none; a test suite's `code-generators`
  (2 revisions), which an action of the suite's unit runs (§8), are
  none, so the modules they would write are missing; and a
  `foreign-library` (72) is neither
  built nor refused. Replaced by no check, of languages or of extensions
  (TASK-113): §2 leaves `other-extensions` out, and a name GHC does not
  know is GHC's error. `js-sources` and `code-generators` join the model when a
  feature first reads them (§2, *Membership*): the JavaScript backend
  (§10) and the action that runs a test suite's generators (§8), which
  waits for what such an action may write (TASK-157). A foreign
  library waits for §15's deferral to end.
- **A package the model cannot configure is a planning error, after
  resolution** (§2, §5). The 5 revisions whose `main-is` is outside the
  package (`hledger` 0.24 to 0.25.1, §2) are read and resolved like any
  other, and a plan that holds one fails to plan, naming the package,
  where cabal configures it. §2 refuses such a component where it is
  configured, but §5 does not say whether resolution avoids a release
  that cannot be configured, so the solver can still pick one; the
  replacement is that rule, once §5 has it (TASK-108).
- **An index release the model cannot read is a release with no
  component** (§2, §5). A revision the model refuses (26 of the 57 files
  `Cabal-syntax` patches before reading, the 3 with a path outside the
  package, and any of a newer `cabal-version` than it reads) is a
  placeholder (`Latti.Package.Read.placeholder`): build type Custom, no
  component, nothing a solve can use, as cabal makes of a file of a
  newer `cabal-version`. Where the derived index holds a stored form of
  the same revision, which it does for a file `Cabal-syntax` reads, the
  solver reads that instead, so the solver and the planner can disagree
  on those revisions until the derived index stores the model
  (TASK-104). A workspace package the model cannot read is an error. The
  replacement is a rule in §5 for a release the model refuses, with the
  same answer from the derived index (TASK-108).
- **The graph is made from paths as Cabal's code names them** (§8).
  Every node is made by the constructor (`Latti.Analysis.Graph`), but
  from steps and edges that name their paths, which become artifacts
  where they enter: the output declared at that path, a file another
  unit hands over, or a source. What a unit hands over
  (`Latti.Export.Provided`) is what its dependents' nodes read of it
  today, its record, the headers it installs, its libraries, its
  stamp, what it links and
  the data files it copies; the interface and library directories of a
  provider are still paths in Cabal's records, which the commands spell.
  An executable that a Setup-mode unit installs is read undeclared,
  since no action of that unit says it writes it. The unpack node's
  outputs are worked out after the fact, from what the package's units
  read of its sources. A Configure unit's node takes for the script's
  whatever the components read under the unit's directory that no other
  action writes. Nodes are made with absolute paths, which the build
  takes as they are and the Ninja export gives their roots in one place,
  by the deepest root each lies under, rather than the code that makes
  them giving them; the rest of `Latti.*` holds
  `FilePath`s past the boundary. Commands are values (§8) for the GHC
  actions only: a preprocessor's invocation is text (`Latti.Invocation`),
  so the Ninja renderer searches its arguments for the project root, as
  it does a configure script's and a Setup's. A path in a discovery
  edge's file that no node declares is taken for a source rather than
  refused. Replaced before the per-module split (`TASK-15`; the
  `graph-constructor` tasks).
- **Paths are `FilePath`s and text is `String`** (§14, *Paths, text and
  order*). `latti-engine` holds `OsPath`s and no `FilePath`, and the
  action graph a build runs is a graph of `OsPath`s. The graph is made
  with its paths as Cabal's code spells them, `FilePath`s, and
  `planGraph` turns each into the path it names, once and in `IO`
  (`Latti.Path.fromFilePath`), by the file system's encoding, which is
  what a library taking a `FilePath` applies: so a path names the file
  it named under any locale. `Latti.Build` spells an edge again
  (`toFilePath`) when it runs it, since `process` and the code that
  writes files take `FilePath`s; the renderers take the graph as
  spelled, since they write text. A rooted path's segments are
  `OsString`s made from the spelling by the text's own encoding, UTF-8
  on POSIX: those are compared and rendered again, and never opened.
  The rest of `Latti.*` and `latti-hackage` hold `FilePath`s. The
  inherited
  `Distribution.*` modules hold `FilePath`s and `Cabal-syntax`'s
  `SymbolicPath`. Messages, errors, arguments, the environment and the
  exports are `String`s, and several values with a meaning are bare
  ones: a fetch's hash, a program's name, an edge's rule, which the
  build reads to tell a failed configure from a failed test. Errors
  accumulate in an `Either [e]` in `Latti.Lock`, which has an
  applicative of its own for it, `Latti.ProjectFile`, `Latti.Targets`
  and `Latti.LockedPlan`, and the package model's `Validation` is
  turned back into an `Either` where the workspace keeps it. Where an
  output takes its order from a map's keys has not been looked for.
  Replaced, for paths, in `Latti.*`, `latti-hackage` and
  the inherited modules alike, so that what stays a `FilePath` is what
  `Cabal-syntax`'s types hold (`TASK-48` and `TASK-130` for the analysis
  and the graph, `TASK-131` for the files GHC writes paths in,
  `TASK-132` for the lock's path, `TASK-50` for the inherited modules).
  The inherited modules are not left on `FilePath`
  behind a conversion where they meet `Latti.*`: they read and write
  files too, and their paths would go on reaching the file system
  through the locale's encoding. For text and order, in `Latti.*` and in
  what replaces an inherited module (the `text-order` tasks).
- **A workspace component's compile reads its closure whole** (§8,
  "What a dependent reads of a unit"). It is one `--make` node (below),
  which reads, with the closure node's outputs, the stamp of every unit
  of the closure, each named on the edge, as a dependency's does. So it
  waits for the archive, the shared library and the installs of a unit
  whose interfaces are written. A link reads the libraries of every
  unit of its closure, all of them whatever the way it links in, and
  the stamp of one a Setup builds, whose phases declare no library. A
  Configure
  unit's record is rendered at analysis time, from the `.buildinfo` the
  script wrote when the analysis ran it, so its register node reads no
  `.buildinfo`. A Setup-mode unit's stamp is of its record, the one file
  of the unit's that an action declares. The plugin's
  JSON names the interfaces a module imports from other units, and says
  whether it may run splices (§10); nothing reads them. Replaced by
  `TASK-119`, on the per-module split (`TASK-15`).
- **`ghc --make` per component** (§3, §10): the compile node of a
  workspace component is one `--make` per component and way, made exact
  by the module graph's makefile (§11). For a workspace package, replaced
  by one module-graph node and one compile node per module (`TASK-15`);
  a dependency's `--make` node is the design.
- **The dependency plugin is built per project, for one GHC** (§10). Its
  edges build it under the project's build directory
  (`.latti/helpers/latti-make-deps/`), not into the store (§9), and only
  for a dynamic GHC 9.12 (`Latti.Plugin.pluginSupported`): a static GHC,
  the usual one on Windows, gets `ghc -M`, since the plugin's static
  build is untested, and so does any other version, since its source
  covers GHC 9.12 alone. The `MIN_VERSION_ghc` range and the CI that
  compiles it per version are to come.
- **No store; one build style under the project's build directory**
  (§9). Every unit, workspace package or dependency, has a directory
  `.latti/build/<unit>/`, where `<unit>` is the unit id (§8, short for
  Windows' path limit, §14), as cargo names `deps/<crate>-<hash>`.
  Inside it, `build/`
  holds what the compiler writes, `bin/` the executables, test suites and
  benchmarks (the unit's install `bindir`, where a Setup's `copy`
  installs one and where a dependent's PATH points), beside
  `package.db/`, `include/` and `data/`. A dependency's tarball is
  unpacked under `.latti/src/` and built there as a checkout is. Not
  carried over with cabal-install's two build styles: the unit-level
  store, its incoming directory, locks and `cabal-hash.txt`, the copy
  phase and the image, the `Installed` improvement of the plan, the
  `-inplace` unit ids and the `BuildStyle` field. A unit id hashes
  cabal-install's inputs, except for a `pkgconfig-depends` version (§8);
  a workspace package has no source hash, so its id is stable across edits, as an `-inplace` id is,
  and distinct per configuration, as an `-inplace` id is not. Reasons:
  cabal-install's layout nests a package's other components inside its
  library's directory, so a unit's `${pkgroot}` is not self-contained and
  two units' outputs are not disjoint, which the export needs; its layers
  are only some of the unit id's inputs, so two configurations of a
  component share one directory and rebuild over each other; and the
  distinction between the styles hides a second build path, a second
  record shape and a second notion of being up to date, while the store
  it serves is not the §9 store, which is action-keyed and needs a
  completion protocol worth designing once, with the real one. This is
  cargo's model for the interim: sources cached globally, builds per
  project. The cost, a cold build of every dependency per checkout, is
  measured on the self-host build as input to §9. The register phase
  writes `<unit>.conf` and runs `ghc-pkg recache`; a unit's compile stack
  is the compiler's global db, the project's extra dbs, and the db of
  every unit in its dependency closure that registers a library. An
  in-library unit's records are `${pkgroot}`-relative; the exclusions are
  the absolute rpaths of dynamic ways and the absolute directories
  `Paths_<pkg>` bakes (§9, known limit). A Custom or Hooks unit's record
  is the one its Setup writes with `register --inplace --gen-pkg-config`
  into the unit's db, which latti does not rewrite. The engine's traces live in `.latti/cache/traces`,
  and planning's, the toolchain's probe among them, in
  `.latti/cache/planning`. Whether to copy the
  project's executables somewhere shorter, as cargo copies them up to
  `target/debug/`, is left open with TASK-98.
- **A Custom package is one per-package unit**, as cabal-install builds
  it. Replaced by a unit per component (§3; `TASK-36`).
- **Configure runs per unit**, in the build directory of the main library
  and of each executable, as cabal-install does, rather than once per
  package (§3). The script also runs while the graph is made, so that
  what the `.buildinfo` adds is in the actions and in the record the
  unit registers; the unit's provider does not carry the `.buildinfo`
  (§3, §8), and its dependents see it only through that record, which is
  what GHC links from. The script is given what Cabal's
  `runConfigureScript` gives it, the C compiler and its flags, the flag
  assignment and `extra-prog-path`, and not the closure's include and
  library directories. Replaced by one run per package, with the
  closure's directories (TASK-112). The provider carrying the
  `.buildinfo`, with no run of the script while the graph is made, waits
  for how the actions take the file (TASK-136).
- **Resolution is for the host platform only** (§4, §5). latti does not
  read the project file's `platforms:`, which it refuses like any field
  it does not read (`TASK-155`), so a project has no declared
  platforms. The solver resolves for the platform latti runs on, and
  the lock declares that one platform; on a platform the lock's header
  does not list, latti solves around the lock, where the design refuses
  a platform the project does not declare (`TASK-156`). Replaced by one
  lock for every declared platform (`TASK-29`), with buildability on
  each as a constraint (`TASK-123`).
- **A dependency on a public sublibrary is a dependency on its package**
  (§2, §5). The solver does not model public sublibraries, so it may
  choose a release that lacks the one asked for. Replaced by resolution
  that knows them (`TASK-30`).
- **`packages:` takes paths and `hackage:NAME[@VERSION]` only** (§4, §5).
  A tarball URL and a git repository are refused as unknown schemes.
  Replaced by `TASK-39` and `TASK-125`.
- **A constraint on a flag the package does not declare is ignored in
  silence** (§4). `constraints: PKG +FLAG` sets a flag the package
  declares, automatic or manual; one that names no flag of the package
  changes nothing, and nothing says so (TASK-150).
- **The solver and the plan compare versions differently** (§5). To
  the solver `0.2.5` and `0.2.5.0` are one version, and to the plan,
  which compares as `Cabal-syntax` does, they are two: a bound that
  names a version with a trailing zero ends in "the solver's resolution
  does not give a plan". A bug (TASK-149).
- **Preferred versions are not consulted** (§5). The index reader parses
  each package's `preferred-versions` and nothing reads them: the solver
  chooses a deprecated version like any other, and no command warns of
  one that the lock pins. On the `hls` harness that is the one
  difference from cabal-install's plan, `open-browser` 0.4.0.0 for
  0.3.0.1. Replaced by the provider's order and its warning (TASK-114), and
  by the warning for a lock (TASK-115).
- **There are no build profiles** (§12). Every unit builds with one
  fixed set of options, workspace packages at `-O1` like dependencies,
  and no command takes a profile flag. How a profile is chosen is
  undecided (TASK-127).
- **`<pkg>_datadir` is the copied `data/` for every `latti run`**
  (§13). The variable points at the unit's `data/`, where the build
  copies the `data-files`, for `latti run` as for `latti test` and the
  export's test runs; §13 gives a command that is not a test suite the
  package's source directory, so that data files are read live.
  Replaced by the source directory for such a command (TASK-146).
- **No warning for a discovered input missing from
  `extra-source-files`** (§11). §11 lets Lattice warn when a file under
  the package directory that a compile read is not in
  `extra-source-files`, since `sdist` would drop it. `latti` does not,
  and the package model does not hold the field.
- **A workspace package in Setup mode gets no warning** (§3). Replaced
  by the warning naming the package and the build type (TASK-128).
- **The compiler is not chosen from the lock** (§10). The lock records
  the GHC version, but the compiler is the one `-w` or `with-compiler:`
  names, or the `ghc` on `PATH`; a lock for another compiler is a
  mismatch. Replaced by the lookup of the locked version (TASK-129).
- **`latti run` has no store environment** (§9, §13). The environment
  file is written under `.latti/cache/environments/`, named by the
  digest of its contents, and lists the package db of every unit the
  plan built rather than one assembled view; nothing holds a lease on
  it, since nothing collects; there is no `--with` (`TASK-121`), and no
  `dependencies:` (§4; `TASK-26`).
- **Planning runs whole on every invocation, mostly outside the engine**,
  its first three stages with a lock excepted (§8, §11). Of the four stages, the first is
  planning tasks: the project file and the workspace `.cabal` files are
  read through the engine (`Latti.Workspace`), in a session kept between
  runs in `.latti/cache/planning` (`Latti.Planning`). A run whose project
  file and `.cabal` files stand computes no task of the stage and reads
  the workspace back as it was kept; an edit to one `.cabal` file reads
  that package again and no other. It saves next to nothing, the stage
  being a small part of planning: in this repository, `latti plan
  latti:exe:latti` allocates 6 MB less of 1.65 GB with the six workspace
  packages read back than with them parsed, in the same time. The
  running `latti` is a register that every task needs (§11). What tells
  one `latti` from another there is its version line with its
  executable's path, size and modification time, not its version alone,
  which every build of a development version shares; the executable is
  not read, so a copy of it is another `latti`. The session's database
  is a file of its own, where §11 has one database for planning's traces
  and the actions' (`TASK-16`). A session writes back what it brought up
  to date, what the traces it keeps need, and the tasks the command
  fetches that it did not reach, so that a run that stops short costs
  the rest nothing; a task that every task which needed it has been
  computed again without is dropped, with the file digests of its
  inputs, and so is a package that leaves the project. Of the second stage,
  resolution with a lock is a planning task in the same session
  (`Latti.Resolution`): whether the lock fits, with the lock's
  resolution as its value when it does. Its inputs are the lock, the
  releases it pins, the toolchain (the platform, the compiler and the
  installed packages, of the toolchain's probe) and a register, the
  configuration (the solver's settings, the stanzas each workspace
  package enables and the packages listed by name, digested in their
  `Show` form, which is all their types have). The toolchain's probe is
  a planning task of two rounds (`Latti.Toolchain`): the installation,
  an input whose digest is the settings that choose the programs and
  where a search of the search path finds each known program, which
  runs nothing, and whose value is the probe; then a stamp of each file
  the probe's answer came from, the programs found, the package db files
  and the `pkg-config` directories. The directories of the search path
  are not stamped, so a change to one that moves no program probes
  nothing, and a probe that finds the same toolchain stops there. The
  first stage decides the register and the settings, so the session is
  opened with a slot for each that planning fills before it asks for
  the toolchain and the resolution, and is kept once the configured
  target graph is made, and when the solver fails too. A pinned release is read only by a task that
  computes: its digest is the lock's index state and the stamp of the
  index files, so `latti update` computes the resolution again. Over a
  lock, a workspace, a toolchain and a configuration that stand, the
  resolution is read back and no pinned release is read. The third
  stage with a lock is one planning task in the same session
  (`Latti.TargetGraph`): the configured target graph of the lock's
  resolution, every unit and its edges, made by `Latti.Unit.Make`. Its
  inputs are the resolution, the lock for the tarball hashes it pins,
  the workspace, the toolchain's probe, the configuration, the releases
  the lock pins, and a register of its own, the package options
  (whether packages are built by component, and the options for every
  package, for the workspace packages and for each package named,
  digested in their `Show` form). It is one task for the whole graph,
  so a change to any of these makes every unit again, and a failure to
  make them is its value, kept with its message. The value is kept as
  `Latti.Unit.Kept` has it: a unit without what it holds of its
  package's `.cabal` file, and each package once, with its model and
  the bytes of its revision. The model configured for the package's
  flags, and Cabal's `PackageDescription` rendered from it, are made
  when the graph is read, once for each package and only when something
  reads them, which for a package in the closure of what is built the
  analysis does. What making the units warns of is part of the value
  and is said on every run; what it says at `--verbose` of each
  package's component graph and of mix-in linking is not kept, and is
  not printed. Solving, with no lock or around one that does not fit,
  is in IO and reads the whole index (`TASK-138`), and the graph of the
  solver's resolution is made after it by the same function and not
  kept: the run after the lock is written computes it. Everything after
  the configured target graph is `Latti.Analysis`, in IO: no key, no
  trace, and reads the engine does not see. So a no-op build takes most
  of a second, most of it planning. In this repository (93 packages pinned from Hackage and 6 workspace
  packages, index state 2026-11-09T09:46:15Z), `mise run noop-bench`
  (`bootstrap/noop-bench.sh`) measures a no-op build of one executable,
  `latti build latti:exe:latti`, at about 0.7 s, 4.5 billion
  instructions and 1.3 GB allocated, and one of every workspace
  component, `latti build`, at 1.5 s, 8.2 billion instructions and
  2.4 GB, with a planning database of 2.5 MB. A third of the time is in
  the garbage collector, and a
  larger allocation area makes it slower. By allocation, for every
  workspace component, seven-tenths is making the action graph, a
  twentieth reading the configured units back and making their
  packages' descriptions, where making the units from the resolution
  is a tenth, and a seventh the dry run,
  the engine's graph and its traces. The engine stamps a file once a
  run: a no-op build of the executable makes 6,037 `stat` calls over
  5,951 paths, the rest being planning's own looks at the toolchain's
  programs, the index and the project's files. No part of the action graph
  stands out: the generated files, the inventory of the sources,
  Cabal's `LocalBuildInfo` for each unit and resolving rooted paths to
  `String`s are each a twelfth to a fifteenth of the run. Replaced
  stage by stage, as Lattice's own code for a stage is written as
  planning tasks: a unit's analysis over the listings of its source
  directories, and the build graph kept in the engine's form
  (the `planning` tasks).
- **An action's trace is keyed by its first output** (§9, §11), not by
  its action digest. The trace holds a digest of the action's command,
  its outputs and where it says what it read, beside the digests of the
  files it reads and writes, so a change to the command alone runs it
  again; but the traces are the project's, kept under its build
  directory by output path, and no other project can use them. Replaced
  by the action digest of the store (§9).
- **HTTP goes through cabal-install's transports**
  (`Distribution.Client.HttpUtils`: `curl`, `wget` or `powershell` on
  `PATH`, then plain HTTP), against §5. Replaced by one in-process
  client (TASK-109).
- **Windows is verified through cabal only** (§14). The Windows CI job
  builds every package with cabal and runs `cabal test all`, so the
  Windows branches of the code moved out of `Distribution.Compat`
  compile there; but neither the bootstrap nor `latti-projects` runs on
  Windows, so no build by latti is checked there, and the Windows
  rendering of the Ninja export is checked by hand only (§13; the
  `windows-export` tasks). Compiler arguments do go through
  response files, and `latti run` appends `.exe` on lookup.
- **It keeps its own package cache:** the Hackage index and downloaded
  tarballs live under `packages/` in latti's cache root, never in
  cabal-install's, because the two tools write the index cache in
  different formats and each would rewrite the other's. This one is not a
  departure but a consequence of §9 and §13 (cache under the platform's
  directories); it is recorded here because it costs one extra download
  of the index.

## What was taken from cabal-install, and what changed

The import closure of `ProjectPlanning` and `ProjectBuilding` in
cabal-install is 90 modules and about 45,000 lines. latti keeps 34 of them
under their cabal-install module names, plus one split out of
`ProjectPlanning` (`ProjectBuilding.SetupFlags`): 35 modules, about 8,200
lines. They are not kept diffable against upstream ("Is it the design?"): the
planner's node type and its elaboration are replaced by Lattice's
configured units, and the plan is split from the build environment, see
[The configured units](#the-configured-units). latti adds about 28,000
lines of its own: the 68 `Latti.*` modules of the library, about 22,000
lines, `latti:cabal-reduce`, `app/` and `test/`.

**Removed:**

- the command line (`Setup`, `NixStyleOptions`, `ProjectFlags`,
  `ReplFlags`, `ManpageFlags`);
- configuration files (`Config`, `ProjectConfig.Legacy/Parsec/Import/
  FieldGrammar/Lens`, `ParseUtils`, `Distribution.Deprecated.*`);
- `TargetSelector`, `BuildReports.*`, `Init.*`, `VCS` and
  `CmdInstall.ClientInstallFlags`;
- `Compat.Prelude`, `Compat.Orphans`, `Compat.Semaphore` and `Compat.Tar`.
  Modules use the implicit `Prelude` with explicit imports (see [No
  `Distribution.Compat`](#no-distributioncompat)), plus `Distribution.Parsec`,
  `Distribution.Pretty` and `Latti.Logger` where they use them;
- `JobControl`, and with it `-jsem` and the `semaphore-compat` dependency.
  The engine runs at most `-j` actions at once, under a `QSem`
  (`latti-engine`);
- the unsecured remote repositories (`RepoRemote`), the `00-index` format
  and its text cache, and the build-tree-ref index entries of
  `cabal sandbox add-source`: hackage.haskell.org is reached through
  `hackage-security` only;
- `--only-download` and `--only-dependencies`, with the plan pruning and
  the error constructors that existed for the latter;
- the package locations latti's project file cannot produce: local
  tarballs, tarball URLs and `source-repository-package` checkouts, with
  `Types.SourceRepo`, `HttpUtils.downloadURI` and their error constructors.
  Git and URL sources (`DESIGN.md` §4) will be built anew;
- uploads: the HTTP transports' `POST` and `PUT` (`postHttp`,
  `postHttpFile`, `putHttpFile`), their multipart bodies and credentials
  (`Types.Credentials`); a transport only downloads;
- `active-repositories` (`IndexUtils.ActiveRepos`), which latti's project
  file has no field for: every repository's packages are merged in order;
- independent goals, which latti never enables: the `IndependentGoals`
  setting the plans carried, always off, and the per-root consistency
  check it would have chosen;
- the solver's plan, `SolverInstallPlan`, its check,
  `validateSolverResult`, and `InstallPlan.fromSolverInstallPlanWithProgress`:
  the resolved plan is `Latti.Resolved`'s, `Latti.Unit.Make` folds it in
  dependency order itself, and of the check only what the construction
  of the edges does not rule out is made (`planProblems`: packages that
  depend on each other, a library at two versions where they would be
  linked together);
- what nothing in latti reaches: `Types.ConfiguredPackage`,
  `Types.BuildResults`, `Utils.Assertion` (its assertions only ran in the
  `debug-expensive-assertions` build mode), the `GlobalFlags` record, the
  error constructors nothing throws, and the instances nothing uses;
- `SetupWrapper`. It decides at every phase, from the build type and the
  Cabal version, whether a package's Setup runs in-library or through a
  Setup executable; the planner has already decided that
  (`SetupScriptStyle`), and latti uses the planner's decision. With it
  goes the fallback that searches the installed package index for a Cabal
  library to compile a Setup script against. The planner always decides
  that version: the Cabal the solver put in a Custom or Hooks package's
  setup closure, and the one latti carries for everything else;
- the implicit setup dependencies (`DESIGN.md` §3): the legacy
  boot-package list and `Cabal < 1.25` that cabal-install gives a Custom
  package without a `custom-setup` stanza, the `Cabal` it prepends to
  every Hooks package's `setup-depends`, and the global `setup.Cabal`
  bounds by compiler version (`addDefaultSetupDependencies`,
  `addCabalDepForHooks`, `mkDefaultSetupDeps`, `setImplicitSetupInfo`,
  `addSetupCabalMinVersionConstraint`, `addSetupCabalMaxVersionConstraint`,
  and `standardInstallPolicy`, which nothing called). A Hooks package's
  generated `Setup.hs` still needs `Cabal`: the builder adds the one that
  `Cabal-hooks` brings into the setup closure to that compile
  (`setupDependencies`). Only Custom and Hooks packages have a Setup
  executable, each the package's own, so there is no shared cache of
  generic Simple and Configure Setup executables;
- GHCJS: the Setup script is compiled with GHC, and the Cabal-version
  table and the shared-library default know only GHC;
- the `hooks-exe` dependency, and `echo`, `edit-distance`, `parsec`,
  `random`, `regex-*`, `stm`, `text` and `unix`.

**Rewritten or extracted:**

| module | change |
|---|---|
| `ProjectConfig` | the project file and the workspace packages are read by planning tasks in the engine (`Latti.Workspace`; `DESIGN.md` §8), in planning's session, which starts from what the last run kept (`Latti.Planning`), and `readWorkspace` turns what they found into configuration and source packages, in place of `readProjectConfig`, `findProjectPackages` and `fetchAndReadSourcePackages`; local and by-name packages only; `defaultProjectConfig` replaces the global config file. A workspace package's `.cabal` file is read into the package model (`Latti.Package.Read`), whose errors are the error and whose unknown-field warning is the only warning; no `GenericPackageDescription` is made of it |
| `ProjectConfig.Types` | fields for removed features dropped |
| `ProjectPlanning`, `ProjectPlanning.Types` | what remains of cabal-install's planner: `rebuildProjectConfig`, which reads the project file directly (no conditionals, no compiler needed), and `rebuildInstallPlan`, which probes the toolchain, resolves, takes the configured units from planning's task (`Latti.TargetGraph`) or makes them of the solver's resolution, and builds the environment. The elaboration (`elaborateInstallPlan`, `ElaboratedConfiguredPackage`, `ElaboratedInstallPlan`) is gone, replaced by `Latti.Unit.Make` and `Latti.Unit.Profile`; `ProjectPlanning.Types` keeps `ElaboratedSharedConfig`, the compiler and platform only, and the Setup policy's `SetupScriptStyle`. The Setup flag builders are in `ProjectBuilding.SetupFlags`; planning-failure reports, `repl`, the haddock and configure target actions removed. `rebuildInstallPlan` takes the lock and how to use it (`LockUse`): the solver phase asks planning's resolution task whether the lock fits (`Latti.Resolution`) and, when it does, the task after it for the configured units of its resolution (`Latti.TargetGraph`), with the versions the lock pins alone (`Latti.IndexByVersion`), solves around the lock when it does not fit, or solves when there is none, reading the whole index only to solve, and makes the units of the plan the solver's resolution gives (`Latti.LockedPlan`); the source hashes come from the lock, and only the rest are looked up; `solverParams` (`ProjectPlanning.SolverParams`), in place of `planPackages`, is the solver's inputs without the solving, so both paths see the same source packages |
| `Dependency`, `HashValue` | the solver's inputs, with the solver gone: `DepResolverParams` is the constraints and the installed and source packages that `Latti.Solve` reads, made by `basicInstallPolicy`, `addConstraints` and the `allow-newer` and `allow-older` rewrites, which rewrite the package model (`Latti.Relax`); `hashValueFromBytes`; `relaxesPackage`, which releases `allow-newer` and `allow-older` may rewrite |
| `RebuildMonad`, `FileMonitor`, `Glob` | **removed**: the engine's traces are the build's rebuilder (`Latti.Build`), and planning keeps between runs, as planning tasks with traces, the project file and the workspace `.cabal` files as read, and the toolchain's probe (`Latti.Planning`, `Latti.Toolchain`); the index (with a lock, the pinned versions) and the plan are read and computed every run, until the rest of planning is tasks ("Is it the design?") |
| `ProjectBuilding`, `UnpackedPackage`, `PackageFileMonitor`, `ProjectPlanOutput`, `SourceFiles` | the engine runs the export's edges (`Latti.Build`). `ProjectBuilding`, `PackageFileMonitor` and `SourceFiles` are **removed**, and with them `Client.SrcDist` and `Simple.SrcDist`, the repl phase and the running installed package index that `ProjectBuilding` keeps in a `TVar` (one `ghc-pkg dump` at startup, an insert after each registration); the unpacking is `Latti.Build.unpackSources`, the build's outcomes (`ProjectBuilding.Types`, `Types.BuildResults`) are `Latti.Build`'s, and a tarball whose SHA-256 is not the plan's (with a lock, the lock's) is refused before unpacking. `ProjectPlanOutput` keeps `plan.json` only; `UnpackedPackage` keeps `unitProgramDb` (the environment's programs with the unit's build tools at the paths the plan gives them; nothing searched but a `build-tools` entry the plan does not build) and the Setup executable's options (`SetupScriptOptions`, its compile options, command line and environment), which the export reads, and runs nothing. Both run on the concrete plan (`Latti.ConcretePlan`) and take the build environment, instead of the shared configuration and the two layouts; neither imports `DistDirLayout`: a unit's build and source directories are fields of the concrete unit, and `plan.json`'s path is passed in |
| `InLibrary` | `configureAction` and `componentTargets`, for the export. `configureAction` is the configure action of a Configure unit: Cabal's `runConfigureScript`, then the `.buildinfo`, read by `Latti.PackageDescription`, merged into the main library and the executables, as Cabal's `autoconfSetupHooks` do. No configure step, no hooks, and no build phase: `Latti.Analysis.Component` lists a component's actions, and Cabal's `build_setupHooks` and `buildComponent` are not kept. Nothing is carried between components: Cabal registers each library of a per-package build into an internal package db and puts the package's own build tools on the path, which no in-library unit needs (a unit is one component, or a pre-1.8 package) |
| `ProjectBuilding.SetupFlags` | the `setupHs*` flag builders of `ProjectPlanning`, with its sanity checks and `determineCoverageFor`, rendering a concrete unit as Setup flags |
| `SetupCompat` | the `filter*Flags` functions from cabal-install's `Setup`, for the phases latti runs |
| `UserConstraint` | the constraint half of cabal-install's `Targets`, unchanged |
| `Types.Repo` | the `Binary` and `Structured` orphans for `URI`, from `Compat.Orphans` |
| `Types.PackageLocation`, `FetchUtils` | `PackageLocation` only says where a package comes from; it has no `local` parameter, which in cabal-install holds the path of a fetch made before solving. Fetching returns a `FetchedSource` (a directory, or a tarball to unpack) instead of a resolved location |
| `DistDirLayout` | imports and directory names only |
| `Errors` | the constructors latti throws |
| `IndexUtils`, `Types.SourcePackageDb` | imports and directory names; and the tar block of each release's entry at the index state, which `packageListFromCache` reads and cabal-install's `mkAvailablePackage` drops, is kept per repository in `SourcePackageDb`'s `packageBlocks`, for the derived index (`Latti.DerivedIndex`); the index cache reader and its types are exported for `latti update`, and the reading of one `.cabal` file at its block (`readIndexEntry`) and the checks of an index state against the newest entry (`checkRepoIndexState`) for `Latti.IndexByVersion`. A release's package model is made from the bytes of its entry (`Latti.Package.Read`) when it is read; no `GenericPackageDescription` is made of it. A `file+noindex` repository keeps the files the model reads, where cabal-install keeps those `Cabal-syntax` reads |

**New:**

| module | what |
|---|---|
| `Latti.ProjectFile` | the project-file reader (field layer only, no Cabal dependency) |
| `Latti.Lock` | `latti.lock`: types, canonical rendering and a strict reader (`DESIGN.md` §5) |
| `Latti.Locking` | the lock and the planner: the lock made from a plan, its index state and source hashes, the changes between two locks. A package's revision and automatic flags are read from the package model the unit carries |
| `Latti.LockedPlan` | the resolved plan (`Latti.Resolved`) built from a resolution, a lock's or `Latti.Solve`'s, without solving, with edges recovered from the package model of each pinned release, configured for its flags (`Latti.PackageDescription`), and a pin checked against the model's revision: a library dependency goes to the locked version, failing that to an installed package; a setup dependency, as the solver resolves it in the Setup's own namespace, to the installed package when one satisfies it, unless another setup dependency's locked closure brings a version of that name in (so a Custom package's Setup gets the compiler's Cabal, while a Hooks package's Setup gets the Cabal its `Cabal-hooks` needs) |
| `Latti.Resolved` | the resolved plan: each package built from source, with its source, its flags, its enabled stanzas, the packages each component and its Setup depend on, and the namespaces it was reached in, and each installed with the compiler, with the installed packages it depends on; its dependency order, its library closures, and what the edges alone cannot rule out (`planProblems`): packages that depend on each other, and a library at two versions where they would be linked together |
| `Latti.Solve` | resolution with PubGrub (`pubgrub-cabal`, `DESIGN.md` §5), for the host platform: one solve for the main plan and one per namespace that needs it, each release read as the derived index stores it or else as its package model converts (`Latti.Package.Solver`), and a package's namespaces from its model configured (`Latti.PackageDescription`), the answer a resolution that `Latti.LockedPlan` turns into the plan; `resolveAroundLock`, for a lock that does not fit, holds every locked package and releases only those in the solver's conflict sets |
| `Latti.Package.Read` | where a source package gets its package model (`DESIGN.md` §2): a release of an index from its entry's bytes, parsed when read (a pinned one when `Latti.IndexByVersion` reads it), and a placeholder with no component, as cabal makes of a file of a newer `cabal-version`, for a file the model cannot read; a workspace package from its file, every error the model finds thrown as one error naming the file, and a field that is no field of cabal's warned about |
| `Latti.Relax` | `allow-newer:` and `allow-older:` over the package model, as cabal-install's `relaxPackageDeps` relaxes the description: without `^`, the range's last interval loses its upper bound or its first its lower one, in cabal's intervals; with `^`, each `^>=` becomes `>=` or `<` its major bound, the rest as written. Its suite, `relax`, compares it with cabal's relaxation, as cabal's intervals, for every bound and form over every range of a set of shapes (every comparison and constant, and every union and intersection of two of them, over nine versions; every range of three over three versions, nested either way) and every `build-depends` and `setup-depends` range of the packages `latti.lock` pins (`test/relax-ranges.txt`): 106,467 ranges, no disagreement |
| `Latti.PackageDescription` | the package model (`latti-package`, `DESIGN.md` §2) configured for one flag assignment, platform and compiler, every component of every kind, and rendered as the `PackageDescription` `finalizePD` makes of the same file, for resolution, the lock and the check of a plan (`configuredDescription`), which read a package configured; and a Configure package's `.buildinfo`, read by the model and rendered as the `HookedBuildInfo` Cabal's merge takes, for `InLibrary.configureAction`. The one place besides its check, `description-differential`, that turns the model into `Cabal-syntax`'s description. The planner configures every package of the plan through it and reads a component's `pkgconfig-depends` from the configured package |
| `Latti.Namespace` | the namespaces of a plan (`DESIGN.md` §5): the main plan, and each distinct set of setup dependencies or of build tools; the one place the solver and the lock reader compute a package's namespaces, and their spelling in the lock's `for:` |
| `Latti.Component` | a component in the target syntax, for `Latti.Targets` and for every message that names one |
| `Latti.ConcretePlan` | the build environment and the concrete plan: the pure plan with every unit's install directories, its own package db and the stack of its dependency closure's dbs (`DESIGN.md` §9), build and source directories and build-tool paths attached after pruning, from the environment and the project's `DistDirLayout` (see [The configured units](#the-configured-units)) |
| `Latti.Directories` | latti's cache root and the directories under it |
| `Latti.ComponentGraph` | a package's component graph, from its configured model (`DESIGN.md` §2): the buildable components requested, each with the components of its package it depends on through `build-tool-depends` and `build-depends`, in the order Cabal's `mkComponentsGraph` gave (checked against it over the Hackage index); the components that need a library, which a whole-package unit records; and a cycle, as an error |
| `Latti.ComponentIncludes` | what a component includes before mix-in linking, from its configured model (`DESIGN.md` §2, §8): the libraries its `mixins` name, each with its renaming, then the other libraries of its `build-depends` with every module under its own name (for a `cabal-version` below 1.8, the main library of every other package), and the executables of its `build-tool-depends` the plan holds; every library named that is not available, as errors |
| `Latti.MixinLinking` | mix-in linking of a component (`DESIGN.md` §8), from what it includes: each include renamed, the component's requirements and its unit with a hole for each, the requirements filled by unification, and the shape read back and checked (no requirement left in a component that is not a library, every re-export naming one module). The unifier is Huet's over a union-find held in a value, where a class takes the term of the second of the two it joins, as Cabal's does, so that the units are the ones Cabal's linker gave; checked against it over every component of up to three includes of a set of definite, indefinite, signature and instantiated libraries under every renaming. Its errors are values, rendered in Cabal's words |
| `Latti.Instantiation` | instantiation of Backpack units (`DESIGN.md` §8): an instantiation substituted into a unit or a module, an unfilled requirement as a value, and the instances a set of units reaches, each component's under what fills its holes, by unit id. The planner adds the instances to its plan from it, and `Latti.ComponentBuildInfo` makes the units of a package's components |
| `Latti.ComponentBuildInfo` | the build information of a unit's components (`DESIGN.md` §8), the `ComponentLocalBuildInfo`s of its `LocalBuildInfo`: each component's id (made from the unit's for a whole-package unit), its includes and its linking, from the registration records of the unit's dependencies; the units the components make, each instance and each indefinite library type-checked alone; and the installed packages they reach, all of which must be in the unit's dependency closure. The units are in the order Cabal's Backpack configure gave, by unit id then dependencies first |
| `Latti.UnitId` | a unit's id (`DESIGN.md` §8), in place of cabal-install's `PackageHash`: one form on every platform, `<package id>[-<component>]-<16 hex digits>`, where cabal-install has three (the full SHA-256 on Linux, a cut name and 40 hex digits on Windows, a vowel-less name and 8 hex digits on macOS); the hash is over cabal-install's inputs, rendered as it rendered them, but for `pkgconfig-depends`, hashed by name without the system library's version, and the Haddock options and package databases, which latti never sets and which are not inputs |
| `Latti.Unit` | the configured unit (`DESIGN.md` §8), Lattice's own: `Unit` is its identity (unit id, component id, package, one component or the package whole, flags, Backpack links), its source, how its phases run, the options its profile gives it, its edges, what one invocation asks of it, what the analysis reads of its package (build type, `cabal-version`, revision, data files, executables, the programs it needs on the search path) and its components. What it has of its package's `.cabal` file (the revision's bytes, the model configured, and that as Cabal's `PackageDescription`) is one field, `CabalFile`, whose type is the parameter of `UnitOf`: `Unit` is `UnitOf CabalFile`, and planning keeps a `UnitOf ()` (`Latti.Unit.Kept`). A `Component` is what the package model has of it, configured and joined: its kind (a library's modules, a program's main file, or a test suite or benchmark Lattice does not build), its source directories, language and extensions, the options of each tool and its C and other sources, as data, each path rooted at the package's sources (`Latti.Root`) or, for a directory of the system, nowhere. Everything after planning reads it. `Latti.Unit.Model` makes the components from the configured model, joining the search directories the profile adds and whatever its caller joins |
| `Latti.Unit.Make` | the configured target graph made from the resolved plan, in place of cabal-install's elaboration (see [The configured units](#the-configured-units)): each package's model configured for its flags, its components ordered (`Latti.ComponentGraph`), and a unit per component, with its includes, its id and its linking, or one for the package whole; then the units of Backpack instances (`Latti.Instantiation`). A package is configured by the package model (`Latti.PackageDescription`), not by `finalizePD` over a `GenericPackageDescription`: the build type, the `cabal-version`, whether there are test suites or benchmarks and a component's `pkgconfig-depends` come from the configured model, and the component graph, the components' build information and the unit id's program arguments read the description rendered from it, which equals `finalizePD`'s there, so the unit ids are cabal-install's; a package the model cannot configure (a `main-is` outside the package) is a planning error, where `finalizePD` accepts it. The haddock options cabal-install's node carries are not read: latti has no `haddock` |
| `Latti.Unit.Profile` | the project configuration applied to a package (`DESIGN.md` §12): its option layers merged, the library ways closed over the packages that depend on it, the build options adjusted to the compiler, with their warnings, and the programs' arguments, as the unit's `Profile`; cabal-install's `configurePackage`, `lookupPerPkgOption` and the `needs*Lib` functions |
| `Latti.Analysis` | the other half of a unit's analysis (`DESIGN.md` §8): `UnitBuild`, what building the unit consists of, as data: where its sources come from, whether its phases run in-library or through a Setup executable, and what the configure, build, register and test phases are given, each a function of the plan, the environment and the build settings. `analysePlan` makes one per unit before the dry run; the plan report prints its steps under `-v` and in `--message-format json`; the export reads it. A pure function, the package db paths a Setup executable is given being absolute already; a Hooks package whose setup closure lacks Cabal is refused here, so by a dry run too, not by the Setup compile |
| `Latti.Action` | the actions of a component's build as data (`DESIGN.md` §8): a closed sum type, `Step`, one constructor per kind of the vocabulary that a component yields (autogen, preprocess, compile, the `.mix` copy, compile extra source, archive, combine objects, link, rename; stripping is a field of the link and archive steps, not a step), each holding its invocation as data and its inputs and outputs as paths, with no closure anywhere. A GHC action holds its command (`Latti.Cmd`) and, as fields, what the command line does not say: its outputs, its interface dumps, a C source's dependency file, whether it reads the source tree; a workspace component's module graph is a step, `Depend`; `Step` takes its path type as a parameter, and `actionOutputs` lists the outputs (the export wires the inputs). `Preprocess` is one action per source with its `Invocation` (`Latti.Invocation`: the configured program, its arguments, the response-file ones apart), `CopyFile` the hs-boot beside it; a preprocess action's optional outputs, `c2hs`'s C file, are removed before it runs and written empty if the preprocessor did not write them |
| `Latti.Analysis.Sources` | the inventory of a component's sources: the planning queries of `DESIGN.md` §8 resolved before the actions are made and recorded as fields, from the component as the unit holds it (its kind, main file, modules, source directories and install-includes) and the unit's data files. Where its modules are looked for; the main file, as found or as the preprocessor will write it; per module and main file, the preprocessable source if there is one, its preprocessor, whether an `.hs-boot` sits beside it, and whether `hsc2hs` will write a C file for it (the source has a `#def`, which is hsc2hs's own test). A test suite or a benchmark of a kind Lattice does not build is refused here. The one place the in-library build reads the source tree before building, and it looks for modules and main files in source directories only: cabal-install also searches the build and autogen directories, so a plan depended on whether a build had run. An `install-includes` header is also looked for under the component's build directory, where a configure script run during the analysis may have written it. A tarball's shipped `dist/` of preprocessed sources stays in the unpacked tree, as one more source directory, where cabal-install moves it into the build directory (`DESIGN.md` §8) |
| `Latti.Analysis.Listing` | the listings the inventory looks its sources up in, one set for the whole graph: a module's file, a main file and an `.hs-boot` are there when their exact name is in the listing of their directory, read once, where Cabal's `findFileCwdWithExtension` asks the file system about every candidate (for `latti plan latti:exe:latti` on this repository, 6,025 lookups by name, 5,306 of them misses, became 253 directories read). A directory below a source directory is listed only when the listing above names it, so no tree is walked. A name that differs only in case is another file on every platform (`DESIGN.md` §14), and the error for a module with no source names it |
| `Latti.Cmd` | a command's arguments as values (`DESIGN.md` §8, commands are values; Buck2's `cmd_args`): an argument is text and paths, each path tagged as an input, an output, or a path the program is only told, spelled by the renderer; `Run`'s arguments are these. A GHC command is made of them by `Latti.Analysis.Ghc.ghcCommand`, a path a piece wherever Cabal's renderer interpreted one. Its suite is `cmd` |
| `Latti.Analysis.Graph` | the graph constructor: an analysis declares each output as a rooted path under its owner and binds it by making the action that writes it, and an action reads `Artifact`s, which a declared output, a source or a file another analysis hands over yields (`provided`; `undeclared` for what a Setup phase installs); running it gives the nodes with what the caller makes of each rooted path, made once for each artifact, and every error it met (an output unbound or bound twice, a source under an output directory or under a root that holds another analysis's outputs, a file a command says it reads or writes that is not among the action's inputs or outputs, `checkedAction`). Nothing of Cabal in it. Its suite is `graph` |
| `Latti.Path` | paths that carry their root (`DESIGN.md` §8): a `RelPath` that is never absolute and never climbs, and a `Rooted` path, a root value and a `RelPath`, resolved to an `OsPath` against a layout only at the boundary; its segments are `OsString`s. Lattice's own, in place of Cabal's `SymbolicPath`, whose root is a type, since latti's roots are per unit. The graph constructor and the export (`Latti.Export`, `Latti.Export.Ninja`) use it; the rest of `Latti.*` holds `FilePath`s. It also has the two conversions a path has: `textPath` and `pathText`, a path as text, pure and each other's inverse, for what is written in a file and for a path that is only compared and rendered; and `fromFilePath` and `toFilePath`, in `IO`, by the file system's encoding, for a path that is opened (`TASK-130`). Its suite is `path` |
| `Latti.Analysis.Autogen` | the files a component's autogen action writes (`DESIGN.md` §8): `Paths_<pkg>.hs`, `PackageInfo_<pkg>.hs`, `cabal_macros.h` and an empty `.hsig` per Backpack requirement, rendered with Cabal's templates from the unit, not from a `LocalBuildInfo` or a description: the package's name, version and descriptive fields, the component's tools, and what mix-in linking left. What Cabal reads off Backpack's configured component, the component's id, the units it depends on and its requirements, is read off the unit, which the planner's linking filled: a definite unit's includes with its instantiation substituted, then what fills its holes; an indefinite unit's includes as the units they abstract, then its signature-only includes; for a whole-package unit (older than `cabal-version: 1.8`), the main library of every package it depends on |
| `Latti.Analysis.Component` | `componentActions`, the list of one component's actions from the unit's setting, the component as the unit holds it and as it is linked, the unit's programs and the inventory: what Cabal's `buildComponent` and `GHC.build` decided, as a value. A pure function. It turns the `GhcStep`s of `Latti.Analysis.Compile`, `ExtraSources` and `Link` into commands, rendered by `Latti.Analysis.Ghc`, and adds what a workspace unit's compiles are given (`Discovery`): the module graph's step, the interface dumps, the C compiler's dependency file |
| `Latti.Analysis.Setting` | what a unit's commands are rendered in, `Setting`: the compiler and platform, the build options less what the compiler cannot do, the db stack, the C and C++ compilers and the linker's options from its programs, its directories, the records of its dependency closure from their providers, and its components (`Target`), each as the unit holds it with what the analysis joins to its fields (what `pkg-config` says of its `pkgconfig-depends`, a Configure package's `.buildinfo`) and as linked. `unitSetting` makes it from the concrete unit, the build environment, the programs and the providers, not from a `LocalBuildInfo`; also the component's build and autogen directories, the wanted ways, and `spell`, a rooted path of the unit as a step spells it |
| `Latti.Analysis.Linked` | `Linked`, what mix-in linking makes of a component: its unit and component ids, a library's package key and instantiation, the units it sees with their renamings, the units it depends on. Read once off the `ComponentLocalBuildInfo` `Latti.ComponentBuildInfo` makes, so that no step holds the inherited record |
| `Latti.Analysis.Preprocess` | the preprocessors by source suffix, and `preprocessorInvocation`, the invocation of `hsc2hs`, `c2hs`, `alex`, `happy` or the C preprocessor through GHC over one source, from the unit's component, how it is linked, the setting and the unit's programs: argument for argument what Cabal's `Distribution.Simple.PreProcess` gave each. `hsc2hs` and `c2hs` read the records of the component's dependency closure for their headers and libraries |
| `Latti.Analysis.Ghc` | a GHC command rendered from a unit's component (`DESIGN.md` §8): `GhcInvocation` is what one action adds to the component's options (its mode, its way, where its outputs go, what it reads), at the level of a link or of a compile, and `ghcCommand` is the one place a component, its links and an invocation become arguments, in the order of Cabal's `renderGhcOptions`, with the C and C++ split of `splitCandCxxOptions`. A path is a piece of its own, tagged as an input or an output where it is one. Also the closure's arguments, the db stack and a `-package-id` for each unit the component sees |
| `Latti.Analysis.Compile` | `compileSteps`: one `Compile` step per way or dynamic-too pair, in the order Template Haskell needs, and a `CopyDirectory` step for the `.mix` files; what Cabal's `buildHaskellModules` decides, over the unit's component. Also a program's main module, from the last `-main-is` of its `ghc-options` |
| `Latti.Analysis.ExtraSources` | `extraSourceSteps`: one `CompileExtra` step per C, C++, assembler or C-- source and way; what Cabal's `buildAllExtraSources` decides, over the unit's component |
| `Latti.Analysis.Link` | `linkSteps`: a library's archives and links per wanted way, a program's link; `runtimePaths`, the dynamic links' RPATHs from the dependencies' records. What Cabal's `linkOrLoadComponent`, `getRPaths` and `depLibraryPaths` decide, without the file system. A foreign library has no link: the package model holds none |
| `Latti.Analysis.GhcStep` | `GhcStep`, a component's build steps as the three modules above decide them: each GHC invocation as a `GhcInvocation`, each path as a step spells it, relative to the package's sources or absolute |
| `Latti.Invocation` | a program invocation as data: the configured program, its arguments, and the ones that go through a response file. Cabal's `ProgramInvocation` carries an `IO` predicate, so an action does not hold one. Also `EnvValue`, what a program needs in one variable of its environment (set, prepend to a search path, append words), resolved against the live environment when it runs and rendered as shell syntax by the export |
| `Latti.Export` | the action graph of a whole plan as data: `planGraph` gives every unit its edges with absolute paths, `OsPath`s, which the build runs; it makes them once, in `IO`, from `spelledGraph`, the graph with its paths as Cabal's code spells them, which the JSON export takes as it is (`rootGraph` roots them for the Ninja export, `Latti.Path`: the project, the build directory, a unit's directory, a package's sources, or a file of the machine whole), each with its outputs, inputs (explicit, implicit, order-only) and commands, in Ninja's vocabulary. In-library units: the configure script (run at export time too, so its `.buildinfo` is in the actions), one edge per component action with the file edges between them (made by `componentNodes` in the graph constructor, `Latti.Analysis.Graph`, one analysis per unit, the edges being artifacts, from the steps' commands, the steps' paths rooted where they enter) (a closure edge writes the response file of the component's `-package-db` and `-package-id` arguments and a stamp of the dependencies' `package.cache`s and installed headers, which the component's GHC edges pass and read; the module graph reads no more of the dependencies, unless its command names a compiler plugin, so it is written before any of them compiles; a compile reads the sources the inventory found, the preprocessed and generated modules, the closure edge's outputs and the dependencies' stamps; a link reads every object, the closure edge's outputs and the dependencies' libraries; a strip is a command of the edge that wrote its target), the registration (the `${pkgroot}` record written, then `ghc-pkg recache`, which read nothing the unit's build writes), the unit's stamp, the test runs. Setup units: the Setup executable's compile and one stamped edge per phase. A workspace unit's component has a discovery edge (`DESIGN.md` §11; made by `Latti.Analysis.Component`, as steps), with the first compile's flags and `-include-cpp-deps`: the dependency plugin (`Latti.Plugin`, `DESIGN.md` §10) on a dynamic GHC 9.12, whose JSON it also writes, and `ghc -M` on any other GHC. Its makefile becomes the dyndep file of its compiles (the modules' sources and CPP includes) by a `MakefileDyndep` command, a `sh` script in the Ninja export; its compiles dump their interfaces (`-ddump-hi -ddump-to-file`) for the Template Haskell files the build reads after them; a C or C++ source writes the C compiler's dependency file (`-MD -MF -MT`), which the export names only for a package at the root, where Ninja can read its paths. A unit that registers also has a stamp (`unit.stamp`), written after everything its build writes, which a dependent reads with the `package.cache`: the cache is the same when only the library's objects or interfaces changed, which would cut a dependent's compiles and link off from them. Per package from a repository: the fetch of the tarball and of the revision's `.cabal` file, each checked against its hash, and the unpack, which declares the sources the package's edges read as its outputs |
| `Latti.Plugin` | the dependency plugin (`DESIGN.md` §10): the source of `helpers/Latti/Plugin/MakeDeps.hs`, embedded by a Template Haskell splice, and the names a build gives it; `pluginSupported` says which compilers run it (GHC 9.12, dynamic). `Latti.Export.dependencyPlugin` makes its edges, the graph's `graphHelpers`, under `.latti/helpers/latti-make-deps/`: write the source, compile it to a shared library against the boot packages the installed `ghc` depends on, write its record and recache its db. A discovery edge reads the db's cache and the library. In the Ninja export the source is stored under the export at its path under the build directory. The plugin's JSON, `modules.json` beside the makefile, is an object of the component's modules by name: each has its `sources`, the modules of its own unit it imports (`modules`, and `modules-boot` for a `{-# SOURCE #-}` import), the modules of other units it imports (`packages`: one entry per unit, with the unit's `id`, the package's `name` and `package-id`, and `modules`, each a `name` and the `interface` GHC's finder reads it from, in the plain way, which a compile in another way reads with its way's suffix), the files CPP included (`cpp`), the `options` of its pragmas, its `preprocessor`, whether `TemplateHaskell` or `QuasiQuotes` is on for it (`splices`), and the same of its `.hs-boot` file (`boot`). Paths are as GHC has them, relative to the package's directory where the command line's are. `packages` does not wait for `-include-pkg-deps`, which the discovery edge does not pass and which would put the same interfaces in the makefile. Nothing reads the JSON (`TASK-15`, `TASK-119`). Its suite is `modulegraph`, over the project under `test/module-graph`: the plugin, built and run with the `ghc` on the `PATH` as a discovery edge runs it, against a dependency of which only the record exists |
| `Latti.Export.Ninja` | the graph as a Ninja build in a directory: `build.ninja` (two rules, `run` and `run_rsp`, both `restat`; a pool for downloads; the `console` pool for tests; a phony target per unit, `all` and `test`), `vars.ninja` (the tools as variables, defaulting to the names latti found them by, less the compiler's version suffix), `ghc.ninja` (the compiler's library directory) and the generated inputs, a closure's response file among them, stored under a directory per unit and copied into place by their edges. Every path relative to the project root, where the build runs, a statement's from its root's directory; each command `cd`s into its unit's source directory and the paths under the root in its arguments are rewritten relative to it; a configure script and a Setup phase get them absolute through a `root` variable the shell sets; the `<pkg>_datadir` variables go in the environment of preprocessor and test runs. The shell is `sh` or `cmd`, which is where the two renderings differ (copy, stamp, hash check, environment) |
| `Latti.Export.Json` | the graph as JSON, its paths absolute: `plan.json` with each unit's `steps`, `edges`, `outputs` and `tests`, plus the `sources` and `helpers` edges and the `root` |
| `Latti.Plan` | `latti plan`: plan as `build` does with the lock left alone, select the build targets and the test runs of the test suites among them, fetch and unpack the sources, compute the graph, write it |
| `Latti.Toolchain` | the toolchain probes: `configCompiler`, every known program configured, `ghc-pkg dump` of the project's dbs and `pkg-config`, as the value of a planning input, the installation, digested by the settings that choose the programs and where a search of the search path finds each, with a stamp of every file the answer came from as a second input (`Latti.Resolution`'s `Probe`); in place of `ProjectPlanning`'s `compiler`, `programs` and the probing half of `solver-plan`, and of `ProjectConfig`'s `checkBadPerPackageCompilerPaths`, which the probe runs |
| `Latti.Planning` | what planning keeps between runs (`DESIGN.md` §11, "Planning tasks"): the engine's database of planning tasks, their traces, their values and the stamps of the files they read, in `.latti/cache/planning`, read where planning starts and written when the session changed it, a file that does not read being dropped with a warning; the register of the running `latti` that every planning task needs, its version line and a fingerprint of its executable; and the toolchain's installation, over the settings planning gives it once the project's configuration is known. The tasks so far are the workspace's (`Latti.Workspace`), resolution's (`Latti.Resolution`) and the configured target graph's (`Latti.TargetGraph`), in one session (`Planning`), opened where the workspace is read and kept once the graph is made, each task kept in the form `binary` gives its value |
| `Latti.Resolution` | planning's second stage with a lock (`DESIGN.md` §8): the keys of the first two stages as one key space, the lock and the releases it pins as inputs, the toolchain's installation and the files of it as inputs, the probe as a kept task over them and the toolchain resolution reads as one over the probe, the configuration as a register that planning gives the session once the first stage decides it, and the kept task whose value is the lock's resolution when the lock fits (the check `Latti.LockedPlan` makes, with the source packages `solverParams` gives) or what does not fit |
| `Latti.TargetGraph` | planning's third stage with a lock (`DESIGN.md` §8): the keys of the three stages as one key space, the package options as a register that planning gives the session once the project's configuration is known, and the kept task whose value is the configured target graph of the lock's resolution, or why there is none; `configuredGraph`, the function from a resolved plan to that value, which the command also calls on the plan of a resolution the solver made |
| `Latti.Unit.Kept` | the configured target graph as planning keeps it: the installed packages, each package built from source with its model, its revision's bytes and its units, the namespaces and the warnings; `keepPlan` and `keptPlan`, to it and back, the second making each package's configured model and `PackageDescription` when a unit's reader asks. Every plan the command uses has been through both, so a plan made in a run and one read back are the same |
| `Latti.Depfile` | what GHC and the C compiler say a build read: a dependency file in Make's syntax, from `-MD` or `ghc -M`, parsed; the files the modules read and each module's source, from `ghc -M`'s makefile, the interfaces of home modules left out; where GHC writes a module's interface dump, and the `addDependentFile` usages in it; a printed path resolved against the directory the program ran in. Its suite is `depfile` |
| `Latti.Build` | the build: the export's graph as the engine's actions, an edge keyed by its first output, its command digested from its commands, outputs and discovered files as the JSON export spells them (`edgeCommandDigest`), its dyndep file the discovery edge; the interpreter of an edge's commands, which spells the edge's paths as `FilePath`s when it runs it, a program through `Latti.Process` with its response file and environment, the writes, copies and stamps, the dyndep file in Ninja's syntax; the edges' outcomes as the units', for the failure report, a helper's failure (the dependency plugin's) reported by each unit that waited on it; the dry run for the plan report; the traces in `.latti/cache/traces`. The fetch and unpack edges are the export's: `ensureSources` fetches and unpacks in-process before the graph is made. A test run is the export's `test` edge, the executable with its arguments and environment, run in the console one at a time; the package log is not an edge (`TASK-5`), nor is the `hpc markup` report. An edge's discovered inputs are read after it ran (`discoveredInputs`): a dependency file's paths, and the `addDependentFile` usages of each module's interface dump, less the edge's own outputs; the discovery edge's makefile becomes its dyndep file in-process; a `Stamp` holds the digests of the edge's inputs. A workspace unit's whole source tree is an input only of the edges the export marks as reading it (`edgeReadsSourceTree`): preprocessing, a configure script, the Setup phases, an extra source that is neither C nor C++, a link with a library directory in the package |
| `Latti.Provider` | the analysis of a unit (`DESIGN.md` §8): its *provider*, the registration records of its libraries computed from its node and install directories before it is built, or read off the node for a pre-existing unit; and `localBuildInfo`, the projection of a concrete unit, its dependency closure's providers and its programs into the `LocalBuildInfo` the inherited build phases consume. The build information of its components is `Latti.ComponentBuildInfo`'s, linked once more over the package's component graph that `Latti.ComponentGraph` makes from the unit's model. The providers of a plan are a lazy map, each computed from its dependencies' |
| `Latti.Targets` | target syntax and resolution against the configured units, replacing `TargetSelector` and the planner's `availableTargets`; also what a program name on `latti run` resolves to |
| `Latti.Prune` | the configured target graph pruned to the targets: what each unit is to build, the optional stanzas a whole-package unit is configured with, and the closure of the units the targets name; cabal-install's `pruneInstallPlanToTargets`, on units |
| `Latti.Orchestration` | plan, select, prune, dry run, build, report; the reduced `ProjectOrchestration`, `CmdBuild` and `CmdTest`; `Latti.Plan` and `Latti.Run` use its phases |
| `Latti.Run` | `latti run`: what the program is, what to build for it, the GHC package environment, the PATH and data-dir variables, and the spawned program's exit status (`DESIGN.md` §13) |
| `Latti.Update` | the secure-repository branch of `CmdUpdate`; it then extends the derived index (`Latti.DerivedIndex`) and makes the index by version current (`Latti.IndexByVersion`) |
| `Latti.IndexByVersion` | with a lock, planning reads the pinned versions only (`DESIGN.md` §5), where cabal-install reads the whole index cache: every version in the index with the tar block and timestamp of each revision, sorted by version in `01-index.by-version` beside the cache, so that a lookup is a binary search over bytes and decodes nothing else. Made from the cache by `latti update`, or by the first planning that finds it missing or made from another cache (its format version and the sizes of the tarball and the cache, recorded in it). A version is taken at its newest revision at the lock's index state, one at a time as planning's inputs ask (`openPinnedReader`), so the pin check sees what reading the whole index would; without the file, or for a repository that is not a secure remote one, planning reads the whole index. Its suite is `indexbyversion`, which cuts the file at every length |
| `Latti.DerivedIndex` | the derived index (`latti-hackage`) as latti uses it: `latti update` extends a repository's store with every `.cabal` revision in its index cache, parsing on every processor, unless the store's format version and the sizes of the tarball, the cache and the store's index, recorded beside the store (`derived-index.source`), say it is already current; a solve reads a release's stored form, by the block `IndexUtils` kept, instead of reading its model, except for a release `allow-newer` or `allow-older` may rewrite. What it stores of a revision is `Latti.DerivedIndex.Reduce`'s, in the library `latti:cabal-reduce`: `pubgrub-cabal`'s `toStored` of `cabal-parsing-description`'s reading, the one place latti parses a `.cabal` file with `Cabal-syntax` (whether the index stores the model instead is TASK-104) |
| `Latti.Tarball` | unpacking a source tarball: cabal-install's `Tar.extractTarGzFile`, from `Compat.Tar`, for `tar` 0.7 only, and `GZipUtils.maybeDecompress` |
| `Latti.ResponseFile` | Cabal's `Program.ResponseFile`: a program's arguments written to a file and their escaping, for the build and the Ninja export |
| `Latti.Version` | the version of the running `latti`, in place of cabal-install's `Version`: the `--version` output (with the compiler and platform latti was built with), the HTTP user agent and `plan.json` |
| `app/Main.hs` | the command line, on `System.Console.GetOpt` |

## What was taken from Cabal and cabal-install-solver, and what changed

The import closure of the modules above in Cabal 3.18.1.0 is 145 of its 147
modules, about 53,000 lines, plus all 51 modules of cabal-install-solver
3.18.1.0, about 8,000 lines: the solver links Cabal too, so it comes along
for its types to agree with the builder's. latti has 68 modules under
Cabal's module names, about 15,400 lines, in their original formatting,
and 11 modules of `cabal-install-solver`, about 1,100 lines: the
types the plan is made of, since PubGrub resolves in place of the modular
solver. The `Cabal` and `cabal-install-solver` packages are not in the build
plan.

**Removed from Cabal:**

- `Distribution.Backpack.ComponentsGraph`, a package's component graph
  read from the description: `Latti.ComponentGraph` makes it from the
  package model, in the same order, and the build information of the
  components (`Latti.ComponentBuildInfo`) is made over it rather than
  over the components requested. A cycle is reported in one message, where the
  planner and Backpack's configure each had one;
- `Distribution.Backpack.ConfiguredComponent`, what a component
  includes read from the description: `Latti.ComponentIncludes` reads
  it from the package model, the libraries of `build-depends` and
  `mixins` with their renamings and the executables of
  `build-tool-depends`, and mix-in linking (`Latti.MixinLinking`) takes
  it from there. The libraries a component names that are not available
  are reported together, where Cabal stopped at the first;
- `Distribution.Backpack.LinkedComponent`, `MixLink` and `UnifyM`, mix-in
  linking, with `ModuleScope`, `PreModuleShape`, `ModSubst` and
  `Distribution.Utils.UnionFind`: `Latti.MixinLinking` links a component
  in plain steps, its unifier over a union-find held in a value rather
  than in `ST` references, and its errors are values. The units and
  shapes it gives are Cabal's: a unit unified with a definite unit reads
  back as the definite one, as in Cabal's union-find. The problems of a
  component's includes (a `requires hiding`, a requirement renamed
  twice or not required, a module not exposed) are reported together,
  where Cabal stopped at the first module not exposed; a unification
  that fails is one message, where Cabal gave two; a re-export of a
  promised unit, which latti never has, is not provided for;
- `Distribution.Backpack.ReadyComponent` and `Configure`, with
  `PreExistingComponent`, instantiation and the build information of a
  unit's components: `Latti.Instantiation` gives the instances, for the
  planner and for the provider, and `Latti.ComponentBuildInfo` links a
  unit's components from its dependencies' registration records and
  makes their build information. The units, their order and their
  build information are Cabal's. The package of a unit whose module
  fills a requirement is read off the unit's record wherever it is in
  the dependency closure, where Cabal named a unit outside the direct
  dependencies `nonexistent-package-this-is-a-cabal-bug`; the
  component graphs Cabal's configure wrote to the debug log are not
  written;
  and a unit whose dependency is missing is reported without Cabal's
  advice about indefinite packages installed elsewhere, which latti
  never reads;
- `Distribution.Simple` (`defaultMain` and the `UserHooks` interface) and
  `Distribution.Simple.UserHooks`. latti runs no Cabal phase in-library:
  `Distribution.Client.InLibrary` keeps the configure action of a
  Configure unit and the component targets, and `Latti.Analysis.Component`
  lists a component's actions;
- GHCJS and UHC: `Distribution.Simple.GHCJS`, `Distribution.Simple.UHC` and
  the dispatch on compiler flavour in `Build`, `Configure` and `Register`,
  which know GHC only;
- the package checker, `Distribution.PackageDescription.Check.*`, 5,000
  lines. Cabal runs it at the end of configure and refuses a package it
  finds impossible to build; latti's configure does not run it;
- `Distribution.Simple.Haddock` and `Distribution.Simple.Bench`, with the
  haddock and bench phases of the builder and their flag filters and flag
  builders in `SetupCompat` and `ProjectPlanning`. latti has no `haddock`
  or `bench` command. The haddock and benchmark settings of the
  configuration are not read, but for `documentation: True`, which
  compiles with `-haddock`;
- the repl entry points left in `Distribution.Simple.Build` and
  `Distribution.Simple.GHC`, and `InLibrary.repl`; with the build driver
  (below) the repl branches of the compile, extra-source and link code
  and `runReplOrWriteFlags`;
- the build driver:
  `Distribution.Simple.Build`'s `build_setupHooks`, `buildComponent`,
  `preBuildComponent`, the hooks runners and the `detailed-0.9` test suite
  as a library and a stub (`testSuiteLibV09AsLibAndExe`; the interface is a
  non-goal, `DESIGN.md` §15, and a unit with one is refused);
  `Distribution.Simple.GHC.Build` and `Build.Inputs`
  (`PreBuildComponentInputs`); `GHC.buildLib`, `buildExe` and `buildFLib`;
  `Distribution.Simple.ShowBuildInfo` and the `build-info.json` dump, which
  `latti plan` replaces (`DESIGN.md` §13). What stays of `Build` is the
  type of the autogenerated files; there is no internal package db,
  every unit having its own, and a test suite or a benchmark is a
  program in the unit (`Latti.Unit`), not an executable made of one. `GHC.Build.Modules`, `ExtraSources` and
  `Link`, with `GHC.Internal`'s option functions and the rendering of
  `GhcOptions`, are replaced by `Latti.Analysis.Compile`,
  `ExtraSources`, `Link` and `Ghc`: what they decide, argument for
  argument, without their spawns, over the unit's component
  (`Latti.Unit`) in place of a `BuildInfo` and a `LocalBuildInfo`; each
  is a pure function to a list of steps, `Latti.Analysis.GhcStep`,
  which `Latti.Analysis.Component` turns into `Latti.Action` steps
  holding commands. No `GhcOptions` record is made, and the type is
  gone with its renderer: the Setup executable's compile is rendered
  the same way (`setupCompileCommand`). `Distribution.Simple.Hpc`,
  which says where a way's `.mix` files go, is in
  `Latti.Analysis.Compile`;
- the autogenerated files' generators, which read a `LocalBuildInfo`:
  `Build.builtinAutogenFiles`, `PathsModule.generatePathsModule`,
  `PackageInfoModule` and `Macros.generateCabalMacrosHeader`.
  `Latti.Analysis.Autogen` writes the files from the unit
  with the same templates (`Build.Macros.Z`, `PathsModule.Z`,
  `PackageInfoModule.Z`); `Build.Macros` keeps the version macros of a
  Setup's `setup_macros.h`;
- the preprocessor driver: `PreProcess`'s
  `preprocessComponent`, `preprocessFile`, `preprocessExtras` and the
  `PreProcessor` record of closures, with `ppOrdering` (never anything
  but `unsorted`) and the sdist variant; the builders `ppHsc2hs`,
  `ppC2hs`, `ppAlex`, `ppHappy` and `ppCpp` are one pure
  `preprocessorInvocation` to a `Latti.Invocation`
  (`Latti.Analysis.Preprocess`), over the unit's component in place of
  a `BuildInfo` and a `LocalBuildInfo`, looking programs up in the
  configured db rather than on the search path again; nothing is left
  of the module. The
  `build-info.json` reader of `ShowBuildInfo` goes with the build driver;
  the runtime paths (`Latti.Analysis.Link`, Cabal's `depLibraryPaths`)
  are pure, without the canonicalisation of the dependencies' library
  directories;
- the test driver: `Distribution.Simple.Test`, `Test.ExeV10` and
  `Test.LibV09`, and `Build.addInternalBuildTools` with them; a test run
  is an edge of the export, which `Latti.Build` runs;
- the copy phase and the store: `Distribution.Simple.Install`
  whole, `GHC.installLib`, `installExe` and `installFLib`,
  `Distribution.Client.Store` and the image directory; `Register` keeps
  `generalInstalledPackageInfo` and gains the one
  record shape, `unitInstalledPackageInfo`, written `${pkgroot}`-relative
  by `relocatableRecord`; its Setup command, registration scripts,
  `unregister`, and the inplace, absolute and relocatable record shapes
  are gone, and so are the ABI hash (`GHC.libAbiHashOptions`, the
  `AbiHash` action, `Register.abiHash`), which nothing reads, and the
  install-dir templates of `userInstallDirTemplates`;
- `sdist`: `Distribution.Simple.SrcDist`, with the `Clean`, `SDist` and
  `Hscolour` flag modules;
- `Distribution.Simple.BuildToolDepends`. With it, each reader translates
  legacy `build-tools` entries again, and not against the same
  executables: the lock's edges and the tools namespace against none, as
  cabal's modular solver does, the configured components and pubgrub
  against all of them. The package model translates them once, as it
  reads the file (`latti-package`), and every reader takes
  `build-tool-depends` as it stands. On the Hackage index no package has an executable named like one
  of the known tools in a package of another name, the one case where the
  two answers differ;
- the configure phase of `Distribution.Simple.Configure`:
  `configure` and `preConfigurePackage`, the `Setup.hs` entry point that
  rediscovers the compiler and re-solves the package, and with them
  `computePackageInfo`, `configureFinal`, `configurePackage`,
  `configureComponents`, the dependency selection, the hooks runners, the
  `pkg-config` query and the persisted `setup-config`
  (`writePersistBuildConfig` and its readers), 1,500 lines. What remains
  is what the planner, the environment and `Latti.Provider` call: the
  compiler probes, `getInstalledPackages`, `adjustBuildOptions`, the
  required-program and `pkg-config` flag helpers, the foreign-library
  check. `Distribution.Simple.ConfigureScript` stays, for the configure
  action of a Configure unit; it takes the build directory from its flags
  rather than looking for it;
- script support (`cabal run script.hs`, `DESIGN.md` §15): the
  `fake-package` placeholder (`Distribution.Types.PackageName.Magic`), the
  `-x hs` script input of `GhcOptions`, the preprocessing exemption and the
  main-file special case in the GHC builder, and the script error
  constructors in `Distribution.Client.Errors`. A main file is Haskell by
  its extension and nothing else.
- what nothing in latti reaches: the `SetupHooks` rules machinery
  (`SetupHooks.Internal`, `Rule` and `Errors`); the `Setup.*` flag types
  of the phases latti does not run (`Benchmark`, `Copy`, `Install`,
  `Repl`, and of `Haddock` all but `HaddockTarget`); `Program.Ld`,
  `Script`, `Strip` and `Hpc`; `Test.Log`, `TestSuite`,
  `GHC.EnvironmentParser`, `FileMonitor.Types`, `Utils.Json` and
  `Backpack.DescribeUnitId`; `CCompiler`, whose list of C source
  extensions is `Latti.Analysis.Sources.cSourceExtensions`; the error
  constructors nothing throws, the instances nothing uses (`Binary`,
  `Structured`, `Parsec`, `Pretty` and others) and every derived `Read`;
- `cabalGitInfo`, `cabalCompilerInfo` and the `Paths_Cabal` dependency.
  `cabalVersion` is the constant 3.18.1.0, the release this code comes from;
  the planner uses it for every in-library Setup and as the lower bound of
  the Cabal it picks for an external Setup.

**Removed from cabal-install-solver:** the modular solver,
`Distribution.Solver.Modular` and its 26 modules, about 5,700 lines, with
the types only it reads (`DependencyResolver`, `SummarizedMessage`, `Flag`,
`InstalledPreference`, `PackagePreferences`, `Variable`, `Settings`,
`PackageFixedDeps`, and of `PackagePath` all but `Qualifier`); with it go the solver half of
`Distribution.Client.Dependency` and the solver settings of the project
configuration, which latti's project file never sets. `Latti.Solve`
resolves with PubGrub (`DESIGN.md` §5). The types of the plan the
solver gave, `SolverPackage`, `InstSolverPackage`, `ResolverPackage`
and `SolverId`, are gone too: the resolved plan is `Latti.Resolved`'s. The
`debug-tracetree` and `debug-expensive-assertions` build modes and the
`edit-distance` dependency are gone too.

**Changed in cabal-install-solver:** `ConstraintSource` has the four
sources latti's constraints come from: the project file, a target, a
package's flags and enabled stanzas, and profiled dynamic libraries.
`Latti.Solve` holds locked packages itself, not through constraints.
`SourcePackage` carries the package model (`srcpkgModel`), lazy, in place
of the description; resolution, the lock and the planner read it
("Is it the design?").

**Changed in Cabal:** `cabal_macros.h`, which `Latti.Analysis.Autogen`
writes, defines `TOOL_VERSION_` and `MIN_TOOL_VERSION_` macros for the
GHC installation's programs and the tools the component declares, not
for every configured program: Cabal's header also records the C
compiler, `pkg-config` and `strip` found on the PATH, which no package
declares and which made the export differ between machines (`DESIGN.md`
§8). No package in latti's closure tests those macros.

**Unchanged:** everything else, including Backpack's ids and module shapes (`Distribution.Backpack.Id`, `FullUnitId`, `ModuleShape`), the program
database, `GHC` (less its three `build*` entry points and its installs),
and the `Setup.*` flag types of the phases latti runs.

The behaviour differences from the `Cabal` library are the three above:
Cabal's package checks are not run, GHC is the only compiler, and
`cabal_macros.h` has tool macros for declared tools only.

## Logging

cabal's `Verbosity` is gone, and with it the inherited habit of deciding at
every call site whether, where and how a message is shown (`DESIGN.md` §13).
Two modules of Lattice's own replace it:

- **`Latti.Logger`.** Contravariant logging on `co-log-core`: a `Logger` is a
  `LogAction IO Message`, passed as an argument, and code that has something
  to say emits a message at one of co-log-core's four severities (Debug,
  Info, Warning, Error). The sink is built once, in `Main`, from the command
  line: it drops what is below the threshold (`-q`: Warning; default: Info;
  `-v`: Debug), writes each message as one locked, flushed line to stderr,
  and prefixes warnings and errors. `Message` is a sum type: `Text` for
  inherited code, and typed events for Lattice's own reports, a package's
  status (`StatusEvent`, in place of cabal's `progressMessage`, with the
  reason a unit builds), the plan (`PlanEvent`), the end of a build that
  built something (`FinishedEvent`) and what happened to the lock
  (`LockEvent`). `styledLines` renders each as lines of styled spans, a
  build's plan as none outside `--dry-run` and `-v`, since its units are
  announced as they build: the terminal shows them with
  `lipstick` under `--color`, a build log as their plain text, and
  `--message-format json` renders
  as objects with their fields, one per line on stdout, plain messages
  included as `{"type": "message", "severity", "text"}`. There is no notice level: cabal's
  `notice` is Info here, its `info` and `debug` are Debug. A sink that needs
  to be quieter for a sub-step is `quieter logger`, a contravariant map that
  demotes each message one step, in place of cabal's `lessVerbose`. Fatal
  errors are plain exceptions, thrown where they happen (`die'`,
  `dieWithException`) and rendered once, by the handler in `Main`, at Error;
  they carry no verbosity, timestamp or call stack, and nothing is wrapped
  to 79 columns.
- **`Latti.Process`.** Where a child process's streams go is a `Stdio`,
  passed beside the logger and consumed by one spawn site,
  `runProcessWith`, which logs the command at Debug and never closes a
  handle it was given. A process started during a build is `detached`: no
  stdin, stdout and stderr to one handle, so a log keeps the order the
  process wrote in. A build log is `withBuildLog`: the logger fanned out to
  the file, plus the file as the process sink. Test suites get `terminal`.
  Under the live area an edge's process is `piped`: stdout and stderr read
  a line at a time, each line to the edge's log and window (`Lines`).
- **`Latti.Console`.** The live area (`DESIGN.md` §13, "Terminal output"):
  one window per running edge with the last lines of its stdout, drawn
  below everything else on stderr, redrawn by a thread of its own, and
  erased when the build ends. The logger's sink for it, `consoleLogger`,
  prints each message above the area.

What survives of `Distribution.Verbosity` is `VerbosityLevel`, the level
that tells the tools how chatty to be (`ghc -v`, `Setup -v3`): latti's
`-vv`, a plain configuration value in the setup flags
(`buildSettingToolVerbosity`, `toolVerbosity lbi`), never read off the
logger. The `+flag` syntax, output markers, timestamps, call-stack traces,
`VerboseException`, the `rawSystem*` family's handle juggling and
`verbosityHack` are all gone.

## No `Distribution.Compat`

No module in latti imports a `Distribution.Compat` module, with two
exceptions: `Distribution.Compat.CharParsing`, because latti's `Parsec`
instances are written with the `CharParsing` class methods and `Cabal-syntax`
exports them from nowhere else, and `Distribution.Compat.Lens`, which
`DesugarBuildTools`, the rewrite of `build-tools` that
`description-differential` applies to `Cabal-syntax`'s description, and
its suite import. latti builds with one GHC, so the
compatibility layer has nothing to smooth over; what it carries is
explicit:

| upstream | latti |
|---|---|
| `Compat.Prelude` (`Cabal-syntax`), and the solver's `Distribution.Solver.Compat.Prelude` over it | the implicit `Prelude` plus explicit imports from `base`, `containers`, `binary`, `deepseq`. `gmappend`/`gmempty` are `deriving via (Generically T)`; `catchIO` is `safe-exceptions`' (`Control.Exception.Safe`); `<<>>` is `<>` |
| `Compat.Graph` (`Cabal-syntax`) | `Distribution.Utils.Graph`, the same code cut to what latti uses, with the `IsNode InstalledPackageInfo` instance that `Cabal-syntax` defines against its own class |
| `Compat.Binary`, `Compat.DList`, `Compat.NonEmptySet` (`Cabal-syntax`) | `Data.Binary`, a reversed-list accumulator in `Lex`, `Data.Foldable.toList` |
| `Compat.Stack` (Cabal) | `GHC.Stack`; `WithCallStack a` is `HasCallStack => a` |
| `Compat.Async` (Cabal) | the `async` package |
| `Compat.CopyFile`, `Compat.Process`, `Compat.Internal.TempFile` (Cabal) | `Simple.Utils`, their main importer; `openTempFile` from `System.IO` |
| `Compat.Environment` (Cabal) | `System.Environment`; the Windows `getEnvironment` that upper-cases names in `Program.Run` |
| `Compat.Time` (Cabal) | `Distribution.Utils.ModTime` |
| `Compat.GetShortPathName`, `Compat.ResponseFile`, `Compat.SysInfo` (Cabal) | inlined into `ConfigureScript`; `GHC.ResponseFile`; deleted, unused |

The moved code leaves out its unused functions (`copyFileChanged`,
`openNewBinaryFile`, `expandResponse`, and some of `Graph`'s API). The
Windows branches of the moved code were checked by reading, not by a
Windows build.

## The configured units

cabal-install's planner node, `ElaboratedConfiguredPackage`, is one
record of about ninety fields, built with seven of them set to `error`
thunks and updated at each later phase; its component id is a hash of
the half-built record, which works only because the hash never reads the
fields that are still bottoms. latti makes its own configured unit
(`Latti.Unit`) instead, in `Latti.Unit.Make`, from layers, each computed
once from the ones before it and never changed afterwards:

| layer | holds | computed by |
|---|---|---|
| the resolution's | the package's source and its hash, its model, its flags, its available stanzas and what each component depends on | `Latti.LockedPlan`, as a package of the resolved plan (`Latti.Resolved`) |
| the model configured | the package model configured for its flags, platform and compiler, and the description `finalizePD` would make, rendered from it once | `configureModel` |
| the profile | the project configuration applied to the package: build options, programs and their arguments, test settings | `Latti.Unit.Profile` |
| a component's unit | what it includes, its id, its mix-in linking | `componentUnit`, with `Latti.ComponentIncludes`, `Latti.UnitId` and `Latti.MixinLinking` |
| a package's unit | for a package built whole, its components' dependencies and its Setup's | `wholePackageUnit` |
| instances | the unit of every instance of an indefinite unit the others need | `instantiate`, with `Latti.Instantiation` |

A unit's id is a hash of the layers below it and of its dependencies'
ids (`unitIdInputs`), so the identity is known before the unit is, and
nothing refers back to it. Every unit's id is that hash (cabal-install
gives local packages `-inplace` ids); a workspace package has no source
hash, so its id is stable across edits. A package's units are made from
its layers and its dependencies' units, and from three things of the
whole resolved plan, computed once (`Context`): the library ways, since a
package is built with a way that a package depending on it asks for; the
Cabal a Setup executable speaks, the version in the closure of its setup
dependencies; and the definite units installed with the compiler, which
linking may meet.

**The plan and the environment.** The plan says what to build, for one
compiler and platform (`ElaboratedSharedConfig` is those two and nothing
else), and holds nothing about this machine: no program paths, no store,
no build directory, no package db. The unit does not hold the three facts
cabal-install stores on its node that are about the machine, the paths of
its build-tool dependencies, the compiler's configured programs and their
paths; it keeps the program *arguments*, and the hash reads a normalised
copy of them (`profileProgramArgsNormalised`, computed once with the
program versions), which is how the hash stays a function of the plan
alone.
Where things are comes from two places, kept apart because they answer to
different owners. The `BuildEnvironment` (`Latti.ConcretePlan`) is what
the machine provides: the configured programs, the package dbs, what
`pkg-config` says and the installed packages. `rebuildInstallPlan`
returns it next to the plan, built every run from the toolchain probes
(`Latti.Toolchain`). The `DistDirLayout` is project configuration: the
project root and the build directory, `.latti`, which say where the
project's own build products go. The planner finds the project file and
the project's packages through it. After pruning, `concretise` attaches
both to the unit as a
`ConcreteUnit`: its directory
and the layout inside it, its own package db and the stack of its
dependencies' dbs, source directory (a checkout, or where the tarball is
unpacked under `.latti/src`), program paths and build-tool paths. The
dry run, the build and `plan.json` read the concrete plan, the
environment, and from the layout only the project root and the build
directory, which root the graph's paths and hold the traces; the lock
sees only the pure plan. This is cargo's `Unit` against its `CompilationFiles`,
and the target graph of `DESIGN.md` §8 before any path exists.

## The build path, enumerated

`DESIGN.md` §8 ("The action vocabulary") names the node kinds a unit's
analysis yields. This table maps each inherited function on the build
path, every spawn and file write from `buildSelected` down to `runGHC`,
to its kind and to what latti has in its place.

| inherited function | kind | in latti |
|---|---|---|
| `ProjectBuilding.rebuildTargets`, `InstallPlan.execute` | the executor, unit level | `Latti.Build.buildGraph` runs the export's graph through `latti-engine`: one suspending scheduler over every unit's edges, a unit boundary an ordinary edge |
| `ProjectBuilding.rebuildTargetsDryRun`, `PackageFileMonitor` | the rebuilder | the engine's constructive traces, one per edge, in `.latti/cache/traces`; `Latti.Build.checkGraph` answers the plan report. The traces also decide whether a preprocessing or an extra-source compile runs, where Cabal compares the output's age with the source's |
| `ProjectBuilding.rebuildTarget`, `asyncDownloadPackages`, `withTarballLocalDirectory`, `unpackPackageTarball`, `moveTarballShippedDistDirectory` | fetch, unpack | the unit record's `Source`; fetch and unpack edges in the export; `Latti.Build.ensureSources` fetches and unpacks every tarball unit before the graph is made, in sequence, where `asyncDownloadPackages` downloads ahead of the build |
| `ProjectBuilding.createPackageDBIfMissing` | executor bookkeeping | the registration edge writes the unit's own db |
| `UnpackedPackage.buildAndRegisterUnpackedPackage`, `PackageBuildingPhase` | the unit record | `Latti.Analysis.UnitBuild`, which the export alone reads; nothing interprets it |
| `InLibrary.configureAction`, `ConfigureScript.runConfigureScript` | configure | the configure edge of a Configure unit, which writes the `.buildinfo` and a stamp the unit's later edges wait on (order-only); the script also runs while the graph is made, so that what the `.buildinfo` adds is in the actions |
| `UnpackedPackage.compileSetupExecutable`, `updateSetupScript`, `compileSetupScript` | setup compile | `SetupExecutable` in the unit record names the build type, the Cabal version and the packages; the compile is the export's `ghc setup` edge, with `setupCompileCommand` |
| `UnpackedPackage.runSetupExecutable`, `SetupFlags`, `SetupCompat` | setup phase | one step per phase in the unit record, holding its flags and arguments; the export's `setup` edges, with `setupCommandArgs` and `setupEnvironment` |
| `InLibrary.build`, `Build.build_setupHooks`, `buildComponent`, `preBuildComponent` | the component action list | `Latti.Analysis.Component.componentActions`, a list of `Latti.Action` steps; the build runs the export's edges of those steps |
| `Build.builtinAutogenFiles`, `PathsModule`, `PackageInfoModule`, `Macros` | autogen | `Latti.Analysis.Autogen` makes the files from the unit, its dependencies' units and the versions of its programs, with Cabal's templates; the `Autogen` step holds their contents, and a `write` edge per file writes it |
| `Build.createInternalPackageDB`, `addInternalBuildTools` | executor bookkeeping | not in latti: an in-library unit is one component, or a pre-1.8 package whose executables cannot depend on its library or its build tools |
| `PreProcess.preprocessComponent`, `preprocessFile`, `ppHsc2hs`, `ppC2hs`, `ppAlex`, `ppHappy`, `ppCpp` | preprocess | one `Preprocess` step per source, its `Invocation` from `Latti.Analysis.Preprocess.preprocessorInvocation`, and a `CopyFile` step for the hs-boot; the suffix lookup is the inventory's (`Latti.Analysis.Sources`) |
| `PreProcess.preprocessExtras`, `ppHsc2hsExtras`, `ppC2hsExtras` | preprocess | `hsc2hs`'s C file is a declared output of the `Preprocess` step when the source has a `#def`; `c2hs`'s always is, written empty if c2hs wrote none, so no step looks for the C files after preprocessing |
| `Build.generateCode` | an action of the suite's unit (§8) | not in latti: the package model does not hold `code-generators`. A test suite keeps the directory they would write into among its source directories, as Cabal has it |
| `GHC.Build.build`, `Modules.componentInputs`, `findExecutableMain` | planning query | the inventory's `sourcesMain`, looked up before preprocessing, predicting a preprocessed main |
| `Modules.buildHaskellModules` | compile | `Latti.Analysis.Compile.compileSteps`, pure: one `Compile` step per way or dynamic-too pair and a `CopyDirectory` step for the `.mix` files, and `buildOpts :: BuildWay -> GhcOptions` for the link |
| `ExtraSources.buildAllExtraSources`, `GHC.Build.Utils.checkNeedsRecompilation` | compile extra source; rebuilder | `Latti.Analysis.ExtraSources.extraSourceSteps`, pure, one `CompileExtra` step per source and way; whether it runs is the engine's traces' decision |
| `Link.linkOrLoadComponent`, `linkLibrary`, `linkExecutable`, `linkFLib`, `Ar.createArLibArchive`, `Ld.combineObjectFiles` | link | `Latti.Analysis.Link.linkSteps`, pure: `Archive`, `CombineObjects`, `Link` and `Rename` steps per wanted way; the objects are a pure list, without `getHaskellObjects` (no `-split-objs`); `runtimePaths` is pure (`getRPaths` and `depLibraryPaths` without canonicalisation), and the `extra-lib-dirs` go to the linker as written |
| `Build.buildComponent`, the `CLib` inplace registration | register inplace | not in latti: no in-library unit has a later component that needs its library registered (see `createInternalPackageDB`), and a unit registers once, into its own db, by its registration edge |
| `Install.install_setupHooks`, `copyPackage`, `copyComponent`, `installDataFiles`, `installIncludeFiles`, `GHC.installLib`, `installExe`, `installFLib` | copy | not in latti: outputs land in the unit's directory and the record points there; `install-includes` and `data-files` are planning queries of the inventory, with one `CopyFile` step per file into the unit's `include/` and `data/`; stripping, when it is on, is a field of the link or archive step |
| `UnpackedPackage.copyPkgFiles`, `Store.newStoreEntry` | executor bookkeeping | not in latti: there is no store, no image and no commit ("Is it the design?") |
| `Register.register`, `generateRegistrationInfo`, `GHC.libAbiHash`, `HcPkg.register`, `recache` | abi hash, register | no ABI hash, since nothing reads it; the registration edge writes the unit's records (`Latti.Provider.unitRecords`, one shape, `${pkgroot}`-relative) into its own db and runs `ghc-pkg recache`, with no Setup round trip in-library |
| `Test.test`, `ExeV10.runTest`, `Hpc.markupPackage` | test | the unit record's `TestRun`s; each is the export's `test` edge, run by `Latti.Build`, and reached in the Ninja export through its `test` target. `Hpc.markupPackage` and `Program.Hpc` are not in latti: the `hpc markup` report is not an edge, and nothing turns coverage on |
| `UnpackedPackage.unitProgramDb`, `ConcretePlan.buildEnvironment`, `queryPkgConfig`, `GHC.configure`, `Internal.configureLd`, `getGhcInfo`, `getExtensions` | toolchain probes, planning queries | the build environment, from the probes `Latti.Toolchain` keeps; `unitProgramDb`, a unit's programs projected from the environment's, with its build tools at the plan's paths, built or not, so that the plan is the same before a build and after one. GHC's invocation is pure: latti puts neither the build tools' directories on its `PATH` nor the data-dir variables in its environment ("Is it the design?") |

## What has been checked

Each of these is run, not inferred, on Linux with GHC 9.12.

- `cabal build all` from the repository root builds with zero warnings,
  and `cabal test latti` passes its twelve suites: `projectfile` (94
  cases), `lock` (81), `buildtools` (8), `depfile` (14), `cmd` (8),
  `path` (30), `listing` (12), `workspace` (5), `graph` (14),
  `modulegraph` (7), `indexbyversion` (336) and `relax` (106,467
  ranges).
- `cabal run solver-differential` over every revision of the Hackage
  index and over the cabal repository finds no file whose converted
  model the solver reads differently from `Cabal-syntax`'s description
  ("The package model at the solver's boundary", above).
- `cabal run latti-projects` builds each fixture under `test/projects`
  from a fresh build directory and checks what it promises
  ([`test/projects/README.md`](test/projects/README.md)): a dependency
  from Hackage built and a test suite run (`with-split`), `latti run`'s
  environment and exit status, mix-in linking (`backpack`), a Configure
  unit's `.buildinfo` reaching the library and the executable, inputs
  found only by building (`discovered`), the Setup of a Custom and of a
  Hooks package compiled against a Cabal built as a dependency, and
  `custom-no-setup` refused after solving, naming the package and the
  stanza to add. A second run is "Up to date"; the lock is written by
  the first build, read by `--locked` runs and solved around when it no
  longer fits.
- The same runner exports each buildable fixture with `latti plan
  --format ninja` from a fresh copy and builds it with `ninja`: the export
  fetches the dependencies from Hackage with the hash checked, a second
  `ninja` has nothing to do, `ninja test` passes, and the executables
  print what the build's do.
- latti builds itself cold, from a fresh `.latti` with only the
  package cache kept. Measured on Linux with GHC 9.12: 99 units, 88 of
  them libraries with a db, 85 tarballs unpacked under `.latti/src`,
  in 847 seconds, which is the cost of building dependencies per project
  that the §9 store is to remove; a second `latti build` reports "Up to
  date" in 3 seconds. `alex`'s templates are under its unit's `data/` and
  `network`'s headers under its `include/`; no record points into a
  source tree. The records read `${pkgroot}/build` and
  `${pkgroot}/include`, and the self-built `latti run ghc -e` compiles
  and runs against them.
- latti's own Ninja export, written from a fresh copy of the repository
  with only the package cache kept and built with `ninja`: about 1070
  edges, 85 tarballs fetched by `curl`, `network`'s configure script and
  the plan-built `hsc2hs` among them; a
  second `ninja` has nothing to do. `ninja test` on the export runs the
  `latti-parsing` `spec` suite, `projectfile` and `lock`, and they pass.
  The `latti` that `ninja` built runs, and builds the project.
- The fixpoint, `mise run bootstrap-check` (`bootstrap/check.sh`), which
  CI runs on every push: the `latti` the committed export builds writes
  that export back byte for byte, `ghc.ninja` aside. The exporter leaves
  a file it would write unchanged alone, so an export written over
  itself keeps the build up to date.

Not checked: Windows, and the export's `cmd` rendering with it; macOS's
`shasum` in the export's download edge; a package with
`pkgconfig-depends`; coverage (`--enable-coverage`), whose report path is
kept but was not run; a tarball that ships a `dist/` of preprocessed
sources (`DESIGN.md` §8), which no fixture has. Of solving around a lock
(`Latti.Solve.resolveAroundLock`), `latti-projects` checks on
`with-split` that adding `splitmix` adds one entry and moves nothing,
that tightening `split`'s bound moves `split` only, and that a
constraint added to the project file moves the package it rules out
only, for a version and for an automatic flag; the `lock` suite pins
the line for each kind of constraint a lock does not meet, and checks
that the pin check passes a package that left the workspace, and
checks on a toy project that a constraint an installed package of the
main plan does not meet is a mismatch of the plan made from a lock, and
that one on a package only a Setup uses, or the plan does not use, is
none; `latti-projects` adds such a constraint on `containers` to
`with-split` after locking. Of a
manual flag set through a constraint, the `lock` suite checks on a toy
index that the solver resolves what the package needs with the flag so
and that the plan has it, from the resolution and from a lock, and
`latti-projects` checks the plan of `with-split`, from its lock and
from none. Of
`allow-newer:` and `allow-older:`, `latti-projects` locks `relax` under
each form of each field for a workspace package's own bound, and under
each field for a dependency's. That
requiring a newer `splitmix` releases `splitmix` alone, and keeps
`random` at its locked version although a newer one is in the index, is
in no suite.

## Building

latti is part of the repository's root `cabal.project`. Its only dependency
from the Cabal family is `Cabal-syntax` 3.18 from Hackage. The solver,
`pubgrub` and `pubgrub-cabal`, comes from Hackage too:

```console
cabal build latti
cabal test latti
cabal run latti -- --help
cabal run latti-projects
```

latti also builds itself, without cabal ("Self-hosting", below):
`bootstrap/<platform>-<compiler>/` holds the Ninja export of
`latti:exe:latti` from the repository's `latti.lock`, and
`bootstrap/bootstrap.sh` runs `ninja` on the one for the machine's GHC
and installs the result into `.local/bin`. It needs `ghc`, `ninja`,
`curl` and `tar`, and on Windows an MSYS2 `sh` for `network`'s configure
script. The one path of the machine the build names, the compiler's
library directory where the boot packages are, is the variable
`ghc_libdir` in `ghc.ninja`, which the export writes with the directory
latti found, `bootstrap.sh` rewrites from `ghc --print-libdir`, and is
not committed. An export works with the
GHC installation it was made with only, since it names that
installation's boot packages by unit id: `ghc-packages` lists them,
`ghc-bindist` says which binary distribution it is, and `bootstrap.sh`
refuses any other GHC, with the `ghcup` command that installs the right
one. `bootstrap/export.sh`
rewrites the export with the bootstrapped latti (or the latti given),
and `bootstrap/check.sh` is the fixpoint check: the latti the export
builds must write the export back unchanged, which CI runs on every
push. The export is about 2.3 MB, most of it
`build.ninja` (1.7 MB); the exports are regenerated and committed whenever the
plan, the lock or the exporter changes. Only the Linux export exists; the
Windows one has to be made on Windows (the backlog's `windows-export` tasks).

### Self-hosting

The Ninja export is how latti comes to build itself.
The `latti` executable's Hackage closure is 32 libraries and two build
tools, `alex` (for `Cabal-syntax`'s lexer) and `hsc2hs`, all `Simple` but
`network`, which is `Configure` and uses `hsc2hs`; no Custom or Hooks
package; no happy or pkg-config. `cabal.project` turns off zlib's
`pkg-config` flag, so zlib links `-lz` from the default search path:
what pkg-config says (a library directory, C flags) differs between
Linux distributions, and the export would carry it, belonging to one
distribution as well as one GHC installation. So the bootstrap needs
build tools built from Hackage, alex and hsc2hs preprocessing and the
configure action from the first export, and never a Setup executable or
the `Cabal` library. `mise run bootstrap` is
`ninja` on the committed export for the host's OS and GHC installation
(`bootstrap/`, made by `latti plan --format ninja` from `latti.lock`),
and CI checks the fixpoint: the export the bootstrapped latti produces
must equal the committed one, which proves the export fresh and the
exporter deterministic, as the §9 digests need. The check is a script,
`bootstrap/check.sh`, rather than a Ninja validation: the export names
its own directory in its header and its `include` line, so the check
copies the committed directory aside, has the bootstrapped latti write
the export over it from the committed `latti.lock`, and compares the two;
a validation inside the build file could not compare a directory with
itself. The committed export is the Linux one; the Windows one has to be
made on Windows, from a lock that covers it (the `windows-export` tasks).
Section numbers (§N) below are `DESIGN.md`'s.

An export belongs to one GHC installation, not only to a platform and a
GHC version. Its commands and records name the boot packages by unit id
(§8), and GHC compiles those ids into the code it generates, so a build
of a unit against one installation's `base` does not link against
another's; two binary distributions of one GHC version have different
ids. The export lists them in `ghc-packages`, which `export.sh` writes
from the installation it ran on, and names that installation's binary
distribution in `ghc-bindist`; `bootstrap.sh` compares `ghc-packages`
with the GHC on the PATH and refuses a different one, saying how to
install the right one or build with cabal, and CI installs that
distribution with ghcup. `DESIGN.md` §13 has the alternatives this
rejects. Lattice provisioning GHC (§10, §15) is what would make an
installation a pinned input instead of a requirement.
