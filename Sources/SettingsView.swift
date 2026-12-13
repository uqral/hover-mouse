import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Ayarlar penceresini açar; pencere tek kez oluşturulur, sonra yeniden kullanılır.
final class SettingsWindowController {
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
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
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
                Toggle("Aç/kapa kısayolu: ⌃⌥F", isOn: $settings.hotkeyEnabled)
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
