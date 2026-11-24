#!/bin/sh
# The fixpoint check (latti/README.md, "Self-hosting"): the latti that
# the committed export builds must write that export back byte for byte.
# That proves the export is fresh, and the exporter deterministic. Builds
# and installs latti first, as bootstrap.sh does, then exports again over
# the committed directory and compares. Run from anywhere.
#
#     sh bootstrap/check.sh
set -eu

cd "$(dirname "$0")/.."
export=$(sh bootstrap/bootstrap.sh --export)

sh bootstrap/bootstrap.sh

before=$(mktemp -d)
trap 'rm -rf "$before"' EXIT
cp -R "$export" "$before/export"

sh bootstrap/export.sh .local/bin/latti

# ghc.ninja is this machine's, written by bootstrap.sh and by the export
# alike; it is not part of the fixpoint.
if diff -r -x ghc.ninja "$before/export" "$export" > "$before/diff"; then
    echo "check: $export is the fixpoint: the bootstrapped latti writes it back unchanged."
else
    echo "check: the bootstrapped latti writes a different export than the committed one," >&2
    echo "check: in these files:" >&2
    diff -rq -x ghc.ninja "$before/export" "$export" >&2 || true
    echo "check: the first differences:" >&2
    head -n 40 "$before/diff" >&2
    echo "check: run bootstrap/export.sh and commit $export." >&2
    exit 1
fi
