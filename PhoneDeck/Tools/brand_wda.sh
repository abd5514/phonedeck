#!/bin/zsh
# Gives the built WebDriverAgent app (the one PhoneDeck installs on the iPhone or
# Simulator) the PhoneDeck icon and name, then signs it again with the same
# certificate and entitlements Xcode used.
#
#   brand_wda.sh <path to WebDriverAgentRunner-Runner.app> <iphoneos|iphonesimulator>
#
# PhoneDeck runs it before every WebDriverAgent start. It does nothing when the app
# already has the current icon. Work happens on a copy, so a failure leaves the
# original app untouched.
set -euo pipefail

APP=${${1:?usage: brand_wda.sh <Runner.app> <iphoneos|iphonesimulator>}:A}
PLATFORM=${2:?usage: brand_wda.sh <Runner.app> <iphoneos|iphonesimulator>}
HERE=${0:A:h}
ASSETS=$HERE/iPhoneIcon.xcassets
PB=/usr/libexec/PlistBuddy

[[ -d $APP ]] || { echo "brand_wda: no app at $APP" >&2; exit 1; }

# Changes when the icon or this script changes, so new versions get applied.
MARK=$(cat "$ASSETS/AppIcon.appiconset/icon_1024.png" "$0" | shasum -a 1 | cut -c1-12)
if [[ $($PB -c 'Print :PhoneDeckIcon' "$APP/Info.plist" 2>/dev/null || true) == "$MARK" ]]; then
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/icons"
cp -R "$APP" "$TMP/Runner.app"
COPY=$TMP/Runner.app

# Compile the icon the way Xcode does for an app target.
xcrun actool "$ASSETS" --compile "$TMP/icons" --platform "$PLATFORM" \
    --minimum-deployment-target 15.0 --app-icon AppIcon \
    --target-device iphone --target-device ipad \
    --output-partial-info-plist "$TMP/icons.plist" --output-format human-readable-text >/dev/null
cp "$TMP"/icons/* "$COPY/"

$PB -c 'Delete :CFBundleIcons' "$COPY/Info.plist" 2>/dev/null || true
$PB -c 'Delete :CFBundleIcons~ipad' "$COPY/Info.plist" 2>/dev/null || true
$PB -c "Merge $TMP/icons.plist" "$COPY/Info.plist"
$PB -c 'Delete :CFBundleDisplayName' "$COPY/Info.plist" 2>/dev/null || true
$PB -c 'Add :CFBundleDisplayName string PhoneDeck' "$COPY/Info.plist"
$PB -c 'Delete :PhoneDeckIcon' "$COPY/Info.plist" 2>/dev/null || true
$PB -c "Add :PhoneDeckIcon string $MARK" "$COPY/Info.plist"

# Sign again: same certificate (found by its SHA-1) and the same entitlements.
if [[ $PLATFORM == iphoneos ]]; then
    codesign -d --entitlements "$TMP/ent.plist" --xml "$APP" 2>/dev/null
    (cd "$TMP" && codesign -d --extract-certificates=cert "$APP" 2>/dev/null)
    IDENTITY=$(shasum -a 1 "$TMP/cert0" | cut -d' ' -f1)
    codesign -f -s "$IDENTITY" --entitlements "$TMP/ent.plist" --generate-entitlement-der "$COPY" 2>&1
else
    codesign -f -s - "$COPY" 2>&1
fi
codesign --verify "$COPY"

rm -rf "$APP"
mv "$COPY" "$APP"
echo "brand_wda: PhoneDeck icon applied ($MARK)"
