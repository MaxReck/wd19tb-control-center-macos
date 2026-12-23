#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PKG_DIR="$ROOT_DIR/app"
BUILD_DIR="$ROOT_DIR/build"
APP_NAME="WD19TB Control Center"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

echo "==> Building WD19TBControlCenter (release)..."
(cd "$APP_PKG_DIR" && swift build -c release)
BIN_DIR="$(cd "$APP_PKG_DIR" && swift build -c release --show-bin-path)"
BIN_PATH="$BIN_DIR/WD19TBControlCenter"

if [[ ! -x "$BIN_PATH" ]]; then
  echo "ERROR: Built binary not found at $BIN_PATH"
  exit 1
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/WD19TBControlCenter"
chmod 755 "$MACOS_DIR/WD19TBControlCenter"

# Generate native macOS .icns app icon using Swift CoreGraphics + iconutil
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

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
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in sizes {
    let s = CGFloat(px)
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
    let ctx = NSGraphicsContext.current!.cgContext

    // Rounded squircle background
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let path = CGPath(roundedRect: rect, cornerWidth: s * 0.22, cornerHeight: s * 0.22, transform: nil)
    ctx.addPath(path)
    ctx.clip()

    let cs = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(colorSpace: cs, components: [0.09, 0.14, 0.24, 1.0])!,
        CGColor(colorSpace: cs, components: [0.05, 0.07, 0.13, 1.0])!
    ] as CFArray
    let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])

    // Subtle dock body silhouette at bottom
    let dockRect = CGRect(x: s * 0.19, y: s * 0.19, width: s * 0.62, height: s * 0.15)
    let dockPath = CGPath(roundedRect: dockRect, cornerWidth: s * 0.04, cornerHeight: s * 0.04, transform: nil)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.22, 0.30, 0.44, 0.9])!)
    ctx.addPath(dockPath)
    ctx.fillPath()

    // Dock LED bar
    let ledRect = CGRect(x: s * 0.43, y: s * 0.245, width: s * 0.14, height: s * 0.035)
    let ledPath = CGPath(roundedRect: ledRect, cornerWidth: s * 0.017, cornerHeight: s * 0.017, transform: nil)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.35, 0.85, 1.0, 1.0])!)
    ctx.addPath(ledPath)
    ctx.fillPath()

    // Glowing Power Ring above dock
    let center = CGPoint(x: s * 0.5, y: s * 0.60)
    let radius = s * 0.19
    let strokeW = max(1.5, s * 0.055)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.28, 0.72, 1.0, 1.0])!)
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.addArc(center: center, radius: radius, startAngle: CGFloat.pi * 0.72, endAngle: CGFloat.pi * 2.28, clockwise: false)
    ctx.strokePath()

    // Power stem
    ctx.move(to: CGPoint(x: center.x, y: center.y + radius * 0.15))
    ctx.addLine(to: CGPoint(x: center.x, y: center.y + radius * 1.15))
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
    }
}
SWIFT

if command -v iconutil >/dev/null 2>&1; then
  iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns"
fi
rm -rf "$ICONSET_DIR"

cat > "$CONTENTS/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>WD19TB Control Center</string>
    <key>CFBundleExecutable</key>
    <string>WD19TBControlCenter</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.wd19tb-control-center</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>WD19TB Control Center</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "$APP_BUNDLE"
echo "==> Built: ${APP_BUNDLE}"
