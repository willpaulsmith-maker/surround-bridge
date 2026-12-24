# Surround Bridge — working notes

System-wide "Dolby Digital Live" for macOS and Windows: apps play into a virtual audio device,
the bridge upmixes stereo to 5.1, encodes AC3/DTS and sends IEC 61937 to an HDMI/optical output.
Sister project of Surround Player (`~/code/music_player`, github smithtopher/SurroundPlayer), which
shares the output, upmix and encode code (copied, see SHARED.md). README.md is the user-facing doc,
docs/PLAN.md the roadmap.

## Loudness (ISO 226) replaces tone (2026-11-29)
- `core/pc_loudness.c/.h`: the 29-band peaking-biquad cascade (Q 2.15, least squares on a 4-per-third-octave grid; within 0.3 dB between bands) fitted to ISO 226 (gain =
  deviation(listen) - deviation(ref), x strength, clamped to the limit), run on the finished output
  in `bridge.c` `loud_apply` (called from `send_bursts`/`send_pcm`, before `update_out_peaks`, so every
  path, the 2.0 stream and the meters see it). `PCLoudness` / `sb_bridge_set_loudness` in bridge.h.
  Off or listen = ref -> no biquads -> bit-exact bypass; else a preamp cut by the cascade's peak (keep_level off). A limiter runs after the cascade either way
  (2026-11-30, replaced a tanh soft clip above 0.95 that audibly clipped: 3rd harmonic -10 dB on a 40 Hz tone):
  linked across channels, no latency, instant attack, 30 ms hold, 250 ms release, ceiling -1 dBFS; regress
  "keep level: limited" (peak, harmonics < -45 dB, gain recovers after a burst). Parameters ramp per call (listen/ref 2 dB, strength 5%, limit
  2 dB) with a warm-started refit (2 correction passes of the precomputed least-squares solve, 3 cold); the first call after start / `pcm_reopen` takes the
  targets directly. Bands keep their filter state slot as bands come and go. The old shelves are
  gone from bridge.c; `PCUpmix.bass_db/treble_db` remain (zeroed) so pc_upmix.* stays the Player's.
- Apps: Windows `Loudness.cs`, `LoudnessSliders.xaml` (+ `LoudnessCurve.cs`, the response graph from
  `pc_loudness_curve`; Mac `LoudnessCurveView.swift`), `BridgeModel` loudness props; Mac `Loudness.swift`,
  `LoudnessSliders` (SettingsView.swift). Tests: regress.sh "loudness" sections; `sbridge --loudness`.
- **CI (2026-11-29):** `.github/workflows/windows.yml` builds FFmpeg (cached) + the WPF app on GitHub's Windows
  runners, prints the manual with fresh `--snapshot` screenshots (incl. `settings-loudness`) and commits it back to main;
  `[publish]` in a main commit message also puts the exe + manual on the `releases` branch; a `v*` tag makes a GitHub
  release. This session can't push tags or create releases (403), but plain pushes work.
- **macOS CI (2026-11-30):** `.github/workflows/macos.yml` (macos-15: Homebrew nasm/ffmpeg/coreutils) builds FFmpeg
  for both archs (cached), the universal app and `make_installer.sh`'s .pkg, runs regress.sh (ALL PASSED there, DTS auto
  stream included: its failure here was the Linux FFmpeg 6.1), and publishes the pkg to releases/macOS on the publish tag.
  The WPF and SwiftUI loudness code compiles in CI; neither app has been opened by a person yet.
- **Unverified (Mac, history):** the WPF and SwiftUI changes were written without a Windows/Mac build (no .NET
  Windows targeting pack or Swift where this was done); core and CLI were built with gcc against
  FFmpeg 6.1 + a compat shim and regress.sh passes (except the DTS auto-stream decode check, which
  also fails without these changes on that FFmpeg). Build both apps and the manual's screenshots on
  the real machines. Docs: docs/manual/manual.html chapter 6 text is updated; screenshots and PDF
  still show the old tone sliders until `scripts\make_manual.ps1` is rerun.

- **Loudness extras (2026-12-14; Bridge Win 1.5.0 / Mac 1.4.0, Player 1.6.0), ported from the ISO 226 APO v19-v25:**
  `PCLoudness` grew (appended): `treble_mode` (0 fade, 1 hold, 2 continue the slope capped at the 20 Hz gain; extra
  bands `XBAND` 13k..28k under 0.4 fs, fit grid to 80 kHz), `follow_volume` + `volume_db` (listen = listen_db + volume_db),
  `vinyl*` (vinyl_dsp.h v25 ported into pc_loudness.c: tone at amount/300 scaling for the 10 kHz shelf and 3.2 kHz dip,
  mono bass, warmth 2nd+3rd harmonic, noise gated by input <3.2e-5 for 0.3 s, wow ~2.4 ms delay not in latency_ms).
  `pc_loud_process(..., ch_mask)`: LFE (0x8) untouched by vinyl. `pc_vinyl_curve` for the graph's dashed line.
  pc_loudness.c is identical in both repos. Tests: regress "From the ISO 226 Loudness APO" block; dump-tool keys
  treble, follow, vol, vinyl, vamount, vmono, vwarmth, vnoise, vwow. About: "Open the user manual" (releases-branch PDF).
  Follow volume, Bridge: Windows `sb_win_endpoint_volume_db` (IAudioEndpointVolume of CABLE Input, `BridgeModel`
  threadpool timer 200 ms; relies on VB-Cable applying its endpoint volume: unverified); Mac
  `AudioSystem.outputVolumeDb` of the Surround Bridge device (the driver applies gVolume_Master_Value).
  Since Win 1.5.2 / Mac 1.4.2 the Listening slider is titled "Level at full volume" while following (`ListenTitleText`).

- **Vocal enhancement (2026-12-17; Bridge Win 1.6.0 / Mac 1.5.0):** `core/pc_vocal.c/.h` is the Player's file (1.9.2, identical in both
  repos; the design is described at its top: lift the voice + duck the rest, steering, own limiter). `sb_bridge_set_vocal(b, %)` (0..200 since
  Win 1.6.2 / Mac 1.5.2), `sb_bridge_set_vocal_duck(b, on)` (atomic `voc_duck`, default 1; `pc_vocal_set_duck` in `apply_vocal`), both live;
  `apply_vocal` in the worker right after `apply_pregain`, on the interleaved input at the input's rate, before swr. Since 1.6.1 / Mac 1.5.1
  pc_vocal itself decides between the centre and FL/FR's common part (so the 5.1-cable-with-stereo logic in bridge.c is gone). Apps keep it in `LoudnessSettings`
  (`Vocal`, `VocalAmountPct`; Mac `vocal`, keys `vocalEnabled`, `vocalAmountPct`), not in PCLoudness. UI: `FlyoutWindow.xaml` (one row),
  `SettingsWindow.xaml` Vocals; Mac `VocalSliders`. `sbridge --vocal PCT`; regress "Vocal enhancement". Not heard by ear yet.

- **Mono to surround + headphones (2026-12-22; Win 1.7.0 / Mac 1.6.0), from Surround Player 1.11 / 1.12:** `core/pc_monosur.c/.h`
  and `core/hp/` (hp_virt, hp_brir, hp_upmix, hp_thread) are identical to the Player's (and hp/ to the Android Headphone
  Virtualiser's). Mono: `sb_bridge_set_mono(b, mode, amt, small_room)`, in `upmix_fifo` on the stereo FLTP before
  `pc_upmix_send` (created when upmixing or autodetect). Headphones: `SB_CODEC_HEADPHONES` (3): `b->pcm` path, but the device
  opened shared stereo 48 kHz (a file sink: 2 ch), `enc_layout` stays the speaker layout (5.1 / 7.1 / stereo; autodetect
  still works, auto_enc off), `send_pcm` -> `hp_write` (after loud_apply and the out meters) -> binaural into the device's
  FL/FR. `hp_update` picks up `SBHeadphones` (`sb_bridge_set_headphones`) and the BRIR (`sb_bridge_load_brir`, FFmpeg-decoded,
  checked with a throwaway chain) at generation changes. `latency_ms` adds `hp_lat`. sbridge `--mono`, `--headphones
  MODEL[,ROOM[,PCT[,BASS]]]`, `--brir F`; regress "Mono to surround" and "Headphones". Apps: Windows `Settings` (`mono*`,
  `hp*`), `BridgeModel` (Mono*/Hp* props, `PushHeadphones`, `SetBrirFile`, `InitHeadphones`), SettingsWindow General ▸
  Headphones (while Format is Headphones) and Upmix ▸ Mono recordings; Mac `BridgeModel` (same keys in UserDefaults),
  SettingsView sections. `small` and `near` are Windows header macros: don't use them as names. Not heard by ear.
  Win 1.7.1 / Mac 1.6.1: with codec 3 the Output list is every render device except the cable's playback side / our device /
  BlackHole (`RefreshDevices` / `refreshDevices`, re-run when the codec changes); the others still need HDMI or a compressed format.
  Win 1.7.2 / Mac 1.6.2: `SBHeadphones.bypass` (appended) -> `HPSettings.virt = 0` (standard downmix, no delay); `HpVirtual` /
  `hpVirtual`, tick box at the top of the Headphones section; `sbridge --hp-bypass`; regress "virtual surround off".
- **Virtual surround speakers (2026-12-24; Win 1.8.0 / Mac 1.7.0), from Surround Player 1.13.0:** `core/pc_xtc.c/.h` identical
  to the Player's (design at the top of the .h). `SBHeadphones` appended `speakers`, `spk_span`, `spk_pct`; `hp_update` makes
  `b->xtc` (48 kHz) and sets it, `hp_write` runs `pc_xtc_process` on the binaural pair; speakers force the modelled room and bass 0.
  Apps: codec 4 = SB_CODEC_HEADPHONES + speakers (Windows `IsSpeakers` / `IsHeadphonesOnly`, keys `spkSpan` 60, `spkStrength` 80,
  `spkRoomPct` 20, `SpanFromDistances`; Mac `isHeadphones`, `spk*` UserDefaults, `SpeakerAngleHelper`). `sbridge --speakers
  SPAN[,PCT[,ROOMPCT]]`; regress "Virtual surround speakers" (the Player's block). make_manual.ps1 writes the csproj version onto
  the cover. Not heard by ear.
- **Pre-gain (2026-12-15; Bridge Win 1.5.1 / Mac 1.4.1):** `sb_bridge_set_pregain(b, db)` (-12..0, live): the input chunk
  is turned down in the worker right after `update_peaks` (so the In meters show the level before it) and before swr, ramped
  linearly across the chunk (`apply_pregain`, `pre_mdb` atomic, `pre_now`). Apps keep it with the loudness settings
  (`LoudnessSettings.PreGainDb` / `preGainDb`, not in PCLoudness) and push it with them. `sbridge --pregain DB`; regress
  "pre-gain (headroom)". Same feature in the Android apps (hp_virt.c stage 0) and the Windows APO v28 (PreGainCutDb).

## Status (2026-11-23: Mac 1.2.0 adds multichannel PCM and treble boost, see "Pipeline decisions")
- **1.0.0: menu-bar app + installer** (`Sources/SurroundBridge`, `scripts/make_installer.sh`). Built and
  inspected; the running path of the app (switch on → DD 5.1 to the TV) is **not yet tested in the
  app** (the TV was off), only via `sbridge`. The installer hasn't been run (needs admin: the user).
- Phase 1 prototype works live with `sbridge`: BlackHole 2ch → Dolby Digital 5.1 (upmixed) → the
  Samsung over HDMI (`cac3`). 2-minute runs: no overruns, buffer held at target, ~0–100 ppm, ~130 ms
  estimated app→HDMI delay. TV released cleanly every run.
- **Microphone permission:** capturing any input needs TCC microphone access (the terminal for
  `sbridge`, the app's own grant for the app: `NSMicrophoneUsageDescription`). Without it
  `AudioDeviceCreateIOProcID` blocks forever; the app checks `AVCaptureDevice.authorizationStatus`
  first and `sbridge` prints a hint after 3 s.
- **Our own virtual device (1.1.0, 2026-11-23):** `driver/` = BlackHole 0.7.1's `BlackHole.c` (GPL-3)
  built under our name by `scripts/build_driver.sh` (clang only, universal, ad-hoc signed; build
  definitions for name/UIDs/bundle ID, 2 ch, 48 kHz only; three branding strings in the source switched
  to the macros, marked "Surround Bridge:"; details in driver/README.md). Device "Surround Bridge",
  UID `SurroundBridge_UID`, bundle `local.surroundbridge.driver` in `/Library/Audio/Plug-Ins/HAL`.
  The .pkg installs it first (`installer/driver-scripts/postinstall`: permissions + kickstart
  coreaudiod), then the app. **Never use BlackHole's name/branding or its official binaries** (their
  LICENSE header: binaries/installers "All rights reserved", branding needs permission); building
  from source under our own name is what the GPL allows. Verified 2026-11-23: coreaudiod loads the
  ad-hoc build, and a 440/660 Hz tone played into it came out of `sbridge run --dump` exact (L/R).
  Fallback when it's missing: `BlackHoleSetup.swift` downloads the official BlackHole installer
  (sha256 pin / Existential Audio Developer ID), "Use BlackHole 2ch instead…" in the popover.
- Next: test the app live with the TV (on our device), lip sync check.

## Windows port (started 2026-11-22)
- **Exclusive mode switched off (1.4.1, 2026-11-30):** with "Allow applications to take exclusive control" unticked
  every exclusive IsFormatSupported fails, and the bridge blamed the TV. `audio_wasapi.c` reads the endpoint property
  `{b3f8fa53-0004-438e-9003-51a46e139bfc},3` (+ AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED from a plain 2ch PCM check) and
  fails with "Exclusive mode is turned off for '<name>'..."; `pcad_exclusive_allowed` / `pc_out_exclusive_allowed`.
  A change of that property fires the device-change callback, so the app (Failed state) retries by itself.
  PCM then falls back to shared mode (`b->pcm_shared`, 48 kHz via AUTOCONVERTPCM, the mix format's channels and
  mask) if Windows' speaker setup has the channels; no 2.0 reopening there. AC3/DTS have no fallback. Flyout:
  `BridgeModel.ExclusiveOff`, a notice with "Open the Sound control panel" (mmsys.cpl). **Not run on Windows yet**
  (compiled with mingw -fsyntax-only only).
- **Built:** `scripts/build_win.ps1` (VS 2022 Build Tools: clang-cl 19 + CMake + Ninja, `CMakeLists.txt`)
  → `.build\win-release\sbridge.exe`. FFmpeg: `vendor/ffmpeg/windows-x64`, else `..\music_player`'s
  (same options). Clean build, no warnings.
- **Tests:** `regress.sh` prints ALL PASSED on Windows 11 (MSYS2 UCRT64 ffmpeg/ffprobe/python on PATH:
  `PATH=/c/msys64/ucrt64/bin:/c/msys64/usr/bin:$PATH bash scripts/regress.sh .build/win-release/sbridge.exe`).
- **Capture:** `core/platform/windows/capture_wasapi.c`. Shared mode, the endpoint's float mix
  format, polled every 3 ms on an MMCSS thread. Lists capture endpoints (uid = endpoint id), then
  render endpoints as loopback (`loopback:<id>`, "<name> (loopback)"). Loopback only delivers packets
  while something plays, so it also renders a **silent shared stream into the loopbacked endpoint**
  to keep it running (verified: 4 s of loopback with nothing playing → 3.94 s of continuous AC3).
  `bridge.c` uses `PC_HAVE_CAPTURE` (pc_capture.h) instead of `__APPLE__`.
- `sbridge` on Windows: default input "CABLE Output" (VB-Audio Virtual Cable), `timeBeginPeriod(1)`,
  refuses an input that is the loopback of the output itself (feedback). `run --dump F` writes the
  live stream to a file instead of a device (tests capture without touching the TV).
- **Timer resolution (fixed in 1.0.1):** Sleep/waits default to 15.6 ms and, since Windows 10 2004,
  `timeBeginPeriod` is per process. The app never set it, so the capture poll and the worker's 1 ms
  sleep lagged and the output underran ~2/s (stutter); `sbridge` hid it by setting 1 ms itself. Now
  `capture_wasapi.c` holds timeBeginPeriod(1) while running and uses a 100 ms capture buffer.
  `SBStatus.gaps` / sbridge "gaps" = silence bursts played after real data started (1 at start-up is
  normal). Live check 2026-11-23, VB-Cable → Samsung, silence played into CABLE Input: 51 gaps in
  30 s before, 1 (start-up) in 40 s after.
- **Latency (1.0.2):** the auto target settled at ~72 ms here (start-up backlog from VB-Cable).
  `steer` now caps it at burst + 24 ms (56 ms AC3) and cuts the excess once at the lock
  (`skip_in`: input frames discarded as they arrive; the jump cut uses it too, since the input ring
  often holds less than the cut). Each output gap after the lock raises the target 8 ms. Live
  floor measured with fixed `--buffer-ms`: 40 → couldn't go below ~51 (burst quantisation), 50 and
  60 clean. VB-Cable's own delay, measured (click rendered into CABLE Input vs its render clock,
  captured from CABLE Output): ~52 ms, invisible to apps and not in `latency_ms`. Remaining budget:
  upmix window 43 ms (WIN_SIZE 4096, shared pc_upmix.c), AC3 frame 32 ms, exclusive device ~20 ms.
- **Tested live 2026-11-23:** VB-Cable installed; CABLE Output → Dolby Digital → Samsung over HDMI
  (exclusive), drift control holding ~74 ms, IPolicyConfig default-output switching (test script).
  The user ran 1.0.0 in the app and heard the stutter above. **Not yet tested:** hot-plug, music
  through 1.0.1 by ear, the VB-Cable download/signature check (signer match "VB-Audio"/"Burel" is a
  guess).

## App (Windows 1.0.0, 2026-11-22)
- `Windows/SurroundBridge/` (C#, .NET 8, **WPF** + WinForms NotifyIcon; WPF because it starts fast
  as a single file and its runtime packs were cached; Surround Player's WinUI had start-up hangs).
  P/Invoke into `bridgecore.dll` (CMake target `bridgecore`, PC_BUILD_DLL); `Native.cs` mirrors the
  C structs. `core/include/bridge_win.h` + `platform/windows/default_output.c`: get/set the default
  render endpoint (IPolicyConfig::SetDefaultEndpoint; role 0 console+multimedia, 1 communications).
- `BridgeModel.cs` is a port of BridgeModel.swift (same states, restart rules, output switching with
  `restoreOutputUID`/`restoreCommsOutputUID`); C calls on one `SerialQueue` thread. Device changes via
  `pc_set_device_change_callback` (debounced 600 ms); wake via SystemEvents.PowerModeChanged.
  Virtual device = input named "CABLE Output"; apps play to the output "CABLE Input".
- **Flyout meters (Windows 1.3.4, 2026-11-26):** `SBStatus` has `out_peak_db[8]` (measured on what
  goes to the encoder/PCM, `update_out_peaks`), `in_mask` (the input layout), `in_active` (FL|FR
  while a 5.1 cable carries stereo: auto upmixing or `stereo_out`) and `out_mask` (stereo while
  the 2.0 stream goes out). AV_CH_* bits, channel i = i-th set bit; 0 = FFmpeg's default for the
  count. `ChannelMeters.cs` turns them into labelled vertical bars (L R C LFE Ls Rs Lb Rb), In → Out.
  `sbridge file` prints a "meters:" line at the end; regress "meters". The flyout keeps its
  bottom edge on the taskbar when its height changes (`anchorBottom`, SizeChanged); it used to
  grow down off the screen when the upmix sliders appeared.
- **User manual:** `docs/manual/manual.html` (+ `img/`) -> `docs/Surround-Bridge-User-Manual.pdf` with
  `scripts\make_manual.ps1` (fresh screenshots from the packaged exe's `--snapshot`, light theme,
  scratch settings, `SURROUND_BRIDGE_TEST_ROOT=C:\Users\You\AppData\Local` so the install path shows
  no real user; crops the meter examples; Edge headless prints it). Rebuild it when the UI or the
  version changes (the cover names the version). To look at the pages without poppler, render them
  with Windows.Data.Pdf from PowerShell (WinRT `PdfDocument` -> `RenderToStreamAsync`).
- UI: `FlyoutWindow` (tray popover), `SettingsWindow` (General/Upmix/About), `UpmixSliders`
  (compact/full), `ToneSliders` (compact/full), `Theme.xaml` + `Theme.cs` (own control templates, light/dark from AppsUseLightTheme,
  accent = the icon's indigo). The themed ComboBox shows the item's `ToString()` in its
  selection box (DisplayMemberPath only applies to the list), so item types override it. `CableSetup.cs`: downloads VBCABLE_Driver_Pack45.zip from vb-audio.com,
  WinVerifyTrust + signer check, runs `VBCABLE_Setup_x64.exe` elevated.
- **The installer is the app itself** (`Installer.cs`, `SetupWindow`): the release exe, run from
  anywhere but `%LOCALAPPDATA%\Programs\Surround Bridge\`, shows Install/Update/Reinstall; copies
  itself there, Start menu (+ desktop) shortcut, HKCU Uninstall entry (`--uninstall`), HKCU Run
  (`--background`). Single instance (mutex `Local\SurroundBridge`; events `.Show`, `.Quit`: updates
  and uninstall ask the running copy to quit so it restores the output). Dev builds (bridgecore.dll
  beside the exe) always run as the app. Crash log: `%TEMP%\SurroundBridge\crash.log`.
- Settings: `%APPDATA%\Surround Bridge\settings.json`. **Tests: always set
  `SURROUND_BRIDGE_SETTINGS=<scratch file>` and `SURROUND_BRIDGE_TEST_ROOT=<scratch dir>`** (install
  dir, shortcuts and registry under `HKCU\Software\SurroundBridgeTest`), never the real ones.
- `--snapshot <dir> [--theme light|dark]` renders every window to PNG (never switches on): the way
  to check the UI without clicking. Verified 2026-11-22: all windows in both themes; packaged-exe
  snapshot; quiet install/reinstall/uninstall in a test root; single instance + `.Quit`.
- Release: `scripts\build_win.ps1 -Package` → `build\SurroundBridge-Setup-<ver>-windows-x64.exe`
  (~69 MB). Version = `<Version>` in SurroundBridge.csproj (bump per release). Committed to the
  `releases` branch under `Windows/` (like Surround Player). Icon: `scripts/make_ico.ps1`
  (Resources/AppIcon-1024.png, cropped to the tile) → `Resources/AppIcon.ico`.

## App (macOS, 1.0.0)
- `BridgeApp.swift`: `MenuBarExtra(.window)` + `Settings` scene, `LSUIElement`; AppDelegate handles
  SIGINT/SIGTERM and quit by calling `BridgeModel.shutdown()` (restores the Mac's output, releases the TV).
  `Uninstaller` (About tab) removes the app and SurroundBridge.driver (and optionally BlackHole, only
  offered when it's installed) with an admin prompt, then restarts coreaudiod.
- `BridgeModel.swift`: the only caller of the C API, always on a serial queue (start can take ~1–2 s
  while the TV switches format). States: off / starting / running / needsPermission /
  noVirtualDevice / noOutput / failed. While on it sets the default output **and** the alerts
  output to the virtual device (`AudioSystem.swift`; `SurroundBridge_UID`, else a device named BlackHole), saving the previous ones under `restoreOutputUID` /
  `restoreSystemOutputUID` (also restored at launch after a crash). Restarts when the chosen output
  re-appears (matched by name: the TV's UID changes), on wake, and when the pipeline stops by itself.
- `Upmix.swift` is Surround Player's (same keys and presets, SHARED.md); the bridge defaults to Music.
- Settings (UserDefaults `local.surroundbridge`): `enabled`, `outputUID`, `outputName`, `codec`
  (0 AC3, 1 DTS), `ac3Bitrate`, `dtsBitrate`, `autoSwitchOutput`, the `upmix*` keys, the restore keys.
  Launch at login via `SMAppService.mainApp`.
- Debug: `SURROUND_BRIDGE_DEBUG=1` (state changes + 1 s status to stderr), `SURROUND_BRIDGE_AUTOSTART=1`,
  `SURROUND_BRIDGE_DEFAULTS=<suite>` (**always use a test suite in tests**, never the real domain).
- Icon: `scripts/make_icon.swift` (drawn in code) → `scripts/make_icns.sh` → `Resources/AppIcon.icns`.
- Installer: `scripts/make_installer.sh` (pkgbuild, not relocatable, → productbuild with
  `installer/distribution.xml` + `installer/resources/*.html`; `installer/scripts/postinstall` opens
  the app for the console user). Unsigned: right-click → Open the first time.

## The user's setup
- Mac → **HDMI → Samsung TV → optical → AC3 amp**. Optical can't carry multichannel PCM, hence AC3/DTS.
  Over HDMI the Samsung offers `cac3`; the TV's CoreAudio UID can change on input/mode changes (match by name).
- Whether the TV forwards DTS over optical is unverified (on Windows it refused DTS over HDMI).

## Layout
```
core/bridge.c, include/bridge.h   PORTABLE live pipeline + public API (sb_*); include/pc_types.h shared types
Sources/SurroundBridge/    the menu-bar app (SwiftUI; see "App" above)
driver/                    the Mac virtual device: BlackHole 0.7.1 source (GPL-3) + our Info.plist; scripts/build_driver.sh
Package.swift              SwiftPM: BridgeCore (C, core/), SurroundBridge (app), sbridge (CLI)
core/pc_encode.c/.h        PORTABLE AC3/DTS encoder + IEC 61937 packer (planar AC3, packed s32 DTS)
core/pc_capture.h          capture back-end interface (pccap_*)
core/platform/apple/       capture_coreaudio.c (new), audio_coreaudio.c (shared, output)
core/pc_output.*, pc_upmix.*, pc_audio_device.h, pc_platform.h, pc_types.h   shared (SHARED.md)
tools/sbridge.c            CLI: devices / run / file
scripts/build.sh           clang build -> build/<arch>/sbridge (FFmpeg: $FFMPEG_PREFIX, vendor/, or ../music_player/vendor/)
scripts/regress.sh         file-mode behavioural tests (must print ALL PASSED)
core/platform/windows/     capture_wasapi.c (new), audio_wasapi.c (shared, output)
CMakeLists.txt, scripts/build_win.ps1, win_env.ps1   Windows build (clang-cl + Ninja) -> .build/win-<config>/sbridge.exe, bridgecore.dll
Windows/SurroundBridge/    the Windows tray app (WPF; see "App (Windows)" above)
scripts/build_ffmpeg*.sh   same as Surround Player's (static 9.0.2, avfilter with only the needed filters)
```

## Pipeline decisions
- **Input ring:** SPSC, interleaved float, 1 s. The capture callback drops (counts `overruns`) when full; never blocks.
- **Worker:** 1024-frame chunks → swr (input channels/rate → 48 kHz planar; stereo when upmixing) →
  upmix graph (pc_upmix.c, output 5.1(side) for both codecs, since **FFmpeg's DTS encoder has no
  5.1(back)**) → AVAudioFifo → encoder frames → bursts → `pc_out_write` (blocks only if the 0.4 s
  output ring is full).
- **Drift control (`steer`):** the input (virtual device) and output (HDMI) clocks differ, so the
  output ring fill (EMA) is held at a target by a PI controller on `swr_set_compensation`, updated
  every 24000 samples. P 40 ppm per ms of error, I 0.8 ppm/ms/s held to ±300 ppm (**anti-windup:
  an unbounded integral pinned the correction at the ±1000 ppm limit**), total ±1000 ppm.
  - **Auto target** (`target_buffer_ms` 0): 2 s after the first audio it locks onto the fill reached
    then, min one burst + 8 ms (40 ms with AC3). At start the HDMI device pulls ~35 ms ahead into
    its own buffer, so the ring reads ~27 ms; that audio isn't lost, it's in the device latency.
    A fixed 64 ms ring target only added delay, and filling it at ±1000 ppm took a minute.
    Prefilling silence at start didn't help: the capture device starts later and the output plays
    the prefill away meanwhile.
  - **Jumps:** more than 40 ms over target → drop that much input at once (2 s cooldown). Seen once:
    +57 ms when the app feeding BlackHole stopped. Not exercised since.
  - Off in dump mode (a file sink drains instantly).
- **Keep-alive:** the output plays an encoded silence burst whenever the ring is short (from
  pc_output.c), so the amp stays locked between sounds.
- **Encoder sample formats:** AC3 = fltp (planar), DTS = s32 **packed**. Anything that copies planes
  must use `av_sample_fmt_is_planar` (a planar-only copy crashed the DTS path).
- **Latency estimate** (`SBStatus.latency_ms`): capture IO + half a chunk + upmix 2048 samples + one
  encoder frame + ring fill + device latency. Expect roughly 120–150 ms with AC3 and upmix; needs measuring.
- **Upmix defaults** = Surround Player's "Music" preset.
- **Multichannel input (Windows 1.3.0):** more than 2 channels → 5.1 out for AC3/DTS and PCM from
  3–6, 7.1 for PCM from 7–8, tone still applied. The input's speaker positions come from
  `PCCaptureFormat.channel_mask` (WASAPI's WAVEFORMATEXTENSIBLE mask; the file's layout in file
  mode; 0 on the Mac → FFmpeg's default for the count), so quad's back pair lands on the surrounds.
  regress "more than 2 input channels pass through".
  - **1.3.0 decided by the channel count alone, which can't work:** Windows' shared-mode engine
    mixes every app into the cable's format (Sound settings) before VB-Cable sees it, so the
    capture side never knows what the app sent. The user had to switch Windows between 2 and 6
    channels by hand.
  - **Auto (`b->autodetect`, Windows 1.3.1, 2026-11-24): upmix on and more than 2 input channels →
    decided from the audio.** Both paths run all the time: swr to the input's own layout (fltp),
    FL/FR into the upmix graph (`fifo_up`), everything through `b->remix` (no resampling) + tone
    into `fifo_pass`; `auto_mix` sends one to `b->fifo` and discards the other. Anything above
    −90 dBFS (`AUTO_SILENT`) outside FL/FR → pass-through at once; FL/FR alone for 3 s
    (`AUTO_HOLD`) → upmix; silence changes nothing (pauses don't flip it); the first sound
    decides without a fade. Switches crossfade linearly over 2048 samples (waits for the upmix's
    next hop). The upmix path is 43 ms behind, so a switch repeats/skips 43 ms (accepted rather
    than delaying 5.1 all the time). PCM 7.1 + upmix: the graph's back pair stays BL/BR.
    regress "auto" (5.1 → stereo-in-5.1 → 5.1 for PCM/AC3/DTS/tone, stereo from the start).
  - **Auto stream (`b->auto_enc`, Windows 1.3.2, 2026-11-24): upmix off, more than 2 input channels,
    AC3/DTS → stereo goes out as a real 2.0 stream**, so the amp's own upmix (only offered on 2.0)
    works. Same `auto_want` detection (3 s hold to 2.0, at once to 5.1) and the same two-stage
    converter (`two_stage`: swr to the input layout, `b->remix` to 5.1 + tone). `b->enc2` (2.0,
    same codec and bitrate) encodes FL/FR (planes 0/1, or picked out of packed DTS frames via
    `st2`) of every frame beside the 5.1 encoder, so both stay warm and in step; `send_bursts`
    sends the one `stereo_out` picks, decided before the chunk enters the fifo (5.1 sound is
    never encoded as 2.0). The keep-alive silence burst stays the 5.1 one (pc_output sets it once;
    only plays on underruns).
  - **PCM (Windows 1.3.3, 2026-11-24):** PCM has no flag in the stream; the amp reads the channel
    count from the HDMI format. So with PCM, `stereo_out` changing calls `pcm_reopen`: close the
    exclusive output and open it again at 2 channels (or `pcm_multi`, the start layout), new
    fifo/remix/tone in the new layout, drop the input that piled up (`skip_in`), pad, restart
    steering (`reset_steer`). Up to 3 tries; if 2 ch won't open, back to multichannel with
    auto off. `b->out` swaps under `b->lock` (sb_bridge_status reads it). The file sink isn't
    reopened: it keeps going and logs "pcm format: N ch from output frame F" (regress splits
    the dump there). **Only tested in file mode**: the live reopen hasn't run on a device.
    `SBStatus.out_channels` = what goes out now; the status lines use it. Checked: AC3 switch has
    no step beyond the tone's slope; FFmpeg's DTS decoder ramps in over ~6 ms at 5.1 → 2.0 (it
    does the same on an FFmpeg-only stream). regress "auto stream" (per-frame channel counts).
- **Multichannel PCM (`SB_CODEC_PCM`, Mac 1.2.0, 2026-11-23):**
  - No encoder (`b->enc` NULL, `b->pcm`). Output: `pc_out_open(PC_STREAM_PCM_EXCLUSIVE)`, the
    shared CoreAudio/WASAPI path from Surround Player, asking for 5.1(side) 48 kHz when upmixed,
    else the input's layout (6 → 5.1, 8 → 7.1, else stereo). The audio is laid out the way the
    device opened (`pc_out_channels/channel_mask` → `b->enc_layout`, packed float `b->fmt`; the
    upmix graph's aformat targets it), and the device must run at 48 kHz.
  - The fifo goes out as it fills (`send_pcm`). Steer granularity is one worker chunk (21 ms)
    instead of a burst.
  - **PCM needs a cushion:** it plays the moment it arrives (no burst gate), so without one the
    ring sat at ~10 ms with constant underruns and the drift control pinned. `pcm_pad` writes
    chunk + 8 ms of silence before the start, and refills to the target after each underrun.
    `pc_output.c` now counts PCM underruns in `pc_out_gaps` too, one per gap. Triggering on low
    fill instead fired on normal IO jitter and added latency.
  - Live 2026-11-23 (silent media): Surround Bridge device → the Samsung over HDMI accepted 6 ch
    24-bit 48 kHz (order L R LFE C Ls Rs), ~91 ms estimated delay vs ~140 ms AC3. Stable fill, a
    gap or two at start only. Built-in speakers: stereo works; 6 ch is refused with a clear message.
  - Windows (1.1.0): "Multichannel PCM" in the Format list (`Options.Codecs`, `BridgeModel.IsPcm`;
    the bitrate row hides). Live 2026-11-23, VB-Cable → the Samsung over NVIDIA HDMI: exclusive 6 ch
    int 24-bit (in 32) 48 kHz accepted, ~107 ms estimated; 6 gaps in the first ~8 s, none after.
- **Tone (`PCUpmix.treble_db`, Mac 1.2.0) — REMOVED 2026-11-29, replaced by the ISO 226 loudness filter above; kept for history:** a treble high shelf (6 kHz) next to the bass shelf
  (100 Hz), both before the surround filter.
  - **Without the upmix too (Windows 1.2.0, 2026-11-23):** multichannel input and stereo with the
    upmix off go through `pc_tone_create` (pc_upmix.c, back from Surround Player 1.4.0): bass →
    −T low shelf → alimiter level_in +T (latency-compensated) → aformat, in the output layout
    and format. `tone_fifo` in bridge.c, between swr and the fifo. Flat = no graph (bit-exact).
    Mid-stream it's created flat and ramps 1 dB per chunk (a cold filter on a running signal
    clicked); ramped back to flat it's freed. At the stream start it starts at the settings.
    `latency_ms` adds 5 ms while it runs (the limiter lookahead). regress "tone without the
    upmix" (levels, flat bit-exact, sample count, AC3/DTS, `sbridge file --tone-toggle-ms`).
  - Our FFmpeg has no `treble` filter, so it's a second `bass` (low shelf) of −T dB plus +T dB of
    gain via surround's `fl_in`/`fr_in`. That's exactly a high shelf of +T in FFmpeg's SVF biquads
    (same poles, mix coefficients × A²). Surround's `level_in` does NOT work for this: the
    per-channel `fl_in`/`fr_in` override it.
  - regress "tone": treble +6 → +6.4 dB at 12 kHz with 60 Hz/1 kHz unchanged; bass the mirror
    image. Q 0.7 shelves overshoot ~0.3 dB.
  - The app keeps tone (bass + treble) out of the presets: a preset no longer sets bass (Wide used
    to set +3), so a loudness curve survives mode changes. Key `upmixTrebleDb`.
  - The tone sliders are enabled whatever the upmix mode (1.2.0; they used to be disabled with it off).
  - Windows (1.1.0): `ToneSliders.xaml` (compact in the flyout, full in Settings ▸ Upmix ▸ Tone),
    `UpmixSettings.TrebleDb`; `BridgeModel.BassDb/TrebleDb` set the upmix without switching to Custom;
    the presets in Upmix.cs no longer touch bass. Native.cs PCUpmix must match the C struct.

## Testing — IMPORTANT
- **Never play audible test signals on a real device.** The TV is often the default output. Use silent
  media (`anullsrc`) for anything that reaches a device. Tones are fine in file mode (`sbridge file`)
  and into the virtual device (Surround Bridge / BlackHole) *only when the bridge's output is a dump*
  (`sbridge run --dump F`), since the virtual device itself is inaudible.
- **Never touch the user's real data** (Surround Player's playlist session / `local.surroundplayer`
  defaults, or this app's `local.surroundbridge` settings: test with `SURROUND_BRIDGE_DEFAULTS`). The app
  switches the Mac's default output: record it before a test and check it's restored after. Back up and restore, never delete. A previous test cleanup
  destroyed the user's 5,683-item playlist.
- **zsh:** the Bash tool's shell is zsh, where `"$1:s..."` is a substitution modifier. Use `${1}`,
  cap generated media with `-t`, and run `ffmpeg -nostdin`.
- `scripts/regress.sh` after any core change.
- Device state after a live run (hog released, physical format back) can be checked with a small
  CoreAudio program. Surround Player's session had one: read-only, prints hog/mixing/physical format.
