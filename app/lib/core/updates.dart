import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app_info.dart';
import '../app_settings.dart';
import '../platform.dart';
import 'android_core.dart';
import 'mobile_updates.dart';
import 'announcements.dart';
import 'core_api.dart';
import 'core_controller.dart';
import 'models.dart';
import 'update_security.dart';

/// The release's APKs, one per processor type (scripts/build-android.ps1,
/// .github/workflows/build.yml); others get the universal one.
const _apkAbis = {'arm64-v8a', 'armeabi-v7a', 'x86_64'};

/// Where the Download button goes: the release's file for this copy of the
/// app, which the browser downloads at once (no page to choose from): on a
/// phone the APK for its processor; on Windows the installer for an
/// installed copy (its uninstaller is beside it) and the zip for a portable
/// one; on macOS the disk image; on Linux the archive for the processor.
Future<String> downloadUrl(
  Release release, {
  String? os,
  String? abi,
  bool? installed,
  String? platformVersion,
  String publicKey = updatePublicKey,
  String? iosDestination,
}) async {
  final system = os ?? Platform.operatingSystem;
  if (system == 'ios' && !release.hasRichMetadata) {
    // Legacy iOS records have no archive to resolve. As with signed
    // store-only records, only the destination compiled into this build is
    // authoritative; never open the manifest's release page by mistake.
    final destination = iosDestination ??
        iosUpdateDestination(channel: release.channel);
    if (!validHttpsUpdateUrl(destination)) {
      throw const UpdateMetadataException(
        'No configured App Store or TestFlight destination',
      );
    }
    return destination;
  }
  if (release.hasRichMetadata) {
    await verifyReleaseMetadata(release, publicKey: publicKey);
    if (release.platform.isNotEmpty && release.platform != system) {
      throw const FormatException('Update release is for another system');
    }
    if (system == 'ios') {
      final destination = iosDestination ??
          iosUpdateDestination(channel: release.channel);
      if (!validHttpsUpdateUrl(destination)) {
        throw const UpdateMetadataException(
          'No configured App Store or TestFlight destination',
        );
      }
      return destination;
    }
    if (release.downloads.isEmpty) {
      throw const FormatException('No download for this system');
    }
    final cpu = system == 'android'
        ? (abi ?? await AndroidCore.abi().catchError((Object _) => ''))
        : (platformVersion ?? Platform.version);
    ReleaseDownload? asset;
    if (system == 'android') {
      asset = androidArtifact(release, cpu);
    } else {
      final setup = installed ??
          File(
            '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}unins000.exe',
          ).existsSync();
      final key = switch (system) {
        'windows' => setup ? 'installer-x64' : 'archive-x64',
        'macos' => 'installer',
        _ => archiveKey(system, cpu),
      };
      asset = ownDownload(release.downloads, system, cpu);
      if (system == 'windows' || system == 'macos') {
        asset = release.downloads[key];
      }
      if (asset == null &&
          release.downloads.length == 1 &&
          (release.platform.isEmpty || release.platform == system)) {
        asset = release.downloads.values.first;
      }
    }
    if (asset == null) {
      throw const FormatException('No download for this system');
    }
    if (system == 'android') {
      if (!validSha256(asset.sha256) || !validHttpsUpdateUrl(asset.url)) {
        throw const UpdateMetadataException(
          'Android update downloads must use a verified HTTPS artifact',
        );
      }
    } else if (!validUpdateUrl(release.checksumsUrl) ||
        !validUpdateUrl(release.signatureUrl)) {
      // A browser download cannot check the artifact hash itself. Desktop
      // rich releases therefore always retain the core's signed checksum
      // path, even when the manifest also carries an artifact digest.
      throw const FormatException('No authenticated download for this system');
    }
    // A signed artifact is immutable: never rewrite it to a latest alias.
    return asset.url;
  }
  if (release.downloads.isNotEmpty) {
    final String key;
    switch (system) {
      case 'android':
        final cpu = abi ?? await AndroidCore.abi().catchError((Object _) => '');
        key = release.downloads.containsKey(cpu) ? cpu : 'universal';
      case 'windows':
        final dir = File(Platform.resolvedExecutable).parent.path;
        final setup =
            installed ??
            File('$dir${Platform.pathSeparator}unins000.exe').existsSync();
        key = setup ? 'installer-x64' : 'archive-x64';
      case 'macos':
        key = 'installer';
      default:
        key = archiveKey(system, platformVersion ?? Platform.version);
    }
    final asset = release.downloads[key];
    if (asset == null &&
        linuxPackagings.any((kind) => key.startsWith('$kind-')) &&
        release.url.isNotEmpty) {
      // A release without this copy's packaging: its page.
      return release.url;
    }
    if (asset == null) {
      throw const FormatException('No download for this system');
    }
    return latestLink(asset.url);
  }
  if (!release.url.contains('/releases/tag/')) return release.url;
  final String name;
  if (system == 'android') {
    final abi = await AndroidCore.abi().catchError((Object _) => '');
    name = apkName(abi);
  } else if (system == 'windows') {
    final dir = File(Platform.resolvedExecutable).parent.path;
    final installed = File('$dir${Platform.pathSeparator}unins000.exe');
    name = windowsName(installed: installed.existsSync());
  } else if (system == 'macos') {
    name = 'macOS.dmg';
  } else if (system == 'linux') {
    name = linuxName(Platform.version);
  } else {
    return release.url;
  }
  return latestLink(releaseFileUrl(release.url, name));
}

/// A GitHub release file's link that keeps working: the newest release's
/// file of the same name (releases/latest/download), with the version taken
/// out of the name (each release carries its files under fixed names too),
/// so a link a user passes on never fetches an old version. Other links
/// stay as they are.
String latestLink(String url) {
  final match = RegExp(
    r'^(https://github\.com/[^/]+/[^/]+/releases)/download/[^/]+/([^/?#]+)$',
  ).firstMatch(url);
  if (match == null) return url;
  final file = match[2]!.replaceFirst(
    RegExp(r'^DayanVPN-\d+\.\d+\.\d+-'),
    'DayanVPN-',
  );
  return '${match[1]}/latest/download/$file';
}

/// The APK's name part for processor [abi].
String apkName(String abi) =>
    'Android-${_apkAbis.contains(abi) ? abi : 'universal'}.apk';

/// The Windows file's name part: the installer, or the portable zip.
String windowsName({required bool installed}) =>
    installed ? 'Windows-Setup-x64.exe' : 'Windows-x64.zip';

/// The file `DayanVPN-[name]` in the release whose page is [releaseUrl]
/// (".../releases/tag/v1.2.3"). Releases after 1.0.22 carry their files
/// under these fixed names only.
String releaseFileUrl(String releaseUrl, String name) =>
    '${releaseUrl.replaceFirst('/releases/tag/', '/releases/download/')}'
    '/DayanVPN-$name';

/// The APK for processor [abi] in the release whose page is [releaseUrl].
String apkUrl(String releaseUrl, String abi) =>
    releaseFileUrl(releaseUrl, apkName(abi));

/// The local proxy for GitHub requests, on networks that block GitHub: the
/// VPN's own while it runs without a proxy login; null otherwise.
String? updateProxy(CoreStatus? status) {
  final proxy = status?.proxy;
  if (status?.state.phase != Phase.running || proxy == null) return null;
  if (proxy.loginRequired) return null;
  return CoreLocator.listenUri(proxy.listen).authority;
}

/// Looks for a newer release on GitHub daily: the app looks a minute
/// after it starts, and then every hour, whether a day has passed since
/// the last look that worked. What it finds is kept in the settings, so the
/// home page shows it after a restart too; the computer also shows a
/// notification while the window is in the tray. The About page looks at
/// once, whenever asked. Android's daily check uses stable, while
/// About asks for latest without delaying its next daily check.
///
/// The desktop apps (Windows, Linux, macOS) install it themselves (their
/// core: core/internal/update): Update downloads it through the VPN while it
/// runs, and the app closes and opens again as the new version. With
/// automatic updates (on unless turned off), a version found downloads in
/// the background and installs the next time the app starts. When the core
/// cannot install it, and on Android, whose core does not update, the notice
/// opens the download.
abstract final class Updates {
  /// How long a successful look holds.
  static const every = Duration(days: 1);

  /// The newer release, once one was found.
  static final available = ValueNotifier<Release?>(null);
  static final announcements = ValueNotifier<AnnouncementStore?>(null);

  /// The app installs a downloaded version at its start (automatic
  /// updates) and quits in a moment, so it does not connect first.
  static final installingAtStart = ValueNotifier<bool>(false);

  /// Why the app's last request to install failed, when the core could not
  /// say it in its status.
  static final failure = ValueNotifier<String?>(null);

  /// The notice of what the last update did was closed.
  static final resultSeen = ValueNotifier<bool>(false);

  /// Quits the app (the desktop's Quit), once an install has started.
  static Future<void> Function()? quitApp;

  /// Whether the window is in the tray: the new version starts there too.
  static bool Function() windowHidden = () => false;

  static Timer? _first;
  static Timer? _timer;
  static CoreController? _core;
  static AppSettings? _settings;

  /// The app's arguments that its next start keeps (core/internal/update
  /// AppArgs, and a copy's own --data-dir).
  static List<String> _startArgs = const [];

  /// The version the user asked to install: it installs once downloaded.
  static String? _wanted;

  /// The version the user asked for with Update in this run. Only its
  /// download shows, with its progress or why it failed: one that
  /// automatic updates start downloads unseen, as a browser's does, however
  /// long a slow network makes it take, and tries again later when it
  /// fails ([retryAfter]); the notice says so once it is ready.
  static String? _userAsked;

  /// Whether the user asked for [version] with Update in this run.
  static bool userAsked(String version) => _userAsked == version;

  /// How long a failed automatic download waits before it is tried again
  /// (it goes on where it stopped).
  @visibleForTesting
  static Duration retryAfter = const Duration(hours: 1);

  /// Whether the first status since the start was looked at.
  static bool _started = false;

  /// When automatic updates last asked to download each version in this
  /// run, so a failed one waits [retryAfter] before it is asked again.
  static final _downloadsAsked = <String, DateTime>{};

  /// The desktop core accepts only a newer semantic version; mobile
  /// installers can additionally use the numeric build.
  static bool _isNewerCached(Release release) =>
      Platform.isAndroid || Platform.isIOS
      ? isNewerRelease(release, appVersion, currentBuild: appBuild)
      : newerVersion(release.version, appVersion);

  static bool _cachedReleaseUsable(Release release) {
    final system = Platform.operatingSystem;
    if (!validUpdateVersion(release.version) ||
        !validUpdateUrl(release.url)) {
      return false;
    }
    if (release.platform.isNotEmpty && release.platform != system) {
      return false;
    }
    if (release.channel != updateChannel ||
        (release.minimumSupportedVersion.isNotEmpty &&
            newerVersion(release.minimumSupportedVersion, appVersion))) {
      return false;
    }
    if (Platform.isAndroid &&
        release.hasRichMetadata &&
        (!release.isSigned ||
            release.build <= 0 ||
            !validSha256(release.signingCertificateSha256))) {
      return false;
    }
    if (Platform.isIOS &&
        !validHttpsUpdateUrl(iosUpdateDestination(channel: release.channel))) {
      return false;
    }
    return true;
  }

  /// Starts looking. [args] are the app's own (`--autostart`, `--hidden`,
  /// `--data-dir=`), which a new version installed at the start keeps; an
  /// install from the Update button keeps `--data-dir=`.
  static void start(
    CoreController core,
    AppSettings settings, {
    List<String> args = const [],
    @visibleForTesting bool allowUnconfigured = false,
  }) {
    final configured =
        githubRepo.isNotEmpty ||
        updateServer.isNotEmpty ||
        updateManifestUrl.isNotEmpty ||
        updateManifestMirror.isNotEmpty ||
        (Platform.isIOS && iosUpdateDestination().isNotEmpty);
    // Tests can exercise the controller with a synthetic release even when
    // this fork has no update endpoint. Production callers leave this false.
    if ((!allowUnconfigured && !configured) || _timer != null) return;
    _core = core;
    _settings = settings;
    announcements.value = AnnouncementStore(settings, version: appVersion);
    _startArgs = [
      for (final a in args)
        if (a == '--autostart' ||
            a == '--hidden' ||
            a == '--show' ||
            a.startsWith('--data-dir='))
          a,
    ];
    // A version found earlier, unless this app is already that one. Rich
    // cached metadata is not trusted until its signature and field binding
    // have been checked; legacy cached records keep the immediate path.
    if (settings.updateVersion.isNotEmpty) {
      final cached = settings.updateDetails.isEmpty
          ? Release(settings.updateVersion, settings.updateUrl)
          : releaseFromJson(settings.updateDetails);
      if (cached != null &&
          _cachedReleaseUsable(cached) &&
          _isNewerCached(cached) &&
          (!Platform.isIOS ||
              validHttpsUpdateUrl(
                iosUpdateDestination(channel: cached.channel),
              ))) {
        if (cached.hasRichMetadata) {
          unawaited(_verifyCached(cached, settings));
        } else {
          available.value = cached;
        }
      }
    }
    core.addListener(_onStatus);
    _first = Timer(const Duration(minutes: 1), _due);
    _timer = Timer.periodic(const Duration(hours: 1), (_) => _due());
  }

  static Future<void> _verifyCached(
    Release release,
    AppSettings settings,
  ) async {
    try {
      await verifyReleaseMetadata(release, publicKey: updatePublicKey);
      if (_cachedReleaseUsable(release) &&
          _settings == settings &&
          _isNewerCached(release)) {
        available.value = release;
      }
    } on Exception {
      // The next successful manifest check replaces or clears this offer.
    }
  }

  /// Forgets everything, for the next test.
  @visibleForTesting
  static void reset() {
    _first?.cancel();
    _timer?.cancel();
    _core?.removeListener(_onStatus);
    _first = _timer = _core = _settings = _wanted = _userAsked = null;
    retryAfter = const Duration(hours: 1);
    _started = false;
    _startArgs = const [];
    _downloadsAsked.clear();
    available.value = null;
    announcements.value?.dispose();
    announcements.value = null;
    installingAtStart.value = false;
    failure.value = null;
    resultSeen.value = false;
    quitApp = null;
    windowHidden = () => false;
  }

  /// Follows the core's update: a version downloaded before installs at
  /// the start (automatic updates), the one the user asked for once it is
  /// downloaded, and a version found downloads by itself.
  static void _onStatus() {
    if (Platform.isAndroid || Platform.isIOS) return;
    final core = _core, settings = _settings;
    final update = core?.status?.update;
    if (core == null || settings == null || update == null) return;
    if (!_started) {
      _started = true;
      // Not right after an update that failed (the old version started
      // again): the next start tries again, so a lasting failure is no loop.
      final justFailed = update.last != null && !update.last!.ok;
      // A version downloaded before is not installed when a newer one has
      // been found since (the user skipped 1.0.18, and 1.0.19 is out): it
      // would only be replaced at once by a second update. The newer one
      // downloads instead, below, and installs at the next start.
      final superseded = newerVersion(settings.updateVersion, update.version);
      if (update.ready &&
          !justFailed &&
          !superseded &&
          newerVersion(update.version, appVersion)) {
        installingAtStart.value = true;
        unawaited(
          _install(update.version, _startArgs).then((ok) {
            if (!ok) installingAtStart.value = false;
          }),
        );
        return;
      }
    }
    final wanted = _wanted;
    if (wanted != null && update.version == wanted) {
      if (update.ready) {
        _wanted = null;
        unawaited(_installReady(update));
        return;
      }
      if (update.failed) _wanted = null;
    }
    unawaited(_downloadInBackground());
  }

  /// With automatic updates, downloads the version found (once per run).
  static Future<void> _downloadInBackground() async {
    final core = _core, settings = _settings;
    final release = available.value;
    final update = core?.status?.update;
    if (core == null || settings == null || release == null || update == null) {
      return;
    }
    // Mobile updates are user-initiated: Android uses its verified installer
    // and iOS opens the App Store/TestFlight. Neither uses the desktop core's
    // archive downloader.
    if (Platform.isAndroid ||
        Platform.isIOS ||
        release.platform == 'android' ||
        release.platform == 'ios') {
      return;
    }
    if (!newerVersion(release.version, appVersion)) {
      return;
    }
    if (update.downloading || update.installing) return;
    if (update.ready && update.version == release.version) return;
    final now = DateTime.now();
    final asked = _downloadsAsked[release.version];
    if (asked != null && now.difference(asked) < retryAfter) return;
    _downloadsAsked[release.version] = now;
    if (release.hasRichMetadata) {
      try {
        await verifyReleaseMetadata(release, publicKey: updatePublicKey);
      } on Exception {
        return;
      }
      // A slower signature check must not download an offer that has since
      // been replaced or a controller/settings pair that has been reset.
      if (!identical(available.value, release) ||
          _core != core ||
          _settings != settings) {
        return;
      }
    }
    final Map<String, Object?>? source;
    try {
      source = release.installSource();
    } on FormatException {
      // Nothing to download for this system: the notice still offers it.
      return;
    }
    unawaited(
      core.downloadUpdate(release.version, source: source).catchError((
        Object _,
      ) {
        // The core's status says why.
      }),
    );
  }

  /// The Update button: downloads [release] when needed, then installs it;
  /// the app closes and opens again as the new version.
  static Future<void> update(Release release) async {
    failure.value = null;
    final system = release.platform.isNotEmpty
        ? release.platform
        : Platform.operatingSystem;
    if (system == 'android' || system == 'ios') {
      try {
        if (system == 'android' && !release.hasRichMetadata) {
          // Legacy manifests have no artifact hash in the release record;
          // retain the existing browser download rather than installing an
          // unauthenticated APK.
          final url = await downloadUrl(release);
          if (!await openUrl(url)) {
            throw const FormatException('The download could not open');
          }
        } else {
          await updateMobile(release);
        }
      } on Exception catch (e) {
        failure.value = '$e';
      }
      return;
    }

    final core = _core;
    if (core == null) return;
    final current = core.status?.update;
    if (current != null &&
        current.ready &&
        current.version == release.version) {
      await _installReady(current);
      return;
    }
    if (release.hasRichMetadata) {
      try {
        await verifyReleaseMetadata(release, publicKey: updatePublicKey);
      } on Exception catch (e) {
        failure.value = '$e';
        return;
      }
    }
    _wanted = _userAsked = release.version;
    try {
      await core.downloadUpdate(
        release.version,
        source: release.installSource(),
      );
    } on Exception catch (e) {
      _wanted = null;
      failure.value = '$e';
    }
  }

  /// Installs the downloaded [update] by the core, the app closing and
  /// opening again.
  static Future<bool> _installReady(UpdateState update) =>
      _install(update.version, _restartArgs());

  /// The arguments of the next start after an install now: in the tray if
  /// the window is there, and with this copy's own data folder.
  static List<String> _restartArgs() => [
    if (windowHidden()) '--hidden',
    for (final a in _startArgs)
      if (a.startsWith('--data-dir=')) a,
  ];

  /// Asks the core to install [version], then quits the app; false when the
  /// core refused (the reason in [failure] or the core's status).
  static Future<bool> _install(String version, List<String> args) async {
    final core = _core;
    if (core == null) return false;
    try {
      await core.installUpdate(version, pid, args);
    } on Exception catch (e) {
      failure.value = '$e';
      return false;
    }
    await quitApp?.call();
    return true;
  }

  static Future<void> _due() async {
    final settings = _settings;
    if (settings != null &&
        !checkDue(
          settings.updateCheckedAt,
          settings.updateCheckedBy,
          DateTime.now(),
        )) {
      return;
    }
    try {
      found(
        await checkForUpdate(
          proxy: updateProxy(_core?.status),
          onAnnouncements: receiveAnnouncements,
        ),
      );
    } on Exception {
      // No network, or GitHub not reachable: the next hour tries again.
    }
  }

  /// Whether the daily look is due: a day after the last one, or at once
  /// when another version (the one this update replaced) made it.
  @visibleForTesting
  static bool checkDue(
    DateTime? last,
    String by,
    DateTime now, {
    String version = appVersion,
  }) => last == null || by != version || now.difference(last) >= every;

  /// The result of a look that worked, here or on the About page: a newer
  /// [release], or null when this version is the newest.
  static void found(
    Release? release, {
    UpdateCheck check = UpdateCheck.automatic,
    String? os,
  }) {
    final android = (os ?? Platform.operatingSystem) == 'android';
    final previous = available.value;
    // The next scheduled check can recommend an older release than one
    // already found manually. Keep the newer download across restarts.
    final retainPrevious = android &&
        check == UpdateCheck.automatic &&
        previous != null &&
        isNewerRelease(previous, appVersion, currentBuild: appBuild) &&
        (release == null ||
            isNewerRelease(
              previous,
              release.version,
              currentBuild: release.build,
            ));
    if (retainPrevious) {
      final cached = previous!;
      if (release == null) {
        release = cached;
      } else if (release.mandatory &&
          isNewerRelease(release, appVersion, currentBuild: appBuild)) {
        if (!release.hasRichMetadata) {
          if (cached.hasRichMetadata) {
            // Do not combine an unsigned required stable record with a signed
            // latest record; the manifest selector rejects that combination too.
            throw const UpdateMetadataException(
              'Cannot combine a legacy required stable update with a rich cached latest release',
            );
          }
          if (!cached.mandatory) {
            // Preserve the existing legacy behavior: a required stable update
            // also makes the newer manual offer required.
            release =
                releaseFromJson({...cached.toJson(), 'mandatory': true}) ?? cached;
          } else {
            release = cached;
          }
        }
        // A rich required stable record stays exactly as signed; a newer
        // cached latest must not hide its mandatory flag.
      } else {
        // A newer cached release supersedes an older non-mandatory offer.
        // Keep signed metadata unchanged rather than invalidating its signature.
        release = cached;
      }
    }
    available.value = release;
    _settings?.update(
      updateCheckedAt: android && check == UpdateCheck.manual
          ? null
          : DateTime.now(),
      updateCheckedBy: android && check == UpdateCheck.manual
          ? null
          : appVersion,
      updateVersion: available.value?.version ?? '',
      updateUrl: available.value?.url ?? '',
      updateDetails: available.value?.toJson() ?? const {},
    );
    unawaited(_downloadInBackground());
  }

  static void receiveAnnouncements(List<Announcement> items) =>
      announcements.value?.receive(items);
}
