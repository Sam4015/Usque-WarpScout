# WarpScout in Usque for Android

Usque embeds the MIT-licensed [OpenWarpKit WarpScout Android engine](https://github.com/openwarpkit/warpscout-android/commit/bb1e46fd4d9add2cbf41c6387853c096b445c579)
based on Nikita S. (@vernette)'s WARPSCOUT CLI. The Android APK contains the Go
runtime and scanner. No separate app or second WARP registration is needed.

## Find and apply an endpoint

1. Select the Consumer WARP or WARP+ profile you want to use. Disconnect the VPN.
2. Open **Profiles → Subscriptions → Scan with WarpScout**. Pick MASQUE H3 or H2
   and IPv4 or IPv6. The standard scan uses the original WarpScout MASQUE port
   selection and verifies data through each tunnel. **Extra stability check**
   enables the upstream Durable preset. The optional Telegram check runs
   through the tunnel and never filters out a working result.
   H3 uses the complete built-in set of two IPv4 or four IPv6 addresses with
   seven ports per address. H2 normally samples ten addresses. **Full WarpScout
   scan** selects the upstream Full preset with extra stability testing.
   This checks 512 addresses with seven ports each. IPv6 remains a sample.
   Under **Scan settings**, the server name (SNI) defaults to the current
   Usque profile. Choose **WarpScout** for the standalone app's default SNI.
   Both choices use WarpScout with the existing WARP account. If the standalone
   SNI yields a network failure or no tunnel, Usque retries once with the
   profile SNI. It displays the fallback and never retries a reported key
   mismatch or authentication failure. The stored SNI remains unchanged.
   The normal timeout is two seconds, with a five-second option.
3. Start the scan. Use **Stop** to cancel. A cancelled operation discards its results.
4. Results show tunnel latency, falling back to endpoint latency when necessary.
   The default order puts the lowest measured latency first. **Telegram first**
   sorts by the number of Telegram data centers that
   responded through the tunnel, then by latency. A result of 4/5 means four
   answers, even though WarpScout's all-five flag is false. A result of 0/5
   means no reply during that check. Old saved lists lack individual counts,
   so run a new scan to see them. Each IP and port pair
   is distinct. **Best port per IP** groups the display and saved list by IP.
   COLO, city and country come from the tunnel's metadata, when available.
   The flag uses the COLO country, which may differ from the exit region.
   Page through the results or search by IP, port, COLO or city.
   A single subscription holds up to 512 rows within the Android command
   size budget. Saving and applying always prioritizes the selected result.
5. Select a row and choose **Save and apply** to save the list and bind that endpoint
   and its transport to the active profile. Usque asks for confirmation if the change
   would modify an active scene. **Save list** keeps the current binding unchanged.

For a comparison with standalone WarpScout, use the same network, MASQUE
protocol, address family, preset and Telegram setting. Standalone WarpScout
defaults to AWG 3.1, which uses a different transport and endpoint pools.
An unavailable address family, a profile error and an empty result are reported
separately. After an empty scan, the reported stage describes the furthest point reached
across the attempts. A successful MASQUE handshake alone does not count as a
working tunnel. The DNS and HTTPS checks still run inside the tunnel. A key
mismatch or rejection is reported only when observed and no tunnel opened.
Raw engine errors are never copied to the Flutter channel.

The scanner runs in the foreground. An active VPN, a profile change, or leaving
the activity interrupts scanning. The stored MASQUE identity stays on the native
side of the Flutter channel. Managed Zero Trust profiles are excluded. The build
patch accepts MASQUE-only credentials just for non-nested H3 and H2 scans.
The engine's WireGuard validation is unchanged.

## Build and verification

On Linux or macOS, install Git, Python 3, Go 1.26.3, JDK 17, Android SDK 36,
NDK 29.0.14206865 and CMake 3.22.1 alongside the usual Usque build tools.
Set ANDROID_HOME and ANDROID_NDK_HOME, then run the commands below from the repository root.

```sh
bash tool/build_warpscout_android.sh
cd apps/usque_gui
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub test/warpscout_scan_codec_test.dart test/warpscout_scan_dialog_test.dart test/endpoint_subscriptions_test.dart
# Use the signing variables documented in android/app/build.gradle.kts.
flutter build apk --release --no-pub --target-platform android-arm,android-arm64,android-x64
```

The build script verifies the upstream revision, tests the mobile API, and
checks the generated Java methods and JNI entries. The AAR and upstream license
are generated files. A local build that skips the script has no embedded scanner.

On pushes to main, pull requests to main or dev, and manual Build runs,
GitHub Actions builds WarpScout in a separate job without release credentials.
The Android job checks the input digests, runs the Flutter tests and verifies
the APK signatures, ELF files, ABI coverage and bundled license. Download
`app-release.apk` from the `usque-android-apks-<commit>` artifact for a universal
test installation. Each CI build uses a temporary certificate. Protected release
builds use the release signing workflow.

For device acceptance, test each protocol on a network that supports the selected
address family. Check Stop, VPN interruption, stable result ordering, the Telegram
indicator, and the active profile's endpoint and transport after reconnecting.
