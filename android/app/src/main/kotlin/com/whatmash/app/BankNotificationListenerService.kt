package com.whatmash.app

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

class BankNotificationListenerService : NotificationListenerService() {
    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        if (!MonitoringStorage.isNotificationMonitoringEnabled(this)) return

        val sourcePackage = sbn.packageName ?: return
        if (sourcePackage == packageName) return

        val notification = sbn.notification ?: return
        if ((notification.flags and Notification.FLAG_ONGOING_EVENT) != 0) return
        if ((notification.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return

        if (!MonitoringStorage.isPackageAllowed(this, sourcePackage)) return

        val extras = notification.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim().orEmpty()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val body = bigText.ifEmpty { text }

        val combinedRaw = listOf(title, body)
            .filter { it.isNotEmpty() }
            .joinToString(" - ")
        if (combinedRaw.isBlank()) return
        if (MonitoringStorage.isOtpMessage(combinedRaw)) return

        val snippet = MonitoringStorage.sanitizeSnippet(combinedRaw)
        if (snippet.isEmpty()) return

        val receivedAtMs = if (sbn.postTime > 0L) sbn.postTime else System.currentTimeMillis()
        val contentHash = MonitoringStorage.computeHash(
            sourceType = "notification",
            sender = sourcePackage,
            snippet = snippet,
            receivedAtMs = receivedAtMs
        )

        val newlyQueued = MonitoringStorage.enqueueEvent(
            context = this,
            sourceType = "notification",
            senderIdentifier = sourcePackage,
            textSnippet = snippet,
            receivedAtMs = receivedAtMs,
            contentHash = contentHash
        )

        if (newlyQueued) {
            val eventMap = mapOf<String, Any?>(
                "sourceType" to "notification",
                "senderIdentifier" to sourcePackage,
                "textSnippet" to snippet,
                "receivedAtMs" to receivedAtMs,
                "contentHash" to contentHash
            )
            MainActivity.emitLiveBankEvent(eventMap)
            MonitoringStorage.postSuggestionNotification(this)
        }
    }
}
