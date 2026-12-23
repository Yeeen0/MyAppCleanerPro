#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_BUNDLE="$ROOT_DIR/build/AppCleaner Pro.app"
RELEASE_DIR="$ROOT_DIR/build/release"
STAGING_DIR="$RELEASE_DIR/dmg_staging"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "▶ Бандл не найден, запускаю bundle_app.sh..."
    "$ROOT_DIR/Scripts/bundle_app.sh"
fi

echo "▶ Проверка подписи $APP_BUNDLE..."
codesign --verify --deep --strict "$APP_BUNDLE"

VERSION="$(defaults read "$APP_BUNDLE/Contents/Info.plist" CFBundleShortVersionString)"
DMG_NAME="AppCleaner-Pro-v${VERSION}-arm64.dmg"
ZIP_NAME="AppCleaner-Pro-v${VERSION}-arm64.zip"
DMG_PATH="$RELEASE_DIR/$DMG_NAME"
ZIP_PATH="$RELEASE_DIR/$ZIP_NAME"
SUMS_PATH="$RELEASE_DIR/SHA256SUMS.txt"

rm -rf "$RELEASE_DIR"
mkdir -p "$STAGING_DIR"

echo "▶ Подготовка содержимого DMG для v${VERSION}..."
ditto "$APP_BUNDLE" "$STAGING_DIR/AppCleaner Pro.app"
ln -s /Applications "$STAGING_DIR/Applications"

echo "▶ Создание образа $DMG_NAME..."
hdiutil create \
    -volname "AppCleaner Pro ${VERSION}" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "▶ Создание архива $ZIP_NAME..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

rm -rf "$STAGING_DIR"

echo "▶ Расчёт SHA-256 контрольных сумм..."
(
    cd "$RELEASE_DIR"
    shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > "$SUMS_PATH"
)

echo "✅ Релизные артефакты готовы в $RELEASE_DIR:"
ls -lh "$DMG_PATH" "$ZIP_PATH" "$SUMS_PATH"
echo "▶ SHA256SUMS.txt:"
cat "$SUMS_PATH"
