---
id: TASK-182
title: >-
  The mix-in linking suite pins a `hiding` of provided modules and the refusal
  of `requires hiding`
status: Done
assignee: []
created_date: '2026-12-02T06:05:32Z'
updated_date: '2026-12-02T06:25:02Z'
labels: []
dependencies: []
priority: low
type: chore
ordinal: 197500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`Latti.MixinLinking` replaced Cabal's mix-in linker, and its suite (`latti/test/MixinLinking.hs`) pins a signature filled, a requirement renamed, a definite unit read back through a re-export, and four errors. Two paths of the code have no case: a `mixins:` entry that hides provided modules (`HidingRenaming`), which leaves the others in scope, and `requires hiding (...)`, which is refused. The differential against Cabal's linker that the replacement was checked with is gone, so a case in the suite is what keeps each.

Who benefits: whoever changes `Latti.MixinLinking`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A case links a component whose requirement two libraries could fill, with one of them included `hiding` the module: it links, and the requirement is filled by the other library's module
- [x] #2 A case pins the error for `requires hiding (...)`, in its words
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Add two cases to latti/test/MixinLinking.hs with the suite's own libraries: impl hidden beside other, and sig with requires hiding. 2. Run the suite.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The hiding case reuses the libraries of the ambiguity case (impl and other both provide A): with impl included hiding (A) the component links and its re-export of A is other's module. mise does not start in the agent's sandbox (read-only file system on mise.local.toml), so the fixpoint check was run as sh bootstrap/check.sh, which is what the mise task runs.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Two cases added to latti/test/MixinLinking.hs, over the suite's own libraries: a component whose requirement A two libraries provide links when one is included with mixins: impl hiding (A), and A is the other library's module (the same includes without the hiding are the suite's ambiguity error); and mixins: sig requires hiding (A) is refused with "Unsupported syntax 'requires hiding (...)'" and its source line. No code changed: both paths were already handled by Latti.MixinLinking and had no case.

Verified: cabal test latti:mixinlinking reports 9 cases passed; cabal build all and cabal test all exit 0; cabal run latti-projects passes on its projects; sh bootstrap/check.sh reports the committed export is the fixpoint. DESIGN.md and latti/README.md are unchanged, since nothing latti does changed.
<!-- SECTION:FINAL_SUMMARY:END -->
