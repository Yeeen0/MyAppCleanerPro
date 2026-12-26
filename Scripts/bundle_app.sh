#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Версия берётся из кода, поэтому приложение, расширение и фоновый сервис не могут разойтись.
VERSION="$(sed -n 's/.*static let current = "\([0-9.]*\)".*/\1/p' Sources/SharedCore/AppVersion.swift)"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "❌ Не удалось прочитать версию из Sources/SharedCore/AppVersion.swift" >&2
    exit 1
fi
BUILD_NUMBER="${VERSION//./}"

echo "▶ Сборка release-версии ${VERSION} (${BUILD_NUMBER})..."
swift build -c release

BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/AppCleaner Pro.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
HELPERS_DIR="$CONTENTS/Helpers"
PLUGINS_DIR="$CONTENTS/PlugIns"
RES_DIR="$CONTENTS/Resources"

APPEX_BUNDLE="$PLUGINS_DIR/AppCleanerFinderSync.appex"
APPEX_CONTENTS="$APPEX_BUNDLE/Contents"
APPEX_MACOS="$APPEX_CONTENTS/MacOS"
APPEX_RES="$APPEX_CONTENTS/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$HELPERS_DIR" "$APPEX_MACOS" "$APPEX_RES" "$RES_DIR"

echo "▶ Генерация иконки AppIcon.icns..."
ICONSET="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

swift - "$ICONSET" "$APPEX_RES" "$ROOT_DIR/Resources/Artwork/AppIcon-LiquidGlass@2x.png" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let iconsetPath = CommandLine.arguments[1]
let appexResPath = CommandLine.arguments[2]
let masterIconPath = CommandLine.arguments[3]
let masterIconImage = NSImage(contentsOfFile: masterIconPath)
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

func makeBitmap(size: Int) -> NSBitmapImageRep {
    NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
}

/// Renders AppIcon:
/// - For 16px and 32px: crisp optical hand-crafted 3-shape vector `01-Cut` mark (wide >=2px radial cut gap).
/// - For 64px..1024px: curated Nano Banana 3 Liquid Glass master with high-quality resampling.
func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    let rep = makeBitmap(size: size)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.interpolationQuality = .high

    if size >= 64, let master = masterIconImage {
        master.draw(in: NSRect(x: 0, y: 0, width: s, height: s), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // Crisp vector 16px / 32px 01-Cut icon (cobalt squircle + ivory disc + lifted mint wedge)
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = s * 0.22
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    cg.addPath(squircle)
    cg.setFillColor(NSColor(srgbRed: 0.13, green: 0.37, blue: 0.82, alpha: 1.0).cgColor)
    cg.fillPath()

    let center = CGPoint(x: s * 0.48, y: s * 0.48)
    let discR = s * 0.28
    let startGap = CGFloat.pi * 0.08
    let endGap = CGFloat.pi * 0.40

    cg.beginPath()
    cg.move(to: center)
    cg.addArc(center: center, radius: discR, startAngle: endGap, endAngle: startGap + CGFloat.pi * 2.0, clockwise: false)
    cg.closePath()
    cg.setFillColor(NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1.0).cgColor)
    cg.fillPath()

    // Lifted mint wedge at two o'clock (guaranteed optical gap >= 2 px)
    let midAngle = (startGap + endGap) / 2.0
    let shift = max(2.0, s * 0.11)
    let wCenter = CGPoint(x: center.x + cos(midAngle) * shift, y: center.y + sin(midAngle) * shift)
    cg.beginPath()
    cg.move(to: wCenter)
    cg.addArc(center: wCenter, radius: discR * 0.88, startAngle: startGap + 0.04, endAngle: endGap - 0.04, clockwise: false)
    cg.closePath()
    cg.setFillColor(NSColor(srgbRed: 0.35, green: 0.83, blue: 0.72, alpha: 1.0).cgColor)
    cg.fillPath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

// Crisp dark-blue rounded-square Eye icon for Finder Toolbar (matching user screenshot!)
func renderEyeBadge(size: Int) -> Data? {
    let s = CGFloat(size)
    let rep = makeBitmap(size: size)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    let inset = s * 0.04
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = s * 0.25
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    cg.saveGState()
    cg.addPath(path)
    cg.clip()
    let cs = CGColorSpaceCreateDeviceRGB()
    let colors = [
        NSColor(calibratedRed: 0.04, green: 0.14, blue: 0.36, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.09, green: 0.32, blue: 0.66, alpha: 1.0).cgColor
    ] as CFArray
    let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: s, y: s), options: [])
    cg.restoreGState()

    if let eye = NSImage(systemSymbolName: "eye.fill", accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.48, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let styled = eye.withSymbolConfiguration(cfg) {
            let ds = styled.size
            let sc = min((s * 0.68) / max(1, ds.width), (s * 0.56) / max(1, ds.height))
            let w = ds.width * sc
            let h = ds.height * sc
            styled.draw(in: NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (sz, filename) in sizes {
    if let png = renderIcon(size: sz) {
        try! png.write(to: URL(fileURLWithPath: iconsetPath).appendingPathComponent(filename))
    }
}

for (sz, name) in [(22, "ToolbarEye.png"), (44, "ToolbarEye@2x.png"), (18, "MenuEye.png"), (36, "MenuEye@2x.png")] {
    if let png = renderEyeBadge(size: sz) {
        try! png.write(to: URL(fileURLWithPath: appexResPath).appendingPathComponent(name))
    }
}
SWIFT

iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIcon.icns"
rm -rf "$ICONSET"

echo "▶ Копирование графики и звуков v4.0 в Resources..."
if [[ -d "$ROOT_DIR/Resources/Artwork" ]]; then
    mkdir -p "$RES_DIR/Artwork"
    cp "$ROOT_DIR/Resources/Artwork/"*.png "$RES_DIR/Artwork/"
fi
if [[ -d "$ROOT_DIR/Resources/Sounds" ]]; then
    mkdir -p "$RES_DIR/Sounds"
    cp "$ROOT_DIR/Resources/Sounds/"*.caf "$RES_DIR/Sounds/"
fi

echo "▶ Копирование бинарников..."
cp "$ROOT_DIR/.build/release/AppCleanerPro" "$MACOS_DIR/AppCleanerPro"
chmod +x "$MACOS_DIR/AppCleanerPro"

cp "$ROOT_DIR/.build/release/macguard-smc" "$HELPERS_DIR/macguard-smc"
chmod +x "$HELPERS_DIR/macguard-smc"

echo "▶ Сборка расширения Finder (AppCleanerFinderSync.appex)..."
swiftc -O -parse-as-library -application-extension \
    -module-name AppCleanerFinderSync \
    -target arm64-apple-macosx14.0 \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -framework Foundation -framework AppKit -framework FinderSync \
    "$ROOT_DIR/Sources/FinderSyncExt/FinderSync.swift" \
    -o "$APPEX_MACOS/AppCleanerFinderSync"
chmod +x "$APPEX_MACOS/AppCleanerFinderSync"

cat > "$APPEX_CONTENTS/Info.plist" <<'APPEXPLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleDisplayName</key>
    <string>AppCleaner Pro Finder</string>
    <key>CFBundleExecutable</key>
    <string>AppCleanerFinderSync</string>
    <key>CFBundleIdentifier</key>
    <string>com.appcleanerpro.app.FinderSync</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AppCleanerFinderSync</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>@VERSION@</string>
    <key>CFBundleVersion</key>
    <string>@BUILD@</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key>
        <dict/>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.FinderSync</string>
        <key>NSExtensionPrincipalClass</key>
        <string>AppCleanerFinderSync.FinderSync</string>
    </dict>
</dict>
</plist>
APPEXPLIST

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleDisplayName</key>
    <string>AppCleaner Pro</string>
    <key>CFBundleExecutable</key>
    <string>AppCleanerPro</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.appcleanerpro.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AppCleaner Pro</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>@VERSION@</string>
    <key>CFBundleVersion</key>
    <string>@BUILD@</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>CFBundleURLName</key>
            <string>com.appcleanerpro.app.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>appcleanerpro</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Application Bundle</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.apple.application-bundle</string>
                <string>public.directory</string>
            </array>
        </dict>
    </array>
    <key>ACPGitCommit</key>
    <string>@GIT_COMMIT@</string>
    <key>ACPBuildTimestamp</key>
    <string>@BUILD_TIME@</string>
</dict>
</plist>
PLIST

GIT_COMMIT="$(git -C "$ROOT_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
BUILD_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

for plist in "$CONTENTS/Info.plist" "$APPEX_CONTENTS/Info.plist"; do
    sed -i '' \
        -e "s/@VERSION@/${VERSION}/" \
        -e "s/@BUILD@/${BUILD_NUMBER}/" \
        -e "s/@GIT_COMMIT@/${GIT_COMMIT}/" \
        -e "s/@BUILD_TIME@/${BUILD_TIME}/" \
        "$plist"
    plutil -lint -s "$plist"
done

SIGN_ID="${CODESIGN_IDENTITY:--}"
echo "▶ Подпись (${SIGN_ID}, --options runtime, строго изнутри наружу, БЕЗ --deep на внешнем бандле)..."
codesign --force --options runtime --sign "$SIGN_ID" "$HELPERS_DIR/macguard-smc"
codesign --force --options runtime --sign "$SIGN_ID" --entitlements "$ROOT_DIR/Sources/FinderSyncExt/FinderSync.entitlements" "$APPEX_BUNDLE"

# Записываем проверяемый манифест сборки после подписи вложенных бинарников и до подписи внешнего бандла (`#41`).
HELPER_BIN_SHA="$(shasum -a 256 "$HELPERS_DIR/macguard-smc" | awk '{print $1}')"
APPEX_BIN_SHA="$(shasum -a 256 "$APPEX_MACOS/AppCleanerFinderSync" | awk '{print $1}')"
PLIST_SHA="$(shasum -a 256 "$CONTENTS/Info.plist" | awk '{print $1}')"
cat > "$RES_DIR/BuildManifest.json" <<JSON
{
  "version": "${VERSION}",
  "buildNumber": "${BUILD_NUMBER}",
  "gitCommit": "${GIT_COMMIT}",
  "builtAtUTC": "${BUILD_TIME}",
  "sealedArtifacts": {
    "macguard-smc": "${HELPER_BIN_SHA}",
    "AppCleanerFinderSync": "${APPEX_BIN_SHA}",
    "Info.plist": "${PLIST_SHA}"
  }
}
JSON

codesign --force --options runtime --sign "$SIGN_ID" "$APP_BUNDLE"

echo "✅ Готово: $APP_BUNDLE"

codesign --verify --deep --strict "$APP_BUNDLE"
for bin in "$HELPERS_DIR/macguard-smc" "$APPEX_BUNDLE" "$APP_BUNDLE"; do
    cs_info="$(codesign -dv --verbose=4 "$bin" 2>&1)"
    if [[ "$cs_info" != *"flags="*"runtime"* ]]; then
        echo "❌ Hardened Runtime (--options runtime) не подтверждён для: $bin" >&2
        exit 1
    fi
done
appex_ent="$(codesign -d --entitlements :- "$APPEX_BUNDLE" 2>/dev/null || true)"
if [[ "$appex_ent" != *"com.apple.security.app-sandbox"* ]]; then
    echo "❌ Sandbox entitlements утеряны у AppCleanerFinderSync.appex" >&2
    exit 1
fi

if [[ "${1:-}" == "--install" ]]; then
    TARGET="/Applications/AppCleaner Pro.app"
    STAGED="/Applications/.AppCleaner Pro.new.app"
    BACKUP="/Applications/.AppCleaner Pro.prev.app"
    APPEX_ID="com.appcleanerpro.app.FinderSync"
    LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    echo "▶ Установка в ${TARGET} (атомарная замена с откатом)..."
    rm -rf "$STAGED" "$BACKUP"
    ditto "$APP_BUNDLE" "$STAGED"
    codesign --verify --deep --strict "$STAGED"
    pkill -x AppCleanerPro 2>/dev/null || true
    sleep 1
    if [[ -d "$TARGET" ]]; then
        mv "$TARGET" "$BACKUP"
    fi
    if mv "$STAGED" "$TARGET" && codesign --verify --deep --strict "$TARGET"; then
        rm -rf "$BACKUP"
    else
        echo "❌ Ошибка замены ${TARGET} — откатываю предыдущую версию..." >&2
        rm -rf "$TARGET" "$STAGED"
        if [[ -d "$BACKUP" ]]; then
            mv "$BACKUP" "$TARGET"
        fi
        exit 1
    fi
    if ! "$LSREGISTER" -u "$APP_BUNDLE" >/dev/null 2>&1; then
        echo "ℹ️  Предупреждение: lsregister -u для временного бандла вернул ненулевой код (некритично)." >&2
    fi
    rm -rf "$APP_BUNDLE"

    echo "▶ Регистрация расширения Finder..."
    if ! ls_out="$("$LSREGISTER" -f "$TARGET" 2>&1)"; then
        echo "⚠️  lsregister -f вернул ошибку: ${ls_out}" >&2
    fi
    REGISTERED=0
    LAST_PK_ERR=""
    for _ in 1 2 3 4 5 6; do
        if ! pk_add="$(pluginkit -a "$TARGET/Contents/PlugIns/AppCleanerFinderSync.appex" 2>&1)"; then
            LAST_PK_ERR="$pk_add"
        fi
        if ! pk_use="$(pluginkit -e use -i "$APPEX_ID" 2>&1)"; then
            LAST_PK_ERR="$pk_use"
        fi
        if pluginkit -m -p com.apple.FinderSync -i "$APPEX_ID" 2>/dev/null | grep -q "$APPEX_ID"; then
            REGISTERED=1
            break
        fi
        sleep 1
    done
    if [[ "$REGISTERED" == 1 ]]; then
        echo "✅ Расширение Finder зарегистрировано и подтверждено pluginkit"
    else
        echo "⚠️  macOS пока не подтвердила расширение Finder (${LAST_PK_ERR:-нет записи в pluginkit}). Включите его в приложении: Настройки → «Включить кнопку в Finder»." >&2
    fi
    echo "✅ Установлено в ${TARGET}"
fi
