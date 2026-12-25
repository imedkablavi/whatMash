package com.whatmash.app

import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import java.io.File
import java.security.MessageDigest
import java.util.Locale

/**
 * Handles installed app metadata inspection, APK archive & signing-certificate
 * verification, unknown-sources permission checks, and legitimate user-confirmed
 * [PackageInstaller] installation sessions.
 */
object ApkInstallerManager {
    const val EXTRA_VERSION_NAME = "versionName"
    private const val INSTALL_STATUS_REQUEST_CODE = 9101
    private const val SESSION_APK_NAME = "whatmash_update.apk"

    fun getInstalledAppInfo(context: Context): Map<String, Any?> {
        val pm = context.packageManager
        val pkgInfo = getPackageInfoWithSigning(pm, context.packageName)
        val versionCode = extractVersionCode(pkgInfo)
        val signingCertSha256 = extractSigningCertSha256(pkgInfo) ?: ""

        return mapOf(
            "packageId" to context.packageName,
            "versionName" to (pkgInfo.versionName ?: ""),
            "versionCode" to versionCode,
            "signingCertSha256" to signingCertSha256
        )
    }

    fun verifyApkArchive(context: Context, apkPath: String): Map<String, Any?> {
        val pm = context.packageManager
        val installedInfo = getInstalledAppInfo(context)
        val installedCert = (installedInfo["signingCertSha256"] as? String).orEmpty()

        if (apkPath.isBlank()) {
            return invalidVerificationResult(
                installedCert = installedCert,
                errorCode = "FILE_MISSING",
                errorMessage = "APK path is empty."
            )
        }

        val apkFile = File(apkPath)
        if (!apkFile.exists() || !apkFile.isFile || apkFile.length() <= 0L) {
            return invalidVerificationResult(
                installedCert = installedCert,
                errorCode = "FILE_MISSING",
                errorMessage = "Downloaded APK file does not exist or is empty."
            )
        }

        val archiveInfo = try {
            getPackageArchiveInfoWithSigning(pm, apkFile.absolutePath)
        } catch (_: Exception) {
            null
        } ?: return invalidVerificationResult(
            installedCert = installedCert,
            errorCode = "INVALID_ARCHIVE",
            errorMessage = "Downloaded file is not a valid Android APK archive."
        )

        val archivePackageId = archiveInfo.packageName
        val archiveVersionName = archiveInfo.versionName ?: ""
        val archiveVersionCode = extractVersionCode(archiveInfo)
        val archiveCert = extractSigningCertSha256(archiveInfo) ?: ""

        if (archivePackageId != context.packageName) {
            return invalidVerificationResult(
                packageId = archivePackageId,
                versionName = archiveVersionName,
                versionCode = archiveVersionCode,
                signingCertSha256 = archiveCert,
                installedCert = installedCert,
                errorCode = "PACKAGE_MISMATCH",
                errorMessage = "APK package ID does not match the installed application."
            )
        }

        if (archiveCert.isBlank() || installedCert.isBlank()) {
            return invalidVerificationResult(
                packageId = archivePackageId,
                versionName = archiveVersionName,
                versionCode = archiveVersionCode,
                signingCertSha256 = archiveCert,
                installedCert = installedCert,
                errorCode = "SIGNATURE_MISSING",
                errorMessage = "Unable to extract signing certificate from APK or installed app."
            )
        }

        val matches = MessageDigest.isEqual(
            archiveCert.toByteArray(Charsets.UTF_8),
            installedCert.toByteArray(Charsets.UTF_8)
        )
        if (!matches) {
            return invalidVerificationResult(
                packageId = archivePackageId,
                versionName = archiveVersionName,
                versionCode = archiveVersionCode,
                signingCertSha256 = archiveCert,
                installedCert = installedCert,
                errorCode = "SIGNATURE_MISMATCH",
                errorMessage = "APK signing certificate does not match the installed application."
            )
        }

        return mapOf(
            "valid" to true,
            "packageId" to archivePackageId,
            "versionName" to archiveVersionName,
            "versionCode" to archiveVersionCode,
            "signingCertSha256" to archiveCert,
            "installedSigningCertSha256" to installedCert,
            "errorCode" to null,
            "errorMessage" to null
        )
    }

    fun canRequestPackageInstalls(context: Context): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                context.packageManager.canRequestPackageInstalls()
            } catch (_: Exception) {
                false
            }
        } else {
            true
        }

    fun openUnknownSourcesSettings(activity: Activity): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return true
        }
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${activity.packageName}")
        )
        return try {
            activity.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    fun installApkWithPackageInstaller(
        context: Context,
        apkPath: String,
        versionName: String
    ): Boolean {
        val verification = verifyApkArchive(context, apkPath)
        if (verification["valid"] != true) {
            return false
        }

        val apkFile = File(apkPath)
        val packageInstaller = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL
        ).apply {
            setAppPackageName(context.packageName)
            setSize(apkFile.length())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
            }
        }

        var sessionId = -1
        return try {
            sessionId = packageInstaller.createSession(params)
            packageInstaller.openSession(sessionId).use { session ->
                session.openWrite(SESSION_APK_NAME, 0L, apkFile.length()).use { out ->
                    apkFile.inputStream().buffered().use { input ->
                        input.copyTo(out)
                    }
                    session.fsync(out)
                }

                // Explicit, non-exported receiver required by PackageInstaller; FLAG_MUTABLE
                // is required on API 31+ so the platform can attach status extras.
                val statusIntent = Intent(context, UpdateInstallResultReceiver::class.java).apply {
                    putExtra(EXTRA_VERSION_NAME, versionName)
                }
                val pendingIntentFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pendingIntent = PendingIntent.getBroadcast(
                    context,
                    INSTALL_STATUS_REQUEST_CODE,
                    statusIntent,
                    pendingIntentFlags
                )

                session.commit(pendingIntent.intentSender)
            }
            true
        } catch (_: Exception) {
            if (sessionId != -1) {
                try {
                    packageInstaller.abandonSession(sessionId)
                } catch (_: Exception) {
                    // Best-effort cleanup.
                }
            }
            false
        }
    }

    private fun invalidVerificationResult(
        packageId: String? = null,
        versionName: String? = null,
        versionCode: Long? = null,
        signingCertSha256: String? = null,
        installedCert: String,
        errorCode: String,
        errorMessage: String
    ): Map<String, Any?> = mapOf(
        "valid" to false,
        "packageId" to packageId,
        "versionName" to versionName,
        "versionCode" to versionCode,
        "signingCertSha256" to signingCertSha256,
        "installedSigningCertSha256" to installedCert,
        "errorCode" to errorCode,
        "errorMessage" to errorMessage
    )

    private fun getPackageInfoWithSigning(pm: PackageManager, packageName: String): PackageInfo {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageInfo(
                packageName,
                PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong())
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
        }
    }

    private fun getPackageArchiveInfoWithSigning(pm: PackageManager, apkPath: String): PackageInfo? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageArchiveInfo(
                apkPath,
                PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong())
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            @Suppress("DEPRECATION")
            pm.getPackageArchiveInfo(apkPath, PackageManager.GET_SIGNING_CERTIFICATES)
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageArchiveInfo(apkPath, PackageManager.GET_SIGNATURES)
        }
    }

    private fun extractVersionCode(pkgInfo: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pkgInfo.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            pkgInfo.versionCode.toLong()
        }

    private fun extractSigningCertSha256(pkgInfo: PackageInfo): String? {
        val signatureBytes: ByteArray? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = pkgInfo.signingInfo ?: return null
            val signer = signingInfo.apkContentsSigners?.firstOrNull()
                ?: signingInfo.signingCertificateHistory?.lastOrNull()
            signer?.toByteArray()
        } else {
            @Suppress("DEPRECATION")
            pkgInfo.signatures?.firstOrNull()?.toByteArray()
        }

        if (signatureBytes == null || signatureBytes.isEmpty()) {
            return null
        }

        val digest = MessageDigest.getInstance("SHA-256").digest(signatureBytes)
        return digest.joinToString("") { "%02x".format(Locale.ROOT, it) }
    }
}
