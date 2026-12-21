import SwiftUI

// MARK: - The values you shoot by (on the camera screen)

/// The seven values in the row under the frame. Tap one and the dial turns it.
enum Param: String, CaseIterable, Codable, Identifiable {
    case lens, fps, shutter, iso, wb, tint, focus
    var id: String { rawValue }

    var short: String {
        switch self {
        case .lens: "Lens"
        case .fps: "FPS"
        case .shutter: "Shutter"
        case .iso: "ISO"
        case .wb: "WB"
        case .tint: "Tint"
        case .focus: "Focus"
        }
    }

    /// Whether the dial shows an Auto pill for this value.
    var hasAuto: Bool { self == .iso || self == .wb || self == .focus }
}

/// One stop on the dial. Stops with a label get a long tick.
struct Detent {
    var value: Double
    var label: String?
    var dot: Color?
}

/// How a value is laid out on the dial.
struct DialScale {
    var detents: [Detent]
    /// Degrees between two neighbouring stops.
    var step: Double
    /// Short decorative ticks drawn between stops (they are not stops).
    var minors: Int

    /// The stop closest to `value`.
    func index(of value: Double) -> Int {
        var best = 0, gap = Double.infinity
        for (i, d) in detents.enumerated() where abs(d.value - value) < gap {
            gap = abs(d.value - value); best = i
        }
        return best
    }
}

/// Every value the camera screen controls. Saved between launches.
struct Shot: Codable, Equatable {
    var lensMM: Double = 24
    var fps: Int = 24
    var shutterAngle: Double = 180
    var iso: Double = 400
    var isoAuto = true
    var kelvin: Double = 5600
    var tint: Double = 0
    var wbAuto = true
    /// Focus distance in metres (∞ = 1000). Used when `focusAuto` is off.
    var focusDistance: Double = 1
    var focusAuto = true
}

// MARK: - Settings (set once per shoot)

enum Resolution: String, Codable, CaseIterable { case uhd = "4K", hd = "HD" }

enum Codec: String, Codable, CaseIterable {
    case proResHQ = "ProRes 422 HQ", proRes = "ProRes 422", hevc = "HEVC", h264 = "H.264"
    /// The short name used in the row at the top of the camera.
    var short: String {
        switch self {
        case .proResHQ: "ProRes HQ"
        case .proRes: "ProRes"
        case .hevc: "HEVC"
        case .h264: "H.264"
        }
    }
    var isProRes: Bool { self == .proResHQ || self == .proRes }
    /// Rough data rate in bits per pixel per frame, used to estimate media time left.
    var bitsPerPixel: Double {
        switch self {
        case .proResHQ: 3.55
        case .proRes: 2.37
        case .hevc: 0.22
        case .h264: 0.4
        }
    }
}

enum ColorMode: String, Codable, CaseIterable {
    case sdr = "Rec.709", hdr = "HDR · HLG", log = "Apple Log"
    var short: String {
        switch self {
        case .sdr: "709"
        case .hdr: "HLG"
        case .log: "Log"
        }
    }
}

enum Stabilization: String, Codable, CaseIterable { case off = "Off", standard = "Standard", cinematic = "Cinematic" }

enum LUTChoice: String, Codable { case film = "Film 709", neutral = "Apple Log → Rec.709", custom }

enum FrameGuide: String, Codable, CaseIterable {
    case scope = "2.39", flat = "1.85", insta = "4:5", story = "9:16"
    var aspect: CGFloat {
        switch self {
        case .scope: 2.39
        case .flat: 1.85
        case .insta: 4.0 / 5.0
        case .story: 9.0 / 16.0
        }
    }
}

enum MonitorKind: String, Codable, CaseIterable { case histogram = "Histogram", waveform = "Waveform" }

/// Peaking colours offered in Settings › Monitoring.
let peakingColors: [Color] = [
    Color(red: 0.36, green: 1, blue: 0.48), .white,
    Color(red: 1, green: 0.35, blue: 0.35), Color(red: 0.35, green: 0.78, blue: 1),
]

struct Setup: Codable, Equatable {
    var resolution: Resolution = .uhd
    var codec: Codec = .proResHQ
    var color: ColorMode = .log
    /// Off: held upright, the camera still records a wide 16:9 picture (a crop of
    /// the tall one), like Blackmagic Camera. On: held upright records 9:16.
    var verticalVideo = false
    var stabilization: Stabilization = .off

    var lut: LUTChoice = .film
    var customLUTName: String?
    var zebraLevel = 95
    var peakingColor = 0
    var guide: FrameGuide = .scope
    var monitor: MonitorKind = .histogram

    var shutterAsAngle = true
    var haptics = true
    var lockOnRecord = true

    var saveToPhotos = true
    var reel = 1
}

/// The five assists you switch on and off from the camera screen.
struct Tools: Codable, Equatable {
    var peaking = false
    var zebra = false
    var falseColor = false
    var lut = true
    var guides = false
}

struct Preset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var setup: Setup
    var shot: Shot
}

// MARK: - Store

/// Everything the user chose, saved to UserDefaults whenever it changes.
final class Rig: ObservableObject {
    @Published var shot: Shot { didSet { save("shot", shot) } }
    @Published var setup: Setup { didSet { save("setup", setup) } }
    @Published var tools: Tools { didSet { save("tools", tools) } }
    @Published var presets: [Preset] { didSet { save("presets", presets) } }
    @Published var selected: Param = .shutter

    init() {
        shot = Self.load("shot") ?? Shot()
        setup = Self.load("setup") ?? Setup()
        tools = Self.load("tools") ?? Tools()
        presets = Self.load("presets") ?? []
    }

    private func save<T: Encodable>(_ key: String, _ value: T) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }
    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    // MARK: presets

    var presetName: String {
        let res = setup.verticalVideo ? "\(setup.resolution.rawValue) 9:16" : "HD"
        return "\(res) · \(shot.fps)p \(setup.color.short)"
    }

    func savePreset() {
        presets.insert(Preset(name: presetName, setup: setup, shot: shot), at: 0)
    }

    func load(_ p: Preset) {
        setup = p.setup
        shot = p.shot
    }

    // MARK: the dial

    /// What the dial shows for each value.
    func scale(_ p: Param, lenses: ClosedRange<Double> = 13...120) -> DialScale {
        switch p {
        case .lens:
            let mm: [Double] = [13, 15, 18, 20, 24, 28, 35, 40, 48, 58, 70, 77, 85, 100, 120].filter { lenses.contains($0) }
            let labelled: Set<Double> = [13, 24, 48, 77, 120]
            return DialScale(detents: mm.map { Detent(value: $0, label: labelled.contains($0) ? fmt($0) : nil) }, step: 6, minors: 0)
        case .fps:
            return DialScale(detents: [24, 25, 30, 48, 50, 60].map { Detent(value: Double($0), label: "\($0)") }, step: 15, minors: 1)
        case .shutter:
            let angles: [Double] = [45, 90, 120, 144, 172.8, 180, 216, 270, 360]
            return DialScale(detents: angles.map { Detent(value: $0, label: shutterLabel($0)) }, step: 15, minors: 1)
        case .iso:
            let thirds: [Double] = [50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400]
            let full: Set<Double> = [50, 100, 200, 400, 800, 1600, 3200, 6400]
            return DialScale(detents: thirds.map { Detent(value: $0, label: full.contains($0) ? fmt($0) : nil) }, step: 5, minors: 0)
        case .wb:
            let named: [Double: Color] = [
                2500: Color(red: 1, green: 0.55, blue: 0.24), 3200: Color(red: 1, green: 0.72, blue: 0.42),
                4300: Color(red: 1, green: 0.88, blue: 0.69), 5600: .white,
                6500: Color(red: 0.81, green: 0.89, blue: 1), 8000: Color(red: 0.61, green: 0.77, blue: 1),
            ]
            let k = stride(from: 2500.0, through: 8000, by: 100).map { v in
                Detent(value: v, label: named[v].map { _ in fmt(v) }, dot: named[v])
            }
            return DialScale(detents: k, step: 2.6, minors: 0)
        case .tint:
            let t = stride(from: -50.0, through: 50, by: 1).map { v in
                Detent(value: v, label: Int(v) % 10 == 0 ? signed(v) : nil)
            }
            return DialScale(detents: t, step: 2.4, minors: 0)
        case .focus:
            let d: [Double] = [0.15, 0.2, 0.25, 0.3, 0.4, 0.5, 0.6, 0.7, 0.85, 1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 7, 10, 1000]
            let labelled: Set<Double> = [0.15, 0.3, 0.5, 0.7, 1, 2, 5, 1000]
            return DialScale(detents: d.map { Detent(value: $0, label: labelled.contains($0) ? distance($0) : nil) }, step: 6, minors: 0)
        }
    }

    func shutterLabel(_ angle: Double) -> String {
        if setup.shutterAsAngle { return fmt(angle) + "°" }
        return "1/" + fmt((360 / angle * Double(shot.fps)).rounded())
    }

    /// The dial's current number for `p`.
    func value(_ p: Param) -> Double {
        switch p {
        case .lens: shot.lensMM
        case .fps: Double(shot.fps)
        case .shutter: shot.shutterAngle
        case .iso: shot.iso
        case .wb: shot.kelvin
        case .tint: shot.tint
        case .focus: shot.focusDistance
        }
    }

    /// Sets `p` from the dial. Turning a value that is on Auto switches it to manual.
    func set(_ p: Param, _ v: Double) {
        switch p {
        case .lens: shot.lensMM = v
        case .fps: shot.fps = Int(v)
        case .shutter: shot.shutterAngle = v
        case .iso: shot.iso = v; shot.isoAuto = false
        case .wb: shot.kelvin = v; shot.wbAuto = false
        case .tint: shot.tint = v; shot.wbAuto = false
        case .focus: shot.focusDistance = v; shot.focusAuto = false
        }
    }

    func isAuto(_ p: Param) -> Bool {
        switch p {
        case .iso: shot.isoAuto
        case .wb, .tint: shot.wbAuto
        case .focus: shot.focusAuto
        default: false
        }
    }

    func toggleAuto(_ p: Param) {
        switch p {
        case .iso: shot.isoAuto.toggle()
        case .wb, .tint: shot.wbAuto.toggle()
        case .focus: shot.focusAuto.toggle()
        default: break
        }
    }
}

// MARK: - Formatting

func fmt(_ v: Double) -> String {
    v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
}

func signed(_ v: Double) -> String { v > 0 ? "+\(Int(v))" : "\(Int(v))" }

func distance(_ m: Double) -> String {
    if m >= 999 { return "∞" }
    if m >= 10 { return String(Int(m.rounded())) }
    return m < 1 ? String(format: "%.2g", m) : String(format: "%.1f", m)
}

/// Frames → 00:00:00:00.
func timecode(_ frames: Int, fps: Int) -> String {
    let f = max(fps, 1)
    let s = frames / f
    return String(format: "%02d:%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60, frames % f)
}
