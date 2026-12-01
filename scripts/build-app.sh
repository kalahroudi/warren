#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Builds build/Warren.app from the SwiftPM build. Development build, ad-hoc signed.
# Release builds (signing, notarization) are spec 003.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

swift build -c release --product WarrenApp
swift build -c release --product warren
bin="$(swift build -c release --product WarrenApp --show-bin-path)/WarrenApp"

app=build/Warren.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
cp "$bin" "$app/Contents/MacOS/Warren"
# The CLI ships inside the app: agents start it as `warren mcp` (through ~/Warren/bin/warren, which the app links).
cp "$(dirname "$bin")/warren" "$app/Contents/Helpers/warren"
cp App/Info.plist "$app/Contents/Info.plist"
cp App/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app/Contents/Helpers/warren" >/dev/null
codesign --force --sign - "$app" >/dev/null
echo "$app"
