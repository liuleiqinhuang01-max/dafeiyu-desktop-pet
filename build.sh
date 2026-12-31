#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
PRODUCT_VERSION=$(tr -d '\r\n' < VERSION)
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)" == "$PRODUCT_VERSION" ]] || { echo "VERSION and Info.plist differ" >&2; exit 1; }
mkdir -p work/cache work/Whale.iconset outputs
app="$PWD/outputs/鲸鱼娘钢琴${PRODUCT_VERSION}-MCP/鲸鱼娘钢琴.app"
variant=-DPORTABLE
case "${1:-}" in
  --yu01)
    # Personal local build only. Never stage weights, indices or source recordings.
    variant=-DLOCAL_YU01
    app="$PWD/DafeiyuMCP/构建/鲸鱼娘钢琴_${PRODUCT_VERSION}.app"
    ;;
  "") ;;
  *) echo 'Usage: ./build.sh [--yu01]' >&2; exit 2 ;;
esac
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
flags=(-swift-version 5 -target "$(uname -m)-apple-macos14.2" -module-cache-path "$PWD/work/cache")
swiftc "${flags[@]}" Sources/{Art,Whale,Portrait,Fingering,Piano,Stage,HandRig}.swift Tests/Draw.swift Tests/Exercise.swift -o work/render
work/render work/icon 2 1
for s in 16 32 128 256 512; do
    sips -z "$s" "$s" work/icon.png --out "work/Whale.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z "$((s*2))" "$((s*2))" work/icon.png --out "work/Whale.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
swift -module-cache-path "$PWD/work/cache" Tests/Icon.swift "$app/Contents/Resources/Whale.icns"
test -f Assets/Salamander/manifest.json
ditto Assets/Salamander "$app/Contents/Resources/Salamander"
mkdir -p "$app/Contents/Resources/Scores"
cp Assets/Scores/*.json Assets/Scores/SOURCES*.md "$app/Contents/Resources/Scores/"
cp Assets/Whale.png Assets/Chibi.png "$app/Contents/Resources/"
ditto Assets/QWalk "$app/Contents/Resources/QWalk"
cp Info.plist "$app/Contents/"
if [[ "$variant" == -DLOCAL_YU01 ]]; then
    plutil -insert DafeiyuLocalVoiceRoot -string "$PWD" "$app/Contents/Info.plist"
fi
plutil -lint "$app/Contents/Info.plist"
# Build source-only MCP bridge, then stage only audited runtime resources.
# No voice weights, recorded guide, local config, or user data enter the bundle.
bash DafeiyuMCP/build.sh
python3 -B Mac/runtime_template.py --output "$app/Contents/Resources/RuntimeTemplate" --server "$PWD/DafeiyuMCP/构建/dafeiyu-mcp"
for arch in arm64 x86_64; do
    swiftc "$variant" -swift-version 5 -target "$arch-apple-macos14.2" -module-cache-path "$PWD/work/cache" -O -whole-module-optimization Sources/*.swift -o "work/WhalePiano.$arch"
done
lipo -create work/WhalePiano.arm64 work/WhalePiano.x86_64 -output work/WhalePiano
cp work/WhalePiano "$app/Contents/MacOS/"
codesign -fs - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
lipo -archs "$app/Contents/MacOS/WhalePiano"
echo "$app"
