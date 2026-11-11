#!/bin/sh
# The files the modules of a component read, from the makefile of
# ghc -M, as the dyndep file of its compiles (DESIGN.md §11).
set -e
dir="$PWD"/latti-package
sed -e '/^#/d' -e 's/^.* : //' -e 's/\\ / /g' .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/modules.make |
  grep -v -E '\.([A-Za-z0-9]*_)?hi(-boot)?$' |
  while IFS= read -r f; do
    case $f in
      /* | [A-Za-z]:[/\\]*) printf '%s\n' "$f" ;;
      *) printf '%s\n' "$dir/$f" ;;
    esac
  done | awk '!seen[$0]++' > .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/modules.dyndep.list
deps=$(sed -e 's/\$/$$/g' -e 's/ /$ /g' -e 's/:/$:/g' .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/modules.dyndep.list | tr '\n' ' ')
{
  echo 'ninja_dyndep_version = 1'
  printf '%s\n' 'build .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/Latti/Package.o: dyndep'"${deps:+ | $deps}"
} > .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/modules.dyndep
{
  printf '%s:' .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/modules.dyndep
  sed -e 's/\$/$$/g' -e 's/ /\\ /g' -e 's/^/ /' .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/modules.dyndep.list | tr -d '\n'
  echo
} > .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/modules.dyndep.d
rm -f .latti/build/latti-package-0.1.0.0-f169f70dc74a9280/build/modules.dyndep.list
