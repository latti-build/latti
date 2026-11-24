#!/bin/sh
# Build latti from the committed export for this machine's GHC and install
# it into .local/bin (latti/README.md, "Self-hosting"). Needs ghc, ninja,
# curl and tar on the PATH, and on Windows an MSYS2 sh, for network's
# configure script. Run from anywhere; everything happens in the
# repository root.
#
#     sh bootstrap/bootstrap.sh                 # build and install
#     sh bootstrap/bootstrap.sh --export        # print the export's directory and stop
#     sh bootstrap/bootstrap.sh --ghc-packages  # print this GHC's boot unit ids and stop
set -eu

cd "$(dirname "$0")/.."

# The export is per platform and compiler, named as Cabal spells them:
# x86_64-linux-ghc-9.12.2.
version=$(ghc --numeric-version)
target=$(ghc --info | sed -n 's/.*("Target platform","\([^"]*\)").*/\1/p')
arch=${target%%-*}
os=${target##*-}
case $os in
    darwin) os=osx ;;
    mingw32) os=windows ;;
esac
export=bootstrap/$arch-$os-ghc-$version

if [ "${1:-}" = "--export" ]; then
    echo "$export"
    exit 0
fi

# The unit ids of the installation's boot packages, sorted: the names of
# the records in its global package db. GHC compiles them into the code it
# generates, so they identify the installation, not just its version.
ghc_packages() {
    ls "$(ghc --print-libdir)/package.conf.d" | sed -n 's/\.conf$//p' | LC_ALL=C sort
}

if [ "${1:-}" = "--ghc-packages" ]; then
    ghc_packages
    exit 0
fi

if [ ! -f "$export/build.ninja" ]; then
    echo "bootstrap: no export for this machine: $export is missing." >&2
    echo "bootstrap: the exports there are:" >&2
    ls bootstrap | grep -- '-ghc-' >&2 || true
    echo "bootstrap: build latti with cabal once and run bootstrap/export.sh to make one." >&2
    exit 1
fi

# The export names the boot packages of the installation it was made with,
# and works with that installation only: ghc-bindist says where to get it.
if ! ghc_packages | cmp -s - "$export/ghc-packages"; then
    echo "bootstrap: this GHC is not the installation $export was made with." >&2
    echo "bootstrap: its boot packages differ (< the export's, > this GHC's):" >&2
    ghc_packages | diff "$export/ghc-packages" - | grep '^[<>]' | head -n 10 >&2 || true
    echo "bootstrap: install it with: ghcup install ghc --set -u $(sed -n '/^[^#]/p' "$export/ghc-bindist") $version" >&2
    echo "bootstrap: or build latti with cabal: mise run bootstrap-cabal" >&2
    exit 1
fi

# The one path of this machine the build names: where the compiler's
# boot packages are. The export names it through this variable.
# With forward slashes, as the export writes it: on Windows the directory
# is named in response files too, where a backslash is an escape.
printf '# This machine, from ghc --print-libdir; written by bootstrap.sh.\nghc_libdir = %s\n' "$(ghc --print-libdir | tr '\\' '/')" > "$export/ghc.ninja"

ninja -f "$export/build.ninja"

# The executable unit's directory is named by its unit id, and the link
# writes into its bin/, beside the response file. A build directory that
# has seen an older export keeps that latti too, under its own unit id, so
# the one just built is the newest, not the first by name.
built=$(ls -t .latti/build/latti-*-e-latti-*/bin/latti .latti/build/latti-*-e-latti-*/bin/latti.exe 2>/dev/null | head -n 1)
if [ -z "$built" ]; then
    echo "bootstrap: ninja finished but the latti executable is not where the export puts it." >&2
    exit 1
fi
mkdir -p .local/bin
cp "$built" ".local/bin/$(basename "$built")"
echo "bootstrap: installed .local/bin/$(basename "$built") from $export"
