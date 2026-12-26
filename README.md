# DayanVPN

DayanVPN is an independently branded, modified fork of **Arman VPN**. It retains the upstream Flutter application and Go networking core, including Mozilla account sign-in and the VPN/TUN functionality.

> **Attribution and trademark notice**  
> Based on [Arman VPN](https://github.com/armanlife/arman-vpn-client), originally developed by **Arman (armanlife)**. The upstream GPL-3.0 license and copyright notices are retained. DayanVPN is not an official Mozilla, Firefox, or Cloudflare product and is not endorsed by those organizations.

## Project status

This source fork has its own application identity and visual branding. Automatic application updates and upstream-hosted relay/WARP metadata feeds are deliberately disabled until DayanVPN-controlled endpoints and signing infrastructure are configured. Do not point this build at the upstream Arman VPN update feed: its packages are not DayanVPN releases.

The VPN client, Mozilla sign-in, server selection, connection state, split tunneling, TUN service, system tray and auto-start code remain in the source. Dynamic relay-list and WARP SNI metadata need a DayanVPN manifest (`DAYANVPN_MANIFEST_URL`, optionally `DAYANVPN_MANIFEST_MIRROR`) to be restored; without it those remote metadata fallbacks are unavailable.

## Features retained from upstream

- Mozilla / Firefox Account sign-in flow
- VPN connect and disconnect, server selection, connection state and latency display
- Split tunneling and network configuration
- TUN mode and its platform services
- Error handling, logs, system tray and Windows auto-start integration
- Android foreground VPN service, quick settings tile and home-screen widget

## Repository layout

- `app/` — Flutter UI and native platform runners
- `core/` — Go networking core and TUN services
- `scripts/` — platform build and packaging scripts
- `docs/` — technical documentation
- `LICENSE` — upstream GPL-3.0 license
- `FORK_NOTICE.md` — fork attribution and modification notice

## Prerequisites

### Windows desktop build

- Windows 10/11 x64
- Flutter SDK with Windows desktop support, using the Dart SDK constraint in `app/pubspec.yaml` (`^3.13.5`)
- Go toolchain matching `core/go.mod` (`go 1.27.2`)
- Visual Studio 2022 with **Desktop development with C++** and a Windows 10/11 SDK
- PowerShell 7+
- Inno Setup 6 (installer only; `winget install JRSoftware.InnoSetup`)
- Optional WARP engine binary at `third_party/aether/windows-x64/aether.exe`

### Run the Flutter Windows shell

```powershell
cd app
flutter doctor -v
flutter pub get
flutter run -d windows
```

The full app also needs the Go core executable beside it at `core\arman-vpn-core.exe`; TUN mode additionally needs `core\arman-vpn-tun.exe`. Those core helper filenames remain internal compatibility names in this fork.

### Build the full Windows distribution

From the repository root in PowerShell 7+:

```powershell
.\scripts\build-windows.ps1
```

To choose a version:

```powershell
.\scripts\build-windows.ps1 -AppVersion 1.0.24
```

The script builds the Flutter runner, Go core and TUN service, then stages a portable distribution and an Inno Setup installer under `dist/`. The Windows GUI executable is named **`DayanVPN.exe`**. The portable app folder is `DayanVPN` and keeps the `core` directory beside the GUI executable.

### Android build

```bash
cd app
flutter pub get
flutter build apk --release
```

Android application ID: `com.dayanvpn.client`.

### macOS build

On macOS with Xcode command-line tools, Flutter, Go, and the required signing tools installed:

```bash
./scripts/build-macos.sh
```

### Linux build

The Linux GUI executable and portable folder are named `dayanvpn`:

```bash
./scripts/build-linux.sh
```

Optional packaging scripts: `scripts/build-appimage.sh` and `scripts/build-linux-packages.sh`.

### Go core tests

```bash
cd core
go test ./...
```

## Update and signing infrastructure

No public DayanVPN update manifest or release server is configured. The app manifest URLs and GitHub repository setting in `app/lib/app_info.dart` are intentionally empty. The Go updater has no default release URL. To enable updates, publish DayanVPN-specific artifacts, create and protect a fork-specific Ed25519 signing key, configure a DayanVPN manifest/release server, and verify signature validation and rollback behavior. Never reuse the upstream project's private signing key.

Builds may use `DAYANVPN_UPDATE_SERVER` for a controlled update server. The optional relay/WARP metadata manifest can be configured with `DAYANVPN_MANIFEST_URL` and `DAYANVPN_MANIFEST_MIRROR`. Build scripts read the fork-specific signing key from `DAYANVPN_SIGNING_KEY` or `DAYANVPN_SIGNING_KEY_FILE`; never copy the upstream private key into this fork.

## Legal

This project is distributed under GPL-3.0. See [`LICENSE`](LICENSE). Changes and branding in this fork do not transfer ownership of the upstream work. Preserve upstream copyright and license notices when redistributing.
