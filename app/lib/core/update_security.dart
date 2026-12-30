import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../update_manifest.dart';

/// The versioned release-metadata format signed by the release publisher.
const releaseMetadataSchema = 'dayanvpn.release/v1';

Never _invalid(String message) =>
    throw UpdateMetadataException(message);

/// Canonical JSON used for release signatures. Object keys are sorted
/// recursively, array order is retained, and no insignificant whitespace is
/// emitted. The payload contains JSON values only.
String canonicalJson(Object? value) {
  final out = StringBuffer();
  void write(Object? item) {
    if (item == null || item is bool || item is int || item is String) {
      out.write(jsonEncode(item));
    } else if (item is List) {
      out.write('[');
      for (var i = 0; i < item.length; i++) {
        if (i > 0) out.write(',');
        write(item[i]);
      }
      out.write(']');
    } else if (item is Map) {
      final keys = <String>[];
      for (final key in item.keys) {
        if (key is! String) _invalid('JSON object keys must be strings');
        keys.add(key);
      }
      keys.sort();
      out.write('{');
      for (var i = 0; i < keys.length; i++) {
        if (i > 0) out.write(',');
        out.write(jsonEncode(keys[i]));
        out.write(':');
        write(item[keys[i]]);
      }
      out.write('}');
    } else {
      _invalid('value is not canonical JSON');
    }
  }

  write(value);
  return out.toString();
}

/// The exact payload a publisher signs for [release]. Transport mirrors are
/// intentionally excluded: they are not release content, and every artifact
/// still has an exact signed URL and SHA-256.
Map<String, Object?> releaseMetadataPayload(Release release) {
  final artifacts = release.downloads.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  return {
    'schema': releaseMetadataSchema,
    'version': release.version,
    'build': release.build,
    'platform': release.platform,
    'architecture': release.architecture,
    'channel': release.channel,
    'notes': release.notes,
    'release_date': release.releaseDate?.toUtc().toIso8601String() ?? '',
    'mandatory': release.mandatory,
    'minimum_supported_version': release.minimumSupportedVersion,
    'signing_certificate_sha256': release.signingCertificateSha256,
    'store_url': release.storeUrl,
    'release_url': release.url,
    'checksums_url': release.checksumsUrl,
    'signature_url': release.signatureUrl,
    'artifacts': [
      for (final entry in artifacts)
        <String, Object?>{
          'key': entry.key,
          'file': entry.value.file,
          'url': entry.value.url,
          'sha256': entry.value.sha256.toLowerCase(),
        },
    ],
  };
}

/// Canonical bytes for the signature over [release]. Release engineering can
/// use this to sign a manifest without putting a private key in the app.
String canonicalReleaseMetadata(Release release) =>
    canonicalJson(releaseMetadataPayload(release));

/// Verifies both the signature and the binding between the signed bytes and
/// the fields reconstructed from the manifest or its cache.
Future<void> verifyReleaseMetadata(
  Release release, {
  required String publicKey,
}) async {
  if (!release.isSigned) {
    _invalid('update release metadata is not signed');
  }
  if (canonicalReleaseMetadata(release) != release.signedMetadata) {
    _invalid('update release fields do not match its signed metadata');
  }
  if (publicKey.trim().isEmpty) {
    _invalid('UPDATE_PUBLIC_KEY is not configured; signed updates are disabled');
  }

  final List<int> key;
  final List<int> signatureBytes;
  try {
    key = base64.decode(publicKey.trim());
    signatureBytes = base64.decode(release.metadataSignature.trim());
  } on FormatException {
    _invalid('update key or signature is not valid base64');
  }
  if (key.length != 32 || signatureBytes.length != 64) {
    _invalid('update key or signature has the wrong size');
  }
  try {
    final public = SimplePublicKey(key, type: KeyPairType.ed25519);
    final signature = Signature(signatureBytes, publicKey: public);
    final valid = await Ed25519().verify(
      utf8.encode(release.signedMetadata),
      signature: signature,
    );
    if (!valid) _invalid('update metadata signature does not match');
  } on UpdateMetadataException {
    rethrow;
  } catch (_) {
    _invalid('update metadata could not be verified');
  }
}

/// SHA-256 of downloaded bytes, in the lower-case hexadecimal form used by
/// the manifest.
String _hexBytes(List<int> bytes) => bytes
    .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
    .join();

Future<String> sha256Hex(List<int> bytes) async =>
    _hexBytes((await Sha256().hash(bytes)).bytes);

/// Checks an artifact's bytes against the hash signed in its release record.
Future<void> verifyArtifactBytes(
  ReleaseDownload artifact,
  List<int> bytes,
) async {
  if (!validSha256(artifact.sha256)) {
    _invalid('signed update artifact has no valid SHA-256');
  }
  final actual = await sha256Hex(bytes);
  if (actual != artifact.sha256.toLowerCase()) {
    _invalid('update artifact does not match its signed SHA-256');
  }
}

/// Production update downloads and store links must use HTTPS. Loopback HTTP
/// remains available to the existing loopback manifest fixtures, but is never
/// accepted by the mobile installer itself.
bool validHttpsUpdateUrl(Object? value) {
  if (value is! String) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment;
}

/// Whether a release architecture accepts the device architecture. Universal
/// packages and an unspecified architecture are compatible; named Android and
/// Apple architectures use their common aliases.
bool architectureMatches(String candidate, String actual) {
  if (candidate.isEmpty || candidate == '*' || candidate == 'universal') {
    return true;
  }
  if (actual.isEmpty) return false;
  final aliases = <String, String>{
    'arm64': 'arm64-v8a',
    'aarch64': 'arm64-v8a',
    'x64': 'x86_64',
    'amd64': 'x86_64',
  };
  final wanted = aliases[candidate.toLowerCase()] ?? candidate.toLowerCase();
  final current = aliases[actual.toLowerCase()] ?? actual.toLowerCase();
  return wanted == current;
}

/// Selects the APK for [abi], with the same universal fallback as the legacy
/// download path. A single explicitly platform-scoped artifact is also safe
/// when its release record names Android.
ReleaseDownload? androidArtifact(Release release, String abi) {
  if ((release.platform.isNotEmpty && release.platform != 'android') ||
      release.downloads.isEmpty ||
      (release.architecture.isNotEmpty &&
          !architectureMatches(release.architecture, abi))) {
    return null;
  }
  final aliases = <String, String>{
    'arm64': 'arm64-v8a',
    'aarch64': 'arm64-v8a',
    'x64': 'x86_64',
    'amd64': 'x86_64',
  };
  const androidAbis = {
    'arm64',
    'aarch64',
    'arm64-v8a',
    'armeabi-v7a',
    'x64',
    'x86_64',
    'amd64',
  };
  final normalizedAbi = abi.toLowerCase();
  final wanted = aliases[normalizedAbi] ?? normalizedAbi;
  final exact = androidAbis.contains(wanted)
      ? release.downloads[wanted] ?? release.downloads[normalizedAbi]
      : null;
  if (exact != null) return exact;
  final universal = release.downloads['universal'];
  if (universal != null) return universal;
  if (release.downloads.length != 1) return null;
  final entry = release.downloads.entries.single;
  // A named ABI artifact is not a universal fallback. An unknown or empty
  // device ABI is accepted only for a universal package or an explicitly
  // universal release; otherwise the native installer remains fail-closed.
  if (entry.key == 'universal' ||
      (androidAbis.contains(entry.key.toLowerCase()) &&
          abi.isNotEmpty &&
          architectureMatches(entry.key, abi))) {
    return entry.value;
  }
  return null;
}
