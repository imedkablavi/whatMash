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
import java.io.IOException
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID

/**
 * Handles installed app metadata inspection, APK archive & signing-certificate
 * verification, unknown-sources permission checks, and legitimate user-confirmed
 * [PackageInstaller] installation sessions.
 */
object ApkInstallerManager {
    const val EXTRA_VERSION_NAME = "versionName"
    const val EXTRA_ATTEMPT_ID = "attemptId"
    const val EXTRA_SESSION_ID = "sessionId"
    private const val ACTION_INSTALL_RESULT_PREFIX = "com.whatmash.app.ACTION_INSTALL_RESULT."
    private const val SESSION_APK_NAME = "whatmash_update.apk"

    /**
     * Maps an Android [PackageInstaller] `STATUS_*` code for a specific API level
     * to `(errorCode, nativeStatusName, retryable)`.
     *
     * `PackageInstaller.STATUS_FAILURE_TIMEOUT` (8) was introduced in Android 14
     * (API 34 / [Build.VERSION_CODES.UPSIDE_DOWN_CAKE]). On older API levels,
     * status `8` must NOT be misclassified as a timeout.
     */
    fun mapNativeStatusForApi(status: Int, sdkInt: Int): Triple<String, String, Boolean> {
        if (sdkInt >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
            status == PackageInstaller.STATUS_FAILURE_TIMEOUT
        ) {
            return Triple("update_install_timeout", "STATUS_FAILURE_TIMEOUT", true)
        }
        return when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION ->
                Triple("update_install_pending_user_action", "STATUS_PENDING_USER_ACTION", true)
            PackageInstaller.STATUS_SUCCESS ->
                Triple("none", "STATUS_SUCCESS", false)
            PackageInstaller.STATUS_FAILURE ->
                Triple("update_install_failed", "STATUS_FAILURE", true)
            PackageInstaller.STATUS_FAILURE_BLOCKED ->
                Triple("update_install_blocked", "STATUS_FAILURE_BLOCKED", true)
            PackageInstaller.STATUS_FAILURE_ABORTED ->
                Triple("update_install_user_cancelled", "STATUS_FAILURE_ABORTED", true)
            PackageInstaller.STATUS_FAILURE_INVALID ->
                Triple("update_apk_invalid", "STATUS_FAILURE_INVALID", true)
            PackageInstaller.STATUS_FAILURE_CONFLICT ->
                Triple("update_install_conflict", "STATUS_FAILURE_CONFLICT", false)
            PackageInstaller.STATUS_FAILURE_STORAGE ->
                Triple("update_install_storage_failure", "STATUS_FAILURE_STORAGE", true)
            PackageInstaller.STATUS_FAILURE_INCOMPATIBLE ->
                Triple("update_install_incompatible", "STATUS_FAILURE_INCOMPATIBLE", false)
            else ->
                Triple("update_install_failed", "STATUS_UNKNOWN_$status", true)
        }
    }

    /**
     * Maps an Android [PackageInstaller] `STATUS_*` code on the current device API level.
     */
    fun mapNativeStatus(status: Int): Triple<String, String, Boolean> =
        mapNativeStatusForApi(status, Build.VERSION.SDK_INT)

    private fun isInsideAppSandbox(context: Context, file: File): Boolean {
        val canonicalPath = try {
            file.canonicalPath
        } catch (_: IOException) {
            return false
        } catch (_: SecurityException) {
            return false
        }
        val candidateDirs = listOfNotNull(
            context.filesDir,
            context.cacheDir,
            context.codeCacheDir,
            context.noBackupFilesDir,
            context.getExternalFilesDir(null),
            context.externalCacheDir
        )
        return candidateDirs.any { dir ->
            val root = try {
                dir.canonicalPath
            } catch (_: IOException) {
                return@any false
            } catch (_: SecurityException) {
                return@any false
            }
            val prefix = if (root.endsWith(File.separator)) root else root + File.separator
            canonicalPath.startsWith(prefix)
        }
    }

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
        if (!isInsideAppSandbox(context, apkFile)) {
            return invalidVerificationResult(
                installedCert = installedCert,
                errorCode = "OUTSIDE_SANDBOX",
                errorMessage = "APK path is outside the application sandbox."
            )
        }
        val canonicalApkFile = try {
            apkFile.canonicalFile
        } catch (_: IOException) {
            return invalidVerificationResult(
                installedCert = installedCert,
                errorCode = "OUTSIDE_SANDBOX",
                errorMessage = "Unable to resolve canonical APK path."
            )
        }
        if (!canonicalApkFile.exists() || !canonicalApkFile.isFile || canonicalApkFile.length() <= 0L) {
            return invalidVerificationResult(
                installedCert = installedCert,
                errorCode = "FILE_MISSING",
                errorMessage = "Downloaded APK file does not exist or is empty."
            )
        }

        val archiveInfo = try {
            getPackageArchiveInfoWithSigning(pm, canonicalApkFile.path)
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
        versionName: String,
        attemptId: String = UUID.randomUUID().toString()
    ): Map<String, Any?> {
        val resolvedAttemptId = attemptId.ifBlank { UUID.randomUUID().toString() }
        var phase = "verify_archive"

        if (apkPath.isBlank()) {
            return installLaunchResult(
                launched = false,
                sessionId = null,
                attemptId = resolvedAttemptId,
                errorCode = "FILE_MISSING",
                nativeStatusMessage = "APK path is empty.",
                phase = phase
            )
        }

        val rawApkFile = File(apkPath)
        if (!isInsideAppSandbox(context, rawApkFile)) {
            return installLaunchResult(
                launched = false,
                sessionId = null,
                attemptId = resolvedAttemptId,
                errorCode = "OUTSIDE_SANDBOX",
                nativeStatusMessage = "APK path is outside the application sandbox.",
                phase = phase
            )
        }

        val apkFile = try {
            rawApkFile.canonicalFile
        } catch (_: IOException) {
            return installLaunchResult(
                launched = false,
                sessionId = null,
                attemptId = resolvedAttemptId,
                errorCode = "OUTSIDE_SANDBOX",
                nativeStatusMessage = "Unable to resolve canonical APK path.",
                phase = phase
            )
        }

        val verification = verifyApkArchive(context, apkFile.path)
        if (verification["valid"] != true) {
            return installLaunchResult(
                launched = false,
                sessionId = null,
                attemptId = resolvedAttemptId,
                errorCode = (verification["errorCode"] as? String) ?: "INVALID_ARCHIVE",
                nativeStatusMessage = verification["errorMessage"] as? String,
                phase = phase
            )
        }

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
            phase = "create_session"
            sessionId = packageInstaller.createSession(params)
            packageInstaller.openSession(sessionId).use { session ->
                phase = "write_session"
                session.openWrite(SESSION_APK_NAME, 0L, apkFile.length()).use { out ->
                    apkFile.inputStream().buffered().use { input ->
                        input.copyTo(out)
                    }
                    phase = "fsync_session"
                    session.fsync(out)
                }

                phase = "commit_session"
                // Explicit, non-exported receiver required by PackageInstaller; FLAG_MUTABLE
                // is required on API 31+ so the platform can attach status extras.
                val requestCode =
                    (sessionId and 0x7FFFFFFF) xor (resolvedAttemptId.hashCode() and 0x7FFFFFFF)
                val statusIntent = Intent(context, UpdateInstallResultReceiver::class.java).apply {
                    action = "$ACTION_INSTALL_RESULT_PREFIX$sessionId"
                    data = Uri.parse(
                        "whatmash-install://session/$sessionId/${Uri.encode(resolvedAttemptId)}"
                    )
                    putExtra(EXTRA_VERSION_NAME, versionName)
                    putExtra(EXTRA_ATTEMPT_ID, resolvedAttemptId)
                    putExtra(EXTRA_SESSION_ID, sessionId)
                }
                val pendingIntentFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pendingIntent = PendingIntent.getBroadcast(
                    context,
                    requestCode,
                    statusIntent,
                    pendingIntentFlags
                )

                session.commit(pendingIntent.intentSender)
            }
            installLaunchResult(
                launched = true,
                sessionId = sessionId,
                attemptId = resolvedAttemptId,
                errorCode = null,
                nativeStatusMessage = null,
                phase = phase
            )
        } catch (e: Exception) {
            if (sessionId != -1) {
                try {
                    packageInstaller.abandonSession(sessionId)
                } catch (_: Exception) {
                    // Best-effort cleanup of this session only; never touch unrelated sessions.
                }
            }
            val errorCode = when (e) {
                is SecurityException -> "update_install_blocked"
                is IOException -> "update_install_storage_failure"
                else -> "update_install_failed"
            }
            installLaunchResult(
                launched = false,
                sessionId = if (sessionId != -1) sessionId else null,
                attemptId = resolvedAttemptId,
                errorCode = errorCode,
                nativeStatusMessage = e.message ?: "Installation failed during $phase.",
                phase = phase
            )
        }
    }

    private fun installLaunchResult(
        launched: Boolean,
        sessionId: Int?,
        attemptId: String,
        errorCode: String?,
        nativeStatusMessage: String?,
        phase: String,
        nativeStatusCode: Int? = null,
        nativeStatusName: String? = null
    ): Map<String, Any?> = mapOf(
        "launched" to launched,
        "sessionId" to sessionId,
        "attemptId" to attemptId,
        "errorCode" to errorCode,
        "nativeStatusCode" to nativeStatusCode,
        "nativeStatusName" to nativeStatusName,
        "nativeStatusMessage" to nativeStatusMessage,
        "phase" to phase
    )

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
