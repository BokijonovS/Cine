import SwiftUI

/// Geometry of the lower half, in the 402 × 874 design space.
enum DialGeo {
    static let center = CGPoint(x: 201, y: 801)
    static let radius: CGFloat = 218
    static let band: CGFloat = 46
}

/// The big dial: a band around the record button, only its top arc on screen.
/// `position` is the stop under the amber index, fractional while it turns.
struct Dial: View, Animatable {
    var scale: DialScale
    var position: Double
    var dim: Bool

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        Canvas { ctx, _ in
            let c = DialGeo.center, R = DialGeo.radius, B = DialGeo.band
            func ring(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }
            ctx.stroke(ring(R), with: .color(.white.opacity(0.05)), lineWidth: B)
            ctx.stroke(ring(R + B / 2), with: .color(.white.opacity(0.14)), lineWidth: 1)
            ctx.stroke(ring(R - B / 2), with: .color(.white.opacity(0.08)), lineWidth: 1)

            func point(_ r: CGFloat, _ deg: Double) -> CGPoint {
                let a = (deg - 90) * .pi / 180
                return CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
            }
            func fade(_ deg: Double) -> Double { max(0, min(1, 1 - (abs(deg) - 36) / 20)) }

            let step = scale.step
            for (i, d) in scale.detents.enumerated() {
                let deg = (Double(i) - position) * step
                // decorative ticks between this stop and the next
                if scale.minors > 0, i < scale.detents.count - 1 {
                    for m in 1...scale.minors {
                        let md = deg + step * Double(m) / Double(scale.minors + 1)
                        let o = fade(md)
                        guard o > 0 else { continue }
                        var p = Path(); p.move(to: point(R + 2, md)); p.addLine(to: point(R + 18, md))
                        ctx.stroke(p, with: .color(.white.opacity(0.36 * o)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    }
                }
                let o = fade(deg)
                guard o > 0 else { continue }
                let major = d.label != nil
                var p = Path(); p.move(to: point(major ? R - 14 : R + 2, deg)); p.addLine(to: point(R + 18, deg))
                ctx.stroke(p, with: .color(.white.opacity((major ? 0.92 : 0.36) * o)),
                           style: StrokeStyle(lineWidth: major ? 1.7 : 1, lineCap: .round))
                if let label = d.label {
                    let on = abs(deg) < step / 2
                    var t = ctx
                    t.translateBy(x: c.x, y: c.y)
                    t.rotate(by: .degrees(deg))
                    t.opacity = o
                    t.draw(Text(label).font(Theme.num(12)).foregroundColor(on ? .white : Theme.text.opacity(0.8)),
                           at: CGPoint(x: 0, y: -(R - B / 2 - 11)), anchor: .center)
                }
                if let dot = d.dot {
                    let on = abs(deg) < step / 2
                    let r: CGFloat = on ? 5 : 3.6
                    let q = point(R + B / 2 + 9, deg)
                    let rect = CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2)
                    ctx.opacity = o
                    ctx.fill(Path(ellipseIn: rect), with: .color(dot))
                    ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(on ? 0.95 : 0.32)), lineWidth: on ? 1.5 : 0.75)
                    ctx.opacity = 1
                }
            }
            var index = Path()
            index.move(to: CGPoint(x: c.x, y: c.y - R - B / 2 - 6))
            index.addLine(to: CGPoint(x: c.x, y: c.y - R + B / 2 - 2))
            ctx.stroke(index, with: .color(Theme.amber), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        .opacity(dim ? 0.5 : 1)
        .allowsHitTesting(false)
    }
}

/// The top part of the dial band, where a thumb turns it. Leaves the record
/// button and the two corner buttons free.
struct DialTouchArea: Shape {
    func path(in rect: CGRect) -> Path {
        let c = DialGeo.center
        var p = Path()
        p.addArc(center: c, radius: DialGeo.radius + 44, startAngle: .degrees(-152), endAngle: .degrees(-28), clockwise: false)
        p.addArc(center: c, radius: 112, startAngle: .degrees(-28), endAngle: .degrees(-152), clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// Record: a matte ivory disc in a full ivory ring. Recording turns the whole
/// ring red and closes the disc to a square. No progress arc: takes have no set length.
struct RecordButton: View {
    var recording: Bool
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let ivoryTop = Color(red: 0.953, green: 0.945, blue: 0.922)
    private let ivoryBottom = Color(red: 0.851, green: 0.835, blue: 0.796)

    var body: some View {
        Button {
            Haptics.press()
            action()
        } label: {
            ZStack {
                Circle().fill(Theme.deck).frame(width: 81, height: 81)
                if recording {
                    Circle().stroke(Theme.rec, lineWidth: 7).frame(width: 77, height: 77).blur(radius: 3).opacity(0.35)
                }
                Circle().stroke(recording ? Theme.rec : Theme.text, lineWidth: 3.5).frame(width: 77, height: 77)
                let side: CGFloat = recording ? 28 : 62
                let corner: CGFloat = recording ? 6 : 31
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(LinearGradient(colors: [ivoryTop, ivoryBottom], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(Color.black.opacity(0.13), lineWidth: 1))
                    .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).inset(by: 0.5)
                        .stroke(Color.white.opacity(recording ? 0 : 0.6), lineWidth: 1))
                    .frame(width: side, height: side)
            }
            .frame(width: 88, height: 88)
            .contentShape(Circle())
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.78), value: recording)
        }
        .buttonStyle(PressStyle(amount: 0.95))
        .accessibilityLabel(recording ? "Stop recording" : "Record")
        .accessibilityShowsLargeContentViewer { Label(recording ? "Stop recording" : "Record", systemImage: recording ? "stop.fill" : "record.circle") }
    }
}

/// Shrinks a little while pressed.
struct PressStyle: ButtonStyle {
    var amount: CGFloat = 0.92
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? amount : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
