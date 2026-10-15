# haskell-language-server, from its release tarball on GitHub.
# Read by harness/run. To move the pin, see harness/README.md.

name=haskell-language-server
version=2.15.0.0
url=https://github.com/haskell/haskell-language-server/archive/refs/tags/$version.tar.gz
sha256=ca5e7637ea62cf8d1223fcba63f64b77924e85ccfb5b716075d030e272f1fbbe

# Upstream's cabal.project at this version. harness/hls/cabal.project is its
# translation; a different hash means the translation needs a look.
upstream_project_sha256=017f73f69ea56659b119004a03679a9a8f6d8658fd0a44c175901c75589f3c44

# Upstream's index-state, 2026-08-26T00:00:00Z, as the timestamp of the last
# index entry at or before it. latti's project file has no such field, so the
# harness seeds latti.lock with it. It has to be an entry's timestamp: latti
# compares the lock's index state with the one planning lands on, and refuses
# a lock that looks newer than the index.
index_state=2026-08-25T20:26:16Z

# Where to ask for the latest release.
releases=https://api.github.com/repos/haskell/haskell-language-server/releases/latest
