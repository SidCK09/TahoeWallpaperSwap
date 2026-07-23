---
name: wallpaper-swap
description: Convert any video into a macOS Tahoe aerial wallpaper and install it over a built-in aerial. Use when the user wants a custom video/live wallpaper, asks to replace or swap an aerial, or provides a video file intended for the desktop/screensaver.
---

# Make a video a macOS Tahoe aerial wallpaper

You are converting a user's video so Tahoe's built-in aerial engine will play it, then
swapping it over a built-in aerial. Two things make files fail here, and both are
invisible to normal players: missing **temporal-scalability metadata** (black screen
after every screensaver exit) and **long/open GOPs** (black screen at random). The
pipeline below handles both. `TECHNICAL.md` in this repo explains why.

**Hard rules — never break these:**
- Never use sudo. Never suggest disabling SIP. Everything is in the user's Library.
- Never overwrite an existing backup in `./backups/` — it may be the only copy of the
  genuine Apple file after the first swap.
- Never skip stage 5 verification before installing. The classic silent failure is the
  codec tag reverting from `hvc1` to `hev1`.
- The user's source video is never modified.

## Stage 0 — Preflight

Check `ffmpeg`, `ffprobe`, `swiftc` exist. Missing → give the install command
(`brew install ffmpeg`, `xcode-select --install`) and stop until resolved.

Compile the remuxer if `tools/applemux` is missing or stale:
`swiftc -O -o tools/applemux tools/applemux.swift`

Confirm at least one aerial is cached in
`~/Library/Application Support/com.apple.wallpaper/aerials/videos/` — one is needed as
metadata donor and as swap target. If empty, have the user open System Settings →
Wallpaper and click an aerial so it downloads.

## Stage 1 — Probe the input, decide what actually needs fixing

`ffprobe -v error -show_streams -show_format <input>` and report a table: codec, tag,
container, resolution, aspect, fps, bit depth, color/HDR, audio, duration.

Requirements for the finished file:

| Property | Required | Notes |
|---|---|---|
| Container | `.mov` (QuickTime) | |
| Codec / tag | HEVC, tag **`hvc1`** | `hev1` renders black — always re-verify on output |
| Resolution | exactly **3840×2160** | The desktop still renders at native size and never upscales — smaller files black-screen the desktop. Upscale if needed (this is the one place upscaling is mandatory) |
| Geometry | crop to fill 16:9 | Never letterbox, never stretch |
| Frame rate | 60 fps output | |
| Keyframes | **IDR every 1 s, closed GOP** | Prevents the freeze-frame race (TECHNICAL.md) |
| Color | SDR Rec.709 | |
| Pixel format | `yuv420p` 8-bit | |
| Audio | none | |

Only fix what fails. If the input is already HEVC at spec except GOP/metadata, you still
must re-encode (GOP can't be changed losslessly) — say so honestly.

**Edge cases — handle by judgment, ask the user only when the choice is real:**
- **Portrait / non-16:9:** default is center crop-to-fill. If cropping would destroy the
  subject (e.g., tall phone video → 16:9 keeps a sliver), show the user what crop-to-fill
  means for their clip and ask: crop anyway, or pick different footage. Never pad with
  bars, never stretch.
- **HDR source** (`color_transfer` = smpte2084 / arib-std-b67): tone-map to SDR if a
  zimg-enabled ffmpeg is available (`zscale=t=linear,tonemap=hable,zscale=...` route);
  otherwise warn that colors may shift and proceed with tags forced to bt709.
- **Short clips (< ~60 s):** the engine loops fine, but flag it. If the clip's last frame
  doesn't match its first, a plain loop visibly jumps — offer a forward-reverse
  ("boomerang") build: encode forward + reversed segments and concatenate whole cycles so
  the file ends where it began. Reverse via segment-wise `-vf reverse` to bound memory.
- **Very long sources:** suggest trimming near the Apple originals' length (~4 min);
  entirely optional.
- **Screen recordings:** often huge bitrate, odd resolutions like 3064×1672, and may
  contain UI moments (cursor, Control Center, pause overlays) at the start/end — inspect
  first/last seconds visually and trim them.
- **Unusual fps** (>60 or oddball): normalize to 60. 24/25/30 → 60 via `fps=60` is fine.

## Stage 2 — Encode

Default (fast, hardware):

```
ffmpeg -y -i INPUT [-ss/-t trims] -an \
  -vf "scale=3840:2160:force_original_aspect_ratio=increase,crop=3840:2160,fps=60" \
  -c:v hevc_videotoolbox -b:v 10M -g 60 -pix_fmt yuv420p -profile:v main -tag:v hvc1 \
  -color_primaries bt709 -color_trc bt709 -colorspace bt709 -color_range tv OUT_enc.mov
```

Quality-priority alternative: `-c:v libx265 -preset medium -crf 18 -x265-params
"keyint=60:min-keyint=60:scenecut=0:open-gop=0"` (~10× slower; run in background and
report progress).

Verify GOP before continuing: keyframes must be IDR (NAL type 19/20, never 21/CRA) at
1 s spacing — `ffprobe ... packet=pts_time,flags` for spacing; `-bsf:v trace_headers`
grepping `nal_unit_type` if CRA is suspected.

## Stage 3 — Apple remux

`tools/applemux OUT_enc.mov OUT_mux.mov pass` — passthrough through AVFoundation so the
container carries Apple's sample tables (`cslg`, `sdtp`, `tapt`). Seconds, lossless.

## Stage 4 — Temporal-scalability graft

`python3 tools/tscl_patch.py OUT_mux.mov DONOR FINAL.mov` where DONOR is any **genuine**
aerial from the videos folder. If the user has swapped before, some cached files are
custom — a genuine donor has the `sgpd tscl`/`tsas` atoms, and `tscl_patch.py` fails on
files without them, so iterate candidates until one succeeds.

## Stage 5 — Verify (gate before touching the system)

All of: tag still `hvc1`; 3840×2160; `yuv420p`; 60 fps; zero audio streams; two `sgpd` +
two `sbgp` atoms present in `stbl`; full decode with zero errors
(`ffmpeg -v error -i FINAL.mov -f null -`). Anything fails → fix, re-verify. Also confirm
duration/size are sane and report the final spec as a table.

## Stage 6 — Install

1. Pick the target aerial with the user (`./swap.sh --list` maps UUID filenames to
   human names via the manifest + strings bundle).
2. Backup: if `./backups/<UUID>.mov` does not exist, `cp -p` the live file there first.
   If it exists, leave it alone.
3. `cp FINAL.mov` over the live file **under the exact original UUID filename**, then
   `chmod 600` it.
4. Clear the still cache so the desktop still regenerates:
   `rm -f ~/Library/Containers/com.apple.wallpaper.agent/Data/Library/Caches/com.apple.wallpaper.caches/extension-com.apple.wallpaper.extension.aerials/*.bmp`
5. `killall WallpaperAerialsExtension WallpaperAgent` (they respawn automatically).
6. Re-verify the *live* file still probes `hvc1` after the copy.

## Stage 7 — Hand back to the user

They must refresh manually: System Settings → Wallpaper → click a different wallpaper →
reselect the replaced one. Then have them test the full cycle: screensaver (hot corner) →
exit → the deceleration should land on a crisp still, not black.

## Troubleshooting oracle

Stream the truth instead of guessing:
`/usr/bin/log stream --level debug --predicate 'process == "WallpaperAerialsExtension"'`

| Signature in log | Meaning |
|---|---|
| `Error ... VideoSampleReadingErrors Code=4` at `.beginRampingDown` | Metadata graft missing/failed — redo stages 3–4 |
| Ramp levels switch, then **no** `enqueued <t> to still AVSBDL`, timebase stuck at rate 1.0 | Freeze-frame race lost — GOP too long or open-GOP; re-encode with 1 s IDR |
| `enqueued <t> to still AVSBDL` + `Stopped timebase` | Healthy settle |
| Black from the very start, still cache `.bmp` smaller than siblings | Resolution below 3840×2160 |

Recovery from any wedge: the stage-6 `killall`. Restore: copy `./backups/<UUID>.mov`
back over the live file, chmod 600, clear stills, killall, reselect.
