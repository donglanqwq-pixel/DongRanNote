import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseSigningFile = rootProject.file("key.properties")
val releaseSigning = Properties()
if (releaseSigningFile.isFile) {
    releaseSigningFile.inputStream().use(releaseSigning::load)
    for (property in listOf("storeFile", "storePassword", "keyAlias", "keyPassword")) {
        require(!releaseSigning.getProperty(property).isNullOrBlank()) {
            "android/key.properties is missing required signing property: $property"
        }
    }
    require(rootProject.file(releaseSigning.getProperty("storeFile")).isFile) {
        "The release signing keystore does not exist; check storeFile in android/key.properties"
    }
} else {
    logger.lifecycle("Android release uses DEVELOPMENT signing. Configure android/key.properties for production signing.")
}

// Opt-in emulator acceptance keeps its app, trust anchors and SDK ABI separate
// from ordinary debug/release builds.
val sdkAcceptance = providers.gradleProperty("noteSdkAcceptance").orNull == "true"
val acceptanceSdk = providers.gradleProperty("noteSdkAcceptanceSdkAar").orNull
val acceptanceRes = providers.gradleProperty("noteSdkAcceptanceResDir").orNull
if (sdkAcceptance) {
    require(gradle.startParameter.taskNames.all { !it.contains("Release", ignoreCase = true) }) {
        "SDK acceptance configuration is debug-only"
    }
    require(!acceptanceSdk.isNullOrBlank() && file(acceptanceSdk).isFile)
    require(!acceptanceRes.isNullOrBlank() && file(acceptanceRes).isDirectory)
}

dependencies {
    implementation(files(if (sdkAcceptance) acceptanceSdk!! else "../../third_party/globalsend_sdk/android/globalsend_connected_provider.aar"))
    testImplementation("junit:junit:4.13.2")
}

android {
    namespace = "com.donglan.dongrannote"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    packaging {
        jniLibs {
            // Directly distributed APKs have a 25 MB budget. Compress the
            // Flutter/PDFium libraries in the APK; Android extracts them at install.
            useLegacyPackaging = true
        }
    }

    buildFeatures { buildConfig = true }
    defaultConfig {
        buildConfigField("String", "DAILY_GS_SIGNER", "\"\"")
        applicationId = if (sdkAcceptance) "com.donglan.dongrannote.sdkacceptance" else "com.donglan.dongrannote"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        testInstrumentationRunner = "com.donglan.dongrannote.DragPipeInstrumentation"
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseSigningFile.isFile) {
            create("release") {
                storeFile = rootProject.file(releaseSigning.getProperty("storeFile"))
                storePassword = releaseSigning.getProperty("storePassword")
                keyAlias = releaseSigning.getProperty("keyAlias")
                keyPassword = releaseSigning.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // The personal build and installed GS share a verified local signer.
            // Never add this development certificate to distribution or test builds.
            val dailyGsSigner = if (!releaseSigningFile.isFile && !sdkAcceptance)
                "3f64d76960de8f2ee9705c2abd44f0d321851fda7edf9c6bc85d02f75b876770" else ""
            buildConfigField("String", "DAILY_GS_SIGNER", "\"${dailyGsSigner}\"")
            signingConfig = signingConfigs.getByName(if (releaseSigningFile.isFile) "release" else "debug")
        }
    }
    if (sdkAcceptance) {
        sourceSets.getByName("debug") {
            manifest.srcFile("src/sdkAcceptance/AndroidManifest.xml")
            java.srcDir("src/sdkAcceptance/kotlin")
            res.srcDir(acceptanceRes!!)
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
