import SwiftUI
import UIKit

/// The big tap surface. It deliberately uses raw touches instead of a button or gesture recognizer:
/// - it fires on finger-DOWN, not on release
/// - every finger counts, so two fingers landing together give two splits
/// - nothing waits to see whether a tap is a double tap, a swipe, or a long press
/// - the time reported is the hardware timestamp of the touch itself
final class TapPadUIView: UIView {
    var onTap: ((TimeInterval) -> Void)?
    var acceptsKeyboard = true
    var baseColor: UIColor = .systemGreen {
        didSet { backgroundColor = baseColor }
    }

    private let haptic = UIImpactFeedbackGenerator(style: .rigid)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        backgroundColor = baseColor
        haptic.prepare()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            onTap?(touch.timestamp)
        }
        feedback()
    }

    // A paired Bluetooth keyboard works as a physical button: any key is a tap.
    override var canBecomeFirstResponder: Bool { acceptsKeyboard }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let keys = presses.filter { $0.key != nil }
        guard !keys.isEmpty else {
            super.pressesBegan(presses, with: event)
            return
        }
        for press in keys.sorted(by: { $0.timestamp < $1.timestamp }) {
            onTap?(press.timestamp)
        }
        feedback()
    }

    private func feedback() {
        haptic.impactOccurred()
        haptic.prepare()
        // A see-through pad (video mode) gets a softer flash so the picture isn't blanked out.
        backgroundColor = baseColor == .clear ? UIColor.white.withAlphaComponent(0.45) : .white
        // .allowUserInteraction matters: without it the pad would ignore touches during the flash.
        UIView.animate(withDuration: 0.15, delay: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.backgroundColor = self.baseColor
        }
    }
}

struct TapPad: UIViewRepresentable {
    var color: UIColor
    var acceptsKeyboard = true
    var onTap: (TimeInterval) -> Void

    func makeUIView(context: Context) -> TapPadUIView {
        let view = TapPadUIView()
        view.onTap = onTap
        view.acceptsKeyboard = acceptsKeyboard
        view.baseColor = color
        return view
    }

    func updateUIView(_ view: TapPadUIView, context: Context) {
        view.onTap = onTap
        view.acceptsKeyboard = acceptsKeyboard
        if view.baseColor != color { view.baseColor = color }
    }
}
