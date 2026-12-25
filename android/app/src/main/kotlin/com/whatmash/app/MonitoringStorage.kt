package com.whatmash.app

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.util.Locale

object MonitoringStorage {
    private const val PREFS_NAME = "whatmash_monitoring"

    private const val KEY_SMS_ENABLED = "sms_monitoring_enabled"
    private const val KEY_NOTIFICATION_ENABLED = "notification_monitoring_enabled"
    private const val KEY_ALLOWED_SMS_SENDERS = "allowed_sms_senders"
    private const val KEY_ALLOWED_PACKAGES = "allowed_packages"
    private const val KEY_PENDING_EVENTS = "pending_events_json"
    private const val KEY_RECENT_HASHES = "recent_hashes"

    private const val MAX_PENDING_EVENTS = 100
    private const val MAX_RECENT_HASHES = 200
    private const val MAX_SNIPPET_LENGTH = 140
    private const val TIME_BUCKET_MS = 5L * 60L * 1000L

    private const val SUGGESTION_CHANNEL_ID = "whatmash_bank_suggestions"
    private const val SUGGESTION_CHANNEL_NAME = "Bank Event Suggestions"
    private const val SUGGESTION_NOTIFICATION_ID = 9401

    private val lock = Any()
    private val trLocale: Locale = Locale.forLanguageTag("tr-TR")

    private val trIbanRegex = Regex(
        pattern = "\\bTR\\d{2}(?:[\\s-]?\\d{4}){5}[\\s-]?\\d{2}\\b|\\bTR\\d{2}[\\s-]?\\d{6,}\\b",
        options = setOf(RegexOption.IGNORE_CASE)
    )
    private val genericIbanRegex = Regex(
        pattern = "\\b[A-Z]{2}\\d{2}(?:[\\s-]?\\d{4}){2,6}[\\s-]?\\d{1,4}\\b",
        options = setOf(RegexOption.IGNORE_CASE)
    )
    private val longDigitsRegex = Regex("\\d{6,}")
    private val whitespaceRegex = Regex("\\s+")

    private val otpKeywords = listOf(
        "şifre",
        "sifre",
        "otp",
        "doğrulama",
        "dogrulama",
        "onay kodu",
        "رمز",
        "تحقق"
    )

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun isSmsMonitoringEnabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY_SMS_ENABLED, false)

    fun isNotificationMonitoringEnabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY_NOTIFICATION_ENABLED, false)

    fun getAllowedSmsSenders(context: Context): Set<String> =
        prefs(context).getStringSet(KEY_ALLOWED_SMS_SENDERS, emptySet())?.toSet() ?: emptySet()

    fun getAllowedPackages(context: Context): Set<String> =
        prefs(context).getStringSet(KEY_ALLOWED_PACKAGES, emptySet())?.toSet() ?: emptySet()

    fun syncConfig(
        context: Context,
        smsEnabled: Boolean,
        notificationEnabled: Boolean,
        smsSenders: Collection<String>,
        packages: Collection<String>
    ) {
        val cleanSenders = smsSenders
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .toSet()
        val cleanPackages = packages
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .toSet()

        synchronized(lock) {
            prefs(context).edit()
                .putBoolean(KEY_SMS_ENABLED, smsEnabled)
                .putBoolean(KEY_NOTIFICATION_ENABLED, notificationEnabled)
                .putStringSet(KEY_ALLOWED_SMS_SENDERS, cleanSenders)
                .putStringSet(KEY_ALLOWED_PACKAGES, cleanPackages)
                .apply()
        }
    }

    fun isSmsSenderAllowed(context: Context, sender: String): Boolean {
        val normalizedSender = sender.trim().lowercase(Locale.ROOT)
        if (normalizedSender.isEmpty()) return false
        val allowed = getAllowedSmsSenders(context)
        if (allowed.isEmpty()) return false
        return allowed.any { rawEntry ->
            val entry = rawEntry.trim().lowercase(Locale.ROOT)
            entry.isNotEmpty() && (normalizedSender == entry || normalizedSender.contains(entry))
        }
    }

    fun isPackageAllowed(context: Context, packageName: String): Boolean {
        val normalizedPkg = packageName.trim()
        if (normalizedPkg.isEmpty()) return false
        val allowed = getAllowedPackages(context)
        return allowed.contains(normalizedPkg)
    }

    fun isOtpMessage(raw: String): Boolean {
        val lowerRoot = raw.lowercase(Locale.ROOT)
        val lowerTr = raw.lowercase(trLocale)
        return otpKeywords.any { keyword ->
            lowerRoot.contains(keyword) || lowerTr.contains(keyword)
        }
    }

    fun sanitizeSnippet(raw: String): String {
        if (raw.isBlank()) return ""
        var text = trIbanRegex.replace(raw, "[IBAN]")
        text = genericIbanRegex.replace(text, "[IBAN]")
        text = longDigitsRegex.replace(text, "****")
        text = whitespaceRegex.replace(text, " ").trim()
        if (text.length <= MAX_SNIPPET_LENGTH) {
            return text
        }
        val cutIndex = if (Character.isHighSurrogate(text[MAX_SNIPPET_LENGTH - 1])) {
            MAX_SNIPPET_LENGTH - 1
        } else {
            MAX_SNIPPET_LENGTH
        }
        return text.substring(0, cutIndex).trimEnd()
    }

    fun computeHash(
        sourceType: String,
        sender: String,
        snippet: String,
        receivedAtMs: Long
    ): String {
        val bucket = receivedAtMs / TIME_BUCKET_MS
        val normalizedPayload = buildString {
            append(sourceType.trim().lowercase(Locale.ROOT))
            append('|')
            append(sender.trim().lowercase(Locale.ROOT))
            append('|')
            append(snippet.trim().lowercase(Locale.ROOT))
            append('|')
            append(bucket)
        }
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(normalizedPayload.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { byte -> "%02x".format(byte) }
    }

    fun enqueueEvent(
        context: Context,
        sourceType: String,
        senderIdentifier: String,
        textSnippet: String,
        receivedAtMs: Long,
        contentHash: String
    ): Boolean {
        if (textSnippet.isBlank() || contentHash.isBlank()) return false

        synchronized(lock) {
            val sp = prefs(context)
            val hashList = readJsonStringArray(sp.getString(KEY_RECENT_HASHES, "[]"))
            if (hashList.contains(contentHash)) {
                return false
            }

            hashList.add(contentHash)
            while (hashList.size > MAX_RECENT_HASHES) {
                hashList.removeAt(0)
            }

            val eventsArray = readJsonArray(sp.getString(KEY_PENDING_EVENTS, "[]"))
            val eventObj = JSONObject().apply {
                put("sourceType", sourceType)
                put("senderIdentifier", senderIdentifier)
                put("textSnippet", textSnippet)
                put("receivedAtMs", receivedAtMs)
                put("contentHash", contentHash)
            }
            eventsArray.put(eventObj)

            val trimmedEvents = JSONArray()
            val startIdx = (eventsArray.length() - MAX_PENDING_EVENTS).coerceAtLeast(0)
            for (i in startIdx until eventsArray.length()) {
                trimmedEvents.put(eventsArray.getJSONObject(i))
            }

            val hashesJson = JSONArray()
            for (hash in hashList) {
                hashesJson.put(hash)
            }

            sp.edit()
                .putString(KEY_RECENT_HASHES, hashesJson.toString())
                .putString(KEY_PENDING_EVENTS, trimmedEvents.toString())
                .apply()

            return true
        }
    }

    fun drainPendingEvents(context: Context): List<Map<String, Any?>> {
        synchronized(lock) {
            val sp = prefs(context)
            val eventsArray = readJsonArray(sp.getString(KEY_PENDING_EVENTS, "[]"))
            val result = ArrayList<Map<String, Any?>>(eventsArray.length())
            for (i in 0 until eventsArray.length()) {
                val obj = eventsArray.optJSONObject(i) ?: continue
                result.add(
                    mapOf(
                        "sourceType" to obj.optString("sourceType", ""),
                        "senderIdentifier" to obj.optString("senderIdentifier", ""),
                        "textSnippet" to obj.optString("textSnippet", ""),
                        "receivedAtMs" to obj.optLong("receivedAtMs", 0L),
                        "contentHash" to obj.optString("contentHash", "")
                    )
                )
            }
            sp.edit().putString(KEY_PENDING_EVENTS, "[]").apply()
            return result
        }
    }

    fun postSuggestionNotification(context: Context) {
        val appContext = context.applicationContext
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return
        }

        val compatManager = NotificationManagerCompat.from(appContext)
        if (!compatManager.areNotificationsEnabled()) return

        ensureSuggestionChannel(appContext)

        val launchIntent = Intent(appContext, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            appContext,
            SUGGESTION_NOTIFICATION_ID,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notification = NotificationCompat.Builder(appContext, SUGGESTION_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("New bank message detected")
            .setContentText("Tap to review in WhatMash")
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_RECOMMENDATION)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(pendingIntent)
            .build()

        try {
            compatManager.notify(SUGGESTION_NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
            // Permission may have been revoked concurrently.
        }
    }

    private fun ensureSuggestionChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        if (manager.getNotificationChannel(SUGGESTION_CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            SUGGESTION_CHANNEL_ID,
            SUGGESTION_CHANNEL_NAME,
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Subtle prompts when an allowlisted bank message is detected."
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun readJsonArray(raw: String?): JSONArray =
        try {
            if (raw.isNullOrBlank()) JSONArray() else JSONArray(raw)
        } catch (_: Exception) {
            JSONArray()
        }

    private fun readJsonStringArray(raw: String?): MutableList<String> {
        val array = readJsonArray(raw)
        val list = ArrayList<String>(array.length())
        for (i in 0 until array.length()) {
            val value = array.optString(i, "")
            if (value.isNotEmpty()) {
                list.add(value)
            }
        }
        return list
    }
}
