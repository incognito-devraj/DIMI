# Android release process

DIMI's in-app updater reads the latest **published GitHub Release** from
`incognito-devraj/DIMI`. It compares the release tag with the installed app
version and downloads the release asset whose exact filename is `DIMI.apk`.
Uploading an APK to a draft release, attaching a differently named file, or
publishing a tag that is not newer will not deliver an update through the app.

## Before building

1. Merge the intended source branch into `main` and build from `main`.
2. Increase both parts of `pubspec.yaml`'s version. Android needs a strictly
   greater `versionCode`; the updater needs a greater semantic `versionName`.
   For example, `2.2.0+40` becomes `2.2.1+41`.
3. Update `CHANGELOG.md` with the user-visible changes and install instructions.
4. Supply `.env.json` as Flutter dart-defines. It must contain
   `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY`.
5. Keep `android/app/google-services.json` configured for application ID
   `com.dimi.dimi_app`. This enables Firebase/FCM client configuration.
6. Sign with the existing release keystore configured in the ignored
   `android/key.properties`. Do not replace or regenerate this key: Android
   requires the APK signature to match installed copies for in-place updates.

## Build and verify

Use the project's configured Flutter SDK and a supported Java runtime:

```powershell
$env:JAVA_HOME = 'D:\DIMI-Dev\Java\temurin21\jdk-21.0.13.1+2'
flutter build apk --release --dart-define-from-file=.env.json
```

The output is `build/app/outputs/apk/release/DIMI.apk`. Check
`build/app/outputs/apk/release/output-metadata.json` for the intended version
name, version code, and application ID. Verify the signing certificate against
the current published `DIMI.apk` with Android `apksigner verify --print-certs`.
Confirm `google-services.json` has the same Android package, and confirm the
Supabase values are present in the build invocation. Never print or commit the
publishable key, Google client secrets, keystore, or `key.properties`.

## Publish

1. Commit and push the release source and changelog to `main`.
2. Create a GitHub Release tagged `v<versionName>` from that commit.
3. Attach `build/app/outputs/apk/release/DIMI.apk` with the exact asset name
   `DIMI.apk`.
4. Publish the release (it must not remain a draft or prerelease).
5. Verify `https://api.github.com/repos/incognito-devraj/DIMI/releases/latest`
   returns the new tag and a `DIMI.apk` asset. This is the endpoint the app's
   updater checks.

Existing installations check the latest release, download the APK in-app, and
ask Android to confirm installation. Test an update over an existing install
to confirm the package ID and signing certificate are accepted.
