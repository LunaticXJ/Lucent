#!/bin/bash
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: scripts/lucent.sh build|install mac|ios|ios-sim|tv|tv-sim [UDID]
       scripts/lucent.sh devices
Build Debug without launching. install builds first. ios uses Personal Team
when a device is supplied. tv supports build only. ios-sim and tv-sim
use the project simulators by default. Override LUCENT_DERIVED_DATA if needed.
HELP
}
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
action=${1:-help}
case "$action" in
    help|-h|--help) usage; exit 0 ;;
    devices) xcrun simctl list devices available; xcrun devicectl list devices; exit 0 ;;
    build|install) ;;
    *) usage >&2; exit 2 ;;
esac
[[ $# -ge 2 && $# -le 3 ]] || { usage >&2; exit 2; }
target=$2
device=${3:-}
settings=(CODE_SIGNING_ALLOWED=NO)
case "$target" in
    mac) platform=macOS; destination='platform=macOS' ;;
    ios)
        platform=iOS
        destination='generic/platform=iOS'
        if [[ -n "$device" ]]; then
            destination="platform=iOS,id=$device"
            settings=(LUCENT_SIGNING_MODE=Personal)
        elif [[ "$action" == install ]]; then
            echo 'Specify the iPhone or iPad UDID.' >&2
            exit 2
        fi ;;
    tv) platform=tvOS; destination='generic/platform=tvOS' ;;
    ios-sim)
        platform=iOS
        device=${device:-736120C9-6141-45FF-B977-C55346D9355A}
        destination="platform=iOS Simulator,id=$device" ;;
    tv-sim)
        platform=tvOS
        device=${device:-Lucent Apple TV 4K}
        destination="platform=tvOS Simulator,name=$device"
        if [[ "$device" =~ ^[0-9a-fA-F-]{36}$ ]]; then
            destination="platform=tvOS Simulator,id=$device"
        fi ;;
    *) usage >&2; exit 2 ;;
esac
if [[ "$target" == mac || "$target" == tv ]]; then
    if [[ $# -gt 2 || ( "$target" == tv && "$action" == install ) ]]; then
        usage >&2
        exit 2
    fi
fi
derived=${LUCENT_DERIVED_DATA:-"$root/output/DerivedData"}
scheme="Lucent-$platform"
products="$derived/Build/Products/Debug"
case "$target" in
    ios) products+=-iphoneos ;;
    ios-sim) products+=-iphonesimulator ;;
    tv) products+=-appletvos ;;
    tv-sim) products+=-appletvsimulator ;;
esac
app="$products/$scheme.app"
xcodebuild -quiet -project Lucent.xcodeproj -scheme "$scheme" -configuration Debug \
    -destination "$destination" -derivedDataPath "$derived" "${settings[@]}" build
[[ -d "$app" ]] || { echo "Missing build product: $app" >&2; exit 1; }
echo "Built $app"
[[ "$action" == install ]] || exit 0
case "$target" in
    mac) bash scripts/install-macos-local.sh "$app" ;;
    ios) xcrun devicectl device install app --device "$device" "$app" ;;
    *-sim)
        xcrun simctl bootstatus "$device" -b
        xcrun simctl install "$device" "$app" ;;
esac
echo "Installed on ${device:-macOS}. Application not launched."
