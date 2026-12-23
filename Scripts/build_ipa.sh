#!/usr/bin/env bash
# Build arm64 packages without an Apple developer certificate:
#   dist/MitmCat-trollstore.tipa   TrollStore package (ad-hoc signed with NE + App ID entitlements)
#   dist/MitmCat-sideload.ipa      Sideload package (ad-hoc signed with standard NE entitlements)
#   dist/MitmCat-unsigned.ipa      Raw unsigned IPA (no _CodeSignature)
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

DIST="$ROOT/dist"
DERIVED="$ROOT/.build/DerivedData"
LOG="$ROOT/.build/build-release.log"
APP="$DERIVED/Build/Products/Release-iphoneos/MitmCat.app"

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/MitmCat-ipa-stage.XXXXXX")
cleanup() { rm -rf -- "$STAGE"; }
trap cleanup EXIT

if command -v xcodegen >/dev/null 2>&1; then
    xcodegen generate >/dev/null
fi

mkdir -p "$ROOT/.build" "$DIST"

EXTRA_BUILD_ARGS=()
if [[ -n "${MITMCAT_MARKETING_VERSION:-}" ]]; then
    EXTRA_BUILD_ARGS+=("MARKETING_VERSION=${MITMCAT_MARKETING_VERSION}")
fi

echo "› Building Release (arm64)..."
if ! xcodebuild \
    -project MitmCat.xcodeproj \
    -scheme MitmCat \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$DERIVED" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    AD_HOC_CODE_SIGNING_ALLOWED=NO \
    ${EXTRA_BUILD_ARGS[@]+"${EXTRA_BUILD_ARGS[@]}"} \
    build > "$LOG" 2>&1; then
    tail -80 "$LOG"
    echo "Build failed. Full log: $LOG" >&2
    exit 1
fi
grep -E 'BUILD SUCCEEDED|\*\* BUILD SUCCEEDED' "$LOG" | tail -1

[[ -x "$APP/MitmCat" ]] || { echo "Missing app executable" >&2; exit 1; }
[[ -x "$APP/PlugIns/PacketTunnel.appex/PacketTunnel" ]] || { echo "Missing PacketTunnel executable" >&2; exit 1; }

for variant in trollstore sideload unsigned; do
    mkdir -p "$STAGE/$variant/Payload"
    cp -R "$APP" "$STAGE/$variant/Payload/"
done

TS_APP="$STAGE/trollstore/Payload/MitmCat.app"
SL_APP="$STAGE/sideload/Payload/MitmCat.app"
UNSIGNED_APP="$STAGE/unsigned/Payload/MitmCat.app"

xattr -cr "$TS_APP" "$SL_APP" "$UNSIGNED_APP"

# Raw unsigned variant: strip any signature metadata from app and embedded extension.
rm -rf \
    "$UNSIGNED_APP/_CodeSignature" \
    "$UNSIGNED_APP/embedded.mobileprovision" \
    "$UNSIGNED_APP/PlugIns/PacketTunnel.appex/_CodeSignature" \
    "$UNSIGNED_APP/PlugIns/PacketTunnel.appex/embedded.mobileprovision"

# Sideload variant: ad-hoc sign inside-out with standard Network Extension entitlements.
codesign --force --sign - --timestamp=none \
    --entitlements "$ROOT/Entitlements/PacketTunnel.entitlements" \
    "$SL_APP/PlugIns/PacketTunnel.appex" >/dev/null
codesign --force --sign - --timestamp=none \
    --entitlements "$ROOT/Entitlements/MitmCat.entitlements" \
    "$SL_APP" >/dev/null

# TrollStore variant: ad-hoc sign inside-out with TrollStore entitlements (matching Team/App IDs + NE).
codesign --force --sign - --timestamp=none \
    --entitlements "$ROOT/Entitlements/PacketTunnel-TrollStore.entitlements" \
    "$TS_APP/PlugIns/PacketTunnel.appex" >/dev/null
codesign --force --sign - --timestamp=none \
    --entitlements "$ROOT/Entitlements/MitmCat-TrollStore.entitlements" \
    "$TS_APP" >/dev/null

entitlements_of() {
    codesign -d --entitlements :- "$1" 2>/dev/null || true
}

verify_signed() {
    local app=$1
    local verification
    verification=$(codesign --verify --deep --strict --verbose=2 "$app" 2>&1) || {
        printf '%s\n' "$verification" >&2
        return 1
    }
    [[ "$verification" == *"valid on disk"* ]] || {
        printf '%s\n' "$verification" >&2
        return 1
    }
}

verify_signed "$SL_APP"
verify_signed "$TS_APP"
[[ ! -e "$UNSIGNED_APP/_CodeSignature" ]] || { echo "Unsigned app still contains _CodeSignature" >&2; exit 1; }
[[ ! -e "$UNSIGNED_APP/PlugIns/PacketTunnel.appex/_CodeSignature" ]] || { echo "Unsigned appex still contains _CodeSignature" >&2; exit 1; }

SL_APP_ENTS=$(entitlements_of "$SL_APP")
SL_EXT_ENTS=$(entitlements_of "$SL_APP/PlugIns/PacketTunnel.appex")
TS_APP_ENTS=$(entitlements_of "$TS_APP")
TS_EXT_ENTS=$(entitlements_of "$TS_APP/PlugIns/PacketTunnel.appex")

grep -q 'packet-tunnel-provider' <<<"$SL_APP_ENTS"
grep -q 'packet-tunnel-provider' <<<"$SL_EXT_ENTS"
grep -q 'packet-tunnel-provider' <<<"$TS_APP_ENTS"
grep -q 'packet-tunnel-provider' <<<"$TS_EXT_ENTS"
grep -q 'MITMCAT000.sb.moe.mitmcat' <<<"$TS_APP_ENTS"
grep -q 'MITMCAT000.sb.moe.mitmcat.tunnel' <<<"$TS_EXT_ENTS"
grep -q 'group.sb.moe.mitmcat' <<<"$TS_APP_ENTS"
grep -q 'group.sb.moe.mitmcat' <<<"$TS_EXT_ENTS"

rm -f "$DIST/MitmCat-trollstore.tipa" \
      "$DIST/MitmCat-sideload.ipa" \
      "$DIST/MitmCat-unsigned.ipa" \
      "$DIST/SHA256SUMS.txt"

(cd "$STAGE/trollstore" && zip -qry -X "$DIST/MitmCat-trollstore.tipa" Payload)
(cd "$STAGE/sideload" && zip -qry -X "$DIST/MitmCat-sideload.ipa" Payload)
(cd "$STAGE/unsigned" && zip -qry -X "$DIST/MitmCat-unsigned.ipa" Payload)

for pkg in "$DIST/MitmCat-trollstore.tipa" \
           "$DIST/MitmCat-sideload.ipa" \
           "$DIST/MitmCat-unsigned.ipa"; do
    unzip -tqq "$pkg"
done

(cd "$DIST" && shasum -a 256 \
    MitmCat-trollstore.tipa \
    MitmCat-sideload.ipa \
    MitmCat-unsigned.ipa > SHA256SUMS.txt)

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")
{
    echo "MitmCat $version ($build)"
    echo "Bundle ID: sb.moe.mitmcat"
    echo "Extension ID: sb.moe.mitmcat.tunnel"
    echo "Built: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "Minimum iOS: $(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP/Info.plist")"
    echo "Architecture: arm64"
    echo
    echo "MitmCat-trollstore.tipa: TrollStore package (ad-hoc signed with Network Extension + App/Team ID entitlements)"
    echo "MitmCat-sideload.ipa: Sideload package (ad-hoc signed with Network Extension entitlements)"
    echo "MitmCat-unsigned.ipa: Raw unsigned IPA (no _CodeSignature)"
    echo
    cat "$DIST/SHA256SUMS.txt"
} > "$DIST/BUILD-INFO.txt"

echo
echo "Done:"
ls -lh "$DIST/MitmCat-trollstore.tipa" \
       "$DIST/MitmCat-sideload.ipa" \
       "$DIST/MitmCat-unsigned.ipa" \
       "$DIST/SHA256SUMS.txt"
echo
cat "$DIST/BUILD-INFO.txt"
