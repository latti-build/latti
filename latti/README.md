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
in as such modules (§17). The inherited code is not the design.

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
(`PLAN.md` M3).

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
| what a build keeps between runs | `.latti/cache/`: `plan.json`, `toolchain` (the probes, `Latti.Toolchain`), `traces` (the engine's, `Latti.Build`) and `environments/` (`latti run`'s) |
| every unit's build | `.latti/` in the project root: the project's packages and every dependency alike (`DESIGN.md` §17). A dependency's tarball is unpacked under `.latti/src/`; each unit builds in its own directory, `.latti/build/<unit>/`, named by its unit id, which holds its `build/`, its executables in `bin/`, its `package.db`, its `include/` of copied `install-includes` and its `data/` of copied `data-files`: `latti` itself is `.latti/build/latti-0.1.0.0-e-latti-<hash>/bin/latti`. There is no store |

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
`cabal-parsing-description`'s reading (`Latti.DerivedIndex.Reduce`,
`DESIGN.md` §16 item 18).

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
- **One build style, no store** (`DESIGN.md` §17). Every unit,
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
  phases consume is a projection of the plan node (`Latti.Provider`,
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
- **Planning caches nothing but the toolchain.** cabal-install caches the
  parsed project, the configured compiler and programs, the solver's plan
  and the elaborated plan between runs, each under a file monitor. latti
  reads and computes them every run: the lock holds the solver's output
  and the rest is cheap. What it keeps is `.latti/cache/toolchain`,
  the toolchain probes under a fingerprint of the installation
  (`Latti.Toolchain`), and
  `.latti/cache/traces`, the engine's (`Latti.Build`). Neither records
  the `latti` executable that made it; the toolchain record's format is
  versioned and an older one is probed over.

## What was taken from cabal-install, and what changed

The import closure of `ProjectPlanning` and `ProjectBuilding` in
cabal-install is 90 modules and about 45,000 lines. latti keeps 35 of them
under their cabal-install module names, plus one split out of
`ProjectPlanning` (`ProjectBuilding.SetupFlags`): 36 modules, about 12,500
lines. They are not kept diffable against upstream (`DESIGN.md` §17): the
planner's node type and its elaboration are restructured, and the plan is
split from the build environment, see [The plan node](#the-plan-node).
latti adds about 18,800 lines of its own: the 49 `Latti.*` modules of the
library, about 15,200 lines, `latti:cabal-reduce`, `app/` and `test/`.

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
| `ProjectConfig` | the project file and the workspace packages are read by planning tasks in the engine (`Latti.Workspace`; `DESIGN.md` §8), and `readWorkspace` turns what they found into configuration and source packages, in place of `readProjectConfig`, `findProjectPackages` and `fetchAndReadSourcePackages`; local and by-name packages only; `defaultProjectConfig` replaces the global config file. A workspace package's `.cabal` file is read into the package model (`Latti.Package.Read`), whose errors are the error and whose unknown-field warning is the only warning; no `GenericPackageDescription` is made of it |
| `ProjectConfig.Types` | fields for removed features dropped |
| `ProjectPlanning`, `ProjectPlanning.Types` | the plan node is built from layers, with no knot-tying, by one function per phase, and holds nothing about the build environment (see [The plan node](#the-plan-node)); `ElaboratedSharedConfig` is the compiler and platform only; the Setup flag builders are in `ProjectBuilding.SetupFlags`; `rebuildProjectConfig` reads the project file directly (no conditionals, no compiler needed); planning-failure reports, `repl`, the haddock and configure target actions removed. A package is configured by the package model (`Latti.PackageDescription`), not by `finalizePD` over a `GenericPackageDescription`, which no plan node carries: the build type, the `cabal-version`, whether there are test suites or benchmarks and a component's `pkgconfig-depends` come from the configured model, and the component graph, Backpack's configure and the unit hash's program arguments read the description rendered from it, which equals `finalizePD`'s there, so the unit ids are cabal-install's; a package the model cannot configure (a `main-is` outside the package) is a planning error, where `finalizePD` accepts it. `rebuildInstallPlan` takes the lock and how to use it (`LockUse`): the solver phase builds the plan from the lock (`Latti.LockedPlan`), from the versions it pins alone (`Latti.IndexByVersion`), solves around it when it does not fit, or solves when there is none, reading the whole index only to solve; elaboration takes the source hashes from the lock and looks up only the rest; `solverParams`, in place of `planPackages`, is the solver's inputs without the solving, so both paths see the same source packages |
| `Dependency`, `HashValue` | the solver's inputs and the check of a plan, with the solver gone: `DepResolverParams` is the constraints and the installed and source packages that `Latti.Solve` reads, made by `basicInstallPolicy`, `addConstraints` and the `allow-newer` and `allow-older` rewrites, which rewrite the package model (`Latti.Relax`); `validateSolverResult`, for the plan built from a lock or a resolution, which reads each package's model configured for its flags (`Latti.PackageDescription`); `hashValueFromBytes`; `relaxesPackage`, which releases `allow-newer` and `allow-older` may rewrite |
| `RebuildMonad`, `FileMonitor`, `Glob` | **removed**: the engine's traces are the build's rebuilder (`Latti.Build`), and planning keeps nothing between runs but the toolchain (`Latti.Toolchain`); the project file, the `.cabal` files, the index (with a lock, the pinned versions) and the plan are read and computed every run, until planning's tasks have traces (`DESIGN.md` §17) |
| `ProjectBuilding`, `UnpackedPackage`, `PackageFileMonitor`, `ProjectPlanOutput`, `SourceFiles` | the engine runs the export's edges (`Latti.Build`). `ProjectBuilding`, `PackageFileMonitor` and `SourceFiles` are **removed**, and with them `Client.SrcDist` and `Simple.SrcDist`, the repl phase and the running installed package index that `ProjectBuilding` keeps in a `TVar` (one `ghc-pkg dump` at startup, an insert after each registration); the unpacking is `Latti.Build.unpackSources`, the build's outcomes (`ProjectBuilding.Types`, `Types.BuildResults`) are `Latti.Build`'s, and a tarball whose SHA-256 is not the plan's (with a lock, the lock's) is refused before unpacking. `ProjectPlanOutput` keeps `plan.json` only; `UnpackedPackage` keeps `unitProgramDb` (the environment's programs with the unit's build tools at the paths the plan gives them; nothing searched but a `build-tools` entry the plan does not build) and the Setup executable's options (`SetupScriptOptions`, its compile options, command line and environment), which the export reads, and runs nothing. Both run on the concrete plan (`Latti.ConcretePlan`) and take the build environment, instead of the shared configuration and the two layouts; neither imports `DistDirLayout`: a unit's build and source directories are fields of the concrete unit, and `plan.json`'s path is passed in |
| `InLibrary` | `configureAction` and `componentTargets`, for the export. `configureAction` is the configure action of a Configure unit: Cabal's `runConfigureScript`, then the `.buildinfo`, read by `Latti.PackageDescription`, merged into the main library and the executables, as Cabal's `autoconfSetupHooks` do. No configure step, no hooks, and no build phase: `Latti.Analysis.Component` lists a component's actions, and Cabal's `build_setupHooks` and `buildComponent` are not kept. Nothing is carried between components: Cabal registers each library of a per-package build into an internal package db and puts the package's own build tools on the path, which no in-library unit needs (a unit is one component, or a pre-1.8 package) |
| `ProjectBuilding.SetupFlags` | the `setupHs*` flag builders of `ProjectPlanning`, with its sanity checks and `determineCoverageFor`, rendering a concrete unit as Setup flags |
| `SetupCompat` | the `filter*Flags` functions from cabal-install's `Setup`, for the phases latti runs |
| `UserConstraint` | the constraint half of cabal-install's `Targets`, unchanged |
| `Types.Repo` | the `Binary` and `Structured` orphans for `URI`, from `Compat.Orphans` |
| `Types.PackageLocation`, `FetchUtils` | `PackageLocation` only says where a package comes from; it has no `local` parameter, which in cabal-install holds the path of a fetch made before solving. Fetching returns a `FetchedSource` (a directory, or a tarball to unpack) instead of a resolved location |
| `PackageHash` | one unit id form on every platform, `<package id>[-<component>]-<16 hex digits>` (`DESIGN.md` §8), where cabal-install has three: the full SHA-256 on Linux, a cut name and 40 hex digits on Windows, a vowel-less name and 8 hex digits on macOS; `pkgconfig-depends` are hashed by name, without the system library's version |
| `DistDirLayout` | imports and directory names only |
| `Errors` | the constructors latti throws |
| `IndexUtils`, `Types.SourcePackageDb` | imports and directory names; and the tar block of each release's entry at the index state, which `packageListFromCache` reads and cabal-install's `mkAvailablePackage` drops, is kept per repository in `SourcePackageDb`'s `packageBlocks`, for the derived index (`Latti.DerivedIndex`); the index cache reader and its types are exported for `latti update`, and the reading of one `.cabal` file at its block (`readIndexEntry`) and the checks of an index state against the newest entry (`checkRepoIndexState`) for `Latti.IndexByVersion`. A release's package model is made from the bytes of its entry (`Latti.Package.Read`) when it is read; no `GenericPackageDescription` is made of it. A `file+noindex` repository keeps the files the model reads, where cabal-install keeps those `Cabal-syntax` reads |

**New:**

| module | what |
|---|---|
| `Latti.ProjectFile` | the project-file reader (field layer only, no Cabal dependency) |
| `Latti.Lock` | `latti.lock`: types, canonical rendering and a strict reader (`DESIGN.md` §5) |
| `Latti.Locking` | the lock and the planner: the lock made from a plan, its index state and source hashes, the changes between two locks. A package's revision and automatic flags are read from the package model the plan node carries |
| `Latti.LockedPlan` | the solver's plan built from a resolution, a lock's or `Latti.Solve`'s, without solving, with edges recovered from the package model of each pinned release, configured for its flags (`Latti.PackageDescription`), and a pin checked against the model's revision: a library dependency goes to the locked version, failing that to an installed package; a setup dependency, as the solver resolves it in the Setup's own namespace, to the installed package when one satisfies it, unless another setup dependency's locked closure brings a version of that name in (so a Custom package's Setup gets the compiler's Cabal, while a Hooks package's Setup gets the Cabal its `Cabal-hooks` needs) |
| `Latti.Solve` | resolution with PubGrub (`pubgrub-cabal`, `DESIGN.md` §5), for the host platform: one solve for the main plan and one per namespace that needs it, each release read as the derived index stores it or else as its package model converts (`Latti.Package.Solver`), and a package's namespaces from its model configured (`Latti.PackageDescription`), the answer a resolution that `Latti.LockedPlan` turns into the plan; `resolveAroundLock`, for a lock that does not fit, holds every locked package and releases only those in the solver's conflict sets |
| `Latti.Package.Read` | where a source package gets its package model (`DESIGN.md` §2): a release of an index from its entry's bytes, parsed when read (a pinned one when `Latti.IndexByVersion` reads it), and a placeholder with no component, as cabal makes of a file of a newer `cabal-version`, for a file the model cannot read; a workspace package from its file, every error the model finds thrown as one error naming the file, and a field that is no field of cabal's warned about |
| `Latti.Relax` | `allow-newer:` and `allow-older:` over the package model, as cabal-install's `relaxPackageDeps` relaxes the description: without `^`, the range's last interval loses its upper bound or its first its lower one, in cabal's intervals; with `^`, each `^>=` becomes `>=` or `<` its major bound, the rest as written. Its suite, `relax`, compares it with cabal's relaxation, as cabal's intervals, for every bound and form over every range of a set of shapes (every comparison and constant, and every union and intersection of two of them, over nine versions; every range of three over three versions, nested either way) and every `build-depends` and `setup-depends` range of the packages `latti.lock` pins (`test/relax-ranges.txt`): 106,467 ranges, no disagreement |
| `Latti.PackageDescription` | the package model (`latti-package`, `DESIGN.md` §2) configured for one flag assignment, platform and compiler, every component of every kind, and rendered as the `PackageDescription` `finalizePD` makes of the same file, for resolution, the lock and the check of a plan (`configuredDescription`), which read a package configured; and a Configure package's `.buildinfo`, read by the model and rendered as the `HookedBuildInfo` Cabal's merge takes, for `InLibrary.configureAction`. The one place besides its check, `description-differential`, that turns the model into `Cabal-syntax`'s description. The planner configures every package of the plan through it and reads a component's `pkgconfig-depends` from the configured package |
| `Latti.Namespace` | the namespaces of a plan (`DESIGN.md` §5): the main plan, and each distinct set of setup dependencies or of build tools; the one place the solver and the lock reader compute a package's namespaces, and their spelling in the lock's `for:` |
| `Latti.Component` | a component in the target syntax, for `Latti.Targets` and for every message that names one |
| `Latti.ConcretePlan` | the build environment and the concrete plan: the pure plan with every unit's install directories, its own package db and the stack of its dependency closure's dbs (`DESIGN.md` §9), build and source directories and build-tool paths attached after pruning, from the environment and the project's `DistDirLayout` (see [The plan node](#the-plan-node)) |
| `Latti.Directories` | latti's cache root and the directories under it |
| `Latti.Analysis` | the other half of a unit's analysis (`DESIGN.md` §8): `UnitBuild`, what building the unit consists of, as data: where its sources come from, whether its phases run in-library or through a Setup executable, and what the configure, build, register and test phases are given, each a function of the plan, the environment and the build settings. `analysePlan` makes one per unit before the dry run; the plan report prints its steps under `-v` and in `--message-format json`; the export reads it. A pure function, the package db paths a Setup executable is given being absolute already; a Hooks package whose setup closure lacks Cabal is refused here, so by a dry run too, not by the Setup compile |
| `Latti.Action` | the actions of a component's build as data (`DESIGN.md` §8): a closed sum type, `Step`, one constructor per kind of the vocabulary that a component yields (autogen, preprocess, compile, the `.mix` copy, compile extra source, archive, combine objects, link, rename; stripping is a field of the link and archive steps, not a step), each holding its invocation as data and its inputs and outputs as paths, with no closure anywhere. A GHC action holds its command (`Latti.Cmd`) and, as fields, what the command line does not say: its outputs, its interface dumps, a C source's dependency file, whether it reads the source tree; a workspace component's module graph is a step, `Depend`; `Step` takes its path type as a parameter, and `actionOutputs` lists the outputs (the export wires the inputs). `Preprocess` is one action per source with its `Invocation` (`Latti.Invocation`: the configured program, its arguments, the response-file ones apart), `CopyFile` the hs-boot beside it; a preprocess action's optional outputs, `c2hs`'s C file, are removed before it runs and written empty if the preprocessor did not write them |
| `Latti.Analysis.Sources` | the inventory of a component's sources: the planning queries of `DESIGN.md` §8 resolved before the actions are made and recorded as fields. The main file, as found or as the preprocessor will write it; per module and main file, the preprocessable source if there is one, its preprocessor, whether an `.hs-boot` sits beside it, and whether `hsc2hs` will write a C file for it (the source has a `#def`, which is hsc2hs's own test); the modules a test suite's `test-code-generators` write, which run here because their output names modules. The one place the in-library build reads the source tree before building, and it looks for modules and main files in source directories only: cabal-install also searches the build and autogen directories, so a plan depended on whether a build had run. An `install-includes` header is also looked for under the component's build directory, where a configure script run during the analysis may have written it. A tarball's shipped `dist/` of preprocessed sources stays in the unpacked tree, as one more source directory, where cabal-install moves it into the build directory (`DESIGN.md` §8) |
| `Latti.Cmd` | a command's arguments as values (`DESIGN.md` §8, commands are values; Buck2's `cmd_args`): an argument is text and paths, each path tagged as an input, an output, or a path the program is only told, spelled by the renderer; `Run`'s arguments are these. The vendored `renderGhcOptions` is `ghcArgs` rendered, `ghcArgs` emitting a piece wherever Cabal's code interpreted a path. Its suite is `cmd` |
| `Latti.Analysis.Graph` | the graph constructor: an analysis declares each output as a rooted path under its owner and binds it by making the action that writes it, and an action reads `Artifact`s, which a declared output, a source or a file another analysis hands over yields (`provided`; `undeclared` for what a Setup phase installs); running it gives the nodes with what the caller makes of each rooted path, made once for each artifact, and every error it met (an output unbound or bound twice, a source under an output directory or under a root that holds another analysis's outputs, a file a command says it reads or writes that is not among the action's inputs or outputs, `checkedAction`). Nothing of Cabal in it. Its suite is `graph` |
| `Latti.Path` | paths that carry their root (`DESIGN.md` §8): a `RelPath` that is never absolute and never climbs, and a `Rooted` path, a root value and a `RelPath`, resolved to an `OsPath` against a layout only at the boundary; its segments are `OsString`s. Lattice's own, in place of Cabal's `SymbolicPath`, whose root is a type, since latti's roots are per unit. The graph constructor and the export (`Latti.Export`, `Latti.Export.Ninja`) use it; the rest of `Latti.*` holds `FilePath`s. It also has the two conversions a path has: `textPath` and `pathText`, a path as text, pure and each other's inverse, for what is written in a file and for a path that is only compared and rendered; and `fromFilePath` and `toFilePath`, in `IO`, by the file system's encoding, for a path that is opened (`PLAN.md`, "Before M0: the graph constructor", "Rooted paths in the rest of `Latti.*`"). Its suite is `path` |
| `Latti.Analysis.Autogen` | the files a component's autogen action writes (`DESIGN.md` §8): `Paths_<pkg>.hs`, `PackageInfo_<pkg>.hs`, `cabal_macros.h` and an empty `.hsig` per Backpack requirement, rendered with Cabal's templates from the unit's plan node, not from a `LocalBuildInfo`. What Cabal reads off Backpack's configured component, the component's id, the units it depends on and its requirements, is read off the node, which the planner's linking filled: a definite unit's includes with its instantiation substituted, then what fills its holes; an indefinite unit's includes as the units they abstract, then its signature-only includes; for a whole-package unit (older than `cabal-version: 1.8`), the main library of every package it depends on |
| `Latti.Analysis.Component` | `componentActions`, the list of one component's actions from the unit's options, its projected `LocalBuildInfo` (for the preprocessors' invocations and the generated modules) and the inventory: what Cabal's `buildComponent` and `GHC.build` decided, as a value. A pure function. It turns the `GhcStep`s of `Latti.Analysis.Compile`, `ExtraSources` and `Link` into commands, and adds what a workspace unit's compiles are given (`Discovery`): the module graph's step, the interface dumps, the C compiler's dependency file |
| `Latti.Analysis.UnitOptions` | what a unit's components' GHC options are made from, `UnitOptions`: the compiler and platform, the build options less what the compiler cannot do, the db stack, the C and C++ compilers and the linker's options from its programs, its directories, its components as Cabal's Backpack configure made them, and the records of its dependency closure from their providers. `unitOptions` makes it from the concrete unit, the build environment, the programs and the providers, not from a `LocalBuildInfo`; also the component's build and autogen directories and the wanted ways |
| `Latti.Analysis.GhcOptions` | a component's base GHC options over `UnitOptions`, flag for flag Cabal's `linkGhcOptions`, `componentGhcOptions`, `sourcesGhcOptions` and the C and C++ split of `splitCandCxxOptions` |
| `Latti.Analysis.Compile` | `compileSteps`: one `Compile` step per way or dynamic-too pair, in the order Template Haskell needs, and a `CopyDirectory` step for the `.mix` files; Cabal's `buildHaskellModules` without its spawns |
| `Latti.Analysis.ExtraSources` | `extraSourceSteps`: one `CompileExtra` step per C, C++, JavaScript, assembler or C-- source and way; Cabal's `buildAllExtraSources` without its spawns |
| `Latti.Analysis.Link` | `linkSteps`: a library's archives and links per wanted way, an executable's link, a foreign library's link and rename; `runtimePaths`, the dynamic links' RPATHs from the dependencies' records. Cabal's `linkOrLoadComponent`, `getRPaths` and `depLibraryPaths` without their spawns and the file system |
| `Latti.Analysis.GhcStep` | `GhcStep`, a component's build steps as the three modules above decide them: each GHC invocation as its `GhcOptions` record, each path as Cabal's code names it |
| `Latti.Invocation` | a program invocation as data: the configured program, its arguments, and the ones that go through a response file. Cabal's `ProgramInvocation` carries an `IO` predicate, so an action does not hold one. Also `EnvValue`, what a program needs in one variable of its environment (set, prepend to a search path, append words), resolved against the live environment when it runs and rendered as shell syntax by the export |
| `Latti.Export` | the action graph of a whole plan as data: `planGraph` gives every unit its edges with absolute paths, `OsPath`s, which the build runs; it makes them once, in `IO`, from `spelledGraph`, the graph with its paths as Cabal's code spells them, which the JSON export takes as it is (`rootGraph` roots them for the Ninja export, `Latti.Path`: the project, the build directory, a unit's directory, a package's sources, or a file of the machine whole), each with its outputs, inputs (explicit, implicit, order-only) and commands, in Ninja's vocabulary. In-library units: the configure script (run at export time too, so its `.buildinfo` is in the actions), one edge per component action with the file edges between them (made by `componentNodes` in the graph constructor, `Latti.Analysis.Graph`, one analysis per unit, the edges being artifacts, from the steps' commands, the steps' paths rooted where they enter) (a closure edge writes the response file of the component's `-package-db` and `-package-id` arguments and a stamp of the dependencies' `package.cache`s and installed headers, which the component's GHC edges pass and read; the module graph reads no more of the dependencies, unless its command names a compiler plugin, so it is written before any of them compiles; a compile reads the sources the inventory found, the preprocessed and generated modules, the closure edge's outputs and the dependencies' stamps; a link reads every object, the closure edge's outputs and the dependencies' libraries; a strip is a command of the edge that wrote its target), the registration (the `${pkgroot}` record written, then `ghc-pkg recache`, which read nothing the unit's build writes), the unit's stamp, the test runs. Setup units: the Setup executable's compile and one stamped edge per phase. A workspace unit's component has a discovery edge (`DESIGN.md` §11; made by `Latti.Analysis.Component`, as steps), with the first compile's flags and `-include-cpp-deps`: the dependency plugin (`Latti.Plugin`, `DESIGN.md` §10) on a dynamic GHC 9.12, whose JSON it also writes, and `ghc -M` on any other GHC. Its makefile becomes the dyndep file of its compiles (the modules' sources and CPP includes) by a `MakefileDyndep` command, a `sh` script in the Ninja export; its compiles dump their interfaces (`-ddump-hi -ddump-to-file`) for the Template Haskell files the build reads after them; a C or C++ source writes the C compiler's dependency file (`-MD -MF -MT`), which the export names only for a package at the root, where Ninja can read its paths. A unit that registers also has a stamp (`unit.stamp`), written after everything its build writes, which a dependent reads with the `package.cache`: the cache is the same when only the library's objects or interfaces changed, which would cut a dependent's compiles and link off from them. Per package from a repository: the fetch of the tarball and of the revision's `.cabal` file, each checked against its hash, and the unpack, which declares the sources the package's edges read as its outputs |
| `Latti.Plugin` | the dependency plugin (`DESIGN.md` §10): the source of `helpers/Latti/Plugin/MakeDeps.hs`, embedded by a Template Haskell splice, and the names a build gives it; `pluginSupported` says which compilers run it (GHC 9.12, dynamic). `Latti.Export.dependencyPlugin` makes its edges, the graph's `graphHelpers`, under `.latti/helpers/latti-make-deps/`: write the source, compile it to a shared library against the boot packages the installed `ghc` depends on, write its record and recache its db. A discovery edge reads the db's cache and the library. In the Ninja export the source is stored under the export at its path under the build directory |
| `Latti.Export.Ninja` | the graph as a Ninja build in a directory: `build.ninja` (two rules, `run` and `run_rsp`, both `restat`; a pool for downloads; the `console` pool for tests; a phony target per unit, `all` and `test`), `vars.ninja` (the tools as variables, defaulting to the names latti found them by, less the compiler's version suffix), `ghc.ninja` (the compiler's library directory) and the generated inputs, a closure's response file among them, stored under a directory per unit and copied into place by their edges. Every path relative to the project root, where the build runs, a statement's from its root's directory; each command `cd`s into its unit's source directory and the paths under the root in its arguments are rewritten relative to it; a configure script and a Setup phase get them absolute through a `root` variable the shell sets; the `<pkg>_datadir` variables go in the environment of preprocessor and test runs. The shell is `sh` or `cmd`, which is where the two renderings differ (copy, stamp, hash check, environment) |
| `Latti.Export.Json` | the graph as JSON, its paths absolute: `plan.json` with each unit's `steps`, `edges`, `outputs` and `tests`, plus the `sources` and `helpers` edges and the `root` |
| `Latti.Plan` | `latti plan`: plan as `build` does with the lock left alone, select the build targets and the test runs of the test suites among them, fetch and unpack the sources, compute the graph, write it |
| `Latti.Toolchain` | the toolchain probes: `configCompiler`, every known program configured, `ghc-pkg dump` of the project's dbs and `pkg-config`, as one record in `.latti/cache/toolchain` under a fingerprint of the installation, the settings that choose the programs and a stamp of every file and directory the answer came from; the one planning cache, in place of `ProjectPlanning`'s `compiler`, `programs` and the probing half of `solver-plan` |
| `Latti.Depfile` | what GHC and the C compiler say a build read: a dependency file in Make's syntax, from `-MD` or `ghc -M`, parsed; the files the modules read and each module's source, from `ghc -M`'s makefile, the interfaces of home modules left out; where GHC writes a module's interface dump, and the `addDependentFile` usages in it; a printed path resolved against the directory the program ran in. Its suite is `depfile` |
| `Latti.Build` | the build: the export's graph as the engine's actions, an edge keyed by its first output, its command digested from its commands, outputs and discovered files as the JSON export spells them (`edgeCommandDigest`), its dyndep file the discovery edge; the interpreter of an edge's commands, which spells the edge's paths as `FilePath`s when it runs it, a program through `Latti.Process` with its response file and environment, the writes, copies and stamps, the dyndep file in Ninja's syntax; the edges' outcomes as the units', for the failure report, a helper's failure (the dependency plugin's) reported by each unit that waited on it; the dry run for the plan report; the traces in `.latti/cache/traces`. The fetch and unpack edges are the export's: `ensureSources` fetches and unpacks in-process before the graph is made. A test run is the export's `test` edge, the executable with its arguments and environment, run in the console one at a time; the package log and the `hpc markup` report are not edges (`PLAN.md`, "Before M0: the executor", "The rest of a test run"). An edge's discovered inputs are read after it ran (`discoveredInputs`): a dependency file's paths, and the `addDependentFile` usages of each module's interface dump, less the edge's own outputs; the discovery edge's makefile becomes its dyndep file in-process; a `Stamp` holds the digests of the edge's inputs. A workspace unit's whole source tree is an input only of the edges the export marks as reading it (`edgeReadsSourceTree`): preprocessing, a configure script, the Setup phases, an extra source that is neither C nor C++, a link with a library directory in the package |
| `Latti.Provider` | the analysis of a unit (`DESIGN.md` §8): its *provider*, the registration records of its libraries computed from its node and install directories before it is built, or read off the node for a pre-existing unit; and `localBuildInfo`, the projection of a concrete unit, its dependency closure's providers and its programs into the `LocalBuildInfo` the inherited build phases consume. The component graph inside it is still built by Cabal's Backpack configure, which is the planner's own linking code run once more. The providers of a plan are a lazy map, each computed from its dependencies' |
| `Latti.Targets` | target syntax and resolution, replacing `TargetSelector`; also what a program name on `latti run` resolves to |
| `Latti.Orchestration` | plan, select, prune, dry run, build, report; the reduced `ProjectOrchestration`, `CmdBuild` and `CmdTest`; `Latti.Plan` and `Latti.Run` use its phases |
| `Latti.Run` | `latti run`: what the program is, what to build for it, the GHC package environment, the PATH and data-dir variables, and the spawned program's exit status (`DESIGN.md` §13) |
| `Latti.Update` | the secure-repository branch of `CmdUpdate`; it then extends the derived index (`Latti.DerivedIndex`) and makes the index by version current (`Latti.IndexByVersion`) |
| `Latti.IndexByVersion` | with a lock, planning reads the pinned versions only (`DESIGN.md` §5), where cabal-install reads the whole index cache: every version in the index with the tar block and timestamp of each revision, sorted by version in `01-index.by-version` beside the cache, so that a lookup is a binary search over bytes and decodes nothing else. Made from the cache by `latti update`, or by the first planning that finds it missing or made from another cache (its format version and the sizes of the tarball and the cache, recorded in it). A version is taken at its newest revision at the lock's index state, so the pin check sees what reading the whole index would; without the file, or for a repository that is not a secure remote one, planning reads the whole index. Its suite is `indexbyversion`, which cuts the file at every length |
| `Latti.DerivedIndex` | the derived index (`latti-hackage`) as latti uses it: `latti update` extends a repository's store with every `.cabal` revision in its index cache, parsing on every processor, unless the store's format version and the sizes of the tarball, the cache and the store's index, recorded beside the store (`derived-index.source`), say it is already current; a solve reads a release's stored form, by the block `IndexUtils` kept, instead of reading its model, except for a release `allow-newer` or `allow-older` may rewrite. What it stores of a revision is `Latti.DerivedIndex.Reduce`'s, in the library `latti:cabal-reduce`: `pubgrub-cabal`'s `toStored` of `cabal-parsing-description`'s reading, the one place latti parses a `.cabal` file with `Cabal-syntax` (`DESIGN.md` §16 item 18) |
| `Latti.Tarball` | unpacking a source tarball: cabal-install's `Tar.extractTarGzFile`, from `Compat.Tar`, for `tar` 0.7 only, and `GZipUtils.maybeDecompress` |
| `Latti.ResponseFile` | Cabal's `Program.ResponseFile`: a program's arguments written to a file and their escaping, for the build and the Ninja export |
| `Latti.Version` | the version of the running `latti`, in place of cabal-install's `Version`: the `--version` output (with the compiler and platform latti was built with), the HTTP user agent and `plan.json` |
| `app/Main.hs` | the command line, on `System.Console.GetOpt` |

## What was taken from Cabal and cabal-install-solver, and what changed

The import closure of the modules above in Cabal 3.18.1.0 is 145 of its 147
modules, about 53,000 lines, plus all 51 modules of cabal-install-solver
3.18.1.0, about 8,000 lines: the solver links Cabal too, so it comes along
for its types to agree with the builder's. latti has 83 modules under
Cabal's module names, about 20,100 lines, in their original formatting,
and 15 modules of `cabal-install-solver`, about 1,200 lines: the
types the plan is made of, since PubGrub resolves in place of the modular
solver. The `Cabal` and `cabal-install-solver` packages are not in the build
plan.

**Removed from Cabal:**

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
  or `bench` command. The haddock and benchmark *settings* stay in the plan
  node because they are hash inputs;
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
  type of the autogenerated files, the test code generators and the views
  of a test suite or benchmark as an executable; there is no internal package db,
  every unit having its own. `GHC.Build.Modules`, `ExtraSources` and
  `Link`, with `GHC.Internal`'s option functions, are replaced by
  `Latti.Analysis.Compile`, `ExtraSources`, `Link` and `GhcOptions`:
  their option computation, flag for flag, without their spawns, over
  `Latti.Analysis.UnitOptions` in place of a `LocalBuildInfo`; each is a
  pure function to a list of steps, `Latti.Analysis.GhcStep`, which
  `Latti.Analysis.Component` turns into `Latti.Action` steps holding
  commands. `GhcOptions` and its rendering stay, and gain
  `ghcOptCcArgs` and `ghcOptCxxArgs`, C compiler options with path
  pieces, for the dependency file;
- the autogenerated files' generators, which read a `LocalBuildInfo`:
  `Build.builtinAutogenFiles`, `PathsModule.generatePathsModule`,
  `PackageInfoModule` and `Macros.generateCabalMacrosHeader`.
  `Latti.Analysis.Autogen` writes the files from the unit's plan node
  with the same templates (`Build.Macros.Z`, `PathsModule.Z`,
  `PackageInfoModule.Z`); `Build.Macros` keeps the version macros of a
  Setup's `setup_macros.h`, and `Build.PathsModule` the name of a
  `Paths_<pkg>` directory's environment variable;
- the preprocessor driver: `PreProcess`'s
  `preprocessComponent`, `preprocessFile`, `preprocessExtras` and the
  `PreProcessor` record of closures, with `ppOrdering` (never anything
  but `unsorted`) and the sdist variant; the builders `ppHsc2hs`,
  `ppC2hs`, `ppAlex`, `ppHappy` and `ppCpp` are one pure
  `preprocessorInvocation` to a `Latti.Invocation`, looking programs up
  in the configured db rather than on the search path again. The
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
resolves with PubGrub (`DESIGN.md` §5). The
`debug-tracetree` and `debug-expensive-assertions` build modes and the
`edit-distance` dependency are gone too.

**Changed in cabal-install-solver:** `ConstraintSource` has the four
sources latti's constraints come from: the project file, a target, a
package's flags and enabled stanzas, and profiled dynamic libraries.
`Latti.Solve` holds locked packages itself, not through constraints.
`SourcePackage` carries the package model (`srcpkgModel`), lazy, in place
of the description; resolution, the lock and the planner read it
(`DESIGN.md` §17).

**Changed in Cabal:** `cabal_macros.h`, which `Latti.Analysis.Autogen`
writes, defines `TOOL_VERSION_` and `MIN_TOOL_VERSION_` macros for the
GHC installation's programs and the tools the component declares, not
for every configured program: Cabal's header also records the C
compiler, `pkg-config` and `strip` found on the PATH, which no package
declares and which made the export differ between machines (`DESIGN.md`
§8). No package in latti's closure tests those macros.

**Unchanged:** everything else, including the Backpack modules, the program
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

## The plan node

cabal-install's `ElaboratedConfiguredPackage` is one record of about ninety
fields, built with seven of them set to `error` thunks, then updated at
each later phase; its component id is a hash of the half-built record,
which works only because the hash never reads the fields that are still
bottoms. latti's node of the same name is instead assembled from layers,
each computed once from the ones before it and never changed afterwards:

| layer | holds | computed by |
|---|---|---|
| `SolvedPackage` | what the solver decided: id, package model, source and its hash, flags, available stanzas | `solvedPackage` |
| `PackageConfiguration` | the project configuration applied to it: the package model configured for its flags, platform and compiler, the description `finalizePD` would make rendered from that once, build options, programs, Setup policy, haddock and test settings | `configureModel`, `configurePackage` |
| `ElaboratedPackageOrComponent` | the dependencies, per component or for the whole package | `elaborateComponent`, `elaborateWholePackage` |
| identity | component and unit id, module shape, Backpack instantiation | the same, after mix-in linking; `instantiateInstallPlan` adds the instantiated units |
| `UnitTargets` | what one invocation asks: components to build, test and benchmark, and the optional stanzas a whole-package unit is configured with | `pruneInstallPlanToTargets` |

`packageHashInputs` takes the first three layers, so the identity is a
function of them and nothing refers back to the node. Every unit's id is
that hash (cabal-install gives local packages `-inplace` ids); a workspace
package has no source hash, so its id is stable across edits. The project-wide inputs live
in an `ElaborationContext`, built once by `elaborationContext`, and
`elaborateInstallPlan` is a short driver over the functions above.

**The plan and the environment.** The elaborated plan says what to build,
for one compiler and platform (`ElaboratedSharedConfig` is those two and
nothing else), and holds nothing about this machine: no program paths, no
store, no build directory, no package db. The node does not hold the three
facts cabal-install stores on it that are about the machine, the paths of
its build-tool dependencies, the compiler's configured programs and their
paths; it keeps the program *arguments*, and a normalised copy of them
(`cfgProgramArgsNormalised`, computed once with the program versions) for
the unit hash, which is how the hash stays a function of the node alone.
Where things are comes from two places, kept apart because they answer to
different owners. The `BuildEnvironment` (`Latti.ConcretePlan`) is what
the machine provides: the configured programs, the package dbs, what
`pkg-config` says and the installed packages. `rebuildInstallPlan`
returns it next to the plan, built every run from the toolchain probes
(`Latti.Toolchain`). The `DistDirLayout` is project configuration: the
project root and the build directory, `.latti`, which say where the
project's own build products go. The planner finds the project file and
the project's packages through it. After pruning, `concretise` takes
both and attaches them to every unit as a `ConcreteUnit`: its directory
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
| `UnpackedPackage.compileSetupExecutable`, `updateSetupScript`, `compileSetupScript` | setup compile | `SetupExecutable` in the unit record names the build type, the Cabal version and the packages; the compile is the export's `ghc setup` edge, over `setupCompileOptions` |
| `UnpackedPackage.runSetupExecutable`, `SetupFlags`, `SetupCompat` | setup phase | one step per phase in the unit record, holding its flags and arguments; the export's `setup` edges, with `setupCommandArgs` and `setupEnvironment` |
| `InLibrary.build`, `Build.build_setupHooks`, `buildComponent`, `preBuildComponent` | the component action list | `Latti.Analysis.Component.componentActions`, a list of `Latti.Action` steps; the build runs the export's edges of those steps |
| `Build.builtinAutogenFiles`, `PathsModule`, `PackageInfoModule`, `Macros` | autogen | `Latti.Analysis.Autogen` makes the files from the unit's plan node, its dependencies' nodes and the versions of its programs, with Cabal's templates; the `Autogen` step holds their contents, and a `write` edge per file writes it |
| `Build.createInternalPackageDB`, `addInternalBuildTools` | executor bookkeeping | not in latti: an in-library unit is one component, or a pre-1.8 package whose executables cannot depend on its library or its build tools |
| `PreProcess.preprocessComponent`, `preprocessFile`, `ppHsc2hs`, `ppC2hs`, `ppAlex`, `ppHappy`, `ppCpp` | preprocess | one `Preprocess` step per source, its `Invocation` from `preprocessorInvocation`, and a `CopyFile` step for the hs-boot; the suffix lookup is the inventory's (`Latti.Analysis.Sources`) |
| `PreProcess.preprocessExtras`, `ppHsc2hsExtras`, `ppC2hsExtras` | preprocess | `hsc2hs`'s C file is a declared output of the `Preprocess` step when the source has a `#def`; `c2hs`'s always is, written empty if c2hs wrote none, so no step looks for the C files after preprocessing |
| `Build.generateCode` | analysis | runs the `test-code-generators` tool in the inventory (`Latti.Analysis.Sources`), before the component's actions exist, since its output names modules |
| `GHC.Build.build`, `Modules.componentInputs`, `findExecutableMain` | planning query | the inventory's `sourcesMain`, looked up before preprocessing, predicting a preprocessed main |
| `Modules.buildHaskellModules` | compile | `Latti.Analysis.Compile.compileSteps`, pure: one `Compile` step per way or dynamic-too pair and a `CopyDirectory` step for the `.mix` files, and `buildOpts :: BuildWay -> GhcOptions` for the link |
| `ExtraSources.buildAllExtraSources`, `GHC.Build.Utils.checkNeedsRecompilation` | compile extra source; rebuilder | `Latti.Analysis.ExtraSources.extraSourceSteps`, pure, one `CompileExtra` step per source and way; whether it runs is the engine's traces' decision |
| `Link.linkOrLoadComponent`, `linkLibrary`, `linkExecutable`, `linkFLib`, `Ar.createArLibArchive`, `Ld.combineObjectFiles` | link | `Latti.Analysis.Link.linkSteps`, pure: `Archive`, `CombineObjects`, `Link` and `Rename` steps per wanted way; the objects are a pure list, without `getHaskellObjects` (no `-split-objs`); `runtimePaths` is pure (`getRPaths` and `depLibraryPaths` without canonicalisation), and the `extra-lib-dirs` go to the linker as written |
| `Build.buildComponent`, the `CLib` inplace registration | register inplace | not in latti: no in-library unit has a later component that needs its library registered (see `createInternalPackageDB`), and a unit registers once, into its own db, by its registration edge |
| `Install.install_setupHooks`, `copyPackage`, `copyComponent`, `installDataFiles`, `installIncludeFiles`, `GHC.installLib`, `installExe`, `installFLib` | copy | not in latti: outputs land in the unit's directory and the record points there; `install-includes` and `data-files` are planning queries of the inventory, with one `CopyFile` step per file into the unit's `include/` and `data/`; stripping, when it is on, is a field of the link or archive step |
| `UnpackedPackage.copyPkgFiles`, `Store.newStoreEntry` | executor bookkeeping | not in latti: there is no store, no image and no commit (`DESIGN.md` §17) |
| `Register.register`, `generateRegistrationInfo`, `GHC.libAbiHash`, `HcPkg.register`, `recache` | abi hash, register | no ABI hash, since nothing reads it; the registration edge writes the unit's records (`Latti.Provider.unitRecords`, one shape, `${pkgroot}`-relative) into its own db and runs `ghc-pkg recache`, with no Setup round trip in-library |
| `Test.test`, `ExeV10.runTest`, `Hpc.markupPackage` | test | the unit record's `TestRun`s; each is the export's `test` edge, run by `Latti.Build`, and reached in the Ninja export through its `test` target. `Hpc.markupPackage` and `Program.Hpc` are not in latti: the `hpc markup` report is not an edge (`PLAN.md`, "Before M0: the executor", "The rest of a test run") |
| `UnpackedPackage.unitProgramDb`, `ConcretePlan.buildEnvironment`, `queryPkgConfig`, `GHC.configure`, `Internal.configureLd`, `getGhcInfo`, `getExtensions` | toolchain probes, planning queries | the build environment, from the probes `Latti.Toolchain` keeps; `unitProgramDb`, a unit's programs projected from the environment's, with its build tools at the plan's paths, built or not, so that the plan is the same before a build and after one. GHC's invocation is pure: latti puts neither the build tools' directories on its `PATH` nor the data-dir variables in its environment (`DESIGN.md` §17) |

## What has been checked

Each of these is run, not inferred, on Linux with GHC 9.12.

- `cabal build all` from the repository root builds with zero warnings,
  and `cabal test latti` passes its nine suites: `projectfile` (91
  cases), `lock` (70), `buildtools` (8), `depfile` (14), `cmd` (8),
  `path` (18), `graph` (12), `indexbyversion` (336) and `relax`
  (106,467 ranges).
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
kept but was not run.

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

latti also builds itself, without cabal (`DESIGN.md` §17, "Self-hosting"):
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
Windows one has to be made on Windows (`PLAN.md`, "Before M0: the action
graph and self-hosting", "The Windows export").
