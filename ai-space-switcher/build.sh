#!/bin/bash
# 编译单文件 Swift 程序，打包成 ~/Applications/AISpaceSwitcher.app
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="AISpaceSwitcher"
SOURCE="AISpaceSwitcher.swift"
BUILD_DIR="$PWD/build"
APP_PATH="${AISWITCHER_APP_PATH:-$HOME/Applications/$APP_NAME.app}"
BIN_NAME="$APP_NAME"

echo "==> 编译"
mkdir -p "$BUILD_DIR"
ARCH="$(uname -m)"
swiftc \
    -parse-as-library \
    -swift-version 5 \
    -target "${ARCH}-apple-macos13.0" \
    -O \
    "$SOURCE" \
    -framework AppKit \
    -framework Carbon \
    -o "$BUILD_DIR/$BIN_NAME"

if [ -f "Assets/AppIcon-1024.png" ]; then
    echo "==> 生成图标"
    rm -rf "$BUILD_DIR/AppIcon.iconset"
    mkdir -p "$BUILD_DIR/AppIcon.iconset"
    for s in 16 32 128 256 512; do
        sips -z "$s" "$s" "Assets/AppIcon-1024.png" \
            --out "$BUILD_DIR/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
        d=$((s * 2))
        sips -z "$d" "$d" "Assets/AppIcon-1024.png" \
            --out "$BUILD_DIR/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$BUILD_DIR/AppIcon.icns"
fi

echo "==> 停止旧实例"
if pgrep -x "$BIN_NAME" >/dev/null 2>&1; then
    osascript -e 'tell application id "com.ccjh.aispaceswitcher" to quit' \
        >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -x "$BIN_NAME" >/dev/null 2>&1 || break
        sleep 0.15
    done
    pkill -x "$BIN_NAME" >/dev/null 2>&1 || true
    sleep 0.2
fi

echo "==> 组装 $APP_PATH"
# 不整个删除 bundle：保留原有路径与可能的外部引用。
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$BUILD_DIR/$BIN_NAME" "$APP_PATH/Contents/MacOS/$BIN_NAME"
chmod +x "$APP_PATH/Contents/MacOS/$BIN_NAME"
cp Info.plist "$APP_PATH/Contents/Info.plist"

if [ -f "$BUILD_DIR/AppIcon.icns" ]; then
    cp "$BUILD_DIR/AppIcon.icns" "$APP_PATH/Contents/Resources/AppIcon.icns"
fi

plutil -lint "$APP_PATH/Contents/Info.plist" >/dev/null

echo "==> ad-hoc 签名"
xattr -cr "$APP_PATH" 2>/dev/null || true
codesign --force --sign - --identifier com.ccjh.aispaceswitcher "$APP_PATH"
codesign --verify --strict "$APP_PATH"

echo "==> 完成：$APP_PATH"
echo "    启动：open \"$APP_PATH\""
