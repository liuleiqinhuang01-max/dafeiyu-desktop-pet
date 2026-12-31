#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p DafeiyuMCP/构建 work/cache
for arch in arm64 x86_64; do
  swiftc -swift-version 5 -target "$arch-apple-macos14.2" -module-cache-path "$PWD/work/cache" -O -whole-module-optimization Sources/{PetCommand,PetIPC,PetScore,ScoreLibrary}.swift DafeiyuMCP/Server.swift -o "work/DafeiyuMCP.$arch"
done
server="$PWD/DafeiyuMCP/构建/dafeiyu-mcp"
candidate="$PWD/work/dafeiyu-mcp"
lipo -create work/DafeiyuMCP.arm64 work/DafeiyuMCP.x86_64 -output "$candidate"
codesign --force --sign - --timestamp=none "$candidate"
codesign --verify --strict "$candidate"
lipo "$candidate" -verify_arch arm64 x86_64
mv -f "$candidate" "$server"
echo "$server"
python3 -B DafeiyuMCP/config_examples.py
