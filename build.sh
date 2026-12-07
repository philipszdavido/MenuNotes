#!/bin/bash
# Builds MenuNotes.app (SwiftUI macros require the full Xcode toolchain)
set -e
cd "$(dirname "$0")"

developer_dir="${DEVELOPER_DIR:-$(xcode-select -p)}"
if [[ "$developer_dir" == "/Library/Developer/CommandLineTools" ]]; then
    for candidate in "/Applications/Xcode.app/Contents/Developer" \
                     "/Applications/Xcode-beta.app/Contents/Developer"; do
        if [[ -f "$candidate/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
            developer_dir="$candidate"
            break
        fi
    done
fi

if [[ ! -f "$developer_dir/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
    echo "Error: MenuNotes requires the full Xcode toolchain for SwiftUI macros." >&2
    echo "Install Xcode or set DEVELOPER_DIR to its Contents/Developer directory." >&2
    exit 1
fi

DEVELOPER_DIR="$developer_dir" xcrun --sdk macosx swiftc -O main.swift -o MenuNotes
rm -rf MenuNotes.app
mkdir -p MenuNotes.app/Contents/MacOS MenuNotes.app/Contents/Resources
mv MenuNotes MenuNotes.app/Contents/MacOS/
cp Assets/AppIcon.icns MenuNotes.app/Contents/Resources/
cat > MenuNotes.app/Contents/Info.plist << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>MenuNotes</string>
<key>CFBundleIdentifier</key><string>com.local.menunotes</string>
<key>CFBundleExecutable</key><string>MenuNotes</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
echo "Built MenuNotes.app. Run: open MenuNotes.app"
