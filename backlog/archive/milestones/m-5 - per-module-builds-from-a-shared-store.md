---
id: m-5
title: "Per-module builds from a shared store"
---

## Description

Done when two clones of this repository share one store and the second `latti build` compiles nothing, with each workspace component compiled one module per action, on Linux and on Windows, in CI. It proves on real GHC output the module graph as a discovery edge, early cutoff, the content-addressed store and the persistence of traces.
