#!/bin/sh
set -eu

# Baut ein eigenständiges, frisches macOS-App-Bundle unter dist/Wortlaut.app (ohne Xcode-Projektdatei).
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/Wortlaut.app"
STAGE_DIR="$DIST_DIR/Wortlaut.app.staging.$$"
CONTENTS="$STAGE_DIR/Contents"

cd "$ROOT_DIR"
swift build -c release --product WortlautMac

mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$ROOT_DIR/.build/release/WortlautMac" "$CONTENTS/MacOS/Wortlaut"
chmod +x "$CONTENTS/MacOS/Wortlaut"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>de</string>
    <key>CFBundleDisplayName</key>
    <string>Wortlaut</string>
    <key>CFBundleExecutable</key>
    <string>Wortlaut</string>
    <key>CFBundleIdentifier</key>
    <string>de.commcats.wortlaut</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Wortlaut</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Wortlaut benötigt den Mikrofonzugriff, um Ihre Sprache komplett lokal auf diesem Mac zu transkribieren.</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Audiodatei</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.audio</string>
                <string>public.mpeg-4</string>
                <string>com.apple.quicktime-movie</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Signatur von innen nach außen ohne veraltetes --deep (Apple TN2206).
codesign --force --sign - "$CONTENTS/MacOS/Wortlaut"
codesign --force --sign - "$STAGE_DIR"

# Frisches Bundle atomar einsetzen; älteres Bundle sauber entfernen.
python3 - "$APP_DIR" "$STAGE_DIR" <<'PY'
import os, shutil, sys
app_dir, stage_dir = sys.argv[1], sys.argv[2]
if os.path.exists(app_dir):
    shutil.rmtree(app_dir)
os.replace(stage_dir, app_dir)
PY

echo "Fertig: $APP_DIR"
