// [INPUT]: Desktop version, local preview asset and the public App Store URL.
// [OUTPUT]: Shared row typography in settings, hover-only dismissal, Kubai Line controls and anchored AirDrop chooser, reversible copy-to-check motion and on-demand QR page.
// [POS]: The dashboard popover keeps its heading. The inline panel uses the selected settings section as its title.
import AppKit
import CoreImage

/// A single quiet sidebar link. The popover is created on demand.
final class MobileDownloadRow: TopView {
    private static let dismissalKey = "dashboard.mobileDownloadDismissedVersion"
    static let url = URL(string: "https://apps.apple.com/app/id6838636706")!
    private var hovering = false {
        didSet {
            dismiss.isHidden = !hovering
            needsDisplay = true
        }
    }
    let phone = NSImageView()
    private let title = L("mobile.devices")
    private lazy var fullTitleWidth = caption.intrinsicContentSize.width
    private(set) lazy var caption = UI.label(title, 12, .regular, .secondaryLabelColor)
    let download = ActionButton("", action: {})
    let dismiss = ActionButton("", action: {})

    init?(defaults: UserDefaults, version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) {
        guard let version, !version.isEmpty, defaults.string(forKey: Self.dismissalKey) != version else { return nil }
        super.init(frame: .zero)
        for button in [download, dismiss] {
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            button.font = .systemFont(ofSize: 12)
            addSubview(button)
        }
        // Keep the full padded area clickable, including the space between icon and label.
        phone.image = UI.line(.smartphone, size: 16)
        phone.contentTintColor = .secondaryLabelColor
        phone.imageScaling = .scaleProportionallyUpOrDown
        phone.setAccessibilityElement(false)
        caption.setAccessibilityElement(false)
        addSubview(phone, positioned: .below, relativeTo: download)
        addSubview(caption, positioned: .below, relativeTo: download)
        download.separateIcon = phone
        download.hoverBackground = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
                                       owner: self))
        download.toolTip = L("mobile.get")
        download.setAccessibilityLabel(L("mobile.get"))
        download.invoke = { [weak self] in
            guard let self else { return }
            let panel = MobileDownloadPanel()
            self.download.present(panel, size: panel.frame.size, edge: .maxX).delegate = panel
        }
        dismiss.isHidden = true
        dismiss.image = UI.line(.close, size: 15)
        dismiss.imagePosition = .imageOnly
        dismiss.setAccessibilityLabel(L("mobile.dismiss"))
        dismiss.toolTip = L("mobile.dismiss")
        dismiss.invoke = { [weak self] in
            defaults.set(version, forKey: Self.dismissalKey)
            self?.download.popup?.performClose(nil)
            self?.isHidden = true
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func layout() {
        super.layout()
        download.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - 24), height: bounds.height)
        dismiss.frame = NSRect(x: bounds.width - 24, y: bounds.midY - 12, width: 24, height: 24)
        phone.frame = NSRect(x: 10, y: bounds.midY - 8, width: 11, height: 16)
        // NSTextField draws its text 2 pt inside the frame on both sides.
        let x = phone.frame.maxX + 8 - 2
        let available = max(0, download.frame.maxX - x)
        let text = available < fullTitleWidth + 2 ? L("mobile.compact") : title
        if caption.stringValue != text { caption.stringValue = text }
        let height = ceil(caption.intrinsicContentSize.height)
        caption.frame = NSRect(x: x, y: floor(bounds.midY - height / 2), width: available, height: height)
    }
}

private final class MobileAction: ActionButton {
    let primary: Bool

    init(_ glyph: DesktopLineGlyph, label: String, primary: Bool = false) {
        self.primary = primary
        super.init(primary ? label : "", action: {})
        isBordered = false
        hoverBackground = false
        imageHugsTitle = true
        imagePosition = primary ? .imageLeading : .imageOnly
        contentTintColor = primary ? .white : .labelColor
        let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        font = titleFont
        if primary {
            attributedTitle = NSAttributedString(string: label, attributes: [.font: titleFont, .foregroundColor: NSColor.white])
        }
        toolTip = label
        setAccessibilityLabel(label)
        image = UI.line(glyph, size: 19)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        drawActionBackground(primary: primary)
        super.draw(dirtyRect)
    }
}

final class MobileDownloadPanel: TopView, NSPopoverDelegate, NSSharingServiceDelegate {
    private var sharingService: NSSharingService?
    private let home = TopView(frame: NSRect(x: 180, y: 23, width: 236, height: 290))
    private let scanPage = TopView(frame: NSRect(x: 180, y: 23, width: 236, height: 290))
    let air: ActionButton = MobileAction(.airDrop, label: L("mobile.share"), primary: true)
    private let copyButton = CopyAction(label: L("mobile.copy"), size: 19, circular: true)
    private let message = UI.label("", 11, .regular, .secondaryLabelColor, wrap: true)
    private var reset: Task<Void, Never>?
    private var escapeMonitor: Any?
    private(set) var qr: NSImageView?
    var showingCode: Bool { !scanPage.isHidden }

    init(pasteboard: NSPasteboard = .general, inline: Bool = false, share: ((URL) -> Bool)? = nil) {
        super.init(frame: NSRect(x: 0, y: 0, width: 424, height: 336))
        addPhone()
        addSubview(home)
        addSubview(scanPage)
        scanPage.isHidden = true

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.frame = NSRect(x: 83, y: inline ? 38 : 27, width: 70, height: 70)
        home.addSubview(icon)
        if !inline {
            let title = UI.label(L("mobile.title"), 15, .semibold)
            title.alignment = .center
            title.frame = NSRect(x: 0, y: 110, width: 236, height: 22)
            home.addSubview(title)
        }
        let detail = UI.label(L("mobile.description"), 12, .regular, .secondaryLabelColor, wrap: true)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 2
        if inline { paragraph.lineBreakStrategy = .pushOut }
        detail.attributedStringValue = NSAttributedString(string: detail.stringValue, attributes: [
            .font: inline ? WorkspaceType.row : NSFont.systemFont(ofSize: 12),
            .foregroundColor: inline ? WorkspaceStyle.text : detail.textColor ?? .secondaryLabelColor,
            .paragraphStyle: paragraph])
        let textWidth: CGFloat = inline ? home.bounds.width : 184
        detail.preferredMaxLayoutWidth = textWidth
        let height: CGFloat = inline ? ceil(detail.intrinsicContentSize.height) : 68
        detail.frame = NSRect(x: (home.bounds.width - textWidth) / 2, y: inline ? 160 - height / 2 : 140,
                              width: textWidth, height: height)
        home.addSubview(detail)

        air.invoke = { [weak self] in
            guard let self else { return }
            let url = MobileDownloadRow.url
            if !(share?(url) ?? self.shareViaAirDrop(url)) { self.feedback(L("mobile.unavailable")) }
        }
        let scan = MobileAction(.qrCode, label: L("mobile.scan"))
        scan.invoke = { [weak self] in self?.setCodeVisible(true) }
        copyButton.invoke = { [weak self] in
            pasteboard.clearContents()
            let ok = pasteboard.setString(MobileDownloadRow.url.absoluteString, forType: .string)
            self?.feedback(L(ok ? "mobile.copied" : "mobile.copyFailed"), copied: ok)
        }
        air.frame = NSRect(x: 21, y: 216, width: 106, height: 36)
        scan.frame = NSRect(x: 135, y: 216, width: 36, height: 36)
        copyButton.frame = NSRect(x: 179, y: 216, width: 36, height: 36)
        message.frame = NSRect(x: 2, y: 258, width: 232, height: 32)
        message.alignment = .center
        for view in [air, scan, copyButton, message] as [NSView] { home.addSubview(view) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func shareViaAirDrop(_ url: URL) -> Bool {
        guard window?.isVisible == true, let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: [url]) else { return false }
        sharingService = service
        service.delegate = self
        service.perform(withItems: [url])
        return true
    }

    func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        air.window
    }

    func anchoringView(for sharingService: NSSharingService, showRelativeTo rect: UnsafeMutablePointer<NSRect>,
                       preferredEdge: UnsafeMutablePointer<NSRectEdge>) -> NSView? {
        rect.pointee = air.bounds
        preferredEdge.pointee = .maxX
        return air
    }

    private func addPhone() {
        guard let image = NSImage(named: "MobilePreview") else { return }
        let phone = NSImageView(image: image)
        phone.frame = NSRect(x: 24, y: 23, width: 133, height: 290)
        phone.imageScaling = .scaleAxesIndependently
        phone.setAccessibilityLabel(L("mobile.preview"))
        let rim = TopView(frame: phone.frame.insetBy(dx: -5, dy: -5))
        rim.wantsLayer = true
        rim.layer?.backgroundColor = NSColor.black.cgColor
        rim.layer?.cornerRadius = 24
        rim.layer?.borderWidth = 1.5
        rim.layer?.borderColor = NSColor.lightGray.cgColor
        addSubview(rim)
        phone.wantsLayer = true
        phone.layer?.cornerRadius = 19
        phone.layer?.masksToBounds = true
        addSubview(phone)
        let island = NSView(frame: NSRect(x: 73, y: 27, width: 35, height: 9))
        island.wantsLayer = true
        island.layer?.cornerRadius = 4.5
        island.layer?.backgroundColor = NSColor.black.cgColor
        addSubview(island)
    }

    private func feedback(_ text: String, copied: Bool = false) {
        reset?.cancel()
        copyButton.setCopied(copied)
        message.stringValue = text
        reset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.message.stringValue = ""
            self?.copyButton.setCopied(false)
        }
    }

    func setCodeVisible(_ visible: Bool) {
        if visible && scanPage.subviews.isEmpty { buildScanPage() }
        home.isHidden = visible
        scanPage.isHidden = !visible
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
        if visible {
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.keyCode == 53, event.window === self.window else { return event }
                self.setCodeVisible(false)
                return nil
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopFeedback() }
        super.viewWillMove(toWindow: newWindow)
    }

    func popoverDidClose(_ notification: Notification) { stopFeedback() }

    private func stopFeedback() {
        reset?.cancel()
        reset = nil
        copyButton.setCopied(false, animated: false)
        message.stringValue = ""
        setCodeVisible(false)
    }

    private func buildScanPage() {
        let back = MobileAction(.chevronLeft, label: L("mobile.back"))
        back.frame = NSRect(x: 12, y: 23, width: 30, height: 30)
        back.invoke = { [weak self] in self?.setCodeVisible(false) }
        scanPage.addSubview(back)
        let label = UI.label(L("mobile.scan"), 15, .semibold)
        label.alignment = .center
        label.frame = NSRect(x: 43, y: 28, width: 150, height: 22)
        scanPage.addSubview(label)
        let link = ActionButton(L("mobile.open")) { NSWorkspace.shared.open(MobileDownloadRow.url) }
        link.isBordered = false
        link.contentTintColor = .linkColor
        link.font = .systemFont(ofSize: 12)
        link.image = UI.line(.arrowUpRight, size: 14)
        link.imageHugsTitle = true
        link.imagePosition = .imageTrailing
        link.frame = NSRect(x: 18, y: 249, width: 200, height: 26)
        scanPage.addSubview(link)
        let filter = CIFilter(name: "CIQRCodeGenerator")
        filter?.setValue(Data(MobileDownloadRow.url.absoluteString.utf8), forKey: "inputMessage")
        guard let code = filter?.outputImage else { return }
        let quietZone = code.extent.insetBy(dx: -4, dy: -4)
        let padded = code.composited(over: CIImage(color: .white).cropped(to: quietZone))
        let rep = NSCIImageRep(ciImage: padded.transformed(by: .init(scaleX: 4, y: 4)))
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        let view = NSImageView(image: image)
        view.frame = NSRect(x: 40, y: 75, width: 156, height: 156)
        view.wantsLayer = true
        view.layer?.cornerRadius = 15
        view.layer?.masksToBounds = true
        view.setAccessibilityLabel(L("mobile.get"))
        scanPage.addSubview(view)
        qr = view
    }
}
