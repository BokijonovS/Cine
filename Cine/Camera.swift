import AVFoundation
import Photos
import SwiftUI
import UIKit
import VideoToolbox

// MARK: - What the screen reads

/// Readings that change every frame: timecode, audio and the histogram.
/// Kept apart from `Live` so they only redraw the small views that show them.
final class Meters: ObservableObject {
    @Published var frames = 0
    @Published var audio: [Float] = [-90, -90]
    @Published var hist = Histogram()
}

struct Histogram: Equatable {
    static let bins = 64, waveCols = 64, waveRows = 32
    var luma = [Float](repeating: 0, count: bins)
    var r = [Float](repeating: 0, count: bins)
    var g = [Float](repeating: 0, count: bins)
    var b = [Float](repeating: 0, count: bins)
    /// Waveform density, `waveCols` columns of `waveRows` cells, bottom row first.
    var wave = [Float](repeating: 0, count: waveCols * waveRows)
}

struct Clip: Equatable {
    var url: URL
    var duration: Double
    var thumb: UIImage?
}

/// Slower state: what this iPhone can do, what Auto picked, and recording.
final class Live: ObservableObject {
    @Published var denied = false
    @Published var recording = false
    @Published var autoISO: Double?
    @Published var autoKelvin: Double?
    @Published var autoTint: Double?
    @Published var autoFocus: Double?
    @Published var lenses: ClosedRange<Double> = 13...120
    @Published var fpsAvailable: Set<Int> = [24, 25, 30, 48, 50, 60]
    @Published var codecs: Set<Codec> = Set(Codec.allCases)
    @Published var colors: Set<ColorMode> = Set(ColorMode.allCases)
    /// What is really being recorded, e.g. "HD · 24p · ProRes HQ".
    @Published var actual = "HD · 24p · ProRes HQ"
    /// Set when the iPhone could not do what Settings asks and something else was used.
    @Published var note: String?
    /// A problem worth showing over the picture for a moment (e.g. a take failed).
    @Published var alert: String?
    @Published var mediaSeconds: Double = 0
    @Published var lastClip: Clip?
    @Published var input = "Built-in"
    /// The colour mode really being shot.
    @Published var color: ColorMode = .sdr
    /// Microphone access was refused: clips are recorded without sound.
    @Published var micOff = false
    /// What each lens of this iPhone can do, read from AVFoundation.
    @Published var lensInfo: [LensInfo] = []
}

/// The limits of one lens, as the hardware reports them.
struct LensInfo: Identifiable {
    var id: String { name }
    var name: String
    var mm: Double
    var iso: ClosedRange<Double>
    var fastest: Double
    var slowest: Double
    var maxFPS: Int
    var closestCM: Int
    var log: Bool
    var hlg: Bool
    var stabilization: [String]

    init(mm: Double, device d: AVCaptureDevice) {
        let fs = d.formats
        name = d.localizedName
        self.mm = mm
        let lo = Double(fs.map(\.minISO).min() ?? 0), hi = Double(fs.map(\.maxISO).max() ?? 0)
        iso = min(lo, hi)...max(lo, hi)
        fastest = fs.map { $0.minExposureDuration.seconds }.min() ?? 0
        slowest = fs.map { $0.maxExposureDuration.seconds }.max() ?? 0
        maxFPS = Int(fs.flatMap { $0.videoSupportedFrameRateRanges.map(\.maxFrameRate) }.max() ?? 0)
        closestCM = d.minimumFocusDistance > 0 ? d.minimumFocusDistance / 10 : 0
        log = fs.contains { $0.supportedColorSpaces.contains(.appleLog) }
        hlg = fs.contains { $0.supportedColorSpaces.contains(.HLG_BT2020) }
        let modes: [(AVCaptureVideoStabilizationMode, String)] = [(.standard, "Standard"), (.cinematic, "Cinematic"), (.cinematicExtended, "Cinematic Extended")]
        stabilization = modes.filter { m in fs.contains { $0.isVideoStabilizationModeSupported(m.0) } }.map(\.1)
    }
}

/// What a tap or long press on the picture measured.
struct SpotResult {
    var metres: Double?
    var iso: Double?
    var kelvin: Double?
    var tint: Double?
}

/// Anything that wants each camera frame (the monitor).
protocol FrameSink: AnyObject {
    /// `rotated`: the buffer is the sensor's landscape picture and has to be
    /// turned a quarter clockwise to stand upright (true for the real camera).
    func push(_ pixels: CVPixelBuffer, rotated: Bool)
    /// What the camera really shoots, which can differ from Settings when the
    /// iPhone can't do what was asked (no Apple Log on non-Pro models).
    func source(color: ColorMode)
}

// MARK: - The camera

/// Runs the capture session and writes clips. All camera work happens on `q`.
///
/// Held upright, the sensor sees a tall picture. With Vertical video off the
/// clip is a level 16:9 band cut from the middle of it, like Blackmagic Camera:
/// the source is the 4K picture, so the band is 2160 pixels wide and is saved
/// as 1920 × 1080. With Vertical video on, the whole tall picture is saved.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let live = Live()
    let meters = Meters()
    weak var sink: FrameSink?

    private let session = AVCaptureSession()
    private let q = DispatchQueue(label: "cine.camera", qos: .userInitiated)
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    private var device: AVCaptureDevice?
    private var deviceInput: AVCaptureDeviceInput?
    /// The phone's real back lenses and their focal lengths (13 mm ultra-wide,
    /// 24 mm main, and a telephoto on Pro models). Like Blackmagic Camera, each
    /// is used on its own: only a single real lens takes manual shutter, ISO,
    /// white balance and focus, which Apple's lens-switching camera refuses.
    private var lenses: [(mm: Double, device: AVCaptureDevice)] = []
    private var timer: DispatchSourceTimer?

    // The latest choices, copied in from the main thread. Read only on `q`.
    private var setup = Setup()
    private var shot = Shot()
    private var configured = false

    // Recording, only touched on `q`.
    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var audioIn: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var transfer: VTPixelTransferSession?
    private var firstPTS: CMTime?
    private var writingFPS = 24
    private var frameCount = 0
    /// The colour mode the camera is really shooting.
    private var shooting: ColorMode = .sdr

    // Tap to set, only touched on `q`. Points are in the sensor's buffer, 0…1.
    private var meterPoint: CGPoint?
    private var meterSteps = 0
    private var meterNextFrame = 0
    private var meterDone: ((SpotResult) -> Void)?
    private var focusStarted: CFTimeInterval?
    private var focusDone: ((SpotResult) -> Void)?
    private var wbPoint: CGPoint?
    private var wbDone: ((SpotResult) -> Void)?
    private var lastAudioPublish: CFTimeInterval = 0

    // MARK: start

    func start(setup: Setup, shot: Shot) {
        q.async {
            self.setup = setup
            self.shot = shot
        }
        Clips.removeEmpty()
        Clips.loadLast { clip in self.live.lastClip = clip }
        #if targetEnvironment(simulator)
        startStandIn()
        #else
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { DispatchQueue.main.async { self.live.denied = true }; return }
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                DispatchQueue.main.async { self.live.micOff = !mic }
                self.q.async {
                    self.configure()
                    if !self.session.isRunning { self.session.startRunning() }
                    self.startTimer()
                }
            }
        }
        #endif
    }

    /// Settings changed. Only the ones that change the picture rebuild the session.
    func apply(setup new: Setup) {
        q.async {
            let old = self.setup
            self.setup = new
            guard self.configured, self.writer == nil else { return }
            if old.resolution != new.resolution || old.color != new.color || old.verticalVideo != new.verticalVideo {
                self.session.beginConfiguration()
                self.chooseFormat()
                self.session.commitConfiguration()
                self.applyAll()
            } else if old.stabilization != new.stabilization {
                self.applyStabilization()
            }
            self.publishCapabilities()
        }
    }

    /// The values from the camera screen changed.
    func apply(shot new: Shot) {
        q.async {
            let old = self.shot
            self.shot = new
            guard self.configured else { return }
            if old.fps != new.fps, self.writer == nil {
                self.session.beginConfiguration()
                self.chooseFormat()
                self.session.commitConfiguration()
                self.applyAll()
                return
            }
            if old.shutterAngle != new.shutterAngle || old.iso != new.iso || old.isoAuto != new.isoAuto { self.applyExposure() }
            if old.kelvin != new.kelvin || old.tint != new.tint || old.wbAuto != new.wbAuto { self.applyWhiteBalance() }
            if old.focusDistance != new.focusDistance || old.focusAuto != new.focusAuto { self.applyFocus() }
            if old.lensMM != new.lensMM {
                let next = self.lens(for: new.lensMM).device
                if let next, next != self.device, self.writer == nil {
                    // A different real lens: a short cut, like switching lenses in Blackmagic.
                    self.session.beginConfiguration()
                    self.attach(next)
                    self.chooseFormat()
                    self.session.commitConfiguration()
                    self.applyAll()
                    self.publishCapabilities()
                } else {
                    self.applyZoom(ramp: true)
                }
            }
        }
    }

    // MARK: session

    private func configure() {
        session.beginConfiguration()
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        lenses = Self.findLenses()
        attach(lens(for: shot.lensMM).device)
        if let mic = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
            session.addInput(input)
        }
        videoOut.alwaysDiscardsLateVideoFrames = true
        videoOut.setSampleBufferDelegate(self, queue: q)
        audioOut.setSampleBufferDelegate(self, queue: q)
        if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
        if session.canAddOutput(audioOut) { session.addOutput(audioOut) }
        chooseFormat()
        session.commitConfiguration()
        for l in lenses {
            let c = l.device
            Diag.log("lens \(Int(l.mm))mm \(c.localizedName): custom exposure \(c.isExposureModeSupported(.custom)), WB gains \(c.isLockingWhiteBalanceWithCustomDeviceGainsSupported), focus position \(c.isLockingFocusWithCustomLensPositionSupported)")
        }
        let info = lenses.map { LensInfo(mm: $0.mm, device: $0.device) }
        DispatchQueue.main.async { self.live.lensInfo = info }
        configured = true
        observe()
        applyAll()
        publishCapabilities()
    }

    // MARK: interruptions

    private var observers: [NSObjectProtocol] = []

    /// A take must never be lost: a phone call, locking the phone, leaving the
    /// app or a camera error ends it and saves the file. The camera restarts after.
    private func observe() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in
            self?.q.async { self?.stopTake(because: "the camera was interrupted") }
        })
        observers.append(nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] n in
            Diag.log("session error \(String(describing: n.userInfo?[AVCaptureSessionErrorKey]))")
            self?.q.async {
                guard let self else { return }
                self.stopTake(because: "the camera had an error")
                if !self.session.isRunning { self.session.startRunning() }
            }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.q.async { self?.stopTake(because: "Cine left the screen") }
        })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.q.async {
                guard let self, self.configured, !self.session.isRunning else { return }
                self.session.startRunning()
            }
        })
    }

    /// Ends a take that something outside Cine cut short, so the file is saved.
    private func stopTake(because reason: String) {
        guard writer != nil else { return }
        Diag.log("take stopped: \(reason)")
        endRecording()
        DispatchQueue.main.async { self.live.alert = "Recording stopped because \(reason). The take is saved." }
    }

    private func applyAll() {
        applyStabilization()
        applyExposure()
        applyWhiteBalance()
        applyFocus()
        applyZoom(ramp: false)
    }

    private static func findLenses() -> [(mm: Double, device: AVCaptureDevice)] {
        func back(_ t: AVCaptureDevice.DeviceType) -> AVCaptureDevice? { AVCaptureDevice.default(t, for: .video, position: .back) }
        var out: [(mm: Double, device: AVCaptureDevice)] = []
        if let u = back(.builtInUltraWideCamera) { out.append((13, u)) }
        if let w = back(.builtInWideAngleCamera) { out.append((24, w)) }
        if let t = back(.builtInTelephotoCamera) {
            // How far the tele reaches, from the switch points of the phone's own
            // lens-switching camera (e.g. [2, 8] = ultra-wide → main → 4× tele).
            var teleMM = 77.0
            if let v = back(.builtInTripleCamera) {
                let z = v.virtualDeviceSwitchOverVideoZoomFactors.map { Double(truncating: $0) }
                if z.count == 2 { teleMM = 24 * z[1] / z[0] }
            } else if let v = back(.builtInDualCamera), let f = v.virtualDeviceSwitchOverVideoZoomFactors.first {
                teleMM = 24 * Double(truncating: f)
            }
            out.append((teleMM, t))
        }
        return out
    }

    /// The longest lens that is no longer than the focal length asked for.
    private func lens(for mm: Double) -> (mm: Double, device: AVCaptureDevice?) {
        if let l = lenses.last(where: { $0.mm <= mm + 0.01 }) ?? lenses.first { return (l.mm, l.device) }
        return (24, AVCaptureDevice.default(for: .video))
    }

    /// Puts a lens on the session. Call inside begin/commitConfiguration.
    private func attach(_ d: AVCaptureDevice?) {
        guard let d else { return }
        if let old = deviceInput { session.removeInput(old); deviceInput = nil }
        device = d
        if let input = try? AVCaptureDeviceInput(device: d), session.canAddInput(input) {
            session.addInput(input)
            deviceInput = input
        }
    }

    /// The 4K picture is needed for the upright 16:9 crop; vertical HD can use 1080p.
    private var wantsUHD: Bool { !setup.verticalVideo || setup.resolution == .uhd }

    private func chooseFormat() {
        guard let d = device else { return }
        let fps = shot.fps
        var tries: [(Bool, ColorMode, Int)] = [(wantsUHD, setup.color, fps), (!wantsUHD, setup.color, fps)]
        if setup.color != .sdr { tries += [(wantsUHD, .sdr, fps), (!wantsUHD, .sdr, fps)] }
        tries += [(wantsUHD, .sdr, 30), (false, .sdr, 30)]
        var picked: (AVCaptureDevice.Format, Bool, ColorMode, Int)?
        for (uhd, color, f) in tries {
            if let format = format(d, uhd: uhd, fps: f, color: color) { picked = (format, uhd, color, f); break }
        }
        guard let (format, uhd, color, f) = picked else { return }
        shooting = color
        sink?.source(color: color)

        guard (try? d.lockForConfiguration()) != nil else { return }
        d.activeFormat = format
        d.activeColorSpace = color == .log ? .appleLog : color == .hdr ? .HLG_BT2020 : .sRGB
        let frame = CMTime(value: 1, timescale: CMTimeScale(f))
        // Min may never exceed max, so widen in the right order.
        if frame > d.activeVideoMaxFrameDuration {
            d.activeVideoMaxFrameDuration = frame
            d.activeVideoMinFrameDuration = frame
        } else {
            d.activeVideoMinFrameDuration = frame
            d.activeVideoMaxFrameDuration = frame
        }
        d.unlockForConfiguration()

        let sub = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        if videoOut.availableVideoPixelFormatTypes.contains(sub) {
            videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: sub]
        }

        var notes: [String] = []
        if color != setup.color { notes.append("\(setup.color.rawValue) isn't available at \(f) fps on this iPhone, so it records \(color.rawValue).") }
        if f != fps { notes.append("\(fps) fps isn't available here, so it records \(f) fps.") }
        if setup.verticalVideo && setup.resolution == .uhd && !uhd { notes.append("4K isn't available at \(f) fps, so it records HD.") }
        if !setup.verticalVideo && !uhd { notes.append("The 4K picture isn't available at \(f) fps, so the 16:9 crop is softer.") }
        let res = setup.verticalVideo ? (uhd ? "4K" : "HD") : "HD"
        let codec = usableCodec()
        DispatchQueue.main.async {
            self.live.note = notes.isEmpty ? nil : notes.joined(separator: " ")
            self.live.actual = "\(res) · \(f)p · \(codec.short)"
            self.live.color = color
        }
    }

    private func format(_ d: AVCaptureDevice, uhd: Bool, fps: Int, color: ColorMode) -> AVCaptureDevice.Format? {
        let width: Int32 = uhd ? 3840 : 1920
        let x420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let v420 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let f420 = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let fits = d.formats.filter { f in
            let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard dims.width == width, dims.height == width * 9 / 16 else { return false }
            guard f.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate + 0.01 }) else { return false }
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            switch color {
            case .log: return f.supportedColorSpaces.contains(.appleLog)
            case .hdr: return sub == x420 && f.supportedColorSpaces.contains(.HLG_BT2020)
            case .sdr: return (sub == v420 || sub == f420) && f.supportedColorSpaces.contains(.sRGB)
            }
        }
        // Prefer video range (what editors expect) and formats that are not binned.
        let score = { (f: AVCaptureDevice.Format) -> Int in
            (CMFormatDescriptionGetMediaSubType(f.formatDescription) == f420 ? 2 : 0) + (f.isVideoBinned ? 1 : 0)
        }
        return fits.min { score($0) < score($1) }
    }

    private func usableCodec() -> Codec {
        let available = videoOut.availableVideoCodecTypesForAssetWriter(writingTo: .mov)
        for c in [setup.codec, .hevc, .h264] where available.contains(c.av) { return c }
        return .h264
    }

    private func publishCapabilities() {
        guard let d = device else { return }
        let available = videoOut.availableVideoCodecTypesForAssetWriter(writingTo: .mov)
        let codecs = Set(Codec.allCases.filter { available.contains($0.av) })
        let colors = Set(ColorMode.allCases.filter { c in d.formats.contains { f in
            c == .sdr || f.supportedColorSpaces.contains(c == .log ? .appleLog : .HLG_BT2020) } })
        let fps = Set([24, 25, 30, 48, 50, 60].filter { format(d, uhd: wantsUHD, fps: $0, color: .sdr) != nil || format(d, uhd: !wantsUHD, fps: $0, color: .sdr) != nil })
        let minMM = lenses.first?.mm ?? 24
        let maxMM = min(120, max(72, (lenses.last?.mm ?? 24) * 1.5))
        DispatchQueue.main.async {
            self.live.codecs = codecs
            self.live.colors = colors
            self.live.fpsAvailable = fps
            self.live.lenses = minMM...maxMM
            self.live.input = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "Built-in"
        }
    }

    // MARK: controls

    private func applyStabilization() {
        guard let c = videoOut.connection(with: .video), c.isVideoStabilizationSupported else { return }
        c.preferredVideoStabilizationMode = [.off, .standard, .cinematic][Stabilization.allCases.firstIndex(of: setup.stabilization) ?? 0]
    }

    private var shutterSeconds: Double { shot.shutterAngle / 360 / Double(max(shot.fps, 1)) }

    private func applyExposure(iso autoISO: Float? = nil) {
        guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
        defer { d.unlockForConfiguration() }
        let f = d.activeFormat
        let longest = min(f.maxExposureDuration.seconds, 1 / Double(max(shot.fps, 1)))
        let seconds = min(max(shutterSeconds, f.minExposureDuration.seconds), longest)
        let duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000)
        let wanted = autoISO ?? (shot.isoAuto ? d.iso : Float(shot.iso))
        let iso = min(max(wanted, f.minISO), f.maxISO)
        if d.isExposureModeSupported(.custom) {
            d.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
        }
    }

    private func applyWhiteBalance() {
        guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
        defer { d.unlockForConfiguration() }
        if shot.wbAuto || !d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
            if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }
            return
        }
        let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: Float(shot.kelvin), tint: Float(shot.tint))
        var g = d.deviceWhiteBalanceGains(for: tt)
        let top = d.maxWhiteBalanceGain
        g.redGain = min(max(g.redGain, 1), top)
        g.greenGain = min(max(g.greenGain, 1), top)
        g.blueGain = min(max(g.blueGain, 1), top)
        d.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
    }

    /// iPhone's lens position runs from 0 (the closest it can focus) to 1 (far).
    /// The lens moves about evenly in dioptres (1 / metres), so a distance maps
    /// to how far it sits between the lens's closest focus and infinity.
    /// Close, not calibrated: the marks are a guide, like on a cine lens.
    static func lensPosition(metres: Double, closestMM: Int) -> Float {
        let most = 1000 / Double(closestMM > 0 ? closestMM : 120)   // dioptres at the closest focus
        return Float(min(1, max(0, 1 - (1 / max(metres, 0.01)) / most)))
    }

    static func metres(lensPosition lp: Float, closestMM: Int) -> Double {
        let most = 1000 / Double(closestMM > 0 ? closestMM : 120)
        let dioptres = (1 - Double(lp)) * most
        return dioptres < 0.05 ? 1000 : 1 / dioptres
    }

    private func applyFocus() {
        guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
        defer { d.unlockForConfiguration() }
        if shot.focusAuto {
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        } else if d.isLockingFocusWithCustomLensPositionSupported {
            let lp = Self.lensPosition(metres: shot.focusDistance, closestMM: d.minimumFocusDistance)
            d.setFocusModeLocked(lensPosition: lp, completionHandler: nil)
        }
    }

    /// 13 mm is the ultra-wide (0.5×), 24 mm the main lens (1×).
    static func zoomFactor(mm: Double) -> Double {
        mm >= 24 ? mm / 24 : 0.5 + (mm - 13) / 11 * 0.5
    }

    private func applyZoom(ramp: Bool) {
        guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
        defer { d.unlockForConfiguration() }
        // Zoom on the lens in use, e.g. 35 mm on the 24 mm main lens is 35 / 24.
        let current = lenses.first { $0.device == d }?.mm ?? 24
        let wanted = CGFloat(max(1, shot.lensMM / current))
        let target = min(max(wanted, d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
        if ramp { d.ramp(toVideoZoomFactor: target, withRate: 8) } else { d.videoZoomFactor = target }
    }

    /// Five times a second: Auto ISO holds the shutter you chose and moves ISO
    /// toward a good exposure, and the readouts of everything on Auto update.
    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.5, repeating: 0.2)
        var tick = 0
        t.setEventHandler { [weak self] in
            guard let self, let d = self.device else { return }
            tick += 1
            if let started = self.focusStarted, CACurrentMediaTime() - started > 0.25,
               !d.isAdjustingFocus || CACurrentMediaTime() - started > 2 {
                self.focusStarted = nil
                let m = Self.metres(lensPosition: d.lensPosition, closestMM: d.minimumFocusDistance)
                let done = self.focusDone; self.focusDone = nil
                DispatchQueue.main.async { done?(SpotResult(metres: m)) }
            }
            if self.shot.isoAuto, self.meterPoint == nil, d.exposureMode == .custom, !d.isAdjustingExposure {
                let offset = d.exposureTargetOffset   // EV; positive means brighter than metered
                if abs(offset) > 0.08 {
                    let next = d.iso * powf(2, -offset * 0.6)
                    self.applyExposure(iso: next)
                }
            }
            // Reading Kelvin from gains outside 1…max throws (and quits the app),
            // which happens for a moment while the camera switches formats.
            var g = d.deviceWhiteBalanceGains
            let top = d.maxWhiteBalanceGain
            g.redGain = min(max(g.redGain, 1), top)
            g.greenGain = min(max(g.greenGain, 1), top)
            g.blueGain = min(max(g.blueGain, 1), top)
            let tt = d.temperatureAndTintValues(for: g)
            let iso = Double(d.iso), lp = Double(d.lensPosition), closest = d.minimumFocusDistance
            let media = tick % 10 == 1 ? self.mediaSeconds() : nil
            let route = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName
            DispatchQueue.main.async {
                self.live.autoISO = iso
                self.live.autoKelvin = Double(tt.temperature)
                self.live.autoTint = Double(tt.tint)
                self.live.autoFocus = Self.metres(lensPosition: Float(lp), closestMM: closest)
                if let media { self.live.mediaSeconds = media }
                if let route, route != self.live.input { self.live.input = route }
            }
        }
        t.resume()
        timer = t
    }

    /// Recording time left on the phone at the current settings.
    private func mediaSeconds() -> Double {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let free = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        let pixels: Double = setup.verticalVideo ? (wantsUHD ? 3840 * 2160 : 1920 * 1080) : 1920 * 1080
        let bytesPerSecond = pixels * usableCodec().bitsPerPixel * Double(shot.fps) / 8 + 24_000
        return Double(free) / bytesPerSecond
    }

    // MARK: tap to set

    /// A tap on the picture: focus on that spot, and set exposure so it sits at
    /// a normal brightness. Both are measured once and then held, so nothing
    /// drifts mid-take. Only ISO moves: the shutter angle stays as you set it.
    /// `point` is in the sensor's buffer, 0…1 (the same as point of interest).
    func spot(_ point: CGPoint, focus: @escaping (SpotResult) -> Void, exposure: @escaping (SpotResult) -> Void) {
        #if targetEnvironment(simulator)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { focus(SpotResult(metres: 1.4)); exposure(SpotResult(iso: 400)) }
        #else
        q.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.autoFocus) {
                d.focusPointOfInterest = point
                d.focusMode = .autoFocus          // one pass, then it stays put
                self.focusStarted = CACurrentMediaTime()
                self.focusDone = focus
            }
            d.unlockForConfiguration()
            self.meterPoint = point
            self.meterSteps = 0
            self.meterNextFrame = self.frameCount
            self.meterDone = exposure
        }
        #endif
    }

    /// A long press: white balance from that spot, for something white or grey.
    func whiteBalance(at point: CGPoint, done: @escaping (SpotResult) -> Void) {
        #if targetEnvironment(simulator)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { done(SpotResult(kelvin: 5200, tint: 4)) }
        #else
        q.async { self.wbPoint = point; self.wbDone = done }
        #endif
    }

    /// One metering step: how far the spot is from middle grey, in stops, and
    /// ISO moved by that much. Repeats until it is within a sixth of a stop.
    private func meterStep(_ pb: CVPixelBuffer) {
        guard let p = meterPoint, let d = device, let s = sample(pb, at: p) else { return }
        let now = linear(s.y), target = linear(middleGrey)
        let ev = max(-4, min(4, log2(max(target, 1e-4) / max(now, 1e-4))))
        let next = min(max(d.iso * Float(pow(2, ev)), d.activeFormat.minISO), d.activeFormat.maxISO)
        meterSteps += 1
        if abs(ev) < 0.17 || meterSteps >= 7 || abs(next - d.iso) < 1 {
            meterPoint = nil
            let done = meterDone; meterDone = nil
            let iso = Double(d.iso).rounded()
            DispatchQueue.main.async { done?(SpotResult(iso: iso)) }
            return
        }
        applyExposure(iso: next)
        meterNextFrame = frameCount + 4               // let the new ISO reach the picture
    }

    private func whiteBalanceStep(_ pb: CVPixelBuffer, at p: CGPoint) {
        wbPoint = nil
        let done = wbDone; wbDone = nil
        guard let d = device, let s = sample(pb, at: p), (try? d.lockForConfiguration()) != nil else { return }
        defer { d.unlockForConfiguration() }
        let r = max(linear(s.r), 1e-4), g = max(linear(s.g), 1e-4), b = max(linear(s.b), 1e-4)
        // Scale red and blue so the spot comes out neutral.
        var gains = d.deviceWhiteBalanceGains
        gains.redGain *= Float(g / r)
        gains.blueGain *= Float(g / b)
        let low = min(gains.redGain, gains.greenGain, gains.blueGain)
        gains.redGain /= low; gains.greenGain /= low; gains.blueGain /= low
        let top = d.maxWhiteBalanceGain
        gains.redGain = min(gains.redGain, top); gains.greenGain = min(gains.greenGain, top); gains.blueGain = min(gains.blueGain, top)
        if d.isLockingWhiteBalanceWithCustomDeviceGainsSupported { d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil) }
        let tt = d.temperatureAndTintValues(for: gains)
        let k = Double(min(max(tt.temperature, 2000), 10000)), t = Double(min(max(tt.tint, -50), 50))
        DispatchQueue.main.async { done?(SpotResult(kelvin: k, tint: t)) }
    }

    /// Middle grey as a signal value in the colour mode being shot.
    private var middleGrey: Double {
        switch shooting { case .sdr: 0.41; case .log: 0.488; case .hdr: 0.38 }
    }

    /// Signal value to scene light, for the colour mode being shot.
    private func linear(_ v: Double) -> Double {
        let v = max(0, min(1, v))
        switch shooting {
        case .sdr: return v < 0.081 ? v / 4.5 : pow((v + 0.099) / 1.099, 1 / 0.45)
        case .log:
            let R0 = -0.05641088, Rt = 0.01, c = 47.28711236, b = 0.00964052, g = 0.08550479, d = 0.69336945
            let Pt = c * (Rt - R0) * (Rt - R0)
            if v >= Pt { return pow(2, (v - d) / g) - b }
            return v > 0 ? sqrt(v / c) + R0 : R0
        case .hdr:
            let a = 0.17883277, b = 0.28466892, c = 0.55991073
            return v <= 0.5 ? v * v / 3 : (exp((v - c) / a) + b) / 12
        }
    }

    /// The average colour of a small patch around a point, as signal values.
    private func sample(_ pb: CVPixelBuffer, at p: CGPoint) -> (r: Double, g: Double, b: Double, y: Double)? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        guard fmt != kCVPixelFormatType_32BGRA,
              let yb = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let cb = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return nil }
        let ten = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let full = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let wide = shooting != .sdr
        let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb)
        let yr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), cr = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let half = 0.025                               // patch: about 5% of the short side
        var sr = 0.0, sg = 0.0, sbl = 0.0, sy = 0.0, n = 0.0
        for j in 0..<12 {
            for i in 0..<12 {
                let bx = Double(p.x) + (Double(i) / 11 - 0.5) * 2 * half * Double(H) / Double(W)
                let by = Double(p.y) + (Double(j) / 11 - 0.5) * 2 * half
                let px = min(W - 1, max(0, Int(bx * Double(W)))), py = min(H - 1, max(0, Int(by * Double(H))))
                var Y: Double, U: Double, V: Double
                if ten {
                    Y = Double(yb.advanced(by: py * yr).assumingMemoryBound(to: UInt16.self)[px] >> 6) / 1023
                    let c = cb.advanced(by: (py / 2) * cr).assumingMemoryBound(to: UInt16.self)
                    U = Double(c[(px / 2) * 2] >> 6) / 1023; V = Double(c[(px / 2) * 2 + 1] >> 6) / 1023
                } else {
                    Y = Double(yb.advanced(by: py * yr).assumingMemoryBound(to: UInt8.self)[px]) / 255
                    let c = cb.advanced(by: (py / 2) * cr).assumingMemoryBound(to: UInt8.self)
                    U = Double(c[(px / 2) * 2]) / 255; V = Double(c[(px / 2) * 2 + 1]) / 255
                }
                if full { U -= 0.5; V -= 0.5 } else { Y = (Y - 16.0 / 255) * 255 / 219; U = (U - 0.5) * 255 / 224; V = (V - 0.5) * 255 / 224 }
                let r = wide ? Y + 1.4746 * V : Y + 1.5748 * V
                let g = wide ? Y - 0.16455 * U - 0.57135 * V : Y - 0.1873 * U - 0.4681 * V
                let b = wide ? Y + 1.8814 * U : Y + 1.8556 * U
                sr += r; sg += g; sbl += b; sy += Y; n += 1
            }
        }
        return (sr / n, sg / n, sbl / n, sy / n)
    }

    // MARK: recording

    func toggleRecording() {
        q.async {
            #if targetEnvironment(simulator)
            self.simRecording ? self.endRecording() : self.beginRecording()
            #else
            self.writer == nil ? self.beginRecording() : self.endRecording()
            #endif
        }
    }

    private func beginRecording() {
        #if targetEnvironment(simulator)
        simRecording = true
        frameCount = 0
        DispatchQueue.main.async { self.live.recording = true; self.meters.frames = 0 }
        return
        #else
        Diag.log("record pressed")
        guard let d = device else { Diag.log("no camera"); return }
        let dims = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
        let crop = !setup.verticalVideo
        // Sizes are in the sensor's landscape orientation; the track is turned upright on playback.
        let width = crop ? 1080 : Int(dims.width), height = crop ? 1920 : Int(dims.height)
        let codec = usableCodec()
        var settings = videoOut.recommendedVideoSettings(forVideoCodecType: codec.av, assetWriterOutputFileType: .mov) ?? [AVVideoCodecKey: codec.av]
        settings[AVVideoWidthKey] = width
        settings[AVVideoHeightKey] = height

        let url = Clips.nextURL(reel: setup.reel)
        let w: AVAssetWriter
        do { w = try AVAssetWriter(outputURL: url, fileType: .mov) } catch {
            Diag.log("can't create \(url.lastPathComponent): \(error)")
            DispatchQueue.main.async { self.live.alert = "Couldn't start recording: \(error.localizedDescription)" }
            return
        }
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        v.expectsMediaDataInRealTime = true
        v.transform = CGAffineTransform(rotationAngle: .pi / 2)
        guard w.canAdd(v) else { Diag.log("can't add video input \(settings)"); return }
        w.add(v)
        adaptor = nil
        transfer = nil
        if crop {
            let sub = CMFormatDescriptionGetMediaSubType(d.activeFormat.formatDescription)
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: sub,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            ])
            var s: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &s)
            if let s { VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_CropSourceToCleanAperture) }
            transfer = s
        }
        audioIn = nil
        // No microphone access: record the picture without a sound track.
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, audioOut.connection(with: .audio) != nil,
           let a = audioOut.recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any] {
            let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: a)
            ai.expectsMediaDataInRealTime = true
            if w.canAdd(ai) { w.add(ai); audioIn = ai }
        }
        guard w.startWriting() else {
            Diag.log("writer failed \(String(describing: w.error))")
            DispatchQueue.main.async { self.live.alert = "Couldn't start recording: \(w.error?.localizedDescription ?? "unknown error")" }
            return
        }
        writer = w
        Diag.log("recording \(url.lastPathComponent): \(width)×\(height) \(codec.rawValue), crop \(crop), source \(dims.width)×\(dims.height)")
        videoIn = v
        firstPTS = nil
        writingFPS = shot.fps
        DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = true; self.live.recording = true; self.meters.frames = 0 }
        #endif
    }

    private func endRecording() {
        #if targetEnvironment(simulator)
        simRecording = false
        DispatchQueue.main.async { self.live.recording = false }
        return
        #else
        guard let w = writer else { return }
        let started = firstPTS != nil
        writer = nil
        videoIn?.markAsFinished()
        audioIn?.markAsFinished()
        videoIn = nil; audioIn = nil; adaptor = nil
        if let t = transfer { VTPixelTransferSessionInvalidate(t) }
        transfer = nil
        let save = setup.saveToPhotos
        DispatchQueue.main.async {
            self.live.recording = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
        guard started else { w.cancelWriting(); try? FileManager.default.removeItem(at: w.outputURL); return }
        // Finishing the file needs a moment even if the app is leaving the screen.
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(task) }
        w.finishWriting {
            defer { UIApplication.shared.endBackgroundTask(task) }
            guard w.status == .completed else {
                Diag.log("finish failed \(String(describing: w.error))")
                DispatchQueue.main.async { self.live.alert = "The take couldn't be saved: \(w.error?.localizedDescription ?? "unknown error")" }
                return
            }
            Diag.log("saved \(w.outputURL.lastPathComponent)")
            Clips.describe(w.outputURL) { clip in self.live.lastClip = clip }
            if save {
                Clips.saveToPhotos(w.outputURL) { problem in
                    DispatchQueue.main.async { self.live.alert = problem }
                }
            }
        }
        #endif
    }

    // MARK: frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOut {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
            sink?.push(pb, rotated: true)
            frameCount += 1
            if frameCount % 4 == 0 { analyse(pb, rotated: true) }
            if meterPoint != nil, frameCount >= meterNextFrame { meterStep(pb) }
            if let p = wbPoint { whiteBalanceStep(pb, at: p) }
            write(video: sb, pixels: pb)
        } else {
            let now = CACurrentMediaTime()
            if now - lastAudioPublish > 1.0 / 15 {
                lastAudioPublish = now
                var levels = connection.audioChannels.map { $0.averagePowerLevel }
                if levels.count == 1 { levels.append(levels[0]) }
                DispatchQueue.main.async { self.meters.audio = Array(levels.prefix(2)) }
            }
            if let a = audioIn, firstPTS != nil, a.isReadyForMoreMediaData { a.append(sb) }
        }
    }

    private func write(video sb: CMSampleBuffer, pixels: CVPixelBuffer) {
        guard let w = writer, let v = videoIn else { return }
        if w.status == .failed {
            let reason = w.error?.localizedDescription ?? "unknown error"
            Diag.log("writer failed while recording: \(String(describing: w.error))")
            endRecording()
            DispatchQueue.main.async { self.live.alert = "Recording stopped: \(reason)" }
            return
        }
        guard w.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if firstPTS == nil { w.startSession(atSourceTime: pts); firstPTS = pts }
        guard v.isReadyForMoreMediaData else { return }
        if let adaptor, let transfer, let pool = adaptor.pixelBufferPool {
            var out: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
            guard let out else { Diag.log("no buffer from pool"); return }
            // The level 16:9 band from the middle of the upright picture. In the
            // sensor's landscape buffer that is a full-height strip across the middle.
            let bw = CVPixelBufferGetWidth(pixels), bh = CVPixelBufferGetHeight(pixels)
            let strip = (Double(bh) * 9 / 16).rounded()
            let aperture: [CFString: Any] = [
                kCVImageBufferCleanApertureWidthKey: strip,
                kCVImageBufferCleanApertureHeightKey: Double(bh),
                kCVImageBufferCleanApertureHorizontalOffsetKey: 0.0,
                kCVImageBufferCleanApertureVerticalOffsetKey: 0.0,
            ]
            _ = bw
            CVBufferSetAttachment(pixels, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldNotPropagate)
            let err = VTPixelTransferSessionTransferImage(transfer, from: pixels, to: out)
            guard err == noErr else { Diag.log("crop failed \(err)"); return }
            CVBufferPropagateAttachments(pixels, out)
            CVBufferRemoveAttachment(out, kCVImageBufferCleanApertureKey)
            adaptor.append(out, withPresentationTime: pts)
        } else {
            v.append(sb)
        }
        let frames = Int(((pts - (firstPTS ?? pts)).seconds * Double(writingFPS)).rounded())
        DispatchQueue.main.async { self.meters.frames = frames }
    }

    /// The part of the upright picture that is recorded, in 0…1 upright coordinates.
    static func crop(vertical: Bool, uprightWidth: Double, uprightHeight: Double) -> CGRect {
        guard !vertical else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let h = min(1, uprightWidth * 9 / 16 / uprightHeight)
        return CGRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
    }

    /// Histogram and waveform of the recorded area, from about 5 000 samples.
    private func analyse(_ pb: CVPixelBuffer, rotated: Bool) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb)
        let upW = Double(rotated ? H : W), upH = Double(rotated ? W : H)
        let crop = Self.crop(vertical: setup.verticalVideo, uprightWidth: upW, uprightHeight: upH)
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let ten = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let full = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let bgra = fmt == kCVPixelFormatType_32BGRA
        let wide = shooting != .sdr

        var h = Histogram()
        let cols = 96, rows = 54
        for j in 0..<rows {
            for i in 0..<cols {
                let ux = (Double(i) + 0.5) / Double(cols)
                let uy = crop.minY + (Double(j) + 0.5) / Double(rows) * crop.height
                let bx = rotated ? uy : ux, by = rotated ? 1 - ux : uy
                let px = min(W - 1, Int(bx * Double(W))), py = min(H - 1, Int(by * Double(H)))
                var r: Float, g: Float, b: Float, y: Float
                if bgra {
                    guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
                    let p = base.assumingMemoryBound(to: UInt8.self) + py * CVPixelBufferGetBytesPerRow(pb) + px * 4
                    b = Float(p[0]) / 255; g = Float(p[1]) / 255; r = Float(p[2]) / 255
                    y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                } else {
                    guard let yb = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let cb = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return }
                    let yr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), cr = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
                    var Y: Float, U: Float, V: Float
                    if ten {
                        Y = Float(yb.advanced(by: py * yr).assumingMemoryBound(to: UInt16.self)[px] >> 6) / 1023
                        let c = cb.advanced(by: (py / 2) * cr).assumingMemoryBound(to: UInt16.self)
                        U = Float(c[(px / 2) * 2] >> 6) / 1023; V = Float(c[(px / 2) * 2 + 1] >> 6) / 1023
                    } else {
                        Y = Float(yb.advanced(by: py * yr).assumingMemoryBound(to: UInt8.self)[px]) / 255
                        let c = cb.advanced(by: (py / 2) * cr).assumingMemoryBound(to: UInt8.self)
                        U = Float(c[(px / 2) * 2]) / 255; V = Float(c[(px / 2) * 2 + 1]) / 255
                    }
                    if full { U -= 0.5; V -= 0.5 } else { Y = (Y - 16.0 / 255) * 255 / 219; U = (U - 0.5) * 255 / 224; V = (V - 0.5) * 255 / 224 }
                    y = Y
                    if wide { r = Y + 1.4746 * V; g = Y - 0.16455 * U - 0.57135 * V; b = Y + 1.8814 * U }
                    else { r = Y + 1.5748 * V; g = Y - 0.1873 * U - 0.4681 * V; b = Y + 1.8556 * U }
                }
                func bin(_ v: Float) -> Int { min(Histogram.bins - 1, max(0, Int(v * Float(Histogram.bins)))) }
                h.luma[bin(y)] += 1; h.r[bin(r)] += 1; h.g[bin(g)] += 1; h.b[bin(b)] += 1
                let col = i * Histogram.waveCols / cols
                let row = min(Histogram.waveRows - 1, max(0, Int(y * Float(Histogram.waveRows))))
                h.wave[col * Histogram.waveRows + row] += 1
            }
        }
        // Soften the bins a little so the curve reads as a shape, not as spikes.
        func smooth(_ v: [Float]) -> [Float] {
            let w: [Float] = [1, 4, 6, 4, 1]
            return v.indices.map { i in
                var sum: Float = 0, n: Float = 0
                for k in -2...2 where v.indices.contains(i + k) { sum += v[i + k] * w[k + 2]; n += w[k + 2] }
                return sum / n
            }
        }
        h.luma = smooth(h.luma); h.r = smooth(h.r); h.g = smooth(h.g); h.b = smooth(h.b)
        // Scale so a tall spike does not flatten the rest.
        let top = max(1, (h.luma + h.r + h.g + h.b).sorted()[Histogram.bins * 4 - 3])
        for i in 0..<Histogram.bins {
            h.luma[i] = min(1, h.luma[i] / top); h.r[i] = min(1, h.r[i] / top)
            h.g[i] = min(1, h.g[i] / top); h.b[i] = min(1, h.b[i] / top)
        }
        let wtop = max(1, h.wave.max() ?? 1)
        for i in h.wave.indices { h.wave[i] = min(1, h.wave[i] / wtop * 2.2) }
        DispatchQueue.main.async { self.meters.hist = h }
    }

    // MARK: Simulator stand-in

    #if targetEnvironment(simulator)
    private var simRecording = false
    private var standIn: CVPixelBuffer?

    /// No camera in the Simulator: the drawn sunset stands in for the sensor,
    /// as an upright 1080 × 1920 picture, and goes through the same monitor.
    private func startStandIn() {
        DispatchQueue.main.async {
            let k: CGFloat = 1080 / 377
            let view = SceneView(scene: 0)
                .frame(width: 377, height: 503)
                .scaleEffect(k, anchor: .topLeading)
                .offset(y: 960 - 302 * k)
                .frame(width: 1080, height: 1920, alignment: .topLeading)
                .background(Color.black)
            let r = ImageRenderer(content: view)
            r.scale = 1
            guard let cg = r.cgImage else { return }
            let pb = Self.pixelBuffer(cg)
            self.q.async {
                self.standIn = pb
                self.configured = true
                let t = DispatchSource.makeTimerSource(queue: self.q)
                t.schedule(deadline: .now(), repeating: 1.0 / 30)
                var n = 0
                t.setEventHandler { [weak self] in
                    guard let self, let pb = self.standIn else { return }
                    n += 1
                    self.sink?.push(pb, rotated: false)
                    if n % 6 == 0 { self.analyse(pb, rotated: false) }
                    if n % 2 == 0 {
                        let a = Float(-20 + 6 * sin(Double(n) / 7)), b = Float(-22 + 6 * sin(Double(n) / 5))
                        let rec = self.simRecording
                        if rec { self.frameCount += 1 }
                        let frames = self.frameCount * self.shot.fps / 15
                        DispatchQueue.main.async {
                            self.meters.audio = [a, b]
                            if rec { self.meters.frames = frames }
                        }
                    }
                }
                t.resume()
                self.timer = t
            }
            self.live.autoISO = 400
            self.live.autoKelvin = 5600
            self.live.autoTint = 2
            self.live.autoFocus = 1.2
            self.live.mediaSeconds = 72 * 60
            self.live.lenses = 13...120
            self.live.actual = "HD · 24p · ProRes HQ"
        }
    }

    private static func pixelBuffer(_ cg: CGImage) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        CVPixelBufferCreate(nil, cg.width, cg.height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: cg.width, height: cg.height, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }
    #endif
}

extension Codec {
    var av: AVVideoCodecType {
        switch self {
        case .proResHQ: .proRes422HQ
        case .proRes: .proRes422
        case .hevc: .hevc
        case .h264: .h264
        }
    }
}

// MARK: - Clips on disk

/// Clips are saved in the app's Documents folder, so they also show in
/// Files › On My iPhone › Cine. Named like a cinema camera: A001_C001.mov.
enum Clips {
    static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// The next free clip name. Skips names already on disk (the counter can be
    /// behind if the app was closed before it saved).
    static func nextURL(reel: Int) -> URL {
        var n = UserDefaults.standard.integer(forKey: "clipNo") + 1
        var url = folder.appendingPathComponent(String(format: "A%03d_C%03d.mov", reel, n))
        while FileManager.default.fileExists(atPath: url.path) {
            n += 1
            url = folder.appendingPathComponent(String(format: "A%03d_C%03d.mov", reel, n))
        }
        UserDefaults.standard.set(n, forKey: "clipNo")
        return url
    }

    /// Removes empty clips left behind when a take never got its first frame.
    static func removeEmpty() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for u in urls where u.pathExtension.lowercased() == "mov" {
            if ((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1) == 0 { try? FileManager.default.removeItem(at: u) }
        }
    }

    static func nextName(reel: Int) -> String {
        String(format: "A%03d_C%03d", reel, UserDefaults.standard.integer(forKey: "clipNo") + 1)
    }

    static func all() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "mov" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a > b
        }
    }

    static func loadLast(_ done: @escaping (Clip) -> Void) {
        if let url = all().first { describe(url, done) }
    }

    /// Duration and a thumbnail, delivered on the main thread.
    static func describe(_ url: URL, _ done: @escaping (Clip) -> Void) {
        Task {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 240, height: 240)
            let image = try? await gen.image(at: .zero).image
            let clip = Clip(url: url, duration: duration, thumb: image.map { UIImage(cgImage: $0) })
            await MainActor.run { done(clip) }
        }
    }

    /// Copies a clip to Photos. `failed` gets a message to show if it can't.
    static func saveToPhotos(_ url: URL, failed: @escaping (String) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                failed("Photos access is off, so the clip stays in Cine and in Files › Cine.")
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: url)
            } completionHandler: { ok, error in
                if !ok { failed("Couldn't copy the clip to Photos: \(error?.localizedDescription ?? "unknown error").") }
            }
        }
    }
}

/// A small log kept on the phone (Library/Caches/cine.log), so problems on a
/// real iPhone can be read back from the Mac.
enum Diag {
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("cine.log")
    private static let lock = NSLock()

    static func log(_ message: String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard)) \(message)\n"
        print("Cine:", message)
        lock.lock(); defer { lock.unlock() }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
