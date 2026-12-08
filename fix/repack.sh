#!/usr/bin/env bash
# Rebuild the upstream Snoozy APK with a replaced assets/index.html.
#
#   ./repack.sh <upstream.apk> [--html fixed|original] [--debug] [--videos DIR] [--unsigned] [-o out.apk]
#
#   --html fixed     (default) use fix/index.html (the flicker fix)
#   --html original  keep the upstream page (useful with --debug to confirm the diagnosis)
#   --debug          inject fix/debug-probe.html (on-screen counters + "[snoozy]" logcat lines)
#   --videos DIR     replace assets/videos/*.webm with the clips in DIR (e.g. from reencode.sh)
#   --unsigned       stop after rebuilding the zip (no zipalign/apksigner needed)
#
# Needs: unzip, zip, and (unless --unsigned) zipalign + apksigner from Android SDK
# build-tools, plus keytool (any JDK). On macOS with Android Studio installed:
#   export PATH="$HOME/Library/Android/sdk/build-tools/$(ls $HOME/Library/Android/sdk/build-tools | tail -1):$PATH"
#
# The result is signed with a local key (~/.snoozy/debug.keystore), NOT the upstream key,
# so the original app must be uninstalled first (adb uninstall com.overdevs.snoozy).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
apk="" html="fixed" debug=0 unsigned=0 out="" videos=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --html) html="$2"; shift 2 ;;
    --debug) debug=1; shift ;;
    --unsigned) unsigned=1; shift ;;
    --videos) videos="$2"; shift 2 ;;
    -o) out="$2"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) apk="$1"; shift ;;
  esac
done
[[ -f "$apk" ]] || { echo "usage: $0 <upstream.apk> [--html fixed|original] [--debug] [--videos DIR] [--unsigned] [-o out.apk]" >&2; exit 1; }
case "$html" in
  fixed) src="$here/index.html" ;;
  original) src="$here/index.original.html" ;;
  *) echo "--html must be 'fixed' or 'original'" >&2; exit 1 ;;
esac
suffix="$html"; [[ -n "$videos" ]] && suffix="$suffix-intra"; [[ $debug == 1 ]] && suffix="$suffix-debug"
out="${out:-snoozy-$suffix.apk}"

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/stage/assets"

# 1. Build the page.
if [[ $debug == 1 ]]; then
  python3 - "$src" "$here/debug-probe.html" "$work/stage/assets/index.html" <<'PY'
import sys
page, probe, dst = (open(sys.argv[1]).read(), open(sys.argv[2]).read(), sys.argv[3])
assert '</head>' in page
open(dst, 'w').write(page.replace('</head>', probe + '\n</head>', 1))
PY
else
  cp "$src" "$work/stage/assets/index.html"
fi

# 2. Swap it into a copy of the APK and drop the old v1 signature files.
cp "$apk" "$work/unsigned.apk"
zip -q -d "$work/unsigned.apk" 'META-INF/CERT.SF' 'META-INF/CERT.RSA' 'META-INF/MANIFEST.MF' >/dev/null 2>&1 || true
(cd "$work/stage" && zip -q -X "$work/unsigned.apk" assets/index.html)
if [[ -n "$videos" ]]; then
  # replace clips 1:1 by name; keep them STORED (uncompressed) like the originals
  mkdir -p "$work/stage/assets/videos"
  n=0
  for f in $(unzip -Z1 "$work/unsigned.apk" 'assets/videos/*.webm'); do
    b="$(basename "$f")"
    [[ -f "$videos/$b" ]] || { echo "missing $b in $videos" >&2; exit 1; }
    cp "$videos/$b" "$work/stage/assets/videos/$b"; n=$((n+1))
  done
  (cd "$work/stage" && zip -q -X -0 "$work/unsigned.apk" assets/videos/*.webm)
  echo "replaced $n clips"
fi
unzip -p "$work/unsigned.apk" assets/index.html | cmp -s - "$work/stage/assets/index.html" \
  || { echo "index.html replacement failed" >&2; exit 1; }

if [[ $unsigned == 1 ]]; then
  cp "$work/unsigned.apk" "$out"; echo "wrote unsigned $out"; exit 0
fi

# 3. Align + sign.
for t in zipalign apksigner keytool; do
  command -v "$t" >/dev/null || { echo "missing '$t' (Android SDK build-tools / JDK) - see header of $0" >&2; exit 1; }
done
ks="$HOME/.snoozy/debug.keystore"
if [[ ! -f "$ks" ]]; then
  mkdir -p "$(dirname "$ks")"
  keytool -genkeypair -keystore "$ks" -storepass android -keypass android -alias snoozy \
    -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Snoozy local build" >/dev/null
fi
zipalign -p -f 4 "$work/unsigned.apk" "$work/aligned.apk"
apksigner sign --ks "$ks" --ks-pass pass:android --ks-key-alias snoozy --out "$out" "$work/aligned.apk"
apksigner verify "$out"
echo "wrote $out"
echo "install: adb uninstall com.overdevs.snoozy && adb install $out"
echo "then re-run: adb shell settings put secure screensaver_components com.overdevs.snoozy/.SnoozyDreamService"
