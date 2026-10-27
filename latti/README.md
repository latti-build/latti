# latti (prototype)

A command-line build tool built around cabal-install's planner and builder,
`Distribution.Client.ProjectPlanning` and `Distribution.Client.ProjectBuilding`,
and the parts of the `Cabal` library they run and of `cabal-install-solver`
they are typed in. Everything else in those three packages was cut away or replaced with
something smaller. All of it is source in this package: the only package of
the Cabal family it depends on is `Cabal-syntax`.

This package is a **prototype**, and it contradicts several decisions in
[`DESIGN.md`](../DESIGN.md) on purpose:

- it carries the `Cabal` library's build code as source, and runs it, and
  the types of `cabal-install-solver`, which its plan is made of (§1, §7);
- it builds through Cabal's `Setup` interface, so `ghc --make` runs per
  component (§10);
- local packages build into a per-project `dist-latti/` directory (§9).

Those decisions still stand. The package itself stays: its inherited code is
replaced piece by piece by Lattice's own `Latti.*` modules, and new pieces go
in as such modules (§17). The inherited code is not the design.

## Using it

```console
latti build [OPTIONS] [TARGET...]   # build; no targets = every component of every project package
latti test  [OPTIONS] [TARGET...]   # build and run test suites
latti run   [OPTIONS] [PROGRAM [ARGS...]]  # build what PROGRAM needs, then run it
latti plan  [OPTIONS] [TARGET...]   # write what build would run: --format json (stdout) or ninja (a directory)
latti lock  [OPTIONS]               # write latti.lock; build nothing
latti update                        # refresh the Hackage index
```

Targets are `PKG`, `PKG:lib`, `PKG:NAME` or `PKG:KIND:NAME`, with KIND one of
`lib`, `flib`, `exe`, `test`, `bench`. The options are `-q`, `-v`, `-vv`,
`-j[N]`, `-w PATH`, `--dry-run`, `--locked`, `--keep-going`, `--offline`
and `--message-format json`. `latti --help` lists them. Messages go to
stderr; `-q` keeps only warnings and errors, and quiets the tools too, `-v`
adds what latti is doing, and `-vv` also makes the tools verbose. With
`--message-format json` every message is one JSON object on stdout instead
(see [Logging](#logging)).

**`latti run`** follows `DESIGN.md` §13. Options go before the program, and
everything after it is the program's. A program with a path separator runs
as it is; a name of a project executable, or a target naming an executable
or a test suite (`PKG:exe:NAME`, `PKG:test:NAME`), is that component, built
with its closure; anything else is looked up on the PATH, after building
the libraries and executables of every project package and the libraries
their test suites and benchmarks depend on. With no program, the only
executable of the package in the current directory runs, or else the only
one of the project. The program runs with the built executables first on
the PATH, `GHC_ENVIRONMENT` naming a package environment that exposes the
project packages' libraries and the direct dependencies of their
components and nothing else, and a `<pkg>_datadir` variable per package
with data files. latti's messages go
to standard error, none when there is nothing to build, and latti exits
with the program's status (128+N if signal N killed it). Departures from
`DESIGN.md`, until the §9 store exists: the environment file is written under
`dist-latti/cache/environments/`, named by its digest, and lists the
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
directory `-o` names (`dist-latti/ninja` by default): `build.ninja`,
`vars.ninja` with the tools as variables, and the inputs the plan
generates (`Paths_<pkg>`, `cabal_macros.h`, each unit's `${pkgroot}`
package db entry). It holds no absolute path and runs from the project
root, `ninja -f dist-latti/ninja/build.ninja`, with latti absent: the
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

**`.cabal` files.** Parsed by `cabal-parsing-description`
(`Distribution.PackageDescription.Flat`). That covers local packages and every
entry of the Hackage index. On all of Hackage it produces the same
`GenericPackageDescription` as `Cabal-syntax`.

**Directories.**

| what | where |
|---|---|
| Hackage index and tarballs | `packages/` under `$LATTI_CACHE_DIR`. Never cabal's package cache: the two tools write its index cache in different formats, and each rewrote the other's when they shared it. `latti update` downloads the index there |
| build logs of dependencies | `logs/` under `$LATTI_CACHE_DIR`, default `~/.cache/latti` |
| what a build keeps between runs | `dist-latti/cache/`: `plan.json`, `toolchain` (the probes, `Latti.Toolchain`), `traces` (the engine's, `Latti.Build`) and `environments/` (`latti run`'s). The file-monitor caches of cabal-install's planner that were there before 2026-10-21 (`config-2`, `compiler`, `programs`, `solver-plan`, `source-hashes`, `elaborated-plan`) are dead and can be deleted |
| every unit's build | `dist-latti/` in the project root: the project's packages and every dependency alike (`DESIGN.md` §17, 2026-10-15). A dependency's tarball is unpacked under `dist-latti/src/`; each unit builds in its own directory, `dist-latti/build/<unit>/`, named by its unit id with the hash cut to 16 hex digits, which holds its `build/`, its executables in `bin/`, its `package.db`, its `include/` of copied `install-includes` and its `data/` of copied `data-files`: `latti` itself is `dist-latti/build/latti-0.1.0.0-e-latti-<hash>/bin/latti`. There is no store: a store from before 2026-10-15 under the cache root is dead and can be deleted, and so can a `dist-latti` from before that date |

## Is it cabal-install?

No. It is cabal-install's planner and builder with a different front end. The
differences are deliberate:

- **Tests and benchmarks of local packages are always enabled** (`DESIGN.md`
  §6). They are solver constraints. A test suite whose dependencies cannot be
  satisfied makes planning fail; it is not silently dropped. The escape hatch
  is `buildable: False`.
- **`hackage:NAME` packages are targets.** A bare `latti build` builds their
  libraries and executables too. They build like any dependency, and their
  test suites are never built.
- **One build style, no store** (`DESIGN.md` §17, 2026-10-15). Every unit,
  project package or dependency, builds in its own directory under
  `dist-latti/`, from its checkout or its unpacked tarball, and registers a
  record pointing there; nothing is copied into an image and nothing is
  installed anywhere. What a dependent sees is what an installed package
  would expose: the built libraries, the `install-includes` copied into the
  unit's `include/`, the `data-files` copied into its `data/`, and nothing
  from the source tree, so a package built from a checkout and the same
  package built from its sdist look the same to a dependent. Records are
  `${pkgroot}`-relative. Every unit id is a hash of the same inputs; a
  project package has no source hash, so its id is stable across edits.
  cabal-install builds local packages inplace with `-inplace` ids and
  everything else into a global store through a copy phase; latti had the
  same two styles until this step. Dependencies are rebuilt per project,
  cargo's model, until the §9 store exists.
- **Setup methods.** Simple and Configure packages run in-library, and
  in-library there is no configure step: the `LocalBuildInfo` the build
  phases consume is a projection of the plan node (`Latti.Provider`,
  `DESIGN.md` §8). A Configure unit adds one action in front of its build,
  which runs the package's `configure` script with Cabal's
  `runConfigureScript` and merges the `.buildinfo` it writes into the
  projection (`DESIGN.md` §3). As in cabal-install, the units of the main
  library and of each executable run it, each in its own build directory;
  `DESIGN.md` §3 has it run once per package. The provider a Configure
  unit's dependents see does not include the `.buildinfo`; the record it
  registers does, and GHC links from the registered record. Custom and
  Hooks packages go through a Setup executable. cabal-install runs Hooks
  packages through the `hooks-exe` protocol, which was not carried over.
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
  reads and computes them every run (2026-10-21; `PLAN.md`, "Before M0:
  the executor", step 4): the lock holds the solver's output and the rest
  is cheap. What it keeps is `dist-latti/cache/toolchain`, the toolchain
  probes under a fingerprint of the installation (`Latti.Toolchain`), and
  `dist-latti/cache/traces`, the engine's (`Latti.Build`). Neither records
  the `latti` executable that made it; the toolchain record's format is
  versioned and an older one is probed over.

## What was taken from cabal-install, and what changed

The import closure of `ProjectPlanning` and `ProjectBuilding` in
cabal-install is 90 modules and about 45,000 lines. latti keeps 52 of them,
about 24,000 lines, under their cabal-install module names, plus one split
out of `ProjectPlanning` (`ProjectBuilding.SetupFlags`). They are not kept
diffable against upstream (`DESIGN.md` §17, 2026-10-08): the planner's node
type and its elaboration were restructured, and the plan was split from the
build environment, see [The plan node](#the-plan-node). latti adds 4,100
lines of its own: `Latti.*`, `app/` and `test/`.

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
  `InstallPlan.execute` runs each package in an `async` thread under a
  `QSem` of `-j` slots; the two locks around registration and the setup
  executable cache are `MVar ()`;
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
- `SetupWrapper`. It decided at every phase, from the build type and the
  Cabal version, whether a package's Setup runs in-library or through a
  Setup executable; the planner had already decided that
  (`SetupScriptStyle`), so `UnpackedPackage` now reads the decision once,
  at configure, and runs the phases either way. With it went the fallback
  that searched the installed package index for a Cabal library to compile
  a Setup script against. The planner always decides that version: the
  Cabal the solver put in a Custom or Hooks package's setup closure, and
  the one latti carries for everything else;
- the implicit setup dependencies (2026-10-13, `DESIGN.md` §3): the legacy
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
  executable now, each the package's own, so the shared cache of generic
  Simple and Configure Setup executables went too;
- GHCJS: the Setup script is compiled with GHC, and the Cabal-version
  table and the shared-library default know only GHC;
- the `hooks-exe` dependency, and `echo`, `edit-distance`, `parsec`,
  `regex-*`, `text` and `unix`.

**Rewritten or extracted:**

| module | change |
|---|---|
| `ProjectConfig` | reads latti's project file; local and by-name packages only; `defaultProjectConfig` replaces the global config file |
| `ProjectConfig.Types` | fields for removed features dropped |
| `ProjectPlanning`, `ProjectPlanning.Types` | the plan node is built from layers, with no knot-tying, by one function per phase, and holds nothing about the build environment (see [The plan node](#the-plan-node)); `ElaboratedSharedConfig` is the compiler and platform only; the Setup flag builders moved to `ProjectBuilding.SetupFlags`; `rebuildProjectConfig` reads the project file directly (no conditionals, no compiler needed); planning-failure reports, `repl`, the haddock and configure target actions removed. `rebuildInstallPlan` takes the lock and how to use it (`LockUse`): the solver phase builds the plan from the lock (`Latti.LockedPlan`), solves around it when it does not fit, or solves when there is none; elaboration takes the source hashes from the lock and looks up only the rest; `planPackages` became `solverParams`, the solver's inputs without the solving, so both paths see the same source packages |
| `Dependency`, `HashValue` | the solver's inputs and the check of a plan, with the solver gone (2026-10-21): `DepResolverParams` is the constraints and the installed and source packages that `Latti.Solve` reads, made by `basicInstallPolicy`, `addConstraints` and the `allow-newer` and `allow-older` rewrites; `validateSolverResult`, for the plan built from a lock or a resolution; `hashValueFromBytes`; `relaxesPackage`, which releases `allow-newer` and `allow-older` may rewrite, kept beside `relaxPackageDeps` |
| `RebuildMonad`, `FileMonitor`, `Glob` | every `rerunIfChanged` cache also monitored the running executable, by path and content, so a new `latti` planned again. **Deleted 2026-10-21** (executor steps 3 and 4): the engine's traces are the build's rebuilder (`Latti.Build`), and planning caches nothing but the toolchain (`Latti.Toolchain`); the project file, the `.cabal` files, the index and the plan are read and computed every run |
| `ProjectBuilding`, `UnpackedPackage`, `PackageFileMonitor`, `ProjectPlanOutput`, `SourceFiles` | run on the concrete plan (`Latti.ConcretePlan`) and take the build environment, instead of the shared configuration and the two layouts; none of them imports `DistDirLayout`: a unit's build, cache and source directories are fields of the concrete unit, the scratch directory is the environment's, and `plan.json`'s path is passed in; the repl phase is gone; the registration monitor is keyed by the unit's own package db and watches it (2026-10-15), so a unit whose db is gone, or one registered before units had their own, registers again; a tarball whose SHA-256 is not the plan's (with a lock, the lock's) is refused before unpacking. `UnpackedPackage` also runs the Setup phases, which `SetupWrapper` did: it reads the planner's `SetupScriptStyle` once, at configure, and the phases after it are the same whether the package runs in-library or through a Setup executable, which it compiles and runs itself, against the Cabal the planner chose. The in-library configure phase is the projection of `Latti.Provider` plus the unit's programs, found on its search path (`unitProgramDb`), and for a Configure unit its configure action; it is the same computation whether configure is "run" or "skipped", except that a skipped configure reads the `.buildinfo` of the script's last run instead of running it again; nothing else is persisted, and the running installed package index that `ProjectBuilding` kept in a `TVar` (one `ghc-pkg dump` at startup, an insert after each registration) is gone. Since 2026-10-14 `UnpackedPackage` is the interpreter of the unit's record (`Latti.Analysis`): the phases it runs, and what each is given, are read off the record, and its `PackageBuildingPhase` closures are gone; the two build styles are two functions over one `Runner`, and the configure phase hands the others a `Configured` value, the projected `LocalBuildInfo` or the Setup executable's path. A store unit's sources are unpacked under `tmp/src-<unit id>/`, named by the record, rather than a random temporary directory. **Deleted 2026-10-21** (executor step 3), the engine running the export's edges instead (`Latti.Build`): `ProjectBuilding`, `PackageFileMonitor` and `SourceFiles` are gone, and with them `Client.SrcDist` and `Simple.SrcDist`; the unpacking moved to `Latti.Build.unpackSources`; `ProjectPlanOutput` keeps `plan.json` only; `UnpackedPackage` keeps `unitProgramDb` and the Setup executable's options (`SetupScriptOptions`, its compile options, command line and environment), which the export reads, and runs nothing |
| `InLibrary` | the build, copy, register and test phases latti runs in-library, on the projected `LocalBuildInfo`, and the configure action of a Configure unit (`configureAction`: Cabal's `runConfigureScript`, then the `.buildinfo` merged into the main library and the executables, as Cabal's `autoconfSetupHooks` do); no configure step, no hooks: Simple and Configure packages come here. Since 2026-10-15 the build phase is latti's own driver: for each target in build order, `Latti.Analysis.Component` lists the component's actions and `Latti.Execute` runs them; Cabal's `build_setupHooks` and `buildComponent` are gone. Since the same day (step 5) nothing is carried between components: Cabal registered each library of a per-package build into an internal package db and put the package's own build tools on the path, which no in-library unit needs (a unit is one component, or a pre-1.8 package). Since step 6 the module is the build phase only: the register phase writes the unit's own records in `UnpackedPackage`, and the test phase is `Latti.Test`. Since 2026-10-21 (executor step 3) `configureAction` and `componentTargets` are all that is left, for the export; `build` went with `Latti.Execute` |
| `ProjectBuilding.SetupFlags` | the `setupHs*` flag builders of `ProjectPlanning`, with its sanity checks and `determineCoverageFor`, rendering a concrete unit as Setup flags |
| `SetupCompat` | the `filter*Flags` functions from cabal-install's `Setup`, for the phases latti runs |
| `UserConstraint` | the constraint half of cabal-install's `Targets`, unchanged |
| `Tar` | `createTarGzFile` and `extractTarGzFile` from `Compat.Tar`, for `tar` 0.7 only |
| `Types.Repo` | the `Binary` and `Structured` orphans for `URI`, from `Compat.Orphans` |
| `Types.PackageLocation`, `FetchUtils` | `PackageLocation` only says where a package comes from; it lost cabal-install's `local` parameter, which held the path of a fetch made before solving. Fetching returns a `FetchedSource` (a directory, or a tarball to unpack) instead of a resolved location |
| `Types.BuildResults` | no `Binary` or `Structured` for `BuildFailure`: nothing serialises it, and it needed an orphan `Binary SomeException` |
| `DistDirLayout`, `Errors`, `Version` | imports and directory names only |
| `IndexUtils`, `Types.SourcePackageDb` | imports and directory names; and since 2026-10-21 the tar block of each release's entry at the index state, which `packageListFromCache` already read and `mkAvailablePackage` dropped, is kept per repository in `SourcePackageDb`'s `packageBlocks`, for the derived index (`Latti.DerivedIndex`); the index cache reader and its types are exported for `latti update` |

**New:**

| module | what |
|---|---|
| `Latti.ProjectFile` | the project-file reader (field layer only, no Cabal dependency) |
| `Latti.BuildTools` | the legacy `build-tools` field, rewritten once as a description is parsed (`IndexUtils`, `ProjectConfig`): an entry that names one of the package's executables or one of the eight known tools moves to `build-tool-depends`; what stays is a program found on the PATH. The project-config cache is named `config-2` since, so that one written before is not read |
| `Latti.Lock` | `latti.lock`: types, canonical rendering and a strict reader (`DESIGN.md` §5) |
| `Latti.Locking` | the lock and the planner: the lock made from a plan, its index state and source hashes, the changes between two locks |
| `Latti.LockedPlan` | the solver's plan built from a lock without solving, with edges recovered from the pinned `.cabal` files: a library dependency goes to the locked version, failing that to an installed package; a setup dependency, as the solver resolves it in the Setup's own namespace, to the installed package when one satisfies it, unless another setup dependency's locked closure brings a version of that name in (so a Custom package's Setup gets the compiler's Cabal, while a Hooks package's Setup gets the Cabal its `Cabal-hooks` needs); solving around a lock that does not fit, releasing only the locked packages in the solver's conflict sets |
| `Latti.ConcretePlan` | the build environment and the concrete plan: the pure plan with every unit's install directories, its own package db and the stack of its dependency closure's dbs (`DESIGN.md` §9, 2026-10-15), build, cache and source directories and build-tool paths attached after pruning, from the environment and the project's `DistDirLayout` (see [The plan node](#the-plan-node)) |
| `Latti.Directories` | latti's cache root and the directories under it |
| `Latti.Analysis` | the other half of a unit's analysis (`DESIGN.md` §8, 2026-10-14): `UnitBuild`, what building the unit consists of, as data: where its sources come from, whether its phases run in-library or through a Setup executable, and what the configure, build, copy, register and test phases are given, each a function of the plan, the environment and the build settings. `analysePlan` makes one per unit after the dry run; the plan report prints its steps under `-v` and in `--message-format json`; the builder interprets it. A pure function since 2026-10-15 (step 4), the package db paths a Setup executable is given being absolute already; a Hooks package whose setup closure lacks Cabal is refused here, so by a dry run too, where the Setup compile used to refuse it |
| `Latti.Action` | the actions of a component's build as data (`DESIGN.md` §8, 2026-10-15): a closed sum type, `Step`, one constructor per kind of the vocabulary that a component yields (autogen, preprocess, compile, the `.mix` copy, compile extra source, archive, combine objects, link, rename; the inplace registration of a per-package build went with step 5; since 2026-10-26 stripping is a field of the link and archive steps, not a step), each holding its invocation as data and its inputs and outputs as paths, with no closure anywhere. Since 2026-10-27 a GHC action holds its command (`Latti.Cmd`) and, as fields, what the command line does not say: its outputs, its interface dumps, a C source's dependency file, whether it reads the source tree; a workspace component's module graph is a step, `Depend`; `Step` takes its path type as a parameter, and `actionOutputs` lists the outputs (`actionInputs` is gone; the export wires the inputs). Since 2026-10-15 (step 4): `Preprocess` is one action per source with its `Invocation` (`Latti.Invocation`: the configured program, its arguments, the response-file ones apart), `CopyFile` the hs-boot beside it, `Discover` the per-component action that writes which of `c2hs`'s candidate C sources were written, named by the candidate's `CompileExtra` and by the link actions through `Candidates`, and `AbiHash` the `ghc --abi-hash` of a store unit's library into a file the registration reads |
| `Latti.Test` | the test phase as the interpreter of the unit record's test runs (2026-10-15, step 6): each `TestRun` names the executable, the substituted `test-options`, the build tools for its PATH, the data-directory variables, the wrapper, the tix file when coverage is on and the log directory and templates; `runTests` spawns each with that environment (and the dependencies' library directories on the loader path for a dynamic executable), logs its output, shows it as `show-details` says, writes the package log, summarises, makes the coverage report through Cabal's `Hpc`, and fails the phase on a failed suite. Cabal's `Test`, `Test.ExeV10` and `Test.LibV09` are gone; `Test.Log` stays. **Deleted 2026-10-21** (executor step 3): a test run is the export's `test` edge, the executable with its arguments and environment, which `Latti.Build` runs in the console one at a time; the package log and the `hpc markup` report are not edges yet |
| `Latti.Analysis.Sources` | the inventory of a component's sources (2026-10-15, step 4): the planning queries of `DESIGN.md` §8 resolved before the actions are made and recorded as fields. The main file, as found or as the preprocessor will write it; per module and main file, the preprocessable source if there is one, its preprocessor, whether an `.hs-boot` sits beside it, and whether `hsc2hs` will write a C file for it (the source has a `#def`, which is hsc2hs's own test); the modules a test suite's `test-code-generators` write, which run here because their output names modules. The one place the in-library build reads the source tree before building |
| `Latti.Cmd` | a command's arguments as values (2026-10-26, `DESIGN.md` §8, commands are values; Buck2's `cmd_args`): an argument is text and paths, each path tagged as an input, an output, or a path the program is only told, spelled by the renderer; `Run`'s arguments are these. The vendored `renderGhcOptions` is `ghcArgs` rendered, `ghcArgs` emitting a piece wherever Cabal's code interpreted a path. Its suite is `cmd` |
| `Latti.Analysis.Graph` | the graph constructor (2026-10-26, `PLAN.md` "Before M0: the graph constructor", step 1): an analysis declares each output as a rooted path under its owner and binds it by making the action that writes it, and an action reads `Artifact`s, which only a declared output or a source yields; running it gives the nodes with their rooted paths and every error it met (an output unbound or bound twice, a source under an output directory, a file a command says it reads or writes that is not among the action's inputs or outputs, `checkedAction`). Nothing of Cabal in it. Its suite is `graph` |
| `Latti.Path` | paths that carry their root (2026-10-26, `DESIGN.md` §8): a `RelPath` that is never absolute and never climbs, and a `Rooted` path, a root value and a `RelPath`, resolved to a `FilePath` against a layout only at the boundary. Lattice's own, in place of Cabal's `SymbolicPath`, whose root is a type, since latti's roots are per unit. Not used beyond the constructor yet. Its suite is `path` |
| `Latti.Analysis.Component` | `componentActions`, the list of one component's actions from the unit's projected `LocalBuildInfo` and the inventory: what Cabal's `buildComponent` and `GHC.build` decided, as a value. A pure function since 2026-10-15. Since 2026-10-27 it turns the vendored code's `GhcStep`s into commands, and adds what a workspace unit's compiles are given (`Discovery`): the module graph's step, the interface dumps, the C compiler's dependency file, which `Latti.Export` added before |
| `Latti.Invocation` | a program invocation as data: the configured program, its arguments, and the ones that go through a response file. Cabal's `ProgramInvocation` carries an `IO` predicate, so an action does not hold one. Also `EnvValue`, what a program needs in one variable of its environment (set, prepend to a search path, append words), resolved against the live environment when it runs and rendered as shell syntax by the export |
| `Latti.Export` | the action graph of a whole plan as data (2026-10-15, step 7): `planGraph` gives every unit its edges (since 2026-10-26 with rooted paths, `Latti.Path`: the project, the build directory, a unit's directory, a package's sources, or a file of the machine whole; `resolveGraph` makes them absolute), each with its outputs, inputs (explicit, implicit, order-only) and commands, in Ninja's vocabulary but with absolute paths. In-library units: the configure script (run at export time too, so its `.buildinfo` is in the actions), one edge per component action with the file edges between them (since 2026-10-26 made by `componentNodes` in the graph constructor, `Latti.Analysis.Graph`, one analysis per unit, the edges being artifacts; since 2026-10-27 from the steps' commands, the steps' paths rooted where they enter) (a compile reads the sources the inventory found, the preprocessed and generated modules and the dependencies' `package.cache`; a link reads every object; a strip is a command of the edge that wrote its target; a candidate object reaches an archive or a link through the dyndep file a `Discover` edge writes), the registration (the `${pkgroot}` record written, then `ghc-pkg recache`), the test runs. Setup units: the Setup executable's compile and one stamped edge per phase. Since 2026-10-22 (executor step 5, `DESIGN.md` §11; since 2026-10-27 made by `Latti.Analysis.Component`, as steps) a workspace unit's component has a discovery edge, with the first compile's flags and `-include-cpp-deps`: since 2026-10-26 the dependency plugin (`Latti.Plugin`, `DESIGN.md` §10) on a dynamic GHC 9.12, whose JSON it also writes, and `ghc -M` on any other GHC. Its makefile becomes the dyndep file of its compiles (the modules' sources and CPP includes) by a `MakefileDyndep` command, a `sh` script in the Ninja export; its compiles dump their interfaces (`-ddump-hi -ddump-to-file`) for the Template Haskell files the build reads after them; a C or C++ source writes the C compiler's dependency file (`-MD -MF -MT`), which the export names only for a package at the root, where Ninja can read its paths. A registration also writes the db's stamp (`package.db.stamp`), which a dependent reads with the `package.cache`: the cache is the same when only the library's objects or interfaces changed, which would cut a dependent's compiles and link off from them. Per package from a repository: the fetch of the tarball and of the revision's `.cabal` file, each checked against its hash, and the unpack, which declares the sources the package's edges read as its outputs |
| `Latti.Plugin` | the dependency plugin (2026-10-26, `DESIGN.md` §10): the source of `helpers/Latti/Plugin/MakeDeps.hs`, embedded by a Template Haskell splice, and the names a build gives it; `pluginSupported` says which compilers run it (GHC 9.12, dynamic). `Latti.Export.dependencyPlugin` makes its edges, the graph's `graphHelpers`, under `dist-latti/helpers/latti-make-deps/`: write the source, compile it to a shared library against the boot packages the installed `ghc` depends on, write its record and recache its db. A discovery edge reads the db's cache and the library. In the Ninja export the source is stored under the export at its path under the build directory |
| `Latti.Export.Ninja` | the graph as a Ninja build in a directory: `build.ninja` (two rules, `run` and `run_rsp`, both `restat`; a pool for downloads; the `console` pool for tests; a phony target per unit, `all` and `test`), `vars.ninja` (the tools as variables, defaulting to the names latti found them by, less the compiler's version suffix) and the generated inputs, stored under a directory per unit and copied into place by their edges. Every path relative to the project root, where the build runs, a statement's from its root's directory (2026-10-26); each command `cd`s into its unit's source directory and the paths under the root in its arguments are rewritten relative to it; a configure script and a Setup phase get them absolute through a `root` variable the shell sets; the `<pkg>_datadir` variables go in the environment of preprocessor and test runs. The shell is `sh` or `cmd`, which is where the two renderings differ (copy, stamp, hash check, environment) |
| `Latti.Export.Json` | the graph as JSON, its paths resolved (`resolveGraph`): `plan.json` with each unit's `steps`, `edges`, `outputs` and `tests`, plus the `sources` edges and the `root` |
| `Latti.Plan` | `latti plan`: plan as `build` does with the lock left alone, select the build targets and the test runs of the test suites among them, fetch and unpack the sources, compute the graph, write it |
| `Latti.Execute` | `execute`, running one action: the one place the in-library build spawns a program or writes a file. Sequential; two decisions of the executor's are taken here and not in the actions: a candidate source's compile, and its object among a link's inputs, go by what the `Discover` action wrote, which the action names (the edges a dynamic output adds); and a preprocessed module or an extra source whose output is newer than its source is not redone (the rebuilder's, wrapped around the action). **Deleted 2026-10-21** (executor step 3): the build runs the export's edges of the same actions (`Latti.Build`) |
| `Latti.Toolchain` | the toolchain probes (2026-10-21; `PLAN.md`, "Before M0: the executor", step 4): `configCompiler`, every known program configured, `ghc-pkg dump` of the project's dbs and `pkg-config`, as one record in `dist-latti/cache/toolchain` under a fingerprint of the installation, the settings that choose the programs and a stamp of every file and directory the answer came from; the one planning cache, replacing `ProjectPlanning`'s `compiler`, `programs` and the probing half of `solver-plan` |
| `Latti.Depfile` | what GHC and the C compiler say a build read (2026-10-22, executor step 5): a dependency file in Make's syntax, from `-MD` or `ghc -M`, parsed; the files the modules read and each module's source, from `ghc -M`'s makefile, the interfaces of home modules left out; where GHC writes a module's interface dump, and the `addDependentFile` usages in it; a printed path resolved against the directory the program ran in. Its suite is `depfile` |
| `Latti.Build` | the build (2026-10-21; `PLAN.md`, "Before M0: the executor", step 2): the export's graph as the engine's actions, an edge keyed by its first output, its dyndep file the discovery edge; the interpreter of an edge's commands, a program through `Latti.Process` with its response file and environment, the writes, copies and stamps, the dyndep file in Ninja's syntax; the edges' outcomes as the units', for the failure report, a helper's failure (the dependency plugin's) reported by each unit that waited on it; the dry run for the plan report; the traces in `dist-latti/cache/traces`. The fetch and unpack edges are the export's: `ensureSources` fetches and unpacks in-process before the graph is made. Since 2026-10-22 (step 5) an edge's discovered inputs are read after it ran (`discoveredInputs`): a dependency file's paths, and the `addDependentFile` usages of each module's interface dump, less the edge's own outputs; the discovery edge's makefile becomes its dyndep file in-process; a `Stamp` holds the digests of the edge's inputs. A workspace unit's whole source tree is an input only of the edges the export marks as reading it (`edgeReadsSourceTree`): preprocessing, a configure script, the Setup phases, an extra source that is neither C nor C++, a link with a library directory in the package |
| `Latti.Provider` | the analysis of a unit (`DESIGN.md` §8): its *provider*, the registration records of its libraries computed from its node and install directories before it is built, or read off the node for a pre-existing unit; and `localBuildInfo`, the projection of a concrete unit, its dependency closure's providers and its programs into the `LocalBuildInfo` the inherited build phases consume. The component graph inside it is still built by Cabal's Backpack configure, which is the planner's own linking code run once more. The providers of a plan are a lazy map, each computed from its dependencies' |
| `Latti.Targets` | target syntax and resolution, replacing `TargetSelector`; also what a program name on `latti run` resolves to |
| `Latti.Orchestration` | plan, select, prune, dry run, build, report; the reduced `ProjectOrchestration`, `CmdBuild` and `CmdTest`; `Latti.Plan` and `Latti.Run` use its phases |
| `Latti.Run` | `latti run`: what the program is, what to build for it, the GHC package environment, the PATH and data-dir variables, and the spawned program's exit status (`DESIGN.md` §13) |
| `Latti.Update` | the secure-repository branch of `CmdUpdate`; it then extends the derived index (`Latti.DerivedIndex`) |
| `Latti.DerivedIndex` | the derived index (`latti-hackage`) as latti uses it: `latti update` extends a repository's store with every `.cabal` revision in its index cache, parsing on every processor, unless the store's format version and the sizes of the tarball, the cache and the store's index, recorded beside the store (`derived-index.source`), say it is already current; a solve reads a release's stored form, by the block `IndexUtils` kept, instead of parsing its description, except for a release `allow-newer` or `allow-older` may rewrite |
| `app/Main.hs` | the command line, on `System.Console.GetOpt` |

## What was taken from Cabal and cabal-install-solver, and what changed

The import closure of the modules above in Cabal 3.18.1.0 is 145 of its 147
modules, about 53,000 lines, plus all 51 modules of cabal-install-solver
3.18.1.0, about 8,000 lines: the solver links Cabal too, so it had to come
along for its types to agree with the builder's. latti keeps 129 Cabal
modules, about 40,000 lines, under their original module names and in their
original formatting (2026-10-09), and since 2026-10-21, when PubGrub
replaced the modular solver, 17 modules of `cabal-install-solver`, about
1,900 lines: the types the plan is made of. The `Cabal` and
`cabal-install-solver` packages are no longer in the build plan.

**Removed from Cabal:**

- `Distribution.Simple` (`defaultMain` and the `UserHooks` interface) and
  `Distribution.Simple.UserHooks`. latti calls each phase directly through
  `Distribution.Client.InLibrary`;
- GHCJS and UHC: `Distribution.Simple.GHCJS`, `Distribution.Simple.UHC` and
  the dispatch on compiler flavour in `Build`, `Configure` and `Register`,
  which now know GHC only;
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
  (below) the repl branches of `GHC.Build.Modules`, `ExtraSources` and
  `Link` and `runReplOrWriteFlags`;
- the build driver (2026-10-15, step 3 of the action graph in `PLAN.md`):
  `Distribution.Simple.Build`'s `build_setupHooks`, `buildComponent`,
  `preBuildComponent`, the hooks runners and the `detailed-0.9` test suite
  as a library and a stub (`testSuiteLibV09AsLibAndExe`; the interface is a
  non-goal, `DESIGN.md` §15, and a unit with one is refused);
  `Distribution.Simple.GHC.Build` and `Build.Inputs`
  (`PreBuildComponentInputs`); `GHC.buildLib`, `buildExe` and `buildFLib`;
  `Distribution.Simple.ShowBuildInfo` and the `build-info.json` dump, which
  `latti plan` replaces (`DESIGN.md` §13). What stays of `Build` is the
  autogenerated files, the test phase's internal build tools and the test
  code generators; the internal package db went with per-unit dbs (step
  5). `GHC.Build.Modules`, `ExtraSources` and
  `Link` keep their option computation and lose their spawns: each is now
  a pure function to a list of steps, `GHC.Build.Steps.GhcStep` since
  2026-10-27, which `Latti.Analysis.Component` turns into
  `Latti.Action` steps holding commands; `GhcOptions` gains
  `ghcOptCcArgs` and `ghcOptCxxArgs`, C compiler options with path
  pieces, for the dependency file;
- the preprocessor driver (2026-10-15, step 4): `PreProcess`'s
  `preprocessComponent`, `preprocessFile`, `preprocessExtras` and the
  `PreProcessor` record of closures, with `ppOrdering` (never anything
  but `unsorted`) and the sdist variant; the builders `ppHsc2hs`,
  `ppC2hs`, `ppAlex`, `ppHappy` and `ppCpp` are one pure
  `preprocessorInvocation` to a `Latti.Invocation`, looking programs up
  in the configured db rather than on the search path again. The
  `build-info.json` reader of `ShowBuildInfo` went with step 3;
  `LocalBuildInfo.depLibraryPaths` is pure, without the
  canonicalisation of the dependencies' library directories;
- the test driver (2026-10-15, step 6): `Distribution.Simple.Test`,
  `Test.ExeV10` and `Test.LibV09`; `Latti.Test` runs the unit record's
  test runs, and `Build.addInternalBuildTools` went with them;
- the copy phase and the store (2026-10-15, step 6): `Distribution.Simple.Install`
  whole, `GHC.installLib`, `installExe` and `installFLib`,
  `Distribution.Client.Store` and the image directory; `Register` keeps
  `registerPackage` and `generalInstalledPackageInfo` and gains the one
  record shape, `unitInstalledPackageInfo`, written `${pkgroot}`-relative
  by `relocatableRecord`; its Setup command, registration scripts,
  `unregister`, and the inplace, absolute and relocatable record shapes
  are gone, and so are the ABI hash (`GHC.libAbiHashOptions`, the
  `AbiHash` action, `Register.abiHash`), which nothing read, and the
  install-dir templates of `userInstallDirTemplates`;
- `sdist`: `Distribution.Simple.SrcDist` keeps only `listPackageSources`,
  which the file monitor uses; the `Clean`, `SDist` and `Hscolour` flag
  modules go with it;
- `Distribution.Simple.BuildToolDepends` (2026-10-21). Each reader
  translated legacy `build-tools` entries again, and not against the same
  executables: the lock's edges and the tools namespace against none,
  because cabal's modular solver did so, the configured components and
  pubgrub against all of them. `Latti.BuildTools` translates them once, as
  a description is parsed, and every reader takes `build-tool-depends` as
  it stands. On the Hackage index no package has an executable named like
  one of the known tools in a package of another name, the one case where
  the two answers differed;
- the configure phase of `Distribution.Simple.Configure` (2026-10-13):
  `configure` and `preConfigurePackage`, the `Setup.hs` entry point that
  rediscovers the compiler and re-solves the package, and with them
  `computePackageInfo`, `configureFinal`, `configurePackage`,
  `configureComponents`, the dependency selection, the hooks runners, the
  `pkg-config` query and the persisted `setup-config`
  (`writePersistBuildConfig` and its readers), 1,500 lines. What remains
  is what the planner, the environment and `Latti.Provider` call: the
  compiler probes, `getInstalledPackages`, `adjustBuildOptions`, the
  required-program and `pkg-config` flag helpers, the foreign-library
  check. `Distribution.Simple.ConfigureScript` went with it the same day
  and came back when Configure packages returned to the in-library build;
  it takes the build directory from its flags rather than looking for it;
- script support (`cabal run script.hs`, `DESIGN.md` §15): the
  `fake-package` placeholder (`Distribution.Types.PackageName.Magic`), the
  `-x hs` script input of `GhcOptions`, the preprocessing exemption and the
  main-file special case in the GHC builder, and the script error
  constructors in `Distribution.Client.Errors`. A main file is Haskell by
  its extension and nothing else.
- `cabalGitInfo`, `cabalCompilerInfo` and the `Paths_Cabal` dependency.
  `cabalVersion` is the constant 3.18.1.0, the release this code comes from;
  the planner uses it for every in-library Setup and as the lower bound of
  the Cabal it picks for an external Setup.

**Removed from cabal-install-solver:** the modular solver (2026-10-21),
`Distribution.Solver.Modular` and its 26 modules, about 5,700 lines, with
the types only it read (`DependencyResolver`, `SummarizedMessage`, `Flag`,
`InstalledPreference`, `PackagePreferences`, `Variable`, and every setting
in `Settings` but `IndependentGoals`); with it went the solver half of
`Distribution.Client.Dependency` and the solver settings of the project
configuration, which latti's project file never set. `Latti.Solve`
resolves with PubGrub (`PLAN.md`, the solver in `latti/`). Before that,
the `debug-tracetree` and `debug-expensive-assertions` build modes and the
`edit-distance` dependency went.

**Changed in cabal-install-solver:** `ConstraintSourceLock` labels the
constraints that hold locked packages.

**Unchanged:** everything else, including the Backpack modules, the program
database, `GHC` (less its three `build*` entry points and its installs),
`Test`, the `SetupHooks` rules machinery and the `Setup.*` flag types.

The plan is unaffected: `plan.json` of a dry run is byte identical to the
one the previous latti produced on all four projects under `test/projects`.
The behaviour differences are the two above: configure does not run Cabal's
package checks, and GHC is the only compiler.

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
  inherited code, and typed events for Lattice's own reports, the plan
  (`PlanEvent`) and what happened to the lock (`LockEvent`), which the terminal
  renders as the lines cabal printed and `--message-format json` renders
  as objects with their fields, one per line on stdout, plain messages
  included as `{"type": "message", "severity", "text"}`. There is no notice level: cabal's
  `notice` is Info here, its `info` and `debug` are Debug. A sink that needs
  to be quieter for a sub-step is `quieter logger`, a contravariant map that
  demotes each message one step, which is what `lessVerbose` was. Fatal
  errors are plain exceptions, thrown where they happen (`die'`,
  `dieWithException`) and rendered once, by the handler in `Main`, at Error;
  they carry no verbosity, timestamp or call stack, and nothing is wrapped
  to 79 columns any more.
- **`Latti.Process`.** Where a child process's streams go is a `Stdio`,
  passed beside the logger and consumed by one spawn site,
  `runProcessWith`, which logs the command at Debug and never closes a
  handle it was given. A process started during a build is `detached`: no
  stdin, stdout and stderr to one handle, so a log keeps the order the
  process wrote in. A build log is `withBuildLog`: the logger fanned out to
  the file, plus the file as the process sink. Test suites get `terminal`.

What survives of `Distribution.Verbosity` is `VerbosityLevel`, the level
that tells the tools how chatty to be (`ghc -v`, `Setup -v3`): latti's
`-vv`, a plain configuration value in the setup flags
(`buildSettingToolVerbosity`, `toolVerbosity lbi`), never read off the
logger. The `+flag` syntax, output markers, timestamps, call-stack traces,
`VerboseException`, the `rawSystem*` family's handle juggling and
`verbosityHack` are all gone.

## No `Distribution.Compat`

No module in latti imports a `Distribution.Compat` module (2026-10-09), with
one exception: `Distribution.Compat.CharParsing`, because latti's `Parsec`
instances are written with the `CharParsing` class methods and `Cabal-syntax`
exports them from nowhere else. latti builds with one GHC, so the
compatibility layer had nothing left to smooth over; what it carried is now
explicit:

| was | now |
|---|---|
| `Compat.Prelude` (`Cabal-syntax`), and the solver's `Distribution.Solver.Compat.Prelude` over it | the implicit `Prelude` plus explicit imports from `base`, `containers`, `binary`, `deepseq`. `gmappend`/`gmempty` became `deriving via (Generically T)`; `catchIO`, `catchExit` and `tryIO` became `Control.Exception`'s `catch` and `try` at a fixed exception type; `<<>>` became `<>` |
| `Compat.Graph` (`Cabal-syntax`) | `Distribution.Utils.Graph`, the same code cut to what latti uses, with the `IsNode InstalledPackageInfo` instance that `Cabal-syntax` defines against its own class |
| `Compat.Lens` (`Cabal-syntax`) | `Distribution.Utils.Lens`, the type synonyms and combinators latti uses. `Cabal-syntax`'s lenses are plain van Laarhoven functions, so they fit it |
| `Compat.Binary`, `Compat.DList`, `Compat.NonEmptySet` (`Cabal-syntax`) | `Data.Binary` (and a local `decodeOrFailIO` in `ProjectPlanOutput`), a reversed-list accumulator in `Lex`, `Data.Foldable.toList` |
| `Compat.Stack` (Cabal) | `GHC.Stack`; `WithCallStack a` is `HasCallStack => a`. `parentSrcLocPrefix` and `withLexicalCallStack` moved to `Simple.Utils` |
| `Compat.Async` (Cabal) | the `async` package |
| `Compat.CopyFile`, `Compat.Process`, `Compat.Internal.TempFile` (Cabal) | `Simple.Utils`, their main importer; `filesEqual` to `Program.Ar`; `openTempFile` from `System.IO` |
| `Compat.Environment` (Cabal) | `System.Environment`; the Windows `getEnvironment` that upper-cases names went to `Program.Run`, the blank-allowing `setEnv` to `Client.Utils` |
| `Compat.Time` (Cabal) | `Distribution.Utils.ModTime` (`getFileAge` folded into `IndexUtils`) |
| `Compat.GetShortPathName`, `Compat.ResponseFile`, `Compat.SysInfo` (Cabal) | inlined into `ConfigureScript`; `GHC.ResponseFile`; deleted, unused |

Unused functions in the moved code (`copyFileChanged`, `openNewBinaryFile`,
`expandResponse`, and some of `Graph`'s API) were dropped. The Windows
branches of the moved code were checked by reading, not by a Windows build.
`plan.json` of a dry run is byte identical to the previous latti's on all
four projects under `test/projects`.

## The plan node

cabal-install's `ElaboratedConfiguredPackage` is one record of about ninety
fields, built with seven of them set to `error` thunks, then updated at
each later phase; its component id is a hash of the half-built record,
which works only because the hash never reads the fields that are still
bottoms. latti's node of the same name is instead assembled from layers,
each computed once from the ones before it and never changed afterwards:

| layer | holds | computed by |
|---|---|---|
| `SolvedPackage` | what the solver decided: id, description, source and its hash, flags, available stanzas | `solvedPackage` |
| `PackageConfiguration` | the project configuration applied to it: finalised description, build options, programs, Setup policy, haddock and test settings | `configurePackage` |
| `ElaboratedPackageOrComponent` | the dependencies, per component or for the whole package | `elaborateComponent`, `elaborateWholePackage` |
| identity | component and unit id, module shape, Backpack instantiation | the same, after mix-in linking; `instantiateInstallPlan` adds the instantiated units |
| `UnitTargets` | what one invocation asks: components to build, test and benchmark, and the optional stanzas a whole-package unit is configured with | `pruneInstallPlanToTargets` |

`packageHashInputs` takes the first three layers, so the identity is a
function of them and nothing refers back to the node. Every unit's id is
that hash (since 2026-10-15; cabal-install gives local packages `-inplace`
ids, and so did latti before one build style); a project package has no
source hash, so its id is stable across edits. The project-wide inputs live
in an `ElaborationContext`, built once by `elaborationContext`, and
`elaborateInstallPlan` is a short driver over the functions above.

**The plan and the environment (2026-10-12).** The elaborated plan says
what to build, for one compiler and platform (`ElaboratedSharedConfig` is
those two and nothing else), and holds nothing about this machine: no
program paths, no store, no build directory, no package db. The node lost
the three facts cabal-install stores on it that are about the machine, the
paths of its build-tool dependencies, the compiler's configured programs
and their paths; it keeps the program *arguments*, and a normalised copy of
them (`cfgProgramArgsNormalised`, computed once with the program versions)
for the unit hash and the file monitors, which is how the hash stays a
function of the node alone. Where things are comes from two places, kept
apart because they answer to different owners. The `BuildEnvironment`
(`Latti.ConcretePlan`) is what the machine provides: the configured
programs, the package dbs and a scratch directory. `rebuildInstallPlan`
returns it next to the plan, built
every run from the compiler and programs (each cached on its own) and never
cached with the plan. The `DistDirLayout` is project configuration: the
project root and `--builddir`, which say where the project's own build
products go. The planner uses it for its caches; the builder never sees it.
After pruning, `concretise` takes both and attaches them to every unit as a
`ConcreteUnit`: its directory and the layout inside it, its own package db
and the stack of its dependencies' dbs, cache directory, source directory
(a checkout, or where the tarball is unpacked under `dist-latti/src`),
program paths, build-tool paths and the dependencies' build cache files. The dry run, the build and `plan.json` read the concrete plan
and the environment, and nothing else; the plan cache, the lock and the
oracle below see only the pure plan. The scratch directory is still
`dist-latti/tmp`, where cabal-install keeps it; it is an environment value
so that it can move under the cache root when the per-project build
directory goes (`DESIGN.md` §17). This is cargo's `Unit` against its
`CompilationFiles`, and the target graph of `DESIGN.md` §8 before any path
exists.

The refactoring was checked by an oracle: `plan.json`, the elaborated-plan
dump and the pruned plan of a dry run were recorded before any change for
three projects (a library, executable and test suite depending on `split`; a
Backpack package with a signature, an implementation and an executable; this
repository's three packages) and compared after every step. All three were
byte identical throughout, so every unit hash is the same as cabal-install's
planner computes.

## The build path, enumerated

`DESIGN.md` §8 ("The action vocabulary", 2026-10-14) names the node kinds
a unit's analysis yields. This table maps every inherited function on the
build path to its kind, and says what becomes of it under `PLAN.md`
("Before M0: the action graph and self-hosting"). Taken from a pass over
every spawn and file write from `buildSelected` down to `runGHC` on
2026-10-14.

| inherited function | kind | what becomes of it |
|---|---|---|
| `ProjectBuilding.rebuildTargets`, `InstallPlan.execute` | the executor, unit level | replaced 2026-10-21 (`PLAN.md`, "Before M0: the executor", step 2): `Latti.Build.buildGraph` runs the export's graph through `latti-engine`, one suspending scheduler over every unit's edges, a unit boundary an ordinary edge; deleted the same day (step 3), `InstallPlan.execute` with it |
| `ProjectBuilding.rebuildTargetsDryRun`, `PackageFileMonitor` | the rebuilder | replaced 2026-10-21: the engine's constructive traces, one per edge, in `dist-latti/cache/traces`; `Latti.Build.checkGraph` answers the plan report; the per-file "output newer than source" checks of Cabal's preprocessing and extra-source compiles went with `Latti.Execute`; deleted the same day (step 3) |
| `ProjectBuilding.rebuildTarget`, `asyncDownloadPackages`, `withTarballLocalDirectory`, `unpackPackageTarball`, `moveTarballShippedDistDirectory` | fetch, unpack | the unit record's source step (step 2); fetch nodes only in the export (step 7); since 2026-10-21 `Latti.Build.ensureSources` fetches and unpacks every tarball unit before the graph is made, in sequence, where `asyncDownloadPackages` downloaded ahead of the build |
| `ProjectBuilding.createPackageDBIfMissing` | executor bookkeeping | gone 2026-10-15 (step 5): the register phase creates the unit's own db |
| `UnpackedPackage.buildAndRegisterUnpackedPackage`, `PackageBuildingPhase` | the unit record | done 2026-10-14: `Latti.Analysis.UnitBuild`, interpreted by `rebuildTarget` and the two style functions (step 2); the interpreter went 2026-10-21 (executor step 3), the record now read by the export alone |
| `InLibrary.configureAction`, `ConfigureScript.runConfigureScript` | configure | a node; `.buildinfo` an input of the unit's later nodes (step 2) |
| `UnpackedPackage.compileSetupExecutable`, `updateSetupScript`, `compileSetupScript` | setup compile | `SetupExecutable` in the record names the build type, the Cabal version and the packages; the compile itself is still the interpreter's (step 2, done 2026-10-14); since 2026-10-21 the export's `ghc setup` edge, over `setupCompileOptions`, and the three functions are gone (executor step 3) |
| `UnpackedPackage.runSetupExecutable`, `SetupFlags`, `SetupCompat` | setup phase | one step per phase in the record, holding its flags and arguments; the filtering for the Setup's Cabal version is the interpreter's (step 2, done 2026-10-14); since 2026-10-21 the export's `setup` edges, with `setupCommandArgs` and `setupEnvironment`, and `runSetupExecutable` is gone (executor step 3) |
| `InLibrary.build`, `Build.build_setupHooks`, `buildComponent`, `preBuildComponent` | the component action list | done 2026-10-15: `Latti.Analysis.Component.componentActions` to a list of `Latti.Action` steps, `Latti.Execute.execute` for each (step 3); since 2026-10-21 the build runs the export's edges of those steps instead, and `InLibrary.build` and `Latti.Execute` are deleted (executor step 3) |
| `Build.builtinAutogenFiles`, `PathsModule`, `PackageInfoModule`, `Macros` | autogen | done 2026-10-15: the `Autogen` step holds the files' contents, a pure function of the plan; the exporter writes them at export time (step 3, 7) |
| `Build.createInternalPackageDB`, `addInternalBuildTools` | executor bookkeeping | gone from the build 2026-10-15 (step 5), as dead code: an in-library unit is one component, or a pre-1.8 package whose executables cannot depend on its library or its build tools; `addInternalBuildTools` stays for the test phase's path (step 6) |
| `PreProcess.preprocessComponent`, `preprocessFile`, `ppHsc2hs`, `ppC2hs`, `ppAlex`, `ppHappy`, `ppCpp` | preprocess | done 2026-10-15: one `Preprocess` step per source, its `Invocation` from `preprocessorInvocation`, a `CopyFile` for the hs-boot; the suffix lookup is the inventory's (step 4) |
| `PreProcess.preprocessExtras`, `ppHsc2hsExtras`, `ppC2hsExtras` | discover | done 2026-10-15: `hsc2hs`'s C file is a declared output of the `Preprocess` step when the source has a `#def`; `c2hs`'s is a candidate `CompileExtra` per `.chs` module, and the `Discover` step writes which were written, for the candidates' compiles and the links to read (step 4) |
| `Build.generateCode` | analysis | done 2026-10-15: runs the `test-code-generators` tool in the inventory (`Latti.Analysis.Sources`), before the component's actions exist, since its output names modules |
| `GHC.Build.build`, `Modules.componentInputs`, `findExecutableMain` | planning query | done 2026-10-15: the inventory's `sourcesMain`, looked up before preprocessing, predicting a preprocessed main (step 4) |
| `Modules.buildHaskellModules` | compile | done 2026-10-15: `compileSteps`, pure, one `Compile` step per way or dynamic-too pair and a `CopyDirectory` step for the `.mix` files; keeps `buildOpts :: BuildWay -> GhcOptions` for the link (step 3) |
| `ExtraSources.buildAllExtraSources`, `GHC.Build.Utils.checkNeedsRecompilation` | compile extra source; rebuilder | done 2026-10-15: `extraSourceSteps`, pure, one `CompileExtra` step per source and way; the check is the executor's, around the step (step 3) |
| `Link.linkOrLoadComponent`, `linkLibrary`, `linkExecutable`, `linkFLib`, `Ar.createArLibArchive`, `Ld.combineObjectFiles` | link | done 2026-10-15: `linkSteps`, pure, `Archive`, `CombineObjects`, `Link` and `Rename` steps per wanted way; `getHaskellObjects` is a pure list (no `-split-objs`); `getRPaths` is pure (`depLibraryPaths` without canonicalisation) and the `extra-lib-dirs` go to the linker as written (steps 3, 4) |
| `Build.buildComponent`, the `CLib` inplace registration | register inplace | a `RegisterInplace` step of the per-package build (step 3, 2026-10-15); gone with step 5 as dead code |
| `Install.install_setupHooks`, `copyPackage`, `copyComponent`, `installDataFiles`, `installIncludeFiles`, `GHC.installLib`, `installExe`, `installFLib` | copy | gone 2026-10-15 (step 6): outputs land in the unit's directory and the record points there; `install-includes` and `data-files` are planning queries of the inventory and one `CopyFile` step per file into the unit's `include/` and `data/`; `Strip` is a step after a link or archive when stripping is on, since 2026-10-26 a field of the link or archive step |
| `UnpackedPackage.copyPkgFiles`, `Store.newStoreEntry` | executor bookkeeping | gone 2026-10-15 (step 6): no store, no image, no commit |
| `Register.register`, `generateRegistrationInfo`, `GHC.libAbiHash`, `HcPkg.register`, `recache` | abi hash, register | the hash was the `AbiHash` step (step 4) and is gone (step 6): nothing read it; the register phase writes the unit's records (`Latti.Provider.unitRecords`, one shape, `${pkgroot}`-relative) into its own db and recaches, with no Setup round trip in-library (step 6); a register node in step 7's export |
| `Test.test`, `ExeV10.runTest`, `Hpc.markupPackage` | test | done 2026-10-15 (step 6): the unit record's `TestRun`s, run by `Latti.Test`; `Hpc.markupPackage` stays for the coverage report; a phony target in the export (step 7). Since 2026-10-21 the export's `test` edge is the run, through `Latti.Build`, and `Latti.Test` is gone (executor step 3); the coverage report is not an edge yet |
| `UnpackedPackage.unitProgramDb`, `ConcretePlan.buildEnvironment`, `queryPkgConfig`, `GHC.configure`, `Internal.configureLd`, `getGhcInfo`, `getExtensions` | toolchain probes, planning queries | the environment; the per-unit program lookup stays in the interpreter, since 2026-10-15 (step 5) without the build-tool directories on GHC's `PATH` and the data-dir variables in every program's environment (`DESIGN.md` §17), so `ghcInvocation` is pure; the lookup itself is a planning query in IO, to move ahead of the graph with M0 |

## What has been checked

Each of these was run, not inferred, on Linux with GHC 9.12.4 on 2026-10-07:

- `cabal test` in this directory: the project-file suite passes, 91 cases.
- A small project with a library, an executable and a test suite depending on
  `split` from Hackage: download, store build, local build, "Up to date" on
  the second run, and a rebuild of exactly the dependents after an edit.
  Passing and failing tests are reported, a compile error names the failed
  unit, and target, project-file and constraint errors are reported.
- `latti-parsing` under `latti test`: its golden suite passes, 293 cases.
- **latti builds itself.** The project was this package, `latti-parsing`,
  `cabal-parsing-description` and the sibling `Cabal`, `Cabal-syntax` and
  `cabal-install-solver`, with about 95 Hackage
  dependencies. Among them is `network`, which is `build-type: Configure`.
  The resulting binary then ran `latti test` on the same project: the
  `projectfile`, `spec` and `cabal-install-solver` `unit-tests` suites pass.

Run on 2026-10-08, after the planner was restructured:

- The oracle described in [The plan node](#the-plan-node): byte-identical
  plans on all three projects after each of the six steps.
- `cabal test` in this directory: 91 cases.
- `cabal run latti-projects`, the end-to-end runner over
  [`test/projects`](test/projects/README.md), against an empty store: a
  project depending on `split` from Hackage builds, is up to date on a
  rerun, runs its executable and passes its test; a Backpack project builds
  and its instantiated executable runs; a `build-type: Custom` package
  compiles its Setup executable against Cabal from the store and builds
  through it; a `build-type: Hooks` package has the solver add
  `Cabal-syntax`, `Cabal` and `Cabal-hooks` 3.18 as setup dependencies,
  builds them into the store, and builds through its Setup. Each is up to
  date on a rerun.

Run on 2026-10-09, after the Cabal library and the solver were brought in as
source:

- `cabal build all` from a clean `latti` build directory: zero warnings.
- `cabal test all`: the `projectfile` suite, 91 cases, and `latti-parsing`'s
  `spec`, 293 cases.
- `plan.json` of `latti build --dry-run` on each project under
  `test/projects`, byte identical to the one the previous latti wrote in the
  same directory and store. The other files under `dist-latti/cache` are
  file-monitor state with timestamps and differ between two runs of one
  binary, so they are not an oracle.
- `cabal run latti-projects` against an empty store: all four projects pass,
  including the Custom and Hooks packages whose Setup is compiled against
  Cabal from the store. The runner keeps its package cache between runs:
  the first run downloads the Hackage index with `latti update`, later runs
  only update it.

Run on 2026-10-12, after the Setup phases moved into `UnpackedPackage` and
the plan was split from the build environment:

- `cabal build latti`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- `plan.json` of `latti build --dry-run` on each project under
  `test/projects`, byte identical before and after the split, in the same
  directory and store. The first dry run after the split reconfigures each
  local package once, because the node value the package file monitor
  compares changed; the unit ids did not.
- `cabal run latti-projects` against an empty store: all four projects
  pass.

Run on 2026-10-13, after `DistDirLayout` left the build environment and
the builder:

- `cabal build latti`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- `plan.json` of `latti build --dry-run` on each project under
  `test/projects`, byte identical before and after, in the same directory
  and store.
- `cabal run latti-projects` against an empty store: all four projects
  pass.

Run on 2026-10-13, after the in-library configure step was replaced by
the projection of `Latti.Provider` and Configure packages moved to Setup
mode:

- `cabal build all`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- `cabal run latti-projects` against an empty store: all four projects
  pass. `hooks` now builds `process-1.6.30.0` (Configure) through a Setup
  executable compiled against the compiler's Cabal, and plans it again
  from the lock the same way. No `setup-config` file is written anywhere
  under `dist-latti`.
- The plan's pre-existing units include `rts`, `ghc-prim`, `ghc-bignum`
  and `base`, so the closure a unit is configured against is complete
  without a package db read.

Run on 2026-10-13, after Configure packages returned to the in-library
build with a configure action:

- `cabal build latti`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- `cabal run latti-projects` against an empty store: all five projects
  pass, among them the new `configure` fixture, whose `.buildinfo` reaches
  the library and the executable, also after a rebuild that skips
  configure. `hooks` builds `process-1.6.30.0` (Configure) in-library: no
  Setup executable is compiled for it, and the setup executable cache is
  never created.

Run on 2026-10-13, after the implicit setup dependencies were removed:

- `cabal build latti`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- `cabal run latti-projects` against an empty store: all six projects
  pass. `hooks` builds with no `Cabal` added to its `setup-depends`: its
  Setup is compiled against the `Cabal` that `Cabal-hooks` brings in.
  `custom-no-setup` is refused after solving, with the error naming the
  package and the stanza to add, and no lock is written.

Run on 2026-10-15, after per-unit package dbs (step 5):

- `cabal build all`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- `cabal run latti-projects` against an empty store: all six projects
  pass. The store holds one `package.db` per library unit, five, and
  none for `alex`, which has no library; each holds the unit's `.conf`
  and a `package.cache`; the store has no shared db.
- latti built itself against a scratch store, exit code 0: 87 store
  units, 85 of them with a db, and the three workspace packages' library
  units each with a db under their build directories; no register lock,
  no db created ahead of the build. The self-built `latti` reports the
  project up to date, and `latti run ghc -e` runs with an environment
  file listing the 90 dbs of the plan.
- The same build run over a `dist-latti` from before this step: the
  registration monitor, keyed by the unit's db, reports "cannot read
  state cache" for each library unit, which rebuilds and registers into
  its own db. A first attempt without the keyed monitor failed, GHC
  refusing the dependency's missing db, which is how the key came about.

Run on 2026-10-15, after one build style replaced the store and inplace
builds (step 6, first part):

- `cabal build all`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- `cabal run latti-projects` from fresh build directories: all six
  projects pass, `custom` and `hooks` compiling their Setup against a
  Cabal built as a dependency under `dist-latti`.
- latti built itself cold, with a fresh `dist-latti` and only the package
  cache kept, exit code 0: 99 units, 88 of them libraries with a db, 85
  tarballs unpacked under `dist-latti/src`; 847 seconds, which is the cost
  of building dependencies per project that the §9 store is to remove. A
  second `latti build` reports "Up to date" in 3 seconds. `alex`'s
  templates are under its unit's `data/`; `network`'s headers under its
  `include/`; no record points into a source tree.
- Deleting every unit's `package.db` and building again registered all 88
  units in 100 seconds, without recompiling: the registration monitor
  watches the db. The records read `${pkgroot}/build` and
  `${pkgroot}/include`; the self-built `latti run ghc -e` compiles and
  runs against them.

Run on 2026-10-15, after the test phase became the unit record's test
runs (step 6, second part):

- `cabal build all`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- `cabal run latti-projects` from fresh build directories: all six
  projects pass, `with-split`'s test suite among them.
- `latti test` on this repository through `Latti.Test`: the
  `latti-parsing` `spec` suite, `projectfile` and `lock` pass, each
  logged under its unit's `test/` with the package log beside it.

Run on 2026-10-15, after the exporter (step 7):

- `cabal build all`: zero warnings. `cabal test latti`: the `projectfile`
  suite, 91 cases, and the `lock` suite, 53 cases.
- Each buildable fixture, exported from a fresh copy with `latti plan
  --format ninja` and built with `ninja` 1.13: the export fetches the
  dependencies from Hackage with the hash checked, a second `ninja` has
  nothing to do, `ninja test` passes, and the executables print what the
  build's do. `hooks` builds `alex` and runs it through the export, with
  its data files found through `alex_datadir`. `custom-no-setup` is
  refused by `plan` as by `build`.
- latti itself, exported from a fresh copy of the repository with only the
  package cache kept and built with `ninja`: about 1070 edges, 85
  tarballs fetched by `curl`, `network`'s configure script and the
  plan-built `hsc2hs` among them; 95 seconds to a failure that was the
  last bug fixed (a dependent not waiting for a build tool's data files),
  then 231 seconds to the end, exit code 0; a second `ninja` has nothing
  to do. `ninja test` on the export runs the `latti-parsing` `spec`
  suite, `projectfile` and `lock`: 293, 91 and 53 cases pass. The
  ninja-built `latti` runs, and builds the project.
- The fixpoint of step 8: the `latti` that `ninja` built, run on the same
  copy with the same lock, writes a byte-identical export (`diff -r` of
  the two directories is empty), and `ninja` on the rewritten export has
  nothing to do. An earlier attempt differed only because the ninja-built
  `latti` was from older sources than the cabal-built one; the exporter
  now also leaves a file it would write unchanged alone, so an export
  written over itself keeps the build up to date.

Not checked: Windows, and the export's `cmd` rendering with it; macOS's
`shasum` in the export's download edge; `c2hs`; a package with
`pkgconfig-depends`; coverage (`--enable-coverage`), whose report path is
kept but was not run.

## Building

latti is part of the repository's root `cabal.project`. Its only dependency
from the Cabal family is `Cabal-syntax` 3.18 from Hackage; nothing comes
from a sibling checkout:

```console
cabal build latti
cabal test latti
cabal run latti -- --help
cabal run latti-projects
```

latti also builds itself, without cabal (`DESIGN.md` §17; `PLAN.md`, step
8): `bootstrap/<platform>-<compiler>/` holds the Ninja export of
`latti:exe:latti` from the repository's `latti.lock`, and
`bootstrap/bootstrap.sh` runs `ninja` on the one for the machine's GHC
and installs the result into `.local/bin`. It needs `ghc`, `ninja`,
`curl` and `tar`, and on Windows an MSYS2 `sh` for `network`'s configure
script. The one path of the machine the build names, the compiler's
library directory where the boot packages are, is the variable
`ghc_libdir` in `ghc.ninja`, which `bootstrap.sh` writes from `ghc
--print-libdir` and which is not committed. `bootstrap/export.sh`
rewrites the export with the bootstrapped latti (or the latti given),
and `bootstrap/check.sh` is the fixpoint check: the latti the export
builds must write the export back unchanged, which CI runs on every
push. The check found two leaks the first time it ran, the root
directory's name in the header and an absolute path in a description,
which is what it is for. The export is about 1.5 MB, most of it
`build.ninja`; the exports are regenerated and committed whenever the
plan, the lock or the exporter changes. Only the Linux export exists so
far; the first Windows one has to be made on Windows.
