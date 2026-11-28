#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/4] Building Helios release binaries..."
swift build -c release

APP_DIR="$ROOT_DIR/dist/Helios.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

echo "==> [2/4] Copying executable & generating app icon..."
cp ".build/release/Helios" "$MACOS_DIR/Helios"
chmod +x "$MACOS_DIR/Helios"

# Generate crisp vector Helios Sun/Display AppIcon.icns using AppKit via Swift
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" << 'SWIFT_ICON'
import AppKit

let outDir = CommandLine.arguments[1]
let sizes = [16, 32, 64, 128, 256, 512, 1024]

for px in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: px, height: px)
    let inset = CGFloat(px) * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = CGFloat(px) * 0.22
    let path = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

    let bgGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.12, green: 0.13, blue: 0.18, alpha: 1.0),
        NSColor(calibratedRed: 0.22, green: 0.14, blue: 0.10, alpha: 1.0)
    ])!
    bgGrad.draw(in: path, angle: -45)

    // Glowing Helios solar ring
    let sunRadius = CGFloat(px) * 0.24
    let center = NSPoint(x: CGFloat(px) * 0.5, y: CGFloat(px) * 0.52)
    let sunRect = NSRect(x: center.x - sunRadius, y: center.y - sunRadius, width: sunRadius * 2, height: sunRadius * 2)
    let sunGrad = NSGradient(colors: [
        NSColor(calibratedRed: 1.0, green: 0.85, blue: 0.30, alpha: 1.0),
        NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.10, alpha: 1.0)
    ])!
    sunGrad.draw(in: NSBezierPath(ovalIn: sunRect), angle: 90)

    // Display stand bar
    let barW = CGFloat(px) * 0.34
    let barH = max(2.0, CGFloat(px) * 0.045)
    let barRect = NSRect(x: center.x - barW / 2, y: CGFloat(px) * 0.17, width: barW, height: barH)
    NSColor(calibratedWhite: 0.92, alpha: 0.85).setFill()
    NSBezierPath(roundedRect: barRect, xRadius: barH / 2, yRadius: barH / 2).fill()

    NSGraphicsContext.restoreGraphicsState()

    if let png = rep.representation(using: .png, properties: [:]) {
        if px <= 512 {
            try? png.write(to: URL(fileURLWithPath: "\(outDir)/icon_\(px)x\(px).png"))
        }
        if px >= 32 {
            let half = px / 2
            try? png.write(to: URL(fileURLWithPath: "\(outDir)/icon_\(half)x\(half)@2x.png"))
        }
    }
}
SWIFT_ICON

iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns" || true
rm -rf "$(dirname "$ICONSET_DIR")"

echo "==> [3/4] Writing Info.plist..."
cat > "$CONTENTS_DIR/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Helios</string>
    <key>CFBundleExecutable</key>
    <string>Helios</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.helios.displayengine</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Helios</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>100</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.helios.urlscheme</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>helios</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

plutil -lint "$CONTENTS_DIR/Info.plist"

echo "==> [4/4] Ad-hoc codesigning Helios.app (non-sandboxed)..."
codesign --force --deep --sign - "$APP_DIR"
codesign -dv "$APP_DIR" 2>&1 | head -n 6

echo "==> Done! Packaged app at: $APP_DIR"
