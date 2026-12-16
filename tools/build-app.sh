#!/bin/zsh
# Costruisce "CaptureMaster Bridge.app" (il bridge come app della barra dei menu) e la installa in Applicazioni.
# Da rilanciare dopo ogni modifica al bridge o alle pagine web: l'app contiene una copia di web/.
set -e
cd "$(dirname "$0")/.."
NAME="CaptureMaster Bridge"
EXE="CaptureMasterBridge"
ID="it.gernone.capturemaster.bridge"
BUILD="build/$NAME.app"
DEST="/Applications/$NAME.app"
[[ -w /Applications ]] || DEST="$HOME/Applications/$NAME.app"

echo "Compilo…"
rm -rf "$BUILD"; mkdir -p "$BUILD/Contents/MacOS" "$BUILD/Contents/Resources" "$BUILD/Contents/Library/LaunchAgents"
swiftc -O $(zsh tools/sources.sh) -o "$BUILD/Contents/MacOS/$EXE"
cp -R web "$BUILD/Contents/Resources/web"

# icona: la stessa dell'app per iPad
ICONSET=build/icon.iconset; rm -rf $ICONSET; mkdir -p $ICONSET
SRC=ios/C1Console/Assets.xcassets/AppIcon.appiconset/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s "$SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns $ICONSET -o "$BUILD/Contents/Resources/AppIcon.icns"

cat > "$BUILD/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$EXE</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>CaptureMaster Bridge comanda Capture One per conto della console sull'iPad.</string>
  <key>NSLocalNetworkUsageDescription</key><string>L'iPad con CaptureMaster si collega a questo Mac in rete o in diretta.</string>
</dict></plist>
EOF

# agente di launchd: parte all'accesso e, se il bridge si chiude per errore, macOS lo riavvia
cat > "$BUILD/Contents/Library/LaunchAgents/$ID.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$ID</string>
  <key>BundleProgram</key><string>Contents/MacOS/$EXE</string>
  <key>AssociatedBundleIdentifiers</key><array><string>$ID</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict></plist>
EOF

# firma col certificato sviluppatore: i permessi di macOS (Accessibilità, Registrazione schermo…) restano dopo gli aggiornamenti
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')
codesign --force --deep --timestamp=none -s "${IDENTITY:--}" "$BUILD"
echo "Firmata con: ${IDENTITY:-firma locale}"

echo "Installo in $DEST…"
pkill -x "$EXE" 2>/dev/null || true
rm -rf "$DEST"; mkdir -p "$(dirname "$DEST")"; cp -R "$BUILD" "$DEST"
open "$DEST"
echo "Fatto."
