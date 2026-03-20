#!/bin/bash
set -euo pipefail

# ╔══════════════════════════════════════════════════════════════╗
# ║    Generate an Xcode project from the Swift Package          ║
# ║                                                              ║
# ║    This creates a .xcodeproj you can open in Xcode and      ║
# ║    build with Cmd+R (one click!).                            ║
# ╚══════════════════════════════════════════════════════════════╝

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$PROJECT_DIR"

echo ""
echo "  🔊 Generating Xcode project for SyncSurround..."
echo ""

# Generate Xcode project from Package.swift
swift package generate-xcodeproj 2>&1 || {
    echo ""
    echo "  ⚠  'swift package generate-xcodeproj' is deprecated."
    echo "     Opening the Package.swift directly in Xcode works too!"
    echo ""
    echo "  Alternative: Just open the project folder in Xcode:"
    echo "    open Package.swift"
    echo ""
    echo "  Xcode will treat the Swift Package as a native project."
    echo ""
}

# If the xcodeproj was created, configure it
if [ -d "$PROJECT_DIR/SyncSurround.xcodeproj" ]; then
    echo "  ✅ SyncSurround.xcodeproj created!"
    echo ""
    echo "  To open in Xcode:"
    echo "    open SyncSurround.xcodeproj"
    echo ""
    echo "  Then select 'SyncSurroundApp' scheme and press Cmd+R"
else
    echo "  Opening Package.swift in Xcode instead..."
    echo ""
    echo "  Run this command:"
    echo "    open Package.swift"
    echo ""
    echo "  Xcode will open the project. Select 'SyncSurroundApp'"
    echo "  scheme from the toolbar and press Cmd+R to build & run."
fi

echo ""
