import AppKit
import CryptoKit
import Security

/// GitHub Releases üzerinden güncelleme denetimi, indirme ve kurulum.
///
/// Bir sürüm yayınlamak için: `./build.sh release` (bkz. build.sh). Sürümde iki dosya olur:
/// `Hover-Mouse-<sürüm>.zip` ve onun SHA-256 özeti `Hover-Mouse-<sürüm>.zip.sha256`.
///
/// Güvenlik: Uygulama self-signed bir sertifikayla imzalı. macOS bu sertifikaya güvenmediği için
/// imzanın tam şifreli doğrulaması (SecStaticCodeCheckValidity) her zaman "güvenilmiyor" hatası verir;
/// içi değiştirilmiş bir kopya da aynı hatayı verir. Bu yüzden şunlar denetlenir:
/// indirme yalnız bu deponun github.com adresinden HTTPS ile yapılır, zip'in SHA-256 özeti eşleşir,
/// yeni uygulamanın paket kimliği ve imzasından türetilen "designated requirement" (paket kimliği +
/// imzalayan sertifikanın parmak izi; TCC izni de buna bağlı) çalışan uygulamanınkiyle aynıdır.
/// Sertifika bilgisi (kSecCodeInfoCertificates) yalnız doğrulama başarılı olursa verildiği için
/// onun yerine bu metin karşılaştırılır.
final class Updater: ObservableObject {
    static let repo = "uqral/hover-mouse"
    static let repoURL = URL(string: "https://github.com/\(repo)")!

    enum State {
        case idle
        case checking
        case upToDate
        case noReleases
        case downloading(version: String, progress: Double)
        case installing(version: String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    static let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"

    /// Çalışan kopyanın sertifika gereksinimi; geçici imzalı geliştirme derlemesinde nil.
    private static let ownRequirement = certificateRequirement(of: Bundle.main.bundleURL)

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    private var progressObservation: NSKeyValueObservation?
    private let workQueue = DispatchQueue(label: "hovermouse.update", qos: .userInitiated)

    // MARK: - Denetim

    func check() {
        guard !isBusy else { return }
        state = .checking
        Log.info("Güncelleme denetimi: mevcut sürüm \(Self.currentVersion)")

        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("HoverMouse-Updater", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.handleRelease(data: data, response: response, error: error)
            }
        }.resume()
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let assets: [Asset]
    }

    private func handleRelease(data: Data?, response: URLResponse?, error: Error?) {
        if let error {
            fail("GitHub'a ulaşılamadı: \(error.localizedDescription)")
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            state = .noReleases
            Log.info("Güncelleme denetimi: GitHub'da yayınlanmış sürüm yok")
            return
        }
        guard status == 200, let data, let release = try? JSONDecoder().decode(Release.self, from: data) else {
            fail("GitHub'dan beklenmeyen yanıt (HTTP \(status)).")
            return
        }

        let latest = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        guard Self.isVersion(latest, newerThan: Self.currentVersion) else {
            state = .upToDate
            Log.info("Güncelleme denetimi: güncel (GitHub'daki son sürüm \(latest))")
            return
        }

        let zipName = "Hover-Mouse-\(latest).zip"
        guard let zip = release.assets.first(where: { $0.name == zipName }),
              let checksum = release.assets.first(where: { $0.name == zipName + ".sha256" })
        else {
            fail("\(latest) sürümünde indirilecek dosya ya da özeti eksik.")
            return
        }
        guard Self.isOwnReleaseAsset(zip.browser_download_url), Self.isOwnReleaseAsset(checksum.browser_download_url) else {
            fail("Sürüm dosyası beklenmeyen bir adreste; indirilmedi.")
            return
        }
        guard Self.ownRequirement != nil else {
            fail("Yeni sürüm \(latest) var, ama bu kopya geçici imzalı (geliştirme derlemesi); güncelleme kurulamaz. "
                + "./build.sh install kullan.")
            return
        }
        Log.info("Yeni sürüm bulundu: \(latest), indiriliyor")
        download(version: latest, zipURL: zip.browser_download_url, checksumURL: checksum.browser_download_url)
    }

    /// "0.10.0" > "0.9.2" gibi, noktayla ayrılmış sayıları karşılaştırır.
    private static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func isOwnReleaseAsset(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com" && url.path.hasPrefix("/\(repo)/releases/download/")
    }

    // MARK: - İndirme

    private func download(version: String, zipURL: URL, checksumURL: URL) {
        state = .downloading(version: version, progress: 0)

        URLSession.shared.dataTask(with: checksumURL) { [weak self] checksumData, _, checksumError in
            guard let self else { return }
            guard let checksumData, checksumError == nil,
                  let expected = String(data: checksumData, encoding: .utf8)?
                      .split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init),
                  expected.count == 64
            else {
                DispatchQueue.main.async { self.fail("Sürümün SHA-256 özeti indirilemedi.") }
                return
            }

            let task = URLSession.shared.downloadTask(with: zipURL) { fileURL, _, error in
                guard let fileURL, error == nil else {
                    DispatchQueue.main.async {
                        self.fail("İndirme başarısız: \(error?.localizedDescription ?? "bilinmeyen hata")")
                    }
                    return
                }
                // URLSession geçici dosyayı bu blok bitince siler; hemen kendi klasörümüze taşı.
                let workDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("HoverMouseUpdate-\(UUID().uuidString)", isDirectory: true)
                let zipFile = workDir.appendingPathComponent("update.zip")
                do {
                    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: fileURL, to: zipFile)
                } catch {
                    DispatchQueue.main.async { self.fail("İndirilen dosya saklanamadı: \(error.localizedDescription)") }
                    return
                }
                DispatchQueue.main.async {
                    self.progressObservation = nil
                    self.state = .installing(version: version)
                }
                self.workQueue.async {
                    self.install(version: version, zipFile: zipFile, workDir: workDir, expectedSHA256: expected.lowercased())
                }
            }
            DispatchQueue.main.async {
                self.progressObservation = task.progress.observe(\.fractionCompleted) { progress, _ in
                    // Her parça için değil, yalnız gösterilen yüzde değişince yayınla (en çok ~100 kez).
                    let fraction = progress.fractionCompleted
                    DispatchQueue.main.async {
                        if case .downloading(_, let shown) = self.state, Int(fraction * 100) != Int(shown * 100) {
                            self.state = .downloading(version: version, progress: fraction)
                        }
                    }
                }
            }
            task.resume()
        }.resume()
    }

    // MARK: - Kurulum (workQueue üzerinde)

    private func install(version: String, zipFile: URL, workDir: URL, expectedSHA256: String) {
        defer { try? FileManager.default.removeItem(at: workDir) }
        do {
            // 1. Özet
            let data = try Data(contentsOf: zipFile, options: .mappedIfSafe)
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == expectedSHA256 else {
                throw UpdateError("İndirilen dosyanın SHA-256 özeti tutmuyor; kurulmadı.")
            }

            // 2. Zip'i aç
            let extractDir = workDir.appendingPathComponent("extract", isDirectory: true)
            try unzip(zipFile, to: extractDir)
            let newApp = extractDir.appendingPathComponent("Hover Mouse.app")
            guard let newBundle = Bundle(url: newApp) else {
                throw UpdateError("Zip içinde Hover Mouse.app bulunamadı.")
            }

            // 3. Kimlik, sürüm ve imza
            guard newBundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
                throw UpdateError("İndirilen uygulamanın paket kimliği farklı; kurulmadı.")
            }
            let newVersion = newBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            guard newVersion == version else {
                throw UpdateError("İndirilen uygulamanın sürümü (\(newVersion ?? "?")) beklenen \(version) değil.")
            }
            // ownRequirement nil değil: handleRelease indirmeden önce denetledi.
            guard Self.certificateRequirement(of: newApp) == Self.ownRequirement else {
                throw UpdateError("İndirilen uygulama aynı sertifikayla imzalanmamış; kurulmadı.")
            }

            // 4. Eskisinin yerine koy ve yeniden başlat
            let installed = Bundle.main.bundleURL
            _ = try FileManager.default.replaceItemAt(installed, withItemAt: newApp)
            Log.info("Güncelleme kuruldu: \(Self.currentVersion) → \(version), yeniden başlatılıyor")
            relaunch(at: installed)
        } catch {
            let message = (error as? UpdateError)?.message ?? "Kurulum başarısız: \(error.localizedDescription)"
            DispatchQueue.main.async { self.fail(message) }
        }
    }

    /// Bu süreç kapanınca uygulamayı yeniden açan küçük bir kabuk komutu bırakır, sonra çıkar.
    private func relaunch(at appURL: URL) {
        let script = "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), appURL.path]
        do {
            try process.run()
        } catch {
            DispatchQueue.main.async {
                self.fail("Güncelleme kuruldu ama yeniden başlatılamadı. Hover Mouse'u elle aç.")
            }
            return
        }
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    private func unzip(_ zip: URL, to dir: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, dir.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("Zip açılamadı (ditto çıkış kodu \(process.terminationStatus)).")
        }
    }

    /// İmzadan türetilen "designated requirement" metni, ör.
    /// `identifier "com.hovermouse.HoverMouse" and certificate leaf = H"…"`.
    /// Sertifikayla imzalanmamışsa (geçici imza: `cdhash H"…"`) nil.
    private static func certificateRequirement(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        let string = text as String
        return string.contains("certificate leaf") ? string : nil
    }

    private func fail(_ message: String) {
        progressObservation = nil
        state = .failed(message)
        Log.info("Güncelleme: \(message)")
    }

    private struct UpdateError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }
}
