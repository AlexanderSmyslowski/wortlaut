#!/bin/sh
# Baut dkaraush/tinyasr (Apache-2.0) als lokales iOS-XCFramework (Device + Simulator)
# für Stufe 2b von Wortlaut. Voraussetzung: Rust (rustup + cargo) und Xcode Command Line Tools.
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="${TINYASR_WORK_DIR:-$REPO_ROOT/.build/tinyasr-src}"
OUT_DIR="$REPO_ROOT/dist"
XCFRAMEWORK_OUT="$OUT_DIR/TinyASR.xcframework"
TINYASR_REPO="${TINYASR_REPO:-https://github.com/dkaraush/tinyasr.git}"
TINYASR_REF="${TINYASR_REF:-main}"

if ! command -v cargo >/dev/null 2>&1 || ! command -v rustup >/dev/null 2>&1; then
    echo "Fehler: Rust (rustup und cargo) ist nicht installiert." >&2
    echo "Installation: https://rustup.rs" >&2
    exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "Fehler: xcodebuild wurde nicht gefunden. Bitte Xcode installieren." >&2
    exit 1
fi

mkdir -p "$OUT_DIR"

if [ ! -d "$WORK_DIR/.git" ]; then
    echo "Klone dkaraush/tinyasr ($TINYASR_REF) nach $WORK_DIR ..."
    git clone --depth 1 --branch "$TINYASR_REF" "$TINYASR_REPO" "$WORK_DIR"
fi

echo "Installiere Rust-iOS-Targets (aarch64-apple-ios, aarch64-apple-ios-sim) ..."
rustup target add aarch64-apple-ios aarch64-apple-ios-sim

cd "$WORK_DIR"
echo "Baue libtinyasr.a (mit C-API) für iOS (arm64) ..."
cargo build --release --features c-api --target aarch64-apple-ios

echo "Baue libtinyasr.a (mit C-API) für iOS Simulator (arm64) ..."
cargo build --release --features c-api --target aarch64-apple-ios-sim

HEADERS_STAGE="$REPO_ROOT/.build/tinyasr-headers"
mkdir -p "$HEADERS_STAGE"
cp "$WORK_DIR/include/tinyasr.h" "$HEADERS_STAGE/"
if [ -f "$WORK_DIR/include/tinylid.h" ]; then
    cp "$WORK_DIR/include/tinylid.h" "$HEADERS_STAGE/"
fi

cat > "$HEADERS_STAGE/module.modulemap" <<'EOF'
module CTinyASR {
    header "tinyasr.h"
    export *
}
EOF

if [ -d "$XCFRAMEWORK_OUT" ]; then
    echo "Fehler: $XCFRAMEWORK_OUT existiert bereits. Bitte vorher entfernen oder umbenennen." >&2
    exit 1
fi

xcodebuild -create-xcframework \
    -library "$WORK_DIR/target/aarch64-apple-ios/release/libtinyasr.a" \
    -headers "$HEADERS_STAGE" \
    -library "$WORK_DIR/target/aarch64-apple-ios-sim/release/libtinyasr.a" \
    -headers "$HEADERS_STAGE" \
    -output "$XCFRAMEWORK_OUT"

echo "Fertig: $XCFRAMEWORK_OUT"
