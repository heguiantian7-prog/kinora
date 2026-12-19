#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

swiftc \
  -module-cache-path "$TMP_DIR/modcache" \
  "$ROOT/Shared/Platform/AppLanguage.swift" \
  "$ROOT/Shared/Models/MediaItem.swift" \
  "$ROOT/Shared/Library/FilenameParser.swift" \
  "$ROOT/Shared/Library/MKVReader.swift" \
  "$ROOT/Shared/Player/Subtitles.swift" \
  "$ROOT/Tests/KinoraTests.swift" \
  -o "$TMP_DIR/kinora_tests"

"$TMP_DIR/kinora_tests"
