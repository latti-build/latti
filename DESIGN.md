# Lattice design

Lattice is a build system for Haskell, intended to replace cabal and stack for
the typical developer workflow. The command-line tool is `latti`. Both names
are working titles.

This document is the authoritative statement of what Lattice is and why.
`CLAUDE.md` covers how to work in the repository. Inspirations, in order
of how much they have shaped the design: Buck2, uv, cargo. The theory
follows *Build Systems à la Carte* (Mokhov, Mitchell, Peyton Jones; ICFP
2018 and JFP 2020).

**How to read it.** Each section states the design: the model first, the
details after. It says nothing about progress. What is built, what
remains and in what order are the backlog's (`backlog/`, read with the
`backlog` CLI), and what the `latti` package does today is in
`latti/README.md`. Everything stated here is the current answer, and is
not changed without a reason recorded here. Where the design is not
decided, the text says **undecided** and names the spike in the backlog
that holds the options and what settles it (`TASK-95`); a passage that
follows such a line is a sketch. Alternatives considered and turned down
appear as *Rejected*, with the reason, so that they are not proposed
again by accident.

The section numbers are stable: the backlog, the package READMEs, the
code and the website refer to them.

## Vocabulary

- **Package**: what a `.cabal` file describes. **Component**: a library,
  sublibrary, executable, test suite, benchmark or foreign library of a
  package.
- **Package model**: what Lattice reads a `.cabal` file into: the fields
  it acts on, with each component's fields in guarded blocks (§2).
- **Unit**: a component together with its Backpack instantiation. It is the
  identity of a build target and of a store entry; never a bare package or
  component (§2).
- **Configured unit**: a unit with its flag assignment, toolchain, target
  platform and the options its profile gives it (§8). A node of the target
  graph.
- **Platform**: an architecture and an operating system, what `arch()`
  and `os()` read in a `.cabal` file, written `ARCH-OS` in Cabal's
  spelling (`x86_64-linux`). The compiler is not part of it.
  **Declared platforms**: the platforms a project is locked for: its
  `platforms:` field (§4), or the default set (§5).
- **Workspace package**: a package listed in the project's `packages:` field
  (§4). Its components are the top-level targets. Everything else the build
  needs is a **dependency**. Whether a by-name or repository entry in
  `packages:` is a workspace package in every respect is undecided
  (TASK-97).
- **Namespace**: one solver run's universe of names: the main plan, or one
  `setup-depends` set, or one `build-tool-depends` set (§5).
- **Provider**: what a unit's dependents may know about it, computed before
  any action runs (§8).
- **Action** or **node**: one command with declared inputs and outputs (§8).
  **Edge**: an input produced by another node. **Discovery edge**: a node
  whose output file adds edges to nodes that already exist. **Artifact**:
  a path as the analysis holds it, with its producer known: a node's
  output, a source file, or a file of a provider (§8).
- **Planning task**: one step of planning behind a key, whose only access
  to anything is to fetch another key (§8, §11). **Input**: a key no task
  computes, read from the world: a file, a directory listing, a
  register. **Register**: an input with a fixed name whose content the
  invocation, the project file and the toolchain give: the compiler, the
  target platform, the flags, the profile (§8). **Stage**: one of the
  four steps of planning, each reading what the one before it names (§8).
- **Store**: the global, action-keyed cache of outputs (§9).
  **Environment**: a view over the store that a command runs against (§9).
- **In-library build**: Lattice drives the compiler itself (§10). **Setup
  mode**: Lattice drives the package's `Setup` executable through the Setup
  command line (§3).

## 1. Scope

### What Lattice builds

- Lattice builds cabal packages, meaning packages
  described by a `.cabal` file.
- Lattice builds them **without using the Cabal library**, meaning the
  `Cabal` build library and the `Setup.hs` interface. §7 lists the places
  Cabal code is involved and the rules that confine it.
- Lattice builds stack projects. Lower priority than cabal packages, and
  undecided (TASK-107).
- Lattice fetches packages from Hackage (§5).
- Lattice fetches snapshots from Stackage (§5).

### What Lattice is

- Lattice is a **build system, not a package manager**. There is no
  `latti install` (§15). Running a Hackage tool without installing it,
  `latti tool run` (the `uvx` analogue), is in scope but undecided (§13;
  TASK-106).
- **Developer experience first.** Good defaults; when the user's intent is
  ambiguous, guess the most plausible reading rather than demand a flag.
  This rule is about intent: which executable `latti run` means, which
  package `latti add` edits. Ambiguous or unsupported *input* is an error
  that names the fix: a project-file field Lattice does not read (§4), a
  Custom package without `custom-setup` (§3), two workspace executables of
  one name (§13), an index that disagrees with a lock pin (§5). A silently
  different build is worse than a flag.
- **Fast incremental builds** are a primary optimisation target (§10,
  §11).
- **Windows is a tier-1 target from day one.** Lattice's own code never
  relies on Unix-only features or semantics (§14).
- Lattice is not a drop-in replacement for cabal or stack, but supports
  largely the same features and the same day-to-day workflow.

## 2. Package model

- The `.cabal` file is the package manifest. No new
  manifest format, and no new manifest fields (§15).
- Every component kind is a build target: library,
  sublibraries (with visibility), executables, test suites
  (`exitcode-stdio-1.0`), benchmarks.
- A component may depend on another package's public sublibrary, which
  resolution resolves like a package (§5).
- `foreign-library` is deferred, not designed out (§15).
- `hsc2hs`, C sources, `extra-libraries`, CPP, Template
  Haskell, and `build-tool-depends` (alex, happy, …) are supported. Build
  tools are built from Hackage like any other dependency, resolved in their
  own namespace (§5), and put on the PATH of the build that needs them.
- `pkgconfig-depends`: the library's flags come from
  `pkg-config`, and the names enter the unit id (§8).
- `c2hs`: it comes from Hackage as a build tool, and the
  C source it writes for a module's C wrappers is compiled and linked like
  `hsc2hs`'s (§8).
- `mixins` for renaming and hiding.
- **Backpack signatures are supported.** The one thing
  this requires of every other part: the identity of a build target and of
  a store entry is a *unit*, a component together with its instantiation,
  never a bare package or component (§9). What a session does with an
  indefinite unit and its instantiations is in §13; whether the editor
  helper supports an instantiation is undecided (TASK-75).
- hpack (`package.yaml`) is read natively when stack support arrives,
  since most stack projects have no `.cabal` file checked in; undecided
  with it (TASK-107).

**Rationale.** Nearly every `.cabal` feature is in use on Hackage. The
exceptions worth cutting are the `detailed-0.9` test interface, which is
dead in practice, and (initially) foreign libraries.

### The package model

Lattice reads a `.cabal` file into a package model of its own: the
fields Lattice acts on, and nothing else. Every `.cabal` and `.buildinfo`
file Lattice plans with is read into it, with a warning about a
workspace package's unknown fields, and `allow-newer:` and
`allow-older:` (§4) relax it. Resolution, the lock and the planner read
it (§5): the solver reads a release's conversion at the solver's
boundary (below), and a package's namespaces, its edges and the plan's
units come from the package configured; the analysis of a configured
unit reads the configured component (§8). The model reads every
revision in the
Hackage index (2026-11-09) as `Cabal-syntax` does, but 44 of the 57 that
`Cabal-syntax` patches before reading and 3 that the path rule refuses,
configures every component of them as cabal does on four platforms and
compilers, but the 5 whose `main-is` is outside the package, and,
converted, gives the solver what `Cabal-syntax`'s reading gives on the
same four, but for the foreign libraries the model leaves out
(*Evidence*, below).

cabal has one type for every reader, `GenericPackageDescription`: the
solver, the builder, `cabal check` and the pretty-printer share it, so it
carries every field, and each is parsed whether anything reads it or not.
cargo splits by reader: the resolver and the index see a summary (name,
version, dependencies, features), and the full manifest exists only for a
package being built. uv reads dependency metadata and leaves the rest to
the build backend. Buck2 has unconfigured targets, whose attributes may
hold a `select()`, and configured ones, where each is resolved. Lattice
follows Buck2 for the two stages, which §8 already has, and cargo for the
narrowing.

- **Two values.** A *package*, as the file says it: identity, flags, and
  components by kind and name, in the order of the file, each a list of
  guarded blocks. A block
  holds the fields of the component's kind (a library's modules and
  visibility, an executable's `main-is`, a test suite's or benchmark's
  `type` and `main-is`) and the *build fields* every component has; a
  common stanza and a `.buildinfo` hold build fields only. The fields of
  a kind are in the blocks, not beside them, because files put them
  under conditionals: of the 19,663 latest revisions in the index
  (2026-11-09), a scan by indentation finds 278 that do,
  `exposed-modules` in 264 of them, `base`, `transformers` and `Win32`
  among them. And a *configured component*:
  the blocks whose conditions hold for one flag assignment, platform
  and compiler, joined in cabal's order: a stanza's own fields, those of
  the common stanzas it imports before them, then its conditionals,
  each the same way. Blocks join as cabal joins them, field by field:
  most lists append, some (`build-depends`, the lists of modules other
  than a library's, sources, headers, frameworks and extensions, the
  directories) drop what they already hold (a dependency compared in
  cabal's form of its range, where `foo`, `foo -any` and `foo >= 0` are
  one, and so are `== 1.4.*` and `>= 1.4 && < 1.5`), the later
  `default-language`, `main-is` and `type` win (but a `type` cabal does
  not know over one it knows), and a sublibrary is public if a block
  says so. The first is what resolution and the lock read (§5); the
  second is what the analysis of a configured unit reads (§8).
- **One name per component of a kind.** Two components of one kind
  with one name are an error, as `cabal check` makes them; no latest
  revision in the index has two with one name, of one kind or of two.
  Components of different kinds may share a name, since a target
  pattern can name the kind (§8).
- **Membership.** A field is in the model if and only if Lattice's code
  reads it. Resolution and the lock read the identity, the flags and the
  dependencies, and the lock the revision Hackage writes as `x-revision`
  (§5); the analysis of a configured unit reads the components' fields
  (§8); the registration record (§8) reads `license`, the descriptive
  fields and a library's `exposed`, and `PackageInfo_<pkg>.hs` the
  `synopsis`, `copyright` and `homepage`; the search path is where the
  programs are that `build-tools` names and no package builds (§8,
  *Planning queries*). A field that is not read is never parsed, and a
  field joins the model when a feature first needs it.

  | | in the model | not in the model |
  |---|---|---|
  | package | `name`, `version`, `cabal-version`, `build-type`, `setup-depends`, flags (name, default, manual), `data-files`, `data-dir`, `x-revision`, `license`, the descriptive fields (`synopsis`, `description`, `author`, `maintainer`, `copyright`, `stability`, `homepage`, `package-url`, `category`) | `bug-reports`, `tested-with`, `source-repository`, `extra-source-files`, `extra-doc-files`, `license-file`, `license-files`, any other `x-` field |
  | component | kind, name, a library's visibility and `exposed`, `exposed-modules`, `reexported-modules`, `signatures`, `main-is`, a test suite's or benchmark's `type` | `foreign-library` (§15), an executable's `scope` |
  | build fields | `buildable`; `build-depends`, `build-tool-depends`, `build-tools`, `pkgconfig-depends`, `mixins`; `other-modules`, `autogen-modules`, `virtual-modules`, `hs-source-dirs`; `default-language`, `default-extensions`; `ghc-options` and its profiling and shared variants; `cpp-options`, `cc-options`, `cxx-options`, `asm-options`, `cmm-options`, `ld-options`, `hsc2hs-options`; `c-sources`, `cxx-sources`, `asm-sources`, `cmm-sources`; `include-dirs`, `includes`, `install-includes`, `autogen-includes`; `extra-libraries`, `extra-lib-dirs` and their static variants, `extra-ghci-libraries`, `extra-bundled-libraries`, the library flavours; `frameworks`, `extra-framework-dirs` | `other-extensions` and `other-languages`, which cabal checks and never passes to the compiler; the options of other compilers; `js-sources`, `jspp-options`; `x-` fields |

  A Configure package's `.buildinfo` (§3) is build fields for the main
  library and for executables by name, read by the same table.
- **Conditions are a guarded list.** Each block of build fields carries
  the conjunction of the conditions on its path in the file, an `else`
  as a negation and an `elif` as an `else` holding an `if`. Configuring a
  component is a filter and a concatenation, and gives what cabal's walk
  of the conditional tree gives, since both take the blocks in file
  order. A condition is cabal's: `os()`, `arch()`, `impl()`, `flag()`,
  literals, and their negation, conjunction and disjunction. Operating
  systems and architectures keep cabal's aliases; a compiler is a name
  and a version range, and only `ghc` can hold.
- **Normalised where it is read.** What depends on `cabal-version` is
  settled by the parser, so no reader interprets a field by it, but for
  the SPDX license list a `license` expression is read against: common
  stanzas are expanded into the components that import them; files
  older than 1.2, without sections, are given them; a `build-tools`
  entry that names one of the package's executables, or one of the few
  tools known to be the executable of a package of that name, becomes
  `build-tool-depends`, and any other is a program on the search path;
  `extensions` joins `default-extensions`, and `hs-source-dir` is
  `hs-source-dirs`; a field newer than the file's `cabal-version` is
  ignored, as cabal ignores it; a descriptive field's lines are joined
  as cabal joins them (from 3.0 each keeps its indentation beyond the
  least, before it each is trimmed and a line of `.` is an empty one);
  a `license` is an SPDX expression from 2.2 and one of cabal's own
  names before; a dependency on the package's own sublibrary by package
  name is rewritten; a test suite's
  or benchmark's `type` is inferred where the specification allows
  leaving it out (from `main-is` from 3.8, from a test suite's
  `test-module`), and its `main-is` is dropped where the type is not
  `exitcode-stdio-1.0`, as cabal drops it.
  `cabal-version` stays in the model as data, for Setup mode (§3) and
  for that license list.
- **Values.** Package, component, flag and module names are distinct
  types over short byte strings; an option is text, not a `String`. A
  descriptive field is the UTF-8 of its text: the file is text (§14),
  so no byte of it is repaired. A `license` is kept as written
  and read where the registration record is made, as cabal reads it. A
  version range is kept as written (`^>=` is not expanded), because
  `allow-newer:` and `allow-older:` (§4) relax by the form of the bound.
  A language and an extension are names, which Lattice turns into `-X`
  flags: there is no table of known extensions to fall behind the
  compiler's, and a name GHC does not know is GHC's error.
- **Paths.** A path to a source of the package is below the package,
  never absolute and never climbing out of it (`hs-source-dirs`, the
  source lists, `data-dir`, and `data-files` below `data-dir`); it is a
  rooted path (§8) whose root is the package. Anything else is an error
  that names the field. `main-is` is below one of the component's source
  directories and may climb out of that directory but not out of the
  package, which is checked where the component is configured and the
  two are joined. A path reads the same on every platform: `/` and `\`
  both separate, and `..` takes away the segment before it, so
  `src/../src` is `src` and only a `..` with nothing before it climbs.
  `includes` and `install-includes` are header names, looked up along
  the include directories. The three fields that are
  search directories for the C compiler and the linker (`include-dirs`,
  `extra-lib-dirs` with its static variant, `extra-framework-dirs`) hold
  either a directory of the package or a system directory, an absolute
  path. A system directory is not an input Lattice tracks: it reaches
  outside the store as `extra-libraries` and `pkgconfig-depends` do.
- **No positions.** The model can be compared, hashed and stored. A
  diagnostic that points into the file, and `latti add` (§13), go back to
  the field tree of `latti-parsing`.
- **Unknown fields.** A field outside the model is skipped. In a
  workspace package, a field name that is no cabal field at all
  (`build-depend:`) is warned about, which takes the list of cabal's
  field names and none of their grammars.
- **The solver's boundary.** The solver, `pubgrub-cabal`, and the derived
  index that stores its form (§7) take `Cabal-syntax`'s names, versions,
  ranges and dependencies. The model is converted to them where the
  solver is called, and nothing else in Lattice names them. The
  conversion gives `pubgrub-cabal`'s form of a release, which is what
  the solver reads of it, and gives what that form of `Cabal-syntax`'s
  reading gives, compared by what the solver reads rather than by
  shape. A range is the one cabal reads from the text the model kept
  (`^>=` stays itself; `-any` and `.*` become the bounds cabal keeps), a
  condition is cabal's, with operating systems and architectures
  classified as cabal's parser classifies them. A component's tree is
  not the file's: its unconditional blocks are the root and every other
  block a branch under its guard. Every component but the main library
  is under the condition that it is buildable, as `Cabal-syntax`'s
  `addBuildableCondition` puts it; the main library's buildability
  stays on its nodes, where the solver reads it as a reason the release
  cannot be used. A build tool of the package's own is dropped, and a
  foreign library, which the model leaves out (§15), contributes
  nothing. A `pkg-config` range of a file older than `cabal-version:
  3.0` keeps its operators, where cabal keeps its intervals: the
  conversion reads nothing by `cabal-version`, and `pkg-config` answers
  the two alike for every installed version of numbers and dots. A
  solver domain over Lattice's own types, in place of `pubgrub-cabal`,
  removes the conversion. Whether the derived index stores the model is
  undecided (TASK-104).

**Evidence.** Over the latest version of every package in the Hackage
index (local copy dated 2026-11-09), 19,663 packages:

| | packages |
|---|---|
| an absolute path in any path field | 77 |
| of those, in `include-dirs`, `extra-lib-dirs` or `extra-framework-dirs` | 77 |
| a path that climbs out of the package | 0 |
| a path with `$` or `~` | 0 |

The 77 point the C compiler and the linker at a system library, mostly
on macOS and behind a flag: `HsOpenSSL` and `text-icu` at Homebrew's
directories, `hmatrix` at OpenBLAS, `vulkan` at `/usr/local/lib`. 17 of
them had an upload or a revision in 2022 or later, and 7 declare
`cabal-version: 3.0` or later.

Over every revision in the same index, 3 climb out of the package, all
old versions, and the model refuses them: `HsJudy` 0.1 (`include-dirs:
../judy/…`), `crypto-cipher-types` 0.0.1 (`hs-source-dirs: ../tests`)
and `haskell-tools-refactor` 0.2.0.0 (`hs-source-dirs: ../../test`).

A `main-is` climbs out of its source directory in 287 revisions of 16
packages, the latest version of 8 among them: `wai-app-static` 3.1.9.1
has `hs-source-dirs: test` and `main-is: ../tests.hs`. Joined with the
source directories, all but 5 are below the package; those 5, `hledger`
0.24 to 0.25.1, name a benchmark at `../tools/simplebench.hs` from the
package's own directory.

Converted at the solver's boundary, every revision of the same index
that both read gives the solver what `pubgrub-cabal` reduces from
`Cabal-syntax`'s reading, but 4 that cabal patches before reading: the
same dependencies, build tools and reasons the library cannot be built,
under guards that hold for the same flags, on the four platforms and
compilers, with each flag at its default, each automatic flag searched
and every flag searched, with and without the test suites and the
benchmarks, and the same flags and `setup-depends`. The 72 revisions
with a foreign library, of 10 packages, give the same without it.

- *Rejected:* `Cabal-syntax`'s table of patches for published files it
  could not otherwise read (a field name without its dash, a `\DEL`
  character, an operator glued to the next, an author in Latin-1),
  applied by checksum. It covers 57 old revisions of the index: the
  model refuses 27, `nat` 0.1 among them for not being UTF-8 (§14), and
  reads the others as they were written, which for 17 is not what cabal
  reads
  once it has patched them. It needs an MD5 and the patches carried for
  good.
- *Rejected:* `Cabal-syntax`'s types as the model. They are what the
  inherited code reads, so nothing would need converting; but every
  field is then parsed for every reader, text is `String`, the known
  extensions are a table inside a library released with cabal, and
  Lattice's readers would be written against a type whose shape another
  project decides.
- *Rejected:* a model with every field of `GenericPackageDescription`.
  It is the same work as `Cabal-syntax` (83 value parsers, 97 fields)
  for fields nothing reads.
- *Rejected:* cabal's conditional tree in the model. It keeps the file's
  nesting, which no reader needs: resolution and configuring both ask
  which blocks hold.
- *Rejected:* a condition on each field, as Buck2's `select()` is. A
  `.cabal` file guards blocks, and splitting them multiplies the
  conditions without a reader that wants them apart.
- *Rejected:* reading `license` into the model. An SPDX expression is
  read against the license list of the file's `cabal-version`, hundreds
  of identifiers in each list, which only the registration record
  needs; the model keeps the text and which of the two syntaxes it is.
- *Rejected:* refusing absolute search directories. `pkgconfig-depends`
  is the better way to find a system library, and several of the 77
  offer it behind a flag, but the choice is the package's, and the cost
  is `HsOpenSSL` and `text-icu` on macOS.
- *Rejected:* the file's conditional tree rebuilt at the solver's
  boundary, to give the solver `toStored`'s form shape for shape. The
  solver reads guarded dependencies, not trees, and the model does not
  keep the nesting (above).
- *Rejected:* cabal's intervals for the `pkg-config` range of a file
  older than `cabal-version: 3.0`, in the conversion. It would be the
  one reader that reads a field by `cabal-version`, for a range that
  `pkg-config` answers alike either way, for every installed version of
  numbers and dots.

## 3. Build types

| build-type | how Lattice builds it |
|---|---|
| `Simple` (or omitted) | natively: Lattice drives the compiler itself (§10) |
| `Configure` | natively, plus one *configure action*: Lattice runs the package's `configure` script and merges the `.buildinfo` it writes into the main library's and executables' build info |
| `Hooks` | natively, the package's hooks run through `latti-hooks` (undecided, below); **Setup mode** without `latti-hooks` |
| `Custom` | **Setup mode**: compile the package's `Setup.hs` against the Cabal library, then drive it through the `Setup` command-line interface (configure, build, copy, register), one component at a time where the Setup's Cabal allows it (the Setup contract, below) |
| `Make` | not supported (§15) |

**Evidence.** Over the latest version of every package in the Hackage index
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
and cabal-install too always compiles a Setup for it.

### Simple

Lattice drives the compiler itself, with a static target
graph and no configure step (§8, §10). A dependency compiles per
component. Many Simple-equivalent packages ship a `Setup.hs`; Lattice
ignores it, as cabal-install's in-library path does.

A workspace package compiles per module, but for the two kinds of
component §10 names (§8, §10).

### Configure: a Simple package plus one action

Lattice compiles nothing for a Configure package's build
type. The configure action runs `sh configure` in the build directory with
the toolchain's C compiler and its flags as `CC`, `CFLAGS`, `CXX` and
`CXXFLAGS`, `--host` when cross-compiling, the flag assignment as
`CABAL_FLAG_*` variables, the include and library directories of the
dependency closure taken from the providers (§8), and `extra-prog-path` on
`PATH`. Its output is `<package>.buildinfo`, read into build fields of
the package model (§2) and merged into the main
library and the executables only, as Cabal's merge does; test suites and
benchmarks are unaffected. The action runs once per package, not once per
component, and needs `sh` on the search path, on Windows too (§14).

The provider of a Configure unit carries the `.buildinfo` artifact (§8):
what the script adds to `extra-libraries` and `ld-options` reaches the
registration record through it, and the dependents through the record. It
is cargo's `build.rs` for a `-sys` crate and a Buck2 genrule feeding a
library.

Configure needs no `setup-depends`, and the `.buildinfo` format is stable;
what varies across Cabal versions is the argument list passed to
`configure`, and autoconf scripts warn about unrecognised `--with-*`
options rather than fail. Many Configure packages ship a `Setup.hs`
(`defaultMainWithHooks autoconfUserHooks`) for old tools; Lattice ignores
it. The one guard is the general one: a `cabal-version` newer than
Lattice's parser is an error for any package.

*Rejected: Setup mode for Configure*, because cabal-install runs Configure
packages in-library itself and compiles a Setup only for Custom; the
action is about 150 lines and needs nothing from `Cabal`; and `process`, a
Configure package `Cabal` depends on, would need a Setup executable, which
puts a Setup-mode package inside Cabal's own closure.

### Custom: Setup mode under the Setup contract

The author's `Setup.hs`, compiled against the declared `setup-depends`, is
run as a separate process through the Setup command line. Each component
is one unit and one opaque action when the Setup's Cabal is 2.0 or newer,
and the whole package is one unit otherwise.

**The Setup contract.** On paper, `build-type: Custom` makes `Setup.hs` an
arbitrary program, and a build tool may rely on nothing beyond the `Setup`
command-line interface. The contract in use is narrower, and has been for
a long time. With few exceptions, if any, a Custom `Setup.hs` on Hackage
is Cabal's `defaultMain` or `defaultMainWithHooks` with a `UserHooks`
value, and cabal-install itself depends on that: `cabal list-bin`, for
one, reports where Setup's *build* put an executable, which no interface
promises (only the location after `copy` is promised). Likewise, the Cabal
manual reserves per-component builds for Simple and Hooks, yet
cabal-install builds Configure packages per component, and haskell.nix has
built Custom packages per component for years, `cardano-node` among them,
without trouble. Lattice takes the practice as the contract. It aims to
add what it can on top of the packages that exist, and spends no effort on
the Cabal/cabal-install separation where that separation holds only on
paper. Concretely:

- Lattice assumes `Setup.hs` is Cabal's main and accepts
  the command line of the Cabal in its setup closure: `--cid`,
  `--dependency`, `--exact-configuration`, `--package-db`, `--builddir`,
  component targets. A Setup that is not Cabal's is not supported (§15).
  cabal-install does not support one in practice either, so nothing in use
  is lost.
- Lattice passes the component id and the dependency
  unit ids into `Setup configure`, so unit identity and store keys remain
  Lattice's.
- Cabal itself is an ordinary dependency, built from
  source and recorded in the lock in the Setup's namespace (§5, §7).
  Lattice defaults to the version shipped with the GHC in use and honours
  `setup-depends`.
- **The install location is the contract; the build directory is not.**
  Lattice reads a Setup-mode unit's outputs only from what `copy` and
  `register` produce in the directories Lattice passed in. It never looks
  inside Setup's build directory, so it never has to guess as `list-bin`
  does. A Setup-mode unit's test suite or benchmark, which `copy` never
  installs, is run from its Setup's `build/<name>/<name>`.
- **Per component.** When the Cabal in the setup closure is 2.0
  or newer, the first with component targets and `--cid`, each component
  of a Custom package is a unit of its own, configured, built, copied and
  registered by its own Setup invocations. The actions stay opaque, but
  there is one per component rather than one per package, so store keys
  (§9), providers (§8) and target patterns (§13) see components, as they
  do for every other build type, and a Custom package's test suite is an
  action of its own. With an older Cabal the whole package is one unit.
  Since `custom-setup` is required (below), the version is in the lock and
  the choice is deterministic. Whether hooks that reach across components
  at configure time work unchanged (`cabal-doctest` writes a module for
  the test suite from the library's configuration) is undecided
  (TASK-36); the fallback for such a package is per-package Setup mode.
- Setup mode is intended for packages built into the store. A
  workspace package may use it, with a warning naming the package and the
  build type, because it loses per-module builds, the worker and the watch
  loop.

### `custom-setup` is required

A Custom or Hooks package without a `custom-setup`
stanza carrying `setup-depends` is rejected, with an error naming the
package and the fix. Lattice synthesises no setup dependencies: no
implicit `Cabal`, no legacy list of boot packages for pre-1.24 Setup
scripts, no Cabal version constraints beyond the package's own bounds.
The setup closure is therefore explicit in the `.cabal` file and in the
lock, and the planner knows two ways to build a package, in-library or
through the Setup its stanza describes. A package whose `cabal-version` is
newer than Lattice knows is an error for the same reason, not an external
Setup against a newer Cabal as cabal-install attempts: Lattice's parser is
fixed, so it could not have read the file reliably.

Cabal's manual requires the stanza for Custom and Hooks, and `cabal check`
has warned about its absence since `cabal-version: 1.24` (2016).
Evidence (local index of 2026-06-25, latest version of each package): of
634 Custom packages, 282 lack the stanza; all 282 declare a
`cabal-version` below 1.24, before the stanza existed; 272 were last
uploaded in 2017 or earlier; one has been uploaded since 2021
(`hruby-0.5.1.0`, 2023, `cabal-version: 1.10`). Nothing live is lost.

One generated dependency is different in kind and stays: the `Cabal` a
Hooks package's generated `Setup.hs` imports (Hooks, below).

### No minimum `cabal-version`

Lattice builds a package whatever `cabal-version` it
declares, back to the oldest the parser reads; only one newer than Lattice
knows is an error. Evidence (local index of 2026-10-12, latest version of
each package): 14,804 of 19,527 packages (76%) declare a `cabal-version`
below 2.0, 4,233 of them uploaded since 2021, and so do 64 of the 96
packages in `latti`'s own lock (`QuickCheck`, `async`, `network`,
`optparse-applicative`, `hackage-security`, `zlib`, …): `cabal-version:
>=1.10` dates the file's template, not the code.

*Rejected:* refusing everything below 2.0; refusing only Custom packages
below 2.0, which would guarantee per-component Setup mode but cut 449 of
634 Custom packages, among them `xml-conduit`, `ghc-paths`, `entropy`,
`swagger2` and `openapi3`; a minimum for workspace packages only, in the
manner of cargo's editions. Either cut would save little: every old-syntax
file is parsed anyway, so what would go is the planner's whole-package
fallback below `cabal-version: 1.8` and Setup mode's per-package fallback.

### Hooks

**Setup mode for Hooks packages.** Without `latti-hooks`,
Lattice generates a one-line `Setup.hs` calling `defaultMainWithSetupHooks
setupHooks`, compiles it with `SetupHooks.hs` against the declared
`setup-depends` plus the closure's `Cabal`, and runs it exactly like a
Custom Setup, so the whole build is an external process.

The closure's `Cabal` is the one generated setup dependency Lattice adds:
a Hooks package has no `Setup.hs`, the driver generates one, and that
generated code imports `Distribution.Simple` from `Cabal`. The package's
`setup-depends` names `Cabal-hooks`, which brings `Cabal` into the closure
only transitively. So the driver takes the `Cabal` unit already in the
setup closure and adds it to the Setup compile's package flags. That is a
dependency of code Lattice wrote, not a guess about the author's; no
`Cabal` in the closure means `Cabal-hooks` is missing from
`setup-depends`, and the error says so.

**`latti-hooks`** is undecided (TASK-41); what follows is the sketch.
The Hooks protocol as Cabal 3.17 defines it: the
build tool compiles a hooks executable from the package's `SetupHooks.hs`
against `Cabal-hooks` (which links `Cabal`), and runs it once per hook
call with two pipes and a hook name, exchanging `Data.Binary` encodings of
Cabal's own records (`LocalBuildInfo`, `ConfigFlags`, `Component`,
`TargetInfo`), with no schema and a handshake that compares MD5 structure
hashes of those records. cabal-install speaks it in-library when the
hashes match its own Cabal and falls back to a Setup executable otherwise.
A build tool that does not link the same Cabal cannot speak it at all.
Lattice therefore owns the wire:

- `latti-hooks-protocol`: Lattice's wire types for the hooks it calls
  (version; pre- and post-configure package; pre-configure component; a
  component's pre-build rules, run to completion; post-build component;
  install component), a hand-written JSON codec and an explicit protocol
  version. Cabal's two other hooks, run rule dependencies and run rule,
  are calls its own executor makes inside the shim (below), not Lattice's.
  Depends on boot libraries only. It is the only hooks package `latti`
  links, and the protocol is public.
- `latti-hooks`: the shim. Depends on the protocol package, `Cabal` and
  `Cabal-hooks`, and exports a `hooksMain` taking the package's
  `SetupHooks` value, so the generated main is the one line cabal-install
  writes, with our module in place of Cabal's. Built in the store once per
  Cabal version, against the Cabal the package's `SetupHooks.hs` is
  compiled with, and added to the Setup compile as the closure's `Cabal` is
  (above), never as an entry in the package's `setup-depends`. It
  constructs Cabal's records from the unit, its flags, directories and
  programs and its dependencies' providers (§8) and translates the
  answers back. Cabal's
  records never leave this process; when Cabal changes them, only the
  shim changes.
- Transport: one process per node that calls hooks, requests and
  responses with ids over stdin and stdout; not one process per call, and
  no inherited descriptors (§14).
- Rules stay inside the shim. A rule's command is a static-pointer key
  plus the argument bytes, valid only for the executable that produced
  them, and which rules a component has is known only by running that
  executable, so no rule is a node of Lattice's. The shim runs a
  component's rules to completion with Cabal's own executor, inside one
  node of the component (§8).
- Configure, build, copy and register are not in the protocol; they are
  Lattice's. A Hooks package is a Simple package plus callbacks, and only
  the component diff and the pre-build rules change what is built. Both
  may name modules, so a Hooks unit's component compiles as a
  dependency's does, one `ghc --make` per way, on a workspace package
  too (§10). With `latti-hooks`, "runs as an external process" is true of
  the hooks, not of the build.

No hook is called during analysis: the hooks executable is built and
called by actions (§8, "No program runs before the graph exists").
Undecided with the protocol: where the shim comes from and how it is
locked, and which node calls which hook (TASK-41).

## 4. Project model

### The project

A project is a set of packages of three kinds: **path** (a directory or
`.cabal` file), **remote** (git, URL, tarball) and **by name only**
(resolved from a package source). A solver fills in everything else from
the project's package sources (§5). Configuration is therefore not purely
constraint-based.

- Path and by-name packages.
- Remote packages: git and tarball URLs.
- A project need not contain a package. A project file
  listing only named packages is valid, and `latti run ghci` inside it
  sees those packages.
- No project file and a single `.cabal` file in the
  directory means a one-package project.

### The project file

**The project file is `cabal.project`, taken as a starting
point only.** Lattice does not try to respect cabal-install's intent for
the file. It reads the fields below with the semantics given here and
nothing else. Every field is top-level; a section of any kind is an error.
A native format may replace it later (§15, deferred).

A field not read is an error naming the field, not a
warning. Until the field set stabilises, failing loudly is safer than a
silently different build, and §1's rule covers it.

The fields:

- **`packages:`** lists the workspace packages, which are built and are
  the top-level targets. Each entry is a path or a URL; the scheme says
  where the package comes from. Entries are separated by whitespace or
  commas; a quoted entry and an unknown scheme are errors. This one field
  replaces cabal's `packages`, `extra-packages` and
  `source-repository-package`. The entry syntax is borrowed from uv and
  pip:
  - A path to a directory holding a `.cabal` file, or to
    the `.cabal` file itself.
  - `hackage:NAME`, a package by name from the index
    (replaces `extra-packages`), and `hackage:NAME@VERSION` to pin it to
    a version.
  - `git+https://HOST/REPO@REF#subdirectory=PATH`, with
    `@REF` optional (default branch) and the fragment optional (repository
    root); replaces `source-repository-package`.
  - `https://…/NAME-VERSION.tar.gz`, a source tarball.
  - Globs in paths, as cabal allows: undecided (TASK-100).
- **`with-compiler:`** selects the toolchain (§10), given
  once; `-w` on the command line overrides it.
- **`constraints:`, `allow-newer:` and `allow-older:`**, with
  cabal-install's syntax and meaning: `constraints:` adds version and flag
  constraints to the solve (§5), `allow-newer:` drops the upper bounds it
  names and `allow-older:` the lower ones (`all`, `none`, `DEP`,
  `PKG:DEP`, `*:DEP`, `PKG:^DEP`).
- **`dependencies:`** (experimental). The project is treated as a
  virtual package and this field lists its direct dependencies, with the
  same entry syntax as `packages:`. Each entry is resolved, locked, built
  and placed in the project environment that `latti run` exposes, so
  `latti run ghci` in a project with no packages sees them. Entries are
  project-level, so they sit above snapshots and the index in the source
  order (§5) and **shadow** same-named packages: a fork of `text` listed
  here replaces the ecosystem's `text` for the whole project. This covers
  cargo's `[patch]` and uv's project dependencies with one field. Entries
  are dependencies, not targets: their libraries and executables are built
  into the environment like any dependency's, their test suites and
  benchmarks are never built (§6), and they do not match target patterns.
  Cabal's `optional-packages` field is not read. The shadowing holds in
  every namespace (§5).
- **`platforms:`** declares the platforms the project is locked for
  (§5), given once. An entry is `ARCH-OS`, each part the one name Cabal
  prints for it and the lock's header writes: `x86_64-linux`,
  `aarch64-osx`, `x86_64-windows`. Entries are separated by whitespace
  or commas. The field states the whole set: it may be narrower than
  the default (§5) or name a platform outside it. An empty value, a
  repeated entry and a part that is not Cabal's name for an
  architecture or an operating system are errors; for an alias
  (`arm64`, `darwin`, `macos`) the error names the spelling
  (`aarch64`, `osx`).
- Snapshots are sets of packages, not dependencies, so they do not
  belong in `dependencies:`. Naming a snapshot as a package source needs
  its own field, which is undecided (TASK-25).

*Rejected:* reading `import`, `repository` stanzas, `tests`, `benchmarks`,
per-package `flags` and `ghc-options`, `cabal.project.freeze` and
`cabal.project.local`, and the special reading of a Stackage
`cabal.config` import. Any of these may return as the field set grows,
with semantics decided then.

*Rejected for `platforms:`:*

- *Conditions or markers (`os(linux) && arch(x86_64)`), wildcards, or
  an operating system alone,* as uv's `environments` takes markers. A
  platform has two parts, so a list of pairs says all that they could,
  in the spelling the lock's header has.
- *Negation (`!windows`):* the set would be relative to the default,
  and move when the default does.
- *Aliases (`darwin`, `arm64`):* a platform then has several spellings
  in project files and one in the lock. Refusing them can be relaxed.
- *Any name taken as a platform,* as Cabal's parser takes a name it
  does not know for an operating system or an architecture of its own:
  a misspelt entry would declare a platform no machine is.
- *The names `environments:`, uv's, and `targets:`:* an environment is
  a view over the store, and a target is a component (Vocabulary).

## 5. Dependency resolution and the lock file

### Package sources

Packages come from an ordered list of *package sources*: the
project's `packages:` entries, then its `dependencies:` entries in order
(§4), then any snapshots, then the Hackage index. A name resolves to
candidates from the first source that has it, so a package listed in
`packages:` or `dependencies:` **shadows** a snapshot package of the same
name, and a snapshot package
shadows the index. This is stack's model, cargo's `[patch]` and uv's
first-match index strategy.

The order is one for the project, not one per solve, so a source
shadows in every namespace (The solver, below): a fork of `text` listed
in `dependencies:` replaces `text` for a Setup and for a build tool
too. cabal-install's project packages and cargo's `[patch]` replace a
package for the whole graph in the same way. *Rejected: shadowing in
the main plan only.* A Setup or a build tool would then build against
the package the project replaced, and a plan could hold two different
packages of one name and version, the fork and the index's, which a
unit id tells apart and a person reading the lock does not.

- **A Stackage snapshot is a source of packages, not a source of
  constraints.** Replacing a package makes sense (a fork of `text` over the
  snapshot's `text`); replacing a constraint does not, since constraints
  intersect, and a snapshot-as-constraints model turns every override into
  an unsatisfiable conflict. A snapshot in its native form also carries
  flags, hidden packages and Hackage revision pins, which a `cabal.config`
  constraint list loses.
- With only a snapshot and no index as source, resolution is trivial and
  the solver is a check (stack's behaviour). With the index below the
  snapshot, the snapshot's version is tried first and the solver may reach
  into the index when constraints force it: "snapshot as preference",
  obtained from source ordering rather than a separate mode.

**The Hackage index.** Hackage support means the incremental
`01-index.tar` fetch, metadata revisions, tarball hash verification, and
`index-state` for reproducibility.

**The index is verified with hackage-security.** `latti
update` fetches the index through the TUF client, which checks the
repository's metadata against the hackage.haskell.org root keys
cabal-install ships, three signatures of six, and a tarball fetched from
the repository is checked against the length and hash the verified index
gives. The hashes a lock copies from the index (`latti.lock`, below) are
therefore verified ones.

**Preferred and deprecated versions.** Lattice honours the index's
`preferred-versions` files. Hackage publishes one version range per
package there, which holds both what a maintainer prefers and what they
deprecated: a deprecated version is a hole in the range (`open-browser
<0.4.0.0 || >0.4.0.0 && <0.5.0.0 || >0.5.0.0`), and nothing tells the two
apart. Below, a version outside its package's range is *deprecated*.

- **A deprecated version is a last resort.** Where the solver chooses
  among a package's source releases, it takes the newest inside the
  range that the constraints admit, and a deprecated one only when they
  admit none inside it: a constraint or a dependency's bounds ask for
  it, or every other version has been ruled out. This is a preference of
  the provider, as a namespace's is (The solver, below): the provider's
  choice of value, never an incompatibility, so it cannot make a solve
  fail. It is cabal-install's rule. It orders one package's releases and
  does not minimise the deprecated versions of a plan: an earlier choice
  can leave only a deprecated version of a later package.
- **What comes before it is unchanged.** A held package takes its locked
  version (`latti.lock`, below), a setup or tool namespace prefers what
  the main plan chose, and an installed package is preferred over a
  source build (The solver, below).
- **The range is read at the solve's index state**, as the releases are,
  so a resolution is the same wherever it is made.
- **A lock keeps what it pins.** A version deprecated after it was locked
  stays locked, and the lock still fits: a build does not change because
  Hackage did. cargo keeps a yanked version that is in `Cargo.lock`.
- **A deprecated version in use is always reported.** A solve that
  chooses one warns, naming the package, the version and the range. And
  every command that plans from a lock warns of each entry from the
  index whose version is deprecated, each time it runs, since the people
  who build from a lock are not only the one who wrote it. For a lock
  the range is the one the local index holds at its newest entry, not at
  the lock's index state: a deprecation is published after the release
  it concerns, and usually after the lock was written, so the lock's own
  state would never show it. The lookup that finds a locked version
  (below) carries the range, so the warning reads no more of the index
  than planning does. It stays a warning under `--locked`, and changes
  no exit status. Each warning says how to move the package: the command
  that moves a locked version, `latti upgrade PKG` (§13; undecided,
  TASK-126), which solves again for that package in the order above, and
  whose error says what asks for the version when nothing else fits; or
  a `constraints:` entry that rules the version out, which the lock then
  does not fit (`latti.lock`, below).

*Rejected: ignoring them*, because deprecating a version is how a
maintainer on Hackage says it should not be used, and a resolver that
picks it like any other undoes that for every user of the package.

*Rejected: excluding deprecated versions unless a constraint names one*,
cargo's and uv's rule for a yanked release. They have a mark on each
release; Hackage's index has a range, so the rule would also shut out a
version a maintainer merely does not prefer, "a constraint names one"
has no meaning for a range that admits several, and projects that
cabal-install resolves would fail to lock.

*Rejected: a warning only when the lock is written.* A version is
usually deprecated after that.

### The solver

Lattice has its own solver, **PubGrub**, extended for
automatic flags and conditional dependencies; uv's implementation over
multiple indexes is the closest reference. Automatic flags are decision
variables: a flag is a pseudo-package with two versions whose dependencies
are the branch's dependencies. PubGrub's incompatibility explanations
become the text of resolution errors, and of `latti why`, which is
undecided (§13; TASK-33).

**One solve per namespace, linked by preference.** The solver
sees one namespace at a time: one version per name and one automatic flag
assignment, which is the lock's model within a namespace, and it answers
with a map from variable to value that becomes lock entries;
`Latti.LockedPlan` turns those into the plan, as it does for a lock.

- **The main plan** is one solve: the workspace packages as roots, their
  `build-depends` and the `constraints:` of the project.
- **Setup dependencies and build tools are not solver goals of the main
  plan.** Each distinct `setup-depends` or `build-tool-depends` requirement
  set is its own namespace and its own solve, run only when the compiler's
  installed packages do not satisfy it. Its provider *prefers* the versions
  and flags the main plan chose, then installed instances, then the
  newest, a deprecated version last (above); a preference is the provider's choice of value, never an
  incompatibility, so it cannot make a solve fail, and a Setup or tool
  that genuinely needs another version gets it without touching the
  project's resolution. Every closure joins the lock as ordinary entries,
  and `--locked` stays offline and reproducible. Resolution errors and
  `latti why` are per namespace.
- A setup dependency therefore resolves to the package installed with the
  compiler when one satisfies it, unless another setup dependency's locked
  closure already brings a version of that name in.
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
  A joint solve would add coupling: a Setup wanting `Cabal >= 3.14` or a
  tool pinned to an old `text` would constrain or fail the project for no
  reason. cargo solves build-dependencies with the rest at one version per
  name and users meet exactly that friction; uv solves build dependencies
  apart and does not lock them at all, which is not reproducible. Lattice
  takes the separation and keeps the lock.
- **Installed packages.** The compiler's whole global package db is
  visible: the non-reinstallable packages are installed-only, every other
  installed package is preferred over a source build of a version that
  also fits, and an installed choice is not a lock entry. The lock records
  sources only, on the assumption that the compiler id in its header
  implies the global db's contents. That assumption fails for a global db
  with packages installed by hand; whether to lock installed choices is
  undecided (TASK-95).
- **A release the package model cannot use.** A revision the model
  refuses and a release with a component that cannot be configured (§2)
  are in the index like any other. What resolution does with one is
  undecided (TASK-108).

### Universal resolution

One resolution covers every declared platform. The design is chosen to
be cheap to revisit; what would reopen each part is in the table below.
The solver resolves for one platform at a time; universal resolution
passes the declared platforms to the same reduction, and the lock's
`platforms` header records them, which planning from the lock checks
against the project's.

- **One resolution covers every declared platform:** within a namespace,
  one version per package, one assignment of automatic flags, one compiler
  version. Platform conditionals (`os()`, `arch()`) resolve as the union
  of their dependencies; `impl()` is evaluated against the one compiler. A
  version that is not buildable on a declared platform is rejected like a
  version whose bounds do not fit, so a dependency on `unix` fails at lock
  time, naming the package and the platform, rather than at build time on
  a Windows machine. `latti lock` then writes nothing, and the error
  says that `platforms:` (§4) narrows the set. A component of a
  workspace package that is not buildable on a declared platform is
  not a target there, and asks nothing of the resolution for it.
- **No forking.** Where platforms ask for incompatible versions, resolution
  fails with an error naming the conditional. uv forks the resolution on
  disjoint environment markers; Hackage gives no reason to (evidence
  below).
- **Declared platforms.** A platform is an architecture and an operating
  system: what `arch()` and `os()` read, the target platform of a
  configured unit (§8). The compiler is not part of it, since the lock
  has one, and neither is anything a `.cabal` file cannot test (the C
  library, the version of the operating system). The declared platforms
  are the project file's `platforms:` (§4), or by default Linux, macOS
  and Windows on x86_64 and AArch64: `aarch64-linux`, `aarch64-osx`,
  `aarch64-windows`, `x86_64-linux`, `x86_64-osx`, `x86_64-windows`.
  The default does not depend on the machine, so a project file gives
  the same lock whoever writes it, and Windows (§14) is covered unless
  the project says otherwise. A project that reaches `unix`
  unconditionally does not lock with the default, and declares the
  platforms it supports. The lock's `platforms` header is the declared
  set, sorted by spelling, and a lock whose header is another set does
  not fit (`latti.lock`, below).
- **Only a declared platform is planned for.** On any other, every
  planning command fails before it solves, with or without a lock,
  naming the platform, the declared platforms and the `platforms:`
  field. No flag overrides it: the project file is where a platform is
  added.

*Rejected:*

- *The platform `latti` runs on as the default.* The committed lock
  then depends on who ran `latti lock`, which is cabal's freeze file: a
  lock written on macOS does not cover the Linux machine that checks it
  with `--locked`.
- *The operating system `latti` runs on, on both architectures, as the
  default:* the same defect between operating systems, which is where
  teams differ.
- *Dropping a platform that does not resolve, with a warning:* a new
  release of a dependency would take Windows out of a lock in silence.
- *Resolving for a platform that is not declared, without writing the
  lock:* a build that no lock describes.

**Evidence.** `platform-forks` (an executable in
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
  platforms once dependencies are followed; about 690 build on Linux but
  not on Windows, almost all through an unconditional dependency on
  `unix`.
- Per platform, index of 2026-11-09 (18,119 libraries at their latest
  version), once dependencies are followed: 17,800 build on
  `x86_64-linux`, 17,802 on `x86_64-osx` and 17,096 on
  `x86_64-windows`, where 754 reach `unix` with their default flags;
  AArch64 has 15 fewer under each operating system. 17,050 build on
  all six and 783 on some of them only. So what the default set costs
  is Windows, and AArch64 costs under Windows what it costs under
  Linux and macOS.
- Across GHC 9.4 to 9.12 on Linux: 8 forks at latest versions (33 over all
  versions, 10 packages). Three fork on `ghc` itself, which the compiler
  fixes; the rest (`changeset`, `darcs`, `gf`, `splint`,
  `verifiable-expressions`, `dataframe-hasktorch`) are real. One compiler
  per lock avoids them.
- Not modelled: system libraries (`pkgconfig-depends`, `extra-libraries`),
  so coverage problems are understated; transitive figures follow
  dependencies by name over latest versions.

| deferred | reopen when |
|---|---|
| forking | a real project fails to lock because platforms disagree |
| several compilers in one lock | a project wants one lock across GHC versions; until then CI jobs for other compilers resolve without `--locked`, as cargo users do for MSRV jobs |
| dependency edges in the lock | lock diffs prove hard to review without them |
| per-platform flag assignments | a package needs one (none does on Hackage) |

### `latti.lock`

`latti.lock` is generated automatically and is meant to
be committed. It is the committed subset of the resolved plan, not a
serialisation of the configured target graph: the configured graph also
holds the toolchain, target platform and profile (§8), which differ
between machines sharing one lock. The lock is the one thing resolution
keeps between runs, and an input of planning (§8).

- **What it records.** A header: lock format version, compiler version,
  declared platforms, index state (and the snapshot with its hash, once
  snapshots arrive). Then one entry per package id in the plan, workspace
  packages included: name, version, the package source it came from, the
  pin for that source, its automatic flag assignment, and the namespaces
  it belongs to. Pins: for Hackage, the revision number, the hash of that
  revision's `.cabal` file and the tarball hash (revisions are why a
  version alone does not identify a package); for git, the commit; for a
  tarball URL, its hash; none for a path.
- **Namespaces.** The lock records no edges; planning recovers each one by
  taking the locked version of the dependency's name that fits its range.
  With one solve per namespace, a tool or a Setup may get `text-2.0`
  while the main plan has `text-2.1`, and an edge whose range admits both
  cannot be recovered from versions alone. So an entry that is not only
  in the main plan says which namespaces it is in, and planning resolves
  each edge among the entries of the depender's namespace. A namespace is
  named by its requirement set: `setup:` followed by a package's
  `setup-depends`, or `tools:` followed by the `build-tool-depends` of a
  package's enabled components, after flags, sorted and printed
  canonically. Packages with the same set share the namespace, as they
  share the solve; a tool's own Setup and tools are namespaces by the
  same rule. An entry with no `for:` field is in the main plan only;
  otherwise `for:` lists every namespace the entry is in, `main` among
  them when it is. Most entries have no `for:`, since most setup and tool
  closures are the compiler's installed packages, which are not entries.
  The lock is keyed by package id, so two versions of one name across
  namespaces are representable.
- **What it leaves out:** dependency edges, environment markers, forks,
  configured units and unit ids, the toolchain installation fingerprint
  (§10), the build profile. Each is derivable from the lock plus the pinned
  `.cabal` files, or differs between machines that share a lock. Adding a
  field later costs a format version bump; removing one is harder, hence
  the minimal start.
- **Format.** The fields format, the syntax of `.cabal` and
  `cabal.project` files, read with `latti-parsing`: header fields, then one
  `package NAME` section per entry. Values use Cabal's spelling (versions,
  `+flag -flag`, `ghc-9.12.4`, `x86_64-linux`); hashes are `sha256:` and 64
  hex digits; the source is `hackage`, `path PATH`, `git URL` or `url
  URL`; local paths are relative to the project root with `/` on every
  platform. The output is canonical (packages sorted, fields in a fixed
  order), so regenerating a lock changes only the lines of packages that
  moved. The reader is strict and refuses any other `lock-version`
  outright.

**The lock is authoritative.** With a lock, Lattice does not
solve: the resolved plan is built from the lock alone. The edges are
recovered from the pinned `.cabal` files, configured with the locked
flags for the compiler and platform (§2), as the solver itself forms
them. The
solver runs only when there is no lock, or when the lock does not fit
(below). The plan built from the lock has the solver's unit ids, so a
build the solver planned is up to date when planned again from its lock:
both paths sort each package's dependency lists, since the solver's
order is an accident of its search and the configure arguments of a
`Setup` build follow it.

**With a lock, planning reads only what the lock pins.**
Each locked package version's entries in the index are found through a
lookup by name and version, which decodes that version's entries and no
other package's. The pinned revision must be the newest of them at the
lock's index state, and its `.cabal` file must have the pinned hash, so
an index that disagrees with a pin is refused (below). The index state
is checked against the newest entry of the local index alone. The whole
index is read only when the solver runs: with no lock, and around a lock
that does not fit (below). Planning from a lock then costs what the plan
holds, not what Hackage holds, which is what keeps planning cheap
(§8). cargo reads only the index files of the crates its lock names; uv
reads no index when its lock satisfies the project. The lookup is a
file beside the index cache: every version in the index with the tar
block and timestamp of each revision, sorted by version, and each
package's preferred range as of the newest entry, made from the
cache by `latti update` or by the first planning that finds it missing
or behind; without it, the whole index is read.

**A lock that does not fit the project is solved around**, as
cargo and uv do. Planning from the lock names each mismatch (a dependency
with no locked or installed package; a constraint of the project that a
locked package's version or flags do not meet, or that a package the
main plan takes installed does not meet; an automatic flag with no
value; another compiler; a `platforms` header that is not the declared
platforms), and the solver then
runs with every locked package *held*: allowed only its locked version,
from source, with its locked automatic flags. When it finds no plan, the
held packages in its conflict set are released and it runs again, until
it finds a plan or the conflict set holds no held package, in which case
no change to the lock would help and the solver's error stands. A
released package is tried at its locked version first all the same, because a
conflict set names the packages on the path to a conflict as well as
those in it. That ordering is the only preference a lock gives, and it
applies only to packages the solver has had to release. Workspace
packages are not held, since their `.cabal` files give their versions. New
packages come from the index at the lock's index state, and so does a
package that has left the workspace, at whatever version the solver picks:
its lock entry is a path and pinned nothing. Moving the index state is
`latti upgrade`'s job. `--locked` never solves around the lock, and fails
with the mismatches; it also fails if the lock would change, since
planning from a lock can only drop entries the project no longer reaches.
An index that disagrees with a pin (another revision, another `.cabal`
hash) is never solved around either, since then the lock or the index is
wrong.

**The lock's index state is any instant up to the newest
entry.** Planning reads the index as of the lock's `index-state`, which
need not be the timestamp of an entry: an instant between two entries
means the earlier one, and the lock keeps the value as written, as uv's
lock keeps the `exclude-newer` it was given. An instant past the newest
entry of the local index is refused, naming both and asking for `latti
update`: those entries are not on this machine yet, and planning at an
older state would build something other than the lock describes. Both
rules are cabal-install's for `index-state`. A state written by hand,
such as a project's upstream `index-state` carried into a lock
(`harness/`), then works unchanged.

**The tarball is checked against the lock.** Before a package
is unpacked, its tarball's SHA-256 must be the one the plan pins, which
with a lock is the lock's `tarball-hash`. A different tarball fails the
build and names both hashes.

*Rejected:*

- *Lock entries as preferences, as in cargo and uv:* a preference lets
  the solver move a locked package, so the lock pins nothing; and uv does
  not resolve at all when its lock satisfies the project.
- *A lock that does not fit is an error:* adding one dependency means
  deleting the lock and moving every package.
- *A list of constraints as a lock.* cabal's freeze file is re-solved under
  tighter bounds and records flags for the platform it was generated on.
- *Per-environment flag assignments beside a universal lock:* no package
  on Hackage needs one.
- *Forcing a tool or Setup solve to take the main plan's version whenever
  it fits:* it turns the preference into a constraint and brings back the
  coupling the separation avoids.
- *Leaving the cross-namespace edge ambiguity an error:* a tool needing an
  older `text` would hit it at once.
- *TOML for the lock.* cargo and uv use it because their manifests are
  TOML; ours are not, and the fields parser needs no new dependency.
- *A check comparing the lock's index state with the one planning lands
  on:* it refuses a lock whose state falls between entries.

### Fetching

**HTTP is in-process.** Lattice fetches the index, tarballs and
URL sources with one HTTP client in its own process, `http-client` with
`http-client-tls`, and runs no external program to do it. There is no
`http-transport` setting.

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
  first on `PATH` (the `wget` transport cannot do range requests, and the
  last fallback cannot do HTTPS); Windows is tier 1 (§14) and one client
  behaves the same everywhere; errors and progress (§13) need the status,
  the host, the certificate failure and the byte count, not an exit code
  and a headers file; and an in-process transport can be replaced by a
  fake one in tests.
- TLS is not the integrity boundary: the index is verified by
  hackage-security (above) and every pinned artifact by its hash in the
  lock, leaving TLS to protect the first fetch of an unpinned URL, a git
  or tarball source (§4).
- Cost, accepted: proxy authentication beyond Basic (NTLM, Kerberos,
  SPNEGO), which curl supports, is not supported (§15). Such users run a
  local forwarding proxy (`px`, `cntlm`). If that proves a real barrier,
  the answer is cargo's, linking libcurl, not cabal's.

### Commands

- `latti update` refreshes the index (§13).
- `latti upgrade` moves locked versions (§13); undecided (TASK-126).

## 6. Tests and benchmarks


- Test and benchmark dependencies of workspace packages are **always
  resolved and locked**. Never "when tests are enabled". A test suite with
  unsatisfiable bounds blocks locking the whole project, with an error
  naming the component and the bound. The escape hatch is `buildable:
  False` on that stanza.
- There is **no optional stanza concept**. Every component of every
  workspace package is a node of the target graph. `buildable: False`
  removes a node.
- `latti build` builds every target of the workspace packages, including
  test and benchmark executables, without running them. `latti test` builds
  and runs. Target patterns build less (§8).
- Dependencies' own test suites and benchmarks are never resolved or built.
- A test-only dependency may influence a shared dependency's flag choice.
  Accepted: there is one plan per project and it is deterministic. Within
  a namespace a package has one configuration; two configurations of one
  package arise only across namespaces (§5), never from cabal's
  per-package "enable tests and back off" search.

**Rationale.** Cabal's per-package "try to enable tests, back off silently"
yields plans that change with whether tests were requested and the notorious
"tests were not enabled by the solver" messages. Cargo locks
dev-dependencies unconditionally after learning this the hard way. uv
resolves and installs the dev group by default. Building tests on `latti
build` costs incremental time when a library interface changes, but
surfaces test compile errors when they are introduced, and editors
typecheck every component continuously anyway.

## 7. Where Cabal code is still involved

Lattice never links the `Cabal` library, and `Cabal-syntax` parses in
exactly one package. The places Cabal code is involved, and the rule that
confines each:

1. **`cabal-parsing-description` depends on `Cabal-syntax`**
   for the field grammars and the `GenericPackageDescription` type, and
   takes the value parsers over from it field by field. This is the only
   package that parses with it; do not spread the dependency.
   - **Why.** `Cabal-syntax` parses a field's value with Parsec, one
     `Char` at a time, through parsers polymorphic in the parsing monad,
     and builds `String`s. That costs 200 to 500 ns per byte of value
     whatever the field, and is most of the time of parsing a `.cabal`
     file; the field layer is under a tenth, and `FieldGrammar` itself
     about 4% of a stanza body (latest revision of every sixth
     package, index of 2026-11-09). There is no hot spot to fix upstream:
     the cost is the engine.
   - `build-depends`, the module lists, the extension
     lists and the option lists are parsed from the bytes, into
     `Cabal-syntax`'s types, 20 to 40 times faster than the Parsec
     parsers and 1.9 times faster end to end on the same sample. Each
     parser takes the syntax
     that means the same at the file's `cabal-version` and raises no
     warning, and leaves the rest to `Cabal-syntax`'s grammar, so the
     result is identical on every revision in the index.
   - The parser of the package model (§2), in `latti-package`:
     Lattice's own table of fields for each stanza, which makes the
     model from the field tree and parses the model's fields and no
     others, with value parsers of its own over the bytes of the
     file's text (§14), at under a
     third of the time of `cabal-parsing-description`'s full
     description. Every `.cabal` file Lattice plans with is read by it;
     what the derived index stores of a revision is undecided
     (TASK-104). No field left to
     `Cabal-syntax` holds many bytes: what remains of the time is its
     header grammar, each stanza's grammar walking all of its fields,
     and Parsec over many small values, so the gain is in the tables,
     not in more value parsers beside its grammar. `Cabal-syntax` is
     then the oracle and
     a dependency of the differential test alone: the test compares
     the model with the same projection of `Cabal-syntax`'s
     `GenericPackageDescription`, over every revision in the index.
     Where the two disagree, accepting more than cabal is never a
     problem; accepting less, or reading a value differently, is a bug,
     but for a path outside the package, which §2 refuses, and a file
     that is not UTF-8, which §14 refuses.
   - *Rejected:* fixing the cost upstream. Specialising `Cabal-syntax`'s
     parsers would help, but leaves the `Char` stream and the `String`
     results, and arrives with a `Cabal-syntax` release. *Rejected:* a
     new `FieldGrammar` interpretation on a faster parser. The grammar
     reaches its value parsers through the `Parsec` class, at Parsec's
     own monad, so the engine cannot be swapped from outside.
2. **The `Cabal` library is a dependency of Setup executables and of
   `latti-hooks`, and nothing else.** Lattice never links it; `latti`
   links `latti-hooks-protocol`, which does not depend on it (§3).
   - `Cabal` is built from source as a dependency of the
     Setup executable of a Custom or Hooks package, resolved in the
     Setup's namespace and recorded in the lock (§3, §5).
   - It is built into the store like any dependency (§9).
   - `latti-hooks` is built against it there once per Cabal version
     (§3); undecided with it (TASK-41).
3. **`latti-hackage` depends on `Cabal-syntax` for types
   only.** Its derived index stores `pubgrub-cabal`'s `StoredRelease`,
   which is made of `Cabal-syntax` types (names, versions, ranges,
   conditions), and its codec has to name them. It parses nothing: every
   `.cabal` it stores is parsed by `cabal-parsing-description`, through
   `latti`. They are the solver's types, which the package model is
   converted to at the solver's boundary (§2).

## 8. Target graph and build graph

Lattice adopts Buck2's distinction between a *target
graph*, always statically known, and a *build graph* of actions that
analysis of each target yields. The target graph says what units exist
and how they depend on each other; analysis of a configured unit yields
its provider and its actions; the actions, first-order data, are what the
executor (§11) runs and what the export (§13) prints.

### Target graph

Nodes are *configured units*: a component of a package with its flag
assignment, its Backpack instantiation, the toolchain, the target platform
and the options its build profile gives it (§12). Edges are
`build-depends`, `build-tool-depends` and `pkgconfig-depends` after
resolution. The graph is computed from `.cabal` files, the project file,
the lock and the toolchain description, with no compiler run. Conditional
trees (`os()`, `arch()`, `impl()`, flags) are resolved when the graph is
configured; they play the role Buck2 gives to configurations and
platforms. A target is a *configured* component: the same component under
two flag assignments is two nodes.

A unit's list of modules is static (`exposed-modules`, `other-modules`,
`hs-source-dirs`). Two exceptions, each confined to its unit: a test
suite's `code-generators` write modules and print their names, and a
Hooks unit's pre-configure component hook (§3) may add generated
modules. Neither adds a node: such a component compiles as one node per
way, which reads the names from a file (below, "No program runs before
the graph exists").

What the static target graph enables:

- Query commands with no compiler run. Buck2's separate queries over
  target and action graphs map to a target-level `tree` and an
  action-level `plan` (§13).
  - The dry-run plan, target patterns and `latti plan`.
  - `latti tree` (TASK-42), `latti why pkg` (TASK-33), the flags an
    editor needs (§13), and the target-level record other tools read
    (below), each undecided.
- Target patterns (`pkg:test:foo`, or `foo` meaning any executable so
  named) resolve by lookup.
- Buck2's execution-platform versus target-platform split
  covers cross-compilation and Lattice's GHC-side helpers (§10): the
  dependency plugin, the persistent worker, Setup executables and `alex`
  run on the execution platform; libraries build for the target platform.

The *unconfigured* target graph is planning's first stage
(below): the workspace packages and their package models, with every
guard unresolved (§2). It answers "what packages are in this workspace"
without solving and without a compiler, for `latti add` and `latti new`.

**A configured unit is data, and commands are rendered from
it.** Beside its identity (above) it holds its modules, exposed, other
and generated, and its signatures; its source directories; its language
and extensions; its options for each tool, and its C and other sources
with theirs; its edges to other units, and its build tools. Every path
is rooted (below) and nothing is rendered: a command line is made from
the unit in one place, its analysis, and nothing recovers an option from
a command. It has three readers. The unit's analysis renders its
actions' commands from it. The session (§13) renders its unit files from
the same options, so that the editor and the build cannot disagree. And
the target-level record, next, is its rendering for other tools.

**The target-level record** is what a tool other than latti reads of a
plan. It is undecided (TASK-105), and this is the sketch. Per
configured unit it holds the unit as
above, the inventory of its sources (which module has a preprocessor
source, the main file, the `.hs-boot` files: the planning queries of the
unit's analysis, below) and its provider. It holds no action: the
actions are `latti plan`'s (§13), joined to it by unit id, so that a
tool with rules of its own for Haskell takes the units from the record
and, from the plan, only the actions it has no rule for: a configure
script, a Setup phase, a Hooks unit's hooks, a preprocessor. Buck2 has
the two levels as `cquery` and `aquery`, and a third, `uquery`, over
targets whose `select()`s are unresolved, which here is the unconfigured
graph.
`cargo metadata` is what rust-analyzer and Buck2's `reindeer` read, and
`go list -json` what gopls reads. cabal's `plan.json` names the units
and where they are built, without their modules or options, so
`cabal-buck2` links cabal-install to read its plan, and haskell.nix
derives again what Cabal would run. Undecided: the schema and its
version, and the command that prints it.

*Rejected: the action graph as the interface other tools build on.* It
is what analysis yields, and such a tool wants what analysis reads. The
ways, the optimisation level and the linking style are decided in a
command line, where a tool that builds in several modes decides them
itself; what a dependent needs of a unit is in its provider, not in a
list of commands; and an option is recovered from a command only by
parsing its arguments. cargo never stabilised `--build-plan`. The
action graph is for executors: Lattice's own, and Ninja (§13).

### Build graph and its discipline

Analysis of one configured unit yields its actions: extract the module
graph, compile each module, link, write the package database entry. A
Setup-mode unit (a component, or a whole package under a Cabal older than
2.0, §3) is one whose analysis yields one opaque action per Setup phase. A
Configure unit's analysis yields the configure action (§3) in front of the
usual ones; a Hooks unit's, under `latti-hooks` (§3), runs each
component's hooks and pre-build rules inside one node, before the
component's modules compile.

**Dynamism is confined inside a unit.** A node may depend on other nodes of
the same unit and on finished outputs of units the target graph already
names. It can never discover a new unit or a new edge between units. What
is discovered during the build arrives in two ways, both edges and never
nodes:

- A *discovery edge*: a node that runs after its producers and writes a
  file of edges, which the executor reads before scheduling the nodes
  that name it (Ninja's `dyndep`, below). The module graph of a unit is
  one, deciding which interfaces each compile reads.
- *Discovered inputs*, read back after a node ran and recorded in its
  trace (§11): the files Template Haskell declared through
  `addDependentFile`, and the headers a C compile read.

Consequences: unit cycles cannot appear at build time; an import of a
module that no `build-depends` provides is reported at the unit's
discovery edge, before any of its compiles run, and cannot add a unit; the
whole action graph, across units, is scheduled by one suspending scheduler
(§11), a unit boundary being ordinary edges (below, "What a dependent
reads of a unit").

**Sources are read-only inputs; build directories hold
outputs only.** No action writes into a source tree but *unpack*, which
makes one: the compiler, the preprocessors and the configure script
write under the unit's build directory, the script run from there so
that an autoconf script builds out of tree. And analysis never reads a
directory the build writes: a component's sources are looked for in its
source directories only, so a generated module (`Paths_<pkg>`, a
preprocessor's output) is the output of the action that writes it, never
a file found on disk, and the plan is the same before a build and after
one. Some old packages' tarballs ship a `dist/` of preprocessed sources
for a tool the builder might lack; it stays in the unpacked tree, and is
searched as one more source directory of the component, after its own,
where Cabal's layout puts the component (`dist/build`, or
`dist/build/<name>/<name>-tmp`); a workspace package's `dist/` is an old
build's output and is not looked at. The exceptions are the writes
Lattice does not control: a Setup-mode unit's, and a configure script's
that does not build out of tree. The rule is what lets the store (§9)
share one unpacked tree between projects. *Rejected:*
cabal-install's search of the build and autogen directories for sources,
which makes the graph depend on whether a build ran and takes a stale
output for a source; moving a shipped `dist/` into the build directory,
as cabal-install does, which puts sources among outputs.

**No program runs before the graph exists.** Analysis is a pure
function of the plan and the providers (below), for every unit. A
program whose output shapes a unit's build runs in an action of that
unit, and the unit that builds the program is an edge the target graph
already has: a `build-tool-depends` entry, or the setup closure (§3).
The unit's other nodes take what the program wrote as an input: a file
they read, or a response file of arguments. Where the output would name
nodes, the component is analysed at the granularity where it names
none: it compiles as a dependency's does (§10), one `ghc --make` per
way, and the names are arguments in a response file. So nothing a
program writes makes a node, and the plan of such a unit is made with no
program run, like any other.

- A Configure unit's script is its configure action (§3) and nothing
  else. How the unit's nodes take the `.buildinfo` is undecided
  (TASK-136).
- A test suite's `code-generators` run in an action of the suite's
  unit, after its preprocessors, each as Cabal runs it: with the target
  directory, the source directories of the package's libraries and,
  after `--`, the compiler's options. The module names a generator
  prints are a response file of the suite's `ghc --make`, which compiles
  them with the suite's own modules and links the executable. The
  generator is a build tool like any other: an executable a
  `build-tool-depends` entry names, or a program on the unit's search
  path.
- A Hooks unit under `latti-hooks` (§3): the setup compile builds the
  hooks executable, and actions call it. Each component's pre-configure
  hook and pre-build rules run inside one node, the rules to completion
  by Cabal's own executor in the shim, and what the hook's diff adds
  reaches the component's `ghc --make` in a response file. Cabal refuses
  a diff that changes `buildable`, `build-depends`, `build-tool-depends`
  or `pkgconfig-depends`, so a hook adds no edge between units. Which
  node calls which hook, and how a library's archive takes the objects
  of the modules a diff adds, `ar` on macOS reading no response file
  (below), are undecided (TASK-41).

The files such a program writes are known by name only once it ran: a
generator's target directory, a rule's outputs. Whether its action may
write a directory whose files no action declares, or the program runs
in the node that compiles and links the component, is undecided
(TASK-157).

The cost is granularity: such a component loses per-module compilation
and the worker on a workspace package (§10), and a change to one input
of one rule runs the component's node again, Cabal's executor deciding
what reruns inside it. Evidence: 2 revisions in the index (2026-11-09)
have a `code-generators` field, and no package's latest version is a
Hooks package (§3).

The precedents: cargo compiles and runs a `build.rs` as units of its
graph, and what the script prints changes the command lines of the
compiles after it, never the units; Buck2 and Bazel run no action during
analysis. cabal and stack have no graph below a component to keep
whole: the configure script, the generators and the hooks' rules run in
sequence inside one component's build. It is also the move this section
makes for the C source `c2hs` may write (below): declare, and compile
what may be empty, rather than discover a node.

*Rejected: analysis in stages*, a planning task that fetches an action's
output, so that the analysis of such a unit waits until the program is
built and has run. It makes one key space of planning's keys and the
actions', behind one scheduler (§11). `latti plan`, the dry run and the
export of a project with one such unit would build the program first,
and Ninja cannot run what is planned after it. And planning's height
would be the target graph's, not four stages.

*Rejected: analysis deferred to the build*, Buck2's `dynamic_output`: a
function run during the build that reads built artifacts and registers
new actions, bound to outputs declared beforehand. Nodes then appear
while the build runs, so the plan printed is not the graph that runs,
and Ninja cannot run it.

*Rejected: planning reads what an earlier build wrote, and plans
again.* The graph then depends on whether a build ran, which the rule
on sources (above) rejects for the same reason.

*Rejected: a Hooks unit's rules as nodes.* Which rules a component has
is known only by running its hooks executable, so they would be nodes
made after the graph.

### Analysis yields a provider; there is no configure step

Buck2's analysis of a target is a pure function of the
target's attributes and the *providers* of its dependencies, and its
result is itself a set of providers plus actions. Lattice adopts the same
shape for a configured unit.

- A unit's *provider* is what its dependents may know about it: unit id
  and package id, exposed modules with re-exports resolved, import and
  library directories (static and dynamic), the library name, include
  directories, `extra-libraries`, linker and C options, frameworks, the
  data directory, and its dependencies' providers. It is the content of a
  ghc-pkg registration record minus the ABI hash, the package's license
  and its descriptive fields (§2), which no dependent reads (GHC takes
  ABI hashes from interface files).
- A provider is computed before any action runs. For a unit Lattice
  builds, every field is a function of the target graph and the store
  layout: the directories come from the unit's store key (§9), the modules
  from the linked module shape, the dependencies from the graph's edges.
  For a pre-installed unit (a boot library) the provider is parsed from
  the package db snapshot the planner reads before solving (§5). That
  snapshot is part of the toolchain installation fingerprint (§10) and is
  immutable for the life of a plan; a dependent cannot tell a built
  provider from a pre-installed one.
- The register action takes the unit's own provider, and the package's
  license and descriptive fields, as input and writes the package db
  entry from them. The action does not produce the record;
  the record produces the action.
- The in-library build has no configure step. What cabal-install's
  `configure` does for a `Simple` package is either a re-derivation of
  what the planner decided (dependency selection, component and Backpack
  configuration, install directories, build-option downgrades, language
  and extension checks) or a fact about the machine (build tools on the
  search path, `pkg-config` queries), which belongs in the build
  environment, computed once. A Configure package's script is its own
  action (§3), not part of configure, so nothing dynamic remains.

Consumers the provider has to satisfy, taken from the inherited build
code: `hsc2hs` and `c2hs` want the include directories of the dependency
closure; linking wants the library directories of the closure for rpaths
and the `rts` entry; a package with several libraries wants the earlier
libraries' records while building the later ones. None of these needs
anything that is not in the provider.

**A unit id is short, and the same on every platform.** It
is `<package id>[-<component>]-<hash>`: the package id and the
component (`-l-NAME`, `-e-NAME` and so on, nothing for the main library)
for people to read, and the first 16 hex digits (64 bits) of the
SHA-256 of the configured unit's inputs, which cover both. The inputs
name the unit's `pkgconfig-depends` without the versions the machine
has: a system library's version is a fact of the machine, an input of
the actions that use it (§9, §10), and nothing compiles it into code,
where a boot package's unit id, which the inputs keep, is in every
symbol GHC generates (§13, `latti plan`). A Backpack
instantiation appends its `+` suffix as Cabal's `mkDefUnitId` does. The
id only has to be unique among the units that meet in one plan, one
package db or one link; nothing addresses content by it, since the
store's keys are action digests and an environment is named by output
digests (§9). 64 bits makes a collision among a million units about one
in thirty million. The id is the name of everything that carries it, a
unit's directory, its registration record, its library, so short ids
are what keeps those paths within Windows' limit (§14) without a second,
shortened name for the directory. *Rejected:* the full SHA-256, which
buys nothing an id needs and puts the export's paths past 260
characters; cabal-install's per-platform forms (the full hash on Linux,
a 64-character cut on Windows, a vowel-less name and a 4-byte hash on
macOS for the Mach-O linker's load-command limit), which give one plan
different ids on each platform. Whether a long dependency closure on
macOS hits that load-command limit with these ids is not measured; if it
does, the library's file name can be shortened on its own, without
changing the id.

**A provider's files are artifacts.** Its files and directories
are artifacts (below): outputs of the unit's own nodes, or for a
pre-installed unit files of the installation, never paths a dependent
works out. Where a provider has to carry an artifact instead of a value,
it is the build-script shape, and it is confined: a Configure unit's
provider holds the `.buildinfo` its configure action writes, and the
register action takes the provider and that artifact; a Setup-mode unit's
provider holds the registration file `Setup register` emits (its
directories remain Lattice's, since Lattice passes them in, §3).

### What a dependent reads of a unit

A unit offers its dependents four things, each with its own producer,
and a dependent's node reads the ones it uses.

| what | written by | read by |
|---|---|---|
| the *record*: the unit's package db | the register node, from the provider | a dependent's module graph, compiles and links, to resolve a module or a `-package-id` |
| the *installed headers* | the unit's install nodes | a dependent's module graph and compiles, whose CPP may include them |
| the *interfaces* | the unit's compile nodes | a dependent's compiles |
| the *libraries*, with the data files | the unit's link and install nodes | a dependent's links, and its compiles that run splices |

- **The record comes first.** It is the provider rendered (above), so
  the register node reads nothing the unit's build writes, and runs
  before the unit's compiles. A record says that a unit is known, not
  that it is built.
- **A module graph needs the records, and the headers.** GHC's finder,
  in the mode the discovery edge runs it in (§10), takes a module of
  another unit from that unit's record without looking for its
  interface, when the record names one import directory, as Lattice's
  do. So every workspace unit's module graph is extracted before
  anything compiles, and an import that no unit provides is reported
  then. GHC preprocesses a module to read its imports, and gives CPP the
  include directories of every unit the command exposes, so a header a
  unit installs is there before a dependent's module graph is
  extracted: the headers are copies, which wait for no compile, and the
  closure node (below) reads them with the records.
- **A compiler plugin is code.** GHC loads a plugin named on the
  command line (`-fplugin`) before it reads a module, from the
  interface and the library of the plugin's unit. The module graph of a
  component whose options name one reads the stamps, below, of its
  closure. A plugin a module names in its own `OPTIONS_GHC` is not
  loaded for the module graph.
- **A module's compile reads the interfaces of the modules it imports**,
  in its own unit and in others; the module graph names them (§10,
  §11). It starts when they are written, while the units they belong to
  are still compiling and linking. An edge to those interfaces is
  enough for order: an interface exists only after those of its own
  imports, the orphan modules it lists among them. GHC loads more than
  the interfaces a module imports: that of a module further down when
  an imported declaration mentions it, and those of the orphan and
  family-instance modules below its imports. So the compile has to find
  every interface below its imports (§10), and only those of its
  imports are its inputs (§11).
- **A splice needs code.** A module with `TemplateHaskell` or
  `QuasiQuotes` on, which the module graph reports, also reads the
  stamps, next, of its unit's closure, since a splice may run code of
  any unit in it.
- **The stamp stands for the unit whole.** A *stamp* node per unit,
  after its links and installs, writes the digests of the unit's
  interfaces, libraries, installed headers and data files. It is what a
  reader takes that cannot say which of them it reads: a `--make`
  compile (a dependency's component, §10), which names neither the
  interfaces it reads nor the modules that run splices; a Setup phase; a
  test run; a target; an environment (§9).
- **A link reads the libraries of its closure.**
- **The exceptions are the units whose record is written late.** A
  Configure unit's register node reads the `.buildinfo` (above), so it
  stands after the configure action, and still before the compiles. A
  Setup-mode unit's record is the one its register phase writes, after
  its build, so its dependents' module graphs wait for it whole. A
  pre-installed unit's record, interfaces and libraries are files of the
  installation.

GHC's multiple home units start a module as soon as its imports are
compiled, and cargo starts a dependent crate once the dependency's
metadata (`.rmeta`) is written. haskell-buck2's per-module mode has this
shape: package dbs registered before anything compiles, a module started
once the modules it imports are compiled, and splices restricted to code
from prebuilt packages, where Lattice makes the module wait instead.

*Checked on GHC 9.12.2*, against a record registered for a package of
which nothing is compiled: `ghc -M` and the dependency plugin both write
the module graph of a module that imports it; with `-include-pkg-deps`
the makefile names the interface the import is to be read from; an
import that no record provides is an error; `ghc -c` in the same state
fails; and with two import directories in the record `ghc -M` fails
too, looking for the interface. A module that includes a header of the
package through CPP fails under both until the header is in the
record's include directory. With `-fplugin` naming a module of the
package both fail, for want of its interface under `ghc -M` and of its
library under the plugin; with the same plugin in the module's
`OPTIONS_GHC` both write the graph. To load a plugin, the dependency
plugin among them, GHC loads the shared library of each unit the
command line exposes: it warns of one that is missing
(`-Wmissed-extra-shared-lib`) and fails on one that a link is still
writing (`file too short`), so the dependency plugin is given the
closure's flags once it is loaded (§10). With Ninja, from
an empty tree, every module graph of the `with-split`, `backpack` and
`discovered` fixtures (`latti/test/projects`) is written with no unit
compiled: a library that depends on a package from Hackage, an
executable that instantiates a signature, and a module that includes a
header its dependency installs. *Not checked:* other GHC versions.

*Rejected: the registration as the one edge between units*, written
after the unit's build with a stamp of everything it registers. A
dependent's modules then wait for the archive, the shared library and
the registration of a unit whose interfaces they could already read,
and a workspace's module graphs are extracted one unit after another.

**A component's closure is one node.** What a node takes of
the closure is the same for every node of a component: a `-package-db`
for each unit of the closure, a `-package-id` for each direct
dependency, and the closure's records as inputs. One *closure* node per
component reads those records, and the headers the closure's units
install, and writes a response file of the arguments and a stamp of
the digests of what it read. The component's module
graph, compiles and links pass the file as an `@file` of its own, before
the response file of their other arguments, which may add a package db
to the stack it holds, and read the node's two outputs in place of the
records. A graph with a compile node per module
(§10) then grows with the modules plus the closures, not with their
product, and it is the graph a no-op run reads (below). Buck2 shares
such sets between targets as transitive sets, projected into each
command line; a graph whose edges are paths shares them as a file.
*Measured* on this repository's Linux export (index state
2026-11-09T09:46:15Z, one `--make` node per component): the closure's
arguments and inputs are 8% of `build.ninja`'s 1.85 MB, 638
`-package-db` arguments over 570 edges and at most 45 on one. That is
little while a component is one node; a node per module would repeat
about 8 KB for the largest closure. *Rejected:* the closure named on
every node, for that product.

### Actions are first-order data

The analysis of a configured unit yields its actions as a
value: a closed sum type with a stable key per node (unit, component,
kind, way, and the source file for the per-file kinds); the invocation as
data rather than as argv; inputs and outputs as paths; and no closures
anywhere, so that a plan can be printed, compared, hashed and exported
without being run. A dynamic output adds edges, never nodes. The C source
`hsc2hs` may write for a module is a declared output of its preprocess
node, since `hsc2hs` writes it exactly when the source has a `#def`
directive, a planning query over the source text. `c2hs` decides from the
C headers, so its preprocess node declares the C source, removes it
before `c2hs` runs and writes it empty if `c2hs` did not: the source
always exists, and is compiled and linked like `hsc2hs`'s.
Ordering that is not a data dependency (Template Haskell needs the
compiler's own way built first) is an edge, never the order of a list.

*Rejected: a discovery edge for the C source `c2hs` may write*, a
compile node per `.chs` module that runs only if a discovery edge, run
after preprocessing, gives the link the object as an input. A dyndep
file adds inputs, not arguments, so every link, `ar` and `ld -r` command
would have to read the objects that were written from a file the
discovery wrote, as a response file, which `ar` on macOS does not take.
The empty C source costs one trivial C compile per `.chs` module that
needs no wrapper.

**Planning is tasks in the engine, in four stages.** Planning
is a pure function of what it reads, and the engine knows everything it
reads. Each step of planning is a *planning task* behind a key (§11),
and the only way a task learns anything is to fetch another key; the
files, the directory listings and the facts of the invocation that
planning starts from are *inputs*, keys that no task computes. The engine
keeps a trace and the value of every task, as it does for an action, so a
run computes again only the steps an input's change reaches, and a no-op
run computes none: it checks the inputs, then runs the build's own check
over the build graph it kept. Planning and building have one mechanism,
and there is no cache beside it.

The stages follow Buck2's unconfigured and configured targets. Each
reads what the one before it names:

| stage | its value | what it reads | named by |
|---|---|---|---|
| unconfigured target graph | the workspace packages and their package models, guards unresolved (§2) | the project file, the workspace `.cabal` files | the project file |
| configured target graph | the configured units and their edges (above) | the lock, the models of the revisions it pins, the configuration | fixed names, and the lock |
| a unit's analysis | its provider and its actions (below) | the listings of its source directories, the sources its planning queries read | the configured unit |
| build graph | the actions of every unit the targets need, in the engine's form | the analyses | the configured target graph |

- **Planning is less dynamic than a build.** Inside a stage, what a task
  reads is known before it computes: it declares its needs, they are
  fetched, and it computes purely from them (§11). A value decides the
  *name* of a key only where one stage hands over to the next, and where
  a directory names a file in it: the project file names the workspace
  packages' directories, a directory's listing its `.cabal` file, a
  configured unit its source directories. So planning is a tower of
  fixed height, not a chain of reads each deciding the next, and what a
  task read can be checked against what it declared.
- **The configuration is read, never bound on.** The compiler, the target
  platform, the flag assignment and the profile are *registers*: inputs
  whose names are fixed and whose content the invocation, the project
  file and the toolchain give. No register's content decides which keys
  exist. A package model keeps each component's fields in guarded blocks
  (§2), which is Buck2's unresolved `select()`; configuring is resolving
  the guards against the registers, inside one task. A task reads the
  part of the configuration it uses, a unit its own flags and options, so
  that a change to one package's flags reaches that package's units and
  their dependents only.
- **What never changes is not tracked.** A revision the lock pins is
  named by its hash (§5), so its model is a function of the hash and
  needs no trace; where it is kept is undecided (TASK-104).
- **Resolution is a task of the second stage.** Its value is what
  `latti.lock` records (§5): read from the lock when the lock fits the
  unconfigured graph, solved otherwise, from the index at the lock's
  index state. The lock is that value, kept in the repository.
- **Planning code does no I/O.** A task is a value with no access to the
  file system, the environment or a process; the inputs are the one
  place that reads them. What the inherited build code read from the file
  system while deciding what to run is classified once into three kinds:
  a *planning query*, an input of the unit's analysis whose answer is a
  plan field (which file is a component's main module and whether it is
  Haskell; which sources need which preprocessor, and whether an `.hsc`
  has a `#def`; where a program is on the unit's search path); a
  *discovery edge*, above; or a plain function of the plan that happened
  to be written as IO (filtering `extra-lib-dirs` by existence). A file
  that is looked for and not found is an input like one that is found,
  so that it is seen when it appears.
- **Planning is still to be cheap.** The engine saves the steps whose
  inputs did not change; an edit to a `.cabal` file still plans its
  package's units again. With a lock, a plan's cost grows with the plan,
  not with the index (§5), and a no-op build of this repository is to
  take a few hundred milliseconds.
- **The build graph is planning's value, and stays first-order.** The
  last stage's value is the action graph the executor runs and the
  export prints (§13). Nothing below changes for it: edges are paths, a
  discovery edge adds edges and never nodes, and Ninja can run it. Nodes
  are made in planning and nowhere else.
- **The oracle is a plan made from nothing.** A plan the engine brought
  up to date and a plan computed with no traces are the same value: the
  same JSON and Ninja exports, byte for byte.

*Rejected: the planner as a plain function, run whole on every
invocation*, as cargo and Go plan. Their unit is a crate or a package;
Lattice's is a module (§10), so its action graph is the larger part of a
no-op run, with no single cost to remove. And the steps that are too
dear to repeat each get a memo of their own, with its own invalidation
(a toolchain probe, the model of a pinned revision), which is the
second mechanism over again.

*Rejected: a cache beside the engine*, cabal-install's `Rebuild` monad
and its file monitors: a second rebuilder with its own notion of what
changed.

*Rejected: a monad that traces what it reads*, Shake's `Action`: any
read may decide the next, so what a task read is known only after it
ran and cannot be checked against a declaration, and nothing bounds the
chain.

*Rejected: an incremental query engine over arbitrary functions*
(Adapton, Buck2's DICE, Bazel's Skyframe), built for user-written rules
over hundreds of thousands of targets held by a daemon. Lattice's rules
are a closed set and its planning keys a handful of kinds.

*Rejected: the planning graph as a first-order value*, declared before
it runs as the action graph is. Nothing exports it or runs it elsewhere;
it is the record of what each task fetched, in the traces.

**Edges are paths; the analysis declares artifacts.** The write-up
*Incremental computation, build systems, and inspectable graphs*
separates three responsibilities: an incremental query engine for
planning (Acar, Adapton, DICE), a graph constructor (Chris Done's is an
applicative-wired monad), and an executor (*Build Systems à la Carte*).
Lattice builds the executor (§11), runs planning in it as tasks, above,
and has a graph constructor of its own shape, below.

- **Edges are paths.** A node's inputs and outputs are paths,
  and the graph is the producer-of-path relation over them, which is
  Ninja's and Buck2's shape and what the export (§13) proved complete. A
  symbolic `Value` applicative would be a second edge language saying the
  same thing.
- **Paths are rooted.** A path is a root and a relative path
  below it that neither is absolute nor climbs. A root is a value naming a
  directory whose place is decided in one place, the layout: the project,
  the build directory, a unit's directory, a package's unpacked sources,
  the compiler's installation. A path is resolved to a location on disk
  only where it meets the file system, a process or a renderer: the build
  resolves it against the layout, and the export renders each root once,
  instead of recovering a path's root after the fact by testing which
  directory it lies under. The layout of the store (§9) is then a change
  to the layout and to nothing that holds a path. Buck2's artifacts (a
  path in a configured target's output directory or in the source tree)
  and Cabal's `SymbolicPath` (a path tagged with the directory it is
  relative to, as a type) are the precedents. Lattice has one path type of
  its own, whose roots are values, since its roots are per unit and per
  package: a `SymbolicPath` from the package description is converted
  where it enters, with its package's root. The relative path is its
  segments, each an `OsString`, and a rooted path resolves to an
  `OsPath` (§14, *Paths, text and order*).
- **The analysis declares artifacts.** A unit's analysis makes
  its nodes through an internal eDSL in Buck2's shape: a monad in which an
  action declares its outputs and binds them, and gets back an
  *artifact* for each, a path whose producer is known. An action's inputs
  are artifacts, and an artifact comes from one of three places: an
  output some action of the analysis binds, a source file, or a field of
  a dependency's provider, whose files are artifacts. A declared output
  is rooted at its owner (the unit, or the component), so it cannot lie
  outside the owner's directory, and no analysis works out a directory.
  The nodes keep their paths rooted and the consumer resolves them. The
  analysis is run with the layout all the same, since the commands hold
  paths rather than artifacts (below), and its checks compare through it.
  Running the monad yields the first-order IR of this section unchanged;
  the executor and the export see nothing of the eDSL. What it adds is
  checks. An output declared and not bound, or bound twice, is an
  analysis error; a source may not lie under a directory that holds
  outputs, whatever root it was named under; and a discovery edge's file
  may name only declared artifacts and sources, so that a dynamic output
  adding edges and never nodes is checked when the file is read rather
  than assumed. A foreign export's stub header, which the module graph
  reports and no analysis declares, is the case this leaves undecided
  (TASK-180). The wiring remains paths: an artifact *is* the path,
  minted by its producer instead of recomputed by its consumer. An
  analysis is one unit's, and an artifact is good in the analysis that
  made it: what a unit hands its dependents is the paths of artifacts
  its own actions write, and a dependent's analysis makes its artifacts
  of those. A file under another unit's directory that the unit does
  not hand over is refused as a source under outputs is. Each artifact's
  path is resolved once, and every node that names the artifact holds
  that one value.

  Why: building the IR by hand means every consumer recomputes its
  producers' paths, by kind (every compile reads every preprocessed and
  generated module of its component) or after the fact (a configure
  node's outputs are what the components read under the unit's
  directory that no other node writes), and a path recomputed wrongly is
  silently a source, which builds stale instead of failing. The
  per-module split (§10) multiplies those places: a node per module and
  way, home interfaces through the discovery edge, `.hs-boot` files, stub
  headers.
  Buck2's `ctx.actions.declare_output` and Bazel's `declare_file` are the
  precedent, with their error for an output declared and never written;
  Shake's `need` over paths, which is how a hand-built IR wires its
  edges too, makes a mistyped path a source; Go's `*Action` nodes with
  pointers between them give nodes an identity at the price of edges that
  are not paths; cabal and stack have no graph to construct.

- **Commands are values.** An action's command is a program and
  a list of arguments, and an argument is a list of pieces: text, or a
  rooted path tagged as an *input* the program reads, an *output* it
  writes, or a *path* it is only told (a search directory, an output
  directory, a package db). A renderer turns a path into text relative to
  the directory the program runs in, or absolute where the program wants
  its paths so (a configure script, a Setup), so that `latti build` and
  the export run the same command line, and the export never searches an
  argument's text for the project root to find a path in it. A GHC
  action's arguments are rendered into pieces from the unit's options
  (above); a step holds the command, not an options record. Declaring
  an action checks that every input piece is among its inputs and every
  output piece among its outputs. Buck2's
  `cmd_args` is the precedent: a path in a command line is an artifact,
  and an action's inputs are what its command names (plus hidden ones);
  cabal, cargo and Go spell their command lines as strings. *Later:*
  collecting an action's inputs from its command instead of checking
  them, as Buck2 does, once no command holds a path as text.

*Rejected: a GHC action keeps its options record*, because the record's
paths become text when it is rendered, so the export has to find them
again by searching each argument for the project root; a preprocessor's
and a Setup's arguments are text from the start; and only the input files
of a GHC action can be checked against its inputs.

*Rejected: the applicative-wired constructor*, a monad that registers
nodes and an applicative that wires their outputs into inputs. The
applicative half exists so that analysis can compute with what an action
outputs, which this section rules out (analysis is a pure function of the
plan and the providers); without it, wiring is passing a value already in
hand, and a symbolic layer would be the second edge language the bullet
above rejects.

**The proof that the graph is complete is that Ninja can run
it (§13).** A Ninja file is a first-order action graph and nothing else:
rules with a command line, build statements with explicit, implicit and
order-only inputs and outputs, pools, and one mechanism for dynamic edges.
If `ninja` runs the export with latti absent, then every action is a
command, every dependency is a file edge, and nothing is read from ambient
state. Ninja's `dyndep` is this section's discipline: a file produced by a
dependency may add implicit inputs and outputs to build statements that
already exist, one per explicit output, and may not add a statement. So,
with per-module compilation (§10), a workspace package exports
one compile edge per module from the static module list, with the object
file explicit and the interface and dynamic twins implicit, and one
module-graph edge per unit whose output is the dyndep file every compile
edge names. Header
dependencies of C sources use Ninja's other mechanism, a dependency file
the C compiler writes. A stub header from a foreign export is an implicit
output of the module's compile edge, reported by the module graph, which
replaces Cabal's rule that every C file is compiled after every Haskell
module. How the graph learns which modules write one is undecided
(TASK-180). The references: cabal has no such value (`build-info.json` is
a dump after the fact); cargo's jobs are closures, with a serialised
`--build-plan` on the side; Buck2's analysis registers first-order
actions with declared inputs and outputs, `aquery` prints them, and
execution is a separate phase; Go's `-n` prints the commands without
running them. Lattice wants Buck2's shape and Go's `-n`.

### The action vocabulary

The node kinds a unit's analysis may yield, each with
what it runs, reads and writes, taken from a pass over every spawn and
file write in the inherited build path; `latti/README.md` ("The build
path, enumerated") maps each inherited function to a kind. "Record" means
the unit's provider rendered as a package db entry; "closure" means the
records of the unit's dependency closure.

Per unit, before its components:

- *fetch*: download the pinned tarball and the pinned revision's `.cabal`
  file. Reads the URLs and the SHA-256s from the lock; writes the two
  files. A node only in the portable export (§13); `latti build` fetches
  in-process (§5).
- *unpack*: extract the tarball and write the revision's `.cabal` file
  over the one in it. Reads the tarball and the revision text; writes
  the source tree, the one action that does. A shipped `dist/` of
  preprocessed sources stays in it (below).
- *configure*: Configure units, main library and executables only (§3).
  Reads the script and whatever the script reads; writes
  `<pkg>.buildinfo`, a second input of the unit's compile, link and
  register nodes; how they take what it adds is undecided (TASK-136).
- *setup compile*: Custom and Hooks units. Writes `setup.hs` (a copy of
  `Setup.hs`, `Setup.lhs` unlit, or the generated Hooks main beside a
  copy of `SetupHooks.hs`) and `setup_macros.h`; runs `ghc --make
  -threaded` against the setup closure's records and nothing else. Writes
  the `setup` executable.
- *setup phase*: Custom and Hooks units: one opaque node per Setup phase
  (configure, build, copy, register, test), the executable with its
  flags, build tools and `extra-prog-path` on `PATH`, data directories in
  the environment. The register phase writes the record file that the
  register node below takes in place of the provider.

Per component, in the package's component order:

- *autogen*: write `Paths_<pkg>.hs`, `PackageInfo_<pkg>.hs`,
  `cabal_macros.h`, and an empty `.hsig` per Backpack requirement, into
  the component's autogen directory. A pure function of the plan; the
  exporter writes them at export time (§13). The macros
  header's `TOOL_VERSION_` and `MIN_TOOL_VERSION_` macros cover the GHC
  installation's programs (`ghc`, `ghc-pkg`, `haddock`, `hpc`,
  `runghc`, `hsc2hs`) and the tools the component declares, nothing
  else. *Rejected:* Cabal's macros for every configured program, which
  make the C compiler, `pkg-config` and `strip` on the machine's PATH an
  input of every compile that no package declares, and the header differ
  between machines; a package testing `MIN_TOOL_VERSION_gcc` fails to
  preprocess under Lattice, which no package in latti's closure does,
  and how many on
  Hackage do is not measured.
- *closure*: write the response file of the closure's `-package-db` and
  `-package-id` arguments, and a stamp of the closure's records and
  installed headers. Reads them; the component's module graph, compiles
  and links read its two outputs in their place (above, "What a
  dependent reads of a unit").
- *preprocess*: per module, and the main file, whose source is a `.hsc`,
  `.chs`, `.x`, `.y`, `.ly` or `.cpphs` file: `hsc2hs` (the C compiler as
  `--cc` and `--ld`, the include and library directories, libraries and
  options of the component and of the closure, `cabal_macros.h`
  force-included, through a response file), `c2hs` (the C compiler as its
  cpp), `alex -g`, `happy -agc` or cpphs. Reads the source and the headers
  it includes; writes `<Module>.hs` into the component build directory,
  with the module's `.hs-boot` copied beside it, and for `hsc2hs` with a
  `#def` the `<Module>_hsc.c` and `<Module>_hsc.h` beside it, and for
  `c2hs` the `<Module>.chs.c`, empty if c2hs wrote none. A test
  suite's `code-generators` run after its preprocessors, in an action
  (above, "No program runs before the graph exists"), and the modules
  they write reach the suite's `ghc --make` by name, in a response file.
- *compile*: per needed way, or per dynamic-too pair: one `ghc --make`
  (`-no-link` for anything but a library) over the component's modules
  and main file, with the closure's records as `-package-id`, the per-way
  interface and object suffixes, `-dynamic-too`, `-prof`, `-fPIC`,
  `-fhpc`, bytecode beside objects when wanted, the extensions, options
  and CPP includes, through a response file, and the build tools'
  directories on GHC's own `PATH`. Reads the sources, the autogen and
  preprocessed files, the `.hs-boot` files, the headers, the closure's
  interfaces, by the stamps of its units (above, "What a dependent reads
  of a unit"); writes per module and way the interface and object, the
  dynamic twins, `.gbc` bytecode, `<Module>_stub.h` for a foreign export,
  and the HPC `.mix` files. The compiler's own way goes first when
  Template Haskell is used. After a dynamic-too pair with coverage on, the
  `.mix` directory is copied from the dynamic way to the vanilla one: a
  *copy* node. This is the node of a dependency's component, and of a
  workspace component that compiles as one (§10).
  - For any other component of a workspace package, one module-graph
    node and one compile node per module and way replace it (§10).
    Nothing above it changes.
- *compile extra source*: per C, C++, assembler, C-- or JavaScript source
  (JavaScript only for that backend), plus a non-Haskell main file; per
  needed way for a library, with the way's object suffix, and for the one
  wanted way otherwise: `ghc -c` with the C options and include
  directories of the component and of the closure, `-fPIC`, `-prof`,
  `-dynamic`. Reads the source and its headers, the stub headers of the
  compile node among them; writes the object.
- *link*: a library, per wanted way: the archive `libHS<unit>.a` through
  `ar` over every Haskell and extra object, with `HS<unit>.o` through `ld
  -r` beside it for GHCi when wanted, `-staticlib` through GHC when
  wanted, and the bytecode library through GHC when wanted; the profiled
  archive the same way; the shared library through `ghc -shared` over the
  dynamic objects, with the closure as `-package-id`, the component's
  libraries, library directories and frameworks, and rpaths from the
  closure's library directories, `$ORIGIN`-relative when relocatable; the
  profiled shared library the same way. An executable, test suite or
  benchmark: one `ghc --make` over the inputs of its compile node plus the
  linker options, the extra objects, `-no-hs-main` when there is no
  Haskell input and `-static` when fully static; writes into the unit's
  `bin/` (§9). A foreign library: `ghc -shared -fPIC -no-hs-main
  -flink-rts`, with `.def` files on Windows, written under a build name
  and renamed to its target name: a *rename* node.
- *register inplace*: no node. Cabal registers a library into the
  package's internal db when a later component of the same build needs
  it. A Setup-mode unit does that inside its own phases (§3), and an
  in-library unit is one component, or a package older than
  `cabal-version: 1.8` whose other components cannot depend on its
  library, so no in-library unit needs it. A dependent unit's compile
  node names the record of the unit's own db.

Per unit, after its components:

- *install includes* and *install data files*: one copy node per file
  into the unit's `include/` and `data/`, from planning queries (the
  header lookup, the glob), so that a dependent sees exactly what an
  installed package would (§9). *strip*: the last command of the link
  or archive node over a binary or a static library when stripping is
  on, never a node of its own, since it writes the file in place and a
  file has one writer. There is no copy phase and no image: one build
  style, every unit's outputs land in its own directory (§9).
- *register*: write the record, `${pkgroot}`-relative, into the unit's
  own package db (§9) and `ghc-pkg recache`, never `ghc-pkg register`,
  which would check the record's dependencies against the one db. Reads
  the record; writes `<unit>.conf` and `package.cache`. There is no
  *abi hash* node: the record's
  `abi` field is left empty, since no dependent reads it (GHC takes ABI
  hashes from interface files, above), and `ghc --abi-hash` is never run.
  It reads nothing the unit's build writes, so it runs before the unit's
  compiles (above, "What a dependent reads of a unit").
  - For a Configure unit the node also reads the
    `.buildinfo`, through the provider (above).
- *stamp*: write the digests of the unit's interfaces, libraries,
  installed headers and data files, after its links and installs: what a
  reader of the unit whole takes (above).
- *test*: per enabled test suite: run the executable with the build tools
  on `PATH`, each `<pkg>_datadir` at its unit's copied `data/` (§13),
  `HPCTIXFILE` when coverage is on, and the closure's library
  directories on the loader path for a dynamic executable. Not a build
  node: `latti test`'s run
  step, a phony target in the export, whose outputs no node reads.
  - The output captured into a log, and with coverage, `hpc
    sum` and `hpc markup`.

### Not actions, and never nodes

- *Toolchain probes*, run once when the build environment is made: `ghc
  --info`, `ghc --supported-languages`, `ghc-pkg dump` of the global db,
  the `ld -x` probe, the version probe of every known program, and the
  `pkg-config` queries.
- *Planning queries*, answered before the graph is built and recorded as
  plan fields: the main file and whether it is Haskell or C; which module
  has a preprocessor source, and which has an `.hs-boot`; where a
  `build-tools` entry the plan does not build is on the search path (a
  build tool the plan builds is at the path the plan gives it, built or
  not); whether an `extra-lib-dirs` entry exists;
  the `data-files` globs and the `install-includes` lookups.
- *The rebuilder's traces* (§11). These wrap a node; none is inside one.
- *The executor's bookkeeping*: `plan.json`, build logs, and the creation
  of package dbs (`ghc-pkg init`) and of directories.

## 9. Store

Lattice does not copy cabal's store. The store is global,
keyed by action, and holds workspace packages too; there is no
per-project build directory.

- **Cache key is the action**, not the unit: compile this module (this
  component, for a dependency, §10) with these interfaces, these options
  and this toolchain fingerprint. The digest of the action names the
  output. A "built package" is a view assembled from cached actions, never
  a stored thing (Go and Bazel/Buck2, not cabal or uv). A Setup-mode unit
  is one coarse action per phase whose output is a whole installed
  component, or a whole installed package under a Cabal older than 2.0
  (§3).
- **The store is global and holds workspace packages too.** Switching
  branches costs nothing; jj workspaces of one repository share every
  compiled module; CI clones hit whatever is cached. **There is no
  per-project build directory** and no equivalent of `dist-newstyle`.
  Where the few per-project files Lattice keeps (session unit files, §13)
  live is undecided (TASK-98).
- Toolchain fingerprint, options, target platform and the toolchain are
  inputs to the action digest, not directory layers. A build profile (§12)
  enters the digest only through the options it resolves to for a unit.
  Dependencies build with the same options in every profile, so their
  actions are shared across profiles; a profile attribute that does change
  a dependency's options (profiling) changes the digest through them.
- **An environment is a store output**, named by the digests of its
  contents: the output digests of the units it registers and exposes and
  the binaries it links, not their unit ids, since a workspace unit's id
  has no source hash. It holds a GHC package database whose entries point
  into the store, a GHC environment file and a `bin/` directory;
  libraries need neither copies nor links, executables and build tools
  are hard-linked (works on NTFS on the same volume; no symlinks
  anywhere). Since it is a cheap view, each invocation gets exactly the
  environment it needs (§13): the closure of one executable, the whole
  workspace, the workspace plus `--with` packages. Each is cached like any
  other output and collected by age. Nothing in an environment can be
  stale, because a view holds only what was built for it. A project has
  no environment directory of its own. uv's `--with` overlays, cached by
  their requirements, are the precedent.
- **Garbage collection is automatic by age** (Go's model), with an
  explicit `latti cache clean`. Lock files of recently used projects act
  as implicit roots, and a running `latti run` holds a lease on its
  environment (§13); how the lease is represented is undecided
  (TASK-98).
- Constructive traces (§11) make a shared remote cache a later addition,
  not a redesign.

Two parts of the store's shape do not depend on where a unit's outputs
are kept:

- **Each unit's registration is its own package db.** The
  register action owns a db directory holding one entry, so its outputs
  have one writer, and a unit's compile actions name the dbs of their
  dependency closure through a response file (§8, "What a dependent
  reads of a unit"). In a shared db every
  register action rewrites the one `package.cache`, which no action graph
  can express (Ninja refuses two producers of one output). nix's
  per-package dbs are the precedent.
- **What a dependent sees of a unit is what an installed
  package exposes and nothing more:** the interfaces and libraries in the
  unit's directory, the `install-includes` headers copied into its
  `include/`, and the `data-files` copied by their globs into its
  `data/`, which `Paths_<pkg>` names. Nothing in a record points into a
  source tree, so a checkout need not be packed into an sdist to be built
  as a distribution would be. The copies are actions with declared
  outputs (§8). Records are relocatable: every path is
  `${pkgroot}`-relative, the unit's db being inside the unit's directory.

**Known limit.** Some outputs contain their own location: dynamic ways
carry absolute rpaths (`$ORIGIN` only where Cabal supports it; Windows has
no rpath and finds DLLs on `PATH`), `Paths_<pkg>` bakes absolute
directories (overridden by `<pkg>_datadir` in the environments latti
makes), and a Setup-mode unit's prefix is fixed at configure. Such outputs
are keyed by their action but are not shareable across store roots, which
a remote cache would need; what to do about them is undecided (TASK-9).

**Rationale.** cargo caches sources globally but rebuilds every dependency
per project. uv and pnpm keep a global content-addressed store and
hard-link into per-project environments. Go caches every compile action,
including the user's own packages, invisibly, and trims by age. Cabal's
store is global and hashed but coarse (one entry per package
configuration), never collected, and local packages live in a throwaway
directory. Stack shares only within a snapshot.

## 10. Compilation

### Granularity

**A dependency's component is one compile node per way:**
`ghc --make` over its modules, with GHC's own `-j`. A dependency's
sources are fixed by the hash in the lock and change only with it, which
changes every module's action at once, so per-module traces would never
cut anything off; and its read set, the unpacked source tree, is known
before it runs. A dependency needs none of the per-module machinery
either: no module graph, no boot nodes, no Template Haskell objects, no
worker. The cost is pipelining across units on a cold build: a `--make`
node reads the units of its closure whole (§8, "What a dependent reads
of a unit"), so a dependency's modules wait for each of its dependencies
to be compiled and linked, where a workspace package's module starts
once the interfaces it imports are written. haskell-buck2 compiles a
component in one action by default too, and per module on request. GHC's
`-j` recovers the parallelism inside a package.

**Per-module compilation of workspace packages.** The build node
of a workspace package's component is a module, hashed on its source, the
interfaces of its imports, in its own unit and in others (§8), and its
options. Early cutoff works at module
granularity. Incremental rebuilding pays only where sources are edited.
Whether a by-name or repository entry in `packages:` compiles per module
follows from whether it is a workspace package, which is undecided
(TASK-97).

**Two kinds of workspace component compile as a dependency's does**,
one `ghc --make` node per way: a test suite with `code-generators`, and
a component of a Hooks unit built through `latti-hooks` (§3). An action
of the unit names some of their modules, and a name known only once an
action ran can be an argument, read from a response file, and cannot be
a node (§8, "No program runs before the graph exists"). They lose early
cutoff per module and the worker.

The `--make` node takes its share of the engine's job
semaphore (§11) through GHC's `-jsem`, as cabal-install does.

*Rejected: per-module compilation of every unit.* It buys early cutoff
where no source changes, at the price of a module graph, boot nodes and a
process or worker request per module for every package of the closure.

**Lattice calls `ghc --make` for dependencies, and for the two kinds
of workspace component above.** For any other component of a workspace
package, `--make` hides the dependency graph inside GHC, so the build
system cannot see, cache or schedule it, and cannot say in advance which
files it will read (§11). Every compile of such a component's modules
is a single-module request, to the worker or to one-shot `ghc -c`.
Consequences: interface directories of dependencies are passed
explicitly; the interfaces of the home modules below a module's imports
have to be where its compile looks (below); `.hs-boot` files are
compiled as their own nodes (the
module graph reports boot dependencies); Template Haskell in one-shot
mode needs object code or bytecode of imported home modules, which the
worker keeps loaded. `latti repl` is exempt, since an interactive
session is not a build. Haddock driving GHC internally is not the build
either.

*Checked on GHC 9.12.2*, on a module `C` that imports `B`, whose
`mk :: Int -> T` names the `T` of a module `A` that `C` does not import:
`ghc -c` on `C` fails to load the interface of `A` when it can find
`B.hi` alone, and compiles when it can find both. With each interface in
a directory of its own, an `-i` entry per directory finds them when the
compile names its own outputs with `-o` and `-ohi`; given `-hidir`, GHC
looks for a home interface in that one directory and nowhere on the `-i`
path, and does not find `B`. So interfaces kept in separate directories
need no directory that gathers them. *Rejected:* a directory of links to
the interfaces below a module, made for each compile, as sandstone makes
one with `lndir`. It needs symbolic links, which Lattice uses nowhere
(§9), or a copy of those interfaces per compile.

**Pipelining across units by compiling dependencies per module** is
undecided (TASK-103): whether a dependency compiles per module too, once
the worker has removed the per-module process cost, to shorten a cold
build's critical path.

*Rejected:* one `--make` over several units with GHC's multiple home
units (one action producing many units, so a change to one reruns the
group and the store cannot share a unit between groupings, against §9);
interfaces first from a type-check pass, as cargo writes `.rmeta` before
code (an `-fno-code` interface lacks the unfoldings of the `-O` one, so
its ABI hash differs from the final interface's; sound only at `-O0`).

### The module graph

**Module graph extraction is done by GHC's own downsweep.**
Lattice never parses imports itself, so preprocessing (CPP, unlit, custom
preprocessors) is handled correctly. The mechanism is a frontend plugin,
the *dependency plugin*, that emits the graph as JSON (per-module
sources, imports, package dependencies, CPP options, preprocessor), from
the code of GHC MR !11994 (the sibling `ghc-make-deps` checkout packages
it), bundled in `latti` (below). For a GHC outside the plugin's supported
range the discovery edge is `ghc -M`, which gives the import and CPP
edges without per-module options, package dependencies or preprocessor.
If MR !11994 lands, the GHC versions that have it use GHC's own flag.

One rule of GHC's shapes the plugin: GHC runs a frontend plugin in
one-shot mode (`ghc/Main.hs` gives `OneShot` to every mode it does not
list), and a one-shot finder looks for a home module's interface, never
its source (`finder_lookupHomeInterfaces`); a root given as a file name
is not looked up, which is why `ghc-make-deps`'s README passes
`src/**/*.hs`, and given module names it finds no home module. The
bundled plugin sets `ghcMode = MkDepend` itself, which is what `ghc -M`
is given; with that, on `latti-parsing`'s sixteen modules by name, it
writes the makefile `ghc -M` writes, line for line, and its JSON has
every module.

A second rule: to load any plugin, GHC's linker first loads the library
of every unit the command line exposes with `-package-id`. A module
graph is extracted before those units are built, beside the links that
write them (§8, "What a dependent reads of a unit"). So the discovery
edge keeps the closure's response file off the plugin's command line
and names it in a frontend option, and the plugin gives the file's
flags to its session once it is loaded, forgetting the package dbs the
session read until then. A component whose options name a compiler
plugin keeps the file on the command line: GHC loads that plugin from a
unit of the closure before the frontend runs, and the component's module
graph waits for the closure's stamps.

**The module graph names what crosses a unit's boundary.** Per
module: the modules of other units it imports, with the interface each
is read from, and whether `TemplateHaskell` or `QuasiQuotes` is on for
it, which decide what its compile reads of those units (§8, "What a
dependent reads of a unit"). `ghc -M` gives the first with
`-include-pkg-deps` and not the second, so under it every module of a
workspace package is taken to run splices.

**Ordering.** A unit's module graph is extracted once the
records of its closure are written and its headers installed, before
any unit of it compiles (§8, "What a dependent reads of a unit"). What
it waits for besides is what its own sources need: the generated
modules, and the preprocessors' outputs with the build tools that write
them. *Rejected:* a finder of Lattice's own in the plugin, answering
from the target graph's `exposed-modules`, which is what GHC's does from
the record.

### GHC-side helpers

**GHC-side helpers are a core mechanism.** The dependency
plugin, the worker plugin and `latti-hooks` are Haskell code that
Lattice builds against the project's GHC into the store on first use,
and runs on the execution platform. One implementation, one name. Where
the worker plugin and `latti-hooks` come from, and whether they are lock
entries, is undecided (TASK-35, TASK-41).

**The dependency plugin is bundled as source.** One module,
embedded in the `latti` executable by a Template Haskell splice that
reads the file and declares it with `addDependentFile`
(`template-haskell` is a boot package). Not a `data-files` entry:
`Paths_<pkg>` bakes absolute directories (§9, known limit), and a
released binary must be self-contained. Its closure is the compiler's
boot packages (`base`, `containers`, `directory`, `filepath`,
`os-string`, `ghc`), so nothing resolves it and it is not in the lock:
the compiler id fixes what it is built against. Building it is ordinary
actions: write the source; compile it to a library in the compiler's own
way (dynamic when `ghc --info` says `GHC Dynamic`); write a package db
holding its one entry; load it with `-plugin-package` and `--frontend`.
The discovery edge loads it in the same way, so its way flag goes after
the compile's own (`-dynamic` after `-static -dynamic-too`; before them,
GHC looks for the plugin's static interfaces and fails). Its digest is
its source's and the toolchain fingerprint's (§9), so it changes when the
file does, not with every latti release. The source covers a range of
GHC versions through `MIN_VERSION_ghc`, each compiled in CI; outside the
range the discovery edge is `ghc -M` (above). In the export (§13) the
source is a generated input, copied into place as `Paths_<pkg>` is, and
compiled by a `ghc` edge, so no latti helper appears in a command. §15's
reasons against bundled tools do not apply: nothing resolves it, its
identity is its content, and nothing but latti runs it. Buck2's bundled
prelude and Bazel's builtins are embedded in their binaries the same
way; HLS, one binary per GHC version, is the cost this avoids.

*Rejected:* a published package, which would need a version, a lock
entry and a release per GHC API change for code only latti runs; a
`data-files` entry, for the reason above.

**A persistent GHC worker** avoids per-module startup cost.
Reference: MercuryTechnologies/ghc-persistent-worker, whose frontend
plugin turns GHC into a server reading requests on stdin and answering
on stdout, keeping loaded libraries and bytecode warm. Lattice owns the
worker pool and speaks the plugin's stdin/stdout protocol directly,
skipping that project's Unix-socket orchestrator and its client.
Fallback is single-shot GHC with identical arguments, which is also what
the export runs (§13). Template Haskell heavy code gains most.

### Toolchains

**Toolchain abstraction.** The direction is set; the shape of the
description is undecided (TASK-21). Multiple compilers are wanted, and
Cabal's approach is rejected: one large hard-coded module per compiler
flavour; compiler conflated with target (the JavaScript backend became a
separate flavour); `impl()` names baked into every `.cabal` file.
Instead, a *toolchain* is a compiler plus a target platform, described
declaratively:
how to query version and capabilities, how to compile one module, how to
link, output file extensions, package database shape. GHC native,
GHC→JavaScript and GHC→wasm are one compiler with three targets.
Per-module compilation shrinks the protocol to "compile one module" and
"link". `impl()` evaluation reads its flavour name from the toolchain
description. Realistic second compiler: MicroHs.

**Toolchain provisioning.** Left to ghcup at the start; Lattice
may manage GHC later (§15, deferred). Lattice records the GHC version in
the lock, and a pinned version resolves through ghcup's lookup on a fresh
machine. The installation fingerprint is an input to action digests (§9),
not part of the lock, since it differs between machines sharing one lock.

## 11. Build-system primitives

The primitives follow *Build Systems à la Carte*. In the paper's table
Lattice is **cloud Shake**:

- **Tasks are monadic, but bounded.** An action is applicative
  over units (the target graph) and monadic within a unit, where the
  dynamic dependencies are the discovery edges and discovered inputs of
  §8. A planning task is applicative within a stage and monadic only
  from one stage to the next, of which there are four (§8; "Planning
  tasks", below). The bound is that a discovery edge's file names only
  declared artifacts and sources (§8).
- **Rebuilder: constructive traces.** Verifying traces give
  early cutoff (a comment change alters the source hash but not the
  interface hash); constructive traces add the content-addressed cache of
  outputs keyed by input hashes, which is the store of §9. Deep
  constructive traces (Buck, Nix's input-addressed derivations) are
  rejected because they trade early cutoff away. Nix's content-addressed
  derivations do cut off, by the bytes of an output, which for an
  interface is one step late (below).
- **Scheduler: suspending**, over the whole action graph;
  there is no topological pass over units. Monadic tasks rule out
  topological; suspending fits an in-process build with a thread per task
  and wastes no work on abandoned partial runs.

**Consequences.**

- Keys are closed, typed sums, serialisable and stable
  across runs. An action's: module interface, module object, unit
  library, downloaded tarball. Planning's: the unconfigured target
  graph, the configured target graph, a unit's analysis, the build
  graph, and the inputs they start from ("Planning tasks", below). The
  toolchain fingerprint is an input of every action digest (§9) and a
  register of planning (§8).
- Values hash. Interfaces hash by GHC's own ABI hash stored in the `.hi`
  file, so early cutoff agrees with GHC's recompilation logic. The ABI
  hash of an interface covers what its declarations mention of the
  modules below it, and their orphan instances, so a compile's trace
  holds the interfaces of the modules it imports and not those GHC loads
  below them (§8, "What a dependent reads of a unit"). Hashing an
  interface by its bytes would cut off one step late: the `.hi` file
  records the hash of its source, so an edit to a comment changes its
  bytes and not its ABI hash, and every module that imports it would
  compile again, to write the bytes it wrote before. That is what a
  build of one content-addressed derivation per module, such as
  sandstone's, keys on. Objects hash by content.

  *Checked on GHC 9.12.2, at `-O0` and `-O1`*, on a module `B` that
  imports `A` and whose `mk :: Int -> T` names `A`'s `T`: a comment
  added to `A` changes the bytes of `A.hi` and leaves its ABI hash, and
  `B.hi` compiled against it is byte for byte what it was; a change to
  the type of a binding of `A` that `B` does not use changes the ABI
  hash of `A` and not that of `B`; a constructor added to `T` changes
  both; and an orphan instance added to a module that `B` imports, and
  takes nothing from, changes the ABI hash of `B`.
- Multi-output tasks: one GHC invocation writes `.hi`,
  `.o` and their dynamic twins. The engine keys the action, not the
  file, and maps each output to its one producer, which is the paper's
  `multi` partition.
- Self-tracking: the `.cabal` files, the project file, the
  lock and the toolchain are inputs of planning (§8), and what they
  decide reaches each action through its command and its inputs, which
  name its output (the action digest of §9). A change to any of them
  plans again what it reaches and rebuilds what that changes, and
  nothing else. Which `latti` is running is an input of every planning
  task: its version, and what tells two builds of one version apart, so
  a new `latti` plans from nothing, a rebuilt one included.
- Resolution keeps one value between runs, `latti.lock`
  (§5), an input of planning.
- The module graph is recorded as a value the build
  depends on, never as ambient state, so adding an import is visible
  immediately.
- Traces persist on disk.
- The traces are shared with the output store (§9), so a
  fresh clone starts warm.

### What a compile reads, and when Lattice learns it

With one compile per module (a workspace package's, §10), a
module's inputs fall into three classes, each known at a different time:

- *Before the build:* the module's source, from the static module list
  (`exposed-modules`, `other-modules`, `hs-source-dirs`, or the
  preprocessor's output), the generated modules, the options, the
  providers of the unit's dependencies, and the closure node's response
  file and stamp (§8).
- *After discovery:* the interfaces of the modules it imports, in its
  own unit and in the other units of its closure, its boot dependencies,
  the files CPP `#include`s, and, when it runs splices, the stamps of
  the closure's units (§8, "What a dependent reads of a unit"). They
  come from GHC's downsweep after CPP, which with `-include-cpp-deps`
  reports each module's included files. They are edges added by the
  discovery edge (§8), never nodes.
- *After the compile:* files Template Haskell declares through
  `addDependentFile`, which is also how `embedFile` and its kin declare
  theirs. They cannot be known until the splice runs. GHC records each
  one, with its hash, among the usages of the module's `.hi` file.
  Lattice reads them back after the compile and records them in the trace
  as *discovered inputs*, as Ninja's `deps = gcc` and Shake's `needed` do.

The output store looks a compile with discovered inputs
up in two steps, as Buck2's dep files and ccache's direct mode do: the
digest of the inputs known beforehand finds the list of paths the last
compile discovered, and the digest of those paths' contents, added to it,
finds the outputs. A first compile is never wrong, since there is nothing
to hit; afterwards, every file the compile declared is in its key.
Verifying traces use the same list. In the Ninja export (§13) the same
inputs would need a `depfile` per compile edge, which GHC does not write;
until a helper writes one from the usages, the export does not track them.

What no build system catches without a sandbox: a splice that reads a
file through `runIO` without declaring it. Lattice does not support it;
such a module rebuilds only when something it declared changes. Lattice
may warn when a discovered input under the package directory is missing
from `extra-source-files`, since `sdist` would then drop it. *Rejected:*
declaring Template Haskell inputs in the `.cabal` file (no field exists,
and packages on Hackage would not fill it); treating every file under the
package directory as an input of every module (one edit rebuilds the
unit).

### The executor

The primitives above, applied to the action graph of §8,
replace cabal-install's `Rebuild` monad, its file monitors, its dry run
and its two-level job control. It is its own package, `latti-engine`.

- *One scheduler over the whole graph.* The paper's `Tasks` function is a
  lookup in the graph. A unit boundary is ordinary edges (§8, "What a
  dependent reads of a unit"), so a dependent's modules compile
  while the dependency's test suite links. cabal-install schedules units
  topologically and runs a unit's phases in sequence; Lattice does
  neither.
- *Suspending on STM.* One thread per demanded key, claim-or-wait on the
  key's state, so two demands of one key share one run; a job semaphore
  bounds the spawned processes.
- *A failure stops the build, unless `--keep-going`.* A failed action's
  dependents never run. Without the flag, no action starts after the
  first failure: those already running finish, and the rest are
  reported as not built, counted in one line. With it, everything that
  does not depend on a failure is built. Stopping is the default of
  cabal, cargo and Ninja. *Rejected:* always keep going, which makes the
  user wait for the rest of the build before the failure is reported,
  and buries the error under the output of what built after it.
- *The monadic fetch* is the discovery edge's file (§8): a node fetches
  its static inputs, then the edge file its graph entry names, then the
  inputs that file adds. The same mechanism as the export's `dyndep`, so
  the engine and Ninja cannot disagree about the graph.
- *Constructive traces, one per action.* A trace holds the digests of the
  static inputs, the discovered inputs with their digests, and the
  digests of the outputs; lookup is the two-step one above, under the
  action's digest (§9). A dependent's trace holds its producer's output
  digest (by content; an interface by its ABI hash, above), which is
  early cutoff.
  Nothing is keyed by path and modification time, so there is no
  configure/build/register split.
- *The store behind an interface.* The engine reaches outputs through
  an interface. §9's store, action-keyed and content-addressed with
  materialisation a separate step, is one instance; an output path
  under a build directory is another, and the engine is the same in
  both.
- *The dry run and the plan report* read the traces: which are invalid,
  and which input changed. That replaces cabal-install's `BuildStatusMap`
  and gives a better reason than it does.
- *The engine is generic* over the action type (what to run, its inputs,
  its outputs, its discovery edge, as a record of functions), with
  nothing of Cabal in it, so that the store's test, two clones sharing
  one store and the second build compiling nothing, has a home outside
  the `latti` package.
- *The edges between units are §8's* ("What a dependent reads of a
  unit"): a unit's record, the interfaces a module imports, its
  libraries, or its stamp for a reader that takes it whole. A record's
  `package.cache` is never the edge to what the record names: `ghc-pkg
  recache` writes the same cache when only the library's objects or
  interfaces changed, so comparing its contents would cut a dependent
  off wrongly. A reader of the stamp is coarser than an interface's ABI
  hash: a dependency's `--make` runs again when only an upstream
  library's objects changed, and GHC's own check then compiles nothing;
  but a dependency's library changes only when its action does.

### Planning tasks

Planning (§8) runs in the engine as tasks, in the sense of
*Build Systems à la Carte*: a task is a computation whose one way to
learn anything is `fetch` on a key. They are the executor's tasks in
every respect but what a value is, a Haskell value where an action's is
files.

- *A key names an input or a task.* An input is read from the world: a
  file's contents, a directory's listing, a register (§8), a probe of
  the toolchain's installation (§10). The inputs are the one place where
  planning does I/O, and each says how to digest what it reads without
  reading it whole, from a file's stamp or an installation's
  fingerprint. A file or a directory that does not exist is a value like
  any other.
- *A task declares its needs, then computes.* Its needs are an
  applicative value over keys, so the engine has them before anything
  is computed, fetches them together, and hands their values to a pure
  function. Needs named by a fetched value are a second *round*; a task
  has a round for each value that names a key (§8), one for most and
  three at most. A task has no monad of its own and no I/O: a read that
  goes round the engine does not type-check.
- *Verifying traces, with early cutoff.* A task's trace is, round by
  round, the keys it fetched with the digests of their values, and the
  digest of its own value. A trace whose keys still have those digests
  stands, and the task's value has the digest recorded, without being
  computed or read back. A value hashes by its serialised form, so a
  task that runs again and computes the same value stops there.
- *Constructive: the values are kept.* A task's value is stored in its
  serialised form, by key and by the digests it was computed from, and
  read back only when something computes with it. A no-op run reads one,
  the build graph. The store and the trace database are the actions'
  (§9); their format is undecided (TASK-16).
- *One scheduler's discipline.* A planning key is claimed or waited for
  as an action's is, and a round's needs are fetched concurrently, so
  the analyses of units that do not depend on each other run in
  parallel.
- *Planning feeds building, and is never fed by it.* The build graph is
  a planning task's value (§8), and no planning task fetches an action's
  output, since no program runs before the graph exists (§8). So an
  action's key and a planning key are two key spaces, in two layers:
  planning runs to its value, and the executor runs that value. The
  layers share the trace database and the store (§9), and the
  discipline of claiming a key or waiting for it. A planning task's
  trace names no action, and an action's names no planning key.

*Rejected: `Task Monad`*, a task free to bind on any value it fetched
(§8, a monad that traces what it reads). *Rejected: tasks whose
dependencies are a function of the key alone*, `Task Applicative` with
no rounds: a unit's source directories are named by its configured
unit, a value, so the key would have to carry the unit and would stop
being a name. *Rejected: one key space*, an action's key and a planning
key behind one scheduler: only a planning task that fetches an action's
output needs it, which is analysis in stages (§8).

### The `--make` node made exact by the module graph

Where a workspace component compiles with one `ghc --make` and not per
module (§10), its node is made exact by the component's module graph.
It applies to workspace units only; a dependency's sources do not
change under the build, since the lock pins its hash. The interface
dumps and the C dependency files carry over to per-module compiles
(above).

- The discovery edge runs the dependency plugin (§10), or GHC's own `-M`
  with a compiler the plugin does not run on, with `-include-cpp-deps`
  and `-dep-makefile FILE` and the compile's own flags and module names.
  Both write the same makefile: per module, its source, its CPP includes
  (the force-included macros header, the package's headers,
  `ghcversion.h`, system headers) and the interfaces of the home modules
  it imports. That is everything the `--make` node needs. The plugin also
  writes its JSON beside the makefile, which per-module compilation reads
  (§10). It is built by edges of its own, from its bundled source, which
  the export carries and compiles with `ghc`; `ghc -M` needs no helper.
- One discovery edge per component, before its compile nodes. The
  makefile becomes two files: the dyndep file every compile edge of the
  component names, adding the sources and CPP includes (the interfaces
  are dropped: they are the compile's own outputs), and a dependency file
  in Make's syntax, its own read set, so that it runs again when an
  included file changes. `latti build` does the conversion in-process;
  the export runs a `sh` script, which makes the paths absolute.
- Template Haskell's files come from interface dumps: a workspace compile
  also gets `-ddump-hi -ddump-to-file -dumpdir DIR`. GHC writes the
  interface of each module it compiles, `addDependentFile` usages
  included, and leaves the dumps of modules it did not recompile, so the
  dumps are always every module's current usages, with no process after
  the compile. Dump flags are not in GHC's recompilation fingerprint. A
  dump is named after the module's source path as GHC found it, so the
  directory is padded below the component's build directory by as many
  components as the source paths have leading `..`. A usage that is one of
  the edge's own outputs (the object of a home module a splice loaded) is
  dropped. `ghc --show-iface` per interface is the alternative: 0.07 s a
  module, every time the node runs. The cost is disk: latti's own library
  leaves 120 MB of dumps, the static and the dynamic way's. The export
  does not track these (above).
- C and C++ sources get the C compiler's dependency file (`-MD -MF
  OBJ.d` through `-optc` or `-optcxx`), read after the compile. Its paths
  are relative to the package directory, where GHC runs the C compiler,
  and Ninja reads a depfile relative to its root, so the export names it
  only for a package at the root.
- What keeps the source tree as an input: the nodes whose read set is
  unknown: preprocessing (`hsc2hs` reads headers), a configure script,
  every Setup-mode edge, an extra source that is neither C nor C++, and a
  link with an `extra-lib-dirs` entry inside the package. The export
  marks them; links and Haskell and C compiles read only what they name
  or discover.

**Why not Shake**, which has dynamic dependencies, typed oracles and early
cutoff: Shake keys its database by path and rule in a per-project `.shake`
directory, while §9 keys the store by action digest, globally, with no
project build directory; and its rules are closures, so a Shake build
cannot be the value the export is. The engine is the part of Shake Lattice
uses, over a graph it already has as data.

**Undecided:** whether the unit of an action is one module or one module
in all its ways (TASK-17); the on-disk format of the trace database
(TASK-16).

**Not designed:** cross-process or cross-machine task execution (an
orchestrator and builder protocol), which constructive traces make an
addition rather than a redesign.

## 12. Build profiles

Profiles rather than a dozen independent flags: dev and
release, with profiling, `-split-sections`, static and dynamic as profile
attributes. Dependencies build at `-O1` in both profiles. A profile is a
function from a unit to its options; the options, not the profile's name,
enter the configured unit (§8) and the action digest (§9), so that the
dependencies two profiles build identically share one set of actions. A
plan has one profile, which is also what makes a session's units compile
the same way (§13).

**A dependency compiles with its warnings off.** A profile
gives every unit that is not a workspace package `-w`, last among its
GHC options, after the package's own `ghc-options`; in Setup mode it is
the last `--ghc-option`. cargo passes `--cap-lints allow` to every
crate that is not a path dependency. cabal and stack compile a
dependency with its own options: they show its warnings in a serial
build, and fail on its `-Werror`. Lattice does what cargo does:

- A dependency's warnings are not the user's to act on. The fix goes
  upstream, and a package being fixed is made a workspace package,
  which keeps its warnings.
- A dependency's `-Werror` cannot fail the build when a newer GHC adds a
  warning, which is cargo's reason for the cap.
- A failure's log tail (§13) shows the error, not pages of warnings.
- The checks behind `-Wall`, the pattern-match coverage checker above
  all, cost time on large modules.

On GHC 9.12.2, `-w` last on the command line silences `-Wall`,
`-Werror` and `-Werror=…` before it. A module's own `{-# OPTIONS_GHC
-Werror #-}` still wins, and GHC has no cap that it cannot override, so
the cap holds for options and not for pragmas; a pragma that turns
warnings into errors is rare on Hackage and is the package's bug. `-w`
is one of the unit's options, so it enters the configured unit, the
action digest and the export, unlike `-fdiagnostics-color` (§13), and
GHC's recompilation check ignores it. The unit id leaves it out, as it
leaves out every warning flag, unless the package's options turn
warnings into errors.

*Rejected: compiling a dependency with its warnings, as cabal and stack
do,* for the reasons above.

**The dev profile builds workspace packages at `-O0`,** and the release
profile at `-O1`, as both build dependencies. cabal and stack build
everything at `-O1` unless told otherwise (stack's `--fast` is `-O0`);
cargo's dev profile is unoptimised. It is the largest single win for
incremental build time, in two ways:

- A module compiles faster without the optimiser.
- At `-O0` GHC leaves unfoldings out of an interface, so an edit to a
  function's body does not change its module's ABI hash, and early
  cutoff (§11) stops the rebuild at that module. At `-O1` the same edit
  recompiles every importer that could inline the function.

The cost is that an executable or a test suite built under the dev
profile runs unoptimised; the release profile is for running.

*Rejected: `-O1` for workspace packages in the dev profile, cabal's and
stack's default,* for the two reasons above: it optimises the code that
is edited most, on every edit.

**Undecided** (TASK-127): how a profile, and each of its attributes, is
chosen on the command line.

## 13. Command surface

### Principles

**The command-line interface follows the *Command Line Interface
Guidelines* (<https://clig.dev>).** Every command, flag, message and exit
code is checked against them; a departure is recorded here with its
reason. Jeff Dickey's *12 Factor CLI Apps* (2018) is the companion
reference and adds three rules: flags rather than positional arguments
wherever a command takes more than one kind of input, tabular output
that fits the terminal width with `--columns`, `--no-headers` and
`--no-truncate`, and configuration and cache under the platform's
directories (XDG on Unix, the known folders on Windows, §14).

In practice: human-readable output by default and a
machine-readable form on request, primary output on stdout and messages
on stderr, colour and progress only on a terminal and never under
`NO_COLOR` unless `--color always` asks for it ("Terminal output"
below), exit code zero only on success, standard flag names
(`--help`, `--version`, `--quiet`, `--verbose`, `--dry-run`), no prompts
when stdin is not a terminal, and error messages that say what went
wrong and what to do about it.

**The help opens with what latti is, and `--version` says
which build it is.** cargo's help opens with `Rust's package manager`
and uv's with `An extremely fast Python package manager.`; latti's with
`A build system for Haskell.`, which does not lean on the working names.
cargo's `--version` adds the commit and its date, uv's the target
triple. latti's adds the compiler and the platform it was built with and
for, `latti 0.1.0.0 (ghc-9.12.2, x86_64-linux)`: facts the build has,
where a commit hash would have to be handed to it, which neither the
bootstrap export nor a tarball can do.

*Rejected: a banner,* a logo or a greeting when a command starts, which
neither cargo nor uv prints: a build's first line is something that
happened, and a banner is noise in every log and pipe (clig.dev, "say
just enough").

### Commands

- **`latti build` and `latti test`**, as in §6.
- **`latti update`** refreshes the index, **`latti lock`**
  plans and writes `latti.lock` and builds nothing, and every planning
  command takes `--offline` and `--locked` (§5).
- **`latti run`**, below.
- **`latti plan`**, below.
- **The session, `latti repl` and the editor helper**, below.
- **Undecided, and not reviewed as a whole (TASK-106):** `bench`, `check`
  (typecheck only, `-fno-code`), `clean` (what it removes is undecided,
  since there is no per-project build directory and environments are
  store outputs collected by age: TASK-98), `doc` (`--open`), `new` and
  `init` (minimal templates), `add` and `remove` (edit `build-depends`
  preserving formatting, through the editing layer below; TASK-43),
  `upgrade` (TASK-126), `tree` (TASK-42), `why` (TASK-33), the command
  that prints the target-level record (§8; TASK-105), `sdist`, `tool run`
  (the `uvx` analogue), `--watch` on `build` and `test`, shell
  completions.
- **Undecided (TASK-42):** a diagnostic that several actions of a unit
  report, shown once. The rest of the output, its styles, the live area,
  the plan and the closing summary, is settled: "Terminal output" below.

### `latti run`

**`latti run` is modelled on `uv run`, not `cabal run`.** It
builds whatever the command needs, then executes an arbitrary command
with workspace executables and build tools on the PATH and a GHC package
environment pointing at the project's dependencies. `latti run my-exe`,
`latti run ghci`, `latti run runghc Foo.hs` all work with no special
cases. A workspace executable wins over a PATH command of the same name.

- *It builds what the command needs, and no more.* For a workspace
  executable: that executable's closure, including its
  `build-tool-depends`, whose executables also go on the PATH (cargo's
  latency). For any other command: the whole environment (uv's sync),
  meaning every workspace library and executable, the libraries every
  workspace component depends on, test suites and benchmarks included,
  and the `dependencies:` entries (§4). Test suites and benchmarks
  themselves are not built.
- *The environment exposes* the workspace libraries, the direct library
  dependencies of every component of every workspace package, the
  `dependencies:` entries and the `--with` packages. Everything else in
  the closure is registered but hidden. For a workspace executable,
  whose environment is its closure, this means the workspace components
  in that closure. A dependency added to a package (`latti add text`)
  can then be imported in `latti run ghci`, whichever component it went
  to, which is what users expect. uv agrees, and goes further by
  exposing everything installed, since Python has no package
  visibility; Lattice keeps GHC's discipline and stops at direct
  dependencies. Exposing fewer does not work: a GHC environment file
  hides every package it does not list, so without the direct
  dependencies even `base` is hidden and ghci has no Prelude. Accepted
  costs: two components depending on packages that export the same
  module make that module ambiguous in ghci, an error GHC reports only
  on import; and the environment builds the libraries test suites and
  benchmarks depend on, which §6 resolves and locks anyway and `latti
  build` has normally built already.
- *Arguments as uv, not cargo.* `latti run [OPTIONS] COMMAND [ARGS...]`:
  the first positional argument ends latti's options; `--` is accepted,
  not required. The command is arbitrary, so `latti run ghci
  -XOverloadedStrings` must work as typed.
- *Resolution, in order.* A command with a path separator runs as that
  path. Otherwise a target pattern naming an executable (§8): `foo` for
  any workspace executable so named, or `pkg:exe:foo`, or `pkg:test:foo`
  (a test suite run directly, to pass it filter arguments). Then the
  PATH, with `.exe` appended on Windows (§14). Two workspace executables of one
  name are an error listing the qualified patterns. `latti run Foo.hs` is
  not special: it fails with the hint `latti run runghc Foo.hs`.
- *Variables.* `PATH` with the environment's `bin/` first;
  `GHC_ENVIRONMENT` pointing at the environment file (not
  `GHC_PACKAGE_PATH`, which breaks a cabal run inside the command);
  `<pkg>_datadir` for each workspace package. For a command that is not
  a test suite it points at the package's source directory, so that data
  files are read live, as `cabal run` does. A test suite sees the unit's
  copied `data/` (§9), whether `latti test` runs it or `latti run
  pkg:test:foo` does: it reads what a dependent of the package would, so
  a file missing from `data-files` fails the test, and a test run reads
  declared outputs only. *Rejected: the source directory for a test run,
  as `cabal test` gives it,* which lets that missing file pass the test
  and break the sdist. latti's own compiler invocations pass
  `-package-env -`, so a nested `latti run` ignores the outer environment.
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
- *Lock.* `run` locks when needed, as `build` does, and takes `--locked`
  and `--offline`.
- *`run ghci` is not `repl`.* `latti run ghci` is ghci over built
  packages, uv's "python with the project installed". Loading workspace
  source with each component's flags is `latti repl`'s job (below).
- Script header blocks (`cabal run script.hs` style) are a non-goal
  (§15); `latti run runghc Foo.hs` inside a project covers the case.
- A workspace executable built under the dev profile is built at `-O0`
  (§12), which shows most through `latti run`.

With the store (§9) and `dependencies:` (§4):

- Each invocation's environment is its own store output (§9), and a
  running `latti run` holds a lease on it.
- `--with pkg` adds an ad hoc dependency, resolved with the lock held
  fixed, so the project's own `text` is the one used, and never written
  to the lock. Outside a project, `--with` is an error that points at
  `latti tool run` (undecided, above).
- The `dependencies:` entries (§4) and the `--with` packages in the
  environment: built into it, exposed by it, and their executables
  resolved after the workspace's and before the PATH.
- The profile flags (§12), which are undecided (TASK-127).
- On Windows, the closure's `extra-lib-dirs` on `PATH`, as cargo does.

### `latti plan`

**`latti plan` prints the action graph, as JSON or as a
Ninja build.** It is the action-level query §8 names, the `aquery` to
`tree`'s target level. The spelling is `latti plan [--format json|ninja]
[-o PATH] [TARGET...]`: `json` is the default and goes to standard
output, or to the file `-o` names; `ninja` writes the directory `-o`
names. `plan` reads the lock and never writes it, and fetches and unpacks
the sources it needs, since the inventory of a component reads them.
Ninja is an export and an oracle, never the engine (§15).

- *The JSON is the graph printed, not an interface.* Its form follows
  the action vocabulary (§8) and changes with it, with no promise to a
  reader outside latti. It is for reading a plan, for comparing two, and
  for running actions. A tool that wants to know what a project is made
  of reads the target-level record (§8; TASK-105).
- *The export is per OS and GHC version, and portable.* It runs from the
  project root (`ninja -f EXPORT/build.ninja`) and every path in it is
  relative to the root; each command changes into its unit's source
  directory, as the build runs it, with the paths under the root in its
  arguments rewritten relative to that directory (which is why C header
  `depfile`s are not tracked: Ninja resolves them from its own
  directory). The tools are Ninja variables in a `vars.ninja` the
  exporter writes with the names latti found the programs by, less the
  compiler's version suffix, for the user to edit; the compiler's
  library directory is `ghc_libdir` in a separate `ghc.ninja`, the one
  file of the export that is the machine's and not committed, written
  with forward slashes on every platform, since response files name it
  too. A program of the toolchain the compiler ships with, which is on
  no `PATH` (on Windows the archiver and the C compiler, under `mingw`
  beside the library directory), is named from `ghc_libdir`. The
  export is made for one GHC installation and refuses others: its
  commands and records name the boot packages by unit id (§8), and GHC
  compiles those ids into the code it generates, so a unit built
  against one installation's `base` does not link against another's,
  and two binary distributions of one GHC version have different ids.
  *Rejected:* naming boot packages by package id and hashing them into
  unit ids by package id, which would make an export as portable as the
  lock but give one unit id to builds that cannot link against each
  other; rewriting the export's boot ids to the machine's before
  building, which works only if the unit ids that hash them are
  rewritten too. Two
  rules, with and without a response file, both `restat`, so a `ghc
  --make` that rewrote nothing does not cascade. Generated inputs
  (autogen modules, the macros header, each unit's `${pkgroot}` record)
  are stored under the export, one directory per unit id, and a
  helper's (the dependency plugin's source and record, §10) at its path
  under the build directory, so that no path of the export names
  `.latti`, which projects ignore at any depth; all are copied into
  place by their edges; the registration is the copy of the record into
  the unit's db and a `ghc-pkg recache`, and a dependent reads of the
  unit what §8 says ("What a dependent reads of a unit"). No latti
  helper appears in
  any command, so actions carry no environment of their own; "latti
  helper" here means the `latti` executable, not a GHC-side helper that
  an edge of the export builds, as it builds the dependency plugin from
  its bundled source (§10).
- *Sources are fetched by the graph:* the lock pins each package's
  tarball hash and its `.cabal` revision hash (§5), and a fetch whose
  output is pinned by hash is an action in the sense of §9 (nix's
  fixed-output derivation, Buck2's `http_archive`). Two downloads per
  package, the tarball, unpacked with its `.cabal` file excluded, and
  the revision's `.cabal` file into the unpacked directory, so a revised
  and an unrevised package have the same shape. The hash is checked
  inside the download edge, to a temporary name renamed on success and
  deleted on failure, so the tarball exists only if it matched and
  nothing downstream (a `configure` script executes code) ever sees
  unverified bytes; a Ninja validation is the wrong tool for that
  check, since a validation by design does not order its consumers.
  Downloads run in a small pool. `curl` and `tar` are the tools on all
  three platforms (Windows ships both since 10 1803); the hash check
  differs per platform, and Ninja runs a command through `sh -c` on
  Unix and with no shell at all on Windows, so portability is the
  exporter's job, as it is CMake's ("The Windows rendering", below). A
  tarball is extracted with `tar -m`, so the sources
  are newer than the tarball, and the unpack edge declares as its
  outputs the files under the source directory that the package's edges
  read.
- *Other settled details.* A `configure` script and a Setup phase get
  the paths under the root absolute through a `root` variable the shell
  sets (`%CD%` on Windows, below), because autoconf and Cabal refuse
  relative install directories;
  a Setup phase's output is a stamp. The export's `Paths_<pkg>` names
  its directories relative to the root (a committed export holds no
  absolute path), so the `<pkg>_datadir` variables are in the
  environment of every preprocessor run and test run, absolute through
  `root`. A strip is a command of the edge that wrote its target, since
  Ninja has no in-place edit. The module graph's conversion (§11) is a
  generated `sh` script on every platform. The rpaths of a dynamic way
  under the root become relative, which is wrong at run time (§9, known
  limit). Test suites are a phony target in the `console` pool.
- *The Windows rendering.* Ninja starts a command there with
  `CreateProcess`, so the rule is `cmd /s /c "$cmd"`: `cmd` for `copy`,
  `set`, `cd` and `&&`, and `/s` so that the quotes inside the command
  stay as written. `cmd` replaces every `%NAME%` of a line before it
  runs any of it, which decides two things. The root is `%CD%`, the
  directory `ninja` runs in when the line is read, whatever `cd` the
  line then does; a variable set earlier in the line would not be seen.
  And a variable is added to (`CFLAGS`, a search path) inside `if
  defined`, since one that is not set stays in the text as `%NAME%`. A
  `configure` script runs under an MSYS `sh`, which rebuilds its
  arguments from the command line by rules of its own and takes paths
  apart at `/`: its directory arguments are the root with forward
  slashes (`%CD:\=/%`), each inside one pair of quotes, and the script
  itself is named from the directory it runs in, because autoconf
  splits its search for auxiliary files at `:` and `cmd` cannot make a
  path without the drive's colon out of `%CD%`.
- *Checked on Linux:* the seven buildable fixture projects and latti
  itself build from their exports, a second `ninja` has nothing to do,
  and the `test` target passes. *Checked on Windows, by hand:* latti
  itself builds from its export, with the lock solved for Windows, GHC
  9.12.2, Ninja 1.12 and the `sh` of Git for Windows; a second `ninja`
  has nothing to do, the latti it builds writes the export back
  unchanged, and the export names no path of the machine outside
  `ghc.ninja`. *Not checked:* the
  fixtures and the `test` target on Windows, and macOS's `shasum`.

### Logging

**Logging is contravariant; errors are values; a child
process's streams are a value of their own.** Code that has something to
say takes a logger and emits a message; it never decides whether, where
or how the message is shown. The logger is `co-log-core`'s `LogAction IO
Message`, passed as an argument, and the sink is built once from the
command line: it filters by severity and formats. The severities are
Debug, Info, Warning and Error. `-q`/`--quiet` shows Warning and Error,
the default shows Info and up, `-v`/`--verbose` shows Debug and up. `-vv`
also makes the tools Lattice runs verbose (`ghc -v`, `Setup -v3`) and
`-q` makes them quiet (`ghc -v0`, which keeps their warnings); that tool
chattiness is a plain configuration value and is never read off the
logger. Messages go to stderr, one per line, unwrapped, with no
timestamps, call stacks or output markers; colour and progress are the
terminal sink's business. An error is a plain exception that carries
neither logger nor formatting: thrown where it happens, rendered once at
the top, through the same sink, at Error. The streams of a child process
are a separate value (`Stdio`), passed beside the logger and consumed by
one spawn site. A process started during a build never inherits stdin,
and its stdout and stderr go to one sink, so the log keeps the order the
process wrote in, except under the live area ("Terminal output" below),
which reads the two through pipes, a line at a time, and keeps the order
it read them in; only `latti run` inherits the terminal. A build log is
the logger fanned out to a file plus that file as the process sink. A
dependency's actions write build logs, one file per action
(`ghc-4.log`, by the action's rule and its place among the unit's
actions) in a directory per unit under the cache, in a serial build as
in a parallel one: two actions of a unit can run at once, and a file has
one writer. A workspace unit's actions write none; their output is the
terminal's.
Holding a package's output in memory to show it only on failure is a
further sink and changes nothing upstream. So is `--message-format
json`: one JSON object per line on stdout, where machine-readable output
belongs; a plain message is `{"type": "message", "severity", "text"}`,
and Lattice's own events, a package's status (`{"type": "status",
"status", "package"}`, the status being `downloading`, `downloaded` or
`building`), the plan and what happened to the lock, are objects with
their fields, which the terminal renders as "Terminal output" below
describes.

*Rejected:* cabal's `Verbosity`, which makes the producer decide
threshold, format and destination at once, writes notices to stdout,
stores the verbosity inside its exceptions, and shares its handles
between messages and child output.

### Terminal output

**The terminal sink styles messages after cargo and uv,
with `lipstick`.** cabal styles none of its own output. stack colours
its messages and lets the user restyle them. cargo and uv right-align a
bold green verb (`Compiling`, `Finished`), print `error:` in bold red
and `warning:` in bold yellow, and dim the detail. Lattice does what
cargo and uv do:

- *What is styled.* A package's status is its verb in bold green,
  right-aligned in twelve columns (`Downloading`, `Downloaded`,
  `Building`), then the package id. `error:` is bold red and `warning:`
  bold yellow. In the plan, the package id is bold and the reason it is
  built, its steps under `-v` and the hint about `-v` are dim; `Up to
  date` is bold green. In what happened to the lock, the file is bold
  and each change takes the colour of its marker: green `+`, red `-`,
  yellow `~`. The help's headings are bold. Argument errors, which come
  before the logger exists, are rendered as the logger renders an error.
- *How.* Only the sixteen named colours, plus bold and dim. The
  terminal's theme maps them, so the styles read on light and dark
  backgrounds alike, and a user who wants other colours changes the
  theme. No borders, boxes or tables, and no emoji: one record per
  line, which `grep` reads. Messages keep their natural width and are
  never wrapped, as the Logging section requires.
- *When.* `--color WHEN`, with `auto`, the default, `always` or `never`.
  `auto` styles a stream that is a terminal whose `TERM` is not `dumb`,
  drops the colours but keeps bold and dim under a non-empty `NO_COLOR`,
  and styles a stream that is not a terminal under `CLICOLOR_FORCE`
  (unless it is `0`). `always` styles even under `NO_COLOR`, since a
  flag is more specific than the environment. `never` writes no escape
  sequence at all. Messages and help are checked separately, on stderr
  and stdout. `FORCE_COLOR` is not read; `CLICOLOR_FORCE` is the one
  override.
- *Detected once, never asked.* The sink detects what stderr shows when
  it is built and never queries the terminal: the query reads stdin,
  which belongs to the program under `latti run`, and costs a round trip
  before the first message.
- *Plain is exact.* Without escape sequences, a message is its plain
  text, byte for byte, which is also what a build log holds.
  `--message-format json`, `latti plan`'s output and the stdout of
  `latti run` are never styled.
- *The library.* `lipstick`, from Hackage. It also switches on the
  Windows console's escape sequences (§14).

**While a build runs on a terminal, the bottom of stderr is
a live area, after Docker BuildKit.** nix shows the last line of the
running build and, when it fails, the last 25 lines of its log. Buck2
lists the running actions and shows an action's output only when it
fails. cargo draws one progress bar, prints the diagnostics of workspace
crates and drops the warnings of registry crates. BuildKit gives each
running step a window of its last lines and erases it when the step
ends. Lattice takes BuildKit's windows, nix's tail and cargo's rule for
warnings:

- *A window per running action:* its description (`ghc static dynamic:
  colour-2.3.7 library`) in bold, the seconds it has run, dim, and the
  last three lines its process wrote to stdout, cropped to the
  terminal's width. GHC writes its progress (`[k of n] Compiling M`) to
  stdout and its diagnostics to stderr, so the stream tells them apart,
  for every GHC version. With many actions running the windows show fewer
  lines, down to their titles, and the area is never more than half the
  terminal's height, with `… and N more` for the rest. A window is
  erased when its action ends, and the area when the build ends, however
  it ends.
- *What stays.* latti's messages print above the area, and so does each
  unit's `Building` line (`Building demo-0.1 (exe:demo)`), in a serial
  build as in a parallel one. It is printed when the unit's first action
  that runs GHC or a Setup starts, as cargo prints `Compiling` when the
  compiler starts on a crate, not when the files the unit writes or its
  module graph, which run long before, start. A workspace unit's stderr, its
  diagnostics, prints above the area and stays, in GHC's colours: latti
  adds `-fdiagnostics-color=always` to the GHC command it runs when the
  area is styled, and not to the graph, since the flag recompiles
  nothing and the export must not carry it. A dependency's stderr shows
  in its window and stays only in its log, which keeps plain text.
- *A failure* with a log prints the last 25 lines of the failed action's
  log, then the log's path, the most important line last; in every
  mode, since a dependency's output is never on the terminal otherwise.
- *A test run* takes the terminal: the area is erased and not drawn
  until the run ends, one test run at a time.
- *When.* `build` and `test`, with stderr a terminal whose `TERM` is not
  `dumb`, `--message-format human`, and neither `-q`, which keeps only
  what matters, nor `-v`, which wants everything as it comes. `--color
  never` keeps the area, unstyled: animation follows the terminal, as
  clig.dev says, and colour follows `--color`. Otherwise a workspace
  unit's output streams to stderr and a dependency's goes to its log.
- *Drawing.* The area is redrawn at most five times a second by a thread
  of its own, and at once after a print: up by the lines drawn, clear to
  the end of the screen, draw. Its lines are never wrapped, which would
  break the count.

**A build says what it builds when it builds it, and how
it went at the end.** cabal prints the plan's list (`In order, the
following will be built`) before the first `Building` line, as nix
prints `these 42 derivations will be built:`. cargo and stack list
nothing ahead: one line per package as it starts, and cargo closes with
`Finished … in 2m 03s`; uv counts (`Resolved 42 packages`). The list
before a build repeats the `Building` lines that follow it. What it
adds, the reason a unit is built and how much there is to build, fits
elsewhere:

- *No list before a build.* The `Building` line carries the reason,
  dim: `Building demo-0.1 (lib) (file src/Demo.hs changed)`.
- *A closing line* after a build that built something: `Finished 42
  units in 2m 03s (ghc-9.12.2, -O1)`, its verb styled as a status. The
  units are those that were out of date; the time is the build's, in
  cargo's form (`4.21s`, and `2m 03s` from a minute on). It carries the
  profile, so no `Build profile:` line opens the build. A build with
  nothing to do still says `Up to date`, and a build that fails ends
  with its error, the line that matters, and no summary.
- *The list stays* where it is the answer: under `--dry-run`, and under
  `-v`, with each unit's steps.
- *One event, many sinks.* The plan is an event in every mode, and
  `--message-format json` writes it; the terminal sink is what leaves
  it out (Logging above).

`-q` drops the `Building` and `Finished` lines, as it drops every
status.

*Departure from clig.dev:* `--color WHEN` rather than `--no-color`, in
the spelling of cargo, uv, git, ripgrep and GNU `ls`; one flag covers
both directions.

*Rejected:*

- *Hex or 256-colour brand colours:* they ignore the user's theme and
  fail on one of light and dark backgrounds.
- *Asking the terminal for its background:* it reads stdin, which
  `latti run` hands to the program, and only matters for colours
  outside the sixteen.
- *Wrapping messages to the terminal's width:* it breaks `grep` and
  copying, for no gain on a line-oriented log.
- *User-configurable styles, as stack's `--stack-colors`:* the sixteen
  colours are already the user's, through the theme.
- *Reading `FORCE_COLOR`:* `CLICOLOR_FORCE` and `--color always`
  already cover it.
- *Telling progress from diagnostics by the shape of a line:* the stream
  already says which is which.
- *GHC's `-fdiagnostics-as-json` for the live area:* the stream split is
  enough to keep diagnostics; JSON drops the source snippet, which latti
  would have to draw again, and needs GHC 9.10. It is the input for
  counting diagnostics and showing each once, when that is designed
  (the cargo-like output, Commands above).
- *Showing a dependency's warnings, as cabal does in a serial build:*
  a dependency compiles without them (§12).

### Editing files in place

**Lattice edits the files it reads in place, never reformatting
them.** `.cabal` and `cabal.project` files are edited through a lossless
syntax tree that `latti-parsing`'s own parser produces: every byte
belongs to exactly one token, unchanged parts print byte for byte, new
syntax copies the style of its neighbours, and every result is parsed
again and checked before it is written. This is the `toml_edit` model
that `cargo add` and `uv add` use, not cabal-add's position splicing or
`cabal-fmt`'s reprinting. The API is specified in `latti-parsing/EXACT.md`
and lives there; the grammar builds that tree directly, trivia
(whitespace, newlines, comments, the byte-order mark) are tokens in the
tree, children of the node that spans them, as in rowan, the tree stays
typed, and `readFields` is a projection of it. An item also holds its
indentation and the rest of its last line, so that it can be edited on
its own. That layer covers the fields format only: a field is a name and
a list of lines, names repeat freely and carry no meaning. Exact printing
of a `GenericPackageDescription`, which `add` and `remove` need, is a
separate step built on top of it, undecided with those commands
(TASK-43).

### The session, `latti repl` and the editor helper

The experiments behind this design are at the end of the list. Five
points are undecided (TASK-75), each named in its item below.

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
  built `text`, loses live edits in exactly the case where `text` is
  being edited.
- *Build what is not home, and nothing of what is.* Every unit of the
  session's closure that is not home is built; of each home unit, the
  actions its compile depends on (autogen, preprocessing and the build
  tools it needs) and not its compile. In the action graph (§8): the
  nodes the home units' compile nodes depend on, less the other home
  units' nodes. Whether a home unit's C sources are compiled to objects
  before GHC starts, and how the objects reach it, is undecided
  (TASK-75).
- *No promised units.* cabal configures a unit before its dependencies
  are built with `--promised-dependency`, a waiver of `Setup configure`'s
  check against the installed package db. Lattice has no configure step:
  a unit's provider exists before it is built (§8), so a session needs no
  promise.
- *Unit files.* Per home unit: the GHC options of its configured unit
  (§8), rendered as the component's compile action renders them, without
  what only a build adds (`--make`, the output
  directories, the way suffixes, `-O`, `-j`, `-v`), plus `-working-dir`
  the package directory, against which GHC resolves the relative source
  and include paths; `-this-package-name`, without which a
  `PackageImports` import of a home unit finds nothing; and
  `-hidden-module` for each of a library's `other-modules` and
  `-reexported-module` for each of its `reexported-modules`, so that a
  dependent home unit sees what an installed package would expose.
  `-this-unit-id` is the unit id from the plan and a `-package-id` names each
  direct dependency; GHC resolves one naming a home unit to that unit.
  The package-db stack is the non-home closure's per-unit dbs (§9), never
  a home unit's: GHC would pick the home unit over a built one of the same
  id anyway, and leaving the db out keeps one unit from having two
  definitions in the session. A workspace unit's id has no source hash,
  so the home unit and the built unit have one id. Unit files are written
  to a per-project cache location (undecided: TASK-98), named by digest,
  so two calls give the same arguments byte for byte.
- *One way for the whole session.* Every unit must be compiled the same
  way: a unit given `-prof` or `-dynamic` makes the *other* units fail,
  reading `base`'s interfaces of the wrong way ("mismatched interface
  file profile tag"). `-O`, `-threaded`, `-fexternal-interpreter` and the
  extensions may differ per unit. A plan has one profile (§12), so the
  session checks this rather than arranging it. What a Template Haskell
  splice in one home unit needs of another whose code it runs, compiled
  code and in which way, is undecided (TASK-75).
- *Backpack.* An indefinite unit is a home unit like any other. A home
  unit that instantiates one needs cabal's model in the session: the
  indefinite unit, one definite unit per instantiation (the component
  again, with `-this-component-id` and `-instantiated-with`), and the
  implementing unit, all home; a dependent naming the instantiation as
  `sig[Str=impl:Str]` against the indefinite home unit is refused by GHC.
  That session typechecks with `-fno-code -fwrite-interface`; with object
  code or bytecode GHC 9.12.2 fails (`unknown unit`). So `latti repl`
  refuses a session with an instantiation, naming it. Whether the editor
  helper supports one is undecided (TASK-75): it rests on what HLS does
  with that session.
- *`latti repl [TARGET...]`* builds what the session needs and runs ghci
  with a `-unit @file` per home unit, the first target the active unit.
  GHCi takes the *last* `-unit` as the active one, so latti passes that
  unit last. The prompt sees the active unit's own modules only, not those
  of the home units it depends on, and of the commands `import`,
  evaluation, `:type` and `:reload` work while `:load` and `:module` are
  refused ("not supported (yet) in multi-mode", GHC 9.12.2): to evaluate
  in another component, start `latti repl` on it. With no target, the
  package in the current directory, its library active. On GHC before 9.4
  it loads one component. It is not `latti run ghci`: that is ghci over
  built packages, the project as its users see it, with no component's
  flags, no access to `other-modules`, and no `:reload` of project code.
  uv needs only `run python` because an editable install makes the
  environment the source; in Haskell a built library is a snapshot, which
  is why cabal (`repl`, `exec ghci`) and stack (`ghci`, `exec ghci`) both
  have two commands. Making `run ghci` load source would make ghci a
  special case of `run`; exposing only the flags leaves the build of the
  session's prerequisites to the user, which is cabal's failure mode.
- *The editor helper, `latti ide hie-bios [FILE]`.* A hie-bios `bios`
  program: it reads `HIE_BIOS_ARG`, `HIE_BIOS_OUTPUT` and `HIE_BIOS_DEPS`
  from the environment, so one `hie.yaml` (`cradle: {bios: {shell: "latti
  ide hie-bios"}}`) works under `sh` and `cmd.exe` (§14); without them it
  takes `FILE` and writes to stdout. It writes the session's `-unit @file`
  arguments for every file, so the whole project session is set up on the
  first load, and as dependencies the `.cabal` files, `cabal.project` and
  `latti.lock`. Locking is as in `build` (cargo's `metadata` writes
  `Cargo.lock` too). What it answers when planning fails, so that HLS
  asks again once a `.cabal` file parses, is undecided (TASK-75). Files
  that belong to no component: the `Setup.hs` or `SetupHooks.hs` of a
  Custom or Hooks package gets the Setup unit's compile options,
  interactive; the `Setup.hs` of a Simple or Configure package is an
  error saying Lattice does not use it, since there is no `Cabal` in its
  plan to compile it against (§3); what any other file gets, the session
  or the `latti run ghci` environment, is undecided (TASK-75). HLS asks
  once per session, not per edit, so a session pays for one plan (§8).
- *Experiments (GHC 9.12.2, HLS 2.14.0.0)*, on this repository's
  `latti-parsing` and `cabal-parsing-description` libraries, with unit
  files made by hand from `latti plan --format json`. GHC typechecks the
  two as home units (16 and 5 modules) with `latti-parsing`'s own db off
  the stack, and a change to `latti-parsing` reaches the dependent
  whether its db is on the stack or not. HLS, given a `bios` program that
  writes the two `-unit @file` pairs for any file, calls it once for files
  of both packages, makes one session with both units in place,
  typechecks both in 3.7 s from an empty cache, and reports a renamed
  `latti-parsing` export as an error in `cabal-parsing-description` with
  nothing rebuilt. The way, Backpack and GHCi results are in the items
  above.

## 14. Windows rules

Windows is tier 1 (§1). These are rules for Lattice's own code, and a
Windows CI job runs on every change.

- No symlinks in the store; hard links or copies.
- Short, shallow, hashed store paths (the 260-character limit is real).
- Always pass compiler arguments through response files.
- Spawn processes directly, never through a shell. Append `.exe` on
  lookup. Running a package's `configure` script needs `sh` (§3), and the
  Ninja export runs its commands through the platform shell and its
  generated scripts through `sh` (§13); those are the tools' shells, not
  Lattice's.
- Expect open files to be undeletable and unrenamable; retry on access
  errors (antivirus makes this worse).
- Wrap atomic replace once; use the wrapper everywhere.
- Enable virtual terminal sequences before printing colour.
- Assume a case-insensitive filesystem when mapping module names to paths.
  A module's file is matched by its exact name in the listing of its
  directory, on every platform, so that what a plan finds does not
  depend on whether the file system folds case; a file whose name
  differs only in case is not the module's, and the error says so.
- No dependency on the `unix` package in Lattice itself.
- Worker and hooks communication over stdio pipes, not Unix sockets and
  not inherited descriptors (§3, §10).
- Configuration and cache under the platform's directories: XDG on Unix,
  the known folders on Windows (§13).

### Paths, text and order

These rules hold on every platform. They are here because what they keep
apart is what the platforms disagree on: what a file name is made of,
and how text reaches the operating system.

- **A path is an `OsPath`, never a `FilePath`.** A file name is bytes on
  POSIX and UTF-16 code units on Windows, and neither is a `String`: a
  `FilePath` reaches the file system through the locale's encoding, so
  the same value names a different file, or none, under another locale.
  A rooted path (§8) is a root and segments that are `OsString`s, and
  resolves to an `OsPath`.
- **A path written in a file that machines share is not a path of the
  platform.** A path in a `.cabal` file (§2) or in `latti.lock` (§5) is
  its segments as written, in UTF-8. It becomes an `OsPath` in one
  place, where it is rooted: the bytes themselves on POSIX, and their
  decoding on Windows, where bytes that are not UTF-8 are an error that
  names the path.
- **A file in the fields format is UTF-8 text, and is read as
  `Text`.** A `.cabal` file, a `.buildinfo`, a `cabal.project` and
  `latti.lock` are decoded once, where their bytes are read, and
  everything after that takes `Text`, which is UTF-8 by construction:
  the field layer cannot be handed bytes that are not, so nothing below
  it has a rule for them. Whoever decodes decides what becomes of such
  bytes. Lattice's own readers refuse the file and say where it stops
  being UTF-8 (`Latti.Fields.Decode`); `cabal-parsing-description`,
  which takes what `Cabal-syntax` takes (§7), makes each such byte
  U+FFFD, as cabal's repair does, so the derived index holds what cabal
  reads. The file is read as bytes and decoded, never through
  `Data.Text.IO`, which decodes in the locale's encoding and translates
  line endings. The field layer still reads byte by byte: every
  character the format names is ASCII but the no-break space, and an
  offset and a column count bytes, as cabal counts them. A field or
  section name is lower-cased in the letters `A` to `Z` and nowhere
  else. What the package model keeps of a value is its bytes (§2),
  which are UTF-8 but for a character a Haskell string's escape can
  spell and UTF-8 cannot.

  **Evidence.** Over the Hackage index (local copy dated 2026-11-09),
  one of 202,247 `.cabal` revisions is not UTF-8: `nat` 0.1, of 2008,
  in its `author` field, which cabal reads through its table of patches
  (§2). None of the 7,735,857 field and section names in them has a
  character outside ASCII. Given the same text, `latti-parsing` and
  `Cabal-syntax`'s field parser agree on every one of those revisions,
  on the 11,212 files of the cabal repository and on 700,000 fuzzed
  inputs. On the 200 largest `.cabal` files of the cabal repository
  (1.98 MB), decoding takes 0.13 ms where the field layer takes 17 ms,
  and the field layer executes 1.8% more instructions over the text
  than over a `ByteString`, with the same time in the collector.
- *Rejected:* the field layer over bytes, as `Cabal-syntax`'s is. It
  takes any bytes, and leaves each reader above it a rule for those
  that are not UTF-8: a replacement character in a descriptive field, a
  name lower-cased byte by byte.
- *Rejected:* a check for UTF-8 in front of a parser over bytes. The
  parser's type still takes any bytes, and so does every function below
  it; the check holds only as long as every caller remembers it.
- *Rejected:* repairing a file Lattice reads, as cabal does. A file
  edited in place (§13) is written back from what was read, so the
  repair would change bytes the user did not touch; and a file refused
  now can be accepted later, where one accepted cannot be refused later
  without breaking it.
- *Rejected:* a type of Lattice's own for bytes that are UTF-8. It is
  `Text` made again, without its library.
- *Rejected:* lower-casing a name as Unicode does, or byte by byte as
  Latin-1, which is `Cabal-syntax`'s rule. The first follows the tables
  of the compiler that built Lattice and can change a name's length;
  the second breaks a character outside ASCII apart. No name that
  anything matches has such a character.
- **`FilePath` and `String` appear where a library takes them, and
  nowhere else.** `process` takes a program, its arguments and its
  environment as `String`s, and `Cabal-syntax`'s types hold `FilePath`s.
  The conversion is made in the module that calls the library, by the
  encoding the library applies.
- **A literal is ASCII and made with `unsafeEncodeUtf`.** No
  quasi-quoter: a file name is not a reason for Template Haskell.
- **Text has four types, by what it is.**
  - What a person reads, on the terminal or in a log (a message, a line
    of a process's output): `Text`.
  - What the operating system takes (a program's arguments, the
    environment): `OsString`, like a path.
  - What is written whole to a file or a pipe (the Ninja export, a
    generated module, a response file, JSON): a `ByteString` builder.
  - What means something to Lattice (a name, a hash, a URL, a rule, an
    error): a type of its own, never bare text of any kind. A name read
    from a file is a newtype over its bytes (§2), a closed set is a sum
    type, and an error is a value with one renderer, where it is
    reported.
- **Errors that do not depend on each other accumulate, in a
  `Validation (NonEmpty e)`**, never an `Either [e]`. Reading a file or
  checking a list of things reports everything wrong in one pass, and a
  failure always carries an error, which `Either [e]` does not say.
  `Validation` is not a monad: a step that needs the result of the one
  before is sequenced by hand and stops at its failure, as `Either`
  does, and a single error stays an `Either`. A list that is one error,
  such as a cycle, is a type of its own and not an accumulation. There
  is one `Validation`, `latti-package`'s: a narrowed copy of
  `validation-micro`, vendored so that the package depends on GHC's
  boot libraries only, and widened as its uses need.
- *Rejected:* `validation-micro` as a dependency. In `latti-package` it
  ends "boot libraries only" for sixty lines of code; in `latti` alone
  it makes two `Validation` types, with a conversion wherever a result
  of the package model crosses.
- **No order comes from a map's keys unless the code says so.** The
  order of `OsPath`s is that of the platform's representation, and is
  not the same on every platform. Where the order of what Lattice writes
  or reports matters (an export, the lock, a digest, a list in a
  message), the code that writes it gives the order: it sorts by a
  comparison it names, or it says that it takes the keys' order and why
  that is the order wanted.
- *Rejected:* `Text` for everything that is a `String`. Arguments and
  the environment are no more text than a path is, an export is bytes
  because the paths in it are, and a value with a meaning needs a type
  of its own, which `Text` is no more than `String` is.

## 15. Non-goals

- `latti install` (§1).
- The `detailed-0.9` test-suite interface (§2).
- Docker and nix integration in the stack sense. Do not fight nix (respect
  an externally provided GHC, support `--offline`); do not embed it.
- Compatibility with `dist-newstyle` or cabal's store layout. Stronger:
  there is no per-project build directory at all (§9).
- A new package manifest format (§2). Lattice adds no manifest fields
  (no `default-run`, §13).
- A template marketplace for `latti new`.
- A `Setup.hs` that is not Cabal's `defaultMain` or `defaultMainWithHooks`
  (§3, the Setup contract). Allowed on paper, with few exceptions if any
  on Hackage, and not supported by cabal-install in practice either.
- `build-type: Make` (one package on Hackage, §3).
- Scripts, meaning `cabal run script.hs` with a `{- cabal: -}` header
  block. `latti run runghc Foo.hs` inside a project, with `--with pkg`
  for an ad hoc dependency, covers the use.
- External HTTP programs (`curl`, `wget`, `powershell`) and the
  `http-transport` setting, and with them proxy authentication beyond
  Basic: NTLM, Kerberos, SPNEGO (§5). A local forwarding proxy covers it.
- Ninja as the build engine. `latti plan --format ninja` (§13) is an
  export, an oracle for the executor and the way latti bootstraps, and
  that is all. Ninja's rebuilder is modification times with `restat`,
  which gives early cutoff per file, but it has no content-addressed
  store, no action-keyed cache across checkouts and no remote cache,
  which are §9 and §11.
- Build tools bundled as `latti` subcommands, such as `latti hsc2hs`. Go
  ships `cgo` as `go tool cgo` because the Go distribution is its own
  toolchain; Lattice's toolchain is GHC, provided separately (§10). A
  bundled tool would break the export rule that no latti helper appears
  in a command (§13), so the bootstrap export would need latti to build
  latti. It would also have no version for `build-tool-depends` to
  resolve against, and its identity in action digests would change with
  every latti release (§9). And it would help only latti users. If
  Lattice comes to maintain a replacement for an unmaintained tool
  (`hsc2hs`, `c2hs`, …), the replacement is its own package, published
  with its own version and built into the store on first use (cargo's
  `bindgen` and `cc` are crates for the same reason). This is about
  tools a package's build runs; Lattice's own GHC-side helpers, which no
  package names, are §10's (the dependency plugin is bundled as source
  there). Splitting `hsc2hs`'s generate-compile-run pipeline into
  separate actions is an action-graph question (§8), independent of who
  ships the tool. To run a tool by hand, `latti run hsc2hs …` puts build
  tools on the PATH (§13).
- Build-time warnings about Cabal compatibility. Publishing to Hackage
  is deprioritised entirely; when it arrives, it is also the place where
  developers are told about compatibility problems with Cabal, such as an
  `other-modules` list that cabal would reject. Consequence, accepted: a
  package authored with Lattice may be unbuildable by cabal until the
  author publishes or runs that check, which matters in teams where some
  members use cabal.

**Deferred, not cut.** `foreign-library`; native Hooks (`latti-hooks`,
§3); cross-compilation and non-native backends (the toolchain abstraction
keeps them possible); Lattice installing GHC
itself;
hpack; a native project file; snapshots; remote cache and remote
execution; the items in §5's "reopen when" table.

## References

- *Build Systems à la Carte* (ICFP 2018) and *Build Systems à la Carte:
  Theory and Practice* (JFP 2020); reference implementation
  `snowleopard/build`. Sibling checkout `../build-systems-a-la-carte`.
- *Incremental computation, build systems, and inspectable graphs*
  (write-up, 2026-10-14), §8.
- Buck2 documentation on target graph, analysis, action graph, providers
  and dynamic outputs.
- MercuryTechnologies/ghc-persistent-worker.
- obsidiansystems/sandstone and obsidiansystems/cargo-dyndrv: builds
  whose actions are Nix derivations written by a dynamic derivation, one
  per Haskell module and one per unit of cargo's build graph (§10, §11).
- GHC MR !11994 (module dependency graph as JSON) as an out-of-tree
  frontend plugin. Sibling checkout `../ghc-make-deps`; experiments in
  `../ghc-deps`.
- Well-Typed, *An introduction to Cabal Hooks for package authors* (2025);
  Haskell Foundation tech proposal 060, *Replacing the Cabal Custom build
  type*.
- *Command Line Interface Guidelines*, <https://clig.dev> (§13).
- Jeff Dickey, *12 Factor CLI Apps* (2018),
  <https://jdxcode.medium.com/12-factor-cli-apps-dd3c227a0e46> (§13).
- uv (cache and `uv run` semantics, `--with` overlays, `exclude-newer`),
  cargo (lock file, dev-dependencies, `[patch]`, resolver v2 lesson,
  `Unit`/`CompilationFiles`), Go (build cache and trimming, `-n`), pnpm
  (content-addressed store with hard links), nix (per-package dbs,
  fixed-output derivations).
