import 'dart:io';

/// A rich release could not be authenticated or its artifact did not match.
/// This is deliberately different from a network error: callers must not
/// silently fall back to an unsigned release or a different download URL.
class UpdateMetadataException implements Exception {
  const UpdateMetadataException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Android's scheduled offer and its user-requested latest stable release.
enum UpdateCheck { automatic, manual }

/// Whether "major.minor.patch" [a] is newer than [b].
bool newerVersion(String a, String b) {
  List<int> parts(String v) => [
    for (final p in v.replaceFirst(RegExp('^[vV]'), '').split('.'))
      int.tryParse(p) ?? 0,
  ];
  final x = parts(a), y = parts(b);
  for (var i = 0; i < 3; i++) {
    final xi = i < x.length ? x[i] : 0, yi = i < y.length ? y[i] : 0;
    if (xi != yi) return xi > yi;
  }
  return false;
}

/// Whether [candidate] is newer than the installed version and build.
bool isNewerRelease(
  Release candidate,
  String current, {
  int currentBuild = 0,
}) {
  if (newerVersion(candidate.version, current)) return true;
  return candidate.version == current && candidate.build > currentBuild;
}

/// Whether [version] is older than [minimum].
bool versionBelow(String version, String minimum) =>
    minimum.isNotEmpty && newerVersion(minimum, version);

/// A named file in a release. Legacy releases get their hash from the signed
/// checksum list; signed rich manifests carry it beside the exact URL.
class ReleaseDownload {
  const ReleaseDownload(this.file, this.url, {this.sha256 = ''});

  final String file;
  final String url;

  /// Lower-case SHA-256 of the bytes at [url], when supplied by the manifest.
  final String sha256;

  Map<String, Object?> toJson() => {
    'file': file,
    'url': url,
    if (sha256.isNotEmpty) 'sha256': sha256,
  };
}

/// An update offered to one platform. Empty downloads identify a legacy
/// GitHub release whose filenames are derived from its version, or an iOS
/// store-only release with [storeUrl].
class Release {
  const Release(
    this.version,
    this.url, {
    this.mandatory = false,
    this.checksumsUrl = '',
    this.signatureUrl = '',
    this.downloads = const {},
    this.mirrors,
    this.build = 0,
    this.platform = '',
    this.architecture = '',
    this.channel = 'stable',
    this.notes = const [],
    this.releaseDate,
    this.minimumSupportedVersion = '',
    this.signingCertificateSha256 = '',
    this.storeUrl = '',
    this.signedMetadata = '',
    this.metadataSignature = '',
  });

  final String version;
  final String url;
  final bool mandatory;
  final String checksumsUrl;
  final String signatureUrl;
  final Map<String, ReleaseDownload> downloads;

  /// The manifest's download_mirrors: prefixes the core puts before a
  /// GitHub URL when GitHub cannot be reached; null leaves the core's own.
  final List<String>? mirrors;

  /// Rich release metadata. Zero/empty values identify a legacy release.
  final int build;
  final String platform;
  final String architecture;
  final String channel;
  final List<String> notes;
  final DateTime? releaseDate;
  final String minimumSupportedVersion;

  /// Android's public APK signing-certificate digest, never a private key.
  final String signingCertificateSha256;

  /// The App Store or TestFlight destination for an iOS release. iOS never
  /// downloads or replaces an application bundle through this field.
  final String storeUrl;

  /// Canonical JSON signed by the release publisher and its Ed25519
  /// signature. Parsing these fields is not verification; see
  /// core/update_security.dart.
  final String signedMetadata;
  final String metadataSignature;

  bool get isSigned =>
      signedMetadata.isNotEmpty && metadataSignature.isNotEmpty;

  bool get hasRichMetadata =>
      isSigned ||
      build != 0 ||
      channel != 'stable' ||
      platform.isNotEmpty ||
      architecture.isNotEmpty ||
      notes.isNotEmpty ||
      releaseDate != null ||
      minimumSupportedVersion.isNotEmpty ||
      signingCertificateSha256.isNotEmpty ||
      storeUrl.isNotEmpty ||
      downloads.values.any((download) => download.sha256.isNotEmpty);

  /// This release with the manifest's [mirrors].
  Release withMirrors(List<String>? mirrors) => Release(
    version,
    url,
    mandatory: mandatory,
    checksumsUrl: checksumsUrl,
    signatureUrl: signatureUrl,
    downloads: downloads,
    mirrors: mirrors,
    build: build,
    platform: platform,
    architecture: architecture,
    channel: channel,
    notes: notes,
    releaseDate: releaseDate,
    minimumSupportedVersion: minimumSupportedVersion,
    signingCertificateSha256: signingCertificateSha256,
    storeUrl: storeUrl,
    signedMetadata: signedMetadata,
    metadataSignature: metadataSignature,
  );

  Map<String, Object?> toJson() => {
    'version': version,
    'release_url': url,
    'mandatory': mandatory,
    if (checksumsUrl.isNotEmpty) 'checksums_url': checksumsUrl,
    if (signatureUrl.isNotEmpty) 'signature_url': signatureUrl,
    if (downloads.isNotEmpty) ...{
      'downloads': {
        for (final e in downloads.entries) e.key: e.value.toJson(),
      },
    },
    if (hasRichMetadata) ...{
      'build': build,
      'platform': platform,
      'architecture': architecture,
      'channel': channel,
      'notes': notes,
      if (releaseDate != null)
        'release_date': releaseDate!.toUtc().toIso8601String(),
      'minimum_supported_version': minimumSupportedVersion,
      'signing_certificate_sha256': signingCertificateSha256,
      'store_url': storeUrl,
      if (signedMetadata.isNotEmpty) 'signed_metadata': signedMetadata,
      if (metadataSignature.isNotEmpty)
        'metadata_signature': metadataSignature,
    },
    'mirrors': ?mirrors,
  };

  /// The desktop updater always unpacks an archive, including installed
  /// Windows copies; the manual Download button may offer its installer.
  /// [packaging] as archiveKey's.
  Map<String, Object?>? installSource({
    String? os,
    String? platformVersion,
    String? packaging,
  }) {
    if (downloads.isEmpty) return null;
    final system = os ?? Platform.operatingSystem;
    var key = archiveKey(system, platformVersion ?? Platform.version, packaging: packaging);
    if (key.startsWith('deb-') || key.startsWith('rpm-')) {
      // The package manager's to update: the notice offers the package.
      throw const FormatException('A package manager updates this copy');
    }
    var asset = downloads[key];
    if (asset == null &&
        hasRichMetadata &&
        downloads.length == 1 &&
        (platform.isEmpty || platform == system)) {
      key = downloads.keys.first;
      asset = downloads[key];
    }
    if (asset == null) {
      throw const FormatException('No update archive for this system');
    }
    return {
      // core/internal/service/readJSON disallows unknown fields. Keep this
      // API exactly compatible with update.Source; rich signed fields are
      // verified by Flutter and are not part of the desktop core request.
      'file': asset.file,
      'url': asset.url,
      'checksums_url': checksumsUrl,
      'signature_url': signatureUrl,
      'mirrors': ?mirrors,
    };
  }
}

/// The manifest's download mirrors: HTTPS prefixes ending with a slash;
/// others are left out. Null without a list, so the core uses its own.
List<String>? downloadMirrors(Object? value) {
  if (value is! List) return null;
  return List.unmodifiable([
    for (final m in value)
      if (m is String &&
          validUpdateUrl(m) &&
          m.startsWith('https://') &&
          m.endsWith('/') &&
          !m.contains('?'))
        m,
  ]);
}

/// The manifest's download key for [os]'s app. On Linux it names the
/// processor, after the [packaging]'s prefix (`appimage-amd64`,
/// `deb-arm64`); without one, this copy's ([linuxPackaging]), and '' for
/// the tar.gz.
String archiveKey(String os, String platformVersion, {String? packaging}) {
  if (os != 'linux') {
    return switch (os) {
      'windows' => 'archive-x64',
      'macos' => 'archive',
      'android' => 'universal',
      _ => '',
    };
  }
  final kind = packaging ?? linuxPackaging ?? '';
  final arch = platformVersion.contains('arm64') ? 'arm64' : 'amd64';
  return kind.isEmpty ? arch : '$kind-$arch';
}

/// How this Linux copy came: 'appimage' when it runs from an AppImage,
/// 'deb' or 'rpm' when that package installed it, null from the tar.gz.
final String? linuxPackaging = Platform.isLinux
    ? packagingOf(appImageFile, File(Platform.resolvedExecutable).parent.path)
    : null;

/// The packaging of a copy in [dir], [image] being the AppImage it runs
/// from: a deb or rpm puts a `package` file beside the app that says which.
String? packagingOf(String? image, String dir) {
  if (image != null) return 'appimage';
  try {
    final kind = File('$dir/package').readAsStringSync().trim();
    return kind == 'deb' || kind == 'rpm' ? kind : null;
  } on FileSystemException {
    return null;
  }
}

/// The AppImage file this app runs from on Linux, else null.
String? get appImageFile => Platform.isLinux
    ? appImageOf(Platform.environment, Platform.resolvedExecutable)
    : null;

/// The AppImage file that the AppImage's runtime names in [env]
/// (`APPIMAGE`), when the executable [exe] is inside the folder it mounted
/// it at (`APPDIR`): a program started from elsewhere with them set is not
/// running from it.
String? appImageOf(Map<String, String> env, String exe) {
  final image = env['APPIMAGE'], mount = env['APPDIR'];
  if (image == null || mount == null) return null;
  if (!image.startsWith('/') || !mount.startsWith('/')) return null;
  return exe.startsWith(mount.endsWith('/') ? mount : '$mount/')
      ? image
      : null;
}

bool validUpdateVersion(Object? value) =>
    value is String && RegExp(r'^\d+\.\d+\.\d+$').hasMatch(value);

bool validSha256(Object? value) =>
    value is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value);

const _richManifestKeys = {
  'build',
  'platform',
  'architecture',
  'channel',
  'notes',
  'release_date',
  'minimum_supported_version',
  'signing_certificate_sha256',
  'store_url',
  'signed_metadata',
  'metadata_signature',
};

/// Whether a manifest record uses the signed rich-release format. Artifact
/// hashes count too: stripping the other fields must not turn a hashed APK
/// into an unsigned legacy download.
bool hasRichManifestFields(Object? value) {
  if (value is! Map) return false;
  if (value.keys.any(
    (key) => key is String && _richManifestKeys.contains(key),
  )) {
    return true;
  }
  final assets = value['downloads'];
  if (assets is Map) {
    for (final asset in assets.values) {
      if (asset is Map && asset.containsKey('sha256')) return true;
    }
  }
  return false;
}

bool validUpdateUrl(Object? value) {
  if (value is! String) return false;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    return false;
  }
  final ip = InternetAddress.tryParse(uri.host);
  final local = uri.host == 'localhost' || (ip?.isLoopback ?? false);
  return uri.scheme == 'https' || (uri.scheme == 'http' && local);
}

bool _validUpdateFile(Object? value) =>
    value is String &&
    value.isNotEmpty &&
    value.trim() == value &&
    !value.contains('..') &&
    !RegExp(r'[/\\:\x00\r\n]').hasMatch(value);

/// An explicit URL wins over the shared release directory. Encode the
/// filename as a path segment so characters such as # cannot become a URL
/// fragment. Invalid explicit URLs never fall back to another download.
String? _manifestFileUrl(Object? url, Object? file, Object? base) {
  if (url != null) return validUpdateUrl(url) ? url as String : null;
  if (!_validUpdateFile(file) || !validUpdateUrl(base)) return null;
  final directory = Uri.parse(base! as String);
  if (directory.hasQuery) return null;
  return directory
      .replace(
        path: directory.path.endsWith('/')
            ? directory.path
            : '${directory.path}/',
      )
      .resolveUri(Uri(path: file! as String))
      .toString();
}

/// Resolve the public compact manifest into the same complete record used
/// by the cache and the core's update API. The core receives exact URLs;
/// it does not need to interpret the public manifest again.
Release? _manifestRelease(Object? value, Map<String, Object?>? releases) {
  if (releases == null) return releaseFromJson(value);
  if (value is! Map<String, Object?> || !validUpdateVersion(value['version'])) {
    return null;
  }
  final shared = releases[value['version']];
  if (shared is! Map<String, Object?>) return null;
  final record = <String, Object?>{
    ...shared,
    ...value,
  };
  final assets = record['downloads'];
  final resolved = <String, Object?>{
    ...record,
    'checksums_url': _manifestFileUrl(
      record['checksums_url'],
      record['checksums_file'],
      record['base_url'],
    ),
    'signature_url': _manifestFileUrl(
      record['signature_url'],
      record['signature_file'],
      record['base_url'],
    ),
  };
  if (assets == null ||
      (assets is Map<String, Object?> && assets.isEmpty)) {
    // An iOS release can be store-only, with no archive. Its release URL may
    // be omitted when store_url supplies it; otherwise releaseFromJson still
    // requires a valid URL. The compiled store destination remains separate
    // from this signed metadata and is checked by the routing code.
    return record['platform'] == 'ios' ? releaseFromJson(resolved) : null;
  }
  if (assets is! Map<String, Object?>) return null;
  final downloads = <String, Object?>{};
  for (final entry in assets.entries) {
    final asset = entry.value;
    if (entry.key is! String ||
        entry.key.isEmpty ||
        asset is! Map<String, Object?> ||
        !_validUpdateFile(asset['file'])) {
      return null;
    }
    final url = _manifestFileUrl(
      asset['url'],
      asset['file'],
      record['base_url'],
    );
    if (url == null) return null;
    downloads[entry.key] = {
      'file': asset['file'],
      'url': url,
      if (asset['sha256'] != null) 'sha256': asset['sha256'],
    };
  }
  resolved['downloads'] = downloads;
  return releaseFromJson(resolved);
}

/// Validates a platform record (also the cached form). Missing or invalid
/// rich metadata never silently becomes a guessed GitHub download URL.
Release? releaseFromJson(Object? value) {
  if (value is! Map<String, Object?> ||
      !validUpdateVersion(value['version']) ||
      (value['mandatory'] != null && value['mandatory'] is! bool)) {
    return null;
  }

  String text(String key) => value[key] is String ? value[key]! as String : '';

  for (final key in [
    'release_url',
    'checksums_url',
    'signature_url',
    'platform',
    'architecture',
    'channel',
    'minimum_supported_version',
    'signing_certificate_sha256',
    'store_url',
    'signed_metadata',
    'metadata_signature',
  ]) {
    if (value[key] != null && value[key] is! String) return null;
  }

  int build = 0;
  if (value['build'] != null) {
    if (value['build'] is! int || (value['build']! as int) < 0) return null;
    build = value['build']! as int;
  }
  final channel = text('channel');
  if (channel.isNotEmpty && channel != 'stable' && channel != 'beta') {
    return null;
  }
  final platform = text('platform');
  if (platform.isNotEmpty &&
      !const {'windows', 'android', 'ios', 'linux', 'macos'}.contains(platform)) {
    return null;
  }
  final minimum = text('minimum_supported_version');
  if (minimum.isNotEmpty && !validUpdateVersion(minimum)) return null;
  final certificate = text('signing_certificate_sha256');
  if (certificate.isNotEmpty && !validSha256(certificate)) return null;
  final storeUrl = text('store_url');
  if (storeUrl.isNotEmpty && !validUpdateUrl(storeUrl)) return null;
  final signedMetadata = text('signed_metadata');
  final metadataSignature = text('metadata_signature');
  if (signedMetadata.isEmpty != metadataSignature.isEmpty) return null;

  List<String> notes = const [];
  if (value['notes'] != null) {
    final raw = value['notes'];
    if (raw is! List || raw.any((note) => note is! String)) return null;
    notes = List.unmodifiable(raw.cast<String>());
  }
  DateTime? releaseDate;
  if (value['release_date'] != null) {
    final raw = value['release_date'];
    if (raw is! String) return null;
    releaseDate = DateTime.tryParse(raw);
    if (releaseDate == null) return null;
  }

  // A store-only record may omit release_url; its signed store URL is the
  // release destination. Other records still need a valid release page.
  final releaseUrl = value['release_url'] is String &&
          (value['release_url']! as String).isNotEmpty
      ? value['release_url']! as String
      : storeUrl;
  if (!validUpdateUrl(releaseUrl)) return null;

  final assets = value['downloads'];
  final downloads = <String, ReleaseDownload>{};
  final signed = signedMetadata.isNotEmpty;
  final rich = hasRichManifestFields(value);
  if (assets != null) {
    if (assets is! Map<String, Object?> ||
        (assets.isEmpty &&
            !(platform == 'ios' && (signed || rich || storeUrl.isNotEmpty)))) {
      return null;
    }
    if (assets.isNotEmpty) {
      // Legacy archives still need the core's signed checksum list. Rich
      // records may instead carry exact signed artifact hashes; an unsigned
      // rich record is parsed so verification can reject it explicitly.
      if (!signed &&
          !rich &&
          (!validUpdateUrl(value['checksums_url']) ||
              !validUpdateUrl(value['signature_url']))) {
        return null;
      }
      if ((value['checksums_url'] != null &&
              !validUpdateUrl(value['checksums_url'])) ||
          (value['signature_url'] != null &&
              !validUpdateUrl(value['signature_url']))) {
        return null;
      }
    }
    for (final entry in assets.entries) {
      final asset = entry.value;
      if (entry.key.isEmpty ||
          asset is! Map<String, Object?> ||
          !validUpdateUrl(asset['url'])) {
        return null;
      }
      final file = asset['file'];
      if (!_validUpdateFile(file)) return null;
      final hash = asset['sha256'];
      if (hash != null && !validSha256(hash)) return null;
      // Android's direct installer cannot use the desktop checksum-list
      // path. Desktop rich records may still use that established path.
      if (signed && platform == 'android' && !validSha256(hash)) return null;
      downloads[entry.key] = ReleaseDownload(
        file! as String,
        asset['url']! as String,
        sha256: hash is String ? hash.toLowerCase() : '',
      );
    }
  } else if (platform != 'ios' && signed) {
    return null;
  }
  final result = Release(
    value['version']! as String,
    releaseUrl,
    mandatory: value['mandatory'] == true,
    checksumsUrl: value['checksums_url'] as String? ?? '',
    signatureUrl: value['signature_url'] as String? ?? '',
    downloads: Map.unmodifiable(downloads),
    mirrors: downloadMirrors(value['mirrors']),
    build: build,
    platform: platform,
    architecture: text('architecture'),
    channel: channel.isEmpty ? 'stable' : channel,
    notes: notes,
    releaseDate: releaseDate,
    minimumSupportedVersion: minimum,
    signingCertificateSha256: certificate.toLowerCase(),
    storeUrl: storeUrl,
    signedMetadata: signedMetadata,
    metadataSignature: metadataSignature,
  );
  // Empty rich fields must not turn a record into an unsigned legacy offer
  // when it is read directly from the cache.
  if (rich && !result.hasRichMetadata) return null;
  return result;
}

/// Android has independently managed stable and latest releases.
/// A flat record remains valid while the remote manifest is being updated.
Release? releaseForCheck(
  Object? value, {
  required String os,
  required String current,
  int currentBuild = 0,
  UpdateCheck check = UpdateCheck.automatic,
  Map<String, Object?>? releases,
}) {
  if (os != 'android' ||
      value is! Map<String, Object?> ||
      (!value.containsKey('stable') && !value.containsKey('latest'))) {
    return _manifestRelease(value, releases);
  }
  final stable = _manifestRelease(value['stable'], releases);
  if (stable == null || stable.downloads.isEmpty) return null;
  if (check == UpdateCheck.automatic) return stable;
  final latest = _manifestRelease(value['latest'], releases);
  if (latest == null ||
      latest.downloads.isEmpty ||
      isNewerRelease(
        stable,
        latest.version,
        currentBuild: latest.build,
      )) {
    return null;
  }
  // A manual check must not hide a required stable update when the
  // user has not installed that version yet. Never alter a signed release's
  // mandatory field: the publisher's signature would no longer match.
  if (stable.mandatory &&
      isNewerRelease(stable, current, currentBuild: currentBuild)) {
    if (stable.hasRichMetadata) {
      // The required stable offer itself is authenticated by the later
      // verification step. In particular, do not return an unsigned legacy
      // stable record merely because the latest record is signed.
      return stable;
    }
    if (latest.hasRichMetadata) {
      throw const UpdateMetadataException(
        'Cannot combine a legacy required stable update with a rich latest release',
      );
    }
    return releaseFromJson({...latest.toJson(), 'mandatory': true});
  }
  return latest;
}
