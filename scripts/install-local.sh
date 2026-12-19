#!/bin/bash
# Install a committed local snapshot without changing the checkout or TestFlight.
set -euo pipefail
cd "$(dirname "$0")/.."
name="Usual Bot"
prefix=dev.usualbot.local.ime
dest=${USUALBOT_INSTALL_DIR:-"$HOME/Applications"}
app="$dest/$name.app"
previous="$dest/.$name.previous"
mode=${1:-install}
die() { echo "$*" >&2; exit 1; }
case "$mode" in
    install|--rollback|--status) ;;
    *) die "Usage: $0 [--status | --rollback]" ;;
esac
[[ $# -le 1 && "$dest" == /* ]] || die "Use an absolute install directory and at most one argument."

verify() {
    [[ -d "$1" && ! -L "$1" ]] || die "Missing or invalid bundle: $1"
    [[ $(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist") == "$prefix.UsualBot" ]] ||
        die "Unexpected bundle ID at $1"
    codesign --verify --deep --strict "$1"
}
if [[ "$mode" == --status ]]; then
    for bundle in "$app" "$previous"; do
        [[ -e "$bundle" ]] || continue
        verify "$bundle"
        revision=$(plutil -extract UsualBotCommit raw "$bundle/Contents/Info.plist" 2>/dev/null || echo unknown)
        echo "$bundle ($revision)"
    done
    exit 0
fi

mkdir -p "$dest"
dest=$(cd "$dest" && pwd -P)
app="$dest/$name.app"
previous="$dest/.$name.previous"
check_idle() {
    # A running copy can still have the old path after the app was moved to the Trash.
    if ps -axo comm= | grep -Fx -e "$app/Contents/MacOS/UsualBot" \
        -e "$dest/Usual Bot Local.app/Contents/MacOS/UsualBot" >/dev/null; then
        die "Quit $name before installing or rolling back."
    fi
}
check_idle
lock="$dest/.usualbot-install.lock"
mkdir "$lock" || die "Another install may be running. Check $lock."
work=
cleanup() {
    if [[ -n "$work" && -d "$work/old" ]]; then
        echo "Previous app retained at $work/old" >&2
    elif [[ -n "$work" ]]; then
        rm -rf "$work"
    fi
    rmdir "$lock"
}
trap cleanup EXIT
work=$(mktemp -d "$dest/.usualbot.XXXXXXXX")
new="$work/$name.app"
if [[ "$mode" == --rollback ]]; then
    verify "$previous"
    ditto "$previous" "$new"
else
    [[ $(git branch --show-current) == local ]] || die "Switch to local first."
    revision=$(git rev-parse HEAD)
    [[ -z $(git status --porcelain) ]] || die "Commit or set aside pending changes first."
    . scripts/xcode.sh
    mkdir "$work/src"
    git archive "$revision" | tar -xf - -C "$work/src"
    (
        cd "$work/src"
        # Match the original Local build's keychain names, including its app lock.
        sources=Packages/HermesKit/Sources
        find "$sources" -name '*.swift' -exec sed -E -i '' \
            's/"Usual Bot (gateway sign-in|push relay|app lock|phone access)"/"Usual Bot Local \1"/g' {} +
        for service in "gateway sign-in" "push relay" "app lock" "phone access"; do
            grep -rFq "\"Usual Bot Local $service\"" "$sources" || die "Check keychain service: $service"
        done
        taskpolicy -c utility xcodebuild build -quiet -project UsualBot.xcodeproj \
            -scheme UsualBot -configuration Release -destination 'platform=macOS,arch=arm64' \
            -derivedDataPath "$work/build" CODE_SIGNING_ALLOWED=NO \
            BUNDLE_ID_PREFIX="$prefix" USUAL_PUSH=NO USUAL_UPDATES=NO \
            ASSETCATALOG_COMPILER_APPICON_NAME=AppIconDev
    )
    mv "$work/build/Build/Products/Release/UsualBot.app" "$new"
    rm -rf "$new/Contents/PlugIns"
    plist="$new/Contents/Info.plist"
    plutil -replace CFBundleName -string "$name" "$plist"
    plutil -replace CFBundleDisplayName -string "$name" "$plist"
    plutil -insert UsualBotCommit -string "$revision" "$plist"
    entitlements="$work/src/Config/UsualBot-macOS.entitlements"
    /usr/libexec/PlistBuddy -c 'Delete :com.apple.security.application-groups' "$entitlements"
    codesign --force --sign - --options runtime --entitlements "$entitlements" "$new"
fi

verify "$new"
check_idle
if [[ -e "$previous" || -L "$previous" ]]; then verify "$previous"; fi
current="$app"
if [[ ! -e "$current" && ! -L "$current" ]]; then
    current="$dest/Usual Bot Local.app"
fi
if [[ -e "$current" || -L "$current" ]]; then
    verify "$current"
    mv "$current" "$work/old"
fi
if ! mv "$new" "$app"; then
    if [[ -d "$work/old" ]]; then mv "$work/old" "$current"; fi
    exit 1
fi
if [[ -d "$work/old" ]]; then
    if [[ -e "$previous" ]]; then mv "$previous" "$work/discard"; fi
    mv "$work/old" "$previous"
fi
echo "Installed $app"
