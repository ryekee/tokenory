// [INPUT]: Kubai image identifiers and locally bundled, appearance-aware 20-frame strips.
// [OUTPUT]: One click or notice-row hover plays one motion on the icon, leaving the hit area and title fixed.
// [POS]: ActionButton, preference buttons and overview controls share this playback path.
import AppKit

@MainActor
enum IconMotion {
    private static var nameKey: UInt8 = 0
    private static var originalKey: UInt8 = 0
    private static let count = 20

    static func identify(_ image: NSImage, as name: String) {
        objc_setAssociatedObject(image, &nameKey, name, .OBJC_ASSOCIATION_COPY_NONATOMIC)
    }

    private static func name(_ image: NSImage) -> String? {
        objc_getAssociatedObject(image, &nameKey) as? String
    }

    static func play(_ button: NSButton, separateIcon: NSImageView? = nil) {
        guard button.isEnabled, button.window?.isVisible == true, !button.isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        animate(button, image: \.image)
        if let separateIcon { playChild(separateIcon) }
        for view in button.subviews { playChild(view) }
    }

    static func play(_ icon: NSImageView) {
        guard icon.window?.isVisible == true, !icon.isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        animate(icon, image: \.image)
    }

    private static func playChild(_ view: NSView) {
        if let icon = view as? NSImageView {
            animate(icon, image: \.image)
        } else if let stack = view as? NSStackView {
            for child in stack.arrangedSubviews { playChild(child) }
        }
    }

    private static func animate<View: NSView>(_ view: View, image: ReferenceWritableKeyPath<View, NSImage?>) {
        guard let current = view[keyPath: image] else { return }
        let original = objc_getAssociatedObject(current, &originalKey) as? NSImage ?? current
        guard let id = name(original), let strip = NSImage(named: "Motion-" + id) else { return }
        var bitmap: CGImage?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            bitmap = strip.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        guard let bitmap, bitmap.width == count * bitmap.height else { return }
        let side = bitmap.height
        // A new click supersedes the old run. Never overwrite a later state or a reused row.
        let start = CACurrentMediaTime()
        Task { [weak view] in
            var last = current
            var index = 0
            while let view, view[keyPath: image] === last {
                let elapsed = CACurrentMediaTime() - start
                index = max(index + 1, Int(elapsed / 0.022))
                guard index < count, view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor,
                      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      let tile = bitmap.cropping(to: CGRect(x: index * side, y: 0, width: side, height: side))
                else {
                    view[keyPath: image] = original
                    break
                }
                let frame = NSImage(cgImage: tile, size: original.size)
                frame.isTemplate = original.isTemplate
                objc_setAssociatedObject(frame, &originalKey, original, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                view[keyPath: image] = frame
                last = frame
                try? await Task.sleep(for: .milliseconds(22))
            }
        }
    }
}

/// Start on press so controls that close their own popover also give feedback.
/// Keyboard activation and accessibility actions enter through sendAction instead.
class IconButton: NSButton {
    var playsIconMotion = true
    weak var separateIcon: NSImageView?
    private var trackingPress = false

    override func mouseDown(with event: NSEvent) {
        trackingPress = true
        defer { trackingPress = false }
        if playsIconMotion { IconMotion.play(self, separateIcon: separateIcon) }
        super.mouseDown(with: event)
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        if !trackingPress, playsIconMotion { IconMotion.play(self, separateIcon: separateIcon) }
        return super.sendAction(action, to: target)
    }
}
