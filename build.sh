#!/bin/sh
# Builds build/slab.app. "./build.sh debug" keeps bounds checks and symbols.
set -e
cd "$(dirname "$0")"
app=build/slab.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
cp icon/slab.icns "$app/Resources/"
flags="-o:speed -no-bounds-check"
[ "$1" = debug ] && flags="-debug"
# Odin gives every thread a 4 MB scratch arena by default; they grow when needed
odin build src -out:"$app/MacOS/slab" $flags -source-code-locations:filename -define:DEFAULT_TEMP_ALLOCATOR_BACKING_SIZE=131072 -minimum-os-version:14.0
cat > "$app/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>slab</string>
<key>CFBundleIconFile</key><string>slab</string>
<key>CFBundleIdentifier</key><string>local.slab</string>
<key>CFBundleName</key><string>slab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Text or folder</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.text</string><string>public.source-code</string><string>public.folder</string></array>
</dict></array>
</dict></plist>
P
codesign --force --sign - build/slab.app 2>/dev/null
echo "built build/slab.app"
