# Optional embedded WarpScout scanner (Android)

This integration uses the original MIT-licensed OpenWarpKit Android Go engine,
based on Nikita S. (@vernette)'s WARPSCOUT CLI. The upstream source is pinned to
[bb1e46f](https://github.com/openwarpkit/warpscout-android/commit/bb1e46fd4d9add2cbf41c6387853c096b445c579).

Build on Linux or macOS with Git, Python 3, Go 1.26.3+, JDK 17, Android SDK/NDK
and the Go Mobile prerequisites documented upstream:

```sh
bash tool/build_warpscout_android.sh
```

The generated AAR is optional for existing Android builds and is not committed.
When present, Gradle packages its Go runtime and JNI libraries. The script also
copies the upstream MIT license into the APK assets. Before distributing an APK,
review upstream dependency notices and verify native library alignment, ABI
coverage, licensing and release signing.

The native channel exposes available/start/status/cancel. Start accepts a
profile ID and H3/H2, IPv6 and Telegram options. The stored MASQUE identity is
exported in native memory only; no account JSON is sent to Flutter and no
additional WARP account is registered. An upstream compatibility patch allows
MASQUE-only identities solely in non-nested scan operations. WireGuard account
validation is unchanged.

This is a native integration stage, not a finished user-facing feature.
Build verification, UI wiring, disconnected-state enforcement, device network
tests and release packaging are still required. Scan only with the VPN
disconnected; Go sockets are not protected from an active Android VPN.
