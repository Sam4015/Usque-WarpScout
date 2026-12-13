#!/usr/bin/env bash
# Build the optional scanner from the audited, pinned upstream revision.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
revision=bb1e46fd4d9add2cbf41c6387853c096b445c579
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git init -q "$work/source"
git -C "$work/source" fetch --depth=1 https://github.com/openwarpkit/warpscout-android.git "$revision"
git -C "$work/source" checkout --detach FETCH_HEAD
test "$(git -C "$work/source" rev-parse HEAD)" = "$revision"
# Accept MASQUE-only profiles for non-nested H2/H3, reset the per-scan
# resolver cache, and return a bounded failure category. Keep TLS pinning.
cd "$work/source"
git apply --index --unidiff-zero --check "$root/tool/warpscout_android.patch"
git apply --index --unidiff-zero "$root/tool/warpscout_android.patch"
go test ./core ./mobileapi
go test ./internal/warpscout -run '^Test(Usque|MobileScanOptions|MobileTarget|MobileResults|Telegram|SavedTelegram|RenderMasqueConf|ExpandMasquePools)'
# Upstream gomobile init installs gobind@latest. Pin both tools together.
mobile_version=v0.0.0-20260818145002-f020ddb2de58
export GOBIN="$work/bin"
export PATH="$GOBIN:$PATH"
go install "golang.org/x/mobile/cmd/gomobile@$mobile_version"
go install "golang.org/x/mobile/cmd/gobind@$mobile_version"
mkdir -p android/app/libs
gomobile bind -target=android/arm64,android/arm,android/amd64 -androidapi=26 \
  -ldflags="-X github.com/vernette/warpscout/mobileapi.coreVersion=${revision:0:7} -X github.com/vernette/warpscout/mobileapi.upstreamVersion=v0.19.0" \
  -o android/app/libs/warpscout.aar ./mobileapi
unzip -p android/app/libs/warpscout.aar classes.jar > "$work/classes.jar"
javap -classpath "$work/classes.jar" mobileapi.Mobileapi mobileapi.Listener > "$work/api.txt"
grep -Fq 'void start(java.lang.String, mobileapi.Listener)' "$work/api.txt"
grep -Fq 'void cancel()' "$work/api.txt"
grep -Fq 'void onEvent(java.lang.String)' "$work/api.txt"
for abi in arm64-v8a armeabi-v7a x86_64; do
  unzip -tq android/app/libs/warpscout.aar "jni/$abi/libgojni.so"
done
destination="$root/apps/usque_gui/android/app"
mkdir -p "$destination/libs" "$destination/src/main/assets"
cp android/app/libs/warpscout.aar "$destination/libs/warpscout.aar"
cp LICENSE "$destination/src/main/assets/warpscout-LICENSE.txt"
echo "WarpScout AAR built from $revision"
