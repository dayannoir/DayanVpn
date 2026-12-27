# iOS Integration Contract

This document describes the native iOS integration implemented in this
repository. It describes existing Go APIs and Apple integration points; a
physical iPhone test is still required before claiming that VPN traffic works.

## Repository state

The repository includes a native `app/ios/` project in addition to the
Android implementation:

- Android application ID and namespace: `com.dayanvpn.client`
- Android core channel: `app/android`
- Android Go binding: `core/mobile` compiled as `core.aar`
- Android TUN implementation:
  - `app/android/app/src/main/kotlin/com/dayanvpn/client/CoreService.kt`
  - `app/android/app/src/main/kotlin/com/dayanvpn/client/Tun2Socks.kt`
  - `app/android/hev-socks5-tunnel`

The native iOS implementation is in `app/ios/` and must not replace or delete
the Android project.

## Bundle identifiers

Use these baseline identifiers unless Apple provisioning has already been
assigned with different Team-registered names:

| Target | Required bundle identifier |
|---|---|
| Runner / main app | `com.dayanvpn.client` |
| Packet Tunnel extension | `com.dayanvpn.client.PacketTunnel` |

The extension's `NSExtensionPointIdentifier` must be
`com.apple.networkextension.packet-tunnel`.

## App Group

Use `group.com.dayanvpn.client` in both targets.

Both targets must use the App Group to share the Go core data directory and
configuration, or the implementation must establish an equivalent documented
shared-container contract. The App Group must be enabled in Apple
provisioning and in both entitlements files.

## Entitlements

The Runner and Packet Tunnel targets require:

**Runner**

```xml
<key>com.apple.developer.networking.networkextension</key>
<array>
  <string>packet-tunnel-provider</string>
</array>
<key>com.apple.security.application-groups</key>
<array>
  <string>group.com.dayanvpn.client</string>
</array>
```

**Packet Tunnel extension**

The extension must include the same
`com.apple.developer.networking.networkextension` entitlement with
`packet-tunnel-provider`, plus
`com.apple.security.application-groups` containing
`group.com.dayanvpn.client`.

The provisioning profiles must have the Personal VPN/Packet Tunnel capability
enabled. The Apple Developer account owner must approve or register the
capabilities and required identifiers.

## Flutter MethodChannel

The iOS Runner must register `MethodChannel("app/ios")` in
`GeneratedPluginRegistrant`/`AppDelegate.swift` and implement these methods:

| Method | Arguments | Result | Purpose |
|---|---|---|---|
| `dataDir` | none | `String` | Shared App Group container path |
| `isRunning` | none | `bool` | Whether the Go daemon is running |
| `startCore` | `on: bool` | `String?` | Start the Go daemon; non-null is an error |
| `dashboardAddress` | none | `String` | Loopback dashboard listen address |
| `setOn` | `on: bool` | `null` | Enable or disable the core |
| `setTimeZone` | `name: String`, `offsetSeconds: int` | `null` | Set core timezone state |
| `networkChanged` | `connected: bool` | `null` | Report network reachability changes |
| `tunConfig` | `mtu: int` | `String?` | Existing Go TUN SOCKS5 configuration path |
| `stopTun` | none | `null` | Close the existing Go TUN listener |
| `openUrl` | `url: String` | `bool` | Open an external URL or app scheme |

`setOn(true)` must ask the user for VPN permission before starting the
Packet Tunnel provider. If permission is denied, return
`PlatformException(code: "vpn_denied", ...)`.

Native calls to Flutter must use `openHome` on the same channel if the iOS app
must expose a home-opening action.

The Flutter adapter is `app/lib/core/ios_core.dart`. It must not report success
before native `isRunning`, the dashboard API, and real packet status are
working.

## Native-to-Go interface

The Go entry point is `core/mobile/mobile.go`, bound with gomobile.

The existing exported API is:

- `Start(dataDir: String, on: Bool) -> Error`
- `Stop()`
- `SetOn(on: Bool)`
- `Connect()`
- `Restart()`
- `IsOn() -> Bool`
- `ConnectPending() -> Bool`
- `Running() -> Bool`
- `NetworkChanged(connected: Bool)`
- `LastError() -> String`
- `DashboardAddress() -> String`
- `SetTimeZone(name: String, offsetSeconds: Int)`
- `SetWarpEngine(path: String)`
- `TunMTU() -> Int`
- `TunConfig(mtu: Int) -> (String, Error)`
- `StopTun()`
- `ExitCountry() -> String`
- `ProxyAddress() -> String`
- `Speed() -> Int64`

The exact generated Swift names are determined by gomobile. Android currently
binds this package by `gomobile bind -target=android -o core.aar ./mobile`.

For iOS, the verified build command is expected to be:

```sh
gomobile bind \
  -target=ios \
  -trimpath \
  -ldflags "-s -w" \
  -o build/Mobile.xcframework \
  ./mobile
```

For simulator coverage, use the appropriate `-target=ios,iossimulator`
combination if the selected gomobile version supports it.

## TUN packet input/output interface

The Android implementation is not reusable because it uses a Java
`ParcelFileDescriptor` and JNI. iOS implements:

1. Start `NETunnelProviderManager`/`NEPacketTunnelProvider`.
2. Request IPv4/IPv6 settings and routing rules from the native provider.
3. Read packets from `NEPacketTunnelFlow.readPackets(completionHandler:)`.
4. Write outbound packets with `NEPacketTunnelFlow.writePackets(_:…)`.
5. Exchange those packets with the Go gVisor userspace stack and existing
   SOCKS5/TUN proxy API.
6. Stop and release the flow together with `mobile.Mobile.Stop()`.

The existing Go `TunConfig` remains available for compatibility, but iOS uses
`core/mobile/packet_ios.go` instead. It opens the existing Go TUN listener,
uses the existing SOCKS5 TCP and UDP dialers, and injects/extracts IP packets
through a gVisor userspace stack. The Swift extension hex-encodes packets
between `NEPacketTunnelFlow` and gomobile, while gomobile exports
`PacketStart`, `PacketWriteHex`, `PacketReadHex`, `PacketStop`, and status APIs.

## Required frameworks and dependencies

Required iOS frameworks:

- `NetworkExtension.framework`
- `Foundation.framework`
- `Security.framework`
- `SystemConfiguration.framework`
- `Network.framework` (if the native implementation uses modern Network APIs)

Flutter iOS dependencies from `app/pubspec.yaml` include `webview_flutter` and
`file_selector`. `webview_windows` is desktop-only and must not be assumed to
add an iOS Network Extension dependency.

The native package must include the gomobile-generated `Mobile.xcframework`.
Any iOS build of the existing hev-socks5-tunnel C sources requires an
arm64 static library/XCFramework, Apple build flags, and a replacement for the
Android JNI entry point. The repository currently contains only Android JNI
binding and a hev-task-system Apple XCFramework build script; it does not
contain verified iOS packet-tunnel source.

## Signing and provisioning

The incoming iOS ZIP must include:

- `app/ios/Runner.xcworkspace`
- `app/ios/Runner.xcodeproj`
- a Runner target
- a Packet Tunnel extension target
- entitlements files for both targets
- the extension in Runner as an embedded appex

A Device/Ad Hoc build requires:

- Apple Developer Program enrollment
- an Apple Developer Team ID
- a distribution or development certificate
- a provisioning profile for `com.dayanvpn.client`
- a provisioning profile for `com.dayanvpn.client.PacketTunnel`
- Packet Tunnel Network Extension capability enabled
- App Group `group.com.dayanvpn.client` enabled

Unsigned builds (`flutter build ios --release --no-codesign`) are for source
and dependency validation only. They cannot be installed on a physical iPhone.

Signed builds must keep `.p12`, provisioning profiles, passwords, and private
keys out of source and out of workflow logs.

## Integration procedure

From the repository root:

```sh
unzip <future-ios.zip> -d /tmp/dayanvpn-ios
cp -R /tmp/dayanvpn-ios/app/ios app/
```

Do not extract over or delete `app/android`. After copying:

```sh
cd app
flutter pub get
flutter build ios --release --no-codesign
```

Then open `app/ios/Runner.xcworkspace` in Xcode and verify signing, targets,
entitlements, and embedded extension before any physical-device test.
