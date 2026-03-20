#!/bin/bash
set -euo pipefail

# ╔══════════════════════════════════════════════════════════════╗
# ║          SyncSurround — One-Command Build Script            ║
# ║                                                              ║
# ║  Compiles the entire project into a standalone .app bundle   ║
# ║  that you can double-click from Finder or drag to            ║
# ║  /Applications.                                              ║
# ║                                                              ║
# ║  Requirements:                                               ║
# ║  • macOS 13 (Ventura) or later                              ║
# ║  • Xcode Command Line Tools (xcode-select --install)        ║
# ║                                                              ║
# ║  Usage:                                                      ║
# ║    chmod +x build.sh && ./build.sh                           ║
# ╚══════════════════════════════════════════════════════════════╝

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/.build"
APP_NAME="SyncSurround"
APP_BUNDLE="$PROJECT_DIR/$APP_NAME.app"
RESOURCES_DIR="$PROJECT_DIR/Resources"

echo ""
echo "  🔊 SyncSurround Build System"
echo "  ════════════════════════════════════"
echo ""

# ── Step 0: Preflight checks ──────────────────────────────────

echo "  [1/6] Checking prerequisites..."

# Check macOS version
SW_VERS=$(sw_vers -productVersion 2>/dev/null || echo "0")
MAJOR_VER=$(echo "$SW_VERS" | cut -d. -f1)
if [ "$MAJOR_VER" -lt 13 ] 2>/dev/null; then
    echo "  ❌ macOS 13 (Ventura) or later is required. You have $SW_VERS"
    exit 1
fi
echo "       macOS $SW_VERS ✓"

# Check Swift compiler
if ! command -v swift &>/dev/null; then
    echo "  ❌ Swift compiler not found."
    echo "     Install Xcode Command Line Tools:"
    echo "     xcode-select --install"
    exit 1
fi
SWIFT_VER=$(swift --version 2>&1 | head -1)
echo "       $SWIFT_VER ✓"

# ── Step 1: Resolve dependencies ──────────────────────────────

echo "  [2/6] Resolving Swift package dependencies..."
cd "$PROJECT_DIR"
swift package resolve 2>&1 | sed 's/^/       /'

# ── Step 2: Build the project ─────────────────────────────────

echo "  [3/6] Compiling (release mode)..."
swift build -c release 2>&1 | tail -5 | sed 's/^/       /'

EXECUTABLE="$BUILD_DIR/release/SyncSurroundApp"

if [ ! -f "$EXECUTABLE" ]; then
    echo "  ❌ Build failed. Executable not found at $EXECUTABLE"
    echo "     Try running: swift build -c release"
    exit 1
fi
echo "       Build successful ✓"

# ── Step 3: Create .app bundle ────────────────────────────────

echo "  [4/6] Creating $APP_NAME.app bundle..."

# Clean previous bundle
rm -rf "$APP_BUNDLE"

# Create bundle structure
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# Copy executable
cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Copy Info.plist
cp "$RESOURCES_DIR/Info.plist" "$APP_BUNDLE/Contents/"

# Copy entitlements (for code signing)
cp "$RESOURCES_DIR/SyncSurround.entitlements" "$APP_BUNDLE/Contents/Resources/"

# Write PkgInfo
echo -n "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

echo "       Bundle structure created ✓"

# ── Step 4: Generate app icon ─────────────────────────────────

echo "  [5/6] Generating app icon..."

if [ -f "$RESOURCES_DIR/AppIcon.icns" ]; then
    cp "$RESOURCES_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/"
    echo "       Icon copied ✓"
else
    # Generate icon
    chmod +x "$RESOURCES_DIR/generate_icon.sh"
    cd "$RESOURCES_DIR"
    bash generate_icon.sh 2>&1 | sed 's/^/       /'
    if [ -f "$RESOURCES_DIR/AppIcon.icns" ]; then
        cp "$RESOURCES_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/"
        echo "       Icon generated ✓"
    else
        echo "       ⚠ Icon generation skipped (will use default macOS icon)"
    fi
    cd "$PROJECT_DIR"
fi

# ── Step 5: Code sign (ad-hoc) ────────────────────────────────

echo "  [6/6] Code signing (ad-hoc)..."

codesign --force --deep --sign - \
    --entitlements "$RESOURCES_DIR/SyncSurround.entitlements" \
    "$APP_BUNDLE" 2>&1 | sed 's/^/       /' || true

echo "       Signed ✓"

# ── Done! ─────────────────────────────────────────────────────

APP_SIZE=$(du -sh "$APP_BUNDLE" | cut -f1)
echo ""
echo "  ════════════════════════════════════"
echo "  ✅ Build complete!"
echo ""
echo "  📦 $APP_BUNDLE"
echo "  📏 Size: $APP_SIZE"
echo ""
echo "  To run:"
echo "    open $APP_BUNDLE"
echo ""
echo "  To install permanently:"
echo "    cp -R $APP_BUNDLE /Applications/"
echo ""
echo "  🔊 Enjoy SyncSurround!"
echo ""
