# Changelog

## [Windows 1.8.0 / Mac 1.7.0] — 2026-12-24

### Added
- **Virtual surround speakers**: a new Format, for two ordinary stereo speakers (from Surround Player 1.13). The headphone
  sound (modelled room) is played with crosstalk cancellation, so each ear hears mainly its own speaker and the surrounds
  seem to come from beside and partly behind you. Settings: the angle between the speakers from your seat (with a helper
  that works it out from their spacing and your distance), strength, room level, and an on/off switch to compare. Bass and
  the centre are left as they are. Works best for one listener sitting centred between the speakers.

### Changed
- The user manual's cover now names the version it was made for (it was stuck at 1.6.1).

## [Windows 1.7.3 / Mac 1.6.3] — 2026-12-24

### Fixed
- **Headphones: "Shared PCM output … failed (0x80070057)"** with outputs that don't run at 48 kHz, which most Bluetooth
  headphones (44.1 kHz) and many USB headsets don't. The format handed to Windows gave the wrong data rate whenever its
  sample rate differed from the device's, and Windows refused it.
- Headphones on a one-channel device (a Bluetooth "Headset" / "Hands-Free" entry) now get a mono mix instead of garbled sound.
- The notice after a failed start no longer talks about HDMI in Headphones mode; it shows the reason and points to the
  stereo "Headphones" entry of a Bluetooth device.

## [Windows 1.7.2 / Mac 1.6.2] — 2026-12-24

### Added
- **Headphones: a Virtual surround switch** (Settings ▸ General ▸ Headphones). Untick it for a plain stereo mix of the same
  sound (centre and surrounds at -3 dB, no head or room), to compare; it switches while it plays.

## [Windows 1.7.1 / Mac 1.6.1] — 2026-12-24

### Fixed
- **Headphones: any output can be chosen.** The Output list only showed HDMI and digital outputs, which the other formats need,
  so Bluetooth and USB headphones couldn't be picked. With Headphones as the Format it now lists every output (except the
  virtual cable / device itself), and it updates as soon as the Format changes.

## [Windows 1.7.0 / Mac 1.6.0] — 2026-12-22

From Surround Player 1.11 / 1.12.

### Added
- **Headphones (virtual surround)**: a fourth Format. The Headphone Virtualiser app's engine places each speaker of the 5.1
  (from the upmix, or 5.1 / 7.1 from apps) around you in headphones. A built-in modelled room (size, level) or a BRIR file
  (HeSuVi 14-channel, Impulcifer, a 4-channel stereo pair; with or without equalisation), and a bass shelf. Shared mode at
  48 kHz. The meters show the speaker channels; the delay shown includes the virtualiser's.
- **Mono recordings** (Settings ▸ Upmix): mono gets a quiet room that the upmix places in the surround speakers.
  Automatic by default (stereo is left exactly as it is), Room amount, Room or Small room.

## [Windows 1.6.2 / Mac 1.5.2] — 2026-12-21

Vocal enhancement now matches Surround Player 1.10.6.

### Changed
- **Up to 200%.** The amount slider goes to 200%, which is twice as strong as 100% (about +18 dB on the voice).
- **Less bright.** The lift is spread over a wider and lower range (around 800 Hz and 2.3 kHz instead of 1.1 and 3 kHz),
  so voices come forward with more body and less edge. At 100% the voice is lifted about 9 dB at 1 kHz and 7.5 dB at 3 kHz.

### Added
- **"Turn other sounds down while someone speaks or sings"** (Settings ▸ Upmix ▸ Vocals, on by default). Untick it to
  only lift the voice and leave the music and effects around it as they are.

## [Windows 1.6.1 / Mac 1.5.1] — 2026-12-17

### Fixed
- **Vocal enhancement did nothing on many 5.1 sources.** It only looked for a voice in the centre channel, but a lot of surround
  music has the singer between the front left and right speakers. It now finds the voice in either.

### Changed
- **Vocal enhancement is stronger**: at 100%, voices up by as much as 12 dB (was 9) and the rest down by as much as 14 (was 8).

## [Windows 1.6.0 / Mac 1.5.0] — 2026-12-17

### Added
- **Vocal enhancement** (the Vocals row in the menu, and Settings ▸ Upmix ▸ Vocals; off by default) with an amount
  slider, 0 to 100%. Voices are lifted, and the rest is turned down in the same range while someone speaks or sings,
  so it's heard on loud music too. In 5.1 the voice is the centre channel, in stereo the middle of the mix; a 5.1
  cable carrying stereo is recognised. It works live and adds no delay. Off or at 0%, the sound is untouched.

## [Windows 1.5.2 / Mac 1.4.2] — 2026-12-16

### Changed
- **Follow the volume** is clearer: while it's ticked, the Listening slider is called **Level at full
  volume** ("Full volume" in the menu). It's where the loudness curve starts with the volume at 100%.

## [Windows 1.5.1 / Mac 1.4.1] — 2026-12-15

### Added
- **Pre-gain** (Settings ▸ Loudness, 0 to −12 dB, default 0 = off): turns the sound down before
  everything the bridge does (the upmix, loudness, Vinyl feel and the Dolby Digital / DTS encoder), so
  their boosts have headroom and the limiter rarely has to squeeze loud passages. Make up the level on
  your amplifier. It works with loudness off too; the In meters show the level before it, and at 0 dB
  the sound is bit-for-bit unchanged.

## [Windows 1.5.0 / Mac 1.4.0] — 2026-12-14

### Added
- **Treble above 12.5 kHz** (Settings ▸ Loudness): ISO 226 has no data there, so choose: fade the
  boost to flat (as before), hold the 12.5 kHz boost to 20 kHz, or continue the slope, never past the
  bass boost.
- **Vinyl feel**: the stage from the ISO 226 Loudness program, before the loudness filter on every
  channel but the LFE. Vinyl amount (0-300%: warmth around 200 Hz, softer mids and top, narrower
  stereo), mono bass below a frequency, warmth (phono-stage harmonics), surface noise (only while
  something plays) and wow & flutter (about 2 ms of delay while on). Its tone is drawn on the
  loudness graph as a dashed line.
- **About: Open the user manual.**
- **Follow the volume** (Settings ▸ Upmix ▸ Loudness): Listening becomes the level at full volume,
  and the volume of the device apps play into (Windows: CABLE Input; Mac: the Surround Bridge device)
  is added to it, read five times a second, like a hi-fi amplifier's loudness control.

## [Windows 1.4.1 / Mac 1.3.1] — 2026-11-30

### Fixed
- **Loudness "Keep overall level" distorted loud passages.** Peaks that the boost pushed past
  full scale went through a per-sample soft clip (tanh above 0.95), which on loud music with a
  big bass boost is a clipper: a 40 Hz tone came out with its 3rd harmonic at -10 dB. It's now a
  limiter linked across all channels, with no added delay: the gain comes down at once on a new
  peak, holds 30 ms and recovers over 250 ms, and nothing leaves above -1 dBFS. Same tone: 3rd
  harmonic at -57 dB.
- **Windows: exclusive mode switched off for the output.** With "Allow applications to take
  exclusive control of this device" unticked, every format check fails, and the bridge blamed the
  TV ("doesn't advertise Dolby Digital", "advertises fewer channels"). It now recognises the
  setting and says so; the flyout explains where to tick it and has a button for the Sound control
  panel, and the bridge starts by itself once it's ticked. Multichannel PCM no longer needs it: it
  goes through Windows' mixer instead, in the speaker setup Windows has for the device (5.1 or 7.1
  under Configure). Dolby Digital and DTS still need exclusive mode (Windows can't send a
  bitstream through its mixer).

## [Windows 1.4.0 / Mac 1.3.0] — 2026-11-29

- **ISO 226 loudness compensation replaces the bass and treble tone controls.** Quiet sound loses
  bass and some treble to the ear; set **Listening** (10-120 dB SPL) to how loud it is at your ears
  and the filter adds back what is missing compared with the **Reference** level (default 83 dB).
  Also: Strength, Max boost/cut, *Keep overall level* (soft-limits peaks instead of lowering the
  volume) and *Extend beyond the standard's range*. It is a cascade of 29 third-octave peaking
  filters fitted to the standard's curves (`core/pc_loudness.c`), applied to the finished output
  on every channel, whatever the path (upmix, 5.1 pass-through, the 2.0 stream, PCM, AC3, DTS),
  just before the encoder or device. Off, or listening = reference, it is a bit-exact bypass;
  changes ramp in over a few hundred milliseconds. No added latency.
- The loudness filter follows the ISO 226 curve smoothly: its 29 bands are wider (Q 2.15) and fitted by
  least squares between the standard's frequencies too, so the response is within 0.3 dB of the curve
  everywhere from 20 Hz to 12.5 kHz (the first version dipped up to 2.8 dB between bands in the bass).
  regress "between the bands" checks it.
- **A graph of the filter** under the loudness sliders in Settings: the response in dB from 20 Hz
  to 20 kHz, computed by the engine (`pc_loudness_curve`) from the very filters it runs, redrawn as
  you move a slider. While loudness is off it shows a dashed preview (it used to draw a flat line,
  which looked broken), and it says so if the engine can't supply the curve.
- Old bass/treble settings are not carried over. `sbridge`: `--loudness listen=45,...` replaces the
  `bass=`/`treble=` upmix keys. The `bass_db`/`treble_db` fields stay in `PCUpmix` (so
  `core/pc_upmix.*` is still the Player's) but are ignored.
- Tests: `scripts/regress.sh` checks the correction against the standard's values (+15.0 dB at
  31.5 Hz, +8.9 at 125 Hz, -1.3 at 4 kHz, +2.3 at 10 kHz for 50 dB listening), strength, limit,
  keep-level on and off, bit-exact bypass, 5.1/stereo/AC3/DTS, auto mode, and live switching. Not
  built or run yet on Windows (the WPF changes) or the Mac (the SwiftUI changes).

## [Windows 1.3.4] — 2026-11-26

- **The flyout shows every active input and output channel**, each with its own level meter and
  speaker label: stereo is 2 in and 2 out, upmixed stereo 2 in and 5.1 out, 5.1 is 5.1 in and
  5.1 out. A 5.1 cable carrying stereo shows the 2 channels in use.
- **A user manual** ([PDF](docs/Surround-Bridge-User-Manual.pdf)), linked from the README.
- **The flyout no longer runs off the bottom of the screen** when it gets taller (turning the
  upmix on shows its sliders): it now grows upwards from the taskbar.

## [Windows 1.3.3] — 2026-11-24

- **Multichannel PCM too: stereo goes out as 2-channel PCM** with the upmix off and the cable at
  5.1 or 7.1, so the amp's own upmix can be used. PCM has no flag in the stream (the amp reads
  the HDMI format), so the bridge reopens the HDMI output at 2 channels after 3 seconds of
  stereo, and at 5.1 or 7.1 as soon as multichannel plays. Each change is a short silence while
  the TV and amp switch over.

## [Windows 1.3.2] — 2026-11-24

- **With the upmix off, stereo goes out as a 2.0 stream** (Dolby Digital and DTS, cable at 5.1 or
  7.1). It used to go out as 5.1 with four silent channels, so the amp's own upmix couldn't be
  turned on. Now the amp sees 2.0 while stereo plays (after 3 seconds of sound in the front pair
  only) and 5.1 as soon as 5.1 plays. Most amps mute for a moment when the stream changes.
  Multichannel PCM stays 5.1 (the HDMI format can't change without reopening the output).
- The status line shows what actually goes out (stereo, 5.1 or 7.1).

## [Windows 1.3.1] — 2026-11-24

- **Stereo or 5.1 is decided from the sound, not the cable's setting.** 1.3.0 decided by the
  channel count, but Windows mixes every app into the cable's format before the bridge sees it,
  so you had to switch Windows between stereo and 5.1 by hand. Now leave CABLE Input at 5.1 or 7.1:
  when anything plays outside the front left/right pair, it passes through as it is (at once);
  when only the front pair plays for 3 seconds, it's upmixed. The change crossfades over 43 ms.
  Pauses and silence don't change it. Tone applies either way.

## [Windows 1.3.0] — 2026-11-24

- **Upmix or pass-through by the cable's channel count.** With CABLE Input set to 1 or 2
  channels, stereo is upmixed to 5.1 as before (or stays stereo with the upmix off). Set it to
  more than 2 (Sound settings ▸ CABLE Input ▸ Configure speakers, e.g. 5.1 or 7.1) and what apps
  play passes through to the speakers they were meant for, with bass and treble boost still
  applied: 5.1 for Dolby Digital and DTS, 5.1 or 7.1 for multichannel PCM. 3-, 4- and 5-channel
  input used to be mixed down to stereo; it now passes through too.
- The bridge reads the cable's speaker layout from Windows instead of guessing it from the
  channel count, so quad's rear pair, for example, lands on the surround speakers.

## [Windows 1.2.0] — 2026-11-23 (the Mac code is updated but not yet built)

- **Bass and treble boost work on everything now**, not only while the upmix is on: plain stereo
  with the upmix off and 5.1 from apps that output it get the same shelves, before the sound goes
  to Dolby Digital, DTS or multichannel PCM. Turning tone on or off while it plays fades in and
  out over about a quarter of a second, with no click. With both at Off the sound is unchanged
  bit for bit.

## [Windows 1.1.0] — 2026-11-23

The Mac 1.2.0 features, on Windows:

- **Multichannel PCM** (Settings ▸ General ▸ Format): uncompressed 5.1 for an AV receiver connected
  to the PC by HDMI: the best quality and less delay (~107 ms estimated instead of ~153 ms with
  Dolby Digital), but optical can't carry it. Tested live: the Samsung over HDMI accepted 6-channel
  24-bit 48 kHz.
- **Treble boost**, next to the bass boost, in a new **Tone** section in Settings ▸ Upmix and in the
  tray menu. Turning both up gives a loudness curve for listening at low volume.
- Tone is no longer part of the upmix presets, so it stays when you change the mode, and moving
  it no longer turns the mode into Custom (Wide used to set the bass boost to +3 dB).
- Fixed: Settings ▸ General ▸ Send to showed the device's internal description instead of its name.

## [Windows 1.0.2] — 2026-11-23

- **Less delay (lip sync):** the output buffer settled at ~72 ms on Windows, because the virtual cable
  hands over a backlog at start-up. It's now capped at one frame + 24 ms (56 ms with Dolby Digital)
  and the excess is cut once, 2 s after switching on: about 16 ms less delay. If the output ever runs
  short after that, the buffer grows 8 ms at a time, so this can't bring the stutter back.
  Measured with the TV: 60 s, no dropouts.
- For reference, VB-Audio Virtual Cable itself adds ~52 ms that apps can't see (measured).

## [Windows 1.0.1] — 2026-11-23

- **Fixed: stuttery playback.** Windows' default timer is too coarse (15.6 ms) for reading the
  virtual cable every few milliseconds, so audio arrived late and the output filled the holes with
  silence about twice a second. The capture now sets a 1 ms timer while it runs and keeps a 100 ms
  capture buffer. Measured with the TV: from ~50 dropouts in 30 s to none after start-up.
- `sbridge` shows `gaps`: output underruns (a silence burst played in place of audio).

## [1.2.0] — 2026-11-23 (macOS)

- **Multichannel PCM** (Settings ▸ General ▸ Format): uncompressed 5.1 for an AV receiver connected
  to the Mac by HDMI, like Surround Player's option. It has the best quality and less delay
  (~90 ms instead of ~140 ms), but optical can't carry it. Upmixed stereo goes out as 5.1, in the
  speaker order the receiver reports.
- **Treble boost**, next to the bass boost, in a new **Tone** section (and in the menu). Turning
  both up gives a loudness curve for listening at low volume.
- Tone is no longer part of the upmix presets, so your settings stay when you change the mode (Wide
  used to set the bass boost to +3 dB).
- Under the hood: the shared Windows changes up to Windows 1.0.2 (auto buffer target cap, the
  output-gap counter).

## [1.1.0] — 2026-11-23 (macOS)

- **Its own audio device:** the installer now adds the **Surround Bridge** audio device (2 channels,
  48 kHz) that your apps play into, so there's nothing else to download or install. It's built from
  the source code of BlackHole 0.7.1 (GPL-3; not an official BlackHole build) and installs alongside
  an existing BlackHole.
- If the device is missing, the menu offers to restart macOS audio, or to use BlackHole 2ch instead.
- Uninstall also removes the device.

## [Windows 1.0.0] — 2026-11-22

First Windows release: everything your PC plays, sent to your amp as Dolby Digital or DTS surround.

- **Tray app** (notification area), the counterpart of the Mac menu-bar app:
  - switch it on and off, see what it's doing (format, output, delay) and the input levels;
  - pick the upmix mode and adjust the main levels.
- **Settings:** output device, Dolby Digital or DTS and the bitrate, the virtual cable, start at sign-in;
  Upmix (the same presets and sliders as on the Mac, Advanced included); About and Uninstall.
  Light and dark, following Windows.
- **While it's on**, Windows' sound output (and the communications output) points at the virtual
  cable; the previous outputs come back when it's off, or at the next start after a crash.
- **It restarts by itself** when the TV re-appears (input change, wake from sleep).
- **First-run help:** installs VB-Audio Virtual Cable from VB-Audio's official package (downloaded,
  signature-checked, its own installer).
- **One-file installer:** per user, no administrator rights; Start menu (and optional desktop)
  shortcut, start at sign-in, an entry in Settings ▸ Apps to uninstall. `--install --quiet` and
  `--uninstall --quiet` for unattended use.
- **Under the hood:** the same C core as the Mac app (`bridgecore.dll`), with WASAPI capture
  (`capture_wasapi.c`) and the exclusive IEC 61937 output shared with Surround Player.

## [1.0.0] — 2026-11-21

First release: everything your Mac plays, sent to your amp as Dolby Digital or DTS surround.

- **Menu-bar app:**
  - Switch it on and off, see what it's doing (format, output, delay) and the input levels.
  - Pick the upmix mode and adjust the main levels.
- **Settings:**
  - output device, Dolby Digital or DTS and the bitrate, start at login;
  - Upmix (the same presets and sliders as Surround Player, Advanced included);
  - About and Uninstall.
- **While it's on**, the Mac's sound output points at the bridge, and the previous output comes back
  when it's off.
- **It restarts by itself** when the TV re-appears (input change, wake).
- **First-run help:** installs BlackHole 2ch from its official installer (downloaded and
  signature-checked), restarts macOS audio, and asks for access to the audio device.
- **Installer** (`.pkg`), and an original app icon.
- **Under the hood:**
  - live pipeline: capture → drift-steered resample → stereo upmix → AC3/DTS → IEC 61937 →
    exclusive HDMI/optical output with keep-alive silence;
  - `sbridge` command-line tool and file-mode regression tests.
