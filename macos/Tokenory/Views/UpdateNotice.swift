// [INPUT]: The signed app's bilingual notice and the result of the Sparkle installation.
// [OUTPUT]: A timed, scrollable introduction or persistent recovery with retry and download.
// [POS]: The preview uses a silent speed face. No usage subscriptions or remote content.
import AppKit
import SwiftUI

struct UpdateNotice: Decodable {
    struct Copy: Decodable {
        let title, body: String
    }
    struct Item: Decodable {
        let category, icon: String
        let chinese, english: Copy
        enum CodingKeys: String, CodingKey {
            case category, icon, chinese = "zh-Hans", english = "en"
        }
    }
    let version: String
    let build: Int
    let items: [Item]

    static func load(from bundle: Bundle = .main) -> Self? {
        guard let url = bundle.url(forResource: "UpdateNotice", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let notice = try? JSONDecoder().decode(Self.self, from: data),
              notice.version == bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              String(notice.build) == bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        else { return nil }
        return notice
    }
}

@MainActor
final class UpdateNoticeController {
    static let shared = UpdateNoticeController()
    private(set) var panel: NSPanel?

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        var escape: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { escape?() }
    }

    func present(_ outcome: UpdateOutcome) { show(outcome, automatic: true) }
    func review() { show(.success, automatic: false) }

    func dismiss() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func show(_ outcome: UpdateOutcome, automatic: Bool) {
        dismiss()
        let anchor = NSApp.mainWindow
        guard let screen = anchor?.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let notice = UpdateNotice.load()
        let count = notice?.items.count ?? 0
        let success = outcome == .success
        let timed = success && automatic && !NSWorkspace.shared.isVoiceOverEnabled
        let height: CGFloat = success ? min(600, 220 + 94 * CGFloat(count)) : 218
        let size = CGSize(width: min(418, bounds.width), height: min(height, bounds.height))
        let window = Panel(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        window.escape = { [weak self] in self?.dismiss() }
        window.identifier = .init("update-notice")
        window.title = L(success ? "notice.review" : "notice.incomplete")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.hasShadow = true
        window.level = .floating
        window.hidesOnDeactivate = true
        window.isMovableByWindowBackground = true
        let card = UpdateNoticeCard(notice: notice, outcome: outcome, review: !automatic,
            duration: timed ? Double(max(12, 6 + 3 * count)) : nil,
            close: { [weak self] in self?.dismiss() })
        let host = NSHostingView(rootView: card)
        host.sizingOptions = []
        window.contentView = host
        let area = anchor?.frame ?? bounds
        let x = min(max(bounds.minX, area.midX - size.width / 2), bounds.maxX - size.width)
        let y = min(max(bounds.minY, area.midY - size.height / 2), bounds.maxY - size.height)
        window.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        panel = window
        window.makeKeyAndOrderFront(nil)
    }
}

private struct UpdateNoticeCard: View {
    let notice: UpdateNotice?
    let outcome: UpdateOutcome
    let review: Bool
    let duration: Double?
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid
    @State private var hovering = false
    private var dark: Bool { scheme == .dark }
    private var version: String { UpdateChecker.shared.currentVersion }
    private var heading: String {
        if case .incomplete = outcome { return L("notice.incomplete") }
        return L(review ? "notice.review" : "notice.updated")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let content = VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tokenory  " + version).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary.opacity(0.74))
                    Text(heading).font(.system(size: 18, weight: .semibold))
                }
                Spacer()
                NoticeCloseButton(duration: duration, paused: hovering, close: close)
            }
            switch outcome {
            case .success:
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        NoticeHero()
                        section("new", dark ? .cyan : .blue)
                        section("improved", dark ? Color(red: 0.77, green: 0.69, blue: 1) : .indigo)
                        section("fixed", dark ? .mint : Color(red: 0, green: 0.48, blue: 0.35))
                        if notice == nil {
                            Link(L("notice.review"), destination: URL(string: "https://github.com/ryekee/tokenory/releases/latest")!)
                        }
                    }.padding(.bottom, 6).padding(.trailing, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .padding(.trailing, -12)
            case .incomplete(let target):
                Divider()
                HStack(alignment: .top, spacing: 12) {
                    NoticeIcon(name: "app-window", hovered: false).frame(width: 26, height: 26)
                    Text(LF("notice.failure", version, target)).font(.system(size: 14))
                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack {
                    Link(L("notice.download"), destination: URL(string: "https://github.com/ryekee/tokenory/releases/latest")!)
                    Spacer()
                    Button(L("action.retry")) {
                        close()
                        UpdateChecker.shared.check()
                    }.buttonStyle(.borderedProminent)
                }.controlSize(.large)
            }
        }
        .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 21)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background((dark ? Color(white: 0.065) : .white).opacity(solid ? 1 : (dark ? 0.59 : 0.66)), in: shape)
        .contentShape(shape)
        .onHover { hovering = $0 }
        if #available(macOS 26, *), !solid {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }

    @ViewBuilder private func section(_ category: String, _ tint: Color) -> some View {
        let rows = notice?.items.filter { $0.category == category } ?? []
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    Text(L("notice." + category)).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                    Rectangle().fill(.secondary.opacity(0.17)).frame(height: 1)
                }
                ForEach(rows, id: \.icon) { item in
                    NoticeRow(item: item).padding(.bottom, item.icon == rows.last?.icon ? 0 : 6)
                }
            }
        }
    }
}

private struct NoticeRow: View {
    let item: UpdateNotice.Item
    @State private var hovered = false
    var body: some View {
        let copy = Localization.identifier == "zh-Hans" ? item.chinese : item.english
        HStack(alignment: .top, spacing: 12) {
            NoticeIcon(name: item.icon, hovered: hovered).frame(width: 25, height: 25).padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(copy.title).font(.system(size: 14, weight: .semibold))
                Text(copy.body).foregroundStyle(.primary.opacity(0.79)).font(.system(size: 13)).lineSpacing(2)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
    }
}

struct NoticeIcon: NSViewRepresentable {
    let name: String
    let hovered: Bool
    final class Coordinator { var inside = false }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        let asset = "Duo-" + name
        if let image = NSImage(named: asset)?.copy() as? NSImage {
            IconMotion.identify(image, as: asset)
            view.image = image
        }
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ view: NSImageView, context: Context) {
        if hovered && !context.coordinator.inside { IconMotion.play(view) }
        context.coordinator.inside = hovered
    }
}

private struct NoticeCloseButton: View {
    let duration: Double?
    let paused: Bool
    let close: () -> Void
    @State private var fraction = 1.0
    @State private var active = NSApp.isActive
    var body: some View {
        Button(action: close) {
            ZStack {
                Circle().fill(.primary.opacity(0.07))
                if duration != nil {
                    Circle().trim(from: 0, to: fraction).stroke(.blue.opacity(0.8), style: .init(lineWidth: 1.7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            }.frame(width: 24, height: 24).contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(L("notice.close"))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in active = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in active = true }
        .task(id: paused || !active) {
            guard let duration, !paused, active else { return }
            while fraction > 0 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                fraction = max(0, fraction - 0.1 / duration)
            }
            if !Task.isCancelled { close() }
        }
    }
}

private struct NoticeHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var red = false
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.045, green: 0.085, blue: 0.16),
                                    Color(red: 0.08, green: 0.105, blue: 0.18)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [.blue.opacity(0.45), .clear], center: .init(x: 0.38, y: 0.8),
                           startRadius: 0, endRadius: 226)
            RadialGradient(colors: [.indigo.opacity(0.46), .clear], center: .init(x: 0.9, y: 0.15),
                           startRadius: 0, endRadius: 190)
            Canvas { context, size in
                for i in 0..<36 {
                    let y = CGFloat(i) * 5
                    var path = Path()
                    path.move(to: .init(x: -2, y: y - 56))
                    path.addCurve(to: .init(x: size.width + 2, y: y - 52),
                                  control1: .init(x: 130, y: y + 140 - CGFloat(i) * 2),
                                  control2: .init(x: 310, y: y - 90 + CGFloat(i) * 6))
                    context.stroke(path, with: .color(.white.opacity(0.13)), lineWidth: 0.6)
                }
            }
            NoticeMeter(red: red || reduce)
                .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
        }
        .frame(height: HUDPreferences.shared.theme == .rams ? 132 : 106)
        .clipShape(RoundedRectangle(cornerRadius: 16)).allowsHitTesting(false).accessibilityHidden(true)
        .task {
            guard !reduce else { return }
            do { try await Task.sleep(for: .milliseconds(1550)) } catch { return }
            red = true
        }
    }
}

private struct NoticeMeter: NSViewRepresentable {
    let red: Bool
    final class Coordinator { var size = CGSize.zero }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        let prefs = HUDPreferences.shared
        let face = MechanicalSpeedView(preferences: prefs)
        context.coordinator.size = face.frame.size
        face.setAccessibilityElement(false)
        if prefs.theme == .liquidGlass {
            return GlassHUDView(size: face.frame.size, compact: prefs.compact, odometer: nil, speed: face)
        }
        return face
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        context.coordinator.size
    }
    static func face(_ view: NSView) -> MechanicalSpeedView? {
        (view as? GlassHUDView)?.speed ?? view as? MechanicalSpeedView
    }
    func updateNSView(_ view: NSView, context: Context) {
        guard let face = Self.face(view) else { return }
        face.update(speed: 128, count: 3, colors: [.systemBlue, .systemOrange, .systemTeal], fast: true, cooling: false)
        face.setWarning(red ? 2 : 1)
    }
    static func dismantleNSView(_ view: NSView, coordinator: ()) { face(view)?.suspend() }
}
