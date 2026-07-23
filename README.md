# TahoeWallpaperSwap

**Put your own video inside macOS Tahoe's built-in aerial wallpaper player.** No third-party apps running in the background, no sudo, no SIP changes — the same engine that plays Apple's drone footage plays your clip, slow-motion settle and all.

Built AI-first: clone it, open [Claude Code](https://claude.com/claude-code) in the folder, and say *"make this video my wallpaper."* A bundled skill teaches the agent the whole pipeline — including all the weird edge cases a script can't anticipate. Prefer plain terminal? `./swap.sh` does the standard path.

---

## The story

I wanted one anime clip as my desktop wallpaper. macOS has a gorgeous live-wallpaper engine — it plays aerials on the desktop and screensaver, decelerates into a freeze-frame when you sit down to work. It just doesn't let you feed it your own video.

The old trick — swap the cached `.mov` in `~/Library` with your own file under the same name — is all over the internet. It's also **dead on macOS 26**. Try it and you get the Tahoe signature failure: your video plays *perfectly* in the screensaver, then you come back to the desktop and the wallpaper is **permanently black**. Settings preview: gone. Reselecting: dead. Only killing the wallpaper processes brings it back — until the next screensaver run.

We did what everyone does first: assumed the file wasn't Apple-shaped enough. Matched the resolution. Matched the 243-second duration. Matched the 240 fps frame rate, the exact 5-second keyframe cadence, the container atom order, even the extended attributes Apple's downloader writes. **Every single attempt failed identically.** Meanwhile the genuine Apple file worked every time. It looked exactly like DRM.

It wasn't. There is no validation anywhere in this pipeline — no hashes, no signatures, nothing phoning home. We found that out by reading the system logs at the moment of death:

```
Pause Called → Pause Action: Switch to .beginRampingDown
E  Error handling sample: Error Domain=WallpaperExtensionKit.VideoSampleReadingErrors Code=4.
FigVideoQueue: 0 frames enqueued ... Timebase time 296.810, rate 1.00   ← file is 243 s long
```

The "black screen" is a **runaway player**: the deceleration ramp asks the file for something, the read fails with `Code=4`, and Apple's state machine has no error path — the playback clock keeps running forever against an empty frame queue.

So what's the ramp asking for? Bitstream analysis of a genuine aerial against ours:

| | Apple's aerial | any normal encode |
|---|---|---|
| HEVC temporal sub-layers | **5** (15/30/60/120/240 fps subsets) | 1 |
| `tscl`/`tsas` per-sample grouping metadata | present | absent |

**Apple's aerials are temporally scalable HEVC.** The engine decelerates by *walking down the temporal layers* — literally, the logs say `RAMP-DOWN switch from level 1 to level 2` — and no consumer encoder on earth produces that structure. Every ffmpeg/x265/VideoToolbox encode fails the same sample read. That's why the whole internet's method died at once.

The fix doesn't need a scalable encoder. If every frame is labeled *base layer*, every sub-layer subset resolves to all frames — perfectly valid. Copy the ~208 bytes of grouping metadata from any genuine aerial onto your file, patch one byte in the codec header, and the ramp works.

…halfway. The wallpaper then went black *sometimes* — about half the time, seemingly random. The logs showed the freeze-frame at the end of the ramp is produced by decoding from the previous keyframe to the exact stop frame, **under a deadline**. Stop 4.42 s deep into a 5-second GOP: made it, barely. Stop 4.6 s deep: black. It's a race against the hardware decoder, and the coin lands wherever the ramp happens to stop. (Apple never loses this race — with real temporal layers, their worst case is ~75 frames. Ours was ~1100.) Keyframe every second, closed GOP, and the race is won with a 20× margin — verified across every settle position we could throw at it.

Total damage: one re-encode setting, one AVFoundation remux, 208 grafted bytes, one patched byte. Everything else about the system just… accepts it. Full forensics with logs and hex: [TECHNICAL.md](TECHNICAL.md).

---

## Quick start

### The AI way (recommended)

```bash
brew install ffmpeg            # plus Xcode Command Line Tools if you don't have them
git clone https://github.com/SidCK09/TahoeWallpaperSwap
cd TahoeWallpaperSwap
claude                         # open Claude Code here
```

Then just tell it what you want:

> *"Make ~/Movies/myclip.mp4 my wallpaper — replace Sequoia Morning."*

The bundled skill (`.claude/skills/wallpaper-swap/`) walks the agent through probing your video, fixing only what needs fixing, grafting the metadata, verifying every requirement, backing up the original, and swapping — including the odd cases: HDR footage, portrait videos, 10-second clips that need looping, sources that shouldn't be upscaled blindly. It asks *you* when there's a real choice to make.

### The script way

```bash
./swap.sh --list                                    # see your cached aerials, with names
./swap.sh myvideo.mp4                               # convert only → myvideo-aerial.mov
./swap.sh myvideo.mp4 --install <UUID.mov>          # convert + back up original + swap in
./swap.sh --restore <UUID.mov>                      # put Apple's original back
./swap.sh --verify some.mov                         # check a file against every requirement
```

After installing: **System Settings → Wallpaper → click any other wallpaper → reselect the one you replaced.**

---

## What's in this repo

| File | What it is |
|---|---|
| `README.md` | You're here |
| `TECHNICAL.md` | The full reverse-engineering writeup — log evidence, bitstream diffs, the GOP race |
| `CLAUDE.md` | Auto-loaded instructions when an AI agent opens this folder |
| `.claude/skills/wallpaper-swap/SKILL.md` | The AI skill: the complete adaptive pipeline, edge cases included |
| `swap.sh` | The scripted happy path (convert / list / install / restore / verify) |
| `tools/applemux.swift` | Tiny AVFoundation remuxer — rewraps your video the way Apple's own tools would |
| `tools/tscl_patch.py` | The graft: copies temporal-scalability metadata from a genuine aerial onto yours |

## Requirements

- macOS 26 "Tahoe" (built and tested on 26.5.2, Apple Silicon)
- `ffmpeg`/`ffprobe` (Homebrew) and Xcode Command Line Tools (`swiftc` compiles the remuxer on first run)
- At least one aerial downloaded (System Settings → Wallpaper → click an aerial) — it donates the metadata

## Safety

- Everything lives in **your user Library** — no sudo, no SIP, nothing system-owned is touched.
- Originals are backed up to `./backups/` before any swap, and never overwritten once saved. `--restore` reverts.
- A macOS update may re-download the original over your file. Run the install again; your converted file is kept.
- If a wallpaper ever misbehaves: `killall WallpaperAerialsExtension WallpaperAgent` — the processes restart automatically. That recovers *anything*.

## Credits

Reverse-engineered and built by [@SidCK09](https://github.com/SidCK09) with Claude (Anthropic) doing the log forensics and bitstream archaeology, over one long night and one longer one.

MIT. Not affiliated with Apple. Use footage you have the rights to.
