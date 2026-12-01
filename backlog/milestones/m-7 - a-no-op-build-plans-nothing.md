---
id: m-7
title: "A no-op build plans nothing"
---

## Description

Done when a no-op `latti build` of this repository computes no planning task (it checks planning's inputs, reads the kept build graph and runs the engine's check) and takes a few hundred milliseconds, the target of `DESIGN.md` §8, with the time, the instructions and the allocation measured before and after. The plan it brings up to date stays the plan made from nothing (`DESIGN.md` §8, "The oracle is a plan made from nothing"), and the planning database holds no key the project no longer reaches.
