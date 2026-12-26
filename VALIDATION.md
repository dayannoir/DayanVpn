# DayanVPN validation report

## Checks completed in the source-editing environment

- ZIP archive extracted successfully and source tree reviewed.
- All Go source files passed `gofmt`.
- Shell syntax checks passed for `install.sh`, `scripts/*.sh`, and `core/scripts/*.sh` using `bash -n`.
- XML, plist, JSON, and YAML resource/config files parsed successfully.
- Flutter package imports and Go module imports were checked for stale upstream module names.
- Platform identity references, Windows executable metadata, Android application ID, macOS bundle ID, Linux executable name, app icons, launcher resources, and update defaults were inspected.
- The final source archive was checked with ZIP CRC validation.

## Checks not run

- Flutter/Dart analysis and Flutter builds: Flutter and Dart SDKs are not installed in the editing environment.
- Go tests: the installed Go is 1.23.2, while `core/go.mod` requires Go 1.27.2 and uses a newer `tool` directive; the installed toolchain cannot parse that module.
- Windows build, installer compilation, and runtime tests: this environment is Linux and does not have PowerShell 7, Visual Studio 2022, Windows SDK, or Inno Setup.
- Android and macOS builds: platform SDKs and signing environments are not available here.

These limitations mean this is a source-level fork with static checks, not a claim that every platform has been compiled or runtime-tested.
