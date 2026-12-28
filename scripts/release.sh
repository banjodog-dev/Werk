#!/usr/bin/env bash
#
# Archive Werk and upload it to TestFlight, fully automated via an App Store Connect API key.
#
# Prerequisites (one-time):
#   1. An App Store Connect API key (.p8) with "App Manager" access:
#        App Store Connect → Users and Access → Integrations → App Store Connect API → generate.
#      Note the Key ID and the Issuer ID shown on that page.
#   2. An app record for the bundle id `com.banjodog.werk` must exist in App Store Connect
#        (App Store Connect → Apps → "+"). The bundle id is also registered automatically by the
#        cloud-signing step below if your account allows it.
#   3. The proxy deployed and `Werk/Secrets.swift` pointing at it (see proxy/README.md).
#   4. Export signs manually (see ExportOptions.plist), so it never needs Xcode's Apple account or
#      cloud signing: the "Apple Distribution: … (BFVFN4P4M2)" identity must be in the login keychain,
#      and the App Store profiles "Werk App Store" (com.banjodog.werk) and "Werk Widgets App Store"
#      (com.banjodog.werk.widgets) must be installed in
#      ~/Library/Developer/Xcode/UserData/Provisioning Profiles. Both expire 2027-11-01; recreate
#      them (IOS_APP_STORE, tied to the Apple Distribution cert) via the API key when they do.
#
# Usage:
#   export ASC_KEY_ID=XXXXXXXXXX
#   export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
#   export ASC_KEY_PATH=/absolute/path/to/AuthKey_XXXXXXXXXX.p8
#   ./scripts/release.sh
#
# Each run uses a unique, monotonic build number (git commit count) so every upload is accepted.

set -euo pipefail
cd "$(dirname "$0")/.."

: "${ASC_KEY_ID:?Set ASC_KEY_ID (App Store Connect API Key ID)}"
: "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID (App Store Connect API Issuer ID)}"
: "${ASC_KEY_PATH:?Set ASC_KEY_PATH (absolute path to the AuthKey_*.p8 file)}"

SCHEME="Werk"
ARCHIVE_PATH="build/Werk.xcarchive"
EXPORT_PATH="build/export"
# Build number is the single source of truth in project.yml (CURRENT_PROJECT_VERSION).
# Bump it there before each upload; App Store Connect rejects a duplicate/lower number.
BUILD_NUMBER="$(grep -E 'CURRENT_PROJECT_VERSION:' project.yml | grep -oE '"[0-9]+"' | tr -d '"')"

echo "==> Sanity checks"
if ! security find-identity -v -p codesigning | grep -q "Apple Distribution: .*(BFVFN4P4M2)"; then
  echo "!! No 'Apple Distribution' identity for team BFVFN4P4M2 in the keychain (needed for manual export signing)." >&2
  exit 1
fi
PROFILE_DIR="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
for profile in "Werk App Store" "Werk Widgets App Store" "Werk Watch App Store"; do
  if ! grep -lqa "<string>$profile</string>" "$PROFILE_DIR"/*.mobileprovision 2>/dev/null; then
    echo "!! Provisioning profile '$profile' is not installed in $PROFILE_DIR." >&2
    exit 1
  fi
done
if grep -q "YOUR-PROXY.vercel.app" Werk/Secrets.swift 2>/dev/null; then
  echo "!! Werk/Secrets.swift still has the placeholder proxyURL — deploy the proxy and set the real URL first." >&2
  exit 1
fi

echo "==> Build number: $BUILD_NUMBER (from project.yml — make sure it exceeds the last upload)"

echo "==> Regenerating project (xcodegen)"
xcodegen generate

echo "==> Archiving (Release, build $BUILD_NUMBER)"
xcodebuild \
  -project Werk.xcodeproj \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  clean archive

echo "==> Exporting + uploading to TestFlight"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportOptionsPlist ExportOptions.plist \
  -exportPath "$EXPORT_PATH" \
  -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"

echo "==> Done. Build $BUILD_NUMBER uploaded; it'll appear in TestFlight after Apple finishes processing (a few minutes)."
