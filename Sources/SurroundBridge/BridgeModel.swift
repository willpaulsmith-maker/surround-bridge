// The app's model: settings, on/off, the Mac's output switching, device watching, status.
// The only place that calls the C bridge (BridgeCore: sb_*), always on `queue`, so the UI never
// waits for a device to switch formats.
import AppKit
import AVFoundation
import BridgeCore
import CoreAudio
import ServiceManagement
import SwiftUI

struct OutputDevice: Identifiable, Hashable {
    let uid: String
    let name: String
    let isHDMI: Bool
    var id: String { uid }
}

func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in String(cString: raw.bindMemory(to: CChar.self).baseAddress!) }
}

@MainActor
final class BridgeModel: ObservableObject {
    static let shared = BridgeModel()

    enum State: Equatable {
        case off, starting, running
        case needsPermission          // microphone access denied
        case noVirtualDevice          // neither our device nor BlackHole is there
        case noOutput                 // the chosen HDMI/optical device isn't connected
        case failed(String)
    }

    // settings (persisted). A separate suite can be named for test runs (never the user's own).
    static let defaults: UserDefaults = {
        if let suite = ProcessInfo.processInfo.environment["SURROUND_BRIDGE_DEFAULTS"], let d = UserDefaults(suiteName: suite) { return d }
        return .standard
    }()
    private var d: UserDefaults { Self.defaults }

    @Published var enabled: Bool = defaults.bool(forKey: "enabled") {
        didSet { d.set(enabled, forKey: "enabled"); if enabled != oldValue { apply() } }
    }
    @Published var outputUID: String = defaults.string(forKey: "outputUID") ?? "" {
        didSet {
            d.set(outputUID, forKey: "outputUID")
            if let o = outputs.first(where: { $0.uid == outputUID }) { d.set(o.name, forKey: "outputName") }
            if outputUID != oldValue { restartIfOn() }
        }
    }
    /// 0 Dolby Digital, 1 DTS, 2 multichannel PCM (HDMI receivers), 3 headphones (Mac 1.6.0; SB_CODEC_*)
    @Published var codec: Int = defaults.object(forKey: "codec") as? Int ?? 0 {
        didSet { d.set(codec, forKey: "codec"); if codec != oldValue { pushHeadphones(); refreshDevices(); restartIfOn() } }
    }
    // mono to surround (Mac 1.6.0, as Surround Player's): 0 off, 1 auto, 2 always; the room's level; 0 room, 1 small room
    @Published var monoMode: Int = defaults.object(forKey: "monoMode") as? Int ?? 1 {
        didSet { d.set(monoMode, forKey: "monoMode"); pushLoudness() }
    }
    @Published var monoAmountPct: Double = defaults.object(forKey: "monoAmountPct") as? Double ?? 50 {
        didSet { d.set(monoAmountPct, forKey: "monoAmountPct"); pushLoudness() }
    }
    @Published var monoSize: Int = defaults.object(forKey: "monoSize") as? Int ?? 0 {
        didSet { d.set(monoSize, forKey: "monoSize"); pushLoudness() }
    }
    // headphones (codec 3, Mac 1.6.0): the virtual room
    @Published var hpModel: Int = defaults.object(forKey: "hpModel") as? Int ?? 0 { didSet { d.set(hpModel, forKey: "hpModel"); pushHeadphones() } }
    @Published var hpRoom: Int = defaults.object(forKey: "hpRoom") as? Int ?? 1 { didSet { d.set(hpRoom, forKey: "hpRoom"); pushHeadphones() } }
    @Published var hpRoomPct: Double = defaults.object(forKey: "hpRoomPct") as? Double ?? 50 { didSet { d.set(hpRoomPct, forKey: "hpRoomPct"); pushHeadphones() } }
    @Published var hpBassDb: Double = defaults.object(forKey: "hpBassDb") as? Double ?? 0 { didSet { d.set(hpBassDb, forKey: "hpBassDb"); pushHeadphones() } }
    @Published var hpBrirEq: Bool = defaults.object(forKey: "hpBrirEq") as? Bool ?? true { didSet { d.set(hpBrirEq, forKey: "hpBrirEq"); pushHeadphones() } }
    /// Virtual surround on (default) or off: a plain stereo mix, to compare (Mac 1.6.2)
    // virtual surround speakers (codec 4, Mac 1.7.0): headphones mode with crosstalk cancellation for two speakers
    var isHeadphones: Bool { codec == 3 || codec == 4 }
    @Published var spkSpan: Double = defaults.object(forKey: "spkSpan") as? Double ?? 60 { didSet { d.set(spkSpan, forKey: "spkSpan"); pushHeadphones() } }
    @Published var spkStrength: Double = defaults.object(forKey: "spkStrength") as? Double ?? 80 { didSet { d.set(spkStrength, forKey: "spkStrength"); pushHeadphones() } }
    @Published var spkRoomPct: Double = defaults.object(forKey: "spkRoomPct") as? Double ?? 20 { didSet { d.set(spkRoomPct, forKey: "spkRoomPct"); pushHeadphones() } }
    @Published var hpVirtual: Bool = defaults.object(forKey: "hpVirtual") as? Bool ?? true { didSet { d.set(hpVirtual, forKey: "hpVirtual"); pushHeadphones() } }
    @Published var hpBrirPath: String = defaults.string(forKey: "hpBrirPath") ?? "" { didSet { d.set(hpBrirPath, forKey: "hpBrirPath") } }
    /// "", "loaded", or why the BRIR file was refused
    @Published var hpBrirStatus: String = ""
    var hpBrirText: String {
        let name = (hpBrirPath as NSString).lastPathComponent
        if hpBrirPath.isEmpty { return "No BRIR file chosen: the modelled room plays until you choose one." }
        if hpBrirStatus == "loaded" { return "Using \(name)." }
        if hpBrirStatus.isEmpty { return "\(name) (loading…)" }
        return "\(name) can't be used: \(hpBrirStatus). The modelled room plays instead."
    }

    private func pushHeadphones() {
        let spk = codec == 4
        var h = SBHeadphones(model: spk ? 0 : Int32(hpModel), room: Int32(hpRoom),
                             room_pct: Int32((spk ? spkRoomPct : hpRoomPct).rounded()),
                             bass_db: spk ? 0 : Float(hpBassDb), brir_eq: hpBrirEq ? 1 : 0, bypass: hpVirtual ? 0 : 1,
                             speakers: spk ? 1 : 0, spk_span: Int32(spkSpan.rounded()), spk_pct: Int32(spkStrength.rounded()))
        let bridge = self.bridge
        queue.async { sb_bridge_set_headphones(bridge, &h) }
    }

    /// Choose (or with nil, clear) the BRIR file; loaded on the bridge's queue (it takes a moment).
    func setBrirFile(_ path: String?) {
        hpBrirStatus = ""
        if let p = path { hpBrirPath = p; hpModel = 1 }
        let bridge = self.bridge
        queue.async {
            var err = [CChar](repeating: 0, count: 256)
            let rc = sb_bridge_load_brir(bridge, path, &err, Int32(err.count))
            let msg = rc == 0 ? nil : String(cString: err)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.hpBrirStatus = msg ?? (path == nil ? "" : "loaded")
                    if msg == nil && path == nil { self.hpBrirPath = "" }
                    self.pushHeadphones()
                }
            }
        }
    }

    private func initHeadphones() {
        pushHeadphones()
        guard !hpBrirPath.isEmpty else { return }
        let path = hpBrirPath
        let bridge = self.bridge
        queue.async {
            var err = [CChar](repeating: 0, count: 256)
            let ok = FileManager.default.fileExists(atPath: path)
            let rc = ok ? sb_bridge_load_brir(bridge, path, &err, Int32(err.count)) : -1
            let msg = !ok ? "the file isn't there any more" : rc == 0 ? nil : String(cString: err)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.hpBrirStatus = msg ?? "loaded" } }
        }
    }

    @Published var ac3Bitrate: Int = defaults.object(forKey: "ac3Bitrate") as? Int ?? 640 {
        didSet { d.set(ac3Bitrate, forKey: "ac3Bitrate"); if ac3Bitrate != oldValue { restartIfOn() } }
    }
    @Published var dtsBitrate: Int = defaults.object(forKey: "dtsBitrate") as? Int ?? 1509 {
        didSet { d.set(dtsBitrate, forKey: "dtsBitrate"); if dtsBitrate != oldValue { restartIfOn() } }
    }
    /// Point the Mac's sound output at the bridge while it's on (and back afterwards).
    @Published var autoSwitchOutput: Bool = defaults.object(forKey: "autoSwitchOutput") as? Bool ?? true {
        didSet { d.set(autoSwitchOutput, forKey: "autoSwitchOutput") }
    }
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            guard launchAtLogin != oldValue else { return }
            do { if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { lastError = "Launch at login: \(error.localizedDescription)" }
        }
    }
    /// Sliders apply live; turning the upmix on or off changes the encoder layout: restart.
    @Published var upmix = UpmixSettings.load(defaults, defaultMode: .music) {
        didSet {
            guard upmix != oldValue else { return }
            upmix.save(d)
            pushUpmix()
            if upmix.enabled != oldValue.enabled { restartIfOn() }
        }
    }

    /// ISO 226 loudness compensation (replaced the bass/treble tone controls): applied live, ramped in the engine.
    @Published var loudness = LoudnessSettings.load(defaults) {
        didSet {
            guard loudness != oldValue else { return }
            loudness.save(d)
            pushLoudness()
        }
    }

    // status
    @Published private(set) var state = State.off {
        didSet { if Self.debug && state != oldValue { FileHandle.standardError.write("[bridge] state: \(state) — \(statusLine)\n".data(using: .utf8)!) } }
    }
    @Published private(set) var outputs: [OutputDevice] = []
    @Published private(set) var virtualDeviceUID: String?
    @Published private(set) var status = SBStatus()
    @Published private(set) var outputDescription = ""
    @Published var lastError: String?

    private let bridge = sb_bridge_create()
    private let queue = DispatchQueue(label: "surround-bridge")
    private var listeners: [AudioObjectPropertyListenerBlock] = []
    private var timer: Timer?
    private var generation = 0                // invalidates a start that finished after a stop
    private static let debug = ProcessInfo.processInfo.environment["SURROUND_BRIDGE_DEBUG"] != nil

    private init() {
        pushUpmix()
        pushLoudness()
        initHeadphones()
        startVolumeWatch()
        refreshDevices()
        restoreOutputAfterCrash()
        listeners = AudioSystem.watch { [weak self] in MainActor.assumeIsolated { self?.devicesChanged() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartIfOn() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if ProcessInfo.processInfo.environment["SURROUND_BRIDGE_AUTOSTART"] != nil { enabled = true }
        if enabled { apply() }
    }

    var isRunning: Bool { state == .running }

    /// Short line for the menu: what's happening now.
    var statusLine: String {
        switch state {
        case .off: return "Off"
        case .starting: return "Starting…"
        case .running:
            let codecName = codec == 4 ? "Virtual speakers" : codec == 3 ? "Headphones" : codec == 2 ? "PCM" : codec == 1 ? "DTS" : "Dolby Digital"
            let oc = Int(status.out_channels)   // what goes out now (0: an older core)
            let lay = oc >= 8 ? "7.1" : oc >= 6 ? "5.1" : oc > 0 ? "stereo"
                : upmix.enabled ? "5.1" : (status.channels >= 6 ? "5.1" : "stereo")
            return "\(codecName) \(lay) → \(selectedOutput?.name ?? "output") · ~\(Int(status.latency_ms.rounded())) ms"
        case .needsPermission: return "Needs microphone access (see below)"
        case .noVirtualDevice: return "The Surround Bridge audio device isn't installed"
        case .noOutput: return "\(rememberedOutputName ?? "The HDMI/optical output") isn't connected"
        case .failed(let why): return why
        }
    }

    var selectedOutput: OutputDevice? {
        outputs.first { $0.uid == outputUID } ?? rememberedOutputName.flatMap { n in outputs.first { $0.name == n } }
    }
    private var rememberedOutputName: String? { d.string(forKey: "outputName") }

    // MARK: devices

    private func refreshDevices() {
        var raw = [PCDevice](repeating: PCDevice(), count: 64)
        let n = Int(sb_list_outputs(&raw, 64))
        // Dolby Digital, DTS and multichannel PCM need an HDMI / digital output; headphones (Mac 1.6.1) can use any output
        // (Bluetooth, USB, the headphone socket) except our own virtual device / BlackHole, which would feed back into itself
        let hp = isHeadphones
        outputs = raw.prefix(n).filter {
            if hp {
                let name = cString($0.name), uid = cString($0.uid)
                return uid != BlackHoleSetup.ownDeviceUID && !name.localizedCaseInsensitiveContains("BlackHole")
                    && name != "Surround Bridge"
            }
            return $0.is_hdmi != 0 || $0.has_compressed_formats != 0
        }
            .map { OutputDevice(uid: cString($0.uid), name: cString($0.name), isHDMI: $0.is_hdmi != 0) }
        var ins = [PCDevice](repeating: PCDevice(), count: 64)
        let ni = Int(sb_list_inputs(&ins, 64))
        // our own device (installed by the .pkg), else BlackHole 2ch (the fallback, see BlackHoleSetup)
        let uids = ins.prefix(ni).map { (uid: cString($0.uid), name: cString($0.name)) }
        virtualDeviceUID = uids.first { $0.uid == BlackHoleSetup.ownDeviceUID }?.uid
            ?? uids.first { $0.name.localizedCaseInsensitiveContains("BlackHole") }?.uid
        // first run: pick the only (or first) digital output
        if outputUID.isEmpty, let first = outputs.first { outputUID = first.uid }
    }

    /// The TV changes its device UID when it re-sends its EDID (input/mode change), so a missing
    /// output is looked up by name; the bridge restarts when it comes back.
    private func devicesChanged() {
        let had = selectedOutput
        refreshDevices()
        if let o = selectedOutput, o.uid != outputUID { outputUID = o.uid }   // same TV, new UID
        guard enabled else { return }
        switch state {
        case .running where selectedOutput == nil || had?.uid != selectedOutput?.uid:
            restartIfOn()
        case .noOutput, .noVirtualDevice, .failed:
            if selectedOutput != nil, virtualDeviceUID != nil { apply() }
        default:
            break
        }
    }

    // MARK: on / off

    private func restartIfOn() {
        guard enabled else { return }
        stopBridge { [weak self] in self?.apply() }
    }

    private func apply() {
        if enabled { start() } else { stopBridge(nil) }
    }

    private func start() {
        lastError = nil
        guard let input = virtualDeviceUID else { state = .noVirtualDevice; return }
        guard let output = selectedOutput else { state = .noOutput; return }
        // capturing the virtual device counts as recording: without permission CoreAudio would block
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            state = .starting
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    let m = BridgeModel.shared
                    if ok { m.start() } else { m.state = .needsPermission }
                } }
            }
            return
        default:
            state = .needsPermission
            return
        }
        state = .starting
        generation += 1
        let gen = generation
        let codec = Int32(self.isHeadphones ? SB_CODEC_HEADPHONES : self.codec == 2 ? SB_CODEC_PCM : self.codec == 1 ? SB_CODEC_DTS : SB_CODEC_AC3)
        let ac3 = Int32(ac3Bitrate), dts = Int32(dtsBitrate)
        let bridge = self.bridge
        queue.async {
            var cfg = SBConfig()
            cfg.codec = codec
            cfg.ac3_bitrate_kbps = ac3
            cfg.dts_bitrate_kbps = dts
            var err = [CChar](repeating: 0, count: 512)
            let rc = input.withCString { inp in
                output.uid.withCString { out -> Int32 in
                    cfg.input_uid = inp
                    cfg.output_uid = out
                    return sb_bridge_start(bridge, &cfg, &err, 512)
                }
            }
            var st = SBStatus()
            sb_bridge_status(bridge, &st)
            let message = String(cString: err)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let m = BridgeModel.shared
                guard gen == m.generation, m.enabled else { return }
                if rc == 0 {
                    m.status = st
                    m.outputDescription = cString(st.output)
                    m.state = .running
                    m.switchOutputToBridge()
                } else {
                    m.state = .failed(message.isEmpty ? "Could not start" : message)
                }
            } }
        }
    }

    private func stopBridge(_ then: (() -> Void)?) {
        generation += 1
        restoreOutput()
        let bridge = self.bridge
        queue.async {
            sb_bridge_stop(bridge)   // gives the HDMI device back (format, exclusive access)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let m = BridgeModel.shared
                if !m.enabled { m.state = .off }
                then?()
            } }
        }
    }

    /// Quit / SIGTERM: synchronous, so the device and the Mac's output are restored before exit.
    func shutdown() {
        restoreOutput()
        queue.sync { sb_bridge_stop(bridge) }
    }

    /// The Surround Bridge device's volume (dB, 0 = full): what Follow the volume follows. The device
    /// applies it to what apps play, before the bridge, like the volume knob a loudness control sits on.
    @Published private(set) var followedVolumeDb: Float = 0
    private var volumeTimer: Timer?
    private func startVolumeWatch() {
        volumeTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.loudness.followVolume, let uid = self.virtualDeviceUID,
                      let id = AudioSystem.device(uid: uid), let v = AudioSystem.outputVolumeDb(id),
                      abs(v - self.followedVolumeDb) >= 0.1 else { return }
                self.followedVolumeDb = v
                self.pushLoudness()
            }
        }
    }

    private func pushLoudness() {
        var l = loudness.engine(volumeDb: followedVolumeDb)
        let pre = Float(min(0, max(-12, loudness.preGainDb)))
        let vocal = loudness.vocal ? Float(min(200, max(0, loudness.vocalAmountPct))) : 0
        let duck: Int32 = loudness.vocalDuck ? 1 : 0
        let mMode = Int32(monoMode), mAmt = Int32(monoAmountPct.rounded()), mSmall = Int32(monoSize)
        let bridge = self.bridge
        queue.async {
            sb_bridge_set_mono(bridge, mMode, mAmt, mSmall)
            sb_bridge_set_loudness(bridge, &l)
            sb_bridge_set_pregain(bridge, pre)
            sb_bridge_set_vocal(bridge, vocal)
            sb_bridge_set_vocal_duck(bridge, duck)
        }
    }

    private func pushUpmix() {
        var u = upmix.engine
        let bridge = self.bridge
        queue.async { sb_bridge_set_upmix(bridge, &u) }
    }

    // MARK: the Mac's sound output

    /// While on, apps must play into the virtual device (the HDMI device is ours, exclusively).
    /// What was selected before is remembered, also on disk in case the app is killed.
    private func switchOutputToBridge() {
        guard autoSwitchOutput, let vuid = virtualDeviceUID, let vid = AudioSystem.device(uid: vuid) else { return }
        if let cur = AudioSystem.defaultOutput, cur != vid, let cuid = AudioSystem.uid(of: cur) {
            d.set(cuid, forKey: "restoreOutputUID")
            if let s = AudioSystem.systemOutput, let suid = AudioSystem.uid(of: s) { d.set(suid, forKey: "restoreSystemOutputUID") }
        }
        _ = AudioSystem.setDefaultOutput(vid)
        _ = AudioSystem.setSystemOutput(vid)
    }

    private func restoreOutput() {
        guard let vuid = virtualDeviceUID, let vid = AudioSystem.device(uid: vuid) else { return }
        // only if it's still pointing at us (the user may have picked something else meanwhile)
        if AudioSystem.defaultOutput == vid, let uid = d.string(forKey: "restoreOutputUID"), let id = AudioSystem.device(uid: uid) {
            _ = AudioSystem.setDefaultOutput(id)
        }
        if AudioSystem.systemOutput == vid, let uid = d.string(forKey: "restoreSystemOutputUID"), let id = AudioSystem.device(uid: uid) {
            _ = AudioSystem.setSystemOutput(id)
        }
        d.removeObject(forKey: "restoreOutputUID")
        d.removeObject(forKey: "restoreSystemOutputUID")
    }

    /// A previous run was killed while on: put the Mac's output back unless we're turning on again.
    private func restoreOutputAfterCrash() {
        if !enabled, d.string(forKey: "restoreOutputUID") != nil { restoreOutput() }
    }

    // MARK: status

    private func tick() {
        guard state == .running else { return }
        var st = SBStatus()
        let bridge = self.bridge
        queue.async {
            sb_bridge_status(bridge, &st)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let m = BridgeModel.shared
                guard m.state == .running else { return }
                m.status = st
                if st.running == 0 { m.restartIfOn() }   // the pipeline stopped by itself (device gone)
                if Self.debug {
                    FileHandle.standardError.write(("[bridge] \(m.statusLine) | buffer \(String(format: "%.1f", st.buffer_ms)) ms, drift "
                        + "\(String(format: "%+.0f", st.drift_ppm)) ppm, overruns \(st.overruns), jumps \(st.jumps), upmix \(st.upmixing) | "
                        + "default output \(AudioSystem.defaultOutput.map(AudioSystem.name) ?? "-")\n").data(using: .utf8)!)
                }
            } }
        }
    }

    /// Input level per channel, 0...1 for the meters (-60 dB .. 0 dB).
    func meter(_ ch: Int) -> Double {
        guard state == .running, ch < Int(status.channels) else { return 0 }
        let db = withUnsafeBytes(of: status.peak_db) { $0.bindMemory(to: Float.self)[ch] }
        return max(0, min(1, (Double(db) + 60) / 60))
    }
}
