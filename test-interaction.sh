#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p work/cache
# Reuse the production app delegate and the same private state transitions.
sed -e '/^@main$/,$d' -e 's/let defaults=UserDefaults.whale/let defaults=InteractionTest.preferences/' Sources/App.swift > work/Interaction.swift
cat Tests/InteractionTest.swift DafeiyuMCP/Tests/AppControl.swift >> work/Interaction.swift
sources=()
for source in Sources/*.swift; do
  case "$source" in
    Sources/App.swift|Sources/Sound.swift|Sources/SystemAudio.swift) ;;
    *) sources+=("$source") ;;
  esac
done
swiftc -swift-version 5 -O -whole-module-optimization -DVERIFY_IPC -parse-as-library -module-cache-path "$PWD/work/cache" "${sources[@]}" work/Interaction.swift -o work/interaction-test
work/interaction-test
