// [INPUT]: Sparkle update item metadata, bilingual Markdown/plain-text notes, and AppAppearance.
// [OUTPUT]: Custom Blueprint & Dot Grid Sparkle update offer sheet with light/dark support and fallback.
// [POS]: Replaces Sparkle's default offer panel while preserving Sparkle checks, signing, install and relaunch.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Sparkle
import SwiftUI

struct UpdateOfferSection: Equatable {
    enum Kind: Equatable {
        case features
        case fixes
    }

    let heading: String?
    let kind: Kind
    let items: [String]
}

enum UpdateOfferNotesParser {
    static func parse(_ raw: String) -> [UpdateOfferSection] {
        var sections: [UpdateOfferSection] = []
        var currentHeading: String?
        var currentKind: UpdateOfferSection.Kind = .features
        var currentItems: [String] = []

        func flush() {
            guard !currentItems.isEmpty else { return }
            sections.append(UpdateOfferSection(heading: currentHeading, kind: currentKind, items: currentItems))
            currentItems.removeAll()
        }

        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") {
                let heading = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                guard !heading.isEmpty else { continue }
                flush()
                currentHeading = heading
                let lower = heading.lowercased()
                currentKind = (lower.contains("fix") || heading.contains("修复")) ? .fixes : .features
            } else {
                let cleaned = stripBullet(line)
                if !cleaned.isEmpty {
                    currentItems.append(cleaned)
                }
            }
        }
        flush()
        return sections
    }

    private static func stripBullet(_ line: String) -> String {
        for prefix in ["- ", "* ", "• ", "· "] {
            if line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return line.trimmingCharacters(in: CharacterSet(charactersIn: "•").union(.whitespaces))
    }
}

/// Only replace the ordinary update offer. Sparkle owns checking, special
/// update policies, progress, signature validation, installation and relaunch.
@MainActor
final class TokenoryUpdateDriver: SPUStandardUserDriver, NSWindowDelegate {
    private var panel: NSPanel?
    private var pending: ((SPUUserUpdateChoice) -> Void)?

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let supportedFormat = item.itemDescription == nil
            || item.itemDescriptionFormat == "markdown"
            || item.itemDescriptionFormat == "plain-text"
        guard !item.isCriticalUpdate, !item.isInformationOnlyUpdate, !item.isMajorUpgrade,
              state.stage != .installing, item.releaseNotesURL == nil, supportedFormat else {
            super.showUpdateFound(with: item, state: state, reply: reply)
            return
        }
        // Close Sparkle's manual check progress window before showing our offer panel.
        super.dismissUpdateInstallation()
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        present(installed: installed, available: item.displayVersionString,
                notes: item.itemDescription ?? "", activate: state.userInitiated, reply: reply)
    }

    func present(installed: String, available: String, notes: String, activate: Bool,
                 reply: @escaping (SPUUserUpdateChoice) -> Void) {
        clear()
        pending = reply
        let content = NSHostingView(rootView: UpdateOfferView(
            installed: installed,
            available: available,
            notes: notes
        ) { [weak self] in self?.finish($0) })
        content.safeAreaRegions = []
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                             styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        window.identifier = .init("update-offer")
        window.title = L("update.offer.title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.delegate = self
        window.center()
        panel = window
        if activate { showUpdateInFocus() } else { window.orderFront(nil) }
    }

    func presentPreview(installed: String) {
        let sampleNotes: String = Localization.identifier == "zh-Hans"
            ? """
            ## 新功能

            - 全新工程点阵规格书 .dmg 安装页与自定义 Sparkle 升级弹窗。
            - 升级页自动跟随浅色 / 深色外观并直接展示双语更新要点。

            ## 修复

            - 优化从菜单栏发起检查更新后的窗口聚焦与过渡体验。
            """
            : """
            ## New Features

            - New Blueprint & Dot Grid .dmg installer and custom Sparkle update sheet.
            - Adapts to Light and Dark appearance with structured bilingual release notes.

            ## Fixes

            - Improved window focus and transition when checking for updates from the menu bar.
            """
        present(installed: installed.isEmpty ? "0.5.0" : installed, available: "0.5.1",
                notes: sampleNotes, activate: true) { _ in }
    }

    private func finish(_ choice: SPUUserUpdateChoice) {
        let reply = pending
        clear()
        reply?(choice)
    }

    private func clear() {
        pending = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func windowWillClose(_ notification: Notification) { finish(.dismiss) }

    override func showUpdateInFocus() {
        guard let panel else { super.showUpdateInFocus(); return }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    override func dismissUpdateInstallation() {
        clear()
        super.dismissUpdateInstallation()
    }
}

private struct UpdateOfferView: View {
    let installed: String
    let available: String
    let notes: String
    let choose: (SPUUserUpdateChoice) -> Void

    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var sections: [UpdateOfferSection] { UpdateOfferNotesParser.parse(notes) }

    private var surface: Color {
        dark ? Color(red: 0.094, green: 0.075, blue: 0.133) : .white
    }

    private var primaryAccent: Color {
        dark ? Color(red: 0.937, green: 0.514, blue: 0.196) : Color(red: 0.180, green: 0.341, blue: 0.620)
    }

    private var featureTint: Color {
        dark ? Color(red: 0.961, green: 0.584, blue: 0.275) : Color(red: 0.831, green: 0.396, blue: 0.082)
    }

    private var fixTint: Color {
        dark ? Color(red: 0.471, green: 0.600, blue: 0.808) : Color(red: 0.180, green: 0.341, blue: 0.620)
    }

    private var secondaryButtonFill: Color {
        dark ? Color.white.opacity(0.09) : Color(red: 0.925, green: 0.937, blue: 0.957)
    }

    private var dividerColor: Color {
        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Image("UpdateOfferHero")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 464, height: 132)
                    .clipped()
                LinearGradient(colors: [surface.opacity(0), surface],
                               startPoint: .init(x: 0.5, y: 0.62),
                               endPoint: .bottom)
            }
            .frame(width: 464, height: 132)
            .accessibilityHidden(true)

            Text(L("update.offer.title"))
                .font(.title2.bold())
                .foregroundStyle(.primary)

            HStack(spacing: 9) {
                Text(verbatim: installed)
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(verbatim: available)
                    .foregroundStyle(primaryAccent)
            }
            .font(Font(DisplayNumberFont.native(size: 13)))
            .padding(.top, 8)
            .padding(.bottom, 20)

            if !sections.isEmpty {
                Rectangle().fill(dividerColor).frame(height: 1)
                ViewThatFits(in: .vertical) {
                    notesBody.fixedSize(horizontal: false, vertical: true)
                    ScrollView { notesBody }
                }
                .frame(maxHeight: 240)
            }

            Rectangle().fill(dividerColor).frame(height: 1)

            HStack(spacing: 10) {
                Button(action: { choose(.skip) }) {
                    Text(L("update.offer.skip"))
                }
                .buttonStyle(OfferActionStyle(role: .quiet, dark: dark, accent: primaryAccent, secondaryFill: secondaryButtonFill))

                Spacer()

                Button(action: { choose(.dismiss) }) {
                    Text(L("update.offer.later"))
                }
                .buttonStyle(OfferActionStyle(role: .secondary, dark: dark, accent: primaryAccent, secondaryFill: secondaryButtonFill))
                .keyboardShortcut(.cancelAction)

                Button(action: { choose(.install) }) {
                    Text(L("update.offer.install"))
                }
                .buttonStyle(OfferActionStyle(role: .primary, dark: dark, accent: primaryAccent, secondaryFill: secondaryButtonFill))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        .frame(width: 464)
        .fixedSize(horizontal: true, vertical: true)
        .background(surface)
    }

    private var notesBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                let tint = section.kind == .fixes ? fixTint : featureTint
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.heading ?? L("notice.review"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                    ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Text(verbatim: "•")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(tint)
                            Text(verbatim: item)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary.opacity(dark ? 0.84 : 0.82))
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 26)
        .padding(.vertical, 18)
    }
}

private struct OfferActionStyle: ButtonStyle {
    enum Role { case quiet, secondary, primary }
    let role: Role
    let dark: Bool
    let accent: Color
    let secondaryFill: Color

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = {
            switch role {
            case .primary: return dark ? Color(red: 0.08, green: 0.04, blue: 0.01) : .white
            case .quiet: return .secondary
            case .secondary: return .primary
            }
        }()
        let bg: Color = {
            switch role {
            case .primary: return accent
            case .quiet: return .clear
            case .secondary: return secondaryFill
            }
        }()
        return configuration.label
            .font(.system(size: 13, weight: role == .primary ? .semibold : .medium))
            .foregroundStyle(fg)
            .frame(minWidth: role == .quiet ? 0 : 76, minHeight: 32)
            .padding(.horizontal, role == .quiet ? 6 : 12)
            .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}
