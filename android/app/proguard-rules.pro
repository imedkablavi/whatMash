# WhatMash ProGuard / R8 Rules

# Keep generic type signatures and runtime annotations
-keepattributes Signature
-keepattributes *Annotation*
-keepattributes EnclosingMethod
-keepattributes InnerClasses

# WhatMash native layer
-keep class com.whatmash.app.** { *; }
-keep class com.whatmash.app.WhatMashSummaryWidgetProvider { *; }
-keep class com.whatmash.app.WidgetSnapshotStorage { *; }
-keep class com.whatmash.app.WidgetSnapshot { *; }
-keep class com.whatmash.app.LanDiscoveryManager { *; }
-keep class com.whatmash.app.ApkInstallerManager { *; }
-keep class com.whatmash.app.UpdateInstallResultReceiver { *; }

# Keep Android component subclasses explicitly
-keep public class * extends android.service.notification.NotificationListenerService { *; }
-keep public class * extends android.content.BroadcastReceiver { *; }
-keep public class * extends android.appwidget.AppWidgetProvider { *; }

# Flutter embedding & plugins
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Biometric / local_auth
-keep class androidx.biometric.** { *; }

# flutter_local_notifications (including scheduled notification serialization models)
-keep class com.dexterous.flutterlocalnotifications.** { *; }
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken

# SQLite & Drift
-keep class org.sqlite.** { *; }
-keep class com.simolus3.drift.** { *; }
-keep class eu.simonbinder.sqlite3_flutter_libs.** { *; }

# Flutter Play Store deferred components are unused in this offline standalone APK
-dontwarn com.google.android.play.core.**
