---
id: TASK-183
title: A download that meets a transient failure is tried again
status: To Do
assignee: []
created_date: '2026-12-02T06:57:08Z'
labels:
  - sources
dependencies: []
priority: low
type: enhancement
ordinal: 198500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A download fails the whole build on the first transient error from the server. Seen on 2026-12-02: `cabal run latti-projects` failed its `hooks` fixture because hackage.haskell.org answered HTTP 503 to four `.cabal` revision downloads of the exported Ninja build; the same run passed minutes later with nothing changed. Whoever bootstraps `latti` from the committed export, or runs CI, meets this as a red build that a second run turns green.

There are two download paths and neither tries again: the Ninja export's fetch command (`curl -fsSL -o`, `Latti.Export.Ninja`), and `latti`'s own downloads for `update` and for sources, through the transport inherited from cabal-install (`Distribution.Client.HttpUtils`), which like cabal makes one attempt. `cargo` retries a spurious network error three times by default (`net.retry`), and `uv` three times (`UV_HTTP_RETRIES`). Recommended: the same, three more attempts with a growing wait, for the failures that say nothing about the file (a connection that fails or times out, HTTP 408, 429 and 5xx), and never for an answer that is about the file (404, a hash that does not match). `curl --retry` draws that line already, for the export on every platform.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A fetch of the exported Ninja build that gets HTTP 503 and then the file succeeds, checked against a local server that fails the first request
- [ ] #2 A download by `latti` itself (`latti update`, a source it fetches) does the same, checked the same way
- [ ] #3 An answer about the file, HTTP 404 or a hash that does not match, fails at once with one attempt made
- [ ] #4 When every attempt fails, the error names the URL, the last failure and the number of attempts
- [ ] #5 The exports change only in the fetch command, and `mise run bootstrap-export` rewrites the committed one in the same commit
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
