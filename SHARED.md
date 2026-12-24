# Code shared with Surround Player

These files were **copied** from Surround Player (`smithtopher/SurroundPlayer`, local checkout
`~/code/music_player`) at commit **953e76d** (2026-11-20), `Sources/PlayerCore/` → `core/`.
When either copy gets a fix, carry it to the other. If both keep evolving, extract them into a shared
library repo (git submodule) instead.

| File here | From (Sources/PlayerCore/…) | Changes |
|---|---|---|
| `core/pc_platform.h` | `pc_platform.h` | none |
| `core/pc_audio_device.h` | `pc_audio_device.h` | `#include "pc_types.h"` instead of `playercore.h` |
| `core/pc_output.c/.h` | `pc_output.c/.h` | same include change |
| `core/pc_upmix.c/.h` | `pc_upmix.c/.h` | same include change |
| `core/platform/apple/audio_coreaudio.c` | same path | none |
| `core/platform/windows/audio_wasapi.c` | same path | none (not built here yet) |
| `core/platform/stub/audio_stub.c` | same path | none |
| `core/pc_types.h` | `include/playercore.h` | only PC_API, PCDevice, pc_list_output_devices, PCDeviceChangeCallback, PCUpmix |
| `core/pc_encode.c/.h` | new: extracted from `engine.c` (open_bs_encoder, spdif_*, make_silence_burst) | standalone object; also handles packed sample formats (DTS) |
| `scripts/build_ffmpeg.sh`, `build_ffmpeg_win.sh`, `build_ffmpeg_win.ps1`, `win_env.ps1`, `patches/ffmpeg/` | same paths | none |
| `CMakeLists.txt`, `scripts/build_win.ps1` | same paths | bridge targets instead of the player's; FFmpeg falls back to `../music_player`'s |
| `Sources/SurroundBridge/Upmix.swift` | `Sources/SurroundPlayer/Upmix.swift` (1.3.2) | `import BridgeCore`; no PlayerModel extension; `load(_:defaultMode:)` |
| `Sources/SurroundBridge/SettingsView.swift` (`UpmixBindings`, `UpmixSliders`) | `SettingsView.swift`'s upmix section | split into reusable views (menu + settings) |

## Bridge-only: ISO 226 loudness (2026-11-29)

`core/pc_loudness.c/.h` is new here (not in Surround Player) and replaces the bass/treble tone path
in `bridge.c` (`tone_fifo`, `pc_tone_create` use). `core/pc_upmix.*` is untouched, so it is still the
Player's file; `bridge.c` zeroes `PCUpmix.bass_db/treble_db`. `bridge.h` gains `PCLoudness` and
`sb_bridge_set_loudness`. The Windows APO that shares the maths:
github.com/willpaulsmith-maker/iso226-loudness-eq.

## Vocal enhancement (2026-12-17)

`core/pc_vocal.c/.h` = Surround Player's `Sources/PlayerCore/pc_vocal.c/.h` (1.9.2), unchanged.
`core/pc_xtc.c/.h` = Surround Player's `Sources/PlayerCore/pc_xtc.c/.h` (1.13.0), unchanged: crosstalk cancellation for
virtual surround speakers.

## Fixes made here first (to carry over)

- **2026-11-20, DTS + upmix:** FFmpeg's DTS encoder has no 5.1 with back surrounds, so the upmix
  must be encoded as 5.1(side); the graph's aformat stage maps back → side with levels intact.
  Fixed in Surround Player too (engine.c `setup_audio`, after its 1.3.0 release, plus a regress check).
- `pc_encode.c` is new. Surround Player could replace its inline encoder/packer with it.
- **2026-11-23, treble boost:** `PCUpmix.treble_db` (pc_types.h; it's the player's playercore.h
  struct) + pc_upmix.c (`bass@ut` low shelf −T and `fl_in`/`fr_in` +T = a high shelf). Not in Surround
  Player yet. Carrying it over needs the field in playercore.h **and** in both Windows apps' C#
  mirrors of PCUpmix (`Native.cs`), or the struct sizes disagree. **Carried over 2026-11-23**
  (Surround Player 1.4.0).

## Fixes made in Surround Player first (to carry over)

- **2026-11-23, tone without the upmix:** Surround Player's pc_upmix.c/.h add `pc_tone_create`
  (the bass/treble shelves + limiter in any layout and format, no latency), `pc_tone_wanted`,
  `pc_upmix_end` (EOF flush), and `pc_upmix_send` now takes `uint8_t *const *` (any format).
  Its engine.c runs it for native multichannel and for stereo with the upmix off (`tone_deliver`:
  created flat and ramped mid-stream, since a cold filter on a running signal clicks). The bridge
  could do the same for native 5.1 input; its pc_upmix.c is otherwise identical (copy it back,
  keeping `#include "pc_types.h"`, and update bridge.c's `pc_upmix_send` call). **Done
  2026-11-23** (bridge Windows 1.2.0: `tone_fifo` in bridge.c); `core/pc_upmix.c` is the player's
  again, byte for byte, and `pc_upmix.h` differs only in its include.
- **2026-11-23, pc_output.c:** `pc_out_gaps` (added by the Windows side) now also counts PCM
  underruns (`starved`, one per gap).
