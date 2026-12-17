// [INPUT]: Shared HUD preferences and a tracking callback for both instrument controllers.
// [OUTPUT]: Localized native controls rebuilt from the current settings whenever the menu opens.
// [POS]: The same context menu is available on standalone and paired instrument faces.
import AppKit

@MainActor
final class HUDContextMenu: NSMenu, NSMenuDelegate {
    private let preferences: HUDPreferences
    private let tracking: (Bool) -> Void

    init(preferences: HUDPreferences, tracking: @escaping (Bool) -> Void) {
        self.preferences = preferences
        self.tracking = tracking
        super.init(title: "HUD")
        autoenablesItems = false
        delegate = self
        menuNeedsUpdate(self)
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    func menuWillOpen(_ menu: NSMenu) { tracking(true) }
    func menuDidClose(_ menu: NSMenu) { tracking(false) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        func toggle(_ key: String, _ checked: Bool, _ action: Selector, enabled: Bool = true) {
            let item = addItem(withTitle: L(key), action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
            item.isEnabled = enabled
        }
        toggle("hud.odometer", preferences.enabled, #selector(toggleOdometer))
        toggle("hud.speedometer", preferences.speedEnabled, #selector(toggleSpeed))
        addItem(.separator())
        toggle("hud.odoAutoHide", preferences.autoHideWhenIdle, #selector(toggleIdle), enabled: preferences.enabled)
        toggle("hud.compact", preferences.compact, #selector(toggleCompact))
        addItem(.separator())
        let themes = NSMenu(title: L("hud.theme"))
        for theme in HUDTheme.allCases {
            let item = themes.addItem(withTitle: theme.label, action: #selector(selectTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = theme
            item.state = preferences.theme == theme ? .on : .off
        }
        addItem(withTitle: themes.title, action: nil, keyEquivalent: "").submenu = themes
        addItem(.separator())
        addItem(withTitle: L("hud.menu.settings"), action: #selector(openHUDSettings), keyEquivalent: ",").target = self
    }

    // Closing the last face must preserve it for the menu bar's Restore action.
    @objc private func toggleOdometer() {
        if preferences.enabled && !preferences.speedEnabled { preferences.toggleGroup() }
        else { preferences.enabled.toggle() }
    }

    @objc private func toggleSpeed() {
        if preferences.speedEnabled && !preferences.enabled { preferences.toggleGroup() }
        else { preferences.speedEnabled.toggle() }
    }

    @objc private func toggleIdle() { preferences.autoHideWhenIdle.toggle() }
    @objc private func toggleCompact() { preferences.compact.toggle() }
    @objc private func selectTheme(_ item: NSMenuItem) {
        if let theme = item.representedObject as? HUDTheme { preferences.theme = theme }
    }

    @objc private func openHUDSettings() {
        (NSApp.delegate as? AppDelegate)?.showHUDSettings()
    }
}
