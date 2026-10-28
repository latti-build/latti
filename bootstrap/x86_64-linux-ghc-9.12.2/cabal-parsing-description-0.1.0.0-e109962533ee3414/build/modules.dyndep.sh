#!/bin/sh
# The files the modules of a component read, from the makefile of
# ghc -M, as the dyndep file of its compiles (DESIGN.md §11).
set -e
dir="$PWD"/cabal-parsing-description
sed -e '/^#/d' -e 's/^.* : //' -e 's/\\ / /g' .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/modules.make |
  grep -v -E '\.([A-Za-z0-9]*_)?hi(-boot)?$' |
  while IFS= read -r f; do
    case $f in
      /* | [A-Za-z]:[/\\]*) printf '%s\n' "$f" ;;
      *) printf '%s\n' "$dir/$f" ;;
    esac
  done | awk '!seen[$0]++' > .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/modules.dyndep.list
deps=$(sed -e 's/\$/$$/g' -e 's/ /$ /g' -e 's/:/$:/g' .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/modules.dyndep.list | tr '\n' ' ')
{
  echo 'ninja_dyndep_version = 1'
  printf '%s\n' 'build .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/Distribution/PackageDescription/Flat.o: dyndep'"${deps:+ | $deps}"
} > .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/modules.dyndep
{
  printf '%s:' .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/modules.dyndep
  sed -e 's/\$/$$/g' -e 's/ /\\ /g' -e 's/^/ /' .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/modules.dyndep.list | tr -d '\n'
  echo
} > .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/modules.dyndep.d
rm -f .latti/build/cabal-parsing-description-0.1.0.0-e109962533ee3414/build/modules.dyndep.list
