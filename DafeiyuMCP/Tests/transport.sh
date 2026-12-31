#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p work/cache
swiftc -swift-version 5 -DVERIFY_IPC -module-cache-path "$PWD/work/cache" Sources/{PetCommand,PetIPC,PetListener,PetScore,ScoreLibrary}.swift DafeiyuMCP/Tests/Transport.swift -o work/ipc-check
work/ipc-check
