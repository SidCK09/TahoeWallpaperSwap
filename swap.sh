#!/bin/zsh
# TahoeWallpaperSwap — make any video a valid macOS Tahoe aerial wallpaper.
# https://github.com/SidCK09/TahoeWallpaperSwap   (MIT)
set -euo pipefail

HERE="${0:A:h}"
AERIALS="$HOME/Library/Application Support/com.apple.wallpaper/aerials"
VIDEOS="$AERIALS/videos"
STILLCACHE="$HOME/Library/Containers/com.apple.wallpaper.agent/Data/Library/Caches/com.apple.wallpaper.caches/extension-com.apple.wallpaper.extension.aerials"
BACKUPS="$HERE/backups"

usage() {
  cat <<EOF
usage:
  ./swap.sh <input-video> [--out out.mov] [--duration SEC] [--x265]
            [--install <UUID.mov>]
  ./swap.sh --list                 list cached aerials with human names
  ./swap.sh --verify <file.mov>    check a file meets every requirement
  ./swap.sh --restore <UUID.mov>   put the original Apple aerial back

Convert a video into an aerial-compatible .mov (and optionally swap it in).
The original aerial is backed up to ./backups/ before any swap.
EOF
  exit 1
}

need() { command -v "$1" >/dev/null || { echo "missing: $1  ($2)"; exit 1; }; }

compile_applemux() {
  if [[ ! -x "$HERE/tools/applemux" ]]; then
    echo "· compiling AVFoundation remuxer (first run)"
    need swiftc "install Xcode Command Line Tools: xcode-select --install"
    swiftc -O -o "$HERE/tools/applemux" "$HERE/tools/applemux.swift"
  fi
}

list_aerials() {
  python3 - <<'PY'
import json, os, subprocess
base = os.path.expanduser("~/Library/Application Support/com.apple.wallpaper/aerials")
vids = os.path.join(base, "videos")
if not os.path.isdir(vids) or not os.listdir(vids):
    print("No cached aerials. Open System Settings → Wallpaper and select an aerial so it downloads.")
    raise SystemExit
try:
    entries = json.load(open(os.path.join(base, "manifest/entries.json")))["assets"]
    byid = {a["id"].upper(): a for a in entries}
    loc = json.loads(subprocess.run(
        ["plutil", "-convert", "json", "-o", "-",
         os.path.join(base, "manifest/TVIdleScreenStrings.bundle/Contents/Resources/Localizable.nocache.loctable")],
        capture_output=True, text=True).stdout)
    strings = loc.get("en", {}) or next(iter(loc.values()), {})
except Exception:
    byid, strings = {}, {}
rows = []
for f in os.listdir(vids):
    if not f.endswith(".mov"): continue
    a = byid.get(f[:-4].upper(), {})
    name = strings.get(a.get("localizedNameKey", ""), a.get("accessibilityLabel", "?"))
    st = os.stat(os.path.join(vids, f))
    rows.append((name, f, st.st_size/1e6))
for name, f, mb in sorted(rows):
    print(f"{name:34} {mb:6.0f} MB   {f}")
PY
}

verify_file() {
  local f="$1"
  echo "── verifying $f"
  ffprobe -v error -show_entries stream=codec_name,codec_tag_string,width,height,pix_fmt,r_frame_rate -of default=nw=1 "$f"
  python3 - "$f" <<'PY'
import struct, sys
def atoms(buf, s, e):
    o = s
    while o < e - 8:
        sz, typ = struct.unpack(">I4s", buf[o:o+8]); h = 8
        if sz == 1: sz = struct.unpack(">Q", buf[o+8:o+16])[0]; h = 16
        if sz < 8: break
        yield typ, o, sz, h; o += sz
data = open(sys.argv[1], "rb").read()
found = []
def rec(s, e):
    for t, o, sz, h in atoms(data, s, e):
        found.append(t)
        if t in (b"moov", b"trak", b"mdia", b"minf", b"stbl"): rec(o+h, o+sz)
rec(0, len(data))
ok = found.count(b"sgpd") >= 2 and found.count(b"sbgp") >= 2
print("temporal-scalability graft:", "PRESENT ✅" if ok else "MISSING ❌  (file will black-screen)")
PY
  ffmpeg -v error -i "$f" -f null - && echo "decode: clean ✅"
}

restore_original() {
  local uuid="$1"
  [[ -f "$BACKUPS/$uuid" ]] || { echo "no backup at $BACKUPS/$uuid"; exit 1; }
  cp "$BACKUPS/$uuid" "$VIDEOS/$uuid"
  chmod 600 "$VIDEOS/$uuid"
  rm -f "$STILLCACHE"/*.bmp 2>/dev/null || true
  killall WallpaperAerialsExtension WallpaperAgent 2>/dev/null || true
  echo "restored $uuid — reselect the wallpaper in System Settings."
}

# ─── arg parsing ──────────────────────────────────────────────────────────────
[[ $# -ge 1 ]] || usage
case "$1" in
  --list)    list_aerials; exit 0 ;;
  --verify)  [[ $# -eq 2 ]] || usage; verify_file "$2"; exit 0 ;;
  --restore) [[ $# -eq 2 ]] || usage; restore_original "$2"; exit 0 ;;
esac

INPUT="$1"; shift
OUT=""; DURATION=""; INSTALL=""; USE_X265=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="$2"; shift 2 ;;
    --duration) DURATION="$2"; shift 2 ;;
    --install) INSTALL="$2"; shift 2 ;;
    --x265) USE_X265=1; shift ;;
    *) usage ;;
  esac
done
[[ -f "$INPUT" ]] || { echo "no such file: $INPUT"; exit 1; }
[[ -n "$OUT" ]] || OUT="${INPUT:t:r}-aerial.mov"

need ffmpeg "brew install ffmpeg"; need ffprobe "brew install ffmpeg"
compile_applemux

# HDR warning
TRC=$(ffprobe -v error -select_streams v:0 -show_entries stream=color_transfer -of default=nw=1:nk=1 "$INPUT" || true)
[[ "$TRC" == "smpte2084" || "$TRC" == "arib-std-b67" ]] && \
  echo "⚠ HDR source detected — colors may look off. Consider converting to SDR first."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "── encoding (4K crop-to-fill, 60 fps, 1 s closed GOP, no audio)"
DUR_ARGS=(); [[ -n "$DURATION" ]] && DUR_ARGS=(-t "$DURATION")
VF="scale=3840:2160:force_original_aspect_ratio=increase,crop=3840:2160,fps=60"
if [[ $USE_X265 -eq 1 ]]; then
  ENC=(-c:v libx265 -preset medium -crf 18 -x265-params "keyint=60:min-keyint=60:scenecut=0:open-gop=0")
else
  ENC=(-c:v hevc_videotoolbox -b:v 10M -g 60)
fi
ffmpeg -hide_banner -loglevel error -y -i "$INPUT" "${DUR_ARGS[@]}" -an \
  -vf "$VF" "${ENC[@]}" -pix_fmt yuv420p -profile:v main -tag:v hvc1 \
  -color_primaries bt709 -color_trc bt709 -colorspace bt709 -color_range tv \
  "$TMP/enc.mov"

echo "── remuxing through AVFoundation"
"$HERE/tools/applemux" "$TMP/enc.mov" "$TMP/mux.mov" pass

echo "── grafting temporal-scalability metadata"
DONOR=""
for f in "$VIDEOS"/*.mov(N); do
  if python3 "$HERE/tools/tscl_patch.py" "$TMP/mux.mov" "$f" "$OUT" 2>/dev/null; then DONOR="$f"; break; fi
done
[[ -n "$DONOR" ]] || { echo "no genuine Apple aerial found to donate metadata — download one via System Settings → Wallpaper first"; exit 1; }
echo "   donor: ${DONOR:t}"

verify_file "$OUT"

if [[ -n "$INSTALL" ]]; then
  TARGET="$VIDEOS/$INSTALL"
  [[ -f "$TARGET" ]] || { echo "no aerial named $INSTALL (see --list)"; exit 1; }
  mkdir -p "$BACKUPS"
  if [[ ! -f "$BACKUPS/$INSTALL" ]]; then
    echo "── backing up original → backups/$INSTALL"
    cp -p "$TARGET" "$BACKUPS/$INSTALL"
  else
    echo "── backup already exists, not overwriting it"
  fi
  cp "$OUT" "$TARGET"
  chmod 600 "$TARGET"
  rm -f "$STILLCACHE"/*.bmp 2>/dev/null || true
  killall WallpaperAerialsExtension WallpaperAgent 2>/dev/null || true
  echo
  echo "✅ installed over $INSTALL"
  echo "   Now: System Settings → Wallpaper → click another wallpaper → reselect this one."
else
  echo
  echo "✅ $OUT is ready. Install it with:"
  echo "   ./swap.sh <same input> --install <UUID.mov>   (see --list)"
fi
