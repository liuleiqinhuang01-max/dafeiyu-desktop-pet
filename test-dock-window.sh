#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p work/cache
swiftc -swift-version 5 -module-cache-path "$PWD/work/cache" Sources/{WindowPlacement,WindowDock,QWalkRig}.swift Tests/DockWindowTest.swift -o work/dock-window-test
work/dock-window-test
