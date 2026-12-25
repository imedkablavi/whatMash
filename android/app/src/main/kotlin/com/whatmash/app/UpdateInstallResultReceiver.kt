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
        val status = intent.getIntExtra(
            PackageInstaller.EXTRA_STATUS,
            PackageInstaller.STATUS_FAILURE
        )
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        val versionName = intent.getStringExtra(ApkInstallerManager.EXTRA_VERSION_NAME) ?: ""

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
                            "message" to "Missing installer confirmation intent."
                        )
                    )
                    return
                }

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
                    postInstallConfirmationNotification(context, confirmIntent, versionName)
                }
            }

            PackageInstaller.STATUS_SUCCESS -> {
                MainActivity.emitUpdateEvent(
                    mapOf(
                        "type" to "install_success",
                        "versionName" to versionName
                    )
                )
            }

            PackageInstaller.STATUS_FAILURE_ABORTED -> {
                MainActivity.emitUpdateEvent(
                    mapOf(
                        "type" to "install_cancelled",
                        "message" to (message ?: "Installation cancelled by user.")
                    )
                )
            }

            else -> {
                MainActivity.emitUpdateEvent(
                    mapOf(
                        "type" to "install_failed",
                        "status" to status,
                        "message" to (message ?: "Installation failed.")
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
        versionName: String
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

        val tapIntent = PendingIntent.getActivity(
            context,
            NOTIFICATION_REQUEST_CODE,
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
            manager.notify(NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS permission may be denied on API 33+.
        }
    }

    companion object {
        private const val CHANNEL_ID = "whatmash_updates"
        private const val NOTIFICATION_ID = 9102
        private const val NOTIFICATION_REQUEST_CODE = 9102
    }
}
