#!/bin/sh
# Builds FU—NE.app (universal, ad-hoc signed). --install copies it to /Applications; --zip makes
# build/FU-NE-macOS.zip for the website's download page (../../assets/download, mac.html).
set -e
cd "$(dirname "$0")"
# The newest SDK can be newer than the Swift compiler in the Command Line Tools: use the newest
# macOS 26 SDK that matches it (override with SDKROOT=... ./build.sh).
CLT=/Library/Developer/CommandLineTools/SDKs
if [ -z "$SDKROOT" ]; then
  for s in MacOSX26.5.sdk MacOSX26.sdk MacOSX15.sdk; do [ -d "$CLT/$s" ] && SDKROOT="$CLT/$s" && break; done
fi
export SDKROOT
APP="build/FU—NE.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Icon: a 1024 px PNG drawn by make-icon.swift, then every size macOS wants.
swiftc -O make-icon.swift -o build/make-icon -sdk "$SDKROOT" -framework AppKit
build/make-icon build/icon-1024.png
ICONSET=build/AppIcon.iconset && mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) build/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# One app for Apple silicon and Intel Macs (a universal binary).
swiftc -O main.swift browser-panel.swift browser-agent.swift -o build/FUNE-arm64 -sdk "$SDKROOT" -framework AppKit -framework WebKit -target arm64-apple-macos13.0
swiftc -O main.swift browser-panel.swift browser-agent.swift -o build/FUNE-x86_64 -sdk "$SDKROOT" -framework AppKit -framework WebKit -target x86_64-apple-macos13.0
lipo -create build/FUNE-arm64 build/FUNE-x86_64 -output "$APP/Contents/MacOS/FUNE"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --deep -s - "$APP"
echo "Built $APP"

if [ "$1" = "--install" ]; then
  rm -rf "/Applications/FU—NE.app"
  cp -R "$APP" /Applications/
  echo "Installed /Applications/FU—NE.app"
fi

if [ "$1" = "--zip" ]; then
  # ditto keeps the bundle as macOS expects it (signature, extended attributes).
  ditto -c -k --keepParent "$APP" build/FU-NE-macOS.zip
  echo "Zipped build/FU-NE-macOS.zip ($(du -h build/FU-NE-macOS.zip | cut -f1))"
fi
