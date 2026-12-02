---
id: m-12
title: "One lock for every declared platform"
---

## Description

Done when `latti lock` writes one `latti.lock` for a project's declared platforms, the six of `DESIGN.md` §5 by default, whichever of them it runs on; resolution for all six is checked on Linux; and a project builds from that lock with `--locked` in CI on Linux and on Windows. macOS is resolved for and not built.
