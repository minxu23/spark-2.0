import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Pairing, reading and article text. Nothing here needs Android, so its tests run on any computer.
plugins {
    id("org.jetbrains.kotlin.jvm")
    id("org.jetbrains.kotlin.plugin.serialization")
}

kotlin { compilerOptions { jvmTarget = JvmTarget.JVM_17 } }
java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

// The article samples also run on a device, because Android has its own regular expressions.
sourceSets.test { kotlin.srcDir("src/sharedTest/kotlin") }

dependencies {
    api("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    implementation("com.squareup.okhttp3:okhttp:5.3.2")
    implementation("org.commonmark:commonmark:0.27.0")
    implementation("org.commonmark:commonmark-ext-autolink:0.27.0")
    implementation("org.commonmark:commonmark-ext-gfm-strikethrough:0.27.0")
    testImplementation("junit:junit:4.13.2")
    // Host regressions use the same kind of Chinese word dictionary as the Android system.
    testImplementation("com.ibm.icu:icu4j:77.1")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
}

tasks.test {
    // Folders of the library have Chinese names, which Java cannot write where no language is set.
    environment("LC_ALL", "C.UTF-8")
    val samples = rootDir.resolve("../../contracts/formats/mobile-samples.json")
    val questions = rootDir.resolve("../apple/Shared/Tests/SparkMobileTests/Fixtures/discuss_query_cases.json")
    val investment = rootDir.resolve("../../contracts/schemas/investment")
    inputs.files(samples, samples.resolveSibling("sync-cases.json"), questions, investment.resolve("records.json"), investment.resolve("samples.json"))
    inputs.files(samples.resolveSibling("batch-task.json"), samples.resolveSibling("noteworthy.json"), samples.resolveSibling("research-task.json"))
    systemProperty("spark.investment", investment.path)
    systemProperty("spark.questions", questions.path)
    systemProperty("spark.samples", samples.path)
    // The file that tools/pairing-live.py writes. Without it the test over a real connection is skipped.
    val live = providers.environmentVariable("SPARK_PAIRING_LIVE").orNull
    if (live != null) {
        systemProperty("spark.live", live)
        outputs.upToDateWhen { false }
    }
}
