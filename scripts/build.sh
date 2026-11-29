#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT_DIR/build"
BIN_PATH="$OUT_DIR/patch-pikpak-darkmode"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    swiftc -Osize -Xlinker -dead_strip -target arm64-apple-macos13.0 \
        "$ROOT_DIR/Sources/main.swift" "$ROOT_DIR/Sources/DarkReaderData.swift" \
        -framework AppKit -framework CryptoKit \
        -o "$OUT_DIR/patch-pikpak-darkmode-arm64"
    swiftc -Osize -Xlinker -dead_strip -target x86_64-apple-macos13.0 \
        "$ROOT_DIR/Sources/main.swift" "$ROOT_DIR/Sources/DarkReaderData.swift" \
        -framework AppKit -framework CryptoKit \
        -o "$OUT_DIR/patch-pikpak-darkmode-x86_64"
    lipo -create \
        "$OUT_DIR/patch-pikpak-darkmode-arm64" \
        "$OUT_DIR/patch-pikpak-darkmode-x86_64" \
        -output "$BIN_PATH"
    rm -f "$OUT_DIR/patch-pikpak-darkmode-arm64" "$OUT_DIR/patch-pikpak-darkmode-x86_64"
else
    ARCH="$(uname -m)"
    swiftc -Osize -Xlinker -dead_strip -target "${ARCH}-apple-macos13.0" \
        "$ROOT_DIR/Sources/main.swift" "$ROOT_DIR/Sources/DarkReaderData.swift" \
        -framework AppKit -framework CryptoKit \
        -o "$BIN_PATH"
fi

strip -rSTx "$BIN_PATH"
chmod +x "$BIN_PATH"
echo "Built $BIN_PATH ($(du -h "$BIN_PATH" | awk '{print $1}'))"
