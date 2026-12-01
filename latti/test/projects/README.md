# End-to-end fixtures

One small project per build path latti has to get right. `latti-projects`
(`test/Projects.hs`) copies each one to a scratch directory, builds it with
the `latti` executable from a fresh build directory, checks what the project
promises, and checks that a second run is "Up to date". The first build
writes `latti.lock`; the later steps run with `--locked`, so they plan from
the lock without solving, and a second run that is "Up to date" shows the
plan from the lock has the solver's unit ids. The buildable projects but
`custom` and `hooks` also check the separation of sources and outputs
(`DESIGN.md` §8): with `.latti/build` deleted, `latti plan` prints the
same plan before a build and after it, and a build with the project's
files and the unpacked dependencies under `.latti/src` made read-only
succeeds (on Windows a read-only directory stops nothing, so that check
is weaker there). Each buildable project also deletes its `.latti` and
runs `latti lock --locked`, which must not solve. Planning keeps its
session between runs, and its oracle is a plan made from nothing
(`DESIGN.md` §8): in `with-split`, after an edit to the package's
`.cabal` file, after one to the project file, after one that names the
`ghc` on the PATH by another path to it (`with-compiler:`), which the toolchain
is probed again for, and after one to the lock, which is then for
another compiler and does not fit, `latti plan`
as JSON and as a Ninja build, brought up to date from what planning kept
before the edit, must be byte for byte what it writes, and say what it
says, with nothing kept, and must not be the plan before the edit. A difference fails the suite and
names the file edited. After that, `with-split`
gains a dependency (`splitmix`) and a tighter bound on
`split`, which the lock does not fit: `build --locked` must refuse without
solving, and `latti lock` must solve around the lock, adding `splitmix`
without moving `split`, then moving `split` without moving `splitmix`.
Then its project file gains a constraint the lock does not meet, on
`split`'s version and then on a flag of `async`, added for it: `build
--locked` must refuse, naming the constraint and the locked package, and
`latti lock` must move that package and no other. Last, a constraint
sets a manual flag of `splitmix`, which the lock does not record: `latti
plan` must show the flag and the option it gives the compiler, from the
lock as it is, without solving, and with no lock. And a constraint rules
out `containers` as the compiler has it installed, which the lock has no
entry for: `build --locked` must refuse, naming the constraint and the
installed package, and `latti lock` must add `containers` from source and
move nothing that was locked.
The export is checked in a second, fresh copy of each buildable project:
`latti plan --format ninja` writes the build, `ninja` runs it (fetching
the dependencies from Hackage itself), a second `ninja` has nothing to
do, `ninja test` passes, and the executables it built print what the
build's did; `with-split` also checks `latti plan` prints JSON with its
edges. Without `ninja` on the PATH the export checks are skipped, and
say so. Run it from the repository root:

```console
cabal run latti-projects                 # finds latti with `cabal list-bin latti:exe:latti`
cabal run latti-projects -- /path/to/latti
```

It needs GHC, `ninja` and network access. The scratch directory's package cache is
kept between runs: the first run downloads the Hackage index with
`latti update` (about 140 MB), later runs only update it, and the
dependencies it lacks are downloaded as needed. Everything else, every
unit's build included, starts empty each time. It is not part of `cabal test`.

| project | what it covers |
|---|---|
| `with-split` | a library with a generated `Paths_with_split` among its modules, an executable and a test suite depending on `split` from Hackage: a dependency's build, the project's build, and running a test; `latti run` on the executable, with no program, on the test suite, with an exit status passed through, and after a source change, standard output holding only the program's |
| `backpack` | a signature, an implementation and an executable that instantiates the signature: mix-in linking and `instantiateInstallPlan`; then a hand-set index state in the lock, between two index entries (accepted and kept as written) and past the newest one (refused) |
| `configure` | `build-type: Configure`, in-library: the configure action runs the package's `configure` script for the library unit and the executable unit, and the `.buildinfo` it writes reaches both; after a source edit the build skips configure and still merges the `.buildinfo` of the last run |
| `discovered` | what the build learns only by running (DESIGN.md §11): a header a module includes through CPP, reported by the module graph (the dependency plugin, or `ghc -M` where the plugin cannot run); a header the library installs, which the executable's main module includes, and with the library made not to compile `latti build --keep-going` still writes the executable's module graph (DESIGN.md §8); a file a Template Haskell splice declares with `addDependentFile`, read from the interface dump; a header a C source includes, from the C compiler's dependency file. Each edit rebuilds the library and relinks the executable, whose own sources did not change, through the library's archive; an edit to a file nothing reads leaves the build up to date. The export tracks the two headers, not the splice's file |
| `preprocessed` | the C files preprocessors write: an `hsc2hs` module whose `#def` defines the C function it imports, a `c2hs` module that needs a C wrapper (a struct passed by value) and one that needs none, for which latti writes an empty C file; c2hs is built from Hackage as a build tool. Each C file is compiled, its object placed where it is declared, and linked |
| `custom` | `build-type: Custom` with `setup-depends: base, Cabal`: the external Setup executable, compiled against a Cabal built as a dependency |
| `hooks` | `build-type: Hooks` with `setup-depends: base, Cabal-hooks`: `SetupHooks.hs` beside the generated Setup, which is compiled against the setup dependencies plus the Cabal that `Cabal-hooks` brings into the setup closure, both built as dependencies |
| `relax` | `allow-newer:` and `allow-older:`, by locking alone, never built: the package's own bound on `split` admits no release until the field relaxes it, in each form (`all`, `DEP`, `PKG:DEP`, `*:DEP`, `PKG:^DEP`), solved afresh each time; the lock is accepted by `--locked`, and refused once the field is gone. Then a dependency's bound: `split-0.2.3.4` needs `base <4.17`, which `allow-newer:` drops, and `boxes-0.1.3` needs `split >=0.2` where the package asks for `split-0.1.2.3`, which `allow-older:` drops |
| `custom-no-setup` | `build-type: Custom` without a `custom-setup` stanza, in a `cabal-version: >=1.10` file (from 1.24 on, the parser already refuses one): planning refuses it, naming the package and the fix |
