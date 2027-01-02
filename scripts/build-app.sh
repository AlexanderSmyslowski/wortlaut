#!/bin/sh
set -eu

# Baut ein eigenständiges, frisches macOS-App-Bundle unter dist/Wortlaut.app.
# Standard: lokale Ad-hoc-Signatur.
# Optional für iCloud-KVS-Sync (Mac ↔ iPhone) mit eigenem Apple-Developer-Team:
#   WORTLAUT_BUNDLE_ID=de.commcats.wortlaut.mac \
#   WORTLAUT_SIGN_IDENTITY="Developer ID Application: ..." \
#   WORTLAUT_TEAM_ID=XXXXXXXXXX \
#   WORTLAUT_KVS_ID=XXXXXXXXXX.de.commcats.wortlaut.ios \
#   WORTLAUT_PROVISIONING_PROFILE=/pfad/zur/profil.provisionprofile \
#   sh scripts/build-app.sh --verify-launch
# Mit `--verify-launch` (oder `WORTLAUT_VERIFY_LAUNCH=1`) startet das Skript das gebaute Bundle
# lokal per `open -n -g`, prüft nach 2 Sekunden auf AMFI-/Startfehler und beendet nur die eigene PID.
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
VERIFY_LAUNCH="${WORTLAUT_VERIFY_LAUNCH:-0}"

for arg in "$@"; do
    case "$arg" in
        --verify-launch)
            VERIFY_LAUNCH=1
            ;;
        *)
            echo "Unbekannte Option: $arg (erlaubt: --verify-launch)" >&2
            exit 2
            ;;
    esac
done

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

if [ "$VERIFY_LAUNCH" = "1" ]; then
    if { [ -n "${CI:-}" ] && [ "${CI}" != "0" ] && [ "${CI}" != "false" ]; } || [ "$(launchctl managername 2>/dev/null || true)" != "Aqua" ]; then
        echo "Hinweis: --verify-launch ohne lokale GUI-Sitzung übersprungen."
        exit 0
    fi
    PROBE_ID="wortlaut-probe-$$-$(date +%s)"
    echo "Startprüfung: öffne $APP_DIR (2 s AMFI-/Echtstart-Check)…"
    if ! open -n -g "$APP_DIR" --args --wortlaut-launch-probe="$PROBE_ID"; then
        echo "FEHLER: $APP_DIR konnte nicht gestartet werden (Signatur / Provisioning-Profil / AMFI prüfen)." >&2
        exit 1
    fi
    python3 - "$APP_DIR" "$PROBE_ID" <<'PY'
import os, signal, subprocess, sys, time

app_dir, probe_id = sys.argv[1], sys.argv[2]
exec_raw = os.path.join(app_dir, "Contents", "MacOS", "Wortlaut")
exec_real = os.path.realpath(exec_raw)
needle = f"--wortlaut-launch-probe={probe_id}"

def matches_probe(args_str: str) -> bool:
    for prefix in (exec_raw, exec_real):
        if args_str.startswith(prefix + " "):
            rest_tokens = args_str[len(prefix) + 1:].split()
            return needle in rest_tokens
    return False

def is_same_probe_pid(pid: int) -> bool:
    try:
        out = subprocess.check_output(["ps", "-p", str(pid), "-o", "args="], text=True).strip()
    except subprocess.CalledProcessError:
        return False
    return matches_probe(out)

time.sleep(2.0)

ps_out = subprocess.check_output(["ps", "-eo", "pid=,args="], text=True)
probe_pid = None
for line in ps_out.splitlines():
    stripped = line.strip()
    if not stripped:
        continue
    parts = stripped.split(None, 1)
    if len(parts) != 2:
        continue
    pid_str, args = parts
    if matches_probe(args):
        probe_pid = int(pid_str)
        break

if probe_pid is None:
    print(f"FEHLER: {app_dir} lief nach 2 Sekunden nicht mehr (möglicher AMFI-/POSIX-163-Abbruch).", file=sys.stderr)
    sys.exit(1)

print(f"Startprüfung OK: {app_dir} läuft stabil (PID {probe_pid}). Beende Test-Instanz…")
try:
    if is_same_probe_pid(probe_pid):
        os.kill(probe_pid, signal.SIGTERM)
    for _ in range(20):
        time.sleep(0.1)
        if not is_same_probe_pid(probe_pid):
            break
    else:
        if is_same_probe_pid(probe_pid):
            os.kill(probe_pid, signal.SIGKILL)
except ProcessLookupError:
    pass
PY
fi
