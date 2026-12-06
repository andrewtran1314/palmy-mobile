#!/bin/bash
# Archive + upload Palmy to TestFlight.
# Requires PALMY_TEAM_ID and PALMY_CLIENT_KEY in Config/Local.xcconfig.
set -euo pipefail
cd "$(dirname "$0")/.."

LOCAL=Config/Local.xcconfig
TEAM=$(sed -n 's/^PALMY_TEAM_ID *= *//p' "$LOCAL" 2>/dev/null | tr -d ' \n' || true)
if [ -z "$TEAM" ]; then
    echo "error: PALMY_TEAM_ID is empty — set your Apple Developer team ID in $LOCAL" >&2
    exit 1
fi

# Bump the build number: YYMMDDHHmm — always increases, readable.
BUILD_NUM=$(date +%y%m%d%H%M)
if grep -q '^PALMY_BUILD_NUMBER' "$LOCAL" 2>/dev/null; then
    sed -i '' "s/^PALMY_BUILD_NUMBER *=.*/PALMY_BUILD_NUMBER = $BUILD_NUM/" "$LOCAL"
else
    echo "PALMY_BUILD_NUMBER = $BUILD_NUM" >> "$LOCAL"
fi
PREFIX=$(sed -n 's/^PALMY_BUNDLE_PREFIX *= *//p' Config/Base.xcconfig | tr -d ' \n')
echo "build number: $BUILD_NUM  team: $TEAM  bundle: $PREFIX"

# A Test Store key can never ship: it crashes Release launches.
RC_KEY=$(sed -n 's/^PALMY_REVENUECAT_KEY *= *//p' Config/Base.xcconfig "$LOCAL" 2>/dev/null | tail -1 | tr -d ' \n')
if [[ "$RC_KEY" == test_* ]]; then
    echo "error: PALMY_REVENUECAT_KEY is a Test Store key — Release builds need the appl_… key" >&2
    exit 1
fi

# ExportOptions.plist is generated — the team ID stays in Local.xcconfig.
mkdir -p build
cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>signingCertificate</key>
	<string>Apple Distribution</string>
	<key>teamID</key>
	<string>${TEAM}</string>
	<key>provisioningProfiles</key>
	<dict>
		<key>${PREFIX}</key>
		<string>Palmy AppStore</string>
		<key>${PREFIX}.share</key>
		<string>Palmy Share AppStore</string>
		<key>${PREFIX}.activity</key>
		<string>Palmy Activity AppStore</string>
	</dict>
	<key>uploadSymbols</key>
	<true/>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
</dict>
</plist>
PLIST

xcodegen generate

xcodebuild archive \
    -project Palmy.xcodeproj \
    -scheme Palmy \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath build/Palmy.xcarchive

xcodebuild -exportArchive \
    -archivePath build/Palmy.xcarchive \
    -exportOptionsPlist build/ExportOptions.plist \
    -exportPath build/export \
    -allowProvisioningUpdates

echo "uploaded build $BUILD_NUM to App Store Connect"
