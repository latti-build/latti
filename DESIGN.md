# Lattice design

Lattice is a build system for Haskell, intended to replace cabal and stack for
the typical developer workflow. The command-line tool is `latti`. Both names
are working titles.

This document is the authoritative statement of what Lattice is and why.
`CLAUDE.md` covers how to work in the repository; `PLAN.md` holds the order
of implementation. Inspirations, in order of how much they have shaped the
design: Buck2, uv, cargo. The theory follows *Build Systems à la Carte*
(Mokhov, Mitchell, Peyton Jones; ICFP 2018 and JFP 2020).

**How to read it.** Each section states the design: the model first, the
details after. Every feature of the design carries one of four statuses.
**Implemented** means the `latti` package does it as this document
describes, and it works. **Partial** means its design is complete and the
`latti` package does part of it as described; the item says what is built
and what is missing, with a pointer to `PLAN.md` or §17. It is used only
where one feature would otherwise be split into fragments that break up a
single idea; where the parts read naturally as separate items, they are
separate items, implemented and planned. **Planned** means it is not
built, and its design is complete and coherent: it can be implemented
without settling another question first. **Open** means it is proposed
and has no complete design: it depends on an unsettled question, has
alternatives to choose between, or is a sketch. The open questions are
collected in §16, in priority order, each classified as a one-way or a
two-way door; an item elsewhere that depends on one points to it.
Implemented, partial and planned items are the current answer: they are
not changed without a reason recorded here.
Alternatives considered and turned down appear as *Rejected*, with the
reason, so that they are not proposed again by accident.

Rules, constraints and principles carry no status: §1's principles, the
Setup contract (§3), the Windows rules (§14) and the non-goals (§15) hold
whether or not the code honours them. Where the `latti` package does not
yet honour one, or does something other than a section describes, §17
says what it does instead; §1 to §15 state the design only. The section
numbers are stable: `PLAN.md`, the package READMEs, the code and the
website refer to them.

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
- **Workspace package**: a package listed in the project's `packages:` field
  (§4). Its components are the top-level targets. Everything else the build
  needs is a **dependency**. Whether a by-name or repository entry in
  `packages:` is a workspace package in every respect is open (§16, item 6).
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

- **Implemented.** Lattice builds cabal packages, meaning packages
  described by a `.cabal` file.
- Lattice builds them **without using the Cabal library**, meaning the
  `Cabal` build library and the `Setup.hs` interface. §7 lists the places
  Cabal code is involved and the rules that confine it; §17 says what the
  `latti` package does instead.
- **Open.** Lattice builds stack projects. Lower priority than cabal
  packages.
- **Implemented.** Lattice fetches packages from Hackage (§5).
- **Planned.** Lattice fetches snapshots from Stackage (§5).

### What Lattice is

- Lattice is a **build system, not a package manager**. There is no
  `latti install` (§15). Running a Hackage tool without installing it,
  `latti tool run` (the `uvx` analogue), is in scope but its design is
  still open (§13).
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

- **Implemented.** The `.cabal` file is the package manifest. No new
  manifest format, and no new manifest fields (§15).
- **Implemented.** Every component kind is a build target: library,
  sublibraries (with visibility), executables, test suites
  (`exitcode-stdio-1.0`), benchmarks.
- **Planned.** Depending on another package's public sublibrary: the
  solver does not resolve one.
- `foreign-library` is deferred, not designed out (§15).
- **Implemented.** `hsc2hs`, C sources, `extra-libraries`, CPP, Template
  Haskell, and `build-tool-depends` (alex, happy, …) are supported. Build
  tools are built from Hackage like any other dependency, resolved in their
  own namespace (§5), and put on the PATH of the build that needs them.
- **Implemented.** `pkgconfig-depends`: the library's flags come from
  `pkg-config` (`Latti.Provider`), and the names enter the unit id (§8).
  No fixture exercises it.
- **Implemented.** `c2hs`: it comes from Hackage as a build tool, and the
  C source it writes for a module's C wrappers is compiled and linked like
  `hsc2hs`'s (§8).
- **Implemented.** `mixins` for renaming and hiding.
- **Implemented.** **Backpack signatures are supported.** The one thing
  this requires of every other part: the identity of a build target and of
  a store entry is a *unit*, a component together with its instantiation,
  never a bare package or component (§9). The `backpack` fixture builds and
  runs a signature, an implementation and an instantiating executable
  (`latti-projects`); a session over an indefinite unit is open (§13).
- **Open.** hpack (`package.yaml`) is read natively when stack support
  arrives, since most stack projects have no `.cabal` file checked in.

**Rationale.** Nearly every `.cabal` feature is in use on Hackage. The
exceptions worth cutting are the `detailed-0.9` test interface, which is
dead in practice, and (initially) foreign libraries.

### The package model

**Partial.** Lattice reads a `.cabal` file into a package model of its
own: the fields Lattice acts on, and nothing else. `latti-package` has
the model and its parser for every field of the table below, with each
component's fields in guarded blocks, the configuring of a component, a
Configure package's `.buildinfo` and the unknown-field warning. `latti`
reads every `.cabal` and `.buildinfo` file it plans with into it,
warning about a workspace package's unknown fields, and relaxes it for
`allow-newer:`; resolution, the lock and the planner read it (§5): the
solver reads a release's conversion at the solver's boundary where the
derived index has no stored form (§7), and a package's namespaces, its
edges and the plan's units come from the package configured. Not built:
an analysis of a configured unit that reads the configured component;
the inherited analysis reads it rendered as the description
`finalizePD` makes (§17). The model reads every revision in the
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
  descriptive field is UTF-8, as cabal reads it: a byte that starts no
  well-formed UTF-8 sequence is U+FFFD. A `license` is kept as written
  and read where the registration record is made, as cabal reads it. A
  version range is kept as written (`^>=` is not expanded), because
  `allow-newer:` (§4) relaxes by the form of the bound. A language and
  an extension are names, which Lattice turns into `-X` flags: there is
  no table of known extensions to fall behind the compiler's, and a name
  GHC does not know is GHC's error.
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
  removes the conversion and is later work. Whether the derived index
  stores the model is open (§16, item 18).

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
  model refuses 26 and reads the others as they were written, which for
  18 is not what cabal reads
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
| `Hooks` | natively, the package's hooks run through `latti-hooks` (open, below); **Setup mode** without `latti-hooks` |
| `Custom` | **Setup mode**: compile the package's `Setup.hs` against the Cabal library, then drive it through the `Setup` command-line interface (configure, build, copy, register), one component at a time where the Setup's Cabal allows it (the Setup contract, below) |
| `Make` | not supported (§15) |

Each build type's status is given in its subsection.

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

**Implemented.** Lattice drives the compiler itself, with a static target
graph and no configure step (§8, §10). A dependency compiles per
component. Many Simple-equivalent packages ship a `Setup.hs`; Lattice
ignores it, as cabal-install's in-library path does.

**Planned.** A workspace package compiles per module (§8, §10). §17 says
what the `latti` package does instead.

### Configure: a Simple package plus one action

**Partial.** Lattice compiles nothing for a Configure package's build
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
Built: the action, through Cabal's `runConfigureScript`, with the
`.buildinfo` read into build fields of the package model, rendered as
Cabal's hooked build info and merged by Cabal's merge into the main
library and the executables of the description the planner made (§17);
the `configure` fixture and `network` in latti's own closure build this
way. Missing: the script runs once per unit, the main library's and each
executable's, rather than once per package, and also while the graph is
made; it is not given the closure's include and library directories; and
the `.buildinfo` reaches dependents through the registered record only,
not through the provider (§8; §17).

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

- **Implemented.** Lattice assumes `Setup.hs` is Cabal's main and accepts
  the command line of the Cabal in its setup closure: `--cid`,
  `--dependency`, `--exact-configuration`, `--package-db`, `--builddir`,
  component targets. A Setup that is not Cabal's is not supported (§15).
  cabal-install does not support one in practice either, so nothing in use
  is lost.
- **Implemented.** Lattice passes the component id and the dependency
  unit ids into `Setup configure`, so unit identity and store keys remain
  Lattice's.
- **Implemented.** Cabal itself is an ordinary dependency, built from
  source and recorded in the lock in the Setup's namespace (§5, §7).
  Lattice defaults to the version shipped with the GHC in use and honours
  `setup-depends`.
- **The install location is the contract; the build directory is not.**
  Lattice reads a Setup-mode unit's outputs only from what `copy` and
  `register` produce in the directories Lattice passed in. It never looks
  inside Setup's build directory, so it never has to guess as `list-bin`
  does. A Setup-mode unit's test suite or benchmark, which `copy` never
  installs, is run from its Setup's `build/<name>/<name>`.
- **Planned. Per component.** When the Cabal in the setup closure is 2.0
  or newer, the first with component targets and `--cid`, each component
  of a Custom package is a unit of its own, configured, built, copied and
  registered by its own Setup invocations. The actions stay opaque, but
  there is one per component rather than one per package, so store keys
  (§9), providers (§8) and target patterns (§13) see components, as they
  do for every other build type, and a Custom package's test suite is an
  action of its own. With an older Cabal the whole package is one unit.
  Since `custom-setup` is required (below), the version is in the lock and
  the choice is deterministic. Hooks that reach across components at
  configure time (`cabal-doctest` writes a module for the test suite from
  the library's configuration) are to be exercised before this is relied
  on (§16, item 8); the fallback for such a package is per-package Setup
  mode. §17 says what the `latti` package does instead.
- **Planned.** Setup mode is intended for packages built into the store. A
  workspace package may use it, with a warning naming the package and the
  build type, because it loses per-module builds, the worker and the watch
  loop.

### `custom-setup` is required

**Implemented.** A Custom or Hooks package without a `custom-setup`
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

**Implemented.** Lattice builds a package whatever `cabal-version` it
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

**Implemented. Setup mode for Hooks packages.** Without `latti-hooks`,
Lattice generates a one-line `Setup.hs` calling `defaultMainWithSetupHooks
setupHooks`, compiles it with `SetupHooks.hs` against the declared
`setup-depends` plus the closure's `Cabal`, and runs it exactly like a
Custom Setup, so the whole build is an external process. The `hooks`
fixture under `latti/test/projects` builds this way, with `Cabal-hooks` as
a setup dependency.

The closure's `Cabal` is the one generated setup dependency Lattice adds:
a Hooks package has no `Setup.hs`, the driver generates one, and that
generated code imports `Distribution.Simple` from `Cabal`. The package's
`setup-depends` names `Cabal-hooks`, which brings `Cabal` into the closure
only transitively. So the driver takes the `Cabal` unit already in the
setup closure and adds it to the Setup compile's package flags. That is a
dependency of code Lattice wrote, not a guess about the author's; no
`Cabal` in the closure means `Cabal-hooks` is missing from
`setup-depends`, and the error says so.

**Open. `latti-hooks`.** The Hooks protocol as Cabal 3.17 defines it: the
build tool compiles a hooks executable from the package's `SetupHooks.hs`
against `Cabal-hooks` (which links `Cabal`), and runs it once per hook
call with two pipes and a hook name, exchanging `Data.Binary` encodings of
Cabal's own records (`LocalBuildInfo`, `ConfigFlags`, `Component`,
`TargetInfo`), with no schema and a handshake that compares MD5 structure
hashes of those records. cabal-install speaks it in-library when the
hashes match its own Cabal and falls back to a Setup executable otherwise.
A build tool that does not link the same Cabal cannot speak it at all.
Lattice therefore owns the wire:

- `latti-hooks-protocol`: Lattice's wire types for the nine hooks (version;
  pre- and post-configure package; pre-configure component; pre-build
  rules, run rule dependencies, run rule; post-build component; install
  component), a hand-written JSON codec and an explicit protocol version.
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
  programs and its dependencies' providers (the projection `Latti.Provider`
  makes, §8 and §17, moves here) and translates the answers back. Cabal's
  records never leave this process; when Cabal changes them, only the
  shim changes.
- Transport: one process per unit build, requests and responses with ids
  over stdin and stdout; not one process per call, and no inherited
  descriptors (§14).
- Rule commands stay opaque: a static-pointer key plus the argument bytes,
  valid only for the executable that produced them, so the rule graph is
  keyed by that executable's hash. Lattice schedules the graph as ordinary
  actions (§8); the shim only runs commands.
- Configure, build, copy and register are not in the protocol; they are
  Lattice's. A Hooks package is a Simple package plus callbacks, and only
  the component diff and the pre-build rules change what is built. With
  `latti-hooks`, "runs as an external process" is true of the hooks, not of
  the build.

Nothing is built until a Hooks package appears in a real plan. Two things
are open before it is: where the shim comes from and how it is locked (§16,
item 3), and when the hooks executable runs relative to analysis (§16,
item 4).

## 4. Project model

### The project

A project is a set of packages of three kinds: **path** (a directory or
`.cabal` file), **remote** (git, URL, tarball) and **by name only**
(resolved from a package source). A solver fills in everything else from
the project's package sources (§5). Configuration is therefore not purely
constraint-based.

- **Implemented.** Path and by-name packages.
- **Planned.** Remote packages: git and tarball URLs.
- **Implemented.** A project need not contain a package. A project file
  listing only named packages is valid, and `latti run ghci` inside it
  sees those packages.
- **Implemented.** No project file and a single `.cabal` file in the
  directory means a one-package project.

### The project file

**Implemented. The project file is `cabal.project`, taken as a starting
point only.** Lattice does not try to respect cabal-install's intent for
the file. It reads the fields below with the semantics given here and
nothing else. Every field is top-level; a section of any kind is an error.
A native format may replace it later (§15, deferred).

**Implemented.** A field not read is an error naming the field, not a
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
  - **Implemented.** A path to a directory holding a `.cabal` file, or to
    the `.cabal` file itself.
  - **Implemented.** `hackage:NAME`, a package by name from the index
    (replaces `extra-packages`), and `hackage:NAME@VERSION` to pin it to
    a version.
  - **Planned.** `git+https://HOST/REPO@REF#subdirectory=PATH`, with
    `@REF` optional (default branch) and the fragment optional (repository
    root); replaces `source-repository-package`.
  - **Planned.** `https://…/NAME-VERSION.tar.gz`, a source tarball.
  - **Open.** Globs in paths, as cabal allows (§16, item 12).
- **Implemented. `with-compiler:`** selects the toolchain (§10), given
  once; `-w` on the command line overrides it.
- **Implemented. `constraints:` and `allow-newer:`**, with cabal-install's
  syntax and meaning: `constraints:` adds version and flag constraints to
  the solve (§5), and `allow-newer:` drops the upper bounds it names
  (`all`, `none`, `DEP`, `PKG:DEP`, `*:DEP`, `PKG:^DEP`).
- **Planned. `dependencies:`** (experimental). The project is treated as a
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
  Cabal's `optional-packages` field is not read. Whether the shadowing
  also applies in the setup and tool namespaces is open (§16, item 15).
- **Open. Fields to add later:** `allow-older:`, and the field narrowing
  the platforms the lock covers (§5; §16, item 2).
- **Open.** Snapshots are sets of packages, not dependencies, so they do
  not belong in `dependencies:`. Naming a snapshot as a package source
  needs its own field, to be designed when snapshot support arrives (§16,
  item 12).

*Rejected:* reading `import`, `repository` stanzas, `tests`, `benchmarks`,
per-package `flags` and `ghc-options`, `cabal.project.freeze` and
`cabal.project.local`, and the special reading of a Stackage
`cabal.config` import. Any of these may return as the field set grows,
with semantics decided then.

## 5. Dependency resolution and the lock file

### Package sources

**Planned.** Packages come from an ordered list of *package sources*: the
project's `packages:` entries, then its `dependencies:` entries in order
(§4), then any snapshots, then the Hackage index. A name resolves to
candidates from the first source that has it, so a package listed in
`packages:` or `dependencies:` **shadows** a snapshot package of the same
name, and a snapshot package
shadows the index. This is stack's model, cargo's `[patch]` and uv's
first-match index strategy.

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

**Implemented. The Hackage index.** Hackage support means the incremental
`01-index.tar` fetch, metadata revisions, tarball hash verification, and
`index-state` for reproducibility.

**Implemented. The index is verified with hackage-security.** `latti
update` fetches the index through the TUF client, which checks the
repository's metadata against the hackage.haskell.org root keys
cabal-install ships, three signatures of six, and a tarball fetched from
the repository is checked against the length and hash the verified index
gives. The hashes a lock copies from the index (`latti.lock`, below) are
therefore verified ones.

**Open. Preferred and deprecated versions.** The index reader parses the
index's `preferred-versions` files; the solver does not consult them, so a
deprecated version is chosen like any other. Whether Lattice honours them
is open (§16, item 16).

### The solver

**Implemented.** Lattice has its own solver, **PubGrub**, extended for
automatic flags and conditional dependencies; uv's implementation over
multiple indexes is the closest reference. Automatic flags are decision
variables: a flag is a pseudo-package with two versions whose dependencies
are the branch's dependencies. PubGrub's incompatibility explanations
become the text of resolution errors, and of `latti why`, which is open
(§13).

**Implemented. One solve per namespace, linked by preference.** The solver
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
  newest; a preference is the provider's choice of value, never an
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
  the first open question (§16, item 1).

### Universal resolution

**Partial.** One resolution covers every declared platform. The design is
chosen to be cheap to revisit; what would reopen each part is in the table
below. The solver resolves for one platform at a time; universal
resolution passes the declared platforms to the same reduction. Built:
the reduction for one platform, the one latti runs on, and the lock's
`platforms` header, which declares it and which planning from the lock
checks. Missing: more than one declared platform, and with it the union
over platform conditionals, buildability on each platform as a constraint
and the error naming the conditional (§17; `PLAN.md`, M3).

- **One resolution covers every declared platform:** within a namespace,
  one version per package, one assignment of automatic flags, one compiler
  version. Platform conditionals (`os()`, `arch()`) resolve as the union
  of their dependencies; `impl()` is evaluated against the one compiler. A
  version that is not buildable on a declared platform is rejected like a
  version whose bounds do not fit, so a dependency on `unix` fails at lock
  time, naming the package and the platform, rather than at build time on
  a Windows machine.
- **No forking.** Where platforms ask for incompatible versions, resolution
  fails with an error naming the conditional. uv forks the resolution on
  disjoint environment markers; Hackage gives no reason to (evidence
  below).
- **Open. Declared platforms** default to Linux, macOS and Windows on
  x86_64 and AArch64. A project-file field narrows the set, as uv's
  `environments` does. The field does not exist, and with the default set
  a project that reaches `unix` unconditionally could not lock; the field
  and the default are to be settled together, before universal resolution
  lands (§16, item 2).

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

**Implemented.** `latti.lock` is generated automatically and is meant to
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
  outright. Implemented as `Latti.Lock`, with `Cabal-syntax`'s types for
  names, versions and flags (§7).

**Implemented. The lock is authoritative.** With a lock, Lattice does not
solve: the resolved plan is built from the lock alone. The edges are
recovered from the pinned `.cabal` files, configured with the locked
flags for the compiler and platform (§2), as the solver itself forms
them. The
solver runs only when there is no lock, or when the lock does not fit
(below). On the `latti-projects` fixtures (Backpack, Custom and Hooks
setups included), the plan built from the lock (`Latti.LockedPlan`) has
the solver's unit ids: each fixture, planned again from its lock with
`--locked`, finds the solver's build up to date. Both paths sort each
package's dependency lists, since the solver's order is an accident of its
search and the configure arguments of a `Setup` build follow it.

**Implemented. With a lock, planning reads only what the lock pins.**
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
reads no index when its lock satisfies the project. Implemented as
`Latti.IndexByVersion`: every version in the index with the tar block
and timestamp of each revision, sorted by version in a file beside the
index cache, made from the cache by `latti update` or by the first
planning that finds it missing or behind; without it, the whole index is
read.

**Implemented. A lock that does not fit the project is solved around**, as
cargo and uv do. Planning from the lock names each mismatch (a dependency
with no locked or installed package, an automatic flag with no value,
another compiler, a platform the lock does not cover), and the solver then
runs with every locked package *held*: allowed only its locked version,
from source, with its locked automatic flags. When it finds no plan, the
held packages in its conflict set are released and it runs again, until
it finds a plan or the conflict set holds no held package, in which case
no change to the lock would help and the solver's error stands. A
released package is tried at its locked version first all the same, because a
conflict set names the packages on the path to a conflict as well as
those in it. That ordering is the only preference in the design, and it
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
wrong. Implemented as `Latti.Solve.resolveAroundLock`. `latti-projects`
checks it on `with-split`: adding `splitmix` adds one entry and moves
nothing, and tightening `split`'s bound moves `split` only. Not in the
suite: requiring a newer `splitmix` releases `splitmix` alone and keeps
`random` at its locked version although a newer one is in the index. The
pin check passing a package
that left the workspace is in `latti`'s `lock` suite.

**Implemented. The lock's index state is any instant up to the newest
entry.** Planning reads the index as of the lock's `index-state`, which
need not be the timestamp of an entry: an instant between two entries
means the earlier one, and the lock keeps the value as written, as uv's
lock keeps the `exclude-newer` it was given. An instant past the newest
entry of the local index is refused, naming both and asking for `latti
update`: those entries are not on this machine yet, and planning at an
older state would build something other than the lock describes. Both
rules are cabal-install's for `index-state`. A state written by hand,
such as a project's upstream `index-state` carried into a lock
(`harness/`), then works unchanged. Implemented in
`Latti.Orchestration.planProject`; `latti-projects` checks both cases on
`backpack`.

**Implemented. The tarball is checked against the lock.** Before a package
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

**Planned. HTTP is in-process.** Lattice fetches the index, tarballs and
URL sources with one HTTP client in its own process, `http-client` with
`http-client-tls`, and runs no external program to do it. There is no
`http-transport` setting. §17 says what the `latti` package does instead.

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

- **Implemented.** `latti update` refreshes the index (§13).
- **Open.** `latti upgrade` moves locked versions (§13).

## 6. Tests and benchmarks

**Implemented.**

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

1. **Partial. `cabal-parsing-description` depends on `Cabal-syntax`**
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
   - **Implemented.** `build-depends`, the module lists, the extension
     lists and the option lists are parsed from the bytes, into
     `Cabal-syntax`'s types, 20 to 40 times faster than the Parsec
     parsers and 1.9 times faster end to end on the same sample. Each parser takes the syntax
     that means the same at the file's `cabal-version` and raises no
     warning, and leaves the rest to `Cabal-syntax`'s grammar, so the
     result is identical on every revision in the index.
   - **Partial.** The parser of the package model (§2): Lattice's own
     table of fields for each stanza, which makes the model from the
     field tree and parses the model's fields and no others, with value
     parsers of its own over the bytes. `latti-package` has it for
     every field of §2's table (§2 says what is missing), at under a
     third of the time of `cabal-parsing-description`'s full
     description; `latti` reads every `.cabal` file it plans with by
     it, and `latti update` still stores `pubgrub-cabal`'s reduction of
     `cabal-parsing-description`'s reading in the derived index (§16,
     item 18), the one place `latti` parses one with `Cabal-syntax`
     (§17). No field left to
     `Cabal-syntax` holds many bytes: what remains of the time is its
     header grammar, each stanza's grammar walking all of its fields,
     and Parsec over many small values, so the gain is in the tables,
     not in more value parsers beside its grammar. `Cabal-syntax` is then the oracle and
     a dependency of the differential test alone: the test compares
     the model with the same projection of `Cabal-syntax`'s
     `GenericPackageDescription`, over every revision in the index.
     Where the two disagree, accepting more than cabal is never a
     problem; accepting less, or reading a value differently, is a bug,
     but for a path outside the package, which §2 refuses.
   - *Rejected:* fixing the cost upstream. Specialising `Cabal-syntax`'s
     parsers would help, but leaves the `Char` stream and the `String`
     results, and arrives with a `Cabal-syntax` release. *Rejected:* a
     new `FieldGrammar` interpretation on a faster parser. The grammar
     reaches its value parsers through the `Parsec` class, at Parsec's
     own monad, so the engine cannot be swapped from outside.
2. **The `Cabal` library is a dependency of Setup executables and of
   `latti-hooks`, and nothing else.** Lattice never links it; `latti`
   links `latti-hooks-protocol`, which does not depend on it (§3).
   - **Implemented.** `Cabal` is built from source as a dependency of the
     Setup executable of a Custom or Hooks package, resolved in the
     Setup's namespace and recorded in the lock (§3, §5).
   - **Planned.** It is built into the store like any dependency (§9).
   - **Open.** `latti-hooks` is built against it there once per Cabal
     version (§3; §16, item 3).
   - §17 says what the `latti` package does instead: it contains and runs
     Cabal's build code as source.
3. **Implemented. `latti-hackage` depends on `Cabal-syntax` for types
   only.** Its derived index stores `pubgrub-cabal`'s `StoredRelease`,
   which is made of `Cabal-syntax` types (names, versions, ranges,
   conditions), and its codec has to name them. It parses nothing: every
   `.cabal` it stores is parsed by `cabal-parsing-description`, through
   `latti`. They are the solver's types, which the package model is
   converted to at the solver's boundary (§2).

## 8. Target graph and build graph

**Implemented.** Lattice adopts Buck2's distinction between a *target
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
`hs-source-dirs`). One exception: a Hooks unit's pre-configure component
hook (§3) may add generated modules. The diff is settled before the unit's
module graph is extracted and is confined to the unit, so it is a dynamic
output in the sense below, not a new kind of edge.

What the static target graph enables:

- Query commands with no compiler run. Buck2's separate queries over
  target and action graphs map to a target-level `tree` and an
  action-level `plan` (§13).
  - **Implemented.** The dry-run plan, target patterns and `latti plan`.
  - **Open.** `latti tree`, `latti why pkg`, the flags an editor needs
    (§13), and the target-level record other tools read (below).
- Target patterns (`pkg:test:foo`, or `foo` meaning any executable so
  named) resolve by lookup.
- **Planned.** Buck2's execution-platform versus target-platform split
  covers cross-compilation and Lattice's GHC-side helpers (§10): the
  dependency plugin, the persistent worker, Setup executables and `alex`
  run on the execution platform; libraries build for the target platform.

**Planned.** The *unconfigured* target graph is planning's first stage
(below): the workspace packages and their package models, with every
guard unresolved (§2). It answers "what packages are in this workspace"
without solving and without a compiler, for `latti add` and `latti new`.

**Planned. A configured unit is data, and commands are rendered from
it.** Beside its identity (above) it holds its modules, exposed, other
and generated, and its signatures; its source directories; its language
and extensions; its options for each tool, and its C and other sources
with theirs; its edges to other units, and its build tools. Every path
is rooted (below) and nothing is rendered: a command line is made from
the unit in one place, its analysis, and nothing recovers an option from
a command. It has three readers. The unit's analysis renders its
actions' commands from it. The session (§13) renders its unit files from
the same options, so that the editor and the build cannot disagree. And
the target-level record, next, is its rendering for other tools. §17
says what the `latti` package has in its place.

**Open. The target-level record** is what a tool other than latti reads
of a plan (§16, item 19). Per configured unit it holds the unit as
above, the inventory of its sources (which module has a preprocessor
source, the main file, the `.hs-boot` files: the planning queries of the
unit's analysis, below) and its provider. It holds no action: the
actions are `latti plan`'s (§13), joined to it by unit id, so that a
tool with rules of its own for Haskell takes the units from the record
and, from the plan, only the actions it has no rule for: a configure
script, a Setup phase, a Hooks rule, a preprocessor. Buck2 has the two
levels as `cquery` and `aquery`, and a third, `uquery`, over targets
whose `select()`s are unresolved, which here is the unconfigured graph.
`cargo metadata` is what rust-analyzer and Buck2's `reindeer` read, and
`go list -json` what gopls reads. cabal's `plan.json` names the units
and where they are built, without their modules or options, so
`cabal-buck2` links cabal-install to read its plan, and haskell.nix
derives again what Cabal would run. Open: the schema and its version,
and the command that prints it.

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
usual ones; a Hooks unit's yields the rule actions its hooks executable
reports, in front of the compiles that consume their outputs.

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

**Implemented. Sources are read-only inputs; build directories hold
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
share one unpacked tree between projects. `latti-projects` checks both
halves: the plan before and after a build is the same, and a build with
the project's and the dependencies' source trees read-only succeeds. No
fixture has a shipped `dist/`, so that case is untested. *Rejected:*
cabal-install's search of the build and autogen directories for sources,
which makes the graph depend on whether a build ran and takes a stale
output for a source; moving a shipped `dist/` into the build directory,
as cabal-install does, which puts sources among outputs.

**Open. Programs that run before the graph exists.** A test suite's
`test-code-generators`, whose output lists module names, and a Hooks
unit's rules (§3) produce nodes, not edges, so they run at analysis time.
That makes analysis of those units depend on a built program, which the
rule that analysis is a pure function of plan and providers (below) does
not cover. With planning in the engine (below) it is a planning task
that fetches an action's output; when each program runs is open (§16,
item 4).

### Analysis yields a provider; there is no configure step

**Implemented.** Buck2's analysis of a target is a pure function of the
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

**Implemented. A unit id is short, and the same on every platform.** It
is `<package id>[-<component>]-<hash>`: the package id and the
component (`-l-NAME`, `-e-NAME` and so on, nothing for the main library)
for people to read, and the first 16 hex digits (64 bits) of the
SHA-256 of the configured unit's inputs, which cover both. The inputs
name the unit's `pkgconfig-depends` without the versions the machine
has: a system library's version is a fact of the machine, an input of
the actions that use it (§9, §10), and nothing compiles it into code,
where a boot package's unit id, which the inputs keep, is in every
symbol GHC generates (§17, "Self-hosting"). A Backpack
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

**Planned. A provider's files are artifacts.** Its files and directories
are artifacts (below): outputs of the unit's own nodes, or for a
pre-installed unit files of the installation, never paths a dependent
works out. Where a provider has to carry an artifact instead of a value,
it is the build-script shape, and it is confined: a Configure unit's
provider holds the `.buildinfo` its configure action writes, and the
register action takes the provider and that artifact; a Setup-mode unit's
provider holds the registration file `Setup register` emits (its
directories remain Lattice's, since Lattice passes them in, §3). §17
says what the `latti` package does instead.

### What a dependent reads of a unit

**Partial.** A unit offers its dependents four things, each with its
own producer, and a dependent's node reads the ones it uses. Built:
every node but a workspace module's compile, which is no node of its
own until a workspace component compiles per module (§10): the
component's one `--make` reads the stamp of every unit of its closure,
as a dependency's does (§17).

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
  imports, the orphan modules it lists among them.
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

**Implemented. A component's closure is one node.** What a node takes of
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

**Implemented.** The analysis of a configured unit yields its actions as a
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

**Partial. Planning is tasks in the engine, in four stages.** Built: the
reading of the first stage, the project file and the workspace `.cabal`
files, as tasks. Missing: every other stage, and the traces and kept
values (§11, "Planning tasks"; §17). Planning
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
  needs no trace; where it is kept is open (§16, item 18).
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
  take a few hundred milliseconds (§17 says what the `latti` package
  takes).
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

- **Implemented. Edges are paths.** A node's inputs and outputs are paths,
  and the graph is the producer-of-path relation over them, which is
  Ninja's and Buck2's shape and what the export (§13) proved complete. A
  symbolic `Value` applicative would be a second edge language saying the
  same thing.
- **Partial. Paths are rooted.** A path is a root and a relative path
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
  `OsPath` (§14, *Paths, text and order*). Built: the path type
  (`Latti.Path`), which the graph constructor and the export hold, the
  export rendering each root once. Missing: the analysis making rooted
  paths itself, in place of the export rooting each absolute path by
  the deepest root it lies under; the rest of `Latti.*` holds
  `FilePath`s past the boundary (§17; `PLAN.md`, "Rooted paths in the
  rest of `Latti.*`").
- **Partial. The analysis declares artifacts.** A unit's analysis makes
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
  than assumed. The wiring remains paths: an artifact *is* the path,
  minted by its producer instead of recomputed by its consumer. An
  analysis is one unit's, and an artifact is good in the analysis that
  made it: what a unit hands its dependents is the paths of artifacts
  its own actions write, and a dependent's analysis makes its artifacts
  of those. A file under another unit's directory that the unit does
  not hand over is refused as a source under outputs is. Each artifact's
  path is resolved once, and every node that names the artifact holds
  that one value. Built:
  the eDSL (`Latti.Analysis.Graph`), with its checks for an output not
  bound or bound twice, a source under an output directory or under
  another unit's, and a command
  naming a file that is not among its action's inputs or outputs; every
  node of a unit is made through it, and the helpers' and the fetch and
  unpack nodes; a unit hands over what its dependents' nodes read of it.
  Missing: the rest of a provider's files as artifacts, its interface
  and library directories; and the check of a discovery edge's file
  (§17; `PLAN.md`, "Before M0: the graph constructor").

  Why: building the IR by hand means every consumer recomputes its
  producers' paths, by kind (every compile reads every preprocessed and
  generated module of its component) or after the fact (a configure
  node's outputs are what the components read under the unit's
  directory that no other node writes), and a path recomputed wrongly is
  silently a source, which builds stale instead of failing. The
  per-module split (§10) multiplies those places: a node per module and
  way, home interfaces through the discovery edge, `.hs-boot` files, stub
  headers. So the constructor comes before the split (`PLAN.md`).
  Buck2's `ctx.actions.declare_output` and Bazel's `declare_file` are the
  precedent, with their error for an output declared and never written;
  Shake's `need` over paths, which is how a hand-built IR wires its
  edges too, makes a mistyped path a source; Go's `*Action` nodes with
  pointers between them give nodes an identity at the price of edges that
  are not paths; cabal and stack have no graph to construct.

- **Partial. Commands are values.** An action's command is a program and
  a list of arguments, and an argument is a list of pieces: text, or a
  rooted path tagged as an *input* the program reads, an *output* it
  writes, or a *path* it is only told (a search directory, an output
  directory, a package db). A renderer turns a path into text relative to
  the directory the program runs in, or absolute where the program wants
  its paths so (a configure script, a Setup), so that `latti build` and
  the export run the same command line, and the export never searches an
  argument's text for the project root to find a path in it. A GHC
  action's arguments come from the options record the inherited code
  builds, rendered into pieces where it enters; a step holds the command,
  not the record. Declaring an action checks that every input piece is
  among its inputs and every output piece among its outputs. Buck2's
  `cmd_args` is the precedent: a path in a command line is an artifact,
  and an action's inputs are what its command names (plus hidden ones);
  cabal, cargo and Go spell their command lines as strings. *Later:*
  collecting an action's inputs from its command instead of checking
  them, as Buck2 does, once no command holds a path as text. Built: the
  pieces (`Latti.Cmd`), the GHC actions' commands rendered from the
  options record, and the check of the pieces against the inputs and
  outputs. Missing: a preprocessor's invocation, which is text
  (`Latti.Invocation`), so the export searches its arguments for the root
  (§17; `PLAN.md`, "The preprocessors' invocations as commands").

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

**Implemented. The proof that the graph is complete is that Ninja can run
it (§13).** A Ninja file is a first-order action graph and nothing else:
rules with a command line, build statements with explicit, implicit and
order-only inputs and outputs, pools, and one mechanism for dynamic edges.
If `ninja` runs the export with latti absent, then every action is a
command, every dependency is a file edge, and nothing is read from ambient
state. Ninja's `dyndep` is this section's discipline: a file produced by a
dependency may add implicit inputs and outputs to build statements that
already exist, one per explicit output, and may not add a statement. So,
with per-module compilation (§10, planned), a workspace package exports
one compile edge per module from the static module list, with the object
file explicit and the interface and dynamic twins implicit, and one
module-graph edge per unit whose output is the dyndep file every compile
edge names; the export today has one `--make` edge per component (§17). Header
dependencies of C sources use Ninja's other mechanism, a dependency file
the C compiler writes. A stub header from a foreign export is an implicit
output of the module's compile edge, reported by the module graph, which
replaces Cabal's rule that every C file is compiled after every Haskell
module. The references: cabal has no such value (`build-info.json` is
a dump after the fact); cargo's jobs are closures, with a serialised
`--build-plan` on the side; Buck2's analysis registers first-order
actions with declared inputs and outputs, `aquery` prints them, and
execution is a separate phase; Go's `-n` prints the commands without
running them. Lattice wants Buck2's shape and Go's `-n`.

### The action vocabulary

**Implemented.** The node kinds a unit's analysis may yield, each with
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
  register nodes.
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
  exporter writes them at export time (§13). **Implemented.** The macros
  header's `TOOL_VERSION_` and `MIN_TOOL_VERSION_` macros cover the GHC
  installation's programs (`ghc`, `ghc-pkg`, `haddock`, `hpc`,
  `runghc`, `hsc2hs`) and the tools the component declares, nothing
  else. *Rejected:* Cabal's macros for every configured program, which
  make the C compiler, `pkg-config` and `strip` on the machine's PATH an
  input of every compile that no package declares, and the header differ
  between machines; a package testing `MIN_TOOL_VERSION_gcc` fails to
  preprocess under Lattice, which no package in latti's closure does, and how many on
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
  suite's `test-code-generators` run at analysis time (above), and the
  modules they write are ordinary inputs of the compile node.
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
  *copy* node. This is the node of a dependency's component (§10).
  - **Planned.** For a workspace package, one module-graph node and one
    compile node per module and way replace it (§10). Nothing above it
    changes.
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
  - **Planned.** For a Configure unit the node also reads the
    `.buildinfo`, through the provider (above; §17).
- *stamp*: write the digests of the unit's interfaces, libraries,
  installed headers and data files, after its links and installs: what a
  reader of the unit whole takes (above).
- *test*: per enabled test suite: run the executable with the build tools
  on `PATH`, data directories in the environment, `HPCTIXFILE` when
  coverage is on, and the closure's library directories on the loader
  path for a dynamic executable. Not a build node: `latti test`'s run
  step, a phony target in the export, whose outputs no node reads.
  - **Planned.** The output captured into a log, and with coverage, `hpc
    sum` and `hpc markup` (`PLAN.md`).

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

**Planned.** Lattice does not copy cabal's store. The store is global,
keyed by action, and holds workspace packages too; there is no
per-project build directory. §17 says what the `latti` package does
instead.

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
  live is open (§16, item 7).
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
  environment (§13); how the lease is represented is open (§16, item 7).
- Constructive traces (§11) make a shared remote cache a later addition,
  not a redesign.

Two parts of the store's shape do not depend on where a unit's outputs
are kept:

- **Implemented. Each unit's registration is its own package db.** The
  register action owns a db directory holding one entry, so its outputs
  have one writer, and a unit's compile actions name the dbs of their
  dependency closure through a response file (§8, "What a dependent
  reads of a unit"). In a shared db every
  register action rewrites the one `package.cache`, which no action graph
  can express (Ninja refuses two producers of one output). nix's
  per-package dbs are the precedent.
- **Implemented. What a dependent sees of a unit is what an installed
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
a remote cache would need (§16, item 5).

**Rationale.** cargo caches sources globally but rebuilds every dependency
per project. uv and pnpm keep a global content-addressed store and
hard-link into per-project environments. Go caches every compile action,
including the user's own packages, invisibly, and trims by age. Cabal's
store is global and hashed but coarse (one entry per package
configuration), never collected, and local packages live in a throwaway
directory. Stack shares only within a snapshot.

## 10. Compilation

### Granularity

**Implemented. A dependency's component is one compile node per way:**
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

**Planned. Per-module compilation of workspace packages.** The build node
of a workspace package's component is a module, hashed on its source, the
interfaces of its imports, in its own unit and in others (§8), and its
options. Early cutoff works at module
granularity. Incremental rebuilding pays only where sources are edited.
Whether a by-name or repository entry in `packages:` compiles per module
follows from whether it is a workspace package (§16, item 6). §17 says
what the `latti` package does instead.

**Planned.** The `--make` node takes its share of the engine's job
semaphore (§11) through GHC's `-jsem`, as cabal-install does.

*Rejected: per-module compilation of every unit.* It buys early cutoff
where no source changes, at the price of a module graph, boot nodes and a
process or worker request per module for every package of the closure.

**Planned. Lattice calls `ghc --make` for dependencies only.** For a
workspace package, `--make` hides the dependency graph inside GHC, so
the build system cannot see, cache or schedule it, and cannot say in
advance which files it will read (§11). Every compile of a workspace
module is a single-module request, to the worker or to one-shot `ghc -c`.
Consequences: interface directories of dependencies are passed
explicitly; `.hs-boot` files are compiled as their own nodes (the
module graph reports boot dependencies); Template Haskell in one-shot
mode needs object code or bytecode of imported home modules, which the
worker keeps loaded. `latti repl` is exempt, since an interactive
session is not a build. Haddock driving GHC internally is not the build
either.

**Open. Pipelining across units by compiling dependencies per module**
(§16, item 17).

### The module graph

**Implemented. Module graph extraction is done by GHC's own downsweep.**
Lattice never parses imports itself, so preprocessing (CPP, unlit, custom
preprocessors) is handled correctly. The mechanism is a frontend plugin,
the *dependency plugin*, that emits the graph as JSON (per-module
sources, imports, package dependencies, CPP options, preprocessor), from
the code of GHC MR !11994 (the sibling `ghc-make-deps` checkout packages
it), bundled in `latti` (below). For a GHC outside the plugin's supported
range the discovery edge is `ghc -M`, which gives the import and CPP
edges without per-module options, package dependencies or preprocessor.
If MR !11994 lands, the GHC versions that have it use GHC's own flag. §17
says which compilers the `latti` package runs the plugin on.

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

**Planned. The module graph names what crosses a unit's boundary.** Per
module: the modules of other units it imports, with the interface each
is read from, and whether `TemplateHaskell` or `QuasiQuotes` is on for
it, which decide what its compile reads of those units (§8, "What a
dependent reads of a unit"). `ghc -M` gives the first with
`-include-pkg-deps` and not the second, so under it every module of a
workspace package is taken to run splices.

**Implemented. Ordering.** A unit's module graph is extracted once the
records of its closure are written and its headers installed, before
any unit of it compiles (§8, "What a dependent reads of a unit"). What
it waits for besides is what its own sources need: the generated
modules, and the preprocessors' outputs with the build tools that write
them. *Rejected:* a finder of Lattice's own in the plugin, answering
from the target graph's `exposed-modules`, which is what GHC's does from
the record.

### GHC-side helpers

**Planned. GHC-side helpers are a core mechanism.** The dependency
plugin, the worker plugin and `latti-hooks` are Haskell code that
Lattice builds against the project's GHC into the store on first use,
and runs on the execution platform. One implementation, one name. Where
the worker plugin and `latti-hooks` come from, and whether they are lock
entries, is open (§16, item 3).

**Partial. The dependency plugin is bundled as source.** One module,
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
way; HLS, one binary per GHC version, is the cost this avoids. Built: the
embedding (`Latti.Plugin`, from `latti/helpers/`), the boot-package
closure with no lock entry, the actions that write, compile, register and
load it, the fallback to `ghc -M`, and the export carrying its source as
a generated input compiled by a `ghc` edge. Missing: it is built per
project, under the project's build directory, not into the store, so its
digest is not the store's; its source covers GHC 9.12 alone
(`pluginSupported`), with no `MIN_VERSION_ghc` range and no CI compiling
it per version; and the static build, so a static GHC gets `ghc -M`
(§17; `PLAN.md`, "Before M0: the dependency plugin").

*Rejected:* a published package, which would need a version, a lock
entry and a release per GHC API change for code only latti runs; a
`data-files` entry, for the reason above.

**Planned. A persistent GHC worker** avoids per-module startup cost.
Reference: MercuryTechnologies/ghc-persistent-worker, whose frontend
plugin turns GHC into a server reading requests on stdin and answering
on stdout, keeping loaded libraries and bytecode warm. Lattice owns the
worker pool and speaks the plugin's stdin/stdout protocol directly,
skipping that project's Unix-socket orchestrator and its client.
Fallback is single-shot GHC with identical arguments, which is also what
the export runs (§13). Template Haskell heavy code gains most.

### Toolchains

**Open. Toolchain abstraction.** The direction is set and the
implementation is GHC-only. Multiple compilers are wanted, and Cabal's
approach is rejected: one large hard-coded module per compiler flavour;
compiler conflated with target (the JavaScript backend became a separate
flavour); `impl()` names baked into every `.cabal` file. Instead, a
*toolchain* is a compiler plus a target platform, described declaratively:
how to query version and capabilities, how to compile one module, how to
link, output file extensions, package database shape. GHC native,
GHC→JavaScript and GHC→wasm are one compiler with three targets.
Per-module compilation shrinks the protocol to "compile one module" and
"link". `impl()` evaluation reads its flavour name from the toolchain
description. Realistic second compiler: MicroHs.

**Planned. Toolchain provisioning.** Left to ghcup at the start; Lattice
may manage GHC later (§15, deferred). Lattice records the GHC version in
the lock, and a pinned version resolves through ghcup's lookup on a fresh
machine. The installation fingerprint is an input to action digests (§9),
not part of the lock, since it differs between machines sharing one lock.

## 11. Build-system primitives

The primitives follow *Build Systems à la Carte*. In the paper's table
Lattice is **cloud Shake**:

- **Partial. Tasks are monadic, but bounded.** An action is applicative
  over units (the target graph) and monadic within a unit, where the
  dynamic dependencies are the discovery edges and discovered inputs of
  §8. A planning task is applicative within a stage and monadic only
  from one stage to the next, of which there are four (§8; "Planning
  tasks", below). Built: the monadic fetch of a discovery edge's file and
  of the discovered inputs (the executor, below). Missing: the bound,
  that a discovery edge's file names only declared artifacts and sources
  (§8; §17; `PLAN.md`, "Discovery files checked").
- **Implemented. Rebuilder: constructive traces.** Verifying traces give
  early cutoff (a comment change alters the source hash but not the
  interface hash); constructive traces add the content-addressed cache of
  outputs keyed by input hashes, which is the store of §9. Deep
  constructive traces (Buck, Nix) are rejected because they trade early
  cutoff away.
- **Implemented. Scheduler: suspending**, over the whole action graph;
  there is no topological pass over units. Monadic tasks rule out
  topological; suspending fits an in-process build with a thread per task
  and wastes no work on abandoned partial runs.

**Consequences.**

- **Planned.** Keys are closed, typed sums, serialisable and stable
  across runs. An action's: module interface, module object, unit
  library, downloaded tarball. Planning's: the unconfigured target
  graph, the configured target graph, a unit's analysis, the build
  graph, and the inputs they start from ("Planning tasks", below). The
  toolchain fingerprint is an input of every action digest (§9) and a
  register of planning (§8).
- **Partial.** Values hash. Interfaces hash by GHC's own ABI hash stored
  in the `.hi` file, so early cutoff agrees with GHC's recompilation
  logic. Objects hash by content. Built: every output hashes by content.
  Missing: interfaces by their ABI hash (`PLAN.md`, piece 1).
- **Implemented.** Multi-output tasks: one GHC invocation writes `.hi`,
  `.o` and their dynamic twins. The engine keys the action, not the
  file, and maps each output to its one producer, which is the paper's
  `multi` partition.
- **Planned.** Self-tracking: the `.cabal` files, the project file, the
  lock and the toolchain are inputs of planning (§8), and what they
  decide reaches each action through its command and its inputs, which
  name its output (the action digest of §9). A change to any of them
  plans again what it reaches and rebuilds what that changes, and
  nothing else. Lattice's own version is an input of every planning
  task, so a new `latti` plans from nothing (§17 says what the `latti`
  package does, and what it keys a trace by).
- **Implemented.** Resolution keeps one value between runs, `latti.lock`
  (§5), an input of planning.
- **Implemented.** The module graph is recorded as a value the build
  depends on, never as ambient state, so adding an import is visible
  immediately.
- **Implemented.** Traces persist on disk.
- **Planned.** The traces are shared with the output store (§9), so a
  fresh clone starts warm.

### What a compile reads, and when Lattice learns it

**Planned.** With one compile per module (a workspace package's, §10), a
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

**Implemented.** The output store looks a compile with discovered inputs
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

**Implemented.** The primitives above, applied to the action graph of §8,
replace cabal-install's `Rebuild` monad, its file monitors, its dry run
and its two-level job control. It is its own package, `latti-engine`,
and `latti` runs its actions through it (`PLAN.md`, "Before M0: the
executor").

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
  action's digest (§9; §17 says what the `latti` package keys it by). A dependent's
  trace holds its producer's output digest (by content; an interface by
  its ABI hash once interfaces hash that way, above), which is early
  cutoff.
  Nothing is keyed by path and modification time, so there is no
  configure/build/register split.
- *The store behind an interface.* §9's is the action-keyed
  content-addressed store with materialisation a separate step; the
  `latti` package's instance is the output path under its build directory
  (§17). The engine is the same in both.
- *The dry run and the plan report* read the traces: which are invalid,
  and which input changed. That replaces cabal-install's `BuildStatusMap`
  and gives a better reason than it does.
- *The engine is generic* over the action type (what to run, its inputs,
  its outputs, its discovery edge, as a record of functions), with
  nothing of Cabal in it, so that M0's test, two clones sharing one store
  and the second build compiling nothing, has a home outside the `latti`
  package.
- *The edges between units are §8's* ("What a dependent reads of a
  unit"): a unit's record, the interfaces a module imports, its
  libraries, or its stamp for a reader that takes it whole. A record's
  `package.cache` is never the edge to what the record names: `ghc-pkg
  recache` writes the same cache when only the library's objects or
  interfaces changed, so comparing its contents would cut a dependent
  off wrongly. A reader of the stamp is coarser than an interface's ABI
  hash: a dependency's `--make` runs again when only an upstream
  library's objects changed, and GHC's own check then compiles nothing;
  but a dependency's library changes only when its action does. Planned;
  the `latti` package has one edge, the registration (§17).

### Planning tasks

**Partial.** Planning (§8) runs in the engine as tasks, in the sense of
*Build Systems à la Carte*: a task is a computation whose one way to
learn anything is `fetch` on a key. They are the executor's tasks in
every respect but what a value is, a Haskell value where an action's is
files. Built (`Latti.Engine.Task`): keys, inputs, tasks as rounds of
declared needs, and their running, a key claimed or waited for and a
round fetched concurrently, with what each task fetched recorded round
by round. Missing: the traces and the kept values, so every task
computes on every run, and a file input digested by its stamp
(`PLAN.md`, "Planning in the engine").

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
  (§9); their format is open (§16, item 10).
- *One scheduler's discipline.* A planning key is claimed or waited for
  as an action's is, and a round's needs are fetched concurrently, so
  the analyses of units that do not depend on each other run in
  parallel.
- *Planning feeds building, and may be fed by it.* The build graph is a
  planning task's value (§8). The other direction, a planning task that
  fetches an action's output, is what a program that runs before the
  graph exists needs (§8); it is open (§16, item 4).

*Rejected: `Task Monad`*, a task free to bind on any value it fetched
(§8, a monad that traces what it reads). *Rejected: tasks whose
dependencies are a function of the key alone*, `Task Applicative` with
no rounds: a unit's source directories are named by its configured
unit, a value, so the key would have to carry the unit and would stop
being a name.

### The `--make` node made exact by the module graph

**Implemented.** A workspace component that compiles with one `ghc
--make` (§17) has its node made exact by the component's module graph.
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

**Open** (§16): whether the unit of an action is one module or one module
in all its ways (item 10); the on-disk format of the trace database (item
11).

**Open.** Cross-process or cross-machine task execution (an orchestrator
and builder protocol), which constructive traces make an addition rather
than a redesign.

## 12. Build profiles

**Planned.** Profiles rather than a dozen independent flags: dev and
release, with profiling, `-split-sections`, static and dynamic as profile
attributes. Dependencies build at `-O1` in both profiles. A profile is a
function from a unit to its options; the options, not the profile's name,
enter the configured unit (§8) and the action digest (§9), so that the
dependencies two profiles build identically share one set of actions. A
plan has one profile, which is also what makes a session's units compile
the same way (§13).

**Implemented. A dependency compiles with its warnings off.** A profile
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

**Open** (§16, item 11): whether the dev profile builds workspace packages
at `-O0`. It is the largest single win for incremental build time and the
largest departure from cabal's default. Leaning yes.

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

**Implemented.** In practice: human-readable output by default and a
machine-readable form on request, primary output on stdout and messages
on stderr, colour and progress only on a terminal and never under
`NO_COLOR` unless `--color always` asks for it ("Terminal output"
below), exit code zero only on success, standard flag names
(`--help`, `--version`, `--quiet`, `--verbose`, `--dry-run`), no prompts
when stdin is not a terminal, and error messages that say what went
wrong and what to do about it.

**Implemented. The help opens with what latti is, and `--version` says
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

- **Implemented. `latti build` and `latti test`**, as in §6.
- **Implemented. `latti update`** refreshes the index, **`latti lock`**
  plans and writes `latti.lock` and builds nothing, and every planning
  command takes `--offline` and `--locked` (§5).
- **Partial. `latti run`**, below.
- **Implemented. `latti plan`**, below.
- **Open. The session, `latti repl` and the editor helper**, below.
- **Open (not yet reviewed as a whole; §16, item 12).** `bench`, `check`
  (typecheck only, `-fno-code`), `clean` (what it removes is open, since
  there is no per-project build directory and environments are store
  outputs collected by age: §16, item 7), `doc` (`--open`), `new` and
  `init` (minimal templates), `add` and `remove` (edit `build-depends`
  preserving formatting, through the editing layer below), `upgrade`,
  `tree`, `why`, the command that prints the target-level record (§8;
  §16, item 19), `sdist`, `tool run` (the `uvx` analogue), `--watch` on
  `build` and `test`, shell completions. A diagnostic that several actions
  of a unit report shown once (the rest of the output, its styles, the
  live area, the plan and the closing summary, is settled: "Terminal
  output" below).

### `latti run`

**Partial. `latti run` is modelled on `uv run`, not `cabal run`.** It
builds whatever the command needs, then executes an arbitrary command
with workspace executables and build tools on the PATH and a GHC package
environment pointing at the project's dependencies. `latti run my-exe`,
`latti run ghci`, `latti run runghc Foo.hs` all work with no special
cases. A workspace executable wins over a PATH command of the same name.
Built: the command as the list below describes it (`Latti.Run`): its
resolution, what it builds, the environment's exposure rule, the
variables, the process and its status. Missing: the parts listed after
it, which wait on the store (§9) and on `dependencies:` (§4); §17 says
what the `latti` package does instead.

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
  `<pkg>_datadir` for each workspace package, pointing at its source
  directory so that data files are read live, as `cabal run` does
  (whether `latti test` does the same, or reads the copied `data/`, §9,
  is open: §16, item 14). latti's own compiler invocations pass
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
- §12's open question (dev profile at `-O0`) is most visible through
  `latti run`.

Missing, until the store (§9) and `dependencies:` (§4) exist:

- Each invocation's environment is its own store output (§9), and a
  running `latti run` holds a lease on it.
- `--with pkg` adds an ad hoc dependency, resolved with the lock held
  fixed, so the project's own `text` is the one used, and never written
  to the lock. Outside a project, `--with` is an error that points at
  `latti tool run` (open, §13).
- The `dependencies:` entries (§4) and the `--with` packages in the
  environment: built into it, exposed by it, and their executables
  resolved after the workspace's and before the PATH.
- The profile flags (§12).
- On Windows, the closure's `extra-lib-dirs` on `PATH`, as cargo does.

### `latti plan`

**Implemented. `latti plan` prints the action graph, as JSON or as a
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
  of reads the target-level record (§8; §16, item 19).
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
  export is made for one GHC installation and refuses others (§17,
  "Self-hosting"). Two
  rules, with and without a response file, both `restat`, so a `ghc
  --make` that rewrote nothing does not cascade. Generated inputs
  (autogen modules, the macros header, each unit's `${pkgroot}` record)
  are stored under the export, one directory per unit id, and a
  helper's (the dependency plugin's source and record, §10) at its path
  under the build directory, so that no path of the export names
  `.latti`, which projects ignore at any depth; all are copied into
  place by their edges; the registration is the copy of the record into
  the unit's db and a `ghc-pkg recache`, and a dependent reads of the
  unit what §8 says ("What a dependent reads of a unit"; §17 says what
  the export has). No latti helper appears in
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
  fixtures and the `test` target on Windows (§16, item 13), and macOS's
  `shasum`.

### Logging

**Implemented. Logging is contravariant; errors are values; a child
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

**Implemented. The terminal sink styles messages after cargo and uv,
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

**Implemented. While a build runs on a terminal, the bottom of stderr is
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
  break the count. `Latti.Console`.

**Implemented. A build says what it builds when it builds it, and how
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

**Partial. Lattice edits the files it reads in place, never reformatting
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
separate step built on top of it. Built: the fields-format layer, in
`latti-parsing`: the lossless tree, exact printing, the edits with their
checks, and cursors. Missing: the `GenericPackageDescription` step, and a
command that edits a file (`add` and `remove` are open: §16, item 12).

### The session, `latti repl` and the editor helper

**Open.** The experiments that answer its questions are at the end of
this list; `PLAN.md` holds the steps.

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
  tools it needs, C sources to objects) and not its compile. In the action
  graph (§8): the nodes the home units' compile nodes depend on, less the
  other home units' nodes.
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
  to a per-project cache location (open: §16, item 7), named by digest,
  so two calls give the same arguments byte for byte.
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
  `Cargo.lock` too). Files that belong to no component: the `Setup.hs` or
  `SetupHooks.hs` of a Custom or Hooks package gets the Setup unit's
  compile options, interactive; the `Setup.hs` of a Simple or Configure
  package is an error saying Lattice does not use it, since there is no
  `Cabal` in its plan to compile it against (§3); any other file gets the
  `latti run ghci` environment. HLS asks once per session, not per edit,
  so a session pays for one plan (§8).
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
Windows CI job runs on every change. §17 says which of them the `latti`
package has not verified, and which it does not follow.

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
  for an ad hoc dependency, covers the use. The `latti` package does not
  carry cabal's support for it, the `fake-package` placeholder and the
  `-x hs` input path in the GHC driver (§17).
- External HTTP programs (`curl`, `wget`, `powershell`) and the
  `http-transport` setting, and with them proxy authentication beyond
  Basic: NTLM, Kerberos, SPNEGO (§5). A local forwarding proxy covers it.
- Ninja as the build engine. `latti plan --format ninja` (§13) is an
  export, an oracle for the executor and the way latti bootstraps (§17),
  and that is all. Ninja's rebuilder is modification times with `restat`,
  which gives early cutoff per file, but it has no content-addressed
  store, no action-keyed cache across checkouts and no remote cache,
  which are §9 and §11.
- Build tools bundled as `latti` subcommands, such as `latti hsc2hs`. Go
  ships `cgo` as `go tool cgo` because the Go distribution is its own
  toolchain; Lattice's toolchain is GHC, provided separately (§10). A
  bundled tool would break the export rule that no latti helper appears
  in a command (§13), so the bootstrap export would need latti to build
  latti (§17). It would also have no version for `build-tool-depends` to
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
execution; planning in the executor's engine (§8); the items in §5's
"reopen when" table.

## 16. Open questions

The open questions: features and questions that have been proposed but
have no complete design. Every item here is open; an item elsewhere that
waits on one is open too, unless its open part is split out and points
here. In priority order. Each says the sections it touches, the options,
and what settles it and when, and is classified, with the reason, as a
**one-way door**, a decision that is expensive to change later because it
lands in a committed file format, a public protocol, the store layout or
the semantics users write against, or a **two-way door**, a decision that
a later release can change with no migration. Priority follows from how
soon the question blocks a milestone (`PLAN.md`) and from how far a wrong
default would spread. Closing one moves its answer into the section it
belongs to, as planned, or as implemented if the code already does it,
and deletes it here.

1. **Are installed packages part of the lock?** (§5.) An installed choice
   is not a lock entry, on the assumption that the compiler id implies the
   global db's contents. A global db with packages installed by hand, or
   a distribution's GHC, resolves differently from the same lock, which
   breaks "`--locked` is reproducible". Options: record installed choices
   (name, version, ABI hash) as entries with an `installed` source; or
   restrict "installed" to the packages the compiler ships, and treat
   anything else in the global db as invisible. **One-way**: it is lock
   format version 3, and the reproducibility promise is what users commit
   to. *Settle before the lock has users outside this repository.*
2. **Declared platforms: the narrowing field and the default set** (§4,
   §5). With the default six platforms and no field, a project that
   reaches `unix` unconditionally cannot lock. To settle: the field's name
   and syntax; whether the default is the six platforms, the host's
   platform until the field says otherwise, or the host's operating
   system family on both architectures. **One-way** for the field (it is
   written into project files and the lock header); **two-way** for the
   default. *Settle before universal resolution lands; the implementation
   is host-only (§17).*
3. **Provenance and locking of the worker plugin and `latti-hooks`** (§10,
   §3, §13). The dependency plugin is bundled as source (§10); whether
   the other two helpers follow it is open. `latti-hooks` is built
   against `Cabal` and `Cabal-hooks` from the package's setup namespace,
   once per Cabal version, and is added to the Setup compile, never named
   in a `.cabal` file (§3), so no package resolves it. Options: bundle its
   source, and `latti-hooks-protocol`'s, as the dependency plugin's is,
   its digest being its source's and the `Cabal` unit's it is built
   against and its dependencies being the setup solve's, so that it adds
   no lock entry, at the cost of `MIN_VERSION_Cabal` across every Cabal
   version with the Hooks build type; or publish it and resolve it in the
   setup namespace, at the cost of a version and a lock entry for code
   only latti runs. The worker plugin's dependencies have not been
   checked: if they are boot packages only, the dependency plugin's rule
   applies as it stands. **One-way**: it fixes the export rule (§13) and
   the digest of every Hooks unit and of every compile through a worker.
   *Settle with `latti-hooks` and the worker pool (M4).*
4. **Programs that run at analysis time** (§8, §3, §11). A Hooks unit's
   pre-configure hook and rules, and a test suite's
   `test-code-generators`, produce nodes, so they run before the graph
   exists; but running them means building them first, which the rule
   that analysis is a pure function of plan and providers does not cover.
   Options: stage analysis, so that a unit whose analysis needs a program
   is analysed after that program's unit is built, the analysis being a
   planning task that fetches the program's output (§11, "Planning
   tasks"); or make those programs
   actions whose outputs add edges to pre-declared nodes, through a
   discovery edge as the module graph does. **One-way** for the
   `latti-hooks` protocol, which is public and fixes when each hook is
   called; **two-way** for `test-code-generators`. *Settle with
   `latti-hooks` (M4).*
5. **Store relocatability** (§9). Outputs that contain their own location
   (rpaths, `Paths_<pkg>`, Setup-mode prefixes) are keyed by action but
   not shareable across store roots, and Windows has no rpath. Options:
   a fixed per-machine store root, as nix has, with the limit recorded;
   `$ORIGIN`-relative rpaths and a runtime data-directory override as the
   only supported shapes; or no remote cache for dynamic ways. **One-way**:
   store layout and the remote-cache design depend on it. *Settle with the
   store (§9), before a remote cache; the cost is zero until then.*
6. **What a workspace package is** (Vocabulary, §4, §6, §10, §12, §13).
   Whether a `hackage:NAME`, git or tarball entry in `packages:` is a
   workspace package in every respect: its test suites built by `latti
   build` and their dependencies locked (§6), a home unit in a session
   (§13), `-O0` in the dev profile and its warnings shown (§12),
   compiled per module (§10). **One-way**: the semantics of a committed
   project file. *Settle with the project-file field set (§4).*
7. **Per-project files and `latti clean`** (§9, §13). There is no
   per-project build directory, and environments are store outputs
   collected by age, yet session unit files and the Ninja export's
   default output need a place, and `clean` needs a meaning (probably:
   drop this project's roots and leases so collection may take its
   environments). Also how a running `latti run`'s lease on its
   environment is represented. **Two-way**: cache locations and a
   command's effect can change between releases. *Settle with the store
   (§9).*
8. **Per-component Setup mode on a package whose hooks reach across
   components** (§3), `cabal-doctest` first. Whether it works unchanged,
   and if not, how a package that needs per-package Setup mode is
   recognised. **Two-way**: a fallback inside the planner. *Settle at M4.*
9. **Unit of a compile action: one module, or one module in all its
   ways** (§11). **Two-way**: the store is a cache and its format can
   bump. *Settle at M0, after measuring.*
10. **Trace database format** (§11). Likely a single embedded database
    rather than a journal; the engine starts with an in-memory map
    serialised on exit. It holds the planning tasks' traces too, and
    their values in serialised form ("Planning tasks"): whether the
    values share the file with the traces or are files of the store
    (§9), and in which serialisation, given that a no-op run reads the
    build graph and nothing else. **Two-way**. *Settle at M0, after
    measuring.*
11. **Dev profile at `-O0` for workspace packages** (§12). Leaning yes.
    **Two-way**: a default. *Settle when profiles are implemented.*
12. **Project-file syntax and the command surface** (§4, §13). Globs in
    `packages:` paths; the field naming a snapshot; the open commands
    not yet reviewed as a whole (`bench`, `check`, `doc`, `new`, `init`,
    `add`, `remove`, `tree`, `why`, `sdist`, `tool run`, `--watch`). The
    *names* of fields, commands and flags are **one-way** once documented;
    their behaviour is **two-way**. *Review each when it is implemented,
    against clig.dev.*
13. **Windows verification** (§13, §14). The Windows CI job builds every
    package with cabal and runs `cabal test all`, but neither the
    bootstrap nor `latti-projects` runs there: the Windows rendering of
    the Ninja export is checked by hand, for latti's own export only,
    and the export's generated scripts need `sh` there. A committed
    Windows export also needs a lock that covers Windows, which waits
    for universal resolution (§5; item 2). **Two-way**: a process
    gap, not a design choice, but the longer it stays open the more Unix
    assumptions accumulate. *Settle with the first Windows export
    (`PLAN.md`, "The Windows export").*
14. **Data directories under `latti test`** (§13, §9). `latti run` points
    `<pkg>_datadir` at the source directory; a unit's dependents see the
    copied `data/`. Which one `latti test` and `latti run pkg:test:foo`
    give the test. The `latti` package's test runs, in `latti test` and
    in the export, get the copied `data/`. **Two-way**. *Settle before
    `latti test` has users outside this repository.*
15. **`dependencies:` shadowing in setup and tool namespaces** (§4, §5).
    Whether a project-level fork of `text` also replaces `text` for a
    Setup or a build tool. Probably yes, since the source order is the
    same for every solve, but it is not stated. **Two-way**. *Settle when
    the first project needs it.*
16. **Preferred and deprecated versions** (§5). The index reader parses
    each package's `preferred-versions`, and nothing consults them:
    `pubgrub-cabal` chooses a deprecated version like any other, where
    cabal-install's modular solver takes them as preferences. On the
    `hls` harness that is the one difference between the two
    (`open-browser` 0.4.0.0 for 0.3.0.1). Options: ignore them; try a
    preferred version first, as a preference of the provider, which can
    never fail a solve (§5); or exclude deprecated versions unless a
    constraint names one. **Two-way**: the lock records what was chosen,
    so a change of policy moves only resolutions made after it. *Settle
    before the lock has users outside this repository.*
17. **Pipelining across units by compiling dependencies per module**
    (§8, §9, §10). A workspace package's module starts once the
    interfaces it imports are written; a dependency's `--make` node
    reads the units of its closure whole (§8, "What a dependent reads of
    a unit"), so on a cold build a dependency waits for each of its
    dependencies to be compiled and linked. Once the worker (M4) has
    removed the per-module process cost, a dependency could compile per
    module too, with the machinery workspace packages have; the gain is
    the cold build's critical path, not early cutoff. A module that uses
    Template Haskell waits for the whole upstream library all the same,
    which its splices load. Options:
    `--make` per dependency, as §10 has it, or per module. **Two-way**: only the
    granularity of a dependency's store entries changes, not the lock,
    the project file or the CLI. *Settle after M4* by measuring the
    cold-build critical path of a deep chain (`text`, `parsec`,
    `Cabal-syntax`, `Cabal`) with `--make` per dependency against per
    module. *Rejected:* one `--make` over several units with GHC's
    multiple home units (one action producing many units, so a change to
    one reruns the group and the store cannot share a unit between
    groupings, against §9); interfaces first from a type-check pass, as
    cargo writes `.rmeta` before code (an `-fno-code` interface lacks the
    unfoldings of the `-O` one, so its ABI hash differs from the final
    interface's; sound only at `-O0`).

18. **The package model in the derived index** (§2, §5, §7). The
    derived index holds the solver's form of every revision, and a run
    with a lock parses the `.cabal` file of each pinned revision again
    to build it. A revision never changes, so its package model could
    be stored once, keyed by its tar block like the solver's form.
    Options: one stored form, the model, with the solver's form a
    projection of it; the model beside the solver's form; or neither,
    and parse every run. **Two-way**: the derived index is a cache made
    from the index, and no format a user sees depends on it. *Settle
    when the model's parser exists*, by measuring what parsing costs
    inside `latti plan` against the no-op target (§8).
19. **The target-level record: its schema and its command** (§8, §13).
    What a tool other than latti reads of a plan: the configured units
    as data, the inventories of their sources and their providers (§8).
    To settle: the schema, and how a change to it is versioned; whether
    it also prints the unconfigured graph, for a tool that configures
    the units itself; and the command, one of its own as `cargo
    metadata` is, a format of `latti tree`, or a level of `latti plan`.
    **One-way**: a published schema and a command's name are what other
    tools are written against. *Settle when a first tool outside latti
    reads it*; the session (§13) reads the configured unit from inside
    and does not wait for it. Until then the configured unit is designed
    as the value the record renders (§8), and can change freely.

## 17. The `latti/` package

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
inherited code, not the package. Its departures from this document are
temporary exceptions, not changes to it; `PLAN.md` orders their removal,
and `latti/README.md` lists every difference from cabal-install.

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
- The plan is pure. The elaborated plan and its nodes hold what to build
  for one compiler and platform and nothing about the machine; the unit
  hash is a function of the node alone. The build environment (configured
  programs, install-dir templates, package dbs, scratch directory, what
  `pkg-config` said) is a separate value that is never locked. The
  project's build directory is project configuration, consumed when the
  concrete plan is made; the builder reads the concrete plan, the
  environment, and from the layout only the project root and the build
  directory, which root the graph's paths and hold the traces. This is cargo's `Unit`/`CompilationFiles` split and the static
  target graph of §8.
- Providers and no configure step (§8): a unit's `LocalBuildInfo` is
  projected from its plan node and the build environment by
  `Latti.Provider`; nothing is read from a package db at build time and
  nothing is persisted between runs. Not carried over from cabal-install:
  the per-project installed package index kept in a shared variable, the
  flattening of a plan node into `ConfigFlags` and Cabal's
  `configureFinal`, the `setup-config` file and the inherited configure
  pipeline. While the inherited build code remains, the projection
  produces a full `LocalBuildInfo`, because the inherited code
  `Latti.Analysis.Component` and the export call (the preprocessors'
  invocations, the generated modules, the inventory of a component's
  sources, the configure script's invocation) and `Register` consume it.
  A component's GHC options are not among them: its compile,
  extra-source and link steps (`Latti.Analysis.Compile`,
  `ExtraSources`, `Link`) read the unit's options
  (`Latti.Analysis.UnitOptions`), made from the plan node, the build
  environment, the unit's programs and its dependencies' providers, and
  its components as Cabal's Backpack configure made them.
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
  per-module build of workspace packages (M0, M1).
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
  the model. The rest of the planner (the component graph, Cabal's
  Backpack configure, the program arguments the unit id hashes) and
  everything after it (the `LocalBuildInfo` of `Latti.Provider`, the
  analysis, the exports) read the `PackageDescription` rendered from the
  configured package (`Latti.PackageDescription`), once per package.
  The one `.cabal` reading by `Cabal-syntax` left is the derived index's:
  `latti update` stores `pubgrub-cabal`'s reduction of
  `cabal-parsing-description`'s reading, in a library of its own,
  `latti:cabal-reduce` (§7, §16 item 18). The lock and the plan name
  `Cabal-syntax`'s types. The plan's node is cabal-install's
  `ElaboratedConfiguredPackage`, and a component's options are data
  only as Cabal's `GhcOptions`, made for each action from the unit's
  options (`Latti.Analysis.UnitOptions`), where §8 has them in the
  configured unit. Replaced with the configured unit of
  Lattice's own (`PLAN.md`), whose analysis reads the model. The
  inherited code that stays past that (Cabal's Backpack configure, the
  `LocalBuildInfo` of `Latti.Provider`) reads the rendered description.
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
  (2 revisions), which the analysis runs (§8), are none, so the modules
  they would write are missing; and a `foreign-library` (72) is neither
  built nor refused. Replaced, for the extensions, by no check: §2
  leaves `other-extensions` out, and an extension GHC does not know is
  GHC's error. `js-sources` and `code-generators` join the model when a
  feature first reads them (§2, *Membership*): the JavaScript backend
  (§10) and programs run at analysis time (§16, item 4). A foreign
  library waits for §15's deferral to end.
- **A package the model cannot configure is a planning error, after
  resolution** (§2, §5). The 5 revisions whose `main-is` is outside the
  package (`hledger` 0.24 to 0.25.1, §2) are read and resolved like any
  other, and a plan that holds one fails to plan, naming the package,
  where cabal configures it. §2 refuses such a component where it is
  configured, but §5 does not say whether resolution avoids a release
  that cannot be configured, so the solver can still pick one; the
  replacement is that rule, once §5 has it.
- **An index release the model cannot read is a release with no
  component** (§2, §5). A revision the model refuses (26 of the 57 files
  `Cabal-syntax` patches before reading, the 3 with a path outside the
  package, and any of a newer `cabal-version` than it reads) is a
  placeholder (`Latti.Package.Read.placeholder`): build type Custom, no
  component, nothing a solve can use, as cabal makes of a file of a
  newer `cabal-version`. Where the derived index holds a stored form of
  the same revision, which it does for a file `Cabal-syntax` reads, the
  solver reads that instead, so the solver and the planner can disagree
  on those revisions until the derived index stores the model (§16,
  item 18). A workspace package the model cannot read is an error. The
  replacement is a rule in §5 for a release the model refuses, with the
  same answer from the derived index.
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
  refused. Replaced before M0's per-module split (`PLAN.md`, "Before M0:
  the graph constructor").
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
  `Cabal-syntax`'s types hold (`PLAN.md`, "Before M0: the graph
  constructor"). The inherited modules are not left on `FilePath`
  behind a conversion where they meet `Latti.*`: they read and write
  files too, and their paths would go on reaching the file system
  through the locale's encoding. For text and order, in `Latti.*` and in
  what replaces an inherited module (`PLAN.md`, "Before M0: text and
  order").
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
  JSON does not name the interfaces a module imports from other units,
  nor whether it runs splices (§10). Replaced by the per-module split
  (`PLAN.md`, M0, and "Imports from other units, and splices").
- **`ghc --make` per component** (§3, §10): the compile node of a
  workspace component is one `--make` per component and way, made exact
  by the module graph's makefile (§11). For a workspace package, replaced
  at M0 by one module-graph node and one compile node per module, which
  reads the plugin's JSON; a dependency's `--make` node is the design.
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
  into the unit's db, which latti does not rewrite. The engine's traces live in `.latti/cache/traces` and
  the toolchain probes in `.latti/cache/toolchain`. Whether to copy the
  project's executables somewhere shorter, as cargo copies them up to
  `target/debug/`, is left open with §16 item 7.
- **A Custom package is one per-package unit**, as cabal-install builds
  it. Per-component Setup mode (§3) is M4 work.
- **Configure runs per unit**, in the build directory of the main library
  and of each executable, as cabal-install does, rather than once per
  package (§3). The script also runs while the graph is made, so that
  what the `.buildinfo` adds is in the actions and in the record the
  unit registers; the unit's provider does not carry the `.buildinfo`
  (§3, §8), and its dependents see it only through that record, which is
  what GHC links from. The script is given what Cabal's
  `runConfigureScript` gives it, the C compiler and its flags, the flag
  assignment and `extra-prog-path`, and not the closure's include and
  library directories.
- **Resolution is for the host platform only** (§5). The solver resolves
  for the platform latti runs on, and the lock declares that one
  platform. Universal resolution is M3 work (`PLAN.md`).
- **`latti run` has no store environment** (§9, §13). The environment
  file is written under `.latti/cache/environments/`, named by the
  digest of its contents, and lists the package db of every unit the
  plan built rather than one assembled view; nothing holds a lease on
  it, since nothing collects; there is no `--with`, and no
  `dependencies:` (§4).
- **Planning runs whole on every invocation, mostly outside the engine**
  (§8, §11). Of the four stages, the first is planning tasks: the
  project file and the workspace `.cabal` files are read through the
  engine (`Latti.Workspace`), whose tasks it runs with no trace and no
  stored value, so they compute on every run. Everything after is
  `ProjectPlanning` and `Latti.Analysis`, in IO: no key, no trace, and
  reads the engine does not see. The toolchain's probe is a memo of its
  own, read from `.latti/cache/toolchain` when the installation's
  fingerprint matches (§10). So a no-op build takes most of a second,
  most of it planning. In this repository (93 packages pinned from Hackage and 6 workspace
  packages, index state 2026-11-09T09:46:15Z), a no-op build of one
  executable, `latti build latti:exe:latti`, takes about 0.7 s and
  allocates 1.3 GB; of one package, `latti build latti`, 0.8 s and
  1.6 GB; and of every workspace component, `latti build`, 1.4 s and
  2.6 GB. A third of the time is in the garbage collector, and a
  larger allocation area makes it slower. By allocation, for every
  workspace component, three-fifths is making the action graph, a tenth
  resolving and elaborating the plan (a fortieth reading the pinned
  `.cabal` files into the package model), and a quarter the dry run,
  the engine's graph and its traces. No part of the action graph
  stands out: the generated files, the inventory of the sources,
  Cabal's `LocalBuildInfo` for each unit and resolving rooted paths to
  `String`s are each a twelfth to a fifteenth of the run. Replaced
  stage by stage, as Lattice's own code for a stage is written as
  planning tasks: the configured target graph in place of
  `ProjectPlanning`'s, a unit's analysis over the listings of its source
  directories, and the build graph kept in the engine's form
  (`PLAN.md`, "Planning in the engine").
- **An action's trace is keyed by its first output** (§9, §11), not by
  its action digest. The trace holds a digest of the action's command,
  its outputs and where it says what it read, beside the digests of the
  files it reads and writes, so a change to the command alone runs it
  again; but the traces are the project's, kept under its build
  directory by output path, and no other project can use them. Replaced
  by the action digest of the store (§9).
- **HTTP goes through cabal-install's transports**
  (`Distribution.Client.HttpUtils`: `curl`, `wget` or `powershell` on
  `PATH`, then plain HTTP), against §5. Replacing it is a plank like any
  other.
- **Windows is verified through cabal only** (§14). The Windows CI job
  builds every package with cabal and runs `cabal test all`, so the
  Windows branches of the code moved out of `Distribution.Compat`
  compile there; but neither the bootstrap nor `latti-projects` runs on
  Windows, so no build by latti is checked there, and the Windows
  rendering of the Ninja export is checked by hand only (§13; §16,
  item 13). Compiler arguments do go through
  response files, and `latti run` appends `.exe` on lookup.
- **It keeps its own package cache:** the Hackage index and downloaded
  tarballs live under `packages/` in latti's cache root, never in
  cabal-install's, because the two tools write the index cache in
  different formats and each would rewrite the other's. This one is not a
  departure but a consequence of §9 and §13 (cache under the platform's
  directories); it is recorded here because it costs one extra download
  of the index.

### Self-hosting

**Implemented.** The Ninja export is how latti comes to build itself.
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
made on Windows, from a lock that covers it (§16, item 13).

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
distribution with ghcup. *Rejected:* naming boot packages by package id
and hashing them into unit ids by package id, which would make an export
as portable as the lock but give one unit id to builds that cannot link
against each other; rewriting the export's boot ids to the machine's
before building, which works only if the unit ids that hash them are
rewritten too. Lattice provisioning GHC (§10, §15) is what would make an
installation a pinned input instead of a requirement.

## References

- *Build Systems à la Carte* (ICFP 2018) and *Build Systems à la Carte:
  Theory and Practice* (JFP 2020); reference implementation
  `snowleopard/build`. Sibling checkout `../build-systems-a-la-carte`.
- *Incremental computation, build systems, and inspectable graphs*
  (write-up, 2026-10-14), §8.
- Buck2 documentation on target graph, analysis, action graph, providers
  and dynamic outputs.
- MercuryTechnologies/ghc-persistent-worker.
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
