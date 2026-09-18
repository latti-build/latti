# Lattice

Lattice is a new build system for Haskell, intended to replace cabal and stack
for the typical developer workflow. The command-line application is `latti`.
Both names are working titles.

Lattice is not a drop-in replacement for either tool, but it will support
largely the same features and the same day-to-day workflow. It takes its
inspiration from `uv` and `cargo`, and from other ecosystems' package managers
more generally.

## Where the project is

**Brainstorming.** The first and hardest task is deciding which features
Lattice offers and, just as importantly, which it does *not*. No `latti` code
exists yet. What the repository holds today is the parsing layer that any
implementation will need (see [Repository layout](#repository-layout)).

Rules for this phase:

- Treat design questions as the deliverable. Answer them, argue for a
  recommendation, and stop. Do not start implementing `latti` until asked.
- When proposing a feature, say what cabal and stack do today, what `cargo` or
  `uv` do, and what Lattice should do and why. Prefer one recommendation to a
  survey of options.
- Feature cuts are decisions too. When something is deliberately left out,
  record that with the reason, so the question is not reopened by accident.
- Record agreed decisions in `DESIGN.md` at the repository root (create it
  when the first decision is written down). Keep this file for how to work in
  the repository; keep `DESIGN.md` for what Lattice is.

## Decisions already made

These are settled. Do not relitigate them; build on them.

- Lattice builds cabal packages (`.cabal` files) **without using the Cabal
  library**. The parsers in this repository exist for that reason.
- Lattice builds stack projects too, but this has **lower priority** than
  cabal packages.
- Lattice fetches packages from **Hackage**.
- Lattice fetches snapshots from **Stackage**.
- Lattice is a **build system, not a package manager**. There is no
  `latti install`, just as there is no `uv install`.
- **Developer experience first.** Good defaults; when something is ambiguous,
  guess what the user most plausibly means rather than demanding a flag.
- **Fast incremental builds** are a primary optimisation target.

Note on `Cabal-syntax`: "not using the Cabal library" means the `Cabal` build
library and `Setup.hs`. `cabal-parsing-description` depends on `Cabal-syntax`
for the field grammars and the `GenericPackageDescription` type, and that is
the only place `Cabal-syntax` is used. Keep it that way for now (decided
2026-09-18). Do not spread the dependency to other packages, and do not
reimplement the value layer unless the decision is revisited.

## Repository layout

Three Haskell packages. The first two form one cabal project (`cabal.project`
at the root); the third has its own project because it needs the reference
implementation.

| directory | what it is |
|---|---|
| `cabal-parsing/` | The field layer: lexer and parser for the `.cabal` / `cabal.project` format, bytes to `[Field Position]`. A single-pass reimplementation of `Cabal-fields` on vendored `flatparse`-style combinators. Depends only on GHC boot libraries. `GRAMMAR.md` is the specification. |
| `cabal-parsing-description/` | Everything from `[Field Position]` to a `GenericPackageDescription`: old-syntax desugaring, sections, conditionals, common stanzas, post-parse checks. Uses `Cabal-syntax`'s `FieldGrammar` unchanged. |
| `differential/` | Runs `cabal-parsing` and `Cabal-fields` side by side over a corpus and reports every disagreement. Also holds the field-layer benchmark. |

Each package has a README that explains what changed relative to the original
and why. Read it before touching that package.

## Building and testing

`Cabal-syntax` 3.17 is not on Hackage, so it and `Cabal-fields` come from a
sibling checkout of `haskell/cabal`. The layout is fixed:

```
<parent>/latti          (this repository)
<parent>/cabal-fields   (a checkout of haskell/cabal)
```

Toolchain: GHC 9.12.4 and cabal from ghcup. `mise.toml` only sets an
environment variable for the Hindsight memory bank.

```console
# from the repository root
cabal build all
cabal test all                 # golden suite; no reference needed

# field-layer differential tests and benchmark
cd differential
cabal run differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
cabal run differential -- ../../cabal-fields
cabal run differential -- --fuzz 200000
cabal run differential -- --fuzz-lines 500000
cabal run bench -- ../../cabal-fields

# GenericPackageDescription differential test
cd cabal-parsing-description
cabal run gpd-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
cabal run gpd-differential -- ../../cabal-fields
```

The bar for a parser change is **zero disagreements** with the reference on
the full Hackage index (199,633 files) plus the cabal repository's own
corpus, and the golden suite green. Run the differential before claiming a
parser change is correct; the golden suite alone has missed real bugs.

## Conventions

Observed in the existing code; follow them in new code.

- **Behaviour-preserving reimplementation.** The parsers reproduce the
  reference exactly, warnings and errors included. A divergence is a bug
  unless the README documents it as an intended API difference.
- **One named step per module.** Where the original interleaves phases, split
  them out and give each a module and a total function. Prefer plain data
  (`[Stanza]`) flowing between steps over threaded state.
- **Names say what they mean.** Rename inherited identifiers when the original
  name obscures the rule (`sectionizeFields` became `desugar`). When a rule is
  strange, a comment says what it is and why it exists.
- **Vendor rather than depend** when a dependency would disqualify the package
  from being a GHC boot package. Keep the vendored slice minimal, internal,
  and licensed correctly.
- **Test the set by enumerating it.** Corpus tests and fuzzing are necessary
  but were not sufficient; the golden suite pins one case per byte value for
  exactly that reason.
- **Honest READMEs.** Each package README answers "is it the same parser?" and
  "is it faster?" with measured numbers, and says plainly when the answer is
  no.
- Language: `Haskell2010` for libraries, `GHC2021` for executables. Every
  component imports the `warnings` common stanza (`-Wall -Widentities
  -Wcompat -Wincomplete-uni-patterns`). Libraries build with `-O2`.
- Commit messages follow `type(scope): summary`, for example
  `fix(cabal-parsing): add + to the $symbol' character class`. The body
  explains the why.

## Version control

This is a Jujutsu repository (`.jj/` at the root). Use `jj`, never `git`:
`jj st`, `jj diff`, `jj commit -m`, `jj bookmark set main -r @-`,
`jj git push`. Check `jj log -r @-` before committing so the parent is what
you expect.

## Working in this repository

- Answer questions before acting. "Should we…" gets an answer, not an edit.
- Verify before reporting. Paste the command output that shows a build or
  test passed; do not infer success from expected behaviour.
- Bash-tool commands run under non-interactive zsh. Quote globs and `^`/`~`
  in revisions. Use `rg`, not `grep -r`.
