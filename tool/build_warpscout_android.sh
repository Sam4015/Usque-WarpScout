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
# Only MASQUE Scan may accept an account without unrelated WireGuard keys.
# Keep upstream account validation for every other operation.
python3 - "$work/source/internal/warpscout/mobile_backend.go" <<'PY'
import pathlib
import sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
start = s.index("func (b *MobileBackend) Scan(")
end = s.index("func interruptedScanReport(", start)
body = s[start:end]
old = "a, err := mobileAccount(input)"
assert body.count(old) == 1
body = body.replace(old, """a, err := mobileAccount(input)
	if err != nil && (scan.Protocol == core.ProtocolMASQUEH3 || scan.Protocol == core.ProtocolMASQUEH2) && scan.ThroughEndpoint == "" {
		var m account
		if json.Unmarshal([]byte(input.RawJSON), &m) == nil && m.Masque != nil &&
			m.Masque.PrivateKey != "" && m.Masque.PeerPublicKey != "" &&
			m.PrivateKey == "" && m.PeerPublicKey == "" && m.Outer == nil {
			a, err = m, nil
		}
	}""")
p.write_text(s[:start] + body + s[end:])
PY
cd "$work/source"
gofmt -w internal/warpscout/mobile_backend.go
go test ./core ./mobileapi
./scripts/build-mobile.sh
destination="$root/apps/usque_gui/android/app"
mkdir -p "$destination/libs" "$destination/src/main/assets"
cp android/app/libs/warpscout.aar "$destination/libs/warpscout.aar"
cp LICENSE "$destination/src/main/assets/warpscout-LICENSE.txt"
echo "WarpScout AAR built from $revision"
