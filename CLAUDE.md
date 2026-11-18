# Lattice

Lattice is a new build system for Haskell, intended to replace cabal and stack
for the typical developer workflow. The command-line application is `latti`.
Both names are working titles.

Lattice is not a drop-in replacement for either tool, but it will support
largely the same features and the same day-to-day workflow. Its inspirations,
in order of influence so far, are Buck2, `uv` and `cargo`. The build-system
theory follows *Build Systems à la Carte*.

## Where the project is

**Design.** The features Lattice offers, and those it deliberately does not,
are being decided. What the repository holds today is the parsing layer that
any implementation will need, and `latti/`, a prototype built on
cabal-install's planner and Cabal's build code (see [Repository layout](#repository-layout)).
The package is a ship of Theseus: it stays, and its inherited code is
replaced piece by piece with Lattice's own `Latti.*` modules, which is where
new pieces go. The inherited code is not the design, and it knowingly
departs from several planned items (`DESIGN.md` §17).

**`DESIGN.md` is the authoritative record of what Lattice is.** Read it before
any design discussion. It marks each item as **implemented** (built and
working in `latti`, as the design describes), **partial** (complete design,
part of it built: the item says what works and what is missing),
**planned** (not built, with a complete and coherent design) or **open**
(proposed, without a complete design), and lists the non-goals with their
reasons. Prefer splitting a feature into implemented and planned items;
use partial only where splitting would break up one idea. Keep this file
for how to work in the repository; keep `DESIGN.md` for what Lattice is.
**The backlog** (`backlog/`) is the implementation plan: the work that
remains, as tasks with their dependencies and milestones ("The backlog",
below). Other files cite a task by its ID (`TASK-15`), or a
group of tasks by the label they share (the `planning` tasks).

Rules for this phase:

- Treat design questions as the deliverable. Answer them, argue for a
  recommendation, and stop. Do not start implementing `latti` until asked.
- When proposing a feature, say what cabal and stack do today, what Buck2,
  `cargo` or `uv` do, and what Lattice should do and why. Prefer one
  recommendation to a survey of options.
- Items marked implemented, partial or planned in `DESIGN.md` are the
  current answer, not a fixed constraint. Do not reopen one by accident or without a reason. When
  there is a reason (new evidence, a better design, a cost the decision
  did not foresee), say plainly that it would change the decision,
  recommend the change, and let the user decide. Do not design around a
  decision the reason undermines, or argue that a proposal leaves it
  intact when it does not.
- Feature cuts are decisions too. When something is deliberately left out,
  record it in `DESIGN.md` with the reason, so the question is not reopened
  by accident.
- When a decision is made in conversation, update `DESIGN.md` in the same
  session. Move items between open, planned and implemented rather than
  duplicating them: an open item becomes planned when its design is
  complete, partial when `latti` does part of it as designed, and
  implemented when `latti` does all of it and it works. Something the prototype does differently from the
  design stays planned, and §17 says what the prototype does.
- **No file carries its own history.** Every file states its current
  content only: no dates of decisions or changes, no "rewritten",
  "clarified", "was X, now Y", "until DATE", no changelog sections. The
  history is in jj. Dates that are data stay:
  index states, the dataset a measurement used, fixtures and examples.
  `latti-parsing/CHANGELOG.md` is a release changelog, which is its job;
  its entries describe the net change of a release, not how it was made.
  `backlog/` is a tracker, which is its job too: a task carries its
  status, its dates, its notes and its final summary.
- Avoid inheriting cabal's implementation choices by reflex. When a design
  question comes up (store layout, project file, optional stanzas, …), ask
  what Buck2, `uv`, `cargo` and Go do before assuming cabal's answer.

## Decisions to keep in mind while working here

The full list, with rationale, is in `DESIGN.md`. The ones that shape work in
this repository:

- Lattice builds `.cabal` packages **without using the Cabal library**,
  meaning the `Cabal` build library and `Setup.hs`. The parsers here exist for
  that reason.
- **`Cabal-syntax` parses in exactly one place**, `cabal-parsing-description`,
  for the field grammars and the `GenericPackageDescription` type. Do not
  spread that dependency. The package takes the value parsers over field
  by field, each with the differential at zero; a field Lattice does not
  act on is never parsed, and accepting more than cabal is never a problem
  (`DESIGN.md` §7). Lattice's package model is its own (partial,
  `DESIGN.md` §2): the fields Lattice acts on, not a
  `GenericPackageDescription`, and `latti` reads every `.cabal` file it
  plans with by it. `latti-hackage` uses `Cabal-syntax` for types only
  (`DESIGN.md` §7). The `latti/` prototype (`DESIGN.md` §17) uses it for
  the types of the solver, the lock and the plan, and for the
  `PackageDescription` it renders from the model for its inherited Cabal
  code; its library and executable hide `Cabal-syntax`'s `.cabal` parser
  (`mixins`), and only its sublibrary `cabal-reduce`, for the derived
  index, depends on `cabal-parsing-description`. These are the documented
  exceptions; they do not license others.
- The **`Cabal` library may appear as source in the store**, as a dependency
  of Setup executables for Custom packages (and Hooks packages until
  `latti-hooks` exists) and of `latti-hooks` itself. Lattice never links it.
  Configure packages are built natively, with a configure action
  (`DESIGN.md` §3).
- **Windows is tier 1 from day one.** Lattice's own code never relies on
  Unix-only features or semantics. `DESIGN.md` §14 lists the concrete rules.
- **Per-module compilation of workspace packages (dependencies compile per
  component with `ghc --make`), a global action-keyed store, no per-project
  build directory.** These are planned; designs that assume a
  `dist-newstyle` equivalent are wrong.

Rules for keeping `DESIGN.md` coherent:

- One place per decision. When a decision changes, rewrite the sentence
  where it lives. Never append a paragraph that leaves an older
  contradicting sentence standing. Before writing, grep
  `DESIGN.md` for the phrase you are changing and every section the
  change touches; the slogans ("exactly one dynamic step", "never calls
  `ghc --make`") are the ones that go stale.
- An alternative the design does not take goes in the section's
  *Rejected* list with its reason, so it is not proposed again by
  accident. Write it as an alternative and why not, never as the story of
  when it was in force or replaced.
- Use the terms in the Vocabulary section. Do not introduce synonyms
  (local package, project package) for a defined term (workspace
  package).
- An item that depends on an open one is open itself, or splits the open
  part out with a pointer to its §16 item. Every §16 entry has: the sections it touches, the
  options, one-way or two-way with the reason, what settles it, when.
- Closing an open question: move the answer into its section as planned,
  delete it from §16, renumber, and fix every reference
  (`rg '§16' --glob '!DESIGN.md'`).
- Section numbers §1 to §17 never change; add `###` subsections instead.
- The design sections (§1 to §15) state the design. What the `latti`
  package does differently goes in §17 only, with a one-line pointer
  from the section it departs from.
- Evidence tables keep the index date they were measured on.
- Before ending a design session: re-read every section the session's
  decisions touch, not only the paragraph written.
- Every milestone of the backlog that lands triggers a consistency review
  of `DESIGN.md`: re-read it whole for sentences that later decisions
  contradict, and rewrite them.

## Repository layout

Seven Haskell packages. Six form one cabal project (`cabal.project` at the
root). `differential/` has its own `cabal.project`.

| directory | what it is |
|---|---|
| `latti-parsing/` | The field layer: lexer and parser for the `.cabal` / `cabal.project` format, bytes to `[Field Position]`. A single-pass reimplementation of `Cabal-syntax`'s field layer on vendored `flatparse`-style combinators. Depends only on GHC boot libraries. `GRAMMAR.md` is the specification. |
| `cabal-parsing-description/` | Everything from `[Field Position]` to a `GenericPackageDescription`: old-syntax desugaring, sections, conditionals, common stanzas, post-parse checks. Uses `Cabal-syntax`'s `FieldGrammar`, with value parsers of its own for the largest fields. |
| `latti-package/` | Lattice's package model (`DESIGN.md` §2): what a `.cabal` file says of the fields Lattice acts on, with each component's build fields in guarded blocks, and its parser over `latti-parsing`'s fields. Depends only on GHC boot libraries; its oracle is `model-differential` in `cabal-parsing-description`, against the same projection of `Cabal-syntax`'s description. `latti` reads every `.cabal` file it plans with by it; its conversion to the solver's types (`Latti.Package.Solver`, oracle `solver-differential`) and its rendering as Cabal's `PackageDescription` (`Latti.PackageDescription`, oracle `description-differential`) are in `latti`. |
| `latti-hackage/` | The derived index: every `.cabal` revision in a repository's index, reduced to the form the solver reads and keyed by its tar block. A copy of `pubgrub-hs`'s store, kept in step with it until latti is published. Depends on `Cabal-syntax` for types only (`DESIGN.md` §7). |
| `latti-engine/` | The build engine (`DESIGN.md` §11): a suspending scheduler on STM and a rebuilder on constructive traces, over a first-order action graph whose edges are paths (§8). Generic in the action type; nothing of Cabal or GHC in it. `latti build` runs its action graph through it (`Latti.Build`). It also runs planning's tasks (`Latti.Engine.Task`; §11, "Planning tasks"): keys, inputs, and tasks that declare what they need before they compute. |
| `differential/` | Runs `latti-parsing` and `Cabal-syntax`'s field parser side by side over a corpus and reports every disagreement. Also holds the field-layer benchmark. |
| `latti/` | Prototype `latti` (`build`, `test`, `run`, `plan`, `lock`, `update`): cabal-install's `ProjectPlanning` with the rest of cabal-install cut away, its builds run through `latti-engine`, a reader for a subset of `cabal.project`, and the package model (`latti-package`) for every `.cabal` file it plans with, rendered as Cabal's `PackageDescription` for the inherited code. Carries the build code of `Cabal` and the types of `cabal-install-solver` as source, cut down the same way; resolves with PubGrub (`pubgrub` and `pubgrub-cabal` from Hackage); depends on `Cabal-syntax` only, with its `.cabal` parser hidden. Its sublibrary `cabal-reduce` is the derived index's reading through `cabal-parsing-description`, the one `.cabal` parse by `Cabal-syntax` in `latti`. Module names follow upstream, but diffability against upstream is not maintained (`DESIGN.md` §17). |

Each package but `differential/` has a README that explains what changed
relative to the original and why; `differential/cabal.project` says how to
run the differential. Read it before touching that package.

## Sibling checkouts

Several directories next to this repository are reference material or build
inputs. Paths are relative to the parent of this repository.

| directory | what it is |
|---|---|
| `pubgrub-hs/` | The solver, `pubgrub` and `pubgrub-cabal`. `latti` takes the released versions from Hackage; the checkout is for working on the solver itself. Not needed to build anything. |
| `cabal/` | A checkout of `haskell/cabal`. Its `.cabal` and `.project` files are the corpus the differential tests take as an argument. Not needed to build anything. |
| `ghc-make-deps/` | GHC frontend plugin that emits a component's module dependency graph as Makefile and JSON. Out-of-tree packaging of GHC MR !11994. Its code, merged into one module, is the dependency plugin `latti` bundles (`DESIGN.md` §10). |
| `ghc-deps/` | Earlier experiments on the same problem: a GHC API driver, a hie-bios cradle probe, and a shell prototype that derives sources from a `.cabal` file. |
| `build-systems-a-la-carte/` | The *Build Systems à la Carte* papers, slides, the reference `build` library, and a small experimental build-system framework with Shake-like and Buck2-like implementations. |
| `haskell-tuf/` | A TUF client: `tuf-core`, `tuf-repository`, `tuf-client`, `tuf-hackage`. The index over TUF is to be built on it (`TASK-37`). Not needed to build anything. |
| `build-env/` | A reference for computing, fetching and building a plan into a package database through `Setup`. Not needed to build anything. |

## Building and testing

`Cabal-syntax` 3.18 and the solver, `pubgrub` and `pubgrub-cabal`, come
from Hackage; `differential/` builds on its own. The differential tests
also take the cabal repository's own files as a corpus, from a sibling
checkout. That layout is fixed:

```
<parent>/latti        (this repository)
<parent>/cabal        (a checkout of haskell/cabal)
```

Toolchain: GHC 9.12.2 and cabal from ghcup, plus `ninja`. `mise.toml` is
for dogfooding: `mise run bootstrap` builds `latti` with `ninja` from the
committed export under `bootstrap/` (one per platform and GHC installation,
made by `latti plan --format ninja` from `latti.lock`) and installs it
into `.local/bin` (ignored), which mise puts on `PATH` inside the
checkout. Rerun it to pick up changes; nothing rebuilds it
automatically. When the plan, the lock or the exporter changes, `mise run
bootstrap-export` rewrites the export and it is committed; `mise run
bootstrap-check` is CI's fixpoint check, that the bootstrapped `latti`
writes the committed export back unchanged. `mise run bootstrap-cabal`
builds it with cabal, for a machine without an export. A change that must
not change any export is checked with `mise run export-diff -- OLD NEW`
(`bootstrap/export-diff.sh`): the two `latti` executables must write
byte-identical JSON and Ninja plans for the repository and every project
under `latti/test/projects`, offline, from a copy of latti's cache.

```console
# from the repository root: latti-parsing, cabal-parsing-description, latti-package, latti-hackage, latti-engine, latti
cabal build all
cabal test all                 # every package's test suites; no reference needed

# field-layer differential tests and benchmark
cd differential
cabal run differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
cabal run differential -- ../../cabal
cabal run differential -- --fuzz 200000
cabal run differential -- --fuzz-lines 500000
cabal run bench -- ../../cabal

# the latti prototype, from the repository root
cabal build latti
cabal test latti
LATTI_CACHE_DIR=/tmp/latti-cache cabal run latti -- update   # latti's own index, never cabal's
LATTI_CACHE_DIR=/tmp/latti-cache cabal run latti -- build --dry-run
cabal run latti-projects         # end-to-end: builds latti/test/projects from an empty .latti
sh bootstrap/export-diff.sh OLD NEW   # two latti executables write the same exports (about a minute)

# the package model at the solver's boundary (DESIGN.md §2), from the repository root
cabal run solver-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
cabal run solver-differential -- ../cabal

# the package model as Cabal's PackageDescription against finalizePD (Latti.PackageDescription)
cabal run description-differential -- --lock latti.lock --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar latti/test/projects
cabal run description-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
cabal run description-differential -- ../cabal

# GenericPackageDescription differential test
cd cabal-parsing-description
cabal run gpd-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
cabal run gpd-differential -- ../../cabal

# package model differential test (DESIGN.md §2)
cabal run model-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
cabal run model-differential -- ../../cabal

# how often Hackage would force a universal lock to fork (DESIGN.md §5)
cabal run platform-forks -- ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
cabal run platform-forks -- ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar --all-versions

# real projects, built with latti from a pinned release (harness/README.md)
harness/run hls -- -j            # haskell-language-server; local only, not CI
```

The bar for a parser change is **zero disagreements** with the reference on
the full Hackage index plus the cabal repository's own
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
  name obscures the rule (`desugar`, not cabal's `sectionizeFields`). When a rule is
  strange, a comment says what it is and why it exists.
- **Paths carry their root** (`DESIGN.md` §8). In `Latti.*`
  code a path is a `Latti.Path.Rooted`: a root, a value naming a
  directory whose place the layout decides, and a `RelPath` below it,
  which is never absolute and never climbs. It is the one path type of
  `Latti.*`, and resolves to an `OsPath` where a path meets the file
  system, a process or a renderer. Cabal's `SymbolicPath` appears only
  where it enters, from `Cabal-syntax`'s package description and from
  inherited `Distribution.*` code until that is replaced; convert it to a
  rooted path there, with the root of the package it is relative to,
  rather than passing it on.
- **`OsPath`, four types of text, no order by accident** (`DESIGN.md`
  §14, *Paths, text and order*). A path is an `OsPath`, never a
  `FilePath`, in the inherited `Distribution.*` modules too; an ASCII
  literal is made with `unsafeEncodeUtf`. Text a person reads is `Text`,
  arguments and the environment are `OsString`s, a file written whole is
  a `ByteString` builder, and a value with a meaning (a name, a hash, a
  rule, an error) has a type of its own. `FilePath` and `String` appear
  only in the module that calls a library taking them (`process`,
  `Cabal-syntax`). Errors that do not depend on each other accumulate in
  a `Validation (NonEmpty e)` (`Latti.Package.Validation`, the vendored
  copy of `validation-micro`), never an `Either [e]`. An output's order
  is sorted by a named comparison, or the code says that it takes a
  map's keys' order and why. The existing code does not follow these yet
  (`DESIGN.md` §17); new code does.
- **Vendor rather than depend** when a dependency would disqualify the package
  from being a GHC boot package. Keep the vendored slice minimal, internal,
  and licensed correctly.
- **Test the set by enumerating it.** Corpus tests and fuzzing are necessary
  but were not sufficient; the golden suite pins one case per byte value for
  exactly that reason.
- **Honest READMEs.** Each package README answers "is it the same parser?" and
  "is it faster?" with measured numbers, and says plainly when the answer is
  no.
- **The CLI follows clig.dev** (`DESIGN.md` §13). Use the `cli-guidelines`
  skill for any work on `latti`'s commands, flags, help, output, errors or
  exit codes; it lives in `~/.claude/skills/`, not in this repository, so
  read <https://clig.dev> directly if it is missing. Decisions in
  `DESIGN.md` §13 override the guide, and a deliberate departure from it is
  recorded there with its reason.
- Language: `Haskell2010` for libraries, `GHC2021` for executables. Every
  component imports the `warnings` common stanza (`-Wall -Widentities
  -Wcompat -Wincomplete-uni-patterns`). Libraries build with `-O2`.
- Commit messages follow `type(scope): summary`, for example
  `fix(latti-parsing): add + to the $symbol' character class`. The body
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

## The backlog

The work that remains is tasks in `backlog/`, read and changed with the
`backlog` CLI (below). `DESIGN.md` says what Lattice is; a task says what
is left to do and why, and points at the section it builds.

- **A task is something we know how to do.** The statuses are `To Do`,
  `In Progress` and `Done`; there is none for work that is not designed.
- **Every task has a type** (`--type`), and the type says what finishes
  it:
  - `spike`: something to figure out (next rule);
  - `feature`: `latti` does something it did not: a command, a field, an
    output, a kind of source, a shape of the graph;
  - `enhancement`: what `latti` does stays the same and is done better:
    faster, stricter, or by Lattice's own code in place of inherited
    code. Its oracle is usually that the exports do not move;
  - `chore`: the repository, CI, tests and tooling, with no change to
    what `latti` does;
  - `docs`: documentation only;
  - `bug`: `latti` does something `DESIGN.md` or its own documentation
    says it does not;

  A task of any type but `spike` carries the Definition of Done defaults.
- **What needs figuring out is a spike** (`--type spike`). Its acceptance
  criteria are that a design is produced, in `DESIGN.md`, and that new
  actionable feature tasks are created for it. Whatever depended on the
  spike then depends on those tasks. A spike has no Definition of Done
  items (`--no-dod-defaults`).
- **Drafts** (`backlog draft create`) are the inbox, the place for
  something we are not sure is a task yet, and the place for something
  we need to review before it is one. A draft has an ID of its own
  (`DRAFT-1`): promoting or demoting changes the ID and drops the
  dependencies on it, so a task that `DESIGN.md` cites or another task
  depends on is not demoted without fixing both.
- **A dependency is a hard prerequisite.** The task cannot be done, or
  its acceptance criteria checked, without the other. An order that only
  avoids rework, or that is merely preferred, goes in the description and
  the priority, never in a dependency.
- **No task exists only to gather others.** Tasks that belong together
  share a label (`planning`, `session`), which is also how another file
  cites them.
- **A subtask is a step of its task's implementation plan**
  (`backlog task create -p`), one that would make no sense as a task by
  itself. A task that involves many changes, or delicate ones, is broken
  into steps, so that we know where we are and every step ends with the
  build and the tests passing. The parent is the piece of work: it holds
  the acceptance criteria, the milestone and the dependencies, and it is
  done when its own criteria hold. A subtask has its parent's type.
  Nothing outside the task depends on a subtask or cites it: a step that
  something else needs, or that makes sense by itself, is a task.
- **Milestones are not sequential.** A milestone's done-when is a `chore`,
  the work of running its acceptance test; it depends on the tasks it
  needs, never on another milestone's.
- **Done tasks** stay on the board until their milestone lands, and are
  archived then (`backlog task archive`).
- **A task that closes a `DESIGN.md` §16 item, or moves an item between
  open, planned and implemented**, updates `DESIGN.md` in the same
  session, and every task that cites what changed (`backlog search`).

<!-- BACKLOG.MD GUIDELINES START -->
<!-- backlog.md-instructions-version: 1.55.3 -->
<CRITICAL_INSTRUCTION>

## Backlog.md Workflow

This project uses Backlog.md for task and project management.

**At the beginning of each conversation in this project, run `backlog instructions overview` before answering or taking action. Re-read it only if you have not read it yet in the current conversation.**

Use the overview to decide whether to search, read, create, or update Backlog tasks.

Before task lifecycle actions, read the matching detailed guide:
- `backlog instructions task-creation` before creating or splitting tasks
- `backlog instructions task-execution` before planning, changing status or assignee, adding a plan or implementation notes, or implementing task work
- `backlog instructions task-finalization` before checking acceptance criteria, writing final summaries, or moving tasks to terminal statuses

Use `backlog <command> --help` before running unfamiliar commands. Help shows options, fields, and examples.

Do not edit Backlog task, draft, document, decision, or milestone markdown files directly. Use the `backlog` CLI so metadata, relationships, and history stay consistent.

</CRITICAL_INSTRUCTION>
<!-- BACKLOG.MD GUIDELINES END -->
