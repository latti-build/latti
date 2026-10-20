#!/bin/sh
# Build latti from the committed export for this machine's GHC and install
# it into .local/bin (DESIGN.md §17, PLAN.md step 8). Needs ghc, ninja,
# curl and tar on the PATH, and on Windows an MSYS2 sh, for network's
# configure script. Run from anywhere; everything happens in the
# repository root.
#
#     sh bootstrap/bootstrap.sh            # build and install
#     sh bootstrap/bootstrap.sh --export   # print the export's directory and stop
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

if [ ! -f "$export/build.ninja" ]; then
    echo "bootstrap: no export for this machine: $export is missing." >&2
    echo "bootstrap: the exports there are:" >&2
    ls bootstrap | grep -- '-ghc-' >&2 || true
    echo "bootstrap: build latti with cabal once and run bootstrap/export.sh to make one." >&2
    exit 1
fi

# The one path of this machine the build names: where the compiler's
# boot packages are. The export names it through this variable.
printf '# This machine, from ghc --print-libdir; written by bootstrap.sh.\nghc_libdir = %s\n' "$(ghc --print-libdir)" > "$export/ghc.ninja"

ninja -f "$export/build.ninja"

# The executable unit's directory is named by its unit id, and the link
# writes into its bin/, beside the response file. A build directory that
# has seen an older export keeps that latti too, under its own unit id, so
# the one just built is the newest, not the first by name.
built=$(ls -t dist-latti/build/latti-*-e-latti-*/bin/latti dist-latti/build/latti-*-e-latti-*/bin/latti.exe 2>/dev/null | head -n 1)
if [ -z "$built" ]; then
    echo "bootstrap: ninja finished but the latti executable is not where the export puts it." >&2
    exit 1
fi
mkdir -p .local/bin
cp "$built" ".local/bin/$(basename "$built")"
echo "bootstrap: installed .local/bin/$(basename "$built") from $export"
