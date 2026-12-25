import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasKeyPropertiesFile = keystorePropertiesFile.exists()
if (hasKeyPropertiesFile) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

val requiredKeyProps = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
val hasAllReleaseProps = hasKeyPropertiesFile && requiredKeyProps.all { key ->
    !keystoreProperties.getProperty(key).isNullOrBlank()
}

android {
    namespace = "com.whatmash.app"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.whatmash.app"
        minSdk = 24
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (hasAllReleaseProps) {
                val storeFileProp = keystoreProperties.getProperty("storeFile").trim()
                val rootCandidate = rootProject.file(storeFileProp)
                storeFile = if (rootCandidate.exists()) rootCandidate else file(storeFileProp)
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            if (hasAllReleaseProps) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
}

gradle.taskGraph.whenReady {
    val isReleaseTaskRequested = allTasks.any { task ->
        val name = task.name
        name.contains("Release", ignoreCase = true) && (
            name.startsWith("assemble") ||
                name.startsWith("bundle") ||
                name.startsWith("package") ||
                name.startsWith("sign") ||
                name.startsWith("validateSigning")
            )
    }
    if (isReleaseTaskRequested) {
        if (!hasAllReleaseProps) {
            throw GradleException(
                "Release signing requires android/key.properties with storeFile, storePassword, " +
                    "keyAlias, and keyPassword. Debug signing fallback is disabled for release builds."
            )
        }
        val configuredStoreFile = android.signingConfigs.getByName("release").storeFile
        if (configuredStoreFile == null || !configuredStoreFile.exists()) {
            throw GradleException(
                "Release keystore file not found at '${configuredStoreFile?.absolutePath ?: "null"}'. " +
                    "Verify storeFile in android/key.properties."
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}
