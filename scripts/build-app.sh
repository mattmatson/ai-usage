#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="AI Usage.app"
BUILD_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/$APP_NAME"
INSTALL_PATH="/Applications/$APP_NAME"

echo "Building AIUsage (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/AIUsage"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/AIUsage"
chmod +x "$APP_BUNDLE/Contents/MacOS/AIUsage"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# Generate a clean native app icon (.icns) using Swift/AppKit + iconutil
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit

let outDir = CommandLine.arguments[1]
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
    (1024, "icon_512x512@2x.png"),
]

func renderIcon(px: Int) -> Data? {
    let size = CGFloat(px)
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

    let inset = size * 0.08
    let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: size * 0.22, yRadius: size * 0.22)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.13, green: 0.16, blue: 0.20, alpha: 1),
        NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.13, alpha: 1)
    ])!
    gradient.draw(in: path, angle: -90)

    // Three sleek progress bars (Claude, OpenAI, Gemini)
    let bars: [(CGFloat, CGFloat, NSColor)] = [
        (0.66, 0.88, NSColor(calibratedRed: 0.28, green: 0.78, blue: 0.42, alpha: 1)),
        (0.47, 0.96, NSColor(calibratedRed: 0.34, green: 0.72, blue: 0.96, alpha: 1)),
        (0.28, 0.74, NSColor(calibratedRed: 0.62, green: 0.56, blue: 0.96, alpha: 1)),
    ]
    let barX = size * 0.22
    let barW = size * 0.56
    let barH = size * 0.09

    for (yFrac, fillFrac, color) in bars {
        let barY = size * yFrac
        let track = NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: barW, height: barH), xRadius: barH / 2, yRadius: barH / 2)
        NSColor.white.withAlphaComponent(0.14).setFill()
        track.fill()

        let fill = NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: barW * fillFrac, height: barH), xRadius: barH / 2, yRadius: barH / 2)
        color.setFill()
        fill.fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (px, name) in sizes {
    if let data = renderIcon(px: px) {
        try? data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "Signing app bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Installing to $INSTALL_PATH..."
pkill -x AIUsage 2>/dev/null || true
rm -rf "$INSTALL_PATH"
cp -R "$APP_BUNDLE" "$INSTALL_PATH"

echo "Done: $INSTALL_PATH"
