import CoreText
import Foundation
import SwiftUI
import UIKit

extension Binding where Value == Int {
    func doubleBinding() -> Binding<Double> {
        Binding<Double>(
            get: { Double(self.wrappedValue) },
            set: { self.wrappedValue = Int($0) }
        )
    }
}

/// Optional "Off-world" appearance on the watch, mirrored from the phone's display state.
/// Appearance only: surfaces, cards, type, icon and button colours. Glucose and loop-status colours keep
/// their stock values, and no button changes what it does. Everything is static: no animation, no timer.
enum WatchOffworldTheme {
    static let defaultsKey = "bryan.theme.offworld"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    static let background = Color(red: 0x06 / 255, green: 0x08 / 255, blue: 0x0C / 255)
    static let backgroundLift = Color(red: 0x0A / 255, green: 0x0F / 255, blue: 0x15 / 255)
    static let brass = Color(red: 0x6B / 255, green: 0x53 / 255, blue: 0x26 / 255)
    static let cyan = Color(red: 0x2E / 255, green: 0xF2 / 255, blue: 0xFF / 255)
    static let gold = Color(red: 0xD9 / 255, green: 0xB4 / 255, blue: 0x5A / 255)
    static let silver = Color(red: 0xD6 / 255, green: 0xDC / 255, blue: 0xE2 / 255)
    // The rest of the phone's palette that the watch uses (same values as `OffworldTheme.Swatch`).
    /// Card fill ("panelRaised" on the phone).
    static let panel = Color(red: 0x14 / 255, green: 0x1C / 255, blue: 0x24 / 255)
    /// The thin lighter edge of a card.
    static let panelBorder = Color(red: 0x2C / 255, green: 0x3A / 255, blue: 0x4A / 255)
    /// Warm white for body text.
    static let ink = Color(red: 0xF4 / 255, green: 0xE7 / 255, blue: 0xC6 / 255)
    /// Tan for labels.
    static let muted = Color(red: 0xA8 / 255, green: 0x94 / 255, blue: 0x6A / 255)
    /// The bright gold of the phone's "+" button and switches.
    static let carbGold = Color(red: 0xFF / 255, green: 0xC2 / 255, blue: 0x3A / 255)
    static let violet = Color(red: 0xB5 / 255, green: 0x6B / 255, blue: 0xFF / 255)
    static let pink = Color(red: 0xFF / 255, green: 0x3D / 255, blue: 0x7F / 255)
    static let mint = Color(red: 0x7D / 255, green: 0xFF / 255, blue: 0xB2 / 255)
    static let amber = Color(red: 0xFF / 255, green: 0xB0 / 255, blue: 0x00 / 255)
    static let chrome = Color(red: 0xD9 / 255, green: 0xE2 / 255, blue: 0xEA / 255)
    static let magenta = Color(red: 0xFF / 255, green: 0x3D / 255, blue: 0xF0 / 255)
    static let sunset = Color(red: 0xFF / 255, green: 0x7A / 255, blue: 0x3A / 255)

    /// Line colour of one oref forecast curve, as on the phone ("iob", "cob", "uam", "zt").
    static func forecastLineColor(type: String) -> Color {
        switch type {
        case "iob": return violet
        case "cob": return carbGold
        case "uam": return chrome
        case "zt": return pink
        default: return muted
        }
    }

    static let copper = Color(red: 0xC8 / 255, green: 0x79 / 255, blue: 0x3A / 255)
    static let carbEdge = Color(red: 0xFF / 255, green: 0x9E / 255, blue: 0x2A / 255)
    private static let paleGold = Color(red: 1, green: 0.9, blue: 0.6)

    /// The gold "+" disc, as on the phone: pale gold at the top, through gold, to copper.
    static let plusFill = LinearGradient(colors: [paleGold, carbGold, copper], startPoint: .top, endPoint: .bottom)
    /// Its rim: chrome, gold, chrome.
    static let plusRim = LinearGradient(
        colors: [chrome, gold, chrome.opacity(0.7)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// Line-art glyphs on the dark buttons: pale gold at the top to gold at the bottom.
    static let etchedGold = LinearGradient(colors: [paleGold, carbGold, gold], startPoint: .top, endPoint: .bottom)
    /// The rim of a dark round button: chrome highlight, gold, brass.
    static let metalRim = LinearGradient(
        colors: [chrome.opacity(0.8), gold, brass],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// Brass to copper and back, for HUD frames (the phone's panel frame).
    static let frameStroke = LinearGradient(
        colors: [gold, copper, brass, copper, gold],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// The wide heading face (Orbitron), or expanded system type when the font did not load.
    static func heading(_ size: CGFloat, relativeTo style: Font.TextStyle = .caption2) -> Font {
        WatchOffworldFont.isAvailable
            ? Font.custom("Orbitron", size: size, relativeTo: style).weight(.bold)
            : Font.system(size: size, weight: .bold).width(.expanded)
    }

    /// Static brass bezel with silver highlights for the ring around the glucose number.
    static let bezelGradient = AngularGradient(
        colors: [gold, silver, gold, brass, gold, silver, brass, gold],
        center: .center,
        startAngle: .degrees(270),
        endAngle: .degrees(-90)
    )
}

/// Orbitron (SIL Open Font License 1.1) for the watch's main glucose number, theme on only.
enum WatchOffworldFont {
    static let isAvailable: Bool = {
        if let url = Bundle.main.url(forResource: "Orbitron-Variable", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return !UIFont.fontNames(forFamilyName: "Orbitron").isEmpty
    }()
}

extension View {
    /// Orbitron Black at the given text style, only when the theme is on and the font loaded.
    @ViewBuilder func watchOffworldDisplayFont(_ style: Font.TextStyle, active: Bool) -> some View {
        if active, WatchOffworldFont.isAvailable {
            font(Font.custom("Orbitron", size: style == .title ? 30 : 24, relativeTo: style).weight(.black))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        } else {
            self
        }
    }
}

extension Color {
    private static let stockBgDarkBlue = Color("Background_DarkBlue")
    private static let stockBgDarkerDarkBlue = Color("Background_DarkerDarkBlue")
    static var bgDarkBlue: Color { WatchOffworldTheme.isEnabled ? WatchOffworldTheme.backgroundLift : stockBgDarkBlue }
    static var bgDarkerDarkBlue: Color { WatchOffworldTheme.isEnabled ? WatchOffworldTheme.background : stockBgDarkerDarkBlue }
}

extension View {
    /// Static halo behind text, only when the Off-world theme is on. Never animated.
    @ViewBuilder func watchOffworldGlow(_ color: Color, active: Bool) -> some View {
        if active {
            shadow(color: color.opacity(0.6), radius: 5)
        } else {
            self
        }
    }

    /// Fixed-width figures, only when the Off-world theme is on.
    @ViewBuilder func watchOffworldDigits(active: Bool) -> some View {
        if active {
            monospacedDigit()
        } else {
            self
        }
    }
}

extension View {
    /// A rounded navy card with the thin lighter edge, theme on only. Static.
    @ViewBuilder func watchOffworldCard(
        active: Bool,
        cornerRadius: CGFloat = 10,
        horizontal: CGFloat = 8,
        vertical: CGFloat = 6
    ) -> some View {
        if active {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            padding(.horizontal, horizontal)
                .padding(.vertical, vertical)
                .background(shape.fill(WatchOffworldTheme.panel))
                .overlay(shape.strokeBorder(WatchOffworldTheme.panelBorder, lineWidth: 1))
        } else {
            self
        }
    }
}

// MARK: - Off-world motion (theme on only)

//
// Every moving decoration below is drawn inside `WatchOffworldMotionGate`. When the gate is closed the
// decoration is not in the view tree at all, so nothing ticks: no TimelineView, no timer, no animation.
// The gate is open only while the theme is on, the scene is active, the display is not in its dimmed
// always-on state, Reduce Motion is off, and the caller says the decoration is on screen.

enum WatchOffworldMotion {
    /// Frames per second of every repeating decoration.
    static let framesPerSecond: Double = 12
    static let rainDropCount = 22
    /// Length of the glitch reveal, and its frame rate while it runs.
    static let glitchDuration: TimeInterval = 0.5
    static let glitchFramesPerSecond: Double = 20

    /// Pure, so the rule is in one place.
    static func isActive(
        themeOn: Bool,
        sceneActive: Bool,
        luminanceReduced: Bool,
        reduceMotion: Bool,
        onScreen: Bool
    ) -> Bool {
        themeOn && sceneActive && !luminanceReduced && !reduceMotion && onScreen
    }

    /// 0...1, deterministic.
    static func unit(_ seed: Double) -> Double {
        let value = sin(seed * 12.9898 + 78.233) * 43758.5453
        return value - value.rounded(.down)
    }

    /// Head of one rain streak in unit space at a time. Same formula as the phone's `OffworldRainPolicy`.
    static func dropPosition(index: Int, time: TimeInterval) -> CGPoint {
        let i = Double(index)
        let speed = 0.16 + 0.14 * unit(i + 0.31)
        let phase = unit(i + 0.77)
        let fall = (time * speed + phase).truncatingRemainder(dividingBy: 1.0)
        let x = (unit(i + 0.13) * 1.3 - 0.15) - fall * 0.18
        return CGPoint(x: x, y: fall * 1.15 - 0.1)
    }

    /// 0...1 while a sweep is crossing, nil while it rests.
    static func sweepProgress(at time: TimeInterval, period: TimeInterval, travel: TimeInterval) -> Double? {
        let phase = time.truncatingRemainder(dividingBy: period)
        return phase < travel ? phase / travel : nil
    }
}

struct WatchOffworldMotionGate<Content: View>: View {
    /// The caller's part of the rule: theme on, this page showing, no sheet over it.
    let onScreen: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if WatchOffworldMotion.isActive(
            themeOn: WatchOffworldTheme.isEnabled,
            sceneActive: scenePhase == .active,
            luminanceReduced: isLuminanceReduced,
            reduceMotion: reduceMotion,
            onScreen: onScreen
        ) {
            content()
        }
    }
}

/// Faint diagonal rain behind every page: one Canvas, 22 streaks, 12 frames a second.
struct WatchOffworldRain: View {
    let onScreen: Bool

    var body: some View {
        WatchOffworldMotionGate(onScreen: onScreen) {
            TimelineView(.animation(minimumInterval: 1.0 / WatchOffworldMotion.framesPerSecond)) { timeline in
                Canvas(rendersAsynchronously: true) { context, size in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    var path = Path()
                    for index in 0 ..< WatchOffworldMotion.rainDropCount {
                        let head = WatchOffworldMotion.dropPosition(index: index, time: time)
                        let x = head.x * size.width
                        let y = head.y * size.height
                        path.move(to: CGPoint(x: x, y: y))
                        path.addLine(to: CGPoint(x: x + 4, y: y - 22))
                    }
                    context.stroke(path, with: .color(WatchOffworldTheme.cyan.opacity(0.3)), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A short cyan light crossing a card's top edge (once every 5 s, 1.4 s to cross), or, with `vertical`,
/// a soft bar crossing the whole card (once every 7 s, 3.5 s to cross). One Canvas at 12 frames a second.
struct WatchOffworldSweep: View {
    let onScreen: Bool
    var vertical = false

    var body: some View {
        WatchOffworldMotionGate(onScreen: onScreen) {
            TimelineView(.animation(minimumInterval: 1.0 / WatchOffworldMotion.framesPerSecond)) { timeline in
                Canvas { context, size in
                    guard let progress = WatchOffworldMotion.sweepProgress(
                        at: timeline.date.timeIntervalSinceReferenceDate,
                        period: vertical ? 7 : 5,
                        travel: vertical ? 3.5 : 1.4
                    ) else { return }
                    let length: CGFloat = vertical ? 36 : 46
                    let x = CGFloat(progress) * (size.width + length) - length
                    let rect = CGRect(x: x, y: 0, width: length, height: vertical ? size.height : 2)
                    context.fill(
                        Path(rect),
                        with: .linearGradient(
                            Gradient(colors: [.clear, WatchOffworldTheme.cyan.opacity(vertical ? 0.16 : 0.9), .clear]),
                            startPoint: CGPoint(x: rect.minX, y: 0),
                            endPoint: CGPoint(x: rect.maxX, y: 0)
                        )
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The newest reading on the chart: a dot with a ring that grows and fades every 2.4 s (12 frames a second).
/// With the gate closed only the still dot is drawn.
struct WatchOffworldBeat: View {
    let color: Color
    let onScreen: Bool

    var body: some View {
        ZStack {
            WatchOffworldMotionGate(onScreen: onScreen) {
                TimelineView(.animation(minimumInterval: 1.0 / WatchOffworldMotion.framesPerSecond)) { timeline in
                    let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
                    Circle()
                        .fill(color.opacity(0.45 * (1 - phase)))
                        .frame(width: 6 + 14 * phase, height: 6 + 14 * phase)
                }
            }
            Circle().fill(WatchOffworldTheme.background).frame(width: 9, height: 9)
            Circle().fill(color).frame(width: 6, height: 6)
                .shadow(color: color.opacity(0.8), radius: 3)
        }
        .frame(width: 22, height: 22)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The halo behind the glucose number: still when the gate is closed, slowly breathing (3.2 s, 12 frames a
/// second) when it is open.
private struct WatchOffworldBreathingGlow: ViewModifier {
    let color: Color
    let active: Bool
    let onScreen: Bool

    func body(content: Content) -> some View {
        if active {
            content
                .shadow(color: color.opacity(0.6), radius: 5)
                .background {
                    WatchOffworldMotionGate(onScreen: onScreen) {
                        TimelineView(.animation(minimumInterval: 1.0 / WatchOffworldMotion.framesPerSecond)) { timeline in
                            let wave = 0.5 - 0.5 * cos(timeline.date.timeIntervalSinceReferenceDate / 3.2 * 2 * .pi)
                            Ellipse()
                                .fill(color.opacity(0.10 + 0.28 * wave))
                                .blur(radius: 9)
                                .padding(-6)
                        }
                    }
                }
        } else {
            content
        }
    }
}

/// The "glitch" reveal: for half a second after `trigger` changes (or the view first appears), the content is
/// drawn with red and cyan ghosts pulled apart, two slices pushed sideways and a flicker, then it settles.
/// 20 frames a second for that half second only; one `Task.sleep` ends it, nothing repeats. Skipped when the
/// gate rule says no motion (scene not active, dimmed display, Reduce Motion, page not showing).
private struct WatchOffworldGlitch: ViewModifier {
    let trigger: Int
    let onScreen: Bool

    @State private var startedAt: Date?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var allowed: Bool {
        WatchOffworldMotion.isActive(
            themeOn: WatchOffworldTheme.isEnabled,
            sceneActive: scenePhase == .active,
            luminanceReduced: isLuminanceReduced,
            reduceMotion: reduceMotion,
            onScreen: onScreen
        )
    }

    private static var duration: TimeInterval {
        #if DEBUG && targetEnvironment(simulator)
            // Screenshot aid: `-BaysylGlitchHold 1` stretches the reveal so its frames can be photographed.
            if ProcessInfo.processInfo.arguments.contains("-BaysylGlitchHold") { return 8 }
        #endif
        return WatchOffworldMotion.glitchDuration
    }

    private func start() {
        guard allowed else { return }
        let begun = Date()
        startedAt = begun
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.duration * 1_000_000_000))
            if startedAt == begun { startedAt = nil }
        }
    }

    func body(content: Content) -> some View {
        Group {
            if let startedAt, allowed {
                TimelineView(.animation(minimumInterval: 1.0 / WatchOffworldMotion.glitchFramesPerSecond)) { timeline in
                    let elapsed = timeline.date.timeIntervalSince(startedAt)
                    let frame = floor(elapsed * WatchOffworldMotion.glitchFramesPerSecond)
                    // strongest at the start, gone at the end
                    let strength = max(0, 1 - elapsed / Self.duration)
                    let split = CGFloat(1 + 4 * strength * WatchOffworldMotion.unit(frame + 0.2))
                    let upper = CGFloat((WatchOffworldMotion.unit(frame + 0.5) - 0.5) * 12 * strength)
                    let lower = CGFloat((WatchOffworldMotion.unit(frame + 0.9) - 0.5) * 12 * strength)
                    let cut = 0.3 + 0.4 * WatchOffworldMotion.unit(frame + 0.4)
                    let flicker = WatchOffworldMotion.unit(frame + 0.7) < 0.2 * strength ? 0.35 : 1.0
                    ZStack {
                        // The ghosts take the content's shape, whatever colour it sets for itself.
                        content.hidden().overlay { WatchOffworldTheme.pink.mask { content } }
                            .opacity(0.7).offset(x: -split)
                        content.hidden().overlay { WatchOffworldTheme.cyan.mask { content } }
                            .opacity(0.7).offset(x: split)
                        content
                            .mask(alignment: .top) {
                                GeometryReader { proxy in
                                    Rectangle().frame(height: proxy.size.height * cut)
                                }
                            }
                            .offset(x: upper)
                        content
                            .mask(alignment: .bottom) {
                                GeometryReader { proxy in
                                    Rectangle()
                                        .frame(height: proxy.size.height * (1 - cut))
                                        .frame(maxHeight: .infinity, alignment: .bottom)
                                }
                            }
                            .offset(x: lower)
                    }
                    .opacity(flicker)
                }
            } else {
                content
            }
        }
        .onAppear { start() }
        .onChange(of: trigger) { _, _ in start() }
        .onChange(of: allowed) { _, isAllowed in if !isAllowed { startedAt = nil } }
    }
}

extension View {
    /// The breathing halo of the glucose number (theme on only; still when motion is not allowed).
    func watchOffworldBreathingGlow(_ color: Color, active: Bool, onScreen: Bool) -> some View {
        modifier(WatchOffworldBreathingGlow(color: color, active: active, onScreen: onScreen))
    }

    /// The half-second glitch reveal (theme on only).
    @ViewBuilder func watchOffworldGlitch(trigger: Int, active: Bool, onScreen: Bool) -> some View {
        if active {
            modifier(WatchOffworldGlitch(trigger: trigger, onScreen: onScreen))
        } else {
            self
        }
    }
}

/// The three buttons at the bottom of the main watch view, theme on only: dark discs with a thin brass ring
/// (gold when the adjustment is running), and a gold "+" with a static glow in the middle.
/// Looks only. The same size or larger than the stock buttons; press feedback is a plain dim.
struct WatchOffworldBarButtonStyle: ButtonStyle {
    enum Kind {
        case side(isOn: Bool)
        case plus
    }

    let kind: Kind
    @Environment(\.isEnabled) private var isEnabled: Bool

    static let sideDiameter: CGFloat = 34
    static let plusDiameter: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        Group {
            switch kind {
            case let .side(isOn):
                // Etched gold line art on a dark disc with a metal rim. A running override or temp target
                // lights the rim and the glyph and adds a halo round the disc.
                configuration.label
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(WatchOffworldTheme.etchedGold)
                    .shadow(color: WatchOffworldTheme.carbGold.opacity(isOn ? 0.9 : 0.5), radius: isOn ? 3.5 : 2)
                    .frame(width: Self.sideDiameter, height: Self.sideDiameter)
                    .background(
                        Circle().fill(
                            LinearGradient(
                                colors: [
                                    isOn ? WatchOffworldTheme.panelBorder : WatchOffworldTheme.panel,
                                    WatchOffworldTheme.background
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    )
                    .overlay(Circle().inset(by: 1.5).strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
                    .overlay(
                        Circle().strokeBorder(
                            isOn ? AnyShapeStyle(WatchOffworldTheme.carbGold) : AnyShapeStyle(WatchOffworldTheme.metalRim),
                            lineWidth: isOn ? 1.5 : 1
                        )
                    )
                    .shadow(color: WatchOffworldTheme.carbGold.opacity(isOn ? 0.6 : 0), radius: 5)
            case .plus:
                // The phone's "+" disc: pale gold to gold to copper, a chrome and gold rim, a warm halo.
                configuration.label
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(WatchOffworldTheme.background)
                    .frame(width: Self.plusDiameter, height: Self.plusDiameter)
                    .background(Circle().fill(WatchOffworldTheme.plusFill))
                    .overlay(Circle().strokeBorder(WatchOffworldTheme.plusRim, lineWidth: 1.5))
                    .shadow(color: WatchOffworldTheme.carbEdge.opacity(isEnabled ? 0.6 : 0), radius: 6)
            }
        }
        .contentShape(Circle())
        .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

/// A small rectangle with the top-leading and bottom-trailing corners cut off, like the phone's Home panels.
struct WatchOffworldClippedShape: InsettableShape {
    var cut: CGFloat = 5
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let c = min(cut, min(r.width, r.height) / 2)
        var path = Path()
        path.move(to: CGPoint(x: r.minX + c, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        path.addLine(to: CGPoint(x: r.maxX - c, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> WatchOffworldClippedShape {
        WatchOffworldClippedShape(cut: cut, inset: inset + amount)
    }
}

extension View {
    /// The phone theme's icon glow, scaled for the watch: two static halos in the icon's own colour.
    @ViewBuilder func watchOffworldIconGlow(_ color: Color, active: Bool) -> some View {
        if active {
            shadow(color: color.opacity(0.7), radius: 3)
                .shadow(color: color.opacity(0.35), radius: 7)
        } else {
            self
        }
    }

    /// A small HUD frame behind a header readout: cut corners and a brass and copper edge. Drawn behind the
    /// content, so it takes no space and changes no layout.
    @ViewBuilder func watchOffworldHUDFrame(active: Bool) -> some View {
        if active {
            background {
                WatchOffworldClippedShape()
                    .fill(WatchOffworldTheme.panel.opacity(0.55))
                    .overlay(WatchOffworldClippedShape().strokeBorder(WatchOffworldTheme.frameStroke, lineWidth: 1))
                    .padding(.horizontal, -5)
                    .padding(.vertical, -2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        } else {
            self
        }
    }
}

extension String {
    func toColor() -> Color {
        var hexString = trimmingCharacters(in: .whitespacesAndNewlines)
        hexString = hexString.replacingOccurrences(of: "#", with: "")

        var rgb: UInt64 = 0
        Scanner(string: hexString).scanHexInt64(&rgb)

        let red = Double((rgb & 0xFF0000) >> 16) / 255.0
        let green = Double((rgb & 0x00FF00) >> 8) / 255.0
        let blue = Double(rgb & 0x0000FF) / 255.0

        return Color(red: red, green: green, blue: blue)
    }
}
