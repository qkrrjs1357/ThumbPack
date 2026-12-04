#!/bin/bash
# ThumbPack.app 을 이 폴더에 만듭니다.
# 사용법: ./build.sh [버전]   (버전을 안 쓰면 VERSION 파일 값)
# 필요한 것: Xcode Command Line Tools(swiftc). 앱 실행에는 ffmpeg 필요 (brew install ffmpeg)
cd "$(dirname "$0")" || exit 1

if ! command -v swiftc >/dev/null 2>&1; then
    echo "swiftc가 없습니다. 터미널에서 'xcode-select --install' 을 실행한 뒤 다시 시도하세요."
    exit 1
fi

ver="${1:-$(cat VERSION)}"
app="ThumbPack.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"

if ! swiftc -swift-version 5 -O -o "$app/Contents/MacOS/ThumbPack" Sources/main.swift; then
    echo "빌드 실패. 위 오류 메시지를 확인하세요."
    rm -rf "$app"
    exit 1
fi

cat > "$app/Contents/Info.plist" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>ThumbPack</string>
    <key>CFBundleDisplayName</key><string>ThumbPack</string>
    <key>CFBundleIdentifier</key><string>local.thumbpack.app</string>
    <key>CFBundleExecutable</key><string>ThumbPack</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>$ver</string>
    <key>CFBundleShortVersionString</key><string>$ver</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLISTEOF

codesign --force --sign - "$app" >/dev/null 2>&1
xattr -dr com.apple.quarantine "$app" 2>/dev/null

echo "완료: $(pwd)/$app (v$ver)"
