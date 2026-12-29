import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dayan_vpn/app_info.dart';
import 'package:dayan_vpn/core/updates.dart';
import 'package:dayan_vpn/core/update_security.dart';

const testArtifactSha256 = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const testCertificateSha256 = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

Future<({Release release, String publicKey})> signed(
  Release unsigned,
) async {
  final algorithm = Ed25519();
  final pair = await algorithm.newKeyPair();
  final metadata = canonicalReleaseMetadata(unsigned);
  final signature = await algorithm.sign(
    utf8.encode(metadata),
    keyPair: pair,
  );
  final release = releaseFromJson({
    ...unsigned.toJson(),
    'signed_metadata': metadata,
    'metadata_signature': base64.encode(signature.bytes),
  });
  expect(release, isNotNull);
  final publicKey = await pair.extractPublicKey();
  return (
    release: release!,
    publicKey: base64.encode(publicKey.bytes),
  );
}

Release androidRelease({
  String version = '1.0.25',
  int build = 286,
  bool mandatory = false,
  String url = 'https://downloads.example/v1.0.25/DayanVPN-Android-universal.apk',
  String sha256 = testArtifactSha256,
}) =>
    Release(
      version,
      'https://downloads.example/releases/tag/v$version',
      mandatory: mandatory,
      build: build,
      platform: 'android',
      architecture: 'universal',
      channel: 'stable',
      notes: const ['Security and stability fixes'],
      releaseDate: DateTime.utc(2026, 12, 27),
      minimumSupportedVersion: '1.0.24',
      signingCertificateSha256: testCertificateSha256,
      downloads: {
        'universal': ReleaseDownload(
          'DayanVPN-Android-universal.apk',
          url,
          sha256: sha256,
        ),
      },
    );

void main() {
  test('canonical JSON sorts object keys and preserves array order', () {
    expect(canonicalJson({'z': 1, 'a': {'d': 2, 'b': [3, 1]}}),
        '{"a":{"b":[3,1],"d":2},"z":1}');
  });

  test('a signed release verifies and survives cache serialization', () async {
    final original = await signed(androidRelease());
    await verifyReleaseMetadata(
      original.release,
      publicKey: original.publicKey,
    );
    final cached = releaseFromJson(
      jsonDecode(jsonEncode(original.release.toJson())),
    )!;
    expect(cached.toJson(), original.release.toJson());
    await verifyReleaseMetadata(cached, publicKey: original.publicKey);
  });

  test('changing a cached field invalidates the signed binding', () async {
    final original = await signed(androidRelease());
    final changed = releaseFromJson({
      ...original.release.toJson(),
      'mandatory': true,
    })!;
    await expectLater(
      verifyReleaseMetadata(changed, publicKey: original.publicKey),
      throwsA(isA<UpdateMetadataException>()),
    );
  });

  test('a bad signature and a missing public key fail closed', () async {
    final original = await signed(androidRelease());
    final bad = releaseFromJson({
      ...original.release.toJson(),
      'metadata_signature': base64.encode(List.filled(64, 7)),
    })!;
    await expectLater(
      verifyReleaseMetadata(bad, publicKey: original.publicKey),
      throwsA(isA<UpdateMetadataException>()),
    );
    await expectLater(
      verifyReleaseMetadata(original.release, publicKey: ''),
      throwsA(isA<UpdateMetadataException>()),
    );
  });

  test('signed mandatory stable offers are not rewritten', () async {
    final stable = await signed(
      androidRelease(version: '1.0.25', mandatory: true),
    );
    final latest = await signed(
      androidRelease(version: '1.0.26', build: 287),
    );
    final selected = releaseForCheck(
      {
        'stable': stable.release.toJson(),
        'latest': latest.release.toJson(),
      },
      os: 'android',
      current: '1.0.24',
      check: UpdateCheck.manual,
    )!;
    expect(selected.version, '1.0.25');
    expect(selected.mandatory, isTrue);
    await verifyReleaseMetadata(selected, publicKey: stable.publicKey);
  });

  test('Android channel selection compares numeric builds', () async {
    final stable = await signed(
      androidRelease(version: '1.0.25', build: 286, mandatory: true),
    );
    final latest = await signed(
      androidRelease(version: '1.0.25', build: 287),
    );
    final selected = releaseForCheck(
      {
        'stable': stable.release.toJson(),
        'latest': latest.release.toJson(),
      },
      os: 'android',
      current: '1.0.25',
      currentBuild: 285,
      check: UpdateCheck.manual,
    )!;
    expect(selected.build, 286);
    expect(selected.mandatory, isTrue);
  });

  test('a legacy required stable offer cannot be combined with a rich latest', () async {
    final legacy = Release(
      '1.0.25',
      'https://downloads.example/releases/tag/v1.0.25',
      mandatory: true,
      checksumsUrl: 'https://downloads.example/sums',
      signatureUrl: 'https://downloads.example/signature',
      downloads: {
        'universal': ReleaseDownload(
          'DayanVPN-Android-universal.apk',
          'https://downloads.example/app.apk',
        ),
      },
    );
    final latest = await signed(androidRelease(version: '1.0.26'));
    expect(
      () => releaseForCheck(
        {
          'stable': legacy.toJson(),
          'latest': latest.release.toJson(),
        },
        os: 'android',
        current: '1.0.24',
        check: UpdateCheck.manual,
      ),
      throwsA(isA<UpdateMetadataException>()),
    );
  });

  test('signed artifacts require a hash and bytes must match it', () async {
    final unsigned = androidRelease();
    final withoutHash = releaseFromJson({
      ...unsigned.toJson(),
      'signed_metadata': '{}',
      'metadata_signature': base64.encode(List.filled(64, 1)),
      'downloads': {
        'universal': {
          'file': 'DayanVPN-Android-universal.apk',
          'url': 'https://downloads.example/app.apk',
        },
      },
    });
    expect(withoutHash, isNull);

    final original = await signed(androidRelease());
    final artifact = original.release.downloads['universal']!;
    // Use the actual digest for a positive check, then a mismatch.
    final digest = await sha256Hex(utf8.encode('abc'));
    final matching = ReleaseDownload(
      artifact.file,
      artifact.url,
      sha256: digest,
    );
    await verifyArtifactBytes(matching, utf8.encode('abc'));
    await expectLater(
      verifyArtifactBytes(matching, utf8.encode('different')),
      throwsA(isA<UpdateMetadataException>()),
    );
  });

  test('an unsigned rich record round-trips but never verifies', () async {
    final unsigned = androidRelease();
    final parsed = releaseFromJson(
      jsonDecode(jsonEncode(unsigned.toJson())),
    )!;
    expect(parsed.toJson(), unsigned.toJson());
    await expectLater(
      verifyReleaseMetadata(parsed, publicKey: 'not-a-key'),
      throwsA(isA<UpdateMetadataException>()),
    );
  });

  test('signed desktop archives retain the signed checksum path', () async {
    final unsigned = Release(
      '1.0.25',
      'https://downloads.example/releases/tag/v1.0.25',
      build: 286,
      platform: 'windows',
      checksumsUrl: 'https://downloads.example/SHA256SUMS.txt',
      signatureUrl: 'https://downloads.example/SHA256SUMS.txt.sig',
      downloads: {
        'archive-x64': ReleaseDownload(
          'DayanVPN-Windows-x64.zip',
          'https://downloads.example/DayanVPN-Windows-x64.zip',
        ),
      },
    );
    final original = await signed(unsigned);
    final cached = releaseFromJson(
      jsonDecode(jsonEncode(original.release.toJson())),
    )!;
    await verifyReleaseMetadata(cached, publicKey: original.publicKey);
    expect(cached.downloads['archive-x64']?.sha256, isEmpty);
    expect(cached.installSource(os: 'windows')?['checksums_url'],
        unsigned.checksumsUrl);
    expect(cached.installSource(os: 'windows')?['signature_url'],
        unsigned.signatureUrl);
    expect(cached.installSource(os: 'windows')!.keys, {
      'file',
      'url',
      'checksums_url',
      'signature_url',
    });
    final changed = releaseFromJson({
      ...cached.toJson(),
      'signature_url': 'https://attacker.example/SHA256SUMS.txt.sig',
    })!;
    await expectLater(
      verifyReleaseMetadata(changed, publicKey: original.publicKey),
      throwsA(isA<UpdateMetadataException>()),
    );
  });

  test('legacy iOS downloads use only the configured store destination', () async {
    const store = 'https://apps.example/dayanvpn';
    final release = Release(
      '1.0.25',
      'https://github.com/o/r/releases/tag/v1.0.25',
    );
    expect(
      await downloadUrl(release, os: 'ios', iosDestination: store),
      store,
    );
    await expectLater(
      downloadUrl(release, os: 'ios'),
      throwsA(isA<UpdateMetadataException>()),
    );
  });

  test('iOS routing never falls back to the manifest store URL', () async {
    final store = 'https://apps.example/dayanvpn';
    final unsigned = Release(
      '1.0.25',
      store,
      platform: 'ios',
      storeUrl: store,
    );
    final original = await signed(unsigned);
    await expectLater(
      downloadUrl(original.release, os: 'ios', publicKey: original.publicKey),
      throwsA(isA<UpdateMetadataException>()),
    );
    expect(
      await downloadUrl(
        original.release,
        os: 'ios',
        publicKey: original.publicKey,
        iosDestination: store,
      ),
      store,
    );
  });

  test('compact resolution preserves rich fields, hashes, and mirrors', () {
    const base = 'https://downloads.example';
    final shared = <String, Object?>{
      'release_url': '$base/releases/tag/v1.0.25',
      'base_url': '$base/v1.0.25/',
      'checksums_file': 'SHA256SUMS.txt',
      'signature_file': 'SHA256SUMS.txt.sig',
      'build': 286,
      'platform': 'android',
      'architecture': 'universal',
      'channel': 'stable',
      'notes': ['Signed notes'],
      'release_date': '2026-12-27T00:00:00.000Z',
      'minimum_supported_version': '1.0.24',
      'signing_certificate_sha256': testCertificateSha256,
      'mirrors': ['$base/mirror/'],
    };
    final platform = <String, Object?>{
      'version': '1.0.25',
      'mandatory': false,
      'downloads': {
        'universal': {
          'file': 'DayanVPN-Android-universal.apk',
          'sha256': testArtifactSha256,
        },
      },
    };
    final release = releaseForCheck(
      platform,
      os: 'android',
      current: '1.0.24',
      releases: {'1.0.25': shared},
    )!;
    expect(release.build, 286);
    expect(release.platform, 'android');
    expect(release.notes, ['Signed notes']);
    expect(release.signingCertificateSha256, testCertificateSha256);
    expect(release.downloads['universal']?.sha256, testArtifactSha256);
    expect(release.downloads['universal']?.url,
        '$base/v1.0.25/DayanVPN-Android-universal.apk');
    expect(release.mirrors, ['$base/mirror/']);
    expect(
      releaseFromJson(jsonDecode(jsonEncode(release.toJson())))!.toJson(),
      release.toJson(),
    );
  });

  test('signed Android download uses the exact artifact URL', () async {
    final original = await signed(androidRelease());
    expect(
      await downloadUrl(
        original.release,
        os: 'android',
        abi: 'arm64-v8a',
        publicKey: original.publicKey,
      ),
      'https://downloads.example/v1.0.25/DayanVPN-Android-universal.apk',
    );
  });

  test('Android artifact fallback rejects unknown ABI keys', () {
    const url = 'https://downloads.example/app.apk';
    final unknown = Release(
      '1.0.25',
      'https://downloads.example/releases/tag/v1.0.25',
      platform: 'android',
      downloads: {
        'windows': const ReleaseDownload('app.apk', url),
      },
    );
    expect(androidArtifact(unknown, 'windows'), isNull);
    expect(androidArtifact(unknown, 'arm64-v8a'), isNull);

    final universal = Release(
      '1.0.25',
      'https://downloads.example/releases/tag/v1.0.25',
      platform: 'android',
      downloads: {
        'universal': const ReleaseDownload('app.apk', url),
      },
    );
    expect(androidArtifact(universal, 'unknown')?.file, 'app.apk');
  });

  test('iOS compact store release verifies without an artifact request', () async {
    final store = 'https://apps.example/dayanvpn';
    final unsigned = Release(
      '1.0.25',
      store,
      build: 286,
      platform: 'ios',
      architecture: 'arm64',
      storeUrl: store,
      channel: 'stable',
    );
    final original = await signed(unsigned);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <String>[];
    server.listen((request) {
      requests.add('${request.method} ${request.uri.path}');
      request.response
        ..statusCode = 200
        ..write(jsonEncode({
          'platforms': {
            'ios': {
              ...original.release.toJson(),
              'version': '1.0.25',
              'platform': 'ios',
              'store_url': store,
            },
          },
          'releases': {
            '1.0.25': {'release_url': store},
          },
        }));
      request.response.close();
    });
    final release = await checkForUpdate(
      server: 'http://127.0.0.1:${server.port}',
      os: 'ios',
      current: '1.0.24',
      publicKey: original.publicKey,
      iosDestination: store,
    );
    expect(release?.storeUrl, store);
    expect(release?.downloads, isEmpty);
    await expectLater(
      checkForUpdate(
        server: 'http://127.0.0.1:${server.port}',
        os: 'ios',
        current: '1.0.24',
        publicKey: original.publicKey,
      ),
      throwsA(isA<UpdateMetadataException>()),
    );
    expect(requests, ['GET /updates.json', 'GET /updates.json']);
  });

  test('an invalid signed primary does not fall back to an unsigned mirror', () async {
    final original = await signed(androidRelease());
    final primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final mirror = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => primary.close(force: true));
    addTearDown(() => mirror.close(force: true));
    final primaryRequests = <String>[];
    final mirrorRequests = <String>[];
    var announcementCalls = 0;
    primary.listen((request) {
      primaryRequests.add(request.uri.path);
      request.response
        ..statusCode = 200
        ..write(jsonEncode({
          'announcements': [],
          'platforms': {
            'android': {
              ...original.release.toJson(),
              'metadata_signature': base64.encode(List.filled(64, 9)),
            },
          },
        }));
      request.response.close();
    });
    mirror.listen((request) {
      mirrorRequests.add(request.uri.path);
      request.response
        ..statusCode = 200
        ..write(jsonEncode({
          'platforms': {
            'android': {
              'version': '1.0.25',
              'release_url': 'https://downloads.example/releases/tag/v1.0.25',
              'checksums_url': 'https://downloads.example/sums',
              'signature_url': 'https://downloads.example/sig',
              'downloads': {
                'universal': {
                  'file': 'DayanVPN-Android-universal.apk',
                  'url': 'https://downloads.example/app.apk',
                },
              },
            },
          },
        }));
      request.response.close();
    });
    await expectLater(
      checkForUpdate(
        server: 'http://127.0.0.1:${primary.port}',
        updatesMirror: 'http://127.0.0.1:${mirror.port}/updates.json',
        os: 'android',
        current: '1.0.24',
        architecture: 'arm64-v8a',
        publicKey: original.publicKey,
        onAnnouncements: (_) => announcementCalls++,
      ),
      throwsA(isA<UpdateMetadataException>()),
    );
    expect(announcementCalls, 0);
    expect(primaryRequests, ['/updates.json']);
    expect(mirrorRequests, isEmpty);
  });
}
