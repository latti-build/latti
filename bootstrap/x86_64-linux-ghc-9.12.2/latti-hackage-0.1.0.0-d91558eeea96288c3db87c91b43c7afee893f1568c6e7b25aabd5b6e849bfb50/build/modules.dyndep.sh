#!/bin/sh
# The files the modules of a component read, from the makefile of
# ghc -M, as the dyndep file of its compiles (DESIGN.md §11).
set -e
dir="$PWD"/latti-hackage
sed -e '/^#/d' -e 's/^.* : //' -e 's/\\ / /g' dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/modules.make |
  grep -v -E '\.([A-Za-z0-9]*_)?hi(-boot)?$' |
  while IFS= read -r f; do
    case $f in
      /* | [A-Za-z]:[/\\]*) printf '%s\n' "$f" ;;
      *) printf '%s\n' "$dir/$f" ;;
    esac
  done | awk '!seen[$0]++' > dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/modules.dyndep.list
deps=$(sed -e 's/\$/$$/g' -e 's/ /$ /g' -e 's/:/$:/g' dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/modules.dyndep.list | tr '\n' ' ')
{
  echo 'ninja_dyndep_version = 1'
  printf '%s\n' 'build dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/Latti/Hackage/Store.o: dyndep'"${deps:+ | $deps}"
} > dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/modules.dyndep
{
  printf '%s:' dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/modules.dyndep
  sed -e 's/\$/$$/g' -e 's/ /\\ /g' -e 's/^/ /' dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/modules.dyndep.list | tr -d '\n'
  echo
} > dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/modules.dyndep.d
rm -f dist-latti/build/latti-hackage-0.1.0.0-d91558eeea96288c/build/modules.dyndep.list
