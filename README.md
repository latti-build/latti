# Lattice

Lattice is a build system for Haskell, meant to replace cabal and stack for
the everyday workflow. Its command is `latti`. Both names are working
titles.

It builds `.cabal` packages without the Cabal library. Each build is a
graph of actions with declared inputs and outputs; an action whose inputs
did not change is reused, and a lock file pins every dependency. The
design takes its shape from Buck2, uv and cargo, and its theory from
*Build Systems à la Carte*. [`DESIGN.md`](DESIGN.md) says what Lattice is
and why; the backlog ([`backlog/`](backlog/), read with the
[Backlog.md](https://backlog.md) CLI) says what remains to build.

**Status.** Lattice is a design and a working prototype. There is no
release. `DESIGN.md` states the design, and the backlog says what of it
is built and what is not decided. The prototype, `latti`, builds real
projects today, itself included, but it still runs code inherited from
cabal-install and the Cabal library, which is being replaced piece by
piece ([`latti/README.md`](latti/README.md), "Is it the design?").
The parts that make Lattice different from cabal-install, per-module
compilation of workspace packages, a global action-keyed store and no
per-project build directory, are designed and not built.

## Try it

The repository carries `latti`'s own build as a Ninja file, written by
`latti plan --format ninja` from `latti.lock`. `mise run bootstrap` builds
`latti` from it with `ninja`, no cabal needed, and installs it into
`.local/bin`, which mise puts on the `PATH` inside the checkout. The
export exists for one platform, `x86_64-linux` with GHC 9.12.2
(`bootstrap/`). Elsewhere, `mise run bootstrap-cabal` builds it with
cabal. The Ninja route needs `ninja`, `curl` and `tar`.
GHC 9.12.2 is the compiler the project is built and tested with.

```console
$ git clone https://github.com/latti-build/latti
$ cd latti
$ mise run bootstrap        # or: mise run bootstrap-cabal
$ latti --help
```

Then, in a project with a `cabal.project`, or in a directory with one
`.cabal` file:

```console
$ latti update              # download the Hackage index
$ latti build               # solve, write latti.lock, build every component
$ latti test                # build and run the test suites
$ latti run                 # build what the executable needs, then run it
```

The first build solves the dependencies and writes `latti.lock`; later
builds plan from the lock, and `--locked` refuses to change it. Every
unit, the project's packages and their dependencies alike, builds under
`.latti/` in the project root; there is no shared store yet. The Hackage
index, the downloaded tarballs and the dependencies' build logs go under
`LATTI_CACHE_DIR`, by default the platform's cache directory
(`~/.cache/latti` on Linux), never cabal's.

`latti` reads a subset of `cabal.project` (`packages:`, `with-compiler:`,
`constraints:`, `allow-newer:`, `allow-older:`) and rejects every other
field, naming it.
[`latti/README.md`](latti/README.md) lists the commands, the options, and
every way the prototype differs from cabal-install.

## What is where

| directory | what it is |
|---|---|
| [`latti/`](latti/README.md) | The `latti` executable: cabal-install's planner with the rest of cabal-install cut away, replaced piece by piece by Lattice's own `Latti.*` modules. Resolves with PubGrub, reads every `.cabal` file it plans with into Lattice's package model (`latti-package`), runs its builds through `latti-engine`. |
| [`latti-engine/`](latti-engine/README.md) | The build engine (`DESIGN.md` §11): a suspending scheduler on STM and a rebuilder on constructive traces, over a graph whose edges are paths, and planning's tasks. Generic in the action type; nothing of Cabal or GHC in it. |
| [`latti-parsing/`](latti-parsing/README.md) | The field layer: lexer and parser for the `.cabal` / `cabal.project` format, bytes to fields and sections, plus a lossless syntax tree for exact printing and editing. Depends only on GHC's boot libraries. [`GRAMMAR.md`](latti-parsing/GRAMMAR.md) is the grammar, [`EXACT.md`](latti-parsing/EXACT.md) the editing design. |
| [`cabal-parsing-description/`](cabal-parsing-description/README.md) | From fields to a `GenericPackageDescription`: old-syntax desugaring, sections, conditionals, common stanzas, post-parse checks. Uses `Cabal-syntax`'s field grammars, with value parsers of its own for the largest fields. |
| [`latti-hackage/`](latti-hackage/README.md) | The derived index: every `.cabal` revision in a repository's index, reduced to the form the solver reads. |
| [`differential/`](differential/cabal.project) | Runs `latti-parsing` and `Cabal-syntax`'s parser side by side over a corpus and reports every disagreement. Also the field-layer benchmark. Its own `cabal.project`. |
| [`harness/`](harness/README.md) | Builds pinned releases of real projects with `latti` (haskell-language-server today). Local tools, not CI. |
| [`bootstrap/`](bootstrap/bootstrap.sh) | The committed Ninja export of `latti:exe:latti`, one directory per platform and GHC, and the scripts that build from it, rewrite it and check that the `latti` it builds writes it back unchanged. |
| [`www/`](www/README.md) | The website: a Zola site with its own home page; every other page is this repository's markdown, mirrored by `sync.py`. |

`DESIGN.md` is the authoritative record of the design, the backlog the
remaining work, and [`CLAUDE.md`](CLAUDE.md) the rules for
working in the repository. Each package README says what changed relative
to the code it replaces and, where it reimplements something, whether it
is the same and whether it is faster, with measured numbers.

## Building and testing

Five packages form one cabal project at the root; `differential/` has its
own. `Cabal-syntax` and the solver, `pubgrub` and `pubgrub-cabal`, come
from Hackage. The toolchain is GHC 9.12.2 and cabal from ghcup, plus
`ninja`.

```console
$ cabal build all
$ cabal test all                 # every package's suites; no reference parser needed
$ cabal run latti-projects       # end-to-end: builds latti/test/projects from an empty .latti; needs network, and ninja for the export check
```

The parsers are checked against the implementation they replace. The bar
for a parser change is zero disagreements with `Cabal-syntax` on every
`.cabal` file in the Hackage index and on the cabal repository's own
files, with the golden suite green; the golden suite alone has missed
real bugs. The second corpus is a checkout of
[haskell/cabal](https://github.com/haskell/cabal) beside this repository.

```console
$ cd differential
$ cabal run differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
$ cabal run differential -- ../../cabal
$ cd ../cabal-parsing-description
$ cabal run gpd-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
```

`harness/run hls` builds haskell-language-server with `latti`
([`harness/README.md`](harness/README.md)). `mise run bootstrap-check` is
what CI runs: the `latti` built from the committed export must write that
export back byte for byte.

## Licence

The five packages are BSD-3-Clause. `latti-parsing` also carries the MIT
licence of the `flatparse` slice it vendors.
