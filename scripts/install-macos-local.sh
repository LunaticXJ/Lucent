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
if [[ "$bundle_id" != com.lucent.app.macos ]]; then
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
python3 - "$repo_root/Generated/macOS.entitlements" "$staging/local.entitlements" <<'PY'
import plistlib,sys
from pathlib import Path
values=plistlib.loads(Path(sys.argv[1]).read_bytes())
values={key:value for key,value in values.items() if not key.startswith('com.apple.developer.icloud')}
Path(sys.argv[2]).write_bytes(plistlib.dumps(values))
PY
/usr/bin/codesign --force --deep --sign - --entitlements "$staging/local.entitlements" "$staging/Lucent.app"
/usr/bin/codesign --verify --deep --strict "$staging/Lucent.app"
if [[ -e "$destination_app" ]]; then mv "$destination_app" "$staging/previous.app"; fi
mv "$staging/Lucent.app" "$destination_app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination_app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$destination_app/Contents/Info.plist")
printf 'Installed Lucent %s: %s\n' "$version" "$destination_app"
printf 'Local ad-hoc signing; iCloud unavailable. Application was not launched.\n'
