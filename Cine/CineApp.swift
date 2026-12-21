import SwiftUI
import UIKit

@main
struct CineApp: App {
    var body: some Scene {
        WindowGroup {
            Root()
        }
    }
}

/// Colours and type used everywhere. The chrome stays neutral so it never tints
/// how you judge colour in the frame. Amber marks the value on the dial; red only
/// ever means recording.
enum Theme {
    static let deck = Color(red: 0.024, green: 0.024, blue: 0.027)
    static let page = Color(red: 0.043, green: 0.043, blue: 0.051)
    static let text = Color(red: 0.925, green: 0.918, blue: 0.894)
    static let amber = Color(red: 1.0, green: 0.71, blue: 0.28)
    static let rec = Color(red: 1.0, green: 0.231, blue: 0.188)
    static let card = Color.white.opacity(0.055)

    static func num(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight)
    }
}

private enum Shared {
    static let camera = Camera()
    static let monitor = Monitor()
}

enum Route: Hashable {
    case settings, recording, monitoring, audio, controls, media, about, presets, clips, hardware
}

/// Owns the camera and the saved choices, and the page stack. Settings are
/// full pages pushed over the camera, which keeps running underneath.
struct Root: View {
    @StateObject private var rig = Rig()
    // One camera and one monitor for the life of the app. (As @State initial
    // values they would be built again every time SwiftUI recreates Root.)
    private let camera = Shared.camera
    private let monitor = Shared.monitor
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            CameraScreen(rig: rig, live: camera.live, camera: camera, monitor: monitor, path: $path)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    SettingsPage(route: route, rig: rig, live: camera.live, monitor: monitor, path: $path)
                        .toolbar(.hidden, for: .navigationBar)
                }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.amber)
        .statusBarHidden()
        .onAppear {
            camera.sink = monitor
            camera.start(setup: rig.setup, shot: rig.shot)
        }
        .onChange(of: rig.setup) { _, s in camera.apply(setup: s) }
        .onChange(of: rig.shot) { _, s in camera.apply(shot: s) }
        // On iPhones without Apple Log or ProRes, Settings falls back to what
        // this iPhone can record, so it never shows a choice that isn't used.
        .onReceive(camera.live.$colors) { colors in
            if !colors.contains(rig.setup.color) { rig.setup.color = .sdr }
        }
        .onReceive(camera.live.$codecs) { codecs in
            if !codecs.contains(rig.setup.codec) { rig.setup.codec = codecs.contains(.hevc) ? .hevc : .h264 }
        }
    }
}

/// Keeps the swipe-from-the-edge back gesture with the navigation bar hidden.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}

enum Haptics {
    static var on = true
    private static let tick = UISelectionFeedbackGenerator()
    private static let thump = UIImpactFeedbackGenerator(style: .medium)
    static func detent() { if on { tick.selectionChanged() } }
    static func press() { if on { thump.impactOccurred() } }
}
