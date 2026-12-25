# Spark for Android

Kotlin and Jetpack Compose. The plan and what is still missing: `docs/产品规格/安卓开发方案.md`.

- `core`: a pure JVM module with everything that needs no Android: the local library, clipping, highlights, search, pairing. It follows `clients/apple/Shared/Sources/SparkMobile` and shares its article samples.
- `app`: the screens, the web page reader, the share sheet and the key store. `res/raw/article.js` and `extract.js` are copies of the scripts in `WebCapture.swift`; `CaptureScriptTest` fails when they differ.

## Build and test

JDK 21 and the Android SDK (platform 36, build tools 36.0.0). Write its folder into `local.properties` as `sdk.dir=…`, which stays out of the repository.

```
./gradlew :core:test                    # no Android needed
./gradlew :app:testDebugUnitTest        # the real screens, with Robolectric
./gradlew :app:connectedDebugAndroidTest # needs an emulator or a phone
./gradlew :app:assembleDebug
```

`tools/check-core-api.py $ANDROID_HOME` lists what `core` uses of Java that Android 8 does not have. Its tests run on a computer and cannot tell.

`SPARK_SHOTS=/some/folder` before the screen tests leaves a picture of every step there. Robolectric has no web view, so clipping a real page, selecting words by finger and coming back after the system ended the app have to be tried on an emulator or a phone.

## Signing a release

The key stays outside the repository. Losing it means that a new version can no longer be installed over the old one, which would cost the library on the phone.

```
keytool -genkeypair -v -keystore ~/spark-android.jks -alias spark -keyalg RSA -keysize 4096 -validity 10000
```

Then write `signing.properties` beside this file, which git ignores:

```
storeFile=/absolute/path/spark-android.jks
storePassword=…
keyAlias=spark
keyPassword=…
```

`./gradlew :app:assembleRelease` signs with it. Without that file the package is unsigned.
