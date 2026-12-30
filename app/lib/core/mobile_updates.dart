import 'dart:io';

import '../app_info.dart';
import '../update_manifest.dart';
import 'android_core.dart';
import 'ios_core.dart';
import 'update_security.dart';

/// Installs or opens a mobile release. Desktop releases never enter this
/// coordinator; their core retains the signed-archive/rollback implementation.
Future<void> updateMobile(
  Release release, {
  String publicKey = updatePublicKey,
  String? iosDestination,
}) async {
  final system = release.platform.isNotEmpty
      ? release.platform
      : Platform.operatingSystem;
  final actualMobile = Platform.isAndroid
      ? 'android'
      : Platform.isIOS
      ? 'ios'
      : null;
  if (actualMobile != null && system != actualMobile) {
    throw const FormatException('Update release is for another system');
  }
  if (system == 'ios') {
    if (release.hasRichMetadata) {
      await verifyReleaseMetadata(release, publicKey: publicKey);
    }
    // Only the destination compiled into this build is authoritative. A
    // manifest's store_url is signed metadata, never a routing fallback.
    final destination = iosDestination ??
        iosUpdateDestination(channel: release.channel);
    if (!validHttpsUpdateUrl(destination)) {
      throw const UpdateMetadataException(
        'No configured App Store or TestFlight destination',
      );
    }
    if (!await IosCore.openUrl(destination)) {
      throw const FormatException('The App Store or TestFlight could not open');
    }
    return;
  }

  if (system != 'android') {
    throw const FormatException('This release is not for a mobile app');
  }
  if (!release.isSigned) {
    throw const UpdateMetadataException(
      'Android updates require signed release metadata',
    );
  }
  await verifyReleaseMetadata(release, publicKey: publicKey);
  if (release.build <= 0 || !validSha256(release.signingCertificateSha256)) {
    throw const UpdateMetadataException(
      'Android release is missing its build or signing certificate',
    );
  }
  final abi = await AndroidCore.abi().catchError((Object _) => '');
  final artifact = androidArtifact(release, abi);
  if (artifact == null || !validSha256(artifact.sha256)) {
    throw const UpdateMetadataException(
      'Android release has no verified APK for this device',
    );
  }
  if (!validHttpsUpdateUrl(artifact.url)) {
    throw const UpdateMetadataException(
      'Android update downloads must use HTTPS',
    );
  }

  // The native side downloads with redirect downgrade protection, checks the
  // bytes and APK signing certificate again, and hands the verified file to
  // Android's installer. No APK is opened directly from an untrusted URL.
  await AndroidCore.installApk(
    url: artifact.url,
    sha256: artifact.sha256,
    certificateSha256: release.signingCertificateSha256,
    expectedPackage: 'com.dayanvpn.client',
    expectedVersion: release.version,
    expectedBuild: release.build,
  );
}
