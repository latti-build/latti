# Real-project harnesses

Scripts that check `latti` can build real projects, not just the fixtures in
`latti/test/projects`. Each one downloads a pinned release of a project,
gives it a project file latti reads, builds every component with
`latti build`, and checks that a second `latti build --locked` is "Up to
date". They are local tools, not part of `cabal test` or CI. They need
GHC, `curl`, `tar` and network access.

```console
harness/run hls                   # build haskell-language-server
harness/run hls -- -j             # arguments after -- go to latti build
harness/run hls -- --dry-run      # plan only
harness/run --fresh hls           # fresh source tree, empty store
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
| `cache/` | `LATTI_CACHE_DIR` for every harness: the index, tarballs and the store |
| `PROJECT/NAME-VERSION/` | the unpacked source, built in place |
| `PROJECT/build.log` | the output of the last build |

The source tree, its `latti.lock` and `dist-latti/`, and the store are
kept between runs, so a second run is incremental. `--fresh` removes the
source tree and empties the store; the index and downloaded package
tarballs stay. The index is downloaded on the first run only; `--update`
refreshes it.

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
index state; latti plans at that state and solves around the empty lock.
The value has to be the timestamp of an index entry, the last one at or
before upstream's `index-state`: latti compares the lock's index state
with the one planning lands on and refuses a lock that looks newer than
the index. latti's own lock replaces the seed after the first build.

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
3. Set `index_state` to upstream's `index-state`. Unless that is an
   entry's timestamp, the first build fails with "latti.lock was made with
   the package index as of …, and the newest index here is from T": T is
   the value to use. Delete `latti.lock` from the source tree and run
   again.
4. Run with `--fresh`.

## Projects

| project | release | notes |
|---|---|---|
| `hls` | haskell-language-server 2.15.0.0, from GitHub | the six packages of upstream's `cabal.project`, with test suites and benchmarks; the translation is for GHC 9.12 |
