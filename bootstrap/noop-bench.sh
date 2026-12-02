#!/bin/sh
# Measure a no-op `latti build` of this repository: a build of one
# executable, `latti build latti:exe:latti`, and of every workspace
# component, `latti build`, each run when there is nothing to do. It is
# the measurement the planning and engine tasks quote before and after a
# change, taken the same way every time. Run from anywhere.
#
#     sh bootstrap/noop-bench.sh [LATTI [LATTI2]]
#
# With no argument it measures the `latti` on the PATH; with two
# executables it measures both and prints them side by side.
#
# For each executable and each build it reports
#
#   - the wall time, as the median, the least and the most of
#     NOOP_BENCH_RUNS runs (10 by default) after the build is up to date;
#   - the bytes allocated and the maximum residency, the medians of the
#     same runs;
#   - the instructions run in user space (`perf stat -e instructions:u`),
#     the median of three more runs, or that `perf` is not to be had;
#   - the sizes of the planning database and of the traces it leaves.
#
# The times and the memory are the runtime system's own (`+RTS -t
# --machine-readable`), so the executable has to accept runtime options,
# and the time is the process's, not the shell's.
#
# An executable is measured after it has built: it runs the build until
# the build says it is up to date, at most three times, and that is not
# measured. A measured run that does anything else is a failure, since a
# number taken while an action ran is not the no-op's. Two executables
# are measured one after the other, never in turn: one that keeps its
# planning database or its traces in another form than the other would
# make the other's every run a first one.
#
# Exits 0 when everything was measured, 1 when a build was not a no-op,
# and 2 when it cannot run.
set -eu

me=noop-bench

if [ $# -gt 2 ]; then
    echo "usage: sh bootstrap/noop-bench.sh [LATTI [LATTI2]]" >&2
    exit 2
fi

runs=${NOOP_BENCH_RUNS:-10}
case $runs in
    '' | *[!0-9]* | 0)
        echo "$me: NOOP_BENCH_RUNS is \`$runs'; it is the number of runs to time, 1 or more." >&2
        exit 2
        ;;
esac

# An executable as an absolute path: a path as given, or a name looked up
# on the PATH.
absolute() {
    case $1 in
        /* | [A-Za-z]:/* | [A-Za-z]:\\*) printf '%s\n' "$1" ;;
        */* | *\\*) printf '%s/%s\n' "$(pwd)" "$1" ;;
        *) command -v "$1" || printf '%s\n' "$1" ;;
    esac
}

if [ $# -eq 0 ]; then set -- latti; fi
exe1=$(absolute "$1")
exe2=
if [ $# -eq 2 ]; then exe2=$(absolute "$2"); fi
for bin in "$exe1" $exe2; do
    if [ ! -x "$bin" ]; then
        echo "$me: $bin is not an executable." >&2
        exit 2
    fi
done

cd "$(dirname "$0")/.."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The two builds measured, by a name for the files and the arguments.
builds="exe all"
arguments() {
    case $1 in
        exe) printf '%s\n' "latti:exe:latti" ;;
        all) printf '' ;;
    esac
}
title() {
    case $1 in
        exe) printf '%s\n' "latti build latti:exe:latti" ;;
        all) printf '%s\n' "latti build" ;;
    esac
}

# Whether `perf` counts instructions here: it may be absent, or refused
# by the kernel's settings.
perf=no
if command -v perf >/dev/null 2>&1; then
    if perf stat -x, -e instructions:u -o "$tmp/perf-probe" -- "$exe1" --version >/dev/null 2>&1; then
        perf=yes
    fi
fi

# One value of the runtime system's statistics.
statistic() {
    sed -n "s/.*(\"$1\", \"\\([^\"]*\\)\").*/\\1/p" "$2"
}

# The median, the least and the most of the numbers on standard input.
spread() {
    sort -n | awk '{ v[NR] = $1 } END {
        if (NR == 0) exit 1
        m = (NR % 2) ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2
        print m, v[1], v[NR]
    }'
}

# Whether a run did nothing: latti says so in one line.
up_to_date() {
    grep -q 'Up to date' "$1"
}

# Run one build once: its output in $tmp/out, the runtime system's
# statistics in $tmp/rts.
run_build() {
    # shellcheck disable=SC2046
    "$1" build $(arguments "$2") +RTS "-t$tmp/rts" --machine-readable -RTS >"$tmp/out" 2>&1
}

# Measure one build with one executable, into $tmp/<n>.<build>.*.
measure() {
    exe=$1
    n=$2
    build=$3
    out=$tmp/$n.$build

    tries=0
    while :; do
        tries=$((tries + 1))
        if ! run_build "$exe" "$build"; then
            echo "$me: \`$(title "$build")' with $exe failed:" >&2
            tail -n 20 "$tmp/out" >&2
            exit 2
        fi
        if up_to_date "$tmp/out"; then break; fi
        if [ "$tries" -ge 3 ]; then
            echo "$me: \`$(title "$build")' with $exe is not up to date after $tries builds:" >&2
            tail -n 20 "$tmp/out" >&2
            exit 1
        fi
    done

    : >"$out.wall"
    : >"$out.allocated"
    : >"$out.residency"
    i=0
    while [ "$i" -lt "$runs" ]; do
        i=$((i + 1))
        if ! run_build "$exe" "$build" || ! up_to_date "$tmp/out"; then
            echo "$me: a measured \`$(title "$build")' with $exe ran an action or failed; its numbers are not a no-op's:" >&2
            tail -n 20 "$tmp/out" >&2
            exit 1
        fi
        statistic total_wall_seconds "$tmp/rts" >>"$out.wall"
        statistic "bytes allocated" "$tmp/rts" >>"$out.allocated"
        statistic max_bytes_used "$tmp/rts" >>"$out.residency"
    done
    if [ ! -s "$out.wall" ]; then
        echo "$me: $exe wrote no runtime statistics; it has to be linked with -rtsopts." >&2
        exit 2
    fi

    : >"$out.instructions"
    if [ "$perf" = yes ]; then
        i=0
        while [ "$i" -lt 3 ]; do
            i=$((i + 1))
            # shellcheck disable=SC2046
            if ! perf stat -x, -e instructions:u -o "$tmp/perf" -- "$exe" build $(arguments "$build") >"$tmp/out" 2>&1 ||
                ! up_to_date "$tmp/out"; then
                echo "$me: a measured \`$(title "$build")' with $exe ran an action or failed; its numbers are not a no-op's:" >&2
                tail -n 20 "$tmp/out" >&2
                exit 1
            fi
            awk -F, '$3 ~ /^instructions/ { print $1 }' "$tmp/perf" >>"$out.instructions"
        done
    fi

    # What the executable leaves between runs, after its own runs.
    for file in planning traces; do
        if [ -f ".latti/cache/$file" ]; then
            wc -c <".latti/cache/$file" | tr -d ' ' >"$out.$file"
        else
            echo "" >"$out.$file"
        fi
    done
}

# The rows of one build's table, one cell per executable.
cell() {
    out=$tmp/$1.$2
    case $3 in
        wall)
            spread <"$out.wall" | awk '{ printf "%.2f s (%.2f to %.2f)", $1, $2, $3 }'
            ;;
        instructions)
            if [ -s "$out.instructions" ]; then
                spread <"$out.instructions" | awk '{ printf "%.2f billion", $1 / 1e9 }'
            else
                printf 'not measured'
            fi
            ;;
        allocated)
            spread <"$out.allocated" | awk '{ printf "%.2f GB", $1 / 1e9 }'
            ;;
        residency)
            spread <"$out.residency" | awk '{ printf "%.0f MB", $1 / 1e6 }'
            ;;
        planning | traces)
            if [ -s "$out.$3" ] && [ -n "$(cat "$out.$3")" ]; then
                awk '{ printf "%.1f MB", $1 / 1e6 }' "$out.$3"
            else
                printf 'none'
            fi
            ;;
    esac
}

row() {
    printf '  %-28s %-30s' "$2" "$(cell 1 "$1" "$3")"
    if [ -n "$exe2" ]; then printf ' %s' "$(cell 2 "$1" "$3")"; fi
    printf '\n'
}

# One executable after the other, each through both builds.
n=0
for exe in "$exe1" $exe2; do
    n=$((n + 1))
    for build in $builds; do
        measure "$exe" "$n" "$build"
    done
done

index=$(sed -n 's/^index-state: //p' latti.lock)
echo "A no-op build of this repository (index state ${index:-unknown}), $runs runs each."
echo "  1: $exe1 ($("$exe1" --version 2>/dev/null | head -n 1))"
if [ -n "$exe2" ]; then
    echo "  2: $exe2 ($("$exe2" --version 2>/dev/null | head -n 1))"
fi
if [ "$perf" = no ]; then
    echo "  \`perf stat -e instructions:u' does not run here, so instructions are not measured."
fi
for build in $builds; do
    echo
    printf '  %-28s %-30s' "$(title "$build")" "1"
    if [ -n "$exe2" ]; then printf ' %s' "2"; fi
    printf '\n'
    row "$build" "wall time, median (range)" wall
    row "$build" "instructions, user" instructions
    row "$build" "allocated" allocated
    row "$build" "maximum residency" residency
    row "$build" "planning database" planning
    row "$build" "traces" traces
done
