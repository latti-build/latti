#!/bin/sh
# Compare what two latti executables export: for the repository's own
# project and for every project under latti/test/projects, each writes
# `latti plan --format json` and `latti plan --format ninja`, for every
# workspace component and, in the repository's project, for
# latti:exe:latti as bootstrap/export.sh does; the outputs, and what each
# run printed and its exit status, must be byte for byte the same. It is
# the check for a change that must not change any export, which
# check.sh is not: that compares the root project's Ninja export with the
# committed one, which a new dependency changes too. Run from anywhere.
#
#     sh bootstrap/export-diff.sh OLD NEW
#
# Exits 0 when nothing differs, 1 when something does, saying which
# project and which output, and 2 when it cannot run.
#
# The only difference between the two runs is the executable. Each runs in
# fresh copies of the projects, at the same paths, writing to the same
# paths, with a fresh copy of the package cache as LATTI_CACHE_DIR, and
# with --locked and --offline: it plans from a lock and never downloads.
# The package cache is copied from LATTI_CACHE_DIR, or from latti's
# default cache when that is unset, and only read there; it must hold an
# index (run `latti update` once). A project without a committed
# latti.lock gets one from OLD, in a scratch copy, and both use it; one
# where OLD cannot write a lock plans without --locked. Everything is
# written under a temporary directory, which is kept when something
# differs so that the outputs can be compared by hand.
set -eu

me=export-diff

if [ $# -ne 2 ]; then
    echo "usage: sh bootstrap/export-diff.sh OLD NEW" >&2
    exit 2
fi

# An executable as an absolute path, since the runs happen elsewhere: a
# path as given, or a name looked up on the PATH.
absolute() {
    case $1 in
        /* | [A-Za-z]:/* | [A-Za-z]:\\*) printf '%s\n' "$1" ;;
        */* | *\\*) printf '%s/%s\n' "$(pwd)" "$1" ;;
        *) command -v "$1" || printf '%s\n' "$1" ;;
    esac
}
old=$(absolute "$1")
new=$(absolute "$2")
for bin in "$old" "$new"; do
    if [ ! -x "$bin" ]; then
        echo "$me: $bin is not an executable." >&2
        exit 2
    fi
done

cd "$(dirname "$0")/.."
root=$(pwd)

# The package cache to copy: latti's own choice of cache root
# (Latti.Directories), which is %LOCALAPPDATA% on Windows.
if [ -n "${LATTI_CACHE_DIR:-}" ]; then
    source_cache=$LATTI_CACHE_DIR
elif [ -n "${LOCALAPPDATA:-}" ]; then
    source_cache=$LOCALAPPDATA/latti
else
    source_cache=${XDG_CACHE_HOME:-$HOME/.cache}/latti
fi
if [ -z "$(find "$source_cache/packages" -name 01-index.tar 2>/dev/null)" ]; then
    echo "$me: no package index in $source_cache/packages." >&2
    echo "$me: run 'latti update' once, or set LATTI_CACHE_DIR to a latti cache that has one." >&2
    exit 2
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/export-diff.XXXXXX")
keep=no
trap 'if [ "$keep" = no ]; then rm -rf "$work"; fi' EXIT
trap 'exit 2' HUP INT TERM
cache=$work/cache
project=$work/project
staging=$work/export
mkdir "$work/locks" "$work/old" "$work/new"

# A fresh copy of the package cache, the index and the package tarballs,
# which planning reads. Where cp copies by reference (GNU cp on btrfs or
# XFS) it is nearly free.
fresh_cache() {
    rm -rf "$cache"
    mkdir "$cache"
    cp -R "$source_cache/packages" "$cache/packages"
}

# A fresh copy of a project at $project: the repository's own (named
# root) without its hidden entries (version control, latti's build
# directory, tool settings) and cabal's build directory, or a fixture.
fresh_project() {
    rm -rf "$project"
    mkdir "$project"
    if [ "$1" = root ]; then
        find "$root" -mindepth 1 -maxdepth 1 ! -name '.*' ! -name dist-newstyle ! -name dist-latti | while IFS= read -r entry; do
            cp -R "$entry" "$project/"
        done
    else
        cp -R "$root/latti/test/projects/$1/." "$project/"
    fi
}

# Run latti in the project copy; its output and exit status go to a log.
run() {
    log=$1
    exe=$2
    shift 2
    code=0
    (cd "$project" && LATTI_CACHE_DIR=$cache "$exe" "$@") > "$log" 2>&1 || code=$?
    printf 'exit %s\n' "$code" >> "$log"
}

# latti plan, with --locked unless the project has no lock.
plan() {
    log=$1
    shift
    if [ "$locked" = yes ]; then
        run "$log" "$bin" plan --locked --offline "$@"
    else
        run "$log" "$bin" plan --offline "$@"
    fi
}

# The projects: the repository's, then each fixture.
set -- root
for file in "$root"/latti/test/projects/*/cabal.project; do
    dir=${file%/cabal.project}
    set -- "$@" "${dir##*/}"
done

# Locks for the fixtures that have none, from OLD.
for name in "$@"; do
    case $name in root) continue ;; esac
    [ -f "$root/latti/test/projects/$name/latti.lock" ] && continue
    fresh_cache
    fresh_project "$name"
    run "$work/locks/$name.log" "$old" lock --offline
    if [ -f "$project/latti.lock" ]; then
        cp "$project/latti.lock" "$work/locks/$name.lock"
    else
        echo "$me: $name: OLD writes no lock, so it is planned without --locked." >&2
    fi
done

# The exports of one executable, for every project, into $work/$1.
export_all() {
    side=$1
    bin=$2
    shift 2
    for name in "$@"; do
        locked=yes
        if [ "$name" != root ] && [ ! -f "$root/latti/test/projects/$name/latti.lock" ]; then
            if [ -f "$work/locks/$name.lock" ]; then
                cp "$work/locks/$name.lock" "$work/locked.lock"
            else
                locked=no
            fi
        fi
        fresh_cache
        fresh_project "$name"
        [ -f "$work/locked.lock" ] && mv "$work/locked.lock" "$project/latti.lock"
        rm -rf "$staging"
        mkdir "$staging"
        plan "$staging/all.json.log" --format json -o "$staging/all.json"
        plan "$staging/all.ninja.log" --format ninja -o "$staging/all.ninja"
        if [ "$name" = root ]; then
            plan "$staging/latti-exe-latti.json.log" --format json -o "$staging/latti-exe-latti.json" latti:exe:latti
            plan "$staging/latti-exe-latti.ninja.log" --format ninja -o "$staging/latti-exe-latti.ninja" latti:exe:latti
        fi
        mv "$staging" "$work/$side/$name"
    done
}

export_all old "$old" "$@"

# A package missing from the cache fails both runs alike, and leaves the
# project uncompared.
if grep -r 'is not in the package cache' "$work/old" > "$work/missing"; then
    echo "$me: the package cache lacks packages the projects need:" >&2
    sed 's/^.*error: //' "$work/missing" | sort -u >&2
    echo "$me: run 'latti plan' once in the project that needs them, with this LATTI_CACHE_DIR or none, to download them into $source_cache." >&2
    exit 2
fi

export_all new "$new" "$@"

# Compare each output, and each log, of each project.
differ=no
for name in "$@"; do
    for item in "$work/old/$name"/* "$work/new/$name"/*; do
        output=${item##*/}
        # Each name once: those of new that old lacks, and all of old's.
        case $item in
            "$work/new/"*) [ -e "$work/old/$name/$output" ] && continue ;;
        esac
        if ! diff -r "$work/old/$name/$output" "$work/new/$name/$output" >> "$work/diff" 2>&1; then
            case $output in
                *.log) what="the messages or exit status of ${output%.log}" ;;
                *) what=$output ;;
            esac
            echo "$me: $name: $what differs." >&2
            differ=yes
        fi
    done
done

if [ "$differ" = yes ]; then
    keep=yes
    echo "$me: the first differences (all of them are in $work/diff):" >&2
    head -n 40 "$work/diff" >&2
    echo "$me: the outputs are in $work/old and $work/new." >&2
    exit 1
fi
echo "$me: no difference in the exports of $# projects."
