# iOS native implementation

This directory is intentionally a README-only marker. The native iOS
implementation has not been supplied yet; there is no Runner target, Packet
Tunnel extension, or working iOS VPN here.

When the separately supplied iOS ZIP is available, copy its `app/ios/`
contents into this directory. Keep `app/android/` unchanged. The integration
requirements and build/signing contract are in [`../IOS_INTEGRATION.md`](../IOS_INTEGRATION.md).

The iOS build workflow is expected to fail until the real iOS project,
Network Extension source, entitlements, and Go/TUN packet bridge are present.
