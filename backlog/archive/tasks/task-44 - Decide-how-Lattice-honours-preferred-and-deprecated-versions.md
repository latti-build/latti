---
id: TASK-44
title: Decide how Lattice honours preferred and deprecated versions
status: Done
assignee:
  - '@claude'
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:55:27Z'
labels:
  - solver
dependencies: []
type: spike
ordinal: 112000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The index reader parses each package's `preferred-versions`, and nothing consults them: `pubgrub-cabal` chooses a deprecated version like any other, where cabal-install's modular solver takes them as preferences. On the `hls` harness that is the one difference between the two: `open-browser` 0.4.0.0 for 0.3.0.1.

Lattice honours them: ignoring them is ruled out, because deprecating a version is how a maintainer on Hackage says it should not be used. Options for how (`DESIGN.md` §5): try a preferred version first, as a preference of the provider, which can never fail a solve; or exclude deprecated versions unless a constraint names one. Two-way: the lock records what was chosen. It settles before the lock has users outside this repository.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `DESIGN.md` §5 says what resolution does with a package's `preferred-versions`, with ignoring them among the rejected alternatives
- [x] #2 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Decided in conversation: Lattice honours them, since deprecated versions are an important feature of Hackage. Ignoring them is rejected (`DESIGN.md` §5). What is left of the spike is how: a preference of the provider, or an exclusion.

Evidence for that choice: the index holds one version range per package, in which a deprecated version is a hole (`open-browser <0.4.0.0 || >0.4.0.0 && <0.5.0.0 || >0.5.0.0`; `parsec <3.1.12.0 || >3.1.12.0`). A range a maintainer prefers and a version they deprecated are written the same way, so a client cannot tell them apart.

Decided in conversation: a deprecated version is a last resort, with a warning when resolution chooses one, and a warning every time a command plans from a lock that pins one, saying how to pick another version.

How the preference works, as explained before the decision: the provider answers the solver with the newest admitted release inside the preferred range, and one outside it only when none inside is admitted. It is greedy per package: an earlier choice can leave only a deprecated version of a later package, as in cabal-install.

Settled while writing it: the range a solve reads is at its index state; the range a lock's warning reads is at the local index's newest entry, since a deprecation is published after the release and usually after the lock; a held package, a namespace's preference and an installed package still come first.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`DESIGN.md` §5 says what resolution does with a package's `preferred-versions`: a version outside the range is a last resort, a preference of the provider that cannot fail a solve; a lock keeps what it pins; a solve that chooses a deprecated version warns, and every command that plans from a lock warns of each one it pins and says how to move it. Ignoring them, excluding them, and warning only when the lock is written are the rejected alternatives.

Two feature tasks build it: TASK-114, the provider's order and its warning, which starts in `pubgrub-cabal`; and TASK-115, the warning for a lock. Nothing depended on this spike. `latti/README.md` says that `latti` consults no preferred version yet.

Open beside it: the warning is to name `latti upgrade PKG`, which is not designed (TASK-106), and today no command or edit moves one locked package (TASK-115 has what was found).
<!-- SECTION:FINAL_SUMMARY:END -->
