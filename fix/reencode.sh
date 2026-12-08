#!/usr/bin/env bash
# Re-encode Snoozy's VP9-alpha clips as ALL-INTRA (every frame a keyframe, colour and alpha).
#
#   ./reencode.sh <upstream.apk | dir-with-webm> <out-dir> [crf]
#
# Why: in the original clips, static parts of Snoopy are coded as "copy from the previous
# frame" (VP9 inter prediction / skip blocks). On the Shield exactly those static parts blink
# out while moving parts don't. All-intra frames never reference another frame, which takes
# that whole mechanism out of play. Output is visually lossless at the default crf (about
# 70 dB PSNR vs the originals) but roughly 2x the size (26 MB -> 54 MB for the 720p set).
#
# Needs ffmpeg built with libvpx (macOS: brew install ffmpeg). Decoding uses libvpx explicitly,
# because ffmpeg's native VP9 decoder silently drops the alpha channel.
set -euo pipefail
src="${1:?usage: $0 <upstream.apk|dir> <out-dir> [crf]}"; out="${2:?out-dir}"; crf="${3:-20}"
mkdir -p "$out"
tmp=""
if [[ -f "$src" ]]; then
  tmp="$(mktemp -d)"; trap '[[ -n "$tmp" ]] && rm -rf "$tmp"' EXIT
  unzip -q "$src" 'assets/videos/*.webm' -d "$tmp"; src="$tmp/assets/videos"
fi
jobs="$( (command -v nproc >/dev/null && nproc) || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
export out crf
ls "$src"/*.webm | xargs -P "$jobs" -I{} sh -c '
  f="{}"; n="$(basename "$f")"
  ffmpeg -nostdin -v error -y -c:v libvpx-vp9 -i "$f" \
    -c:v libvpx-vp9 -pix_fmt yuva420p -g 1 -keyint_min 1 -crf "$crf" -b:v 0 \
    -deadline good -cpu-used 2 -row-mt 1 -auto-alt-ref 0 -an "$out/$n" && echo "  $n"'
echo "wrote $(ls "$out"/*.webm | wc -l | tr -d " ") clips to $out ($(du -sh "$out" | cut -f1))"
