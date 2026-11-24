---
id: TASK-109
title: HTTP in-process, in place of cabal-install's transports
status: To Do
assignee: []
created_date: '2026-11-24T08:12:38Z'
labels:
  - sources
dependencies: []
type: enhancement
ordinal: 181000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 has one HTTP client in latti's own process, `http-client` with `http-client-tls`, for the index, tarballs and URL sources: no external program, no `http-transport` setting, certificates from the operating system's trust store, the proxy variables honoured, one connection manager per run with a limit on concurrent downloads.

`latti` fetches through cabal-install's transports (`Distribution.Client.HttpUtils`): `curl`, `wget` or `powershell` on `PATH`, then plain HTTP. Behaviour then depends on which program comes first on `PATH`, each request is a process and a TLS handshake, and errors are an exit code.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The index, tarballs and URL sources are fetched by one in-process client, and no external program is run to fetch
- [ ] #2 Certificates come from the operating system's trust store, and `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY` and `SSL_CERT_FILE` are honoured
- [ ] #3 One connection manager per run, with a limit on concurrent downloads
- [ ] #4 A fetch error names the host and the status or the certificate failure
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
