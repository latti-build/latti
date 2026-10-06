# latti (prototype)

A command-line build tool built around cabal-install's planner and builder,
`Distribution.Client.ProjectPlanning` and `Distribution.Client.ProjectBuilding`.
Everything else in cabal-install was cut away or replaced with something
smaller.

This package is a **prototype**, and it contradicts several decisions in
[`DESIGN.md`](../DESIGN.md) on purpose:

- it links the `Cabal` library and `cabal-install-solver` (§1, §7);
- it builds through Cabal's `Setup` interface, so `ghc --make` runs per
  component (§10);
- local packages build into a per-project `dist-latti/` directory (§9).

Those decisions still stand. This package is a working base to replace piece
by piece, not the design.

## Using it

```console
latti build [OPTIONS] [TARGET...]   # build; no targets = every component of every project package
latti test  [OPTIONS] [TARGET...]   # build and run test suites
latti update                        # refresh the Hackage index
```

Targets are `PKG`, `PKG:lib`, `PKG:NAME` or `PKG:KIND:NAME`, with KIND one of
`lib`, `flib`, `exe`, `test`, `bench`. The options are `-v[N]`, `-j[N]`,
`-w PATH`, `--dry-run`, `--keep-going` and `--offline`. `latti --help` lists
them.

latti looks for `cabal.project` in the current directory and then in each
parent, stopping at the home directory. If it finds none, the project is the
package in the current directory.

## What it reads, and where it writes

**Project file.** A subset of `cabal.project`, read by `Latti.ProjectFile` on
this repository's `cabal-parsing`:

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
| Hackage index and tarballs | cabal-install's package cache, located by cabal's own rules (`$CABAL_DIR/packages`, `~/.cabal/packages`, or `~/.cache/cabal/packages`), so both tools share one index and one set of downloads |
| store, build logs, compiled `Setup` executables | `$LATTI_CACHE_DIR`, default `~/.cache/latti`. Never cabal's store: the two tools' unit ids need not agree |
| local packages' build output | `dist-latti/` in the project root |

## Is it cabal-install?

No. It is cabal-install's planner and builder with a different front end. The
differences are deliberate:

- **Tests and benchmarks of local packages are always enabled** (`DESIGN.md`
  §6). They are solver constraints. A test suite whose dependencies cannot be
  satisfied makes planning fail; it is not silently dropped. The escape hatch
  is `buildable: False`.
- **`hackage:NAME` packages are targets.** A bare `latti build` builds their
  libraries and executables too. They build into the store like any
  dependency, and their test suites are never built.
- **Setup methods.** Simple and Configure packages run in-library, as in
  cabal-install. Hooks packages always get an external Setup executable:
  cabal-install's in-library Hooks support needs the `hooks-exe` protocol,
  which was not carried over. Custom packages are unchanged.
- **Configuration defaults are fixed.** The compiler is GHC. The only
  repository is hackage.haskell.org, verified with hackage-security against
  the root keys cabal-install ships. The solver settings are cabal-install's
  defaults.
- **Commands.** Only `build`, `test` and `update`. There are no directory,
  file or module targets, no GHC environment files, no build reports, no
  `cabal.project` writing, and no `repl`, `haddock`, `run`, `install` or
  `freeze`.
- **Output.** The plan printout and failure reports are simplified
  (`Latti.Orchestration`). When a build fails, the report points at the log
  instead of printing it inline.

## What was taken from cabal-install, and what changed

The import closure of `ProjectPlanning` and `ProjectBuilding` in
cabal-install is 90 modules and about 45,000 lines. latti keeps 58 of them,
about 27,000 lines. 3 are byte-for-byte cabal-install's and 39 more differ
only in their imports; module names are kept so that `diff` against upstream
stays easy. latti adds 1,700 lines of its own: `Latti.*`, `app/` and `test/`.

**Removed:**

- the command line (`Setup`, `NixStyleOptions`, `ProjectFlags`,
  `ReplFlags`, `ManpageFlags`);
- configuration files (`Config`, `ProjectConfig.Legacy/Parsec/Import/
  FieldGrammar/Lens`, `ParseUtils`, `Distribution.Deprecated.*`);
- `TargetSelector`, `BuildReports.*`, `Init.*`, `VCS` and
  `CmdInstall.ClientInstallFlags`;
- `Compat.Prelude`, `Compat.Orphans`, `Compat.Semaphore` and `Compat.Tar`.
  Modules import `Distribution.Compat.Prelude` from `Cabal-syntax`, plus
  `Distribution.Parsec`, `Distribution.Pretty` and `Distribution.Verbosity`
  where they use them; `JobControl` uses `base`'s `QSem`;
- the `hooks-exe` dependency, and `echo`, `edit-distance`, `parsec`,
  `regex-*`, `text` and `unix`.

**Rewritten or extracted:**

| module | change |
|---|---|
| `ProjectConfig` | reads latti's project file; local and by-name packages only; `defaultProjectConfig` replaces the global config file |
| `ProjectConfig.Types` | fields for removed features dropped |
| `ProjectPlanning` | `rebuildProjectConfig` reads the project file directly (no conditionals, no compiler needed); planning-failure reports removed |
| `SetupWrapper`, `InLibrary` | Hooks never in-library; no `hooks-exe` |
| `SetupCompat` | the `filter*Flags` functions from cabal-install's `Setup`, unchanged |
| `UserConstraint` | the constraint half of cabal-install's `Targets`, unchanged |
| `Tar` | `createTarGzFile` and `extractTarGzFile` from `Compat.Tar`, for `tar` 0.7 only |
| `Types.Repo` | the `Binary` and `Structured` orphans for `URI`, from `Compat.Orphans` |
| `Types.BuildResults` | no `Binary` or `Structured` for `BuildFailure`: nothing serialises it, and it needed an orphan `Binary SomeException` |
| `DistDirLayout`, `IndexUtils`, `Errors`, `Version`, `ProjectPlanning.Types`, `UnpackedPackage` | imports and directory names only |

**New:**

| module | what |
|---|---|
| `Latti.ProjectFile` | the project-file reader (field layer only, no Cabal dependency) |
| `Latti.Directories` | latti's cache root and cabal's package cache |
| `Latti.Targets` | target syntax and resolution, replacing `TargetSelector` |
| `Latti.Orchestration` | plan, select, prune, dry run, build, report; the reduced `ProjectOrchestration`, `CmdBuild` and `CmdTest` |
| `Latti.Update` | the secure-repository branch of `CmdUpdate` |
| `app/Main.hs` | the command line, on `System.Console.GetOpt` |

## What has been checked

Each of these was run, not inferred, on Linux with GHC 9.12.4 on 2026-10-07:

- `cabal test` in this directory: the project-file suite passes, 91 cases.
- A small project with a library, an executable and a test suite depending on
  `split` from Hackage: download, store build, local build, "Up to date" on
  the second run, and a rebuild of exactly the dependents after an edit.
  Passing and failing tests are reported, a compile error names the failed
  unit, and target, project-file and constraint errors are reported.
- `cabal-parsing` under `latti test`: its golden suite passes, 293 cases.
- **latti builds itself.** The project was this package, `cabal-parsing`,
  `cabal-parsing-description` and the sibling `Cabal`, `Cabal-syntax`,
  `Cabal-fields` and `cabal-install-solver`, with about 95 Hackage
  dependencies. Among them is `network`, which is `build-type: Configure`.
  The resulting binary then ran `latti test` on the same project: the
  `projectfile`, `spec` and `cabal-install-solver` `unit-tests` suites pass.

Not checked: Windows, `build-type: Custom` and `Hooks` packages, and
Backpack.

## Building

latti has its own `cabal.project`, so the `Cabal` library stays out of the
repository's main project. It needs the sibling `cabal-fields` checkout for
`Cabal`, `Cabal-syntax`, `Cabal-fields` and `cabal-install-solver` 3.17:

```console
cd latti
cabal build all
cabal test all
cabal run latti -- --help
```
