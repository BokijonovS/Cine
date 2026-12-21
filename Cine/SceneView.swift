import SwiftUI

/// A path written in SVG syntax (M, L, H, V, C, Z, absolute) in a 377 × 503 design space,
/// stretched to whatever rect it is drawn in.
struct SVG: Shape {
    let d: String

    func path(in rect: CGRect) -> Path {
        var tokens: [String] = []
        var tok = ""
        for ch in d {
            if ch.isLetter {
                if !tok.isEmpty { tokens.append(tok); tok = "" }
                tokens.append(String(ch))
            } else if ch == "-" {
                if !tok.isEmpty { tokens.append(tok) }
                tok = "-"
            } else if ch.isNumber || ch == "." {
                tok.append(ch)
            } else if !tok.isEmpty {
                tokens.append(tok); tok = ""
            }
        }
        if !tok.isEmpty { tokens.append(tok) }

        let sx = rect.width / 377, sy = rect.height / 503
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var p = Path()
        var cmd: Character = "M"
        var cx = 0.0, cy = 0.0
        var k = 0
        func num(_ i: Int) -> Double { i < tokens.count ? (Double(tokens[i]) ?? 0) : 0 }
        while k < tokens.count {
            if let c = tokens[k].first, c.isLetter {
                cmd = c; k += 1
                if cmd == "Z" { p.closeSubpath() }
                continue
            }
            switch cmd {
            case "M":
                cx = num(k); cy = num(k + 1); k += 2
                p.move(to: pt(cx, cy)); cmd = "L"
            case "L":
                cx = num(k); cy = num(k + 1); k += 2
                p.addLine(to: pt(cx, cy))
            case "H":
                cx = num(k); k += 1
                p.addLine(to: pt(cx, cy))
            case "V":
                cy = num(k); k += 1
                p.addLine(to: pt(cx, cy))
            case "C":
                let c1 = pt(num(k), num(k + 1)), c2 = pt(num(k + 2), num(k + 3))
                cx = num(k + 4); cy = num(k + 5); k += 6
                p.addCurve(to: pt(cx, cy), control1: c1, control2: c2)
            default:
                k += 1
            }
        }
        return p
    }
}

/// Small pine silhouettes for the sunset's foreground.
private struct Pines: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 377, sy = rect.height / 503
        let trees: [(Double, Double, Double)] = [(46, 470, 1.15), (72, 474, 0.8), (20, 478, 0.72), (318, 468, 1.3), (346, 470, 0.92), (292, 472, 0.68)]
        let shape: [(Double, Double)] = [(0, -48), (9, -30), (5, -30), (13, -15), (8, -15), (17, 0), (-17, 0), (-8, -15), (-13, -15), (-5, -30), (-9, -30)]
        var p = Path()
        for (x, y, s) in trees {
            let pts = shape.map { CGPoint(x: rect.minX + (x + $0.0 * s) * sx, y: rect.minY + (y + $0.1 * s) * sy) }
            p.addLines(pts)
            p.closeSubpath()
        }
        return p
    }
}

/// Stand-in for the live camera when there is none (the Simulator).
/// `blur` is the portrait depth blur applied to everything behind the subject.
struct SceneView: View {
    var scene: Int
    var blur: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let k = w / 377
            ZStack {
                if scene == 0 {
                    sunsetBack(w, h, k).blur(radius: blur * 0.45 * k)
                    sunsetFront
                } else {
                    flowerBack(w, h, k).blur(radius: blur * k)
                    flowerFront(k)
                }
            }
            .frame(width: w, height: h)
            .clipped()
        }
    }

    // MARK: sunset

    private func sunsetBack(_ w: CGFloat, _ h: CGFloat, _ k: CGFloat) -> some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: Color(red: 0.09, green: 0.12, blue: 0.29), location: 0),
                .init(color: Color(red: 0.24, green: 0.26, blue: 0.49), location: 0.28),
                .init(color: Color(red: 0.60, green: 0.37, blue: 0.55), location: 0.46),
                .init(color: Color(red: 0.89, green: 0.54, blue: 0.45), location: 0.56),
                .init(color: Color(red: 1.0, green: 0.75, blue: 0.53), location: 0.63),
                .init(color: Color(red: 1.0, green: 0.87, blue: 0.68), location: 0.72),
                .init(color: Color(red: 1.0, green: 0.91, blue: 0.77), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(red: 1, green: 0.95, blue: 0.8).opacity(0.95), Color(red: 1, green: 0.78, blue: 0.51).opacity(0.5), Color(red: 1, green: 0.67, blue: 0.43).opacity(0)],
                           center: UnitPoint(x: 246.0 / 377, y: 322.0 / 503), startRadius: 0, endRadius: 150 * k)
            Circle().fill(Color(red: 1, green: 0.965, blue: 0.875))
                .frame(width: 38 * k, height: 38 * k)
                .position(x: 246 * k, y: 322 * h / 503)
            Group {
                Ellipse().fill(Color(red: 0.96, green: 0.72, blue: 0.6)).frame(width: 184 * k, height: 14 * k).position(x: 86 * k, y: 150 * h / 503)
                Ellipse().fill(Color(red: 0.85, green: 0.6, blue: 0.65)).frame(width: 224 * k, height: 12 * k).position(x: 272 * k, y: 112 * h / 503)
                Ellipse().fill(Color(red: 1, green: 0.82, blue: 0.65)).frame(width: 260 * k, height: 12 * k).position(x: 160 * k, y: 214 * h / 503)
                Ellipse().fill(Color(red: 1, green: 0.88, blue: 0.72)).frame(width: 140 * k, height: 10 * k).position(x: 320 * k, y: 250 * h / 503)
            }
            .blur(radius: 3.5 * k).opacity(0.6)
            SVG(d: "M0 338C40 312 78 330 118 316C160 300 196 326 236 312C280 297 322 320 377 304V503H0Z").fill(Color(red: 0.78, green: 0.57, blue: 0.62))
            SVG(d: "M0 366C52 338 92 358 142 344C200 328 242 362 292 344C330 331 356 346 377 340V503H0Z").fill(Color(red: 0.59, green: 0.39, blue: 0.54))
            SVG(d: "M0 402C60 370 112 396 172 376C222 360 272 400 332 376C352 368 366 374 377 370V503H0Z").fill(Color(red: 0.37, green: 0.25, blue: 0.45))
        }
    }

    private var sunsetFront: some View {
        ZStack {
            SVG(d: "M0 440C70 412 122 434 192 420C252 408 302 442 377 414V503H0Z").fill(Color(red: 0.21, green: 0.16, blue: 0.31))
            SVG(d: "M0 474C80 456 142 472 212 462C282 452 332 474 377 460V503H0Z").fill(Color(red: 0.08, green: 0.07, blue: 0.165))
            Pines().fill(Color(red: 0.08, green: 0.07, blue: 0.165))
        }
    }

    // MARK: flower

    private func flowerBack(_ w: CGFloat, _ h: CGFloat, _ k: CGFloat) -> some View {
        let blobs: [(CGFloat, CGFloat, CGFloat, CGFloat, Color, Double)] = [
            (70, 120, 110, 90, Color(red: 0.18, green: 0.42, blue: 0.33), 1), (300, 90, 120, 80, Color(red: 0.11, green: 0.29, blue: 0.32), 1),
            (330, 300, 100, 120, Color(red: 0.24, green: 0.48, blue: 0.32), 1), (60, 380, 120, 110, Color(red: 0.08, green: 0.22, blue: 0.23), 1),
            (252, 196, 60, 50, Color(red: 0.79, green: 0.54, blue: 0.24), 0.55), (118, 58, 52, 36, Color(red: 0.88, green: 0.65, blue: 0.35), 0.45)
        ]
        let bokeh: [(CGFloat, CGFloat, CGFloat, Double, Color)] = [
            (58, 96, 22, 0.30, Color(red: 1, green: 0.85, blue: 0.54)), (104, 58, 15, 0.36, Color(red: 1, green: 0.91, blue: 0.68)),
            (138, 116, 26, 0.20, Color(red: 1, green: 0.77, blue: 0.42)), (232, 70, 20, 0.30, Color(red: 1, green: 0.89, blue: 0.63)),
            (288, 128, 28, 0.26, Color(red: 1, green: 0.82, blue: 0.48)), (334, 62, 16, 0.34, Color(red: 1, green: 0.94, blue: 0.77)),
            (320, 214, 22, 0.22, Color(red: 1, green: 0.77, blue: 0.42)), (38, 208, 18, 0.20, Color(red: 0.75, green: 0.89, blue: 0.69)),
            (352, 150, 12, 0.30, Color(red: 1, green: 0.91, blue: 0.68)), (262, 258, 15, 0.16, Color(red: 0.75, green: 0.89, blue: 0.69)),
            (84, 170, 11, 0.28, Color(red: 1, green: 0.94, blue: 0.77)), (30, 300, 24, 0.13, Color(red: 0.62, green: 0.82, blue: 0.66)),
            (348, 332, 20, 0.15, Color(red: 0.62, green: 0.82, blue: 0.66))
        ]
        return ZStack {
            LinearGradient(colors: [Color(red: 0.055, green: 0.165, blue: 0.17), Color(red: 0.105, green: 0.275, blue: 0.23), Color(red: 0.043, green: 0.118, blue: 0.133)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            ForEach(0..<blobs.count, id: \.self) { i in
                let b = blobs[i]
                Ellipse().fill(b.4).opacity(b.5)
                    .frame(width: b.2 * 2 * k, height: b.3 * 2 * k)
                    .position(x: b.0 * k, y: b.1 * h / 503)
            }
            .blur(radius: 22 * k)
            ForEach(0..<bokeh.count, id: \.self) { i in
                let b = bokeh[i]
                Circle().fill(b.4.opacity(b.3))
                    .overlay(Circle().strokeBorder(b.4.opacity(b.3 * 1.2), lineWidth: 1))
                    .frame(width: b.2 * 2 * k, height: b.2 * 2 * k)
                    .position(x: b.0 * k, y: b.1 * h / 503)
            }
            ZStack {
                SVG(d: "M302 503C302 440 294 400 290 352").stroke(Color(red: 0.17, green: 0.37, blue: 0.23), lineWidth: 5 * k)
                Ellipse().fill(Color(red: 0.85, green: 0.38, blue: 0.24)).frame(width: 40 * k, height: 50 * k).position(x: 290 * k, y: 334 * h / 503)
            }
            .blur(radius: 4.5 * k).opacity(0.9)
        }
    }

    private func flowerFront(_ k: CGFloat) -> some View {
        let leaf = LinearGradient(colors: [Color(red: 0.255, green: 0.56, blue: 0.3), Color(red: 0.114, green: 0.337, blue: 0.19)], startPoint: .topLeading, endPoint: .bottomTrailing)
        let petalA = LinearGradient(colors: [Color(red: 1, green: 0.6, blue: 0.43), Color(red: 0.886, green: 0.318, blue: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
        let petalB = LinearGradient(colors: [Color(red: 1, green: 0.55, blue: 0.376), Color(red: 0.85, green: 0.28, blue: 0.165)], startPoint: .topTrailing, endPoint: .bottomLeading)
        return ZStack {
            SVG(d: "M150 503C148 430 170 350 176 250").stroke(Color(red: 0.184, green: 0.42, blue: 0.23), style: StrokeStyle(lineWidth: 6.5 * k, lineCap: .round))
            SVG(d: "M151.6 500C150 430 171.4 352 177.4 256").stroke(Color(red: 0.48, green: 0.72, blue: 0.42).opacity(0.7), lineWidth: 1.5 * k)
            SVG(d: "M157 420C118 410 88 382 80 346C122 350 150 374 160 414Z").fill(leaf)
            SVG(d: "M166 362C196 342 228 340 254 320C250 354 216 378 168 370Z").fill(leaf)
            SVG(d: "M176 228C130 226 104 192 114 156C150 148 178 182 176 228Z").fill(Color(red: 0.77, green: 0.25, blue: 0.165))
            SVG(d: "M176 228C222 226 248 192 238 156C202 148 174 182 176 228Z").fill(Color(red: 0.83, green: 0.3, blue: 0.185))
            SVG(d: "M176 224C152 192 154 150 176 128C198 150 200 192 176 224Z").fill(Color(red: 0.918, green: 0.396, blue: 0.25))
            SVG(d: "M176 236C138 254 106 238 98 206C126 184 166 198 176 236Z").fill(petalA)
            SVG(d: "M176 236C214 254 246 238 254 206C226 184 186 198 176 236Z").fill(petalB)
            Circle().fill(Color(red: 0.17, green: 0.094, blue: 0.063)).frame(width: 20 * k, height: 20 * k).modifier(DesignPosition(x: 176, y: 217))
            Circle().stroke(Color(red: 0.957, green: 0.76, blue: 0.31), style: StrokeStyle(lineWidth: 3.2 * k, lineCap: .round, dash: [1.6 * k, 4.2 * k]))
                .frame(width: 28 * k, height: 28 * k).modifier(DesignPosition(x: 176, y: 217))
            SVG(d: "M-30 524C10 430 70 400 132 470C92 500 40 522 -30 524Z").fill(Color(red: 0.055, green: 0.173, blue: 0.145)).blur(radius: 11 * k)
        }
    }
}

/// Places a view at a point given in the 377 × 503 design space.
private struct DesignPosition: ViewModifier {
    let x: CGFloat, y: CGFloat
    func body(content: Content) -> some View {
        GeometryReader { g in
            content.position(x: x * g.size.width / 377, y: y * g.size.height / 503)
        }
    }
}
