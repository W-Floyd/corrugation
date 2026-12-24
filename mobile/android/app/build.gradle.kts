import java.net.URI
import java.security.MessageDigest

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "space.notmy.corrugation"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "space.notmy.corrugation"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            proguardFiles("proguard-rules.pro")
        }
    }

    packaging {
        // 70 MB for chips no current phone has. Without it only look-alikes are missing.
        jniLibs.excludes += listOf("armeabi-v7a", "x86", "x86_64").map { "lib/$it/libonnxruntime*.so" }
    }
}

/** Fetches a file into the app's assets: the model is too big for git. */
abstract class FetchAsset : DefaultTask() {
    @get:Input abstract val from: Property<String>
    @get:Input abstract val sha256: Property<String>
    @get:Input abstract val asset: Property<String>
    @get:OutputDirectory abstract val into: DirectoryProperty

    @TaskAction
    fun fetch() {
        val bytes = URI(from.get()).toURL().openStream().use { it.readBytes() }
        val got = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        check(got == sha256.get()) { "${from.get()} has SHA-256 $got, not ${sha256.get()}" }
        into.file(asset).get().asFile.writeBytes(bytes)
    }
}

// DINOv2 small with registers, in 8 bits. Apache 2.0.
val lookAlikeModel = tasks.register<FetchAsset>("fetchLookAlikeModel") {
    from = "https://huggingface.co/onnx-community/dinov2-with-registers-small/resolve/" +
        "ec7abea1a8757ec4f9f7b26399d31234ffaa6e6a/onnx/model_int8.onnx"
    sha256 = "d91d7a3578382f1d67d272f162603a4b5cb1caec05deacb6754fbc064a856d5b"
    asset = "lookalike.onnx"
}

androidComponents {
    onVariants { it.sources.assets?.addGeneratedSourceDirectory(lookAlikeModel, FetchAsset::into) }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    val camerax = "1.6.2"
    implementation("androidx.camera:camera-camera2:$camerax")
    implementation("androidx.camera:camera-lifecycle:$camerax")
    implementation("androidx.camera:camera-view:$camerax")
    // 3.2 needs compileSdk 37.
    implementation("io.github.zxing-cpp:android:3.1.1")
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.32.0")
    testImplementation("junit:junit:4.13.2")
}
