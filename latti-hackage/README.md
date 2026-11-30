# latti-hackage

The derived index: every `.cabal` revision in a repository's index, parsed
once and kept in the form the solver reads, so that a solve decodes a release
instead of parsing it.

One module, `Latti.Hackage.Store`. The name is meant for more: Hackage access
that today goes through the inherited `IndexUtils` (the incremental index
fetch, revisions, preferred versions, index states) belongs here as it is
replaced; which TUF client that code is written over is undecided
(`TASK-37`).

## Where it comes from

A copy of `pubgrub-hs`'s `Bridge.Hackage.Store` (its storage format 11), under
the same names so that the two can be compared, until latti is published and
`pubgrub-hs` depends on this package instead. The codec, the record layout and
the deferred test suites and benchmarks are the same. What differs:

| | `pubgrub-hs` | here |
|---|---|---|
| what is stored | the revision in force at one index state | every revision in the index cache |
| building | from nothing, by `pubgrub-index` | extended in place by `latti update`, with what is new |
| parsing | Cabal-syntax's parser, in the store's builder | the caller's; `latti` uses `cabal-parsing-description` |
| reading | the data file held open for a solve | opened per lookup |
| format version | 11 | 2 (its own numbering) |

Every revision, because a lock pins an index state, and a release revised
after that state has a newer block than the one the lock's state reads.
Opened per lookup, because ~19 KB of handle buffers a lookup is ~80 MB
against the 7.1 GB a haskell-language-server plan allocates with the store
(below). In exchange there is no open handle to manage, and `latti update`
can extend a store another `latti` is reading, which Windows forbids while a
handle is open.

## What it stores

Two files beside the index tarball, `derived-index.cbor` and
`derived-index.idx`. The data file is one CBOR entry per revision:
`(package, version, StoredRelease)`, where `StoredRelease` is
`pubgrub-cabal`'s *pre-environment* form of a `.cabal`: its flags and the
conditional trees of its components, with `os`, `arch` and `impl` conditions
unresolved, so one store serves every compiler and platform. The index is
the format version, then one 16-byte record `(block, offset, length)` per
entry, sorted by block, searched in place.

The key is the tar block the entry was parsed from, which names one revision
of one `.cabal` for as long as the tarball is the same file, and which the
index cache already records. A lookup also compares the package and version
stored in the entry, so a store built against another tarball misses rather
than answers wrongly. It is a cache: anything it cannot answer, the caller
parses.

The test suites and benchmarks of an entry are byte strings holding their own
encoding, decoded only when read: a solve reads them for the project's own
packages only, and they are 29% of the bytes.

It depends on `Cabal-syntax` for the types `StoredRelease` is made of, and for
nothing else: an exception to `DESIGN.md` §7, recorded there (item 3).

## Is it the same?

Yes, as far as the solver can tell. On haskell-language-server 2.15.0.0 at
index state 2026-08-26, planned with and without the store, the search is the
same (4,825 decisions, 38 conflicts) and `latti lock` writes the same lock,
byte for byte (248 packages). The store answered for 4,265 of the 4,271
releases the solve read; the other six are the project's own six packages,
which are not in an index. A release that `allow-newer` or `allow-older` may
rewrite is never looked up either; this plan read none.

## Is it faster?

Yes. The same plan, three runs each, alternating, on one machine:

| | allocation | elapsed (median) |
|---|---|---|
| parsing every release | 22.8 GB | 13.8 s |
| from the store | 7.1 GB | 7.1 s |

The first `latti update` parses all 201,378 revisions in the index in 69 s
on 16 processors, and writes 132 MB of data and a 3.2 MB index. A later one
parses only what the index gained. When it gained nothing, `latti` knows
without reading the index cache, from the sizes it recorded beside the store
(`Latti.DerivedIndex`), and the update costs the same as without the store
(~0.6 s and ~207 MB, three runs each); reading the cache to find out costs
~0.7 s and ~190 MB of peak memory more.
