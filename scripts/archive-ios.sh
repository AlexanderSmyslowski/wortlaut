#!/bin/sh
# Erstellt ein Release-Archiv (dist/WortlautIOS.xcarchive) für TestFlight / App Store Connect.
# Voraussetzung: Xcode + angemeldetes Apple-Entwicklerkonto + registrierte App Group `group.de.commcats.wortlaut`.
# Hinweis: Dieses Skript lädt nichts automatisch hoch. Upload erfolgt explizit über Xcode Organizer
# oder `xcodebuild -exportArchive` nach Ihrer Freigabe.
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$REPO_ROOT/ios/WortlautIOS.xcodeproj"
SCHEME="WortlautIOS"
ARCHIVE_PATH="$REPO_ROOT/dist/WortlautIOS.xcarchive"
TEAM_ID="${WORTLAUT_DEVELOPMENT_TEAM:-}"

if [ -z "$TEAM_ID" ]; then
    echo "Fehler: Bitte WORTLAUT_DEVELOPMENT_TEAM setzen (z. B. WORTLAUT_DEVELOPMENT_TEAM=XXXXXXXXXX sh scripts/archive-ios.sh)." >&2
    exit 1
fi

mkdir -p "$REPO_ROOT/dist"

echo "Baue signiertes Release-Archiv für Team $TEAM_ID ..."
xcodebuild -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE_PATH" \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    -allowProvisioningUpdates \
    archive

echo ""
echo "Archiv erstellt: $ARCHIVE_PATH"
echo "Für TestFlight-Upload in Xcode öffnen: open \"$ARCHIVE_PATH\""
