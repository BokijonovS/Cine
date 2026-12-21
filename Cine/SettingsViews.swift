import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// Every page pushed over the camera. Settings holds only what you set once per
/// shoot; everything you change while filming stays on the camera screen.
struct SettingsPage: View {
    let route: Route
    @ObservedObject var rig: Rig
    @ObservedObject var live: Live
    let monitor: Monitor
    @Binding var path: [Route]

    var body: some View {
        switch route {
        case .settings: SettingsHome(rig: rig, live: live, path: $path)
        case .recording: RecordingPage(rig: rig, live: live)
        case .monitoring: MonitoringPage(rig: rig, monitor: monitor)
        case .audio: AudioPage(live: live)
        case .controls: ControlsPage(rig: rig)
        case .media: MediaPage(rig: rig, live: live, path: $path)
        case .about: AboutPage()
        case .presets: PresetsPage(rig: rig)
        case .clips: ClipsPage(reel: rig.setup.reel, path: $path)
        case .hardware: HardwarePage(live: live)
        }
    }
}

// MARK: - Building blocks

struct Page<Content: View>: View {
    var back: String
    var title: String
    var lead: String?
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button { dismiss() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                        Text(back).font(Theme.ui(15))
                    }
                    .foregroundStyle(Theme.text.opacity(0.75))
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 2).padding(.bottom, 10)
                Text(title).font(.system(size: 34, weight: .bold, design: .rounded))
                    .padding(.horizontal, 6).padding(.top, 4).padding(.bottom, 4)
                if let lead {
                    Text(lead).font(Theme.ui(12.5, .regular)).foregroundStyle(Theme.text.opacity(0.55))
                        .padding(.horizontal, 6).padding(.bottom, 14)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(Theme.page.ignoresSafeArea())
        .foregroundStyle(Theme.text)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.bottom, 12)
    }
}

struct Divide: View {
    var body: some View { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
}

struct Lbl: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(Theme.ui(9.5)).tracking(1.3).foregroundStyle(Theme.text.opacity(0.65))
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 7)
    }
}

struct Note: View {
    var text: String
    var color: Color = Theme.text.opacity(0.5)
    init(_ text: String, color: Color = Theme.text.opacity(0.5)) { self.text = text; self.color = color }
    var body: some View {
        Text(text).font(Theme.ui(12, .regular)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).padding(.bottom, 10)
    }
}

/// A row that opens another page: icon, title, a summary of what is set, chevron.
struct NavRow: View {
    var icon: String
    var title: String
    var sub: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 15))
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Theme.ui(15))
                    Text(sub).font(Theme.ui(12, .medium)).foregroundStyle(Theme.text.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text.opacity(0.35))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A choice in a list, ticked when picked.
struct PickRow: View {
    var title: String
    var sub: String? = nil
    var on: Bool
    var enabled = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Theme.ui(15))
                    if let sub { Text(sub).font(Theme.ui(12, .medium)).foregroundStyle(Theme.text.opacity(0.55)) }
                }
                Spacer()
                if on { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.amber) }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct ToggleRow: View {
    var title: String
    var sub: String? = nil
    @Binding var on: Bool

    var body: some View {
        Toggle(isOn: $on) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.ui(15))
                if let sub { Text(sub).font(Theme.ui(12, .medium)).foregroundStyle(Theme.text.opacity(0.55)).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .tint(Theme.amber)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minHeight: 46)
    }
}

/// Segmented choice in the app's own style.
struct Seg<T: Hashable>: View {
    var options: [T]
    var label: (T) -> String
    @Binding var value: T
    var enabled: (T) -> Bool = { _ in true }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { o in
                let on = o == value
                Button { value = o } label: {
                    Text(label(o)).font(Theme.num(13))
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(on ? .white.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(on ? .white : Theme.text.opacity(0.7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!enabled(o))
                .opacity(enabled(o) ? 1 : 0.35)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

// MARK: - Settings

struct SettingsHome: View {
    @ObservedObject var rig: Rig
    @ObservedObject var live: Live
    @Binding var path: [Route]
    @State private var saved = false

    var body: some View {
        Page(back: "Camera", title: "Settings", lead: "Only what you set once per shoot. Everything you change while filming stays on the camera.") {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("PRESET").font(Theme.ui(9)).tracking(1.3).foregroundStyle(Theme.amber)
                    Text(saved ? "Saved" : (rig.presets.first?.name ?? rig.presetName)).font(Theme.num(16)).lineLimit(1)
                }
                Spacer()
                Button("Save") {
                    rig.savePreset()
                    Haptics.press()
                    withAnimation { saved = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { saved = false } }
                }
                .buttonStyle(Chip(primary: false))
                Button("Load") { path.append(.presets) }
                    .buttonStyle(Chip(primary: true))
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.bottom, 14)

            Card {
                NavRow(icon: "record.circle", title: "Recording", sub: recordingSummary) { path.append(.recording) }
                Divide()
                NavRow(icon: "display", title: "Monitoring", sub: monitoringSummary) { path.append(.monitoring) }
                Divide()
                NavRow(icon: "mic", title: "Audio", sub: "\(live.input) · gain set by the input") { path.append(.audio) }
            }
            Card {
                NavRow(icon: "dial.low", title: "Controls", sub: controlsSummary) { path.append(.controls) }
                Divide()
                NavRow(icon: "internaldrive", title: "Media", sub: mediaSummary) { path.append(.media) }
                Divide()
                NavRow(icon: "camera.aperture", title: "This iPhone's camera", sub: "What the hardware allows, read live") { path.append(.hardware) }
                Divide()
                NavRow(icon: "info.circle", title: "About", sub: "Version 1.0 · How Cine works") { path.append(.about) }
            }
            Text("Camera keeps running in the background · back in one tap")
                .font(Theme.ui(11.5, .medium)).foregroundStyle(Theme.text.opacity(0.4))
                .frame(maxWidth: .infinity).padding(.top, 18)
        }
    }

    private var recordingSummary: String {
        let s = rig.setup
        let res = s.verticalVideo ? "\(s.resolution.rawValue) 9:16" : "HD 16:9"
        return "\(res) · \(s.codec.rawValue) · \(s.color.rawValue) · Stabilize \(s.stabilization.rawValue.lowercased())"
    }

    private var monitoringSummary: String {
        let s = rig.setup
        let lut = s.lut == .custom ? (s.customLUTName ?? "Custom") : s.lut == .film ? "Film 709" : "Log → 709"
        return "LUT \(lut) · Zebra \(s.zebraLevel)% · Guide \(s.guide.rawValue)\(s.guide.aspect > 1 ? ":1" : "")"
    }

    private var controlsSummary: String {
        let s = rig.setup
        return [s.shutterAsAngle ? "Shutter as angle" : "Shutter as speed", s.haptics ? "Haptics on" : "Haptics off", s.lockOnRecord ? "Lock on rec" : "No lock"].joined(separator: " · ")
    }

    private var mediaSummary: String {
        "Phone · \(freeGB) GB free · \(Clips.nextName(reel: rig.setup.reel))"
    }
}

var freeGB: Int {
    let url = URL(fileURLWithPath: NSHomeDirectory())
    let free = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
    return Int(free / 1_000_000_000)
}

struct Chip: ButtonStyle {
    var primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(11.5))
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(primary ? Theme.text : .white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(primary ? Color(red: 0.043, green: 0.043, blue: 0.047) : Theme.text)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
    }
}

// MARK: Recording

struct RecordingPage: View {
    @ObservedObject var rig: Rig
    @ObservedObject var live: Live

    var body: some View {
        Page(back: "Settings", title: "Recording", lead: "The file you get. Now recording: \(live.actual).") {
            if let note = live.note { Note(note, color: Theme.amber) }

            Card {
                ToggleRow(title: "Vertical video",
                          sub: rig.setup.verticalVideo
                            ? "Held upright, Cine records the whole tall 9:16 picture."
                            : "Off: held upright, Cine still records a level 16:9 picture, cut from the middle of the tall one, like Blackmagic Camera. It is saved in HD.",
                          on: $rig.setup.verticalVideo)
            }

            Lbl("Resolution")
            Seg(options: Resolution.allCases, label: { $0.rawValue },
                value: rig.setup.verticalVideo ? $rig.setup.resolution : .constant(.hd))
                .disabled(!rig.setup.verticalVideo)
                .opacity(rig.setup.verticalVideo ? 1 : 0.4)
            if !rig.setup.verticalVideo {
                Note("The upright 16:9 crop is always HD. Turn on Vertical video for 4K.").padding(.top, 8)
            }

            Lbl("Codec")
            Card {
                ForEach(Array(Codec.allCases.enumerated()), id: \.element) { i, c in
                    if i > 0 { Divide() }
                    PickRow(title: c.rawValue, sub: codecSub(c), on: rig.setup.codec == c, enabled: live.codecs.contains(c)) {
                        rig.setup.codec = c
                    }
                }
            }

            Lbl("Colour")
            Card {
                ForEach(Array(ColorMode.allCases.enumerated()), id: \.element) { i, c in
                    if i > 0 { Divide() }
                    PickRow(title: c.rawValue, sub: live.colors.contains(c) ? colorSub(c) : "Not on this iPhone",
                            on: rig.setup.color == c, enabled: live.colors.contains(c)) {
                        rig.setup.color = c
                    }
                }
            }

            Lbl("Stabilization")
            Seg(options: Stabilization.allCases, label: { $0.rawValue }, value: $rig.setup.stabilization)
            Note("Cinematic crops in a little and smooths more. Off for a tripod or gimbal.").padding(.top, 8)
        }
    }

    private func codecSub(_ c: Codec) -> String {
        if !live.codecs.contains(c) { return "Needs an iPhone Pro" }
        switch c {
        case .proResHQ: return "Best for grading · very large files"
        case .proRes: return "Great for grading · large files"
        case .hevc: return "Small files · plays everywhere"
        case .h264: return "Most compatible"
        }
    }

    private func colorSub(_ c: ColorMode) -> String {
        switch c {
        case .sdr: "Standard. Looks right everywhere, no grading."
        case .hdr: "Bright highlights for HDR screens."
        case .log: "Flat, for grading. Keeps the most detail."
        }
    }
}

// MARK: Monitoring

struct MonitoringPage: View {
    @ObservedObject var rig: Rig
    let monitor: Monitor
    @State private var importing = false
    @State private var failed = false

    var body: some View {
        Page(back: "Settings", title: "Monitoring", lead: "How the assists look. Turn them on and off from the camera. They never change the recorded clip.") {
            Lbl("LUT")
            Card {
                PickRow(title: "Film 709", sub: "Soft print look, neutral colour", on: rig.setup.lut == .film) { rig.setup.lut = .film }
                Divide()
                PickRow(title: "Apple Log → Rec.709", sub: "Neutral, for Log and HDR", on: rig.setup.lut == .neutral) { rig.setup.lut = .neutral }
                if let name = rig.setup.customLUTName {
                    Divide()
                    PickRow(title: name, sub: "Imported .cube", on: rig.setup.lut == .custom) { rig.setup.lut = .custom }
                }
                Divide()
                NavRow(icon: "square.and.arrow.down", title: "Import .cube file…", sub: "Any 3D LUT from your editor") { importing = true }
            }
            if failed { Note("That file isn't a 3D .cube LUT.", color: Theme.amber) }

            Lbl("Zebra level")
            Seg(options: [90, 95, 100], label: { "\($0)%" }, value: $rig.setup.zebraLevel)

            Lbl("Peaking colour")
            HStack(spacing: 10) {
                ForEach(0..<peakingColors.count, id: \.self) { i in
                    Button { rig.setup.peakingColor = i } label: {
                        Circle().fill(peakingColors[i]).frame(width: 30, height: 30)
                            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                            .padding(4)
                            .overlay(Circle().strokeBorder(rig.setup.peakingColor == i ? Theme.text : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(["Green", "White", "Red", "Blue"][i])
                    .accessibilityAddTraits(rig.setup.peakingColor == i ? .isSelected : [])
                }
            }
            .padding(.horizontal, 2)

            Lbl("Frame guide")
            Seg(options: FrameGuide.allCases, label: { $0.rawValue }, value: $rig.setup.guide)

            Lbl("Monitor")
            Seg(options: MonitorKind.allCases, label: { $0.rawValue }, value: $rig.setup.monitor)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .data]) { result in
            guard case .success(let url) = result else { return }
            if let lut = CubeLUT.importFile(url) {
                monitor.setCube(lut)
                rig.setup.customLUTName = lut.name
                rig.setup.lut = .custom
                rig.tools.lut = true
                failed = false
            } else {
                failed = true
            }
        }
    }
}

// MARK: Audio

struct AudioPage: View {
    @ObservedObject var live: Live
    @State private var gain: Float = AVAudioSession.sharedInstance().inputGain

    var body: some View {
        Page(back: "Settings", title: "Audio", lead: "Plug in a USB-C or Lightning mic and Cine uses it straight away.") {
            Card {
                HStack {
                    Text("Input").font(Theme.ui(15))
                    Spacer()
                    Text(live.input).font(Theme.num(13, .medium)).foregroundStyle(Theme.text.opacity(0.6))
                }
                .padding(.horizontal, 14).frame(minHeight: 46)
            }
            Lbl("Gain")
            if AVAudioSession.sharedInstance().isInputGainSettable {
                Card {
                    Slider(value: $gain, in: 0...1) { Text("Gain") }
                        .padding(.horizontal, 14).frame(minHeight: 46)
                        .onChange(of: gain) { _, g in try? AVAudioSession.sharedInstance().setInputGain(g) }
                }
                Note("Keep the loudest moments under −6 on the meter.")
            } else {
                Note("This input sets its own gain. Keep the loudest moments under −6 on the meter.")
            }
        }
    }
}

// MARK: Controls

struct ControlsPage: View {
    @ObservedObject var rig: Rig

    var body: some View {
        Page(back: "Settings", title: "Controls", lead: "How the camera responds to your hands.") {
            Card {
                ToggleRow(title: "Shutter as angle", sub: rig.setup.shutterAsAngle ? "180° stays right when you change frame rate" : "Shown as speed, like 1/48",
                          on: $rig.setup.shutterAsAngle)
                Divide()
                ToggleRow(title: "Haptics", sub: "A click at every stop on the dial", on: $rig.setup.haptics)
                Divide()
                ToggleRow(title: "Lock dial while recording", sub: "Double-tap the dial to unlock it for one take", on: $rig.setup.lockOnRecord)
            }
        }
    }
}

// MARK: Media

struct MediaPage: View {
    @ObservedObject var rig: Rig
    @ObservedObject var live: Live
    @Binding var path: [Route]

    var body: some View {
        Page(back: "Settings", title: "Media", lead: "Where clips go and what they are called.") {
            Card {
                HStack {
                    Text("Phone storage").font(Theme.ui(15))
                    Spacer()
                    Text("\(freeGB) GB free · \(timeLeft)").font(Theme.num(13, .medium)).foregroundStyle(Theme.text.opacity(0.6))
                }
                .padding(.horizontal, 14).frame(minHeight: 46)
                Divide()
                ToggleRow(title: "Save to Photos", sub: "A copy of every clip also goes to your library", on: $rig.setup.saveToPhotos)
                Divide()
                Stepper(value: $rig.setup.reel, in: 1...999) {
                    HStack {
                        Text("Reel").font(Theme.ui(15))
                        Spacer()
                        Text(String(format: "A%03d", rig.setup.reel)).font(Theme.num(13, .medium)).foregroundStyle(Theme.text.opacity(0.6))
                    }
                }
                .padding(.horizontal, 14).frame(minHeight: 46)
                Divide()
                HStack {
                    Text("Next clip").font(Theme.ui(15))
                    Spacer()
                    Text(Clips.nextName(reel: rig.setup.reel)).font(Theme.num(13, .medium)).foregroundStyle(Theme.text.opacity(0.6))
                }
                .padding(.horizontal, 14).frame(minHeight: 46)
            }
            Card {
                NavRow(icon: "film.stack", title: "Clips", sub: "Play and delete what you shot") { path.append(.clips) }
            }
            Note("Clips are also in the Files app › On My iPhone › Cine, ready to copy to a computer.")
        }
    }

    private var timeLeft: String {
        let s = Int(live.mediaSeconds)
        return s >= 3600 ? "\(s / 3600)h \(s / 60 % 60)m" : "\(s / 60)m"
    }
}

// MARK: About

struct AboutPage: View {
    var body: some View {
        Page(back: "Settings", title: "About", lead: "Cine 1.0") {
            VStack(alignment: .leading, spacing: 14) {
                tip("Pick, then turn", "Tap a value under the frame, then roll the big dial with your thumb. A click at every stop.")
                tip("Auto", "ISO, white balance and focus have an Auto pill left of the dial. Turning the dial takes over by hand.")
                tip("Held upright", "With Vertical video off, Cine records a level 16:9 picture even with the phone upright.")
                tip("Tap and hold the picture", "Tap: focus and exposure on that spot. Hold: white balance from something white or grey.")
                tip("Assists", "Peaking, zebras, false colour, LUT and guides only change what you see, never the clip.")
                tip("Recording", "The dial locks while you record. Double-tap it to unlock for that take.")
            }
            .padding(.horizontal, 6)
        }
    }

    private func tip(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.ui(15))
            Text(text).font(Theme.ui(13, .regular)).foregroundStyle(Theme.text.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Presets

struct PresetsPage: View {
    @ObservedObject var rig: Rig
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Page(back: "Settings", title: "Presets", lead: "Load a saved setup: recording, monitoring and every value on the camera.") {
            if rig.presets.isEmpty {
                Note("No presets yet. Set up the camera, then tap Save on the Settings page.")
            } else {
                Card {
                    ForEach(Array(rig.presets.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { Divide() }
                        HStack {
                            Button {
                                rig.load(p)
                                Haptics.press()
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.name).font(Theme.ui(15))
                                    Text("\(p.setup.codec.rawValue) · \(rig.shutterLabel(p.shot.shutterAngle)) · ISO \(p.shot.isoAuto ? "auto" : fmt(p.shot.iso))")
                                        .font(Theme.ui(12, .medium)).foregroundStyle(Theme.text.opacity(0.55))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button(role: .destructive) { rig.presets.removeAll { $0.id == p.id } } label: {
                                Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(Theme.text.opacity(0.45))
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Delete \(p.name)")
                        }
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .frame(minHeight: 56)
                    }
                }
            }
        }
    }
}

// MARK: Clips

struct ClipsPage: View {
    var reel = 1
    @Binding var path: [Route]
    @State private var clips: [Clip] = []
    @State private var playing: URL?
    @State private var deleting: Clip?

    var body: some View {
        Page(back: "Back", title: "Clips", lead: clips.isEmpty ? nil : "\(clips.count) on this phone. Newest first.") {
            if clips.isEmpty { EmptyClips(next: Clips.nextName(reel: reel)) { path.removeAll() } }
            if let playing {
                VideoPlayer(player: AVPlayer(url: playing))
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.bottom, 12)
                    .id(playing)
            }
            Card {
                ForEach(Array(clips.enumerated()), id: \.element.url) { i, c in
                    if i > 0 { Divide() }
                    HStack(spacing: 12) {
                        Button { playing = c.url } label: {
                            HStack(spacing: 12) {
                                Group {
                                    if let t = c.thumb { Image(uiImage: t).resizable().scaledToFill() } else { Color.white.opacity(0.06) }
                                }
                                .frame(width: 56, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(c.url.deletingPathExtension().lastPathComponent).font(Theme.num(15))
                                    Text(String(format: "%d:%02d · %@", Int(c.duration) / 60, Int(c.duration) % 60, size(c.url)))
                                        .font(Theme.ui(12, .medium)).foregroundStyle(Theme.text.opacity(0.55))
                                }
                                Spacer()
                                if playing == c.url { Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(Theme.amber) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button { deleting = c } label: {
                            Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(Theme.text.opacity(0.45)).frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                }
            }
            .opacity(clips.isEmpty ? 0 : 1)
            .frame(height: clips.isEmpty ? 0 : nil)
        }
        .onAppear(perform: reload)
        .confirmationDialog("Delete this clip from Cine?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let d = deleting {
                    try? FileManager.default.removeItem(at: d.url)
                    if playing == d.url { playing = nil }
                    reload()
                }
            }
        } message: {
            Text("The copy in Photos, if any, stays.")
        }
    }

    private func reload() {
        let urls = Clips.all()
        clips = urls.map { Clip(url: $0, duration: 0, thumb: nil) }
        for u in urls {
            Clips.describe(u) { clip in
                if let i = clips.firstIndex(where: { $0.url == clip.url }) { clips[i] = clip }
            }
        }
    }

    private func size(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// The Clips page before anything is recorded: an empty slate showing the
/// name the first take will get, and a way back to the camera.
struct EmptyClips: View {
    let next: String
    let shoot: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.03))
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                Corners().stroke(Theme.amber.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .padding(14)
                VStack(spacing: 6) {
                    Text("NEXT TAKE").font(Theme.ui(10.5)).tracking(1.6).foregroundStyle(Theme.text.opacity(0.45))
                    Text(next).font(Theme.num(26)).foregroundStyle(Theme.text.opacity(0.9))
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .padding(.top, 18)

            Text("No clips yet")
                .font(Theme.ui(20, .bold))
                .padding(.top, 26)
            Text("Takes you record land here, newest first. They're also in the Files app under On My iPhone › Cine.")
                .font(Theme.ui(13.5, .regular))
                .foregroundStyle(Theme.text.opacity(0.55))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .padding(.horizontal, 20)

            Button(action: shoot) {
                HStack(spacing: 8) {
                    Circle().fill(Theme.rec).frame(width: 9, height: 9)
                    Text("Back to camera").font(Theme.ui(15))
                }
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 22).frame(height: 46)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            }
            .buttonStyle(PressStyle(amount: 0.96))
            .padding(.top, 24)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Viewfinder corner marks.
private struct Corners: Shape {
    func path(in r: CGRect) -> Path {
        let l: CGFloat = 18
        var p = Path()
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0), (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
            p.move(to: CGPoint(x: x + dx * l, y: y)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y + dy * l))
        }
        return p
    }
}

// MARK: This iPhone's camera

/// The limits of each lens, read from AVFoundation on this phone. The dial on
/// the camera works inside these numbers.
struct HardwarePage: View {
    @ObservedObject var live: Live

    var body: some View {
        Page(back: "Settings", title: "This iPhone's camera", lead: "Read live from the camera system. Cine's controls work inside these limits.") {
            if live.lensInfo.isEmpty {
                Note("Open Cine on an iPhone to see its lenses.")
            }
            ForEach(live.lensInfo) { l in
                Lbl("\(Int(l.mm)) mm · \(l.name)")
                Card {
                    row("ISO", "\(Int(l.iso.lowerBound)) – \(Int(l.iso.upperBound))")
                    Divide()
                    row("Shutter", "\(speed(l.fastest)) – \(speed(l.slowest))")
                    Divide()
                    row("Fastest frame rate", "\(l.maxFPS) fps")
                    Divide()
                    row("Closest focus", l.closestCM > 0 ? "\(l.closestCM) cm" : "Not reported")
                    Divide()
                    row("Colour", (["Rec.709"] + (l.hlg ? ["HLG"] : []) + (l.log ? ["Apple Log"] : [])).joined(separator: " · "))
                    Divide()
                    row("Stabilization", l.stabilization.isEmpty ? "None" : l.stabilization.joined(separator: " · "))
                }
            }
            Note("Each lens is used on its own, like Blackmagic Camera: only a single real lens accepts manual shutter, ISO, white balance and focus.")
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Theme.ui(15))
            Spacer(minLength: 12)
            Text(value).font(Theme.num(13, .medium)).foregroundStyle(Theme.text.opacity(0.7)).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 46)
        .accessibilityElement(children: .combine)
    }

    private func speed(_ s: Double) -> String {
        guard s > 0 else { return "–" }
        return s >= 1 ? String(format: "%.0f s", s) : "1/\(Int((1 / s).rounded())) s"
    }
}
