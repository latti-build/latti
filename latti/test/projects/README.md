# End-to-end fixtures

One small project per build path latti has to get right. `latti-projects`
(`test/Projects.hs`) copies each one to a scratch directory, builds it with
the `latti` executable against an empty store, checks what the project
promises, and checks that a second run is "Up to date". Run it from the
repository root:

```console
cabal run latti-projects                 # finds latti with `cabal list-bin latti:exe:latti`
cabal run latti-projects -- /path/to/latti
```

It needs GHC and network access. The scratch directory's package cache is
kept between runs: the first run downloads the Hackage index with
`latti update` (about 140 MB), later runs only update it, and the
dependencies it lacks are downloaded as needed. Everything else, the store
included, starts empty each time. It is not part of `cabal test`.

| project | what it covers |
|---|---|
| `with-split` | a library, an executable and a test suite depending on `split` from Hackage: a store build, an inplace build, and running a test |
| `backpack` | a signature, an implementation and an executable that instantiates the signature: mix-in linking and `instantiateInstallPlan` |
| `custom` | `build-type: Custom` with `setup-depends: base, Cabal`: the external Setup executable, compiled against Cabal from the store |
| `hooks` | `build-type: Hooks` with `setup-depends: base, Cabal-hooks`: `SetupHooks.hs` beside the generated Setup, and the Cabal dependency the planner adds to every Hooks package, so the Setup compiles against Cabal from the store |

Known and not asserted: a `latti build` right after a `latti test` rebuilds
the test-suite component once. `test` builds it as a test target, but the
build file monitor records only build targets as built, so the next `build`
does not find it. Inherited from cabal-install's builder.
