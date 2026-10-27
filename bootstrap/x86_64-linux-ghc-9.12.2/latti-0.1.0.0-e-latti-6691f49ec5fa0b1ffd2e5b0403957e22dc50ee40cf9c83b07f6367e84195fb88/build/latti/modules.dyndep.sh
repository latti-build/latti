#!/bin/sh
# The files the modules of a component read, from the makefile of
# ghc -M, as the dyndep file of its compiles (DESIGN.md §11).
set -e
dir="$PWD"/latti
sed -e '/^#/d' -e 's/^.* : //' -e 's/\\ / /g' .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/modules.make |
  grep -v -E '\.([A-Za-z0-9]*_)?hi(-boot)?$' |
  while IFS= read -r f; do
    case $f in
      /* | [A-Za-z]:[/\\]*) printf '%s\n' "$f" ;;
      *) printf '%s\n' "$dir/$f" ;;
    esac
  done | awk '!seen[$0]++' > .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/modules.dyndep.list
deps=$(sed -e 's/\$/$$/g' -e 's/ /$ /g' -e 's/:/$:/g' .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/modules.dyndep.list | tr '\n' ' ')
{
  echo 'ninja_dyndep_version = 1'
  printf '%s\n' 'build .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/Main.o: dyndep'"${deps:+ | $deps}"
} > .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/modules.dyndep
{
  printf '%s:' .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/modules.dyndep
  sed -e 's/\$/$$/g' -e 's/ /\\ /g' -e 's/^/ /' .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/modules.dyndep.list | tr -d '\n'
  echo
} > .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/modules.dyndep.d
rm -f .latti/build/latti-0.1.0.0-e-latti-6691f49ec5fa0b1f/build/latti/modules.dyndep.list
