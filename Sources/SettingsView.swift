import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Ayarlar penceresini açar; pencere tek kez oluşturulur, sonra yeniden kullanılır.
///
/// Uygulama normalde yalnız menü çubuğundadır (`.accessory`): ⌘Tab'de ve Dock'ta görünmez.
/// Ayarlar penceresi açıkken `.regular` olur, böylece ⌘Tab ile pencereye dönülebilir;
/// pencere kapanınca yeniden `.accessory` olur.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let settings: AppSettings
    private let updater: Updater
    private var window: NSWindow?

    init(settings: AppSettings, updater: Updater) {
        self.settings = settings
        self.updater = updater
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(settings: settings, updater: updater))
            let w = NSWindow(contentViewController: hosting)
            w.title = "Hover Mouse Ayarları"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.acceptsMouseMovedEvents = true  // pencere öndeyken de fareyi izleyebilelim
            w.center()
            window = w
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            if NSApp.mainMenu == nil { NSApp.mainMenu = Self.makeMainMenu() }
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    /// `.regular` iken menü çubuğunda görünen en küçük menü: ⌘W ile kapat, ⌘Q ile çık,
    /// metin alanlarında kopyala/yapıştır.
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hover Mouse'u gizle", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hover Mouse'tan çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "Hover Mouse", action: nil, keyEquivalent: "").submenu = appMenu

        let editMenu = NSMenu(title: "Düzen")
        editMenu.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Tümünü seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Düzen", action: nil, keyEquivalent: "").submenu = editMenu

        let windowMenu = NSMenu(title: "Pencere")
        windowMenu.addItem(withTitle: "Kapat", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Küçült", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(withTitle: "Pencere", action: nil, keyEquivalent: "").submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        return main
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let updater: Updater  // yalnız AboutRow gözlemler; indirme ilerlemesi tüm formu yeniden çizmesin

    var body: some View {
        Form {
            Section {
                AboutRow(updater: updater)
            }

            Section {
                Toggle("Hover Mouse etkin", isOn: $settings.enabled)
                Toggle("Aç/kapa kısayolu", isOn: $settings.hotkeyEnabled)
                if settings.hotkeyEnabled {
                    ShortcutRecorder(settings: settings)
                }
            }

            Section {
                DelayEditor(settings: settings)
            } header: {
                Text("Bekleme süresi")
            } footer: {
                Text("Fare durduktan sonra bu süre boyunca kıpırdamazsa odak altındaki pencereye geçer. "
                    + "Fare hareket ederken sayaç hiç başlamaz.")
                    .foregroundStyle(.secondary)
            }

            Section {
                ExcludedAppsEditor(settings: settings)
            } header: {
                Text("Hariç tutulan uygulamalar")
            } footer: {
                Text("Bu uygulamalar öndeyken odak başka yere geçmez; imleç bunların pencerelerine gelince de "
                    + "odak onlara geçmez. Oyunlar, video oynatıcılar ve sunumlar için uygundur.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Yazarken odağı koru", isOn: $settings.typingGuard)
                if settings.typingGuard {
                    Picker("Son tuştan sonra", selection: $settings.typingGuardMs) {
                        ForEach(AppSettings.typingGuardChoices, id: \.self) { ms in
                            Text(ms < 1000 ? "\(ms) ms" : "\(ms / 1000) sn").tag(ms)
                        }
                    }
                }
                Toggle("Spotlight, Raycast veya Alfred açıkken odağı koru", isOn: $settings.protectLaunchers)
                Toggle("⌥ (Option) basılıyken duraklat", isOn: $settings.pauseWithOption)
                LaunchAtLoginRow(settings: settings)
            } header: {
                Text("Davranış")
            } footer: {
                Text("Yazarken koruma: fareyi oynatmadan hemen önce ya da oynatırken tuşa bastıysan odak değişmez "
                    + "(yazarken avuç içi touchpad'e değerse diye).")
                    .foregroundStyle(.secondary)
            }

            Section("Gelişmiş") {
                Picker("Odaklama yöntemi", selection: $settings.method) {
                    ForEach(FocusMethod.allCases, id: \.self) { method in
                        Text(method.title).tag(method)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 780)
    }
}

/// Uygulama simgesi, sürüm ve güncelleme denetimi.
private struct AboutRow: View {
    @ObservedObject var updater: Updater

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hover Mouse").font(.headline)
                Text("Sürüm \(Updater.currentVersion) (\(Updater.buildNumber))")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Güncellemeleri kontrol et") { updater.check() }
                .disabled(updater.isBusy)
        }
        if let status = statusText {
            HStack(spacing: 8) {
                if updater.isBusy {
                    ProgressView().controlSize(.small)
                }
                Text(status)
                    .foregroundStyle(isError ? .red : .secondary)
                if case .downloading(_, let progress) = updater.state {
                    ProgressView(value: progress).frame(width: 90)
                }
            }
        }
        Link("GitHub'da aç", destination: Updater.repoURL)
    }

    private var isError: Bool {
        if case .failed = updater.state { return true }
        return false
    }

    private var statusText: String? {
        switch updater.state {
        case .idle: return nil
        case .checking: return "Denetleniyor…"
        case .upToDate: return "Uygulama güncel."
        case .noReleases: return "GitHub'da henüz yayınlanmış sürüm yok."
        case .downloading(let version, let progress):
            return "Yeni sürüm \(version) bulundu, indiriliyor… %\(Int(progress * 100))"
        case .installing(let version): return "\(version) kuruluyor, Hover Mouse yeniden başlatılacak…"
        case .failed(let message): return message
        }
    }
}

/// Aç/kapa kısayolunu değiştirmek için kaydedici: düğmeye tıklanır, yeni kısayola basılır.
private struct ShortcutRecorder: View {
    @ObservedObject var settings: AppSettings
    @StateObject private var model: ShortcutRecorderModel

    init(settings: AppSettings) {
        self.settings = settings
        _model = StateObject(wrappedValue: ShortcutRecorderModel(settings: settings))
    }

    var body: some View {
        LabeledContent("Kısayol") {
            HStack(spacing: 8) {
                if !model.isRecording && settings.toggleShortcut != .defaultToggle {
                    Button {
                        settings.toggleShortcut = .defaultToggle
                        Log.info("Aç/kapa kısayolu varsayılana döndü")
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Varsayılana döndür (\(KeyShortcut.defaultToggle.displayString))")
                }
                Button {
                    model.isRecording ? model.stop() : model.start()
                } label: {
                    Text(buttonTitle)
                        .frame(minWidth: 110)
                }
                .help(model.isRecording ? "Vazgeçmek için Esc" : "Değiştirmek için tıkla, sonra yeni kısayola bas")
            }
        }
        .onDisappear { model.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            model.stop()
        }
        if let text = hintText {
            Text(text)
                .font(.caption)
                .foregroundStyle(isErrorHint ? .red : .secondary)
        }
    }

    private var buttonTitle: String {
        guard model.isRecording else { return settings.toggleShortcut.displayString }
        let mods = KeyShortcut.modifierSymbols(model.liveModifiers)
        return mods.isEmpty ? "Kısayola bas…" : mods + "…"
    }

    private var hintText: String? {
        if let message = model.message { return message }
        if model.isRecording { return "Yeni kısayola bas. Vazgeçmek için Esc." }
        return settings.hotkeyError
    }

    private var isErrorHint: Bool {
        model.message != nil || (!model.isRecording && settings.hotkeyError != nil)
    }
}

/// Kaydedicinin durumu. Kayıt sırasında uygulama içi klavye olaylarını yakalar ve yutar.
private final class ShortcutRecorderModel: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var liveModifiers = 0
    @Published private(set) var message: String?

    private let settings: AppSettings
    private var monitor: Any?

    init(settings: AppSettings) {
        self.settings = settings
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func start() {
        guard !isRecording else { return }
        message = nil
        liveModifiers = 0
        isRecording = true
        settings.isRecordingShortcut = true  // eski kısayol kayıt bitene kadar kaldırılır
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard isRecording else { return }
        isRecording = false
        liveModifiers = 0
        settings.isRecordingShortcut = false
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let mods = KeyShortcut.carbonModifiers(from: event.modifierFlags)
        if event.type == .flagsChanged {
            liveModifiers = mods
            return nil
        }
        let keyCode = Int(event.keyCode)
        if keyCode == kVK_Escape && mods == 0 {
            message = nil
            stop()
            return nil
        }
        let candidate = KeyShortcut(keyCode: keyCode, modifiers: mods)
        guard candidate.isValid else {
            message = "\(candidate.displayString) olmaz: ⌘, ⌃ veya ⌥ tuşlarından en az biri gerekli (F tuşları hariç)."
            return nil
        }
        message = nil
        // Önce yeni kısayol atanır, sonra kayıt biter: böylece HotKey yalnızca bir kez, yeni tuşlarla kaydedilir.
        if candidate != settings.toggleShortcut {
            settings.toggleShortcut = candidate
            Log.info("Aç/kapa kısayolu değişti: \(candidate.displayString)")
        }
        stop()
        return nil
    }
}

/// Kaydırıcı + elle yazılabilen ms kutusu + ince ayar düğmesi (10 ms adım).
private struct DelayEditor: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        let ms = Binding<Int>(
            get: { settings.delayMs },
            set: { settings.setDelay($0) }
        )
        let position = Binding<Double>(
            get: { AppSettings.sliderPosition(for: settings.delayMs) },
            set: { settings.setDelay(AppSettings.delay(forSliderPosition: $0)) }
        )
        HStack(spacing: 10) {
            Slider(value: position, in: 0...1)
            TextField("ms", value: ms, format: .number)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
            Text("ms").foregroundStyle(.secondary)
            Stepper("", value: ms, in: 0...AppSettings.maxDelayMs, step: 10)
                .labelsHidden()
        }
    }
}

private struct ExcludedAppsEditor: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        if settings.excludedApps.isEmpty {
            Text("Henüz hariç tutulan uygulama yok.")
                .foregroundStyle(.secondary)
        }
        ForEach(settings.excludedApps, id: \.self) { bundleID in
            HStack(spacing: 8) {
                Image(nsImage: AppInfo.icon(for: bundleID))
                    .resizable()
                    .frame(width: 20, height: 20)
                Text(AppInfo.name(for: bundleID))
                Spacer()
                Button {
                    settings.removeExcluded(bundleID)
                } label: {
                    Image(systemName: "minus.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Listeden çıkar")
            }
        }
        Menu("Uygulama ekle") {
            let running = AppInfo.runningApps(excluding: Set(settings.excludedApps))
            if !running.isEmpty {
                Section("Açık uygulamalar") {
                    ForEach(running, id: \.bundleID) { app in
                        Button(app.name) { settings.addExcluded(app.bundleID) }
                    }
                }
            }
            Divider()
            Button("Başka bir uygulama seç…") {
                if let bundleID = AppInfo.pickApplication() {
                    settings.addExcluded(bundleID)
                }
            }
        }
        .fixedSize()
    }
}

private struct LaunchAtLoginRow: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Toggle("Girişte başlat", isOn: Binding(
            get: { settings.launchAtLogin },
            set: { settings.setLaunchAtLogin($0) }
        ))
        if settings.launchAtLoginNeedsApproval {
            HStack {
                Text("macOS'un onayı bekleniyor.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Giriş Öğeleri'ni aç") {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        }
        if let error = settings.loginItemError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

/// Uygulama adları, simgeleri ve seçimi için yardımcılar.
enum AppInfo {
    struct Running {
        let bundleID: String
        let name: String
    }

    static func url(for bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    static func name(for bundleID: String) -> String {
        guard let url = url(for: bundleID) else { return bundleID }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func icon(for bundleID: String) -> NSImage {
        if let url = url(for: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }

    /// Dock'ta görünen, açık uygulamalar (Hover Mouse ve zaten hariç olanlar dışında).
    static func runningApps(excluding excluded: Set<String>) -> [Running] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .compactMap { app -> Running? in
                guard app.activationPolicy == .regular,
                      let id = app.bundleIdentifier, id != own,
                      !excluded.contains(id),
                      seen.insert(id).inserted
                else { return nil }
                return Running(bundleID: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func pickApplication() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Hariç tut"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}
