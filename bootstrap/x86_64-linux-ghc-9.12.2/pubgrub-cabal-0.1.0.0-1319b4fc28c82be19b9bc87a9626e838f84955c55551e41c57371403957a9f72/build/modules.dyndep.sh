#!/bin/sh
# The files the modules of a component read, from the makefile of
# ghc -M, as the dyndep file of its compiles (DESIGN.md §11).
set -e
dir="$PWD"/../pubgrub-hs/pubgrub-cabal
sed -e '/^#/d' -e 's/^.* : //' -e 's/\\ / /g' .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/modules.make |
  grep -v -E '\.([A-Za-z0-9]*_)?hi(-boot)?$' |
  while IFS= read -r f; do
    case $f in
      /* | [A-Za-z]:[/\\]*) printf '%s\n' "$f" ;;
      *) printf '%s\n' "$dir/$f" ;;
    esac
  done | awk '!seen[$0]++' > .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/modules.dyndep.list
deps=$(sed -e 's/\$/$$/g' -e 's/ /$ /g' -e 's/:/$:/g' .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/modules.dyndep.list | tr '\n' ' ')
{
  echo 'ninja_dyndep_version = 1'
  printf '%s\n' 'build .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/PubGrub/Cabal.o: dyndep'"${deps:+ | $deps}"
} > .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/modules.dyndep
{
  printf '%s:' .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/modules.dyndep
  sed -e 's/\$/$$/g' -e 's/ /\\ /g' -e 's/^/ /' .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/modules.dyndep.list | tr -d '\n'
  echo
} > .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/modules.dyndep.d
rm -f .latti/build/pubgrub-cabal-0.1.0.0-1319b4fc28c82be1/build/modules.dyndep.list
