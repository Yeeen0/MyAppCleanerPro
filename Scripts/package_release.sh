#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_BUNDLE="$ROOT_DIR/build/AppCleaner Pro.app"
RELEASE_DIR="$ROOT_DIR/build/release"
STAGING_DIR="$RELEASE_DIR/dmg_staging"

EXPECTED_VERSION="$(sed -n 's/.*static let current = "\([0-9.]*\)".*/\1/p' Sources/SharedCore/AppVersion.swift)"
EXPECTED_COMMIT="$(git -C "$ROOT_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"

# #41: Never package a stale build/AppCleaner Pro.app from an earlier revision.
# Always rebuild fresh by default; even with SKIP_REBUILD=1, strictly verify version, git commit, and manifest hashes!
if [[ "${SKIP_REBUILD:-0}" != "1" || ! -d "$APP_BUNDLE" ]]; then
    echo "▶ Чистая пересборка свежего бандла (${EXPECTED_VERSION} @ ${EXPECTED_COMMIT:0:7})..."
    "$ROOT_DIR/Scripts/bundle_app.sh"
fi

echo "▶ Проверка происхождения и подписи $APP_BUNDLE..."
codesign --verify --deep --strict "$APP_BUNDLE"

VERSION="$(defaults read "$APP_BUNDLE/Contents/Info.plist" CFBundleShortVersionString)"
BUNDLE_COMMIT="$(defaults read "$APP_BUNDLE/Contents/Info.plist" ACPGitCommit 2>/dev/null || echo missing)"
if [[ "$VERSION" != "$EXPECTED_VERSION" ]]; then
    echo "❌ Версия бандла (${VERSION}) не совпадает с AppVersion.swift (${EXPECTED_VERSION}) — упаковка отменена." >&2
    exit 1
fi
if [[ "$EXPECTED_COMMIT" != "unknown" && "$BUNDLE_COMMIT" != "$EXPECTED_COMMIT" ]]; then
    echo "❌ Устаревший артефакт: бандл собран с ${BUNDLE_COMMIT}, а HEAD=${EXPECTED_COMMIT}. Выполните пересборку." >&2
    exit 1
fi
if [[ ! -f "$APP_BUNDLE/Contents/Resources/BuildManifest.json" ]]; then
    echo "❌ В бандле отсутствует BuildManifest.json — устаревшая или неполная сборка." >&2
    exit 1
fi
python3 - "$APP_BUNDLE" "$EXPECTED_VERSION" "$EXPECTED_COMMIT" <<'PY'
import hashlib, json, pathlib, sys
bundle = pathlib.Path(sys.argv[1])
expected_ver, expected_sha = sys.argv[2], sys.argv[3]
manifest = json.loads((bundle / "Contents/Resources/BuildManifest.json").read_text())
assert manifest["version"] == expected_ver, f"version mismatch: {manifest['version']} != {expected_ver}"
if expected_sha != "unknown":
    assert manifest["gitCommit"] == expected_sha, f"commit mismatch: {manifest['gitCommit']} != {expected_sha}"
checks = {
    "macguard-smc": bundle / "Contents/Helpers/macguard-smc",
    "AppCleanerFinderSync": bundle / "Contents/PlugIns/AppCleanerFinderSync.appex/Contents/MacOS/AppCleanerFinderSync",
    "Info.plist": bundle / "Contents/Info.plist",
}
for name, p in checks.items():
    actual = hashlib.sha256(p.read_bytes()).hexdigest()
    assert actual == manifest["sealedArtifacts"][name], f"sealed artifact hash mismatch for {name}"
print("✅ BuildManifest.json и SHA-256 всех запечатанных артефактов подтверждены.")
PY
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
