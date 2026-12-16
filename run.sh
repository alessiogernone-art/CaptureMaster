#!/bin/zsh
# Compila (se serve) e avvia il bridge C1 Console.
cd "$(dirname "$0")"
if [[ ! -x c1bridge || -n "$(find bridge* -name '*.swift' -newer c1bridge)" ]]; then
  echo "Compilo il bridge…"; swiftc -O $(zsh tools/sources.sh) -o c1bridge || exit 1
fi
exec ./c1bridge
