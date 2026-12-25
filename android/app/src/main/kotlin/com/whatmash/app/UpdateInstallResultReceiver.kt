package com.whatmash.app

import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import androidx.core.app.NotificationCompat

/**
 * Explicit, non-exported receiver for [PackageInstaller] session commit results.
 */
class UpdateInstallResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val sessionId = intent.getIntExtra(
            PackageInstaller.EXTRA_SESSION_ID,
            intent.getIntExtra(ApkInstallerManager.EXTRA_SESSION_ID, -1)
        )
        val sessionIdOrNull: Int? = if (sessionId >= 0) sessionId else null
        val attemptId = intent.getStringExtra(ApkInstallerManager.EXTRA_ATTEMPT_ID) ?: ""
        val status = intent.getIntExtra(
            PackageInstaller.EXTRA_STATUS,
            PackageInstaller.STATUS_FAILURE
        )
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        val versionName = intent.getStringExtra(ApkInstallerManager.EXTRA_VERSION_NAME) ?: ""
        val (errorCode, nativeStatusName, retryable) = ApkInstallerManager.mapNativeStatus(status)

        when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirmIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }

                if (confirmIntent == null) {
                    MainActivity.emitUpdateEvent(
                        mapOf(
                            "type" to "install_failed",
                            "status" to status,
                            "message" to "Missing installer confirmation intent.",
                            "errorCode" to "update_install_failed",
                            "nativeStatusCode" to status,
                            "nativeStatusName" to "STATUS_PENDING_USER_ACTION",
                            "nativeStatusMessage" to "Missing installer confirmation intent.",
                            "androidSdkInt" to Build.VERSION.SDK_INT,
                            "sessionId" to sessionIdOrNull,
                            "attemptId" to attemptId,
                            "phase" to "pending_user_action",
                            "retryable" to true
                        )
                    )
                    return
                }

                MainActivity.emitUpdateEvent(
                    mapOf(
                        "type" to "install_pending_user_action",
                        "sessionId" to sessionIdOrNull,
                        "attemptId" to attemptId,
                        "androidSdkInt" to Build.VERSION.SDK_INT,
                        "nativeStatusCode" to PackageInstaller.STATUS_PENDING_USER_ACTION,
                        "nativeStatusName" to "STATUS_PENDING_USER_ACTION",
                        "versionName" to versionName
                    )
                )

                confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

                val launchedDirectly = if (isAppInForeground(context)) {
                    try {
                        context.startActivity(confirmIntent)
                        true
                    } catch (_: Exception) {
                        false
                    }
                } else {
                    false
                }

                if (!launchedDirectly) {
                    postInstallConfirmationNotification(
                        context = context,
                        confirmIntent = confirmIntent,
                        versionName = versionName,
                        sessionId = sessionId,
                        attemptId = attemptId
                    )
                }
            }

            PackageInstaller.STATUS_SUCCESS -> {
                MainActivity.emitUpdateEvent(
                    mapOf(
                        "type" to "install_success",
                        "versionName" to versionName,
                        "sessionId" to sessionIdOrNull,
                        "attemptId" to attemptId,
                        "androidSdkInt" to Build.VERSION.SDK_INT,
                        "nativeStatusCode" to PackageInstaller.STATUS_SUCCESS,
                        "nativeStatusName" to "STATUS_SUCCESS"
                    )
                )
            }

            PackageInstaller.STATUS_FAILURE_ABORTED -> {
                val cancelledMessage = message ?: "Installation cancelled by user."
                MainActivity.emitUpdateEvent(
                    mapOf(
                        "type" to "install_cancelled",
                        "status" to status,
                        "message" to cancelledMessage,
                        "errorCode" to errorCode,
                        "androidSdkInt" to Build.VERSION.SDK_INT,
                        "nativeStatusCode" to status,
                        "nativeStatusName" to nativeStatusName,
                        "nativeStatusMessage" to cancelledMessage,
                        "sessionId" to sessionIdOrNull,
                        "attemptId" to attemptId,
                        "retryable" to retryable
                    )
                )
            }

            else -> {
                val failureMessage = message ?: "Installation failed ($nativeStatusName)."
                MainActivity.emitUpdateEvent(
                    mapOf(
                        "type" to "install_failed",
                        "status" to status,
                        "message" to failureMessage,
                        "errorCode" to errorCode,
                        "androidSdkInt" to Build.VERSION.SDK_INT,
                        "nativeStatusCode" to status,
                        "nativeStatusName" to nativeStatusName,
                        "nativeStatusMessage" to failureMessage,
                        "sessionId" to sessionIdOrNull,
                        "attemptId" to attemptId,
                        "retryable" to retryable
                    )
                )
            }
        }
    }

    private fun isAppInForeground(context: Context): Boolean {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            ?: return false
        val processes = am.runningAppProcesses ?: return false
        return processes.any { process ->
            process.processName == context.packageName &&
                process.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
        }
    }

    private fun postInstallConfirmationNotification(
        context: Context,
        confirmIntent: Intent,
        versionName: String,
        sessionId: Int,
        attemptId: String
    ) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "App Updates",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Notifications for confirming downloaded WhatMash updates."
            }
            manager.createNotificationChannel(channel)
        }

        val notificationRequestCode = computeNotificationRequestCode(sessionId, attemptId)
        val tapIntent = PendingIntent.getActivity(
            context,
            notificationRequestCode,
            confirmIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val contentText = if (versionName.isNotBlank()) {
            "Tap to install WhatMash $versionName."
        } else {
            "Tap to confirm and install the update."
        }

        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Update Ready to Install")
            .setContentText(contentText)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(tapIntent)
            .build()

        try {
            manager.notify(notificationRequestCode, notification)
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS permission may be denied on API 33+.
        }
    }

    private fun computeNotificationRequestCode(sessionId: Int, attemptId: String): Int {
        val sessionPart = if (sessionId >= 0) sessionId else 0
        val attemptPart = attemptId.hashCode()
        val combined = (sessionPart xor attemptPart) and 0x7FFFFFFF
        return if (combined == 0) BASE_NOTIFICATION_ID else combined
    }

    companion object {
        private const val CHANNEL_ID = "whatmash_updates"
        private const val BASE_NOTIFICATION_ID = 9102
    }
}
