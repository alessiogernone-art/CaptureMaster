#!/bin/zsh
# Elenca i sorgenti del bridge da compilare, uno per riga. Da lanciare nella cartella del progetto.
# Se esiste bridge-locale/flow.swift (personale, mai pubblicato) prende il posto di bridge/flow.swift.
for f in bridge/*.swift; do
  if [ "$f" = "bridge/flow.swift" ] && [ -f bridge-locale/flow.swift ]; then
    echo "bridge-locale/flow.swift"
  else
    echo "$f"
  fi
done
