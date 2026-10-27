#!/bin/sh
# Write the export for this machine's GHC from latti.lock, with the latti
# given or the bootstrapped one (DESIGN.md §17, "Self-hosting"). The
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

# --locked: the export comes from the committed lock, never from a fresh
# resolution, so that it is the same on every machine with this GHC.
"$latti" plan --locked --format ninja -o "$export" latti:exe:latti
