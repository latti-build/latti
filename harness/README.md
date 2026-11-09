# Real-project harnesses

Scripts that check `latti` can build real projects, not just the fixtures in
`latti/test/projects`. Each one downloads a pinned release of a project,
gives it a project file latti reads, builds every component with
`latti build`, and checks that a second `latti build --locked` is "Up to
date". They are local tools, not part of `cabal test` or CI. They need
GHC, `curl`, `tar`, network access, and cabal unless `LATTI` names a
latti.

```console
harness/run hls                   # build haskell-language-server
harness/run hls -- -j             # arguments after -- go to latti build
harness/run hls -- --dry-run      # plan only
harness/run --fresh hls           # fresh source tree, every unit built again
harness/run --update hls          # latti update first
LATTI=/path/to/latti harness/run hls
GHC=ghc-9.12.4 harness/run hls    # passed to latti as -w
```

Without `LATTI`, the script builds `latti:exe:latti` from this checkout
with cabal and uses that. The last line says `ok` or `FAIL`, with the
time the build took; the full output of the build is in `build.log`.

## Where it writes

Everything goes under `$LATTI_HARNESS_DIR`, by default
`$XDG_CACHE_HOME/latti-harness` (`~/.cache/latti-harness`):

| path | what |
|---|---|
| `downloads/` | release tarballs, checked against the pinned hash |
| `cache/` | `LATTI_CACHE_DIR` for every harness: the Hackage index, its derived index and the package tarballs in `packages/`, the dependencies' build logs in `logs/` |
| `PROJECT/NAME-VERSION/` | the unpacked source, built in place: every unit builds under its `.latti/` |
| `PROJECT/build.log` | the output of the last build |

The source tree, with its `latti.lock` and `.latti/`, is kept between
runs, so a second run is incremental. `--fresh` removes the source tree,
and with it every unit's build, and everything in `cache/` but
`packages/`; the index and the downloaded package tarballs stay. The
index is downloaded on the first run only; `--update` refreshes it.

## A project

`harness/PROJECT/` holds two files:

- `pin.sh`: the release (name, version, tarball URL, its sha256), the
  sha256 of upstream's `cabal.project`, upstream's index state, and where
  to ask for the latest release.
- `cabal.project`: upstream's project file in the subset latti reads
  (`latti/README.md`), with a comment saying what was left out and why.
  The script puts it in place of upstream's, which it keeps as
  `cabal.project.upstream`.

latti's project file has no `index-state`. On the first run, the script
writes a `latti.lock` with a header and no packages, carrying the pinned
index state; latti plans at that state and solves around the empty lock,
and its own lock replaces the seed after the first build, keeping the
index state.

Each run asks GitHub for the latest release and says when the pin is
behind.

### Moving a pin

1. Set `version` in `pin.sh`, delete the tarball's hash, and run the
   script: it downloads the tarball and reports its sha256. Put it in
   `pin.sh`.
2. The script then reports the sha256 of upstream's `cabal.project`.
   Compare that file (`cabal.project.upstream` in the source tree) with
   `harness/PROJECT/cabal.project`, bring the translation up to date, and
   record the new hash.
3. Set `index_state` to upstream's `index-state`.
4. Run with `--fresh`.

## Projects

| project | release | notes |
|---|---|---|
| `hls` | haskell-language-server 2.15.0.0, from GitHub | the six packages of upstream's `cabal.project`, with test suites and benchmarks; the translation is for GHC 9.12 |
