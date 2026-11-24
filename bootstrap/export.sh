#!/bin/sh
# Write the export for this machine's GHC from latti.lock, with the latti
# given or the bootstrapped one (latti/README.md, "Self-hosting"). The
# export is what bootstrap.sh builds; commit it when the plan, the lock or
# the exporter changes. Run from anywhere; everything happens in the
# repository root.
#
#     sh bootstrap/export.sh                 # with .local/bin/latti
#     sh bootstrap/export.sh path/to/latti   # with that latti
set -eu

cd "$(dirname "$0")/.."
latti=${1:-.local/bin/latti}
export=$(sh bootstrap/bootstrap.sh --export)

# The exporter writes over the directory and does not remove what it no
# longer writes, so a unit that left the plan would stay committed. Start
# from ghc-bindist alone, the one file written by hand.
if [ -d "$export" ]; then
    find "$export" -mindepth 1 -maxdepth 1 ! -name ghc-bindist -exec rm -rf {} +
fi

# --locked: the export comes from the committed lock, never from a fresh
# resolution, so that it is the same on every machine with this GHC
# installation.
"$latti" plan --locked --format ninja -o "$export" latti:exe:latti

# The installation the export was made with: the unit ids of its boot
# packages, which the export's commands and records name, and which differ
# between two builds of one GHC version. bootstrap.sh refuses any other
# installation (latti/README.md, "Self-hosting").
sh bootstrap/bootstrap.sh --ghc-packages > "$export/ghc-packages"
