# TahoeWallpaperSwap — agent instructions

This repo converts user videos into macOS Tahoe aerial wallpapers and swaps them into
the system's cache. When the user asks for anything in that direction, load and follow
the **`wallpaper-swap` skill** (`.claude/skills/wallpaper-swap/SKILL.md`) — it is the
authoritative procedure, including edge cases and the troubleshooting oracle.

Ground rules that apply to every action in this repo:

- **Never sudo, never SIP.** The live files are in `~/Library/Application
  Support/com.apple.wallpaper/aerials/videos/`, user-writable. If something seems to
  need elevation, the assumption is wrong — stop and re-read the skill.
- **Backups in `./backups/` are write-once.** After the first swap the live file is no
  longer Apple's; an existing backup may be the only genuine copy. Never overwrite one.
- **Verify before install, and after.** The output must be HEVC `hvc1`, 3840×2160,
  yuv420p, 60 fps, audio-free, 1 s closed GOP, with the `sgpd`/`sbgp` temporal graft
  present, and must fully decode. The tag silently reverting to `hev1` is the classic
  failure.
- The user's source video is read-only. Work in temp dirs; leave only the final `.mov`.
- The user performs the final refresh themselves (System Settings → reselect wallpaper).

Why the pipeline is what it is — the black-screen mechanism, temporal scalability, the
freeze-frame GOP race — is documented in `TECHNICAL.md`. Read it before "simplifying"
anything out of the pipeline; every stage exists because its absence fails in a specific,
reproducible way.

The non-AI path is `./swap.sh` (list / convert / install / restore / verify). Its
happy-path behavior should stay in sync with the skill if either changes.
