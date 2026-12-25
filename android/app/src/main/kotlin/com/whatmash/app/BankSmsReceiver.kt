package com.whatmash.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony

class BankSmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (context == null || intent == null) return
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (!MonitoringStorage.isSmsMonitoringEnabled(context)) return

        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (messages.isNullOrEmpty()) return

        val combinedBySender = linkedMapOf<String, StringBuilder>()
        for (sms in messages) {
            val sender = (sms.displayOriginatingAddress ?: sms.originatingAddress ?: "").trim()
            if (sender.isEmpty()) continue
            if (!MonitoringStorage.isSmsSenderAllowed(context, sender)) continue
            val bodyPart = sms.messageBody ?: continue
            combinedBySender.getOrPut(sender) { StringBuilder() }.append(bodyPart)
        }

        val receivedAtMs = System.currentTimeMillis()
        for ((sender, bodyBuilder) in combinedBySender) {
            val rawBody = bodyBuilder.toString()
            if (rawBody.isBlank()) continue
            if (MonitoringStorage.isOtpMessage(rawBody)) continue

            val snippet = MonitoringStorage.sanitizeSnippet(rawBody)
            if (snippet.isEmpty()) continue

            val contentHash = MonitoringStorage.computeHash("sms", sender, snippet, receivedAtMs)
            val newlyQueued = MonitoringStorage.enqueueEvent(
                context = context,
                sourceType = "sms",
                senderIdentifier = sender,
                textSnippet = snippet,
                receivedAtMs = receivedAtMs,
                contentHash = contentHash
            )

            if (newlyQueued) {
                val eventMap = mapOf<String, Any?>(
                    "sourceType" to "sms",
                    "senderIdentifier" to sender,
                    "textSnippet" to snippet,
                    "receivedAtMs" to receivedAtMs,
                    "contentHash" to contentHash
                )
                MainActivity.emitLiveBankEvent(eventMap)
                MonitoringStorage.postSuggestionNotification(context)
            }
        }
    }
}
