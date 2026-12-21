import SwiftUI

/// The camera, held upright. Laid out in the 402 × 874 design space and scaled
/// to fit the phone. Top half: timecode, the 16:9 frame, histogram and audio,
/// the values you shoot by and the assist tools. Bottom half: one big dial
/// around the record button.
struct CameraScreen: View {
    @ObservedObject var rig: Rig
    @ObservedObject var live: Live
    let camera: Camera
    let monitor: Monitor
    @Binding var path: [Route]

    @State private var dragPos: Double?
    @State private var dragStartAngle: Double = 0
    @State private var dragStartPos: Double = 0
    @State private var lastDetent = -1
    @State private var settleToken = 0
    @State private var unlocked = false
    @State private var mark: SpotMark?
    @State private var pressTask: Task<Void, Never>?
    @State private var pressStart: CGPoint?
    @State private var longFired = false
    @AppStorage("seenSpotHint") private var seenSpotHint = false
    @State private var showHint = false

    var body: some View {
        GeometryReader { g in
            let k = min(g.size.width / 402, g.size.height / 874)
            deck
                .frame(width: 402, height: 874)
                .scaleEffect(k)
                .frame(width: g.size.width, height: g.size.height)
        }
        .ignoresSafeArea()
        .background(Theme.deck.ignoresSafeArea())
        .onAppear(perform: syncMonitor)
        .onChange(of: rig.tools) { _, _ in syncMonitor() }
        .onChange(of: rig.setup) { _, _ in syncMonitor() }
        .onChange(of: live.recording) { _, rec in
            if !rec { unlocked = false }
            AccessibilityNotification.Announcement(rec ? "Recording" : "Recording stopped").post()
        }
        .onChange(of: live.alert) { _, a in if let a { AccessibilityNotification.Announcement(a).post() } }
    }

    private var deck: some View {
        ZStack(alignment: .topLeading) {
            RadialGradient(colors: [Color(red: 0.082, green: 0.086, blue: 0.098), Theme.deck],
                           center: .bottom, startRadius: 0, endRadius: 560)
            infoRow.place(14, 104, 374, 20)
            TimecodeView(meters: camera.meters, fps: rig.shot.fps, recording: live.recording).place(0, 56, 402, 42)
            viewfinder.place(8, 130, 386, 217)
            if let alert = live.alert {
                Text(alert)
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Capsule().fill(Color.black.opacity(0.78)))
                    .overlay(Capsule().stroke(Theme.rec.opacity(0.7), lineWidth: 1))
                    .frame(maxWidth: 340)
                    .place(8, 290, 386, 50)
                    .transition(.opacity)
                    .task(id: alert) {
                        try? await Task.sleep(for: .seconds(5))
                        if live.alert == alert { live.alert = nil }
                    }
            }
            HistogramCard(meters: camera.meters, kind: rig.setup.monitor, curve: live.color.short).place(8, 355, 189, 62)
            AudioCard(meters: camera.meters, input: live.micOff ? "No mic access" : live.input).place(205, 355, 189, 62)
            valuesRow.place(8, 425, 386, 46)
            toolsRow.place(14, 479, 374, 62)

            Dial(scale: scale, position: dragPos ?? currentPos, dim: locked).frame(width: 402, height: 874)
            dialTouch
            readout.place(0, 664, 402, 92)
            if rig.selected.hasAuto || rig.selected == .tint { autoPill.place(42, 690, 74, 30) }
            clipButton.place(26, 778, 46, 46)
            RecordButton(recording: live.recording) { camera.toggleRecording() }.place(157, 757, 88, 88)
            settingsButton.place(330, 778, 46, 46)
        }
        .coordinateSpace(name: "deck")
        .foregroundStyle(Theme.text)
    }

    // MARK: top

    private var infoRow: some View {
        HStack {
            Button { path.append(.recording) } label: {
                HStack(spacing: 7) {
                    let parts = live.actual.components(separatedBy: " · ")
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                        if i > 0 { Circle().frame(width: 3, height: 3).opacity(0.6) }
                        Text(p)
                    }
                    if live.note != nil { Circle().fill(Theme.amber).frame(width: 5, height: 5) }
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).opacity(0.5)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Recording format \(live.actual). Opens recording settings.")
            Spacer()
            HStack(spacing: 7) {
                Text("MEDIA").font(Theme.ui(9.5)).tracking(1.1).opacity(0.65)
                Text(mediaText)
            }
            .accessibilityElement(children: .combine)
        }
        .font(Theme.num(13))
        .foregroundStyle(Theme.text.opacity(0.82))
    }

    private var mediaText: String {
        let s = Int(live.mediaSeconds)
        if s <= 0 { return "—" }
        return s >= 3600 ? "\(s / 3600)h \(s / 60 % 60)m" : "\(s / 60)m"
    }

    private var viewfinder: some View {
        let vertical = rig.setup.verticalVideo
        let size = CGSize(width: vertical ? 217 * 9 / 16 : 386, height: 217)
        return ZStack {
            Color(white: 0.067)
            MonitorView(monitor: monitor)
                .frame(width: vertical ? 217 * 9 / 16 : 386, height: 217)
                .overlay { if rig.tools.guides { GuideOverlay(aspect: rig.setup.guide.aspect) } }
                .overlay { if let mark { SpotMarkView(mark: mark).id(mark.id) } }
                .contentShape(Rectangle())
                .gesture(spotGesture(size: size))
                .clipShape(RoundedRectangle(cornerRadius: vertical ? 8 : 0))
            if rig.tools.lut {
                Text(lutTag)
                    .font(Theme.ui(9.5)).tracking(1)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 5))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, 10).padding(.top, 9)
            }
            if rig.tools.falseColor && !live.denied { FalseColorKey().frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 8) }
            if showHint && !live.denied {
                Text("Tap to focus and expose · Hold for white balance")
                    .font(Theme.ui(11.5, .medium))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 12)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if live.denied {
                VStack(spacing: 8) {
                    Text("Camera access is off").font(Theme.ui(15))
                    Text("Cine needs the camera to show and record your shot.").font(Theme.ui(12.5, .medium)).opacity(0.7)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(Chip(primary: true))
                    .padding(.top, 4)
                }
                .multilineTextAlignment(.center)
            }
        }
        .onAppear {
            // Shown once, the first time the camera opens, so tap and hold are discoverable.
            guard !seenSpotHint else { return }
            seenSpotHint = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { withAnimation { showHint = true } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { withAnimation { showHint = false } }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(live.recording ? Theme.rec : .white.opacity(0.1), lineWidth: live.recording ? 2 : 1)
        }
        .overlay {
            if live.recording {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.rec.opacity(0.3), lineWidth: 10).blur(radius: 8)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .accessibilityElement(children: live.denied ? .contain : .ignore)
        .accessibilityLabel(live.denied ? "Camera access is off" : live.recording ? "Viewfinder, recording" : "Viewfinder")
        .accessibilityAction(named: "Focus and expose on the centre") { spot(at: CGPoint(x: size.width / 2, y: size.height / 2), size: size) }
        .accessibilityAction(named: "White balance from the centre") { whiteBalance(at: CGPoint(x: size.width / 2, y: size.height / 2), size: size) }
    }

    // MARK: tap to set

    /// Tap: focus and exposure on that spot. Hold: white balance from it.
    private func spotGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                guard pressStart == nil else {
                    if let s = pressStart, hypot(g.location.x - s.x, g.location.y - s.y) > 12 { pressTask?.cancel() }
                    return
                }
                pressStart = g.location
                longFired = false
                let at = g.location
                pressTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(0.5))
                    guard !Task.isCancelled else { return }
                    longFired = true
                    whiteBalance(at: at, size: size)
                }
            }
            .onEnded { g in
                pressTask?.cancel()
                defer { pressStart = nil }
                guard !longFired, let s = pressStart, hypot(g.location.x - s.x, g.location.y - s.y) <= 12 else { return }
                spot(at: s, size: size)
            }
    }

    /// From a point on the monitor to the sensor's buffer (0…1), which is
    /// landscape and turned a quarter from the upright picture.
    private func bufferPoint(_ p: CGPoint, size: CGSize) -> CGPoint {
        let tx = min(max(p.x / size.width, 0), 1), ty = min(max(p.y / size.height, 0), 1)
        let band = rig.setup.verticalVideo ? 1.0 : (9.0 / 16) * (9.0 / 16)   // the 16:9 band of the tall picture
        let u = tx, v = (1 - band) / 2 + ty * band
        return CGPoint(x: v, y: 1 - u)
    }

    private func spot(at p: CGPoint, size: CGSize) {
        let id = UUID()
        mark = SpotMark(id: id, point: p, kind: .spot, text: "Focus · Exposure")
        Haptics.press()
        var parts: [String?] = [nil, nil]
        func update() {
            guard mark?.id == id else { return }
            mark?.text = parts.compactMap { $0 }.joined(separator: " · ")
            mark?.settled = parts.allSatisfy { $0 != nil }
        }
        camera.spot(bufferPoint(p, size: size), focus: { r in
            guard let m = r.metres else { return }
            rig.set(.focus, m)
            parts[0] = distance(m) + (m >= 999 ? "" : " m")
            update()
        }, exposure: { r in
            guard let iso = r.iso else { return }
            rig.set(.iso, iso)
            parts[1] = "ISO \(Int(iso))"
            update()
        })
    }

    private func whiteBalance(at p: CGPoint, size: CGSize) {
        let id = UUID()
        mark = SpotMark(id: id, point: p, kind: .whiteBalance, text: "White balance")
        Haptics.press()
        camera.whiteBalance(at: bufferPoint(p, size: size)) { r in
            guard let k = r.kelvin, let t = r.tint else { return }
            rig.set(.wb, (k / 50).rounded() * 50)
            rig.set(.tint, t.rounded())
            guard mark?.id == id else { return }
            mark?.text = "\(Int((k / 50).rounded() * 50)) K · Tint \(signed(t.rounded()))"
            mark?.settled = true
        }
    }

    private var lutTag: String {
        switch rig.setup.lut {
        case .film: "FILM 709"
        case .neutral: "LOG → 709"
        case .custom: (rig.setup.customLUTName ?? "Custom").uppercased()
        }
    }

    // MARK: values and tools

    private var valuesRow: some View {
        HStack(spacing: 2) {
            ForEach(Param.allCases) { p in
                let on = rig.selected == p
                let v = cellValue(p)
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { rig.selected = p }
                    Haptics.detent()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            if on { Circle().fill(Theme.amber).frame(width: 5, height: 5) }
                            Text(p.short.uppercased()).font(.system(size: 9.5, weight: .semibold).width(.condensed)).tracking(0.7)
                                .foregroundStyle(on ? .white.opacity(0.8) : Theme.text.opacity(0.5))
                            if rig.isAuto(p) && p != .focus {
                                Text("A").font(.system(size: 8, weight: .bold))
                                    .padding(.horizontal, 3).padding(.vertical, 2)
                                    .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                            }
                        }
                        .lineLimit(1)
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text(v.0).font(Theme.num(16))
                            if let unit = v.1 { Text(unit).font(Theme.num(10.5)).opacity(0.7) }
                        }
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(on ? .white : Theme.text.opacity(0.85))
                    }
                    .padding(.leading, 7).padding(.trailing, 1).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(on ? .white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(p.short) \(v.0) \(v.1 ?? "")\(rig.isAuto(p) ? ", auto" : "")")
                .accessibilityHint("Puts \(p.short) on the dial")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityShowsLargeContentViewer { Text("\(p.short) \(v.0)\(v.1 ?? "")") }
            }
        }
    }

    /// The number shown for `p` in the row, and its unit.
    private func cellValue(_ p: Param) -> (String, String?) {
        switch p {
        case .lens: return (fmt(rig.shot.lensMM), "mm")
        case .fps: return ("\(rig.shot.fps)", nil)
        case .shutter: return (rig.shutterLabel(rig.shot.shutterAngle), nil)
        case .iso: return (fmt(isoShown), nil)
        case .wb: return (fmt(kelvinShown), "K")
        case .tint: return (signed(tintShown), nil)
        case .focus:
            if rig.shot.focusAuto { return ("AF", nil) }
            return (distance(rig.shot.focusDistance), rig.shot.focusDistance >= 999 ? nil : "m")
        }
    }

    private var isoShown: Double { rig.shot.isoAuto ? ((live.autoISO ?? rig.shot.iso) / 10).rounded() * 10 : rig.shot.iso }
    private var kelvinShown: Double { rig.shot.wbAuto ? ((live.autoKelvin ?? rig.shot.kelvin) / 100).rounded() * 100 : rig.shot.kelvin }
    private var tintShown: Double { rig.shot.wbAuto ? (live.autoTint ?? rig.shot.tint).rounded() : rig.shot.tint }
    private var focusShown: Double { rig.shot.focusAuto ? (live.autoFocus ?? rig.shot.focusDistance) : rig.shot.focusDistance }

    private var toolsRow: some View {
        HStack(alignment: .top) {
            tool(.peak, "Peaking", \.peaking)
            Spacer(minLength: 0)
            tool(.zebra, "Zebra", \.zebra)
            Spacer(minLength: 0)
            tool(.falseColor, "False col.", \.falseColor)
            Spacer(minLength: 0)
            tool(.lut, "LUT", \.lut)
            Spacer(minLength: 0)
            tool(.guides, "Guides", \.guides)
        }
        .padding(.horizontal, 6)
    }

    private func tool(_ icon: ToolIcon.Kind, _ label: String, _ key: WritableKeyPath<Tools, Bool>) -> some View {
        let on = rig.tools[keyPath: key]
        return Button {
            rig.tools[keyPath: key].toggle()
            Haptics.detent()
        } label: {
            VStack(spacing: 6) {
                ToolIcon(kind: icon)
                    .frame(width: 21, height: 21)
                    .frame(width: 46, height: 46)
                    .background(on ? .white.opacity(0.17) : Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if on { Circle().fill(Theme.amber).frame(width: 5, height: 5).padding(5) }
                    }
                    .foregroundStyle(on ? .white : Theme.text.opacity(0.82))
                Text(label.uppercased()).font(Theme.ui(8.5)).tracking(0.5)
                    .foregroundStyle(Theme.text.opacity(0.65)).fixedSize()
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityShowsLargeContentViewer { Text(label) }
    }

    // MARK: dial

    private var scale: DialScale {
        var s = rig.scale(rig.selected, lenses: live.lenses)
        if rig.selected == .fps {
            let ok = s.detents.filter { live.fpsAvailable.contains(Int($0.value)) }
            if !ok.isEmpty { s.detents = ok }
        }
        return s
    }

    private var shownValue: Double {
        switch rig.selected {
        case .iso: isoShown
        case .wb: kelvinShown
        case .tint: tintShown
        case .focus: focusShown
        default: rig.value(rig.selected)
        }
    }

    private var currentPos: Double { Double(scale.index(of: shownValue)) }

    /// Recording locks the dial (unless turned off in Settings); a double tap unlocks it for this take.
    /// Frame rate can never change mid-take.
    private var locked: Bool {
        live.recording && ((rig.setup.lockOnRecord && !unlocked) || rig.selected == .fps)
    }

    private var dialTouch: some View {
        Color.clear
            .frame(width: 402, height: 874)
            .contentShape(DialTouchArea())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("deck"))
                    .onChanged(turn)
                    .onEnded(settle)
            )
            .onTapGesture(count: 2) {
                if live.recording && !unlocked { unlocked = true; Haptics.press() }
            }
            .accessibilityElement()
            .accessibilityLabel("\(readoutCap) dial")
            .accessibilityValue(readoutNumber.0 + (readoutNumber.1 ?? ""))
            .accessibilityAdjustableAction { dir in
                guard !locked else { return }
                let n = scale.detents.count
                let i = Int(currentPos) + (dir == .increment ? 1 : -1)
                guard i >= 0, i < n else { return }
                rig.set(rig.selected, scale.detents[i].value)
            }
    }

    private func angle(_ p: CGPoint) -> Double {
        atan2(p.x - DialGeo.center.x, DialGeo.center.y - p.y) * 180 / .pi
    }

    private func wrap(_ d: Double) -> Double {
        var d = d
        while d > 180 { d -= 360 }
        while d < -180 { d += 360 }
        return d
    }

    private func turn(_ v: DragGesture.Value) {
        guard !locked else { return }
        let s = scale
        let n = s.detents.count
        if dragPos == nil {
            dragStartAngle = angle(v.startLocation)
            dragStartPos = currentPos
            lastDetent = Int(currentPos)
            settleToken += 1
        }
        // Turning the dial clockwise rolls lower values under the index, like a lens barrel.
        let p = dragStartPos - wrap(angle(v.location) - dragStartAngle) / s.step
        dragPos = min(max(p, -0.35), Double(n - 1) + 0.35)
        let i = Int(min(max(p.rounded(), 0), Double(n - 1)))
        if i != lastDetent {
            lastDetent = i
            Haptics.detent()
            rig.set(rig.selected, s.detents[i].value)
        }
    }

    private func settle(_ v: DragGesture.Value) {
        guard dragPos != nil else { return }
        let s = scale
        let n = s.detents.count
        let fling = dragStartPos - wrap(angle(v.predictedEndLocation) - dragStartAngle) / s.step
        let target = Int(min(max(fling.rounded(), 0), Double(n - 1)))
        if target != lastDetent {
            lastDetent = target
            Haptics.detent()
            rig.set(rig.selected, s.detents[target].value)
        }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { dragPos = Double(target) }
        let token = settleToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if token == settleToken { dragPos = nil }
        }
    }

    // MARK: readout

    private var readoutCap: String {
        switch rig.selected {
        case .lens: "Lens"
        case .fps: "Frame rate"
        case .shutter: rig.setup.shutterAsAngle ? "Shutter angle" : "Shutter speed"
        case .iso: "ISO"
        case .wb: "White balance"
        case .tint: "Tint"
        case .focus: rig.shot.focusAuto ? "Autofocus" : "Manual focus"
        }
    }

    private var readoutNumber: (String, String?) {
        switch rig.selected {
        case .focus:
            if rig.shot.focusAuto { return (distance(focusShown), focusShown >= 999 ? nil : "m") }
            return cellValue(.focus)
        default: return cellValue(rig.selected)
        }
    }

    private var readoutSub: String {
        if locked { return rig.selected == .fps ? "Frame rate is set before you roll" : "Locked while recording · double-tap to unlock" }
        let fps = Double(rig.shot.fps)
        switch rig.selected {
        case .lens:
            let f = Camera.zoomFactor(mm: rig.shot.lensMM)
            let lens = rig.shot.lensMM < 24 ? "ultra wide" : rig.shot.lensMM < 77 ? "main camera" : "telephoto"
            return String(format: f < 1 ? "%.1f× · %@" : "%g× · %@", f, lens)
        case .fps:
            switch rig.shot.fps {
            case 24: return "Cinema"
            case 25: return "PAL broadcast"
            case 30: return "Video"
            default: return String(format: "Slow motion: %g× played at %d", fps / (rig.shot.fps == 50 ? 25 : 24), rig.shot.fps == 50 ? 25 : 24)
            }
        case .shutter:
            let speed = "1/" + fmt((360 / rig.shot.shutterAngle * fps).rounded()) + " s"
            return rig.setup.shutterAsAngle ? "\(speed) at \(rig.shot.fps) fps" : "\(fmt(rig.shot.shutterAngle))° at \(rig.shot.fps) fps"
        case .iso:
            if rig.shot.isoAuto { return "Auto · holds the shutter you set" }
            return isoShown <= 400 ? "Clean shadows" : isoShown <= 1600 ? "A little grain" : "Grainy · add light if you can"
        case .wb:
            if rig.shot.wbAuto { return "Auto" }
            let k = kelvinShown
            return k < 2900 ? "Candle and warm bulbs" : k < 3700 ? "Tungsten" : k < 4800 ? "Fluorescent" : k < 6000 ? "Daylight" : k < 7000 ? "Cloudy" : "Shade"
        case .tint: return rig.shot.wbAuto ? "Auto" : "Green  ←  →  Magenta"
        case .focus:
            if rig.shot.focusAuto { return "Turn the dial to focus by hand" }
            return rig.tools.peaking ? "Approximate · green edges are sharp" : "Approximate distance"
        }
    }

    private var readout: some View {
        VStack(spacing: 6) {
            Text(readoutCap.uppercased()).font(Theme.ui(10.5)).tracking(1.9).foregroundStyle(Theme.amber)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(readoutNumber.0).font(Theme.num(52)).contentTransition(.numericText())
                if let u = readoutNumber.1 { Text(u).font(Theme.num(24)) }
            }
            .frame(height: 47)
            Text(readoutSub).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.text.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .animation(.snappy(duration: 0.2), value: readoutNumber.0)
        .accessibilityHidden(true)
    }

    private var autoPill: some View {
        let on = rig.isAuto(rig.selected)
        return Button {
            let p = rig.selected
            if on {
                // Turning Auto off holds what Auto had chosen, so nothing jumps
                // (the same as Blackmagic Camera).
                switch p {
                case .iso: if let v = live.autoISO { rig.set(.iso, v.rounded()) } else { rig.toggleAuto(p) }
                case .wb, .tint:
                    if let k = live.autoKelvin, let t = live.autoTint {
                        rig.set(.wb, (k / 50).rounded() * 50); rig.set(.tint, t.rounded())
                    } else { rig.toggleAuto(p) }
                case .focus: if let m = live.autoFocus { rig.set(.focus, m) } else { rig.toggleAuto(p) }
                default: rig.toggleAuto(p)
                }
            } else {
                rig.toggleAuto(p)
            }
            Haptics.press()
        } label: {
            HStack(spacing: 6) {
                Text("A").font(.system(size: 11, weight: .bold))
                Text("Auto").font(Theme.ui(11)).tracking(0.6)
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(on ? .white.opacity(0.17) : Theme.card, in: Capsule())
            .foregroundStyle(on ? .white : Theme.text.opacity(0.8))
            .overlay { if on { Capsule().strokeBorder(Theme.amber.opacity(0.6), lineWidth: 1) } }
        }
        .buttonStyle(PressStyle())
        .disabled(locked)
        .opacity(locked ? 0.5 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Auto \(readoutCap)")
        .accessibilityValue(on ? "On" : "Off")
    }

    // MARK: corners

    private var clipButton: some View {
        Button { path.append(.clips) } label: {
            ZStack(alignment: .bottomTrailing) {
                if let thumb = live.lastClip?.thumb {
                    Image(uiImage: thumb).resizable().scaledToFill().frame(width: 46, height: 46).clipped()
                } else {
                    Color.white.opacity(0.06)
                    Image(systemName: "film").font(.system(size: 16)).opacity(0.45)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let d = live.lastClip?.duration, d > 0 {
                    Text(String(format: "%d:%02d", Int(d) / 60, Int(d) % 60))
                        .font(Theme.num(9)).foregroundStyle(.white)
                        .shadow(color: .black, radius: 2)
                        .padding(.trailing, 4).padding(.bottom, 3)
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.white.opacity(0.34), lineWidth: 1.5))
        }
        .buttonStyle(PressStyle())
        .opacity(live.recording ? 0.35 : 1)
        .disabled(live.recording)
        .accessibilityLabel("Clips")
        .accessibilityShowsLargeContentViewer { Label("Clips", systemImage: "film") }
    }

    private var settingsButton: some View {
        Button { path.append(.settings) } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 20, weight: .regular))
                .frame(width: 46, height: 46)
                .background(.white.opacity(0.09), in: Circle())
        }
        .buttonStyle(PressStyle())
        .opacity(live.recording ? 0.35 : 1)
        .disabled(live.recording)
        .accessibilityLabel("Settings")
        .accessibilityShowsLargeContentViewer { Label("Settings", systemImage: "gearshape") }
    }

    // MARK: monitor

    private func syncMonitor() {
        let s = rig.setup, t = rig.tools
        var l = MonitorLook()
        l.vertical = s.verticalVideo
        l.lut = t.lut ? (s.lut == .film ? 1 : s.lut == .neutral ? 2 : 3) : 0
        l.zebra = t.zebra
        l.zebraLevel = Float(s.zebraLevel) / 100 - (s.zebraLevel >= 100 ? 0.01 : 0)
        l.peaking = t.peaking
        let peaks: [SIMD4<Float>] = [[0.36, 1, 0.48, 1], [1, 1, 1, 1], [1, 0.35, 0.35, 1], [0.35, 0.78, 1, 1]]
        l.peak = peaks[min(max(s.peakingColor, 0), 3)]
        l.falseColor = t.falseColor
        monitor.look = l
        Haptics.on = s.haptics
    }
}

// MARK: - Pieces

extension View {
    /// Places a view at a rectangle of the design space (top-left x, y, width, height).
    func place(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> some View {
        frame(width: w, height: h).position(x: x + w / 2, y: y + h / 2)
    }
}

struct TimecodeView: View {
    @ObservedObject var meters: Meters
    var fps: Int
    var recording: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(timecode(recording ? meters.frames : 0, fps: fps))
                .font(Theme.num(38)).tracking(0.4)
                .foregroundStyle(recording ? Theme.rec : Theme.text)
            Text(recording ? "REC" : "STBY")
                .font(.system(size: 10, weight: .bold)).tracking(1.4)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(recording ? Theme.rec : .white.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(recording ? .white : Theme.text.opacity(0.7))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(recording ? "Recording" : "Standby")
        .accessibilityValue(recording ? timecode(meters.frames, fps: fps) : "")
    }
}

struct HistogramCard: View {
    @ObservedObject var meters: Meters
    var kind: MonitorKind
    var curve: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(kind.rawValue.uppercased())
                Spacer()
                Text(curve)
            }
            .font(Theme.ui(9.5)).tracking(1.1).foregroundStyle(Theme.text.opacity(0.65))
            Canvas { ctx, size in
                let h = meters.hist
                let W = size.width, H = size.height
                if kind == .histogram {
                    let n = Histogram.bins
                    func line(_ v: [Float]) -> Path {
                        var p = Path()
                        for i in 0..<n {
                            let pt = CGPoint(x: W * CGFloat(i) / CGFloat(n - 1), y: H - H * CGFloat(v[i]))
                            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                        }
                        return p
                    }
                    var fill = line(h.luma)
                    fill.addLine(to: CGPoint(x: W, y: H)); fill.addLine(to: CGPoint(x: 0, y: H)); fill.closeSubpath()
                    ctx.fill(fill, with: .color(.white.opacity(0.16)))
                    ctx.stroke(line(h.r), with: .color(Color(red: 1, green: 0.42, blue: 0.37).opacity(0.7)), lineWidth: 1)
                    ctx.stroke(line(h.g), with: .color(Color(red: 0.37, green: 0.88, blue: 0.48).opacity(0.7)), lineWidth: 1)
                    ctx.stroke(line(h.b), with: .color(Color(red: 0.44, green: 0.66, blue: 1).opacity(0.7)), lineWidth: 1)
                    let clipping = h.luma[n - 1] > 0.04
                    var edge = Path(); edge.move(to: CGPoint(x: W - 0.5, y: 0)); edge.addLine(to: CGPoint(x: W - 0.5, y: H))
                    ctx.stroke(edge, with: .color(clipping ? Theme.rec.opacity(0.8) : .white.opacity(0.12)), lineWidth: 1)
                } else {
                    let cols = Histogram.waveCols, rows = Histogram.waveRows
                    let cw = W / CGFloat(cols), rh = H / CGFloat(rows)
                    for c in 0..<cols {
                        for r in 0..<rows {
                            let v = h.wave[c * rows + r]
                            guard v > 0.02 else { continue }
                            ctx.fill(Path(CGRect(x: CGFloat(c) * cw, y: H - CGFloat(r + 1) * rh, width: cw, height: rh)),
                                     with: .color(Color(red: 0.6, green: 1, blue: 0.7).opacity(Double(v) * 0.85)))
                        }
                    }
                }
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(kind.rawValue)
    }
}

struct AudioCard: View {
    @ObservedObject var meters: Meters
    var input: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("AUDIO")
                Spacer()
                Text(input).lineLimit(1)
            }
            .font(Theme.ui(9.5)).tracking(1.1).foregroundStyle(Theme.text.opacity(0.65))
            VStack(spacing: 5) {
                bar(meters.audio.first ?? -90)
                bar(meters.audio.count > 1 ? meters.audio[1] : meters.audio.first ?? -90)
            }
            .padding(.top, 8)
            HStack {
                ForEach(["−48", "−24", "−12", "−6", "0"], id: \.self) { t in
                    Text(t)
                    if t != "0" { Spacer() }
                }
            }
            .font(Theme.num(8)).foregroundStyle(Theme.text.opacity(0.55))
            .padding(.top, 5)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Audio meters, \(input)")
    }

    private func bar(_ db: Float) -> some View {
        GeometryReader { g in
            let f = CGFloat(min(1, max(0, (db + 48) / 48)))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                LinearGradient(stops: [
                    .init(color: Color(red: 0.24, green: 0.86, blue: 0.52), location: 0),
                    .init(color: Color(red: 0.24, green: 0.86, blue: 0.52), location: 0.83),
                    .init(color: Color(red: 1, green: 0.84, blue: 0.04), location: 0.83),
                    .init(color: Color(red: 1, green: 0.84, blue: 0.04), location: 0.935),
                    .init(color: Theme.rec, location: 0.935),
                ], startPoint: .leading, endPoint: .trailing)
                .frame(width: g.size.width)
                .mask(alignment: .leading) { Capsule().frame(width: g.size.width * f) }
                .animation(.linear(duration: 0.07), value: f)
            }
        }
        .frame(height: 6)
    }
}

/// Darkens what falls outside the chosen frame guide, e.g. 2.39 inside 16:9.
struct GuideOverlay: View {
    var aspect: CGFloat

    var body: some View {
        GeometryReader { g in
            let W = g.size.width, H = g.size.height
            let r = aspect > W / H ? CGRect(x: 0, y: (H - W / aspect) / 2, width: W, height: W / aspect)
                                   : CGRect(x: (W - H * aspect) / 2, y: 0, width: H * aspect, height: H)
            Path { p in
                p.addRect(CGRect(origin: .zero, size: g.size))
                p.addRect(r)
            }
            .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            Path(r).stroke(Color.white.opacity(0.55), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// The assist tool icons, drawn on a 20 × 20 grid like the mockup.
struct ToolIcon: View {
    enum Kind { case peak, zebra, falseColor, lut, guides }
    var kind: Kind

    var body: some View {
        Canvas { ctx, size in
            let k = size.width / 20
            ctx.scaleBy(x: k, y: k)
            var p = Path()
            switch kind {
            case .peak:
                p.addEllipse(in: CGRect(x: 7, y: 7, width: 6, height: 6))
                for (a, b) in [((10, 2.5), (10, 5)), ((10, 15), (10, 17.5)), ((2.5, 10), (5, 10)), ((15, 10), (17.5, 10))] {
                    p.move(to: CGPoint(x: a.0, y: a.1)); p.addLine(to: CGPoint(x: b.0, y: b.1))
                }
            case .zebra:
                p.addRoundedRect(in: CGRect(x: 3, y: 3, width: 14, height: 14), cornerSize: CGSize(width: 3, height: 3))
                for (a, b) in [((3, 10), (10, 3)), ((5, 17), (17, 5)), ((11, 17), (17, 11))] {
                    p.move(to: CGPoint(x: a.0, y: a.1)); p.addLine(to: CGPoint(x: b.0, y: b.1))
                }
            case .falseColor:
                p.addRoundedRect(in: CGRect(x: 3, y: 4, width: 14, height: 12), cornerSize: CGSize(width: 2.5, height: 2.5))
                p.move(to: CGPoint(x: 7.7, y: 4)); p.addLine(to: CGPoint(x: 7.7, y: 16))
                p.move(to: CGPoint(x: 12.3, y: 4)); p.addLine(to: CGPoint(x: 12.3, y: 16))
            case .lut:
                p.move(to: CGPoint(x: 5, y: 3)); p.addLine(to: CGPoint(x: 5, y: 14))
                p.addArc(center: CGPoint(x: 8, y: 14), radius: 3, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
                p.addLine(to: CGPoint(x: 15, y: 17))
                p.move(to: CGPoint(x: 9, y: 3)); p.addLine(to: CGPoint(x: 9, y: 11))
                p.addArc(center: CGPoint(x: 11, y: 11), radius: 2, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
                p.addLine(to: CGPoint(x: 17, y: 13))
            case .guides:
                p.move(to: CGPoint(x: 3, y: 7)); p.addLine(to: CGPoint(x: 3, y: 3)); p.addLine(to: CGPoint(x: 7, y: 3))
                p.move(to: CGPoint(x: 13, y: 3)); p.addLine(to: CGPoint(x: 17, y: 3)); p.addLine(to: CGPoint(x: 17, y: 7))
                p.move(to: CGPoint(x: 17, y: 13)); p.addLine(to: CGPoint(x: 17, y: 17)); p.addLine(to: CGPoint(x: 13, y: 17))
                p.move(to: CGPoint(x: 7, y: 17)); p.addLine(to: CGPoint(x: 3, y: 17)); p.addLine(to: CGPoint(x: 3, y: 13))
            }
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Tap to set

struct SpotMark: Equatable {
    enum Kind { case spot, whiteBalance }
    var id: UUID
    var point: CGPoint
    var kind: Kind
    var text: String
    var settled = false
}

/// The amber mark where you tapped: a square for focus and exposure, a circle
/// for white balance. It lands a little large, settles, shows what it set,
/// then fades.
struct SpotMarkView: View {
    let mark: SpotMark
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false
    @State private var gone = false

    var body: some View {
        GeometryReader { geo in
            let size: CGFloat = 58
            let x = min(max(mark.point.x, size / 2 + 2), geo.size.width - size / 2 - 2)
            let y = min(max(mark.point.y, size / 2 + 2), geo.size.height - size / 2 - 24)
            ZStack {
                Group {
                    if mark.kind == .spot {
                        RoundedRectangle(cornerRadius: 3).stroke(Theme.amber, lineWidth: 1.5)
                    } else {
                        Circle().stroke(Theme.amber, lineWidth: 1.5)
                    }
                }
                .frame(width: size, height: size)
                .scaleEffect(landed ? 1 : 1.35)
                .opacity(mark.settled ? 1 : 0.85)
                .position(x: x, y: y)

                Text(mark.text)
                    .font(Theme.num(10.5))
                    .foregroundStyle(Theme.amber)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .fixedSize()
                    .position(x: min(max(x, 70), geo.size.width - 70), y: y + size / 2 + 13)
                    .animation(.snappy(duration: 0.2), value: mark.text)
            }
            .opacity(gone ? 0 : 1)
            .shadow(color: .black.opacity(0.4), radius: 2)
        }
        .allowsHitTesting(false)
        .onAppear {
            if reduceMotion { landed = true } else { withAnimation(.spring(duration: 0.3, bounce: 0.25)) { landed = true } }
        }
        .task(id: mark.settled) {
            guard mark.settled else { return }
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.easeOut(duration: 0.5)) { gone = true }
        }
        .accessibilityLabel(mark.text)
    }
}

/// What the false colours mean, shown under the picture while False colour is on.
struct FalseColorKey: View {
    private let keys: [(Color, String)] = [
        (Color(red: 0.55, green: 0.1, blue: 0.75), "Black"), (Color(red: 0.15, green: 0.35, blue: 1), "Shadow"),
        (Color(red: 0.25, green: 0.85, blue: 0.35), "Grey 18%"), (Color(red: 1, green: 0.55, blue: 0.7), "Skin"),
        (Color(red: 1, green: 0.9, blue: 0.2), "Near clip"), (Color(red: 1, green: 0.15, blue: 0.1), "Clipped"),
    ]

    var body: some View {
        HStack(spacing: 7) {
            ForEach(keys, id: \.1) { c, name in
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8)
                    Text(name)
                }
            }
        }
        .font(Theme.ui(8.5, .medium)).foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.6)))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("False colour key: purple black, blue shadow, green 18 percent grey, pink skin, yellow near clipping, red clipped")
    }
}
