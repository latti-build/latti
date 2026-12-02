---
id: m-9
title: "A second clone builds from a shared store"
---

## Description

Done when a second clone of a `latti-projects` fixture, at another path, builds from the first clone's store and compiles no module, on Linux and on Windows, in CI, and a second clone of this repository does on Linux; an output that is gone is restored from the store and not rebuilt; and two builds at once against the store lose no trace and no output. It proves on real GHC output the content-addressed store and the persistence of traces.
