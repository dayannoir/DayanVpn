# DayanVPN — iOS Product Design & Brand Identity — PHASE 1 AUDIT

**Branch:** `arena/de6c8858-dayanvpn`
**Audit date:** 2026-12-28
**Scope:** Read-only inspection of the full repository before any implementation.

> **Environment note:** Audit performed on a Linux sandbox with no Go toolchain,
> no Flutter/Dart, no Xcode/macOS, and no iOS device. All conclusions are from
> source inspection. The iOS build workflow has **never executed** (zero runs),
> so no iOS build/test evidence exists. Claims of "working" are explicitly
> separated from "source-present-but-unverified."

---

## 1. Current Flutter application architecture

- **Entry:** `app/lib/main.dart` — platform-dispatched. Android → `runAndroid()`
  (in-process Go core via foreground service). iOS → `runIOS()` (native Runner +
  Network Extension). Desktop → child-process core.
- **Shell:** `app/lib/ui/app.dart` — `VpnApp` + `Shell` with a `NavigationRail`
  (overview, servers, accounts, settings, logs, about). Shared theme builder
  `_theme()`.
- **Pages:** `overview_page.dart` (3317 lines, the main connection screen,
  shared phone/desktop look), `servers_page.dart` (948), `settings_page.dart`,
  `welcome_page.dart` (onboarding, 167), `about_page.dart`, `mobile_shell.dart`,
  plus dialogs and helpers in `widgets.dart`.
- **Core bridge:** `app/lib/core/` — `core_controller.dart`, `core_api.dart`,
  `models.dart`, `mobile_vpn_platform.dart` (factory: Android/iOS platform),
  `ios_core.dart` (MethodChannel `app/ios` + EventChannel `app/ios/status`),
  `android_core.dart`.
- **i18n:** `app/lib/l10n/` — 18 locales (.arb + generated `_*.dart`). English
  `appTitle` is already "DayanVPN".
- **Assets:** `app/assets/` — `logo.png` (504 KB tile), `flags/`, `tray/`,
  `brand/cloudflare.svg`, `fonts/Inter` + `fonts/Vazirmatn` (both OFL-licensed).

## 2. Existing design system

- **Theme:** `app.dart::_theme()` uses `ColorScheme.fromSeed(seedColor:
  0xFF176BFF)` (a blue). Dark scaffold `0xFF080F20` (deep navy), card `0xFF111D35`.
- **Status colors** (`widgets.dart`): good `0xFF22A06B`, busy `0xFFE2A400`,
  bad `0xFFE5484D`, idle `0xFF8B8D98`. Download `0xFF00A3A8` (teal), upload
  `0xFF9CAF00` (olive). WARP orange `0xFFF38020`.
- **Typography:** Inter (Latin) + Vazirmatn (Persian/Arabic), weights 400–700.
- **Geometry:** 16 px card radius, 14 px traffic panel radius.
- **Icons:** Material icons only (`Icons.*`); logo is a PNG tile. **No custom
  vector icon set exists.** No SVG icon assets besides the Cloudflare cloud.
- **Assessment:** The base is a coherent dark-navy + blue theme, close to the
  requested direction, but it is Material-default-driven (seed-color), lacks a
  defined brand palette (electric blue/cyan, purple/teal accents), has no
  custom icon language, and the connection visualization is a small inline
  sparkline rather than a prominent animated control.

## 3. Android implementation & working connection flow (reference, must not break)

- `app/android/app/src/main/kotlin/com/dayanvpn/client/CoreService.kt` —
  `VpnService` foreground service; calls the Go core via the **gomobile Java
  binding** `mobile.Mobile.*` (e.g. `mobile.Mobile.running()`, `.setOn(true)`,
  `.tunConfig(mtu)`, `.connect()`, `.stopTun()`).
- **Go core:** `core/mobile/` built into `libs/core.aar` by `gomobile bind
  -target=android`. The package exports capitalized Go functions with **no
  `//export` directives** — gomobile auto-exports them; Android's build is
  **verified successful** (CI run `52303239135`).
- **VPN path:** hev-socks5-tunnel on the TUN device → core SOCKS5 → Mozilla.
  JNI/native tunnel files, package name `com.dayanvpn.client` — **must be
  preserved exactly.**

## 4. Existing iOS Runner target

- `app/ios/Runner/` — `AppDelegate.swift` (Flutter + NetworkExtension),
  `Info.plist` (CFBundleName **DayanVPN**, `UILaunchStoryboardName:
  LaunchScreen`), `Runner.entitlements` (networkextension packet-tunnel-provider
  + App Group `group.com.dayanvpn.client`).
- `project_generator.rb` creates the Runner app target + PacketTunnel app
  extension target, sets `PRODUCT_BUNDLE_IDENTIFIER = com.dayanvpn.client`,
  deployment target iOS 15.0, links `Mobile.xcframework` when present.
- **No `Assets.xcassets` / `AppIcon.appiconset` exists** → no app icon
  configured for iOS.

## 5. Packet Tunnel Extension

- `app/ios/PacketTunnel/PacketTunnelProvider.swift` — `NEPacketTunnelProvider`.
  `startTunnel` calls `MobileStart`, `MobileConnect`, `MobilePacketStart(mtu)`,
  sets tunnel network settings (172.19.0.1/30, DNS 172.19.0.2), then
  `readPackets()`/`writePackets()` loops exchanging hex with the Go core.
- `PacketTunnel.entitlements` — packet-tunnel-provider + App Group. `Info.plist`
  — `NSExtensionPointIdentifier: com.apple.networkextension.packet-tunnel`,
  bundle id `com.dayanvpn.client.PacketTunnel` (from generator).
- **Architecture is sound in principle:** the extension owns the packet
  lifecycle. No duplicate-core risk in the extension itself.

## 6. Network Extension entitlements & App Groups

- **Correct:** both Runner and PacketTunnel have
  `com.apple.developer.networking.networkextension = [packet-tunnel-provider]`
  and `com.apple.security.application-groups = [group.com.dayanvpn.client]`.
- Bundle identifiers are correct: `com.dayanvpn.client` and
  `com.dayanvpn.client.PacketTunnel`. Validated by
  `.github/scripts/validate-ios-source.sh`.

## 7. MethodChannels / EventChannels

- **MethodChannel `app/ios`** (Runner AppDelegate): `dataDir`, `isRunning`,
  `startCore`, `dashboardAddress`, `setOn`, `setTimeZone`, `networkChanged`,
  `tunConfig`, `stopTun`, `openUrl`.
- **EventChannel `app/ios/status`**: streams `NEVPNStatusDidChange` status
  strings (`connected`/`connecting`/`reasserting`/`disconnecting`/`disconnected`/`invalid`).
- Flutter side: `app/lib/core/ios_core.dart` — `IosCore`, with
  `VpnNotAllowed` handling. No simulated success.

## 8. Go core integration & packet bridge — **CRITICAL BLOCKER**

- The iOS build (`.github/workflows/ios-build.yml`) runs
  `gomobile bind -target=ios ... ./mobile` → `Mobile.xcframework`, linked into
  both targets. **The iOS project contains no C/ObjC source** — it relies
  entirely on gomobile-generated symbols.
- **The Swift code calls `Mobile*`-prefixed C symbols**, e.g. `MobileStart`,
  `MobilePacketStart`, `MobilePacketWriteHex`, `MobilePacketReadHex`,
  `MobilePacketRunning`, `MobilePacketStop`, `MobileStop`, `MobileSetOn`,
  `MobileTunConfig`, `MobileStopTun`, `MobileNetworkChanged`,
  `MobileDashboardAddress`, `MobileSetTimeZone`, `MobileConnect`.
- **`core/mobile` exports unprefixed Go functions** (`Start`, `Stop`, `SetOn`,
  `Connect`, `PacketStart`, `PacketWriteHex`, `PacketReadHex`, `PacketRunning`,
  `PacketStop`, `TunConfig`, `StopTun`, `NetworkChanged`, `DashboardAddress`,
  `SetTimeZone`) with **zero `//export` directives**.
- **The iOS workflow has NEVER run** (`gh run list --workflow "DayanVPN iOS
  Build"` → empty). Therefore the gomobile-generated iOS symbol names have
  **never been verified** against the `Mobile*` names the Swift code expects.
- **Risk:** gomobile's iOS C-symbol naming vs. the `Mobile*` prefix is
  unverified and a likely mismatch. **The iOS build will very probably fail to
  compile** (undefined `Mobile*` symbols) until either the Go package uses
  explicit `//export MobileStart func Start(...)`-style annotations (so
  gomobile emits exactly those C names) or the Swift calls are aligned to the
  generated names. This is the **#1 blocker** for real iOS functionality and
  must be resolved and verified by an actual iOS build before any device test.
- Android works because it uses the **Java binding** (`mobile.Mobile.*`), a
  different symbol layer than the iOS C bridge — so Android's success does
  **not** prove the iOS bridge is correct.

## 9. App icons, splash, assets, platform resources

- **iOS app icon: MISSING.** No `Assets.xcassets`/`AppIcon.appiconset`. The
  generator sets `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon` but no catalog
  is provided. The build will use a default/blank icon.
- **Launch screen:** `Runner/Base.lproj/LaunchScreen.storyboard` exists but is
  a plain white `scaleToFill` view — no DayanVPN branding, no logo, no dark
  background. Needs a branded launch screen.
- **Android icons:** generated by `app/tool/app_icons.py` (a "four-ring"
  symbol on a black tile). The symbol is original (not emoji). Reusable as the
  brand mark; needs an iOS AppIcon set + a vector source.
- **Logo:** `assets/logo.png` (tile). `app_icons.py` draws the symbol itself
  (Pillow). A vector (SVG) source should be created for crisp scaling and a
  reusable icon language.

## 10. Legacy branding (visible, to update in PHASE 4)

- `app/lib/core/core_api.dart:106-107` — `appFolder: 'Arman VPN'`,
  `linuxFolder: 'arman-vpn'` (legacy data-folder names — see PHASE 4 rule: do
  NOT change legacy migration keys unless a verified reason; these are
  migration-facing, so treat cautiously).
- `app/lib/ui/about_page.dart` — fork attribution ("independent modified fork
  of Arman VPN", upstream URL). **Keep** (attribution, per PHASE 4 rule).
- Display name is already "DayanVPN" (`app_en.arb` `appTitle`, `Info.plist`
  `CFBundleName`). Bundle id already `com.dayanvpn.client`.

## 11. Risky / incomplete summary

| # | Finding | Severity | Status |
|---|---|---|---|
| 1 | **iOS C-symbol mismatch** (`Mobile*` Swift calls vs. unprefixed Go exports, no `//export`, no C bridge source) | **Critical** | Unverified; iOS build never ran |
| 2 | **iOS workflow never executed** — zero build/test evidence for iOS | **Critical** | No evidence |
| 3 | **No iOS app icon** (no Assets.xcassets/AppIcon) | High | Missing |
| 4 | **Launch screen unbranded** (plain white) | Medium | Incomplete |
| 5 | **No custom vector icon set** — Material icons only | Medium | Missing |
| 6 | **No defined brand palette** — seed-color theme, no electric-blue/cyan/purple/teal system | Medium | Incomplete |
| 7 | **Connection visualization** is a small inline sparkline, not a prominent animated control | Medium | Incomplete |
| 8 | **No iOS device/provisioning validation** — signing secrets unconfigured (5 Apple secrets) | High (release) | Expected; release blocker |
| 9 | **iOS PacketTunnelProvider hex packet path** is per-packet string encode/decode (perf + correctness risk on high throughput) | Medium | Present, unverified |
| 10 | About-screen attribution & legacy folder keys must be preserved (not rebranded away) | Info | Constraint |

## 12. Constraints carried forward

- Preserve Android: package `com.dayanvpn.client`, JNI, `Tun2Socks.kt`, native
  tunnel, Go core integration — **do not modify**.
- iOS Packet Tunnel Extension must own the packet lifecycle; avoid duplicate
  cores in Runner + extension.
- Do not claim iOS VPN works without a real build + device validation.
- Do not change legacy migration keys, upstream attribution, third-party
  licenses, or protocol strings just to remove old names.
- Work on the current feature branch; no direct `main` commits, no force-push,
  no auto-merge.
