#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p work/cache
swiftc -swift-version 5 -O -DVERIFY_SCORE -module-cache-path "$PWD/work/cache" Sources/{ScoreLibrary,Grand}.swift Tests/ScoreTest.swift -o work/score-test
work/score-test "$PWD/Assets/Scores" "$PWD/Assets/Salamander" "$@"
