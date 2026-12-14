import AppKit
import ApplicationServices
import Combine

/// Menü çubuğu simgesi, menü, kısayol ve izin akışı.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let settings = AppSettings()
    private lazy var controller = HoverController(settings: settings)
    private let updater = Updater()
    private lazy var settingsWindow = SettingsWindowController(settings: settings, updater: updater)
    private var hotKey: HotKey?
    private let hud = ToggleHUD()
    private var trustTimer: Timer?
    private var started = false
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self  // içerik her açılışta menuNeedsUpdate'te kurulur
        statusItem.menu = menu

        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        Log.info("──── Hover Mouse \(Updater.currentVersion) başladı ────")
        Log.info("macOS \(ProcessInfo.processInfo.operatingSystemVersionString) | bekleme=\(settings.delayMs) ms "
            + "| yöntem=\(settings.method.rawValue) | hariç=\(settings.excludedApps.count) "
            + "| yazarken=\(settings.typingGuard ? "\(settings.typingGuardMs) ms" : "kapalı") "
            + "| başlatıcı koruması=\(settings.protectLaunchers) | erişilebilirlik izni=\(trusted)")

        // Ayar değişikliklerini denetleyiciye ve simgeye yansıt.
        // (@Published yeni değeri atamadan hemen önce yayınlar; bu yüzden gelen değer kullanılır.)
        settings.$enabled.dropFirst().sink { [weak self] on in
            guard let self else { return }
            if self.started { self.controller.enabled = on }
            self.updateStatusIcon(enabled: on)
        }.store(in: &cancellables)
        Publishers.CombineLatest3(settings.$hotkeyEnabled, settings.$toggleShortcut, settings.$isRecordingShortcut)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] on, shortcut, recording in
                self?.configureHotKey(on: on, shortcut: shortcut, recording: recording)
            }.store(in: &cancellables)

        if trusted {
            startController()
        } else {
            Log.info("Erişilebilirlik izni bekleniyor…")
            trustTimer = Timer.scheduledTimer(timeInterval: 1, target: self,
                                              selector: #selector(checkTrust), userInfo: nil, repeats: true)
        }
        updateStatusIcon(enabled: settings.enabled)

        // Elle açılınca (Finder, Spotlight, Launchpad) ayarları göster: menü çubuğu uygulaması olduğu
        // için başka türlü açıldığı anlaşılmıyor. Girişte otomatik başlayınca gösterme.
        if CommandLine.arguments.contains("--show-settings") || !launchedAsLoginItem() {
            showSettings()
        }
    }

    /// macOS, giriş öğesi olarak başlattığı uygulamanın açılış olayına bu işareti koyar.
    private func launchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication else { return false }
        let launchedAsLoginItem = event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
            == keyAELaunchedAsLogInItem
        Log.info(launchedAsLoginItem ? "Girişte otomatik başlatıldı" : "Elle açıldı")
        return launchedAsLoginItem
    }

    /// Uygulama zaten çalışırken yeniden açılırsa (Finder'da çift tıklama, Spotlight) ayarları öne getir.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    @objc private func checkTrust() {
        guard AXIsProcessTrusted() else { return }
        trustTimer?.invalidate()
        trustTimer = nil
        Log.info("Erişilebilirlik izni verildi")
        startController()
        updateStatusIcon(enabled: settings.enabled)
    }

    private func startController() {
        controller.start()
        started = true
        controller.enabled = settings.enabled
    }

    private func configureHotKey(on: Bool, shortcut: KeyShortcut, recording: Bool) {
        hotKey = nil
        guard on, !recording else {
            settings.hotkeyError = nil
            return
        }
        let name = shortcut.displayString
        hotKey = HotKey.register(shortcut) { [weak self] in
            guard let self else { return }
            self.settings.enabled.toggle()
            self.hud.show(enabled: self.settings.enabled)
            Log.info("Kısayol \(name) → \(self.settings.enabled ? "açık" : "kapalı")")
        }
        if hotKey == nil {
            settings.hotkeyError = "\(name) kaydedilemedi; başka bir uygulama kullanıyor olabilir."
            Log.info("\(name) kısayolu kaydedilemedi (başka bir uygulama kullanıyor olabilir)")
        } else {
            settings.hotkeyError = nil
            Log.info("Aç/kapa kısayolu: \(name)")
        }
    }

    private func updateStatusIcon(enabled: Bool) {
        let symbol: String
        if !AXIsProcessTrusted() {
            symbol = "exclamationmark.triangle"
        } else {
            symbol = enabled ? "cursorarrow.rays" : "cursorarrow"
        }
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Hover Mouse")
    }

    // MARK: - Menü

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let trusted = AXIsProcessTrusted()

        let header = NSMenuItem(title: "Hover Mouse \(Updater.currentVersion)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if !trusted {
            menu.addItem(.separator())
            menu.addItem(item("Erişilebilirlik izni ver…", #selector(openAccessibilitySettings)))
        }
        menu.addItem(.separator())

        let toggle = item("Etkin", #selector(toggleEnabled))
        toggle.state = settings.enabled ? .on : .off
        toggle.isEnabled = trusted
        if settings.hotkeyEnabled && hotKey != nil, let key = settings.toggleShortcut.menuKeyEquivalent {
            toggle.keyEquivalent = key
            toggle.keyEquivalentModifierMask = settings.toggleShortcut.modifierFlags
        }
        menu.addItem(toggle)
        menu.addItem(.separator())

        let delayView = DelayMenuView(ms: settings.delayMs)
        delayView.onChange = { [weak self] ms, finished in
            self?.settings.setDelay(ms)
            if finished { Log.info("Bekleme: \(ms) ms") }
        }
        let delayItem = NSMenuItem()
        delayItem.view = delayView
        menu.addItem(delayItem)
        menu.addItem(.separator())

        menu.addItem(item("Ayarlar…", #selector(showSettings), key: ","))
        menu.addItem(item("Güncellemeleri kontrol et…", #selector(checkForUpdates)))
        menu.addItem(item("Günlüğü göster", #selector(showLog)))
        menu.addItem(item("Çık", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func toggleEnabled() {
        settings.enabled.toggle()
    }

    @objc private func showSettings() {
        settingsWindow.show()
    }

    @objc private func checkForUpdates() {
        settingsWindow.show()
        updater.check()
    }

    @objc private func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    @objc private func showLog() {
        NSWorkspace.shared.open(Log.fileURL)
    }

    @objc private func quit() {
        Log.info("Çıkış")
        NSApp.terminate(nil)
    }
}
