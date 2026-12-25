#!/bin/bash
# Install an ad-hoc signed local build without changing project entitlements or app data.
set -euo pipefail
source_app="${1:?Usage: install-macos-local.sh BUILT_APP [DESTINATION_APP]}"
destination_app="${2:-$HOME/Applications/Lucent.app}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$destination_app" != /* || "$destination_app" != *.app ]]; then
    echo 'Destination must be an absolute .app path.' >&2
    exit 1
fi
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$source_app/Contents/Info.plist")
if [[ "$bundle_id" != com.lucent.*.macos || ! -x "$source_app/Contents/MacOS/Lucent-macOS" ]]; then
    echo 'Expected the Lucent macOS application.' >&2
    exit 1
fi
if [[ -e "$destination_app" ]]; then
    existing_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination_app/Contents/Info.plist")
    if [[ "$existing_id" != "$bundle_id" ]]; then
        echo 'Refusing to replace a different application.' >&2
        exit 1
    fi
fi
mkdir -p "$(dirname "$destination_app")"
staging=$(mktemp -d "$(dirname "$destination_app")/.lucent-install.XXXXXX")
cleanup() {
    if [[ ! -e "$destination_app" && -d "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$destination_app"
    fi
    rm -rf "$staging"
}
trap cleanup EXIT
/usr/bin/ditto "$source_app" "$staging/Lucent.app"
info="$staging/Lucent.app/Contents/Info.plist"
plugin="$staging/Lucent.app/Contents/PlugIns/LucentDock.docktileplugin"
mkdir -p "$plugin/Contents/MacOS" "$plugin/Contents/Resources"
cat > "$plugin/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$bundle_id.docktile</string>
    <key>CFBundleExecutable</key><string>LucentDock</string>
    <key>CFBundlePackageType</key><string>BNDL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>NSPrincipalClass</key><string>LucentDockTile</string>
</dict>
</plist>
PLIST
xcrun swiftc -O -parse-as-library -Xlinker -bundle -module-name LucentDock "$repo_root/scripts/MacDockTile.swift" -o "$plugin/Contents/MacOS/LucentDock"
/usr/bin/plutil -insert NSDockTilePlugIn -string LucentDock.docktileplugin "$info"
for artwork in "$repo_root"/Sources/LucentApp/Resources/Assets.xcassets/AppIcon{Original,GraphiteRose,MintFold}Preview.imageset/icon.png; do
    name=$(basename "$(dirname "$artwork")" Preview.imageset)
    mkdir "$staging/$name.iconset"
    xcrun swift "$repo_root/scripts/mac-local-icon.swift" "$artwork" "$staging/$name.iconset"
    /usr/bin/iconutil -c icns "$staging/$name.iconset" -o "$plugin/Contents/Resources/$name.icns"
done
/usr/bin/codesign --force --deep --sign - --entitlements "$repo_root/Config/Personal/macOS.entitlements" "$staging/Lucent.app"
/usr/bin/codesign --verify --deep --strict "$staging/Lucent.app"
if [[ -e "$destination_app" ]]; then mv "$destination_app" "$staging/previous.app"; fi
mv "$staging/Lucent.app" "$destination_app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination_app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$destination_app/Contents/Info.plist")
printf 'Installed Lucent %s: %s\n' "$version" "$destination_app"
printf 'Local ad-hoc signing; iCloud unavailable. Application was not launched.\n'
