// Settings window: General (output, codec), Upmix (the same controls as Surround Player), About.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            UpmixSettingsView().tabItem { Label("Upmix", systemImage: "hifispeaker.2") }
            AboutView().tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 520)
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }
}

private func note(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
}

struct GeneralSettings: View {
    @EnvironmentObject var model: BridgeModel

    var body: some View {
        Form {
            Section {
                Picker("Send to", selection: $model.outputUID) {
                    if model.outputs.isEmpty { Text("No HDMI or optical output connected").tag(model.outputUID) }
                    ForEach(model.outputs) { o in Text(o.name + (o.isHDMI ? " (HDMI)" : "")).tag(o.uid) }
                }
                note("The HDMI or optical output your TV, receiver or soundbar is connected to. Surround Bridge uses it exclusively while it's on.")
                Toggle("Switch the Mac's sound to Surround Bridge while it's on", isOn: $model.autoSwitchOutput)
                note("Everything that plays then goes through the bridge. Turning it off puts the previous output back.")
            } header: { Text("Output") }

            Section {
                Picker("Format", selection: $model.codec) {
                    Text("Dolby Digital (AC3)").tag(0)
                    Text("DTS").tag(1)
                    Text("Multichannel PCM").tag(2)
                    Text("Headphones (virtual surround)").tag(3)
                    Text("Virtual surround speakers (two speakers)").tag(4)
                }
                if model.codec == 4 {
                    note("Surround from two ordinary speakers: the headphone sound, with each speaker also playing a cancelling copy of the other, so each ear hears mainly its own speaker. Sit centred between the speakers and face them. Choose your speakers' output as the Output above, set to 48,000 Hz in Audio MIDI Setup.")
                } else if model.codec == 3 {
                    note("Surround through headphones: each speaker of the 5.1 (from the upmix, or from apps that output 5.1 or 7.1) is placed around you, the way the Headphone Virtualiser app does it. Choose your headphones as the Output above, set to 48,000 Hz in Audio MIDI Setup.")
                } else if model.codec == 2 {
                    note("Uncompressed 5.1, for an AV receiver connected to the Mac by HDMI: the best quality and less delay. Optical (S/PDIF) can't carry it, so for a TV that passes sound on to an amp over optical, use Dolby Digital.")
                } else if model.codec == 0 {
                    Picker("Dolby Digital bitrate", selection: $model.ac3Bitrate) {
                        Text("384 kb/s").tag(384)
                        Text("448 kb/s (DVD)").tag(448)
                        Text("640 kb/s (best)").tag(640)
                    }
                } else {
                    Picker("DTS bitrate", selection: $model.dtsBitrate) {
                        Text("1509 kb/s (full rate, best)").tag(1509)
                        Text("754 kb/s (half rate)").tag(754)
                    }
                    note("Some TVs don't pass DTS on to an amp over optical. If the amp stays silent, use Dolby Digital.")
                }
            } header: { Text("Surround format") }

            if model.codec == 3 {
                Section {
                    Toggle("Virtual surround", isOn: $model.hpVirtual)
                        .help("Untick for a plain stereo mix of the same sound (centre and surrounds at -3 dB), to compare.")
                    Picker("Virtual room", selection: $model.hpModel) {
                        Text("Modelled room (built in)").tag(0)
                        Text("BRIR file (HeSuVi / Impulcifer)").tag(1)
                    }
                    if model.hpModel == 0 {
                        Picker("Room size", selection: $model.hpRoom) {
                            Text("Small").tag(0); Text("Medium").tag(1); Text("Large").tag(2)
                        }
                        HStack {
                            Slider(value: $model.hpRoomPct, in: 0...100, step: 5) { Text("Room level") }
                            Text(model.hpRoomPct < 1 ? "Head only" : "\(Int(model.hpRoomPct)) %").monospacedDigit().frame(width: 84, alignment: .trailing)
                        }
                    } else {
                        note(model.hpBrirText)
                        HStack {
                            Button("Choose BRIR file…") {
                                let panel = NSOpenPanel()
                                panel.allowedContentTypes = [.wav, .audio]
                                panel.allowsMultipleSelection = false
                                if panel.runModal() == .OK, let url = panel.url { model.setBrirFile(url.path) }
                            }
                            Button("Clear") { model.setBrirFile(nil) }.disabled(model.hpBrirPath.isEmpty)
                        }
                        Toggle("Equalise the BRIR (untick for sets already made for headphones)", isOn: $model.hpBrirEq)
                    }
                    HStack {
                        Slider(value: $model.hpBassDb, in: -12...12, step: 0.5) { Text("Bass") }
                        Text(abs(model.hpBassDb) < 0.25 ? "Flat" : String(format: "%+.1f dB", model.hpBassDb)).monospacedDigit().frame(width: 84, alignment: .trailing)
                    }
                    note("A BRIR file is a measurement of real speakers in a real room (HeSuVi 14-channel WAV, Impulcifer, or a 4-channel stereo pair). With the upmix off, stereo plays as two speakers in front of you.")
                } header: { Text("Headphones") }
            }

            if model.codec == 4 {
                Section {
                    Toggle("Virtual surround", isOn: $model.hpVirtual)
                        .help("Untick for a plain stereo mix of the same sound, to compare.")
                    HStack {
                        Slider(value: $model.spkSpan, in: 20...120, step: 1) { Text("Speaker angle") }
                        Text(Int(model.spkSpan) == 60 ? "60° (triangle)" : "\(Int(model.spkSpan))°").monospacedDigit().frame(width: 104, alignment: .trailing)
                    }
                    SpeakerAngleHelper(span: $model.spkSpan)
                    HStack {
                        Slider(value: $model.spkStrength, in: 0...100, step: 5) { Text("Strength") }
                        Text(model.spkStrength < 1 ? "None" : "\(Int(model.spkStrength)) %").monospacedDigit().frame(width: 104, alignment: .trailing)
                    }
                    HStack {
                        Slider(value: $model.spkRoomPct, in: 0...100, step: 5) { Text("Room level") }
                        Text(model.spkRoomPct < 1 ? "Head only" : "\(Int(model.spkRoomPct)) %").monospacedDigit().frame(width: 104, alignment: .trailing)
                    }
                    note("Speaker angle: the angle the two speakers make as seen from your seat (60° is the usual stereo triangle). More strength is wider but colours the sound more. Bass and the centre are left as they are; your own room adds its echo, so the virtual room is kept low.")
                } header: { Text("Virtual surround speakers") }
            }

            Section {
                Toggle("Start Surround Bridge when you log in", isOn: $model.launchAtLogin)
                if let e = model.lastError { note(e) }
            }
        }
        .formStyle(.grouped)
    }
}

struct UpmixSettingsView: View {
    @EnvironmentObject var model: BridgeModel

    var body: some View {
        Form {
            Section {
                Picker("Upmix stereo to 5.1", selection: UpmixBindings(model: model).mode) {
                    ForEach(UpmixSettings.Mode.allCases) { Text($0.title).tag($0) }
                }
                note(model.upmix.mode.blurb)
                if model.upmix.enabled {
                    UpmixSliders(compact: false)
                }
                note("Changes apply while it plays. Sound that's already 5.1 (from apps that output it) isn't upmixed.")
            } header: { Text("Stereo Upmix") }
            Section {
                Picker("Room for mono", selection: $model.monoMode) {
                    Text("Off").tag(0)
                    Text("Automatic (when the sound is mono)").tag(1)
                    Text("Always (also for stereo)").tag(2)
                }
                HStack {
                    Slider(value: $model.monoAmountPct, in: 0...100, step: 5) { Text("Room amount") }
                    Text(model.monoAmountPct < 1 ? "Off" : "\(Int(model.monoAmountPct)) %").monospacedDigit().frame(width: 84, alignment: .trailing)
                }.disabled(model.monoMode == 0)
                Picker("Room sound", selection: $model.monoSize) {
                    Text("Room").tag(0)
                    Text("Small room").tag(1)
                }.disabled(model.monoMode == 0)
                note("Mono has no surround sound for the upmix to find, so the surround speakers stay silent. With this on, mono gets a quiet room (reflections that differ left and right), which the upmix sends to the surround speakers; voices and bass stay where they were. Automatic switches it on when the sound is mono and leaves stereo exactly as it is. It works while the upmix is on.")
            } header: { Text("Mono recordings") }
            Section {
                VocalSliders(compact: false)
                note("Brings voices forward: lifts them, and turns the rest down in the same range while someone speaks or sings. 0% does nothing. It looks for the voice in the centre channel, where films put the dialogue, and in the middle between the front speakers, where most music has the singer, so a snare or a solo there comes up too. If loud passages sound squeezed, lower Pre-gain under Loudness.")
            } header: { Text("Vocals") }
            Section {
                LoudnessSliders(compact: false)
                note("Quiet sound loses bass first, and treble too, to the ear (the ISO 226 equal-loudness curves, the modern Fletcher-Munson). Set Listening to roughly how loud it is at your ears (a phone sound meter helps) and the filter adds back what the ear is missing compared with the Reference level, where the music sounds right. It works on everything: upmixed stereo, plain stereo with the upmix off and 5.1 from apps that output it, on every channel, before the sound goes to any output. It stays as you set it when you change the upmix mode.")
            } header: { Text("Loudness") }
            Section {
                VinylSliders()
                note("The same Vinyl feel as the ISO 226 Loudness program: before the loudness filter, on every channel but the subwoofer. Its tone shows on the Loudness graph as a dashed line.")
            } header: { Text("Vinyl feel") }
        }
        .formStyle(.grouped)
    }
}

/// Vocal enhancement (2026-12-17): a switch and how much; part of LoudnessSettings.
struct VocalSliders: View {
    @EnvironmentObject var model: BridgeModel
    let compact: Bool

    var body: some View {
        let model = self.model
        let amount = Binding(get: { MainActor.assumeIsolated { Double(model.loudness.vocalAmountPct) } },
                             set: { v in MainActor.assumeIsolated { model.loudness.vocalAmountPct = Int(v.rounded()) } })
        Group {
            Toggle("Vocal enhancement", isOn: Binding(get: { MainActor.assumeIsolated { model.loudness.vocal } },
                                                      set: { v in MainActor.assumeIsolated { model.loudness.vocal = v } }))
                .help("Lifts voices and turns the rest down in the same range while someone speaks or sings.")
            HStack {
                if compact { Text("Amount").font(.caption).frame(width: 78, alignment: .leading) }
                Slider(value: amount, in: 0...200, step: 5) { if !compact { Text("Amount") } }
                    .controlSize(compact ? .small : .regular)
                Text(model.loudness.vocalAmountPct == 0 ? "off" : "\(model.loudness.vocalAmountPct)%")
                    .font(compact ? .caption : .body).monospacedDigit()
                    .frame(width: compact ? 84 : 96, alignment: .trailing)
            }
            .disabled(!model.loudness.vocal)
            if !compact {
                Toggle("Turn other sounds down while someone speaks or sings",
                       isOn: Binding(get: { MainActor.assumeIsolated { model.loudness.vocalDuck } },
                                     set: { v in MainActor.assumeIsolated { model.loudness.vocalDuck = v } }))
                    .help("Off: voices are only lifted, and the music and effects around them stay as they are.")
                    .disabled(!model.loudness.vocal)
            }
        }
    }
}

/// The Vinyl feel stage (2026-12-14, from the ISO 226 Loudness APO): part of LoudnessSettings.
struct VinylSliders: View {
    @EnvironmentObject var model: BridgeModel

    private func int(_ kp: WritableKeyPath<LoudnessSettings, Int>) -> Binding<Double> {
        let model = self.model
        return Binding(get: { MainActor.assumeIsolated { Double(model.loudness[keyPath: kp]) } },
                       set: { v in MainActor.assumeIsolated { model.loudness[keyPath: kp] = Int(v.rounded()) } })
    }

    var body: some View {
        let model = self.model
        let on = model.loudness.vinyl
        Group {
            Toggle("Vinyl feel", isOn: Binding(get: { MainActor.assumeIsolated { model.loudness.vinyl } },
                                               set: { v in MainActor.assumeIsolated { model.loudness.vinyl = v } }))
                .help("Sound like a record on a turntable.")
            row("Vinyl amount", int(\.vinylAmountPct), 0...300, step: 5) { "\(Int($0))%" }.disabled(!on)
                .help("Warmth around 200 Hz, softer mids and top, narrower stereo. 100% is subtle; the top-end cut and mid dip reach their full depth only at 300%.")
            row("Mono bass below", int(\.vinylMonoHz), 0...300, step: 10) { $0 < 40 ? "off" : "\(Int($0)) Hz" }.disabled(!on)
            row("Warmth", int(\.vinylWarmthPct), 0...300, step: 5) { "\(Int($0))%" }.disabled(!on)
            row("Surface noise", int(\.vinylNoisePct), 0...100, step: 5) { $0 == 0 ? "off" : "\(Int($0))%" }.disabled(!on)
                .help("Hiss, ticks and the odd pop, only while something plays.")
            row("Wow & flutter", int(\.vinylWowPct), 0...100, step: 5) { $0 == 0 ? "off" : "\(Int($0))%" }.disabled(!on)
                .help("A slow pitch wobble like a turntable's, up to about 0.3%. Adds about 2 ms of delay while on.")
        }
    }

    private func row(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double,
                     _ label: @escaping (Double) -> String) -> some View {
        HStack {
            Slider(value: value, in: range, step: step) { Text(title) }
            Text(label(value.wrappedValue)).monospacedDigit().frame(width: 96, alignment: .trailing)
        }
    }
}

/// Bindings onto model.upmix (copied from Surround Player's SettingsView): a preset sets the
/// sliders; moving a slider turns a preset into Custom; a dB slider's left end means off.
/// SwiftUI calls binding closures on the main thread.
@MainActor
struct UpmixBindings {
    let model: BridgeModel

    var mode: Binding<UpmixSettings.Mode> {
        let model = self.model
        return Binding(get: { MainActor.assumeIsolated { model.upmix.mode } }, set: { m in
            MainActor.assumeIsolated {
                var u = model.upmix
                u.mode = m
                if m != .custom { u.apply(m) }
                model.upmix = u
            }
        })
    }

    func up<T>(_ kp: WritableKeyPath<UpmixSettings, T>, custom: Bool = true) -> Binding<T> {
        let model = self.model
        return Binding(get: { MainActor.assumeIsolated { model.upmix[keyPath: kp] } }, set: { v in
            MainActor.assumeIsolated {
                var u = model.upmix
                u[keyPath: kp] = v
                if custom, u.mode != .off { u.mode = .custom }
                model.upmix = u
            }
        })
    }

    func dbOff(_ kp: WritableKeyPath<UpmixSettings, Double>) -> Binding<Double> {
        let b = up(kp)
        return Binding(get: { max(-20, b.wrappedValue) }, set: { b.wrappedValue = $0 <= -20 ? -40 : $0 })
    }
}

/// ISO 226 loudness compensation (replaced the bass/treble tone sliders): a switch and the
/// listening level in the menu (compact), everything in Settings. Not part of the upmix presets.
struct LoudnessSliders: View {
    @EnvironmentObject var model: BridgeModel
    let compact: Bool

    /// A whole-number setting as a slider binding.
    private func int(_ kp: WritableKeyPath<LoudnessSettings, Int>) -> Binding<Double> {
        let model = self.model
        return Binding(get: { MainActor.assumeIsolated { Double(model.loudness[keyPath: kp]) } },
                       set: { v in MainActor.assumeIsolated { model.loudness[keyPath: kp] = Int(v.rounded()) } })
    }

    private func flag(_ kp: WritableKeyPath<LoudnessSettings, Bool>) -> Binding<Bool> {
        let model = self.model
        return Binding(get: { MainActor.assumeIsolated { model.loudness[keyPath: kp] } },
                       set: { v in MainActor.assumeIsolated { model.loudness[keyPath: kp] = v } })
    }

    private var modeBinding: Binding<Int> {
        let model = self.model
        return Binding(get: { MainActor.assumeIsolated { model.loudness.trebleMode } },
                       set: { v in MainActor.assumeIsolated { model.loudness.trebleMode = v } })
    }

    var body: some View {
        let on = model.loudness.enabled
        let follow = model.loudness.followVolume   // the slider is then the level at full volume
        Group {
            Toggle("Loudness compensation (ISO 226)", isOn: flag(\.enabled))
                .help("Puts back the bass and treble the ear loses at low volume (the Fletcher-Munson curves).")
            row(compact ? (follow ? "Full volume" : "Listening") : (follow ? "Level at full volume" : "Listening level"), int(\.listenDb), 10...120, step: 1) { "\(Int($0)) dB SPL" }
                .disabled(!on)
            if !compact {
                row("Reference level", int(\.refDb), 10...120, step: 1) { "\(Int($0)) dB SPL" }.disabled(!on)
                row("Strength", int(\.strengthPct), 0...100, step: 1) { "\(Int($0))%" }.disabled(!on)
                row("Max boost / cut", int(\.limitDb), 3...30, step: 1) { "\(Int($0)) dB" }.disabled(!on)
                row("Pre-gain", int(\.preGainDb), -12...0, step: 1) { $0 == 0 ? "0 dB (off)" : "\(Int($0)) dB" }
                    .help("Headroom: turns the sound down before everything (upmix, loudness, Vinyl, the encoder), so their boosts have room and the limiter rarely has to squeeze loud passages. Make up the level on the amplifier.")
                Toggle("Keep overall level (peaks are limited)", isOn: flag(\.keepLevel)).disabled(!on)
                Toggle("Extend beyond the standard's range (20-90 phon)", isOn: flag(\.extrapolate)).disabled(!on)
                Toggle("Follow the volume", isOn: flag(\.followVolume)).disabled(!on)
                    .help("Set Level at full volume to how loud it is with the Surround Bridge device at 100%; turning that down then adds more loudness correction, like a hi-fi amplifier's loudness control. The amplifier's own volume can't be seen.")
                if model.loudness.followVolume {
                    LabeledContent("Listening level now", value: "\(max(0, Int((Float(model.loudness.listenDb) + model.followedVolumeDb).rounded()))) dB SPL")
                }
                Picker("Above 12.5 kHz", selection: modeBinding) {
                    Text("Fade the boost to flat (ISO 226 has no data there)").tag(0)
                    Text("Hold the 12.5 kHz boost up to 20 kHz").tag(1)
                    Text("Continue the slope, up to the bass boost").tag(2)
                }.disabled(!on)
                LoudnessCurveView(settings: model.loudness, volumeDb: model.followedVolumeDb)   // what the filter does with these settings
            }
        }
    }

    private func row(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double,
                     _ label: @escaping (Double) -> String) -> some View {
        HStack {
            if compact { Text(title).font(.caption).frame(width: 78, alignment: .leading) }
            Slider(value: value, in: range, step: step) { if !compact { Text(title) } }
                .controlSize(compact ? .small : .regular)
            Text(label(value.wrappedValue)).font(compact ? .caption : .body).monospacedDigit()
                .frame(width: compact ? 84 : 96, alignment: .trailing)
        }
    }
}

struct UpmixSliders: View {
    @EnvironmentObject var model: BridgeModel
    let compact: Bool

    var body: some View {
        let b = UpmixBindings(model: model)
        Group {
            slider("Surround", b.dbOff(\.surroundDb), -20...6, step: 0.5) { $0 <= -20 ? "Off" : String(format: "%+.1f dB", $0) }
            slider("Centre focus", b.up(\.center), 0...1, step: 0.05) {
                $0 < 0.05 ? "Phantom" : $0 > 0.95 ? "Locked" : String(format: "%.0f%%", $0 * 100)
            }
            slider("Front width", b.up(\.width), 0...1, step: 0.05) {
                abs($0 - 0.5) < 0.01 ? "As recorded" : String(format: "%.0f%%", $0 * 100)
            }
            slider("Subwoofer", b.dbOff(\.lfeDb), -20...6, step: 0.5) { $0 <= -20 ? "Off" : String(format: "%+.1f dB", $0) }
            if !compact {
                DisclosureGroup("Advanced") {
                    Picker("Bass crossover", selection: b.up(\.crossoverHz)) {
                        ForEach([60, 80, 100, 120, 150, 200, 250], id: \.self) { Text("\($0) Hz").tag($0) }
                    }
                    Picker("Bass to subwoofer", selection: b.up(\.lfeMove)) {
                        Text("Copy (main speakers keep it)").tag(false)
                        Text("Move (small main speakers)").tag(true)
                    }
                    slider("Rear delay", b.up(\.rearDelayMs), 0...30, step: 1) { $0 < 0.5 ? "Off" : String(format: "%.0f ms", $0) }
                    Picker("Rear high-cut", selection: b.up(\.rearHighcutHz)) {
                        Text("Off").tag(0)
                        ForEach([4000, 6000, 7000, 8000, 10000, 12000, 16000], id: \.self) { Text("\($0 / 1000) kHz").tag($0) }
                    }
                    note("""
                    Crossover: bass below it goes to the subwoofer channel (changing it causes a short dropout). \
                    Most AV receivers already send the speakers' bass to the subwoofer, so a strong subwoofer level \
                    can double the bass. Rear delay keeps sounds anchored at the front; the high-cut makes the rears \
                    read as room sound rather than as speakers you can point at.
                    """)
                }
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double,
                        _ label: @escaping (Double) -> String) -> some View {
        HStack {
            if compact { Text(title).font(.caption).frame(width: 78, alignment: .leading) }
            Slider(value: value, in: range, step: step) { if !compact { Text(title) } }
                .controlSize(compact ? .small : .regular)
            Text(label(value.wrappedValue)).font(compact ? .caption : .body).monospacedDigit()
                .frame(width: compact ? 70 : 84, alignment: .trailing)
        }
    }
}

struct AboutView: View {
    @State private var confirmUninstall = false
    @State private var removeBlackHole = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development build")
                note("Surround Bridge sends everything your Mac plays to your amp as Dolby Digital or DTS surround, upmixing stereo to 5.1 on the way. It's a sister app of Surround Player.")
                Link("Open the user manual", destination: URL(string: "https://github.com/willpaulsmith-maker/surround-bridge/blob/releases/Surround-Bridge-User-Manual.pdf")!)
            }
            Section {
                note("Apps play into the Surround Bridge audio device, built from the source code of BlackHole by Existential Audio Inc. under the GNU GPL v3. It isn't an official BlackHole build, and Existential Audio doesn't make or support it.")
                Link("BlackHole source code (GPL-3)", destination: URL(string: "https://github.com/ExistentialAudio/BlackHole")!)
                note("Audio processing uses FFmpeg, under the LGPL. \"Dolby Digital\" and \"DTS\" are trademarks of their owners; Surround Bridge isn't affiliated with or licensed by them.")
            } header: { Text("Credits") }
            Section {
                if BlackHoleSetup.driverInstalled {
                    Toggle("Also remove BlackHole 2ch (other apps may use it)", isOn: $removeBlackHole)
                }
                Button("Uninstall Surround Bridge…") { confirmUninstall = true }
            } header: { Text("Uninstall") }
        }
        .formStyle(.grouped)
        .confirmationDialog("Uninstall Surround Bridge?", isPresented: $confirmUninstall) {
            Button("Uninstall", role: .destructive) { Uninstaller.run(removeBlackHole: removeBlackHole) }
        } message: {
            Text(removeBlackHole ? "Removes the app, its audio device and BlackHole 2ch. macOS asks for your password." : "Removes the app and its audio device. macOS asks for your password.")
        }
    }
}


/// Works out the speakers' angle from their spacing and your distance (both in the same unit).
struct SpeakerAngleHelper: View {
    @Binding var span: Double
    @State private var apart = 2.0
    @State private var away = 2.0
    var body: some View {
        HStack {
            Text("Apart")
            TextField("", value: $apart, format: .number).frame(width: 52)
            Text("You from them")
            TextField("", value: $away, format: .number).frame(width: 52)
            Button("Work out the angle") {
                guard apart > 0, away > 0 else { return }
                span = min(120, max(20, (2 * atan(apart / 2 / away) * 180 / .pi).rounded()))
            }
        }
    }
}
