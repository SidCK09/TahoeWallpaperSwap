# How macOS Tahoe's aerial wallpapers actually work

This documents the reverse-engineering behind TahoeWallpaperSwap — done with `log stream`,
`ffprobe`/`ffmpeg -bsf:v trace_headers`, a hex editor's mindset, and a lot of failed
hypotheses. macOS 26.5.2, Apple Silicon.

## The symptom

Replace an aerial's cached `.mov` (in `~/Library/Application Support/com.apple.wallpaper/aerials/videos/`)
with a spec-matched custom video and:

- selection works, the Settings preview works, the desktop still shows
- the screensaver plays your video perfectly
- **on returning to the desktop, the wallpaper goes permanently black** — reselecting is
  dead, the preview vanishes, and only `killall WallpaperAerialsExtension WallpaperAgent`
  (or a reboot) recovers it

Matching the original's resolution, duration, frame rate (240 fps), GOP length, container
atom order, xattrs (`LastETag`), 10-bit depth — none of it helps. The failure follows the
file being *not encoded by Apple*, which smells like validation but isn't.

## The evidence trail

**1. The black screen is a runaway player, not a rejection.** With the wallpaper black,
CoreMedia logs show the video queue starved while the playback clock runs forever:

```
FigVideoQueue: 0 frames enqueued in the last 6 seconds; sbuf queue contains 0 frames
max PTS: nan ... Timebase time 296.810, rate 1.00        ← file is only 243.3 s long
```

**2. The failure fires at the "settle."** Tahoe's aerial decelerates into a still frame
when you exit the screensaver (and after the set animation). At exactly that moment:

```
Pause Called → Pause Action: Switch to .beginRampingDown
E  Error handling sample: Error Domain=WallpaperExtensionKit.VideoSampleReadingErrors Code=4.
```

No error recovery follows. The state machine wedges mid-ramp; the timebase never stops;
the layer stays flushed. That *is* the black screen.

**3. Apple's files are temporally scalable HEVC.** `ffmpeg -bsf:v trace_headers` on a
genuine aerial vs. any x265/VideoToolbox encode:

| Field | Apple | Normal encode |
|---|---|---|
| `vps_max_sub_layers_minus1` / `sps_max_sub_layers_minus1` | **4** (= 5 sub-layers) | 0 |
| NAL `nuh_temporal_id_plus1` | 1,2,3,4 across frames | all 1 |

Five nested temporal layers ≈ 15/30/60/120/240 fps subsets. And at the container level,
Apple's `stbl` carries what ffmpeg never writes:

```
sgpd grouping_type='tscl'  (5 entries — one per temporal layer)
sgpd grouping_type='tsas'  (temporal sub-layer access)
csgm ×2                    (compact per-sample mapping to those groups)
```

**4. The engine consumes exactly this.** With the metadata grafted (see below), the
previously-fatal ramp-down not only works — it narrates the mechanism:

```
RAMP-DOWN switch from level 1 to level 2 at originalPTS 15.466667
```

The deceleration is implemented as temporal-level extraction: as playback slows, the
engine reads shallower sub-layer subsets. Ask a single-layer file for a sub-layer subset
→ `VideoSampleReadingErrors Code=4` → wedge.

## The graft

You don't need a real scalable encode. If every frame is labeled base-layer, then every
sub-layer subset resolves to *all frames* — valid by construction, and the ramp re-times
frames anyway. So:

1. **Remux through AVFoundation** (passthrough `AVAssetExportSession`) so the container
   gets Apple's sample tables (`cslg`, `sdtp`, `tapt`, proper `ctts`).
2. **Copy the `sgpd tscl` + `sgpd tsas` atoms verbatim** from any genuine aerial into
   your file's `stbl`, and add `sbgp` tables mapping every sample to group 1 (the base
   layer). ~208 bytes.
3. **Patch `hvcC` `numTemporalLayers` to 5** (one byte, in place; keep it consistent —
   see caveat below).

Because the `moov` sits after `mdat` in these files, growing it shifts no chunk offsets.

## The second bug: the freeze-frame race

With the graft in place the ramp-down completes… and the final still went black **about
half the time**, seemingly at random. Logs, three consecutive settles:

| Still-frame target | Depth into its 5 s GOP | `enqueued <t> to still AVSBDL`? | Result |
|---|---|---|---|
| 199.42 s | 4.42 s (~1060 frames) | yes, after ~1.5 s | ✅ |
| ~209.5 s | ~4.6 s (~1100 frames) | **never** | ⬛ black |
| 11.63 s | 1.63 s (~390 frames) | yes | ✅ |

The freeze frame is produced by decoding from the previous keyframe to the exact stop
frame, under a deadline in the ~1.5 s range. At 5-second GOPs in 4K that's a race against
the hardware decoder, lost at deep stop positions. Apple doesn't hit this: with real
temporal layers, reconstructing a base-layer frame needs only the base-layer chain
(~75 frames worst case). Two extra findings:

- **Open-GOP (CRA) keyframes** — x265's default — make mid-stream extraction fail
  outright (leading frames reference across the recovery point).
- **Fix: IDR-only keyframes every ≤1 s.** Worst case ~60 frames ≈ 80 ms of decode, 20×
  inside the deadline. Verified 4/4 settles at random stop positions; the 5 s-GOP build
  failed ~50% under the same test.

## Caveats found the hard way

- `hvcC numTemporalLayers=5` while the SPS says single-layer is tolerated by the ramp
  reader but is exactly the kind of inconsistency you should minimize — keep the rest of
  the file as Apple-shaped as possible (the AVFoundation remux does most of this).
- The desktop still is rendered at the video's **native** resolution and never upscaled;
  a sub-4K file yields an undersized still and a black desktop even before any of the
  above. Ship 3840×2160.
- The `.bmp` still cache
  (`~/Library/Containers/com.apple.wallpaper.agent/Data/Library/Caches/com.apple.wallpaper.caches/extension-com.apple.wallpaper.extension.aerials/`)
  regenerates after `killall`; clearing it forces a fresh still from your file.
- There is **no content validation anywhere** — no hashes, no sizes, no phone-home about
  the file's identity. Every failure here is mechanical, which is why it was fixable.

## Debugging rig

Two tricks made the iteration loop fast:

- **Log oracle:** `log stream --predicate 'process == "WallpaperAerialsExtension"'` —
  success is `enqueued <t> to still AVSBDL` + `Stopped timebase`; failure is `Code=4` or
  a missing still-enqueue with the timebase still at rate 1.0.
- **Wallpaper camera:** ScreenCaptureKit screenshot of the display *excluding every
  application except the Wallpaper renderer* — photographs the live wallpaper layer
  through any windows. (`SCContentFilter(display:excludingApplications:exceptingWindows:)`.)
