package com.whatmash.app

import android.Manifest
import android.app.Activity
import android.app.AlarmManager
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.ArrayDeque
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

class MainActivity : FlutterFragmentActivity() {
    private var pendingSmsResult: MethodChannel.Result? = null
    private var pendingNotificationResult: MethodChannel.Result? = null
    private var pendingLocalNetworkResult: MethodChannel.Result? = null
    private var pendingCameraResult: MethodChannel.Result? = null
    private var capturedPhotoFile: File? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var navEventChannel: EventChannel? = null
    private var updateEventChannel: EventChannel? = null
    private var lanDiscoveryManager: LanDiscoveryManager? = null
    private var updateIoExecutor: ExecutorService? = null
    private var mediaIoExecutor: ExecutorService? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureWidgetRoute(intent, emitIfReady = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureWidgetRoute(intent, emitIfReady = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val messenger = flutterEngine.dartExecutor.binaryMessenger

        methodChannel = MethodChannel(messenger, METHOD_CHANNEL).also { channel ->
            channel.setMethodCallHandler { call, result ->
                handleMethodCall(call, result)
            }
        }

        eventChannel = EventChannel(messenger, EVENT_CHANNEL).also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })
        }

        navEventChannel = EventChannel(messenger, EVENT_CHANNEL_NAV).also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    navEventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    navEventSink = null
                }
            })
        }

        lanDiscoveryManager = LanDiscoveryManager(applicationContext) { event ->
            emitUpdateEvent(event)
        }

        updateIoExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "WhatMashUpdateIo").apply { isDaemon = true }
        }

        mediaIoExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "WhatMashMediaIo").apply { isDaemon = true }
        }

        updateEventChannel = EventChannel(messenger, EVENT_CHANNEL_UPDATE).also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    updateEventSink = events
                    if (events != null) {
                        val queued = drainPendingUpdateEvents()
                        if (queued.isNotEmpty()) {
                            mainHandler.post {
                                val activeSink = updateEventSink
                                if (activeSink !== events) {
                                    // Preserve FIFO order by re-inserting at head in reverse.
                                    synchronized(pendingUpdateEvents) {
                                        for (i in queued.indices.reversed()) {
                                            pendingUpdateEvents.addFirst(queued[i])
                                            while (pendingUpdateEvents.size > MAX_PENDING_UPDATE_EVENTS) {
                                                pendingUpdateEvents.removeLast()
                                            }
                                        }
                                    }
                                    return@post
                                }
                                for (queuedEvent in queued) {
                                    try {
                                        activeSink.success(queuedEvent)
                                    } catch (_: Exception) {
                                        enqueuePendingUpdateEvent(queuedEvent)
                                    }
                                }
                            }
                        }
                    }
                    lanDiscoveryManager?.startWifiMonitoring()
                }

                override fun onCancel(arguments: Any?) {
                    updateEventSink = null
                    lanDiscoveryManager?.stopWifiMonitoring()
                    lanDiscoveryManager?.stopDiscovery(emitFinished = false)
                }
            })
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        eventSink = null
        navEventSink = null
        updateEventSink = null
        synchronized(pendingUpdateEvents) {
            pendingUpdateEvents.clear()
        }
        lanDiscoveryManager?.dispose()
        lanDiscoveryManager = null
        updateIoExecutor?.shutdownNow()
        updateIoExecutor = null
        mediaIoExecutor?.shutdownNow()
        mediaIoExecutor = null
        pendingCameraResult = null
        pendingSmsResult = null
        pendingNotificationResult = null
        pendingLocalNetworkResult = null
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        navEventChannel?.setStreamHandler(null)
        updateEventChannel?.setStreamHandler(null)
        methodChannel = null
        eventChannel = null
        navEventChannel = null
        updateEventChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDeviceTimezone" -> result.success(TimeZone.getDefault().id)

            "isSmsPermissionGranted" -> result.success(isSmsPermissionGranted())

            "requestSmsPermission" -> {
                if (isSmsPermissionGranted()) {
                    result.success(true)
                    return
                }
                if (pendingSmsResult != null) {
                    result.error(
                        "REQUEST_IN_PROGRESS",
                        "An SMS permission request is already in progress.",
                        null
                    )
                    return
                }
                pendingSmsResult = result
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.RECEIVE_SMS),
                    REQ_SMS_PERMISSION
                )
            }

            "isNotificationListenerEnabled" -> result.success(isNotificationListenerEnabled())

            "openNotificationListenerSettings" -> {
                val opened = startActivitySafely(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    || openAppSettings()
                result.success(opened)
            }

            "openAppSettings" -> result.success(openAppSettings())

            "isNotificationPermissionGranted" -> result.success(isNotificationPermissionGranted())

            "requestNotificationPermission" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || isNotificationPermissionGranted()) {
                    result.success(isNotificationPermissionGranted())
                    return
                }
                if (pendingNotificationResult != null) {
                    result.error(
                        "REQUEST_IN_PROGRESS",
                        "A notification permission request is already in progress.",
                        null
                    )
                    return
                }
                pendingNotificationResult = result
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQ_NOTIFICATION_PERMISSION
                )
            }

            "canScheduleExactAlarms" -> result.success(canScheduleExactAlarms())

            "openExactAlarmSettings" -> {
                val opened = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    startActivitySafely(
                        Intent(
                            Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                            Uri.parse("package:$packageName")
                        )
                    ) || openAppSettings()
                } else {
                    true
                }
                result.success(opened)
            }

            "getAndroidSdkInt" -> result.success(Build.VERSION.SDK_INT)

            "syncMonitoringConfig" -> {
                val smsEnabled = call.argument<Boolean>("smsEnabled") ?: false
                val notificationEnabled = call.argument<Boolean>("notificationEnabled") ?: false
                val smsSenders = call.argument<List<*>>("smsSenders")
                    ?.mapNotNull { it as? String }
                    ?: emptyList()
                val packages = call.argument<List<*>>("packages")
                    ?.mapNotNull { it as? String }
                    ?: emptyList()

                MonitoringStorage.syncConfig(
                    context = this,
                    smsEnabled = smsEnabled,
                    notificationEnabled = notificationEnabled,
                    smsSenders = smsSenders,
                    packages = packages
                )
                result.success(true)
            }

            "drainPendingBankEvents" -> {
                result.success(MonitoringStorage.drainPendingEvents(this))
            }

            "updateWidgetSnapshot" -> {
                val rawArgs = call.arguments as? Map<*, *>
                if (rawArgs == null) {
                    result.error(
                        "INVALID_ARGS",
                        "Expected a Map for updateWidgetSnapshot.",
                        null
                    )
                    return
                }
                val snapshotMap = HashMap<String, Any?>(rawArgs.size)
                for ((key, value) in rawArgs) {
                    if (key is String) {
                        snapshotMap[key] = value
                    }
                }
                WidgetSnapshotStorage.save(this, snapshotMap)
                WhatMashSummaryWidgetProvider.updateAllWidgets(this)
                result.success(true)
            }

            "consumeInitialRoute" -> {
                val route = pendingInitialRoute
                pendingInitialRoute = null
                result.success(route)
            }

            "getInstalledAppInfo" -> {
                try {
                    result.success(ApkInstallerManager.getInstalledAppInfo(this))
                } catch (e: Exception) {
                    result.error(
                        "APP_INFO_ERROR",
                        e.message ?: "Unable to read installed app info.",
                        null
                    )
                }
            }

            "isOnWifi" -> result.success(LanDiscoveryManager.isOnWifi(this))

            "getWifiNetworkFingerprint" -> {
                result.success(LanDiscoveryManager.getWifiNetworkFingerprint(this))
            }

            "getAvailableStorageBytes" -> {
                result.success(LanDiscoveryManager.getAvailableStorageBytes(this))
            }

            "isLocalNetworkPermissionGranted" -> {
                result.success(LanDiscoveryManager.isLocalNetworkPermissionGranted(this))
            }

            "requestLocalNetworkPermission" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                    LanDiscoveryManager.isLocalNetworkPermissionGranted(this)
                ) {
                    result.success(true)
                    return
                }
                if (pendingLocalNetworkResult != null) {
                    result.error(
                        "REQUEST_IN_PROGRESS",
                        "A local network permission request is already in progress.",
                        null
                    )
                    return
                }
                pendingLocalNetworkResult = result
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.NEARBY_WIFI_DEVICES),
                    REQ_LOCAL_NETWORK_PERMISSION
                )
            }

            "startLanDiscovery" -> {
                val timeoutMs = call.argument<Number>("timeoutMs")?.toLong()
                    ?: LanDiscoveryManager.DEFAULT_TIMEOUT_MS
                val manager = lanDiscoveryManager ?: LanDiscoveryManager(applicationContext) { event ->
                    emitUpdateEvent(event)
                }.also { lanDiscoveryManager = it }
                result.success(manager.startDiscovery(timeoutMs))
            }

            "stopLanDiscovery" -> {
                lanDiscoveryManager?.stopDiscovery(emitFinished = false)
                result.success(true)
            }

            "verifyDownloadedApk" -> {
                val apkPath = call.argument<String>("apkPath")
                if (apkPath.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "Expected non-empty 'apkPath'.", null)
                    return
                }
                val appCtx = applicationContext
                val executor = updateIoExecutor
                if (executor == null || executor.isShutdown) {
                    result.success(ApkInstallerManager.verifyApkArchive(appCtx, apkPath))
                } else {
                    try {
                        executor.execute {
                            val verification = ApkInstallerManager.verifyApkArchive(appCtx, apkPath)
                            mainHandler.post { result.success(verification) }
                        }
                    } catch (_: RejectedExecutionException) {
                        result.success(ApkInstallerManager.verifyApkArchive(appCtx, apkPath))
                    }
                }
            }

            "canRequestPackageInstalls" -> {
                result.success(ApkInstallerManager.canRequestPackageInstalls(this))
            }

            "openUnknownSourcesSettings" -> {
                result.success(ApkInstallerManager.openUnknownSourcesSettings(this))
            }

            "installApk" -> {
                val apkPath = call.argument<String>("apkPath")
                val versionName = call.argument<String>("versionName") ?: ""
                val attemptId = call.argument<String>("attemptId")
                    ?.takeIf { it.isNotBlank() }
                    ?: UUID.randomUUID().toString()
                if (apkPath.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "Expected non-empty 'apkPath'.", null)
                    return
                }
                val appCtx = applicationContext
                val executor = updateIoExecutor
                if (executor == null || executor.isShutdown) {
                    result.success(
                        ApkInstallerManager.installApkWithPackageInstaller(
                            appCtx,
                            apkPath,
                            versionName,
                            attemptId
                        )
                    )
                } else {
                    try {
                        executor.execute {
                            val launchResult = ApkInstallerManager.installApkWithPackageInstaller(
                                appCtx,
                                apkPath,
                                versionName,
                                attemptId
                            )
                            mainHandler.post { result.success(launchResult) }
                        }
                    } catch (_: RejectedExecutionException) {
                        result.success(
                            ApkInstallerManager.installApkWithPackageInstaller(
                                appCtx,
                                apkPath,
                                versionName,
                                attemptId
                            )
                        )
                    }
                }
            }

            "captureReceiptPhoto" -> handleCaptureReceiptPhoto(result)

            "generateImageThumbnail" -> {
                val sourcePath = call.argument<String>("sourcePath")
                val outputPath = call.argument<String>("outputPath")
                val maxDim = call.argument<Number>("maxDim")?.toInt() ?: DEFAULT_THUMBNAIL_MAX_DIM
                if (sourcePath.isNullOrBlank() || outputPath.isNullOrBlank()) {
                    result.success(false)
                    return
                }
                val executor = mediaIoExecutor
                if (executor == null || executor.isShutdown) {
                    result.success(false)
                    return
                }
                try {
                    executor.execute {
                        val ok = generateThumbnailInternal(sourcePath, outputPath, maxDim)
                        mainHandler.post { result.success(ok) }
                    }
                } catch (_: RejectedExecutionException) {
                    result.success(false)
                }
            }

            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun handleCaptureReceiptPhoto(result: MethodChannel.Result) {
        if (pendingCameraResult != null) {
            result.error(
                "REQUEST_IN_PROGRESS",
                "A camera capture request is already in progress.",
                null
            )
            return
        }

        var photoFile: File? = null
        try {
            val cameraDir = File(cacheDir, "camera")
            if (!cameraDir.exists() && !cameraDir.mkdirs()) {
                result.success(null)
                return
            }
            photoFile = File.createTempFile("receipt_", ".jpg", cameraDir)
            val photoUri = FileProvider.getUriForFile(
                this,
                "$packageName.whatmash.fileprovider",
                photoFile
            )
            val captureIntent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, photoUri)
                clipData = ClipData.newUri(contentResolver, "Receipt photo", photoUri)
                addFlags(
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            }
            capturedPhotoFile = photoFile
            pendingCameraResult = result
            startActivityForResult(captureIntent, REQ_CAPTURE_RECEIPT_PHOTO)
        } catch (_: ActivityNotFoundException) {
            deleteFileQuietly(photoFile)
            capturedPhotoFile = null
            pendingCameraResult = null
            result.success(null)
        } catch (_: SecurityException) {
            deleteFileQuietly(photoFile)
            capturedPhotoFile = null
            pendingCameraResult = null
            result.success(null)
        } catch (_: IllegalArgumentException) {
            deleteFileQuietly(photoFile)
            capturedPhotoFile = null
            pendingCameraResult = null
            result.success(null)
        } catch (_: Exception) {
            deleteFileQuietly(photoFile)
            capturedPhotoFile = null
            pendingCameraResult = null
            result.success(null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_CAPTURE_RECEIPT_PHOTO) {
            val callback = pendingCameraResult
            val photoFile = capturedPhotoFile
            pendingCameraResult = null
            capturedPhotoFile = null

            if (resultCode == Activity.RESULT_OK &&
                photoFile != null &&
                photoFile.exists() &&
                photoFile.length() > 0L
            ) {
                callback?.success(photoFile.absolutePath)
            } else {
                deleteFileQuietly(photoFile)
                callback?.success(null)
            }
        }
    }

    private fun isInsideAppSandbox(file: File): Boolean {
        val canonicalPath = try {
            file.canonicalPath
        } catch (_: IOException) {
            return false
        }
        val allowedRoots = buildList {
            try { add(filesDir.canonicalPath) } catch (_: IOException) {}
            try { add(cacheDir.canonicalPath) } catch (_: IOException) {}
            filesDir.parentFile?.let { parent ->
                // Includes Flutter's getApplicationDocumentsDirectory() directory on Android.
                try { add(File(parent, "app_flutter").canonicalPath) } catch (_: IOException) {}
            }
        }
        return allowedRoots.any { root ->
            val prefix = if (root.endsWith(File.separator)) root else root + File.separator
            canonicalPath.startsWith(prefix)
        }
    }

    private fun generateThumbnailInternal(
        sourcePath: String,
        outputPath: String,
        requestedMaxDim: Int
    ): Boolean {
        val sourceFile = File(sourcePath)
        val outputFile = File(outputPath)
        if (!isInsideAppSandbox(sourceFile) || !isInsideAppSandbox(outputFile)) {
            return false
        }
        if (!sourceFile.exists() || !sourceFile.isFile || sourceFile.length() <= 0L) {
            return false
        }

        val maxDim = requestedMaxDim.coerceIn(MIN_THUMBNAIL_MAX_DIM, MAX_THUMBNAIL_MAX_DIM)
        var decodedBitmap: Bitmap? = null
        var scaledBitmap: Bitmap? = null
        var tempFile: File? = null

        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            val srcWidth = bounds.outWidth
            val srcHeight = bounds.outHeight
            if (srcWidth <= 0 || srcHeight <= 0) {
                return false
            }

            var inSampleSize = 1
            val largestSide = maxOf(srcWidth, srcHeight)
            while ((largestSide / (inSampleSize * 2)) >= maxDim) {
                inSampleSize *= 2
            }

            val decodeOptions = BitmapFactory.Options().apply {
                this.inSampleSize = inSampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            decodedBitmap = BitmapFactory.decodeFile(sourceFile.absolutePath, decodeOptions)
                ?: return false

            val currentWidth = decodedBitmap.width
            val currentHeight = decodedBitmap.height
            val bitmapToCompress: Bitmap = if (currentWidth > maxDim || currentHeight > maxDim) {
                val scale = maxDim.toFloat() / maxOf(currentWidth, currentHeight).toFloat()
                val targetWidth = (currentWidth * scale).toInt().coerceAtLeast(1)
                val targetHeight = (currentHeight * scale).toInt().coerceAtLeast(1)
                val resized = Bitmap.createScaledBitmap(
                    decodedBitmap,
                    targetWidth,
                    targetHeight,
                    true
                )
                if (resized !== decodedBitmap) {
                    scaledBitmap = resized
                }
                resized
            } else {
                decodedBitmap
            }

            val parentDir = outputFile.parentFile ?: return false
            if (!parentDir.exists() && !parentDir.mkdirs()) {
                return false
            }
            tempFile = File(parentDir, ".${outputFile.name}.tmp")
            FileOutputStream(tempFile).use { stream ->
                if (!bitmapToCompress.compress(Bitmap.CompressFormat.JPEG, THUMBNAIL_JPEG_QUALITY, stream)) {
                    return false
                }
                stream.flush()
            }

            if (!tempFile.renameTo(outputFile)) {
                if (outputFile.exists() && !outputFile.delete()) {
                    return false
                }
                if (!tempFile.renameTo(outputFile)) {
                    return false
                }
            }
            tempFile = null
            true
        } catch (_: OutOfMemoryError) {
            false
        } catch (_: Exception) {
            false
        } finally {
            deleteFileQuietly(tempFile)
            try {
                if (scaledBitmap != null && !scaledBitmap.isRecycled) {
                    scaledBitmap.recycle()
                }
            } catch (_: Exception) {
                // Ignore recycle errors.
            }
            try {
                if (decodedBitmap != null && !decodedBitmap.isRecycled) {
                    decodedBitmap.recycle()
                }
            } catch (_: Exception) {
                // Ignore recycle errors.
            }
        }
    }

    private fun deleteFileQuietly(file: File?) {
        if (file == null) return
        try {
            if (file.exists()) {
                file.delete()
            }
        } catch (_: Exception) {
            // Ignore cleanup failure.
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED

        when (requestCode) {
            REQ_SMS_PERMISSION -> {
                pendingSmsResult?.success(granted)
                pendingSmsResult = null
            }

            REQ_NOTIFICATION_PERMISSION -> {
                pendingNotificationResult?.success(granted)
                pendingNotificationResult = null
            }

            REQ_LOCAL_NETWORK_PERMISSION -> {
                pendingLocalNetworkResult?.success(granted)
                pendingLocalNetworkResult = null
            }
        }
    }

    private fun isSmsPermissionGranted(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECEIVE_SMS) ==
            PackageManager.PERMISSION_GRANTED

    private fun isNotificationPermissionGranted(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            NotificationManagerCompat.from(this).areNotificationsEnabled()
        }

    private fun isNotificationListenerEnabled(): Boolean {
        val enabledListeners = Settings.Secure.getString(
            contentResolver,
            "enabled_notification_listeners"
        ) ?: return false

        return enabledListeners.split(':')
            .mapNotNull { ComponentName.unflattenFromString(it.trim()) }
            .any { it.packageName == packageName }
    }

    private fun canScheduleExactAlarms(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val alarmManager = getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            alarmManager?.canScheduleExactAlarms() ?: false
        } else {
            true
        }

    private fun openAppSettings(): Boolean =
        startActivitySafely(
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", packageName, null)
            )
        )

    private fun captureWidgetRoute(intent: Intent?, emitIfReady: Boolean) {
        val route = extractWidgetRoute(intent) ?: return
        intent?.removeExtra(WhatMashSummaryWidgetProvider.EXTRA_ROUTE)
        if (emitIfReady) {
            val sink = navEventSink
            if (sink != null) {
                mainHandler.post {
                    try {
                        sink.success(route)
                    } catch (_: Exception) {
                        pendingInitialRoute = route
                    }
                }
                return
            }
        }
        pendingInitialRoute = route
    }

    private fun extractWidgetRoute(intent: Intent?): String? {
        if (intent == null) return null
        if (intent.action != WhatMashSummaryWidgetProvider.ACTION_WIDGET_NAVIGATE) {
            return null
        }
        val route = intent.getStringExtra(WhatMashSummaryWidgetProvider.EXTRA_ROUTE)
            ?.trim()
            ?: return null
        return if (route in ALLOWED_WIDGET_ROUTES) route else null
    }

    private fun startActivitySafely(intent: Intent): Boolean =
        try {
            startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }

    companion object {
        private const val METHOD_CHANNEL = "com.whatmash.app/native"
        private const val EVENT_CHANNEL = "com.whatmash.app/bank_events"
        private const val EVENT_CHANNEL_NAV = "com.whatmash.app/navigation"
        private const val EVENT_CHANNEL_UPDATE = "com.whatmash.app/update_events"

        private val ALLOWED_WIDGET_ROUTES = setOf(
            "/",
            "/income",
            "/expenses",
            "/subscriptions"
        )

        private const val REQ_SMS_PERMISSION = 4101
        private const val REQ_NOTIFICATION_PERMISSION = 4102
        private const val REQ_LOCAL_NETWORK_PERMISSION = 4103
        private const val REQ_CAPTURE_RECEIPT_PHOTO = 4104

        private const val DEFAULT_THUMBNAIL_MAX_DIM = 320
        private const val MIN_THUMBNAIL_MAX_DIM = 64
        private const val MAX_THUMBNAIL_MAX_DIM = 1024
        private const val THUMBNAIL_JPEG_QUALITY = 80

        private val mainHandler = Handler(Looper.getMainLooper())

        @Volatile
        private var eventSink: EventChannel.EventSink? = null

        @Volatile
        private var navEventSink: EventChannel.EventSink? = null

        @Volatile
        private var updateEventSink: EventChannel.EventSink? = null

        @Volatile
        private var pendingInitialRoute: String? = null

        fun emitLiveBankEvent(event: Map<String, Any?>) {
            mainHandler.post {
                try {
                    eventSink?.success(event)
                } catch (_: Exception) {
                    // Ignore transient sink errors if Flutter engine is detaching.
                }
            }
        }

        private const val MAX_PENDING_UPDATE_EVENTS = 20
        private val pendingUpdateEventsLock = Any()
        private val pendingUpdateEvents = ArrayDeque<Map<String, Any?>>()

        private fun enqueuePendingUpdateEvent(event: Map<String, Any?>) {
            synchronized(pendingUpdateEventsLock) {
                while (pendingUpdateEvents.size >= MAX_PENDING_UPDATE_EVENTS) {
                    pendingUpdateEvents.removeFirst()
                }
                pendingUpdateEvents.addLast(event)
            }
        }

        private fun drainPendingUpdateEvents(): List<Map<String, Any?>> {
            synchronized(pendingUpdateEventsLock) {
                if (pendingUpdateEvents.isEmpty()) return emptyList()
                val copy = ArrayList<Map<String, Any?>>(pendingUpdateEvents)
                pendingUpdateEvents.clear()
                return copy
            }
        }

        fun emitUpdateEvent(event: Map<String, Any?>) {
            if (updateEventSink == null) {
                enqueuePendingUpdateEvent(event)
                return
            }
            mainHandler.post {
                val activeSink = updateEventSink
                if (activeSink == null) {
                    enqueuePendingUpdateEvent(event)
                    return@post
                }
                try {
                    activeSink.success(event)
                } catch (_: Exception) {
                    enqueuePendingUpdateEvent(event)
                }
            }
        }
    }
}
