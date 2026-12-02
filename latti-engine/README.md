# latti-engine

The build engine: the executor of `DESIGN.md` §11, over the action graph of
§8. A suspending scheduler on threads and STM, a rebuilder on constructive
traces, and the database that keeps the traces between runs. It is generic
in the action type and knows nothing of Haskell, GHC or Cabal; `latti` hands
it its actions through a record of functions (`Rules`) and runs them itself.
It also runs planning's tasks (§11, "Planning tasks"), whose values are
Haskell values where an action's are files.

In the prototype it runs `latti build`'s action graph (`Latti.Build`), in
place of cabal-install's `Rebuild` monad, its file monitors and its
two-level job control. It gains the content-addressed store of §9
(`TASK-118`), and the compile node splits per module (`TASK-15`).

## What it is

Six modules for the action graph, one step each, and one for planning
tasks.

| module | what it does |
|---|---|
| `Latti.Engine.Path` | The engine's path: a normalised `OsPath`, one array of the platform's code units, so that the maps keyed by paths compare with `memcmp` and a path reaches the file system with no encoding in between. A caller makes a `Path` of each path its `Rules` name; one already normalised is taken as it is, which a cheap check sees on POSIX. The engine holds no `FilePath`: it reads and writes through `System.Directory.OsPath` and `file-io`. `Path`s are ordered as the platform's representation is, which is not one order on every platform. |
| `Latti.Engine.Rules` | What the engine asks of an action: key, a digest of its command, inputs, order-only inputs, outputs, the edge file it reads first, how to run it, what it discovered it read. The graph: actions by key and the producer of every output path. Refuses duplicate keys, two writers of one path, static cycles. |
| `Latti.Engine.Digest` | SHA-256 digests; the digests of files on disk through a cache keyed by modification time and size. |
| `Latti.Engine.Trace` | A trace per run: the command's digest, input digests, discovered-input digests, output digests. Up to eight per key. The database, CBOR on disk, written to a temporary name and renamed. |
| `Latti.Engine.Rebuilder` | Does the action have to run? The two-step lookup: the traces with this command and these inputs, then one whose discovered files and outputs are still what it recorded. Names the first difference. |
| `Latti.Engine.Scheduler` | `build`: demand claims a key or waits for whoever did, inputs are fetched concurrently, the edge file is the one sequential step, a semaphore bounds running actions, failure is a value. `check`: the dry run. |

| `Latti.Engine.Task` | Planning tasks. A key names an input, read from the world, or a task. A task is rounds of declared needs: `Needs` is applicative and nothing more, so a round's keys are known before anything is computed, and a task has no monad and no I/O. `fetch` claims a key or waits for whoever did, fetches a round concurrently, and records what each task fetched, round by round. Between sessions a `TaskDatabase` keeps, for each task with a codec, a verifying trace (round by round, the keys it fetched with the digests of their values, and the digest of its own serialised value) and the value: a trace whose keys still have those digests stands, with nothing computed and nothing read back until a task that computes, or the caller, asks for the value; a task that computes the value it had stops the rebuild. An input says how to digest what it reads, a file from its stamp. A task without a codec is computed in every session. A trace names its keys, so `Tasks` gives the key of a name too. The database is one file, CBOR, written to a temporary name and renamed, as the actions' is; the caller says where. Imported on its own, not through `Latti.Engine`. |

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
- **Not yet the rebuilder of all of `latti`'s planning.** A planning
  task has a trace and a kept value, and a session can start from what
  the one before kept. `latti` keeps its planning session between runs,
  and the first of planning's four stages is tasks in it; the rest is
  not tasks yet (DESIGN.md §11, "Planning tasks"; the backlog's
  `planning` tasks). The action graph is still handed in whole.
- **One trace and one value a task.** A task whose needs go back to an
  earlier combination is computed again; an action keeps several traces.
  The tasks' database is a file of its own, beside the actions', and its
  format is open with the traces' (TASK-16).
- **A task is taken to be the same task in every session.** A trace
  that stands gives a task its recorded value, so what a task computes
  may depend on nothing but its key and the keys it fetches. Whatever
  else decides it has to be an input the task needs: for `latti`, which
  `latti` is running.
- **Not an incremental query engine over arbitrary functions.** Planning's
  keys are a closed set of a few kinds, and a task declares what it
  needs before it computes (DESIGN.md §8).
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
- A file is stamped once a run, with one reading of its metadata, and
  again when an action of the run writes it. A file that something else
  changes while the run goes on is the file the run first saw until the
  next run, whose stamp of it differs. The metadata call is
  `System.Directory.Internal`'s, since `directory`'s stable modules read
  the modification time and the size with a call each.
- The database is one file, loaded whole and written whole. The trace
  format is open until measured (TASK-16).

## Tests

`cabal test latti-engine` runs `test/Engine.hs`: a toy graph of actions on
text files, exercising the first and second build with the database
reloaded from disk, an edit's reach, early cutoff, a discovered input, an
edge file adding and dropping inputs, a failure and what it skips, a deleted
output, a missing source, the dry run's answers, the graph's refusals,
and a file stamped once a run and again after an action writes it.
`test/Task.hs` runs a toy planning in the shape of the real one, a project
file naming package directories and a listing naming a package file: the
values, the needs known without running, the rounds recorded, an input read
once however often it is needed, a file that does not exist, an input's
exception reaching every demand, a cycle and a clash of names. Then what
a session keeps for the next, each started from the database of the one
before after a round trip through its serialised form: nothing computed
and no input read over an unchanged world, an edit's reach, early cutoff,
a file and a directory that appear where they were looked for, a kept
value read back only for a task that computes and for the caller, a task
without a codec, and a file digested from its stamp without being read.
What a session no longer keeps: a task that every task which needed it
was computed again without is gone from the database, with what only it
needed and its inputs' file digests; a task the session did not reach
stays, and the session after computes nothing; a name the key space no
longer reads is dropped.
And the database as a file: what is written is read back, no file is an
empty database, and a file that is no database, or one of another
format, is refused.

Those are chosen cases. `test/TaskModel.hs`, in the same suite, searches
the sequences: 400 random cases of edits to a world held in memory (a
file written, created or deleted, a directory made or removed), of
demands, and of demands interrupted while an input is read. Every session
starts from the database of the one before, and after every demand the
same key is asked of a session that starts from nothing: the two give the
same value or the same failure. Where every demand of a session gave a
value, the same demands are asked again at once of a session started
from what it kept, and compute no task it had not. Its toy tasks are the shapes that go
wrong in sequences: a second round named by a value of the first, a value
that survives an edit to its inputs, an input and a task that fail in
some states of the world, and a kept task over one without a codec. The
suite fails too when the cases never reach a failure, a value after a
failure, an interrupt, a demand that computes nothing or an early cutoff.
A case that fails is shrunk and printed with its seed;
`LATTI_TASK_SEED` and `LATTI_TASK_CASES` set the seed and the number of
cases. Past the demand asked again, it checks values, not how little is
computed, which the chosen cases pin.
