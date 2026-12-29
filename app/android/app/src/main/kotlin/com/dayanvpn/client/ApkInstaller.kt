package com.dayanvpn.client

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.FileProvider
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.security.MessageDigest

/** Downloads and authenticates an update before Android sees the APK. */
object ApkInstaller {
    private const val MAX_APK_BYTES = 512L * 1024 * 1024
    private const val MAX_REDIRECTS = 5
    private val redirects = setOf(301, 302, 303, 307, 308)

    /**
     * Returns a verified APK in the app's private update cache. Every redirect
     * is parsed again: an HTTPS URL can never downgrade to plain HTTP or carry
     * credentials through a redirect.
     */
    @Throws(Exception::class)
    fun downloadAndVerify(
        context: Context,
        rawUrl: String,
        expectedSha256: String,
        expectedCertificateSha256: String,
        expectedPackage: String,
        expectedVersion: String,
        expectedBuild: Int,
    ): File {
        requireHash(expectedSha256, "artifact")
        requireHash(expectedCertificateSha256, "signing certificate")
        require(expectedPackage.isNotEmpty()) { "expected package is empty" }
        require(expectedBuild > 0) { "expected build is not positive" }

        val connection = openSecure(rawUrl)
        val directory = File(context.cacheDir, "updates")
        if (!directory.isDirectory && !directory.mkdirs()) {
            connection.disconnect()
            throw IOException("the update cache could not be created")
        }
        val output = File.createTempFile("dayan-update-", ".apk", directory)
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            connection.inputStream.use { input ->
                FileOutputStream(output).use { out ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (count == 0) continue
                        total += count
                        if (total > MAX_APK_BYTES) {
                            throw IOException("the update APK is too large")
                        }
                        digest.update(buffer, 0, count)
                        out.write(buffer, 0, count)
                    }
                }
            }
            if (total == 0L) throw IOException("the update APK is empty")
            val actualHash = digest.digest().toHex()
            if (!actualHash.equals(expectedSha256, ignoreCase = true)) {
                throw SecurityException("the update APK does not match its SHA-256")
            }
            verifyApk(
                context,
                output,
                expectedCertificateSha256,
                expectedPackage,
                expectedVersion,
                expectedBuild,
            )
            return output
        } catch (e: Exception) {
            output.delete()
            throw e
        } finally {
            connection.disconnect()
        }
    }

    /** Opens only the verified private file through Android's installer. */
    @Throws(Exception::class)
    fun openInstaller(activity: MainActivity, apk: File) {
        val uri = FileProvider.getUriForFile(
            activity,
            "${activity.packageName}.fileprovider",
            apk,
        )
        val action = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent.ACTION_INSTALL_PACKAGE
        } else {
            Intent.ACTION_VIEW
        }
        val intent = Intent(action)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        intent.clipData = ClipData.newUri(
            activity.contentResolver,
            "DayanVPN update",
            uri,
        )
        activity.startActivity(intent)
    }

    private fun openSecure(rawUrl: String): HttpURLConnection {
        var current = rawUrl
        var redirectCount = 0
        while (true) {
            val uri = try {
                URI(current)
            } catch (e: Exception) {
                throw IOException("invalid update URL", e)
            }
            if (uri.scheme != "https" || uri.host.isNullOrEmpty() ||
                uri.userInfo != null || uri.fragment != null
            ) {
                throw SecurityException("update downloads must use HTTPS")
            }
            val connection = uri.toURL().openConnection() as HttpURLConnection
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 15_000
            connection.readTimeout = 60_000
            connection.setRequestProperty("User-Agent", "DayanVPN-update")
            try {
                val status = connection.responseCode
                if (status in redirects) {
                    val location = connection.getHeaderField("Location")
                        ?: throw IOException("the update redirect has no destination")
                    if (++redirectCount > MAX_REDIRECTS) {
                        throw IOException("too many update redirects")
                    }
                    current = uri.resolve(location).toString()
                    connection.disconnect()
                    continue
                }
                if (status != HttpURLConnection.HTTP_OK) {
                    throw IOException("the update download returned HTTP $status")
                }
                return connection
            } catch (e: Exception) {
                connection.disconnect()
                throw e
            }
        }
    }

    private fun verifyApk(
        context: Context,
        apk: File,
        expectedCertificateSha256: String,
        expectedPackage: String,
        expectedVersion: String,
        expectedBuild: Int,
    ) {
        val pm = context.packageManager
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val candidate = pm.getPackageArchiveInfo(apk.absolutePath, flags)
            ?: throw SecurityException("the download is not a readable APK")
        if (candidate.packageName != expectedPackage) {
            throw SecurityException("the update APK has a different package name")
        }
        if (candidate.versionName != expectedVersion || candidate.versionCode != expectedBuild) {
            throw SecurityException("the update APK has a different version")
        }
        val installed = try {
            pm.getPackageInfo(expectedPackage, flags)
        } catch (e: PackageManager.NameNotFoundException) {
            throw SecurityException("DayanVPN is not installed")
        }
        if (candidate.versionCode <= installed.versionCode) {
            throw SecurityException("the update APK is not newer than the installed app")
        }
        val candidateSigners = signingCertificates(candidate)
        val installedSigners = signingCertificates(installed)
        if (candidateSigners.size != 1 || installedSigners.size != 1) {
            throw SecurityException("the APK must have one signing certificate")
        }
        val candidateCertificate = candidateSigners.single().toByteArray().sha256()
        val installedCertificate = installedSigners.single().toByteArray().sha256()
        if (!candidateCertificate.equals(expectedCertificateSha256, ignoreCase = true) ||
            !installedCertificate.equals(candidateCertificate, ignoreCase = true)
        ) {
            throw SecurityException("the APK signing certificate does not match")
        }
    }

    @Suppress("DEPRECATION")
    private fun signingCertificates(info: PackageInfo): Array<android.content.pm.Signature> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners ?: emptyArray()
        } else {
            info.signatures ?: emptyArray()
        }

    private fun requireHash(value: String, label: String) {
        require(Regex("^[0-9a-fA-F]{64}$").matches(value)) {
            "invalid $label SHA-256"
        }
    }

    private fun ByteArray.sha256(): String =
        MessageDigest.getInstance("SHA-256").digest(this).toHex()

    private fun ByteArray.toHex(): String = joinToString("") {
        "%02x".format(it.toInt() and 0xff)
    }
}
