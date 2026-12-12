import AppKit
import Combine
import ServiceManagement

/// Uygulamanın tüm ayarları. Değişiklikler anında UserDefaults'a yazılır;
/// menü, ayarlar penceresi ve denetleyici aynı nesneyi kullanır.
final class AppSettings: ObservableObject {
    static let maxDelayMs = 2000

    private enum Key {
        static let enabled = "enabled"
        static let delayMs = "delayMs"
        static let method = "focusMethod"
        static let excludedApps = "excludedApps"
        static let hotkeyEnabled = "hotkeyEnabled"
        static let toggleKeyCode = "toggleKeyCode"
        static let toggleModifiers = "toggleModifiers"
        static let pauseWithOption = "pauseWithOption"
        static let typingGuard = "typingGuard"
        static let typingGuardMs = "typingGuardMs"
        static let protectLaunchers = "protectLaunchers"
    }

    private let defaults = UserDefaults.standard

    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Key.enabled) }
    }
    /// Değiştirmek için `setDelay(_:)` kullanılır (sınırlar orada uygulanır).
    @Published private(set) var delayMs: Int {
        didSet { defaults.set(delayMs, forKey: Key.delayMs) }
    }
    @Published var method: FocusMethod {
        didSet { defaults.set(method.rawValue, forKey: Key.method) }
    }
    /// Hariç tutulan uygulamaların paket kimlikleri (ör. com.apple.TV).
    @Published private(set) var excludedApps: [String] {
        didSet { defaults.set(excludedApps, forKey: Key.excludedApps) }
    }
    @Published var hotkeyEnabled: Bool {
        didSet { defaults.set(hotkeyEnabled, forKey: Key.hotkeyEnabled) }
    }
    /// Aç/kapa kısayolu (varsayılan ⌃⌥F).
    @Published var toggleShortcut: KeyShortcut {
        didSet {
            defaults.set(toggleShortcut.keyCode, forKey: Key.toggleKeyCode)
            defaults.set(toggleShortcut.modifiers, forKey: Key.toggleModifiers)
        }
    }
    /// Ayarlar penceresinde yeni kısayol kaydedilirken true; bu sırada eski kısayol geçici olarak kaldırılır
    /// (yoksa aynı tuşlara basınca kaydedici yerine kısayol tetiklenirdi).
    @Published var isRecordingShortcut = false
    /// Kısayol kaydedilemediyse (başka bir uygulama kullanıyorsa) ayarlar penceresinde gösterilen hata.
    @Published var hotkeyError: String?
    @Published var pauseWithOption: Bool {
        didSet { defaults.set(pauseWithOption, forKey: Key.pauseWithOption) }
    }
    /// Yazarken odağı koru: fare hareketinden hemen önce ya da hareket sırasında tuşa basıldıysa odak değişmez.
    @Published var typingGuard: Bool {
        didSet { defaults.set(typingGuard, forKey: Key.typingGuard) }
    }
    @Published var typingGuardMs: Int {
        didSet { defaults.set(typingGuardMs, forKey: Key.typingGuardMs) }
    }
    /// Spotlight / Raycast / Alfred paneli açıkken odak değişmez.
    @Published var protectLaunchers: Bool {
        didSet { defaults.set(protectLaunchers, forKey: Key.protectLaunchers) }
    }
    @Published private(set) var loginItemError: String?

    static let typingGuardChoices = [250, 500, 1000, 2000]

    init() {
        defaults.register(defaults: [
            Key.enabled: true,
            Key.delayMs: 300,
            Key.method: FocusMethod.auto.rawValue,
            Key.excludedApps: [String](),
            Key.hotkeyEnabled: true,
            Key.toggleKeyCode: KeyShortcut.defaultToggle.keyCode,
            Key.toggleModifiers: KeyShortcut.defaultToggle.modifiers,
            Key.pauseWithOption: true,
            Key.typingGuard: true,
            Key.typingGuardMs: 500,
            Key.protectLaunchers: true,
        ])
        enabled = defaults.bool(forKey: Key.enabled)
        delayMs = Self.clamp(defaults.integer(forKey: Key.delayMs))
        method = FocusMethod(rawValue: defaults.string(forKey: Key.method) ?? "") ?? .auto
        excludedApps = defaults.stringArray(forKey: Key.excludedApps) ?? []
        hotkeyEnabled = defaults.bool(forKey: Key.hotkeyEnabled)
        let storedShortcut = KeyShortcut(keyCode: defaults.integer(forKey: Key.toggleKeyCode),
                                         modifiers: defaults.integer(forKey: Key.toggleModifiers))
        toggleShortcut = storedShortcut.isValid ? storedShortcut : .defaultToggle
        pauseWithOption = defaults.bool(forKey: Key.pauseWithOption)
        typingGuard = defaults.bool(forKey: Key.typingGuard)
        typingGuardMs = defaults.integer(forKey: Key.typingGuardMs)
        protectLaunchers = defaults.bool(forKey: Key.protectLaunchers)
    }

    // MARK: - Bekleme süresi

    func setDelay(_ ms: Int) {
        let value = Self.clamp(ms)
        if value != delayMs { delayMs = value }
    }

    static func clamp(_ ms: Int) -> Int { min(max(ms, 0), maxDelayMs) }

    /// Kaydırıcı karesel ölçekli: küçük değerlerde (ör. 30, 74 ms) hassas, büyüklerde kaba.
    static func sliderPosition(for ms: Int) -> Double {
        (Double(clamp(ms)) / Double(maxDelayMs)).squareRoot()
    }

    static func delay(forSliderPosition position: Double) -> Int {
        Int((position * position * Double(maxDelayMs)).rounded())
    }

    // MARK: - Hariç tutulan uygulamalar

    func addExcluded(_ bundleID: String) {
        guard !excludedApps.contains(bundleID) else { return }
        excludedApps.append(bundleID)
        Log.info("Hariç tutuldu: \(bundleID)")
    }

    func removeExcluded(_ bundleID: String) {
        excludedApps.removeAll { $0 == bundleID }
        Log.info("Hariç tutma kaldırıldı: \(bundleID)")
    }

    func isExcluded(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return excludedApps.contains(bundleID)
    }

    // MARK: - Girişte başlat

    var launchAtLogin: Bool {
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }

    var launchAtLoginNeedsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    func setLaunchAtLogin(_ on: Bool) {
        objectWillChange.send()
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
            Log.info("Girişte başlat: \(on ? "açık" : "kapalı")")
        } catch {
            loginItemError = "Girişte başlatma ayarlanamadı: \(error.localizedDescription)"
            Log.info(loginItemError ?? "")
        }
    }
}
