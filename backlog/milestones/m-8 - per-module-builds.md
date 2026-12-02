---
id: m-8
title: "Per-module builds"
---

## Description

Done when each workspace component of this repository compiles one module per action, and an edit compiles again only the modules whose inputs it changed, on Linux and on Windows, with a `latti-projects` case that checks both in CI on each platform. It proves on real GHC output the module graph as a discovery edge and early cutoff.
