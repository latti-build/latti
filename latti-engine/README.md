# latti-engine

The build engine: the executor of `DESIGN.md` §11, over the action graph of
§8. A suspending scheduler on threads and STM, a rebuilder on constructive
traces, and the database that keeps the traces between runs. It is generic
in the action type and knows nothing of Haskell, GHC or Cabal; `latti` hands
it its actions through a record of functions (`Rules`) and runs them itself.

In the prototype it runs `latti build`'s action graph (`Latti.Build`), in
place of cabal-install's `Rebuild` monad, its file monitors and its
two-level job control. It is the engine M0 then grows: it gains the
content-addressed store of §9, and the compile node splits per module.

## What it is

Six modules, one step each.

| module | what it does |
|---|---|
| `Latti.Engine.Path` | The engine's path: a normalised `FilePath` as its UTF-8 in one byte array, so that the maps keyed by paths compare with `memcmp`. Paths enter as `FilePath` through `Rules` and become `Path` once, when the graph is made; one already normalised is taken as it is, which a one-pass check sees on POSIX. |
| `Latti.Engine.Rules` | What the engine asks of an action: key, a digest of its command, inputs, order-only inputs, outputs, the edge file it reads first, how to run it, what it discovered it read. The graph: actions by key and the producer of every output path. Refuses duplicate keys, two writers of one path, static cycles. |
| `Latti.Engine.Digest` | SHA-256 digests; the digests of files on disk through a cache keyed by modification time and size. |
| `Latti.Engine.Trace` | A trace per run: the command's digest, input digests, discovered-input digests, output digests. Up to eight per key. The database, CBOR on disk, written to a temporary name and renamed. |
| `Latti.Engine.Rebuilder` | Does the action have to run? The two-step lookup: the traces with this command and these inputs, then one whose discovered files and outputs are still what it recorded. Names the first difference. |
| `Latti.Engine.Scheduler` | `build`: demand claims a key or waits for whoever did, inputs are fetched concurrently, the edge file is the one sequential step, a semaphore bounds running actions, failure is a value. `check`: the dry run. |

Edges are paths. An action names what it reads; the graph says who writes
it; a path nobody writes is a source and is hashed. A dependent's trace holds
the digest of the file it read, not of the action that wrote it, so an
action that reruns and writes the same bytes stops the rebuild there (early
cutoff, per output). The engine does not know that an interface file should
hash by its ABI hash; that refinement is a digest function per path kind,
and comes with per-module compilation.

## What it is not

- **Not Shake.** Shake keys its database by path and rule in a per-project
  `.shake` directory and its rules are closures; §9 keys the store by action
  digest and §8 wants the graph as a value. This is the part of Shake that
  Lattice uses, about 950 lines with comments, over a graph it already has.
- **Not an incremental query engine.** Nothing here memoises planning
  (DESIGN.md §8). The graph is recomputed every run and handed
  in whole.
- **No content-addressed store yet.** Outputs live where the actions write
  them; a trace whose outputs are gone or changed is rebuilt, not restored.
  Several traces per key are kept so that the store, when it comes, has
  something to serve.

## Limits, known

- A cycle through the edges a discovery file adds is caught only on the
  chain that meets it (the demand stack), not across two chains waiting on
  each other.
- A file modified within the clock's resolution after it was stamped, with
  the same size, is taken as unchanged by the stamp cache, like Ninja's
  modification times and Shake's `ChangeModtimeAndDigest`. An action's
  outputs are hashed afresh after it runs; checking an earlier trace's
  outputs goes through the stamp cache like any other file.
- The database is one file, loaded whole and written whole. `DESIGN.md` §16
  item 11, the trace format, is open until measured.

## Tests

`cabal test latti-engine` runs `test/Engine.hs`: a toy graph of actions on
text files, exercising the first and second build with the database
reloaded from disk, an edit's reach, early cutoff, a discovered input, an
edge file adding and dropping inputs, a failure and what it skips, a deleted
output, a missing source, the dry run's answers, and the graph's refusals.
