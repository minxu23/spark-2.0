import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

// The signing key lives outside the repository. README.md says how to make it.
val signing = rootProject.file("signing.properties").takeIf { it.exists() }
    ?.let { file -> Properties().apply { file.inputStream().use(::load) } }

android {
    namespace = "dev.sparkcloud.spark2"
    compileSdk = 36
    buildToolsVersion = "36.0.0"

    defaultConfig {
        // Installs beside Spark 1.0.
        applicationId = "dev.sparkcloud.spark2.beta"
        minSdk = 26
        targetSdk = 36
        versionCode = 18
        versionName = "2.0 Beta 97"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    if (signing != null) {
        signingConfigs.create("trial") {
            storeFile = file(signing.getProperty("storeFile"))
            storePassword = signing.getProperty("storePassword")
            keyAlias = signing.getProperty("keyAlias")
            keyPassword = signing.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("trial")
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // PDFBox brings a library for keys, whose tables for newer methods no PDF uses. They are half as large as Spark itself.
    packaging.resources.excludes += "org/bouncycastle/pqc/**"

    testOptions.unitTests.isIncludeAndroidResources = true
    // Folders of the library have Chinese names, which Java cannot write where no language is set.
    testOptions.unitTests.all {
        it.environment("LC_ALL", "C.UTF-8")
        // All screen tests run in one process, which the default heap does not hold.
        it.maxHeapSize = "2g"
    }

    // The fonts are read where they lie in the package. Unpacked into memory, the first article would wait for them.
    androidResources.noCompress += listOf("ttf", "otf")

    // The article samples run on a device too, because Android has its own regular expressions.
    sourceSets["androidTest"].kotlin.srcDir("../core/src/sharedTest/kotlin")
    sourceSets["androidTest"].assets.srcDir("../../../contracts/formats")
}

// Formulas are drawn by the same KaTeX as on the Mac and the iPhone, and articles can use the same fonts.
abstract class CopyShared : DefaultTask() {
    @get:InputFiles abstract val files: ConfigurableFileCollection
    @get:OutputDirectory abstract val folder: DirectoryProperty

    @TaskAction fun copy() = files.forEach { it.copyTo(folder.file(it.name).get().asFile, overwrite = true) }
}

val copyMath by tasks.registering(CopyShared::class) {
    files.from(listOf("math.css", "math.js", "LICENSES.txt").map { "../../apple/macOS/Sources/SparkMac/ReaderAssets/$it" })
    folder.set(layout.buildDirectory.dir("math"))
}
androidComponents.onVariants { it.sources.assets?.addGeneratedSourceDirectory(copyMath, CopyShared::folder) }

val copyFonts by tasks.registering(CopyShared::class) {
    files.from(listOf("LXGWWenKai-Regular.ttf", "SourceHanSansCN-Medium.otf", "OFL.txt").map { "../../apple/macOS/Sources/SparkMac/Fonts/$it" })
    folder.set(layout.buildDirectory.dir("fonts"))
}
androidComponents.onVariants { it.sources.assets?.addGeneratedSourceDirectory(copyFonts, CopyShared::folder) }

kotlin { compilerOptions { jvmTarget = JvmTarget.JVM_17 } }

dependencies {
    implementation(project(":core"))
    implementation(platform("androidx.compose:compose-bom:2026.01.01"))
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.12.4")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.10.0")
    implementation("androidx.camera:camera-camera2:1.5.3")
    implementation("androidx.camera:camera-lifecycle:1.5.3")
    implementation("androidx.camera:camera-view:1.5.3")
    implementation("androidx.webkit:webkit:1.14.0")
    // Says how a phone that folds is held.
    implementation("androidx.window:window:1.5.1")
    implementation("com.google.zxing:core:3.5.4")
    // Takes the words out of a PDF. Android itself does that only since version 15.
    implementation("com.tom-roush:pdfbox-android:2.0.27.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("androidx.window:window-testing:1.5.1")
    testImplementation("org.robolectric:robolectric:4.16")
    testImplementation("androidx.test.ext:junit:1.3.0")
    testImplementation(platform("androidx.compose:compose-bom:2026.01.01"))
    testImplementation("androidx.compose.ui:ui-test-junit4")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
}
