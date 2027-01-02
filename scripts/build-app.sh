#!/bin/sh
set -eu

# Baut ein eigenständiges, frisches macOS-App-Bundle unter dist/Wortlaut.app.
# Standard: lokale Ad-hoc-Signatur.
# Optional für iCloud-KVS-Sync (Mac ↔ iPhone) mit eigenem Apple-Developer-Team:
#   WORTLAUT_BUNDLE_ID=de.commcats.wortlaut.mac \
#   WORTLAUT_SIGN_IDENTITY="Apple Development: ..." \
#   WORTLAUT_TEAM_ID=XXXXXXXXXX \
#   WORTLAUT_KVS_ID=XXXXXXXXXX.de.commcats.wortlaut.ios \
#   WORTLAUT_PROVISIONING_PROFILE=/pfad/zur/profil.provisionprofile \
#   sh scripts/build-app.sh
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/Wortlaut.app"
STAGE_DIR="$DIST_DIR/Wortlaut.app.staging.$$"
CONTENTS="$STAGE_DIR/Contents"

BUNDLE_ID="${WORTLAUT_BUNDLE_ID:-de.commcats.wortlaut}"
SIGN_IDENTITY="${WORTLAUT_SIGN_IDENTITY:--}"
SIGN_KEYCHAIN="${WORTLAUT_KEYCHAIN:-}"
PROVISIONING_PROFILE="${WORTLAUT_PROVISIONING_PROFILE:-}"
TEAM_ID="${WORTLAUT_TEAM_ID:-}"
KVS_ID="${WORTLAUT_KVS_ID:-}"

cd "$ROOT_DIR"
swift build -c release --product WortlautMac

mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$ROOT_DIR/.build/release/WortlautMac" "$CONTENTS/MacOS/Wortlaut"
chmod +x "$CONTENTS/MacOS/Wortlaut"
if [ -d "$ROOT_DIR/.build/release/Wortlaut_WortlautDiarization.bundle" ]; then
    cp -R "$ROOT_DIR/.build/release/Wortlaut_WortlautDiarization.bundle" "$CONTENTS/Resources/Wortlaut_WortlautDiarization.bundle"
fi

cat > "$CONTENTS/Info.plist" <<PLIST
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
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Wortlaut</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>10</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Wortlaut benötigt den Mikrofonzugriff, um Ihre Sprache komplett lokal auf diesem Mac zu transkribieren.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Wortlaut nutzt auf Wunsch Apples lokale On-Device-Spracherkennung, um Ihre Aufnahmen ohne Cloud direkt auf diesem Mac zu transkribieren.</string>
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

ENTITLEMENTS_TMP=""
cleanup_tmp() {
    if [ -n "$ENTITLEMENTS_TMP" ] && [ -f "$ENTITLEMENTS_TMP" ]; then
        /usr/bin/trash "$ENTITLEMENTS_TMP" 2>/dev/null || true
    fi
}
trap cleanup_tmp EXIT

if [ -n "$PROVISIONING_PROFILE" ]; then
    cp "$PROVISIONING_PROFILE" "$CONTENTS/embedded.provisionprofile"
fi

sign_item() {
    if [ -n "$SIGN_KEYCHAIN" ]; then
        codesign --keychain "$SIGN_KEYCHAIN" "$@"
    else
        codesign "$@"
    fi
}

if [ "$SIGN_IDENTITY" != "-" ] && [ -n "$TEAM_ID" ] && [ -n "$KVS_ID" ]; then
    ENTITLEMENTS_TMP="$DIST_DIR/WortlautMac.entitlements.$$.plist"
    cat > "$ENTITLEMENTS_TMP" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.application-identifier</key>
    <string>${TEAM_ID}.${BUNDLE_ID}</string>
    <key>com.apple.developer.team-identifier</key>
    <string>${TEAM_ID}</string>
    <key>com.apple.developer.ubiquity-kvstore-identifier</key>
    <string>${KVS_ID}</string>
    <key>keychain-access-groups</key>
    <array>
        <string>${TEAM_ID}.de.commcats.wortlaut.sync</string>
    </array>
    <key>com.apple.security.device.audio-input</key>
    <true/>
</dict>
</plist>
ENT
    # Signatur von innen nach außen ohne veraltetes --deep (Apple TN2206).
    sign_item --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS_TMP" "$CONTENTS/MacOS/Wortlaut"
    sign_item --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS_TMP" "$STAGE_DIR"
elif [ "$SIGN_IDENTITY" != "-" ]; then
    # Developer-ID- / Hardened-Runtime-Signatur ohne iCloud-KVS-Provisioning-Profile (für notarisierte DMGs).
    ENTITLEMENTS_TMP="$DIST_DIR/WortlautMac.entitlements.$$.plist"
    cat > "$ENTITLEMENTS_TMP" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key>
    <true/>
</dict>
</plist>
ENT
    sign_item --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS_TMP" "$CONTENTS/MacOS/Wortlaut"
    sign_item --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS_TMP" "$STAGE_DIR"
else
    codesign --force --sign "$SIGN_IDENTITY" "$CONTENTS/MacOS/Wortlaut"
    codesign --force --sign "$SIGN_IDENTITY" "$STAGE_DIR"
fi

# Frisches Bundle atomar einsetzen; älteres Bundle sauber entfernen.
python3 - "$APP_DIR" "$STAGE_DIR" <<'PY'
import os, shutil, sys
app_dir, stage_dir = sys.argv[1], sys.argv[2]
if os.path.exists(app_dir):
    shutil.rmtree(app_dir)
os.replace(stage_dir, app_dir)
PY

echo "Fertig: $APP_DIR (Bundle-ID: $BUNDLE_ID, Signatur: $SIGN_IDENTITY)"
