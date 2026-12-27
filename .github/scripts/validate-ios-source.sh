#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IOS="$ROOT/app/ios"

fail() {
  echo "::error::$*" >&2
  exit 1
}

test -d "$IOS" || fail "Missing app/ios/. The future native iOS ZIP must be extracted into app/ios/."
test -f "$IOS/Runner.xcworkspace/contents.xcworkspacedata" ||
  fail "Missing app/ios/Runner.xcworkspace/contents.xcworkspacedata."
test -f "$IOS/Runner.xcodeproj/project.pbxproj" ||
  fail "Missing app/ios/Runner.xcodeproj/project.pbxproj."
test -f "$IOS/Runner/Info.plist" ||
  fail "Missing app/ios/Runner/Info.plist."
test -f "$IOS/Runner/AppDelegate.swift" ||
  fail "Missing app/ios/Runner/AppDelegate.swift."
test -f "$IOS/PacketTunnel/PacketTunnelProvider.swift" ||
  fail "Missing app/ios/PacketTunnel/PacketTunnelProvider.swift."

PROJECT="$IOS/Runner.xcodeproj/project.pbxproj"

grep -F "com.dayanvpn.client" "$PROJECT" >/dev/null ||
  fail "Runner bundle identifier com.dayanvpn.client was not found in the Xcode project."

grep -E "PacketTunnel|packet-tunnel-provider|NSExtensionPointIdentifier" \
  "$PROJECT" >/dev/null ||
  fail "Packet Tunnel target or Network Extension configuration was not found."

APP_ENTITLEMENTS="$(find "$IOS" -type f -name '*.entitlements' -print)"
test -n "$APP_ENTITLEMENTS" ||
  fail "No .entitlements files found for Runner or Packet Tunnel."

for entitlement in com.apple.developer.networking.networkextension \
  com.apple.security.application-groups; do
  if ! grep -R -F -q "$entitlement" $APP_ENTITLEMENTS; then
    fail "Required entitlement $entitlement was not found."
  fi
done

if ! grep -R -F -q "group.com.dayanvpn.client" $APP_ENTITLEMENTS; then
  fail "Required App Group group.com.dayanvpn.client was not found."
fi

if ! grep -R -F -q "com.dayanvpn.client.PacketTunnel" $APP_ENTITLEMENTS \
  && ! grep -R -F -q "com.dayanvpn.client.PacketTunnel" "$PROJECT"; then
  fail "Packet Tunnel bundle identifier com.dayanvpn.client.PacketTunnel was not found."
fi

echo "iOS source structure and identifiers passed validation."
