#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p work/key-contact-test/cache
swiftc -swift-version 5 -O -whole-module-optimization -module-cache-path "$PWD/work/key-contact-test/cache" Sources/{ScoreMotion,ScoreLibrary,Art,HandRig,Stage,Piano,Portrait,Whale,Fingering}.swift Tests/KeyContactTest.swift -o work/key-contact-test/probe
work/key-contact-test/probe
