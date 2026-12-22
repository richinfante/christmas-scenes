#!/bin/sh
# Builds and runs the offline soundtrack renderer. Args are passed through.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/build"
swiftc -O -o "$ROOT/build/render_soundtrack" "$ROOT"/VibeAudio/*.swift "$ROOT/tools/render_soundtrack/main.swift"
"$ROOT/build/render_soundtrack" "$@"
