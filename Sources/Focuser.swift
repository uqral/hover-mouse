import AppKit
import ApplicationServices
import QuartzCore

/// Odağı başka pencereye geçirme yöntemi.
enum FocusMethod: String, CaseIterable {
    /// Önce Erişilebilirlik API'si; işe yaramazsa SkyLight'a düşer.
    case auto
    /// Yalnız resmî Erişilebilirlik API'si.
    case ax
    /// Yalnız macOS'un resmî olmayan SkyLight fonksiyonları (yabai/AutoRaise'in kullandığı teknik).
    case skylight

    var title: String {
        switch self {
        case .auto: return "Otomatik (önerilen)"
        case .ax: return "Yalnız Erişilebilirlik API'si"
        case .skylight: return "Yalnız SkyLight (resmî olmayan)"
        }
    }
}

enum Focuser {
    /// Erişilebilirlik çağrıları bu sırada, ana iş parçacığının dışında yapılır; yavaş yanıt veren
    /// bir uygulama (Electron, Java) menüyü ve fare izlemeyi dondurmaz.
    static let queue = DispatchQueue(label: "hovermouse.focus", qos: .userInitiated)

    // MARK: - Odaklama

    /// Arka planda: pencere zaten odaktaysa yalnız günlüğe yazar, değilse odaklar.
    static func focusIfNeeded(_ target: WindowInfo, method: FocusMethod, note: String) {
        queue.async {
            if isAlreadyFocused(target) {
                Log.info("\(note) → zaten odakta")
                return
            }
            Log.info(note)
            focus(target, method: method)
        }
    }

    /// Her odaklama bir kuşak numarası alır. Doğrulama ve yedek adımlar gecikmeli çalıştığı için,
    /// bu arada yeni bir odaklama başladıysa eskisinin yedekleri çalışmaz (odağı geri çalmasın).
    /// Yalnız `queue` üzerinde okunur ve yazılır.
    private static var generation = 0

    /// Pencereyi öne alır ve klavye odağını ona verir (tıklamanın etkisi, tıklama göndermeden).
    /// `queue` üzerinde çağrılır.
    ///
    /// Akış: seçilen yöntem → doğrulama (birkaç kez bakar; geç öne gelen uygulamayı başarısız saymaz)
    /// → gerekirse yedekler:
    ///   uygulama ✗           → [auto] SkyLight
    ///   uygulama ✓ pencere ✗ → AXFocusedWindow ile tekrar → hâlâ ✗ ise [auto] pencereye özel SkyLight
    private static func focus(_ target: WindowInfo, method: FocusMethod) {
        generation += 1
        let myGeneration = generation
        let started = CACurrentMediaTime()
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let match = axWindow(for: target, app: app)

        // Ekrandaki pencere uygulamanın AX pencereleri arasında yoksa (Dia, Camo Studio'nun özel
        // pencereleri; yanıt vermeyen uygulama) AX yolu yalnız uygulamayı öne getirir ve uygulama
        // kendi seçtiği başka bir pencereyi odaklar. Yanlış pencereye geçmektense odağı değiştirme.
        // SkyLight pencere kimliğiyle çalıştığı için o yöntemde eşleşme gerekmez.
        if match == nil && method != .skylight {
            let ms = Int((CACurrentMediaTime() - started) * 1000)
            Log.info("ODAK → \(target) [\(method.rawValue)] atlandı: AX penceresi eşleşmedi, odak değiştirilmedi (\(ms) ms)")
            return
        }

        var steps = ["eşleşme=\(match?.how ?? "yok")"]
        switch method {
        case .auto, .ax: steps += focusWithAX(target, app: app, window: match?.element)
        case .skylight: steps += focusWithSkyLight(target, window: match?.element)
        }
        let ms = Int((CACurrentMediaTime() - started) * 1000)
        Log.info("ODAK → \(target) [\(method.rawValue)] \(steps.joined(separator: " ")) (\(ms) ms)")

        /// Yedek adım çalıştırılmadan önce: bu arada başka bir odaklama başladıysa ya da kullanıcı
        /// tıkladıysa / tuşa bastıysa (⌘Tab dahil) dokunma.
        func shouldContinue(_ label: String) -> Bool {
            if generation != myGeneration {
                Log.info("  \(label) atlandı: yeni bir odaklama başladı")
                return false
            }
            if userActed(since: started) {
                Log.info("  \(label) atlandı: kullanıcı bu arada tıkladı ya da tuşa bastı")
                return false
            }
            return true
        }

        verify(target) { state in
            if state.ok { return }
            if !state.appOK {
                guard method == .auto, shouldContinue("yedek SkyLight") else { return }
                let fallback = focusWithSkyLight(target, window: match?.element)
                Log.info("  yedek SkyLight: \(fallback.joined(separator: " "))")
                verify(target, then: nil)
                return
            }
            // Uygulama öne geldi ama başka penceresi odakta kaldı (Electron / VS Code'da görülüyor).
            guard let window = match?.element else {
                Log.info("  pencere tekrar yapılamadı: AX penceresi eşleşmedi")
                return
            }
            guard shouldContinue("pencere tekrar") else { return }
            let retry = refocusWindow(app: app, window: window)
            Log.info("  pencere tekrar: \(retry.joined(separator: " "))")
            verify(target) { again in
                guard !again.ok, method == .auto, shouldContinue("yedek SkyLight (pencere)") else { return }
                // SkyLight pencere kimliğiyle çalışır: uygulamanın kendi seçtiği pencereyi değil,
                // tam olarak hedef pencereyi "key window" yapar (AltTab / yabai'deki yol).
                let fallback = focusWithSkyLight(target, window: window)
                Log.info("  yedek SkyLight (pencere): \(fallback.joined(separator: " "))")
                verify(target, then: nil)
            }
        }
    }

    /// Kendi penceremizi (ayarlar) öne alır. Erişilebilirlik kendi uygulamamızda kullanılmaz:
    /// AppKit'e ana iş parçacığı dışından dokunmuş olurduk. Ana iş parçacığında çağrılır.
    static func focusOwnWindow(_ target: WindowInfo, method: FocusMethod, note: String) {
        guard let window = NSApp.window(withWindowNumber: Int(target.id)), window.canBecomeKey else { return }
        func isFocused() -> Bool { NSApp.isActive && (window.isKeyWindow || NSApp.modalWindow != nil) }
        if isFocused() {
            Log.info("\(note) → zaten odakta")
            return
        }
        Log.info(note)
        queue.async { generation += 1 }  // süren bir odaklamanın yedekleri odağı geri almasın
        let started = CACurrentMediaTime()
        func bringForward() {
            NSApp.activate()
            if NSApp.modalWindow == nil { window.makeKeyAndOrderFront(nil) }
        }
        bringForward()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            // macOS, arka plandaki uygulamanın kendini öne almasını reddedebilir.
            if isFocused() || method == .ax || userActed(since: started) {
                Log.info("ODAK → ayarlar penceresi: \(isFocused() ? "✓" : "✗")")
                return
            }
            queue.async {
                let steps = focusWithSkyLight(target, window: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if NSApp.isActive && !isFocused() { bringForward() }
                    Log.info("ODAK → ayarlar penceresi, yedek SkyLight: \(steps.joined(separator: " ")) \(isFocused() ? "✓" : "✗")")
                }
            }
        }
    }

    /// `since` anından sonra kullanıcı tıkladı ya da bir tuşa bastı mı?
    private static func userActed(since: CFTimeInterval) -> Bool {
        let elapsed = CACurrentMediaTime() - since
        let kinds: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        return kinds.contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < elapsed
        }
    }

    /// Hedef pencere zaten odakta mı?
    private static func isAlreadyFocused(_ target: WindowInfo) -> Bool {
        guard frontmostPID() == target.pid else { return false }
        return focusedWindowID(of: target.pid) == target.id
    }

    /// Öndeki uygulama. NSWorkspace ana iş parçacığında güncellendiği için oradan okunur.
    private static func frontmostPID() -> pid_t? {
        if Thread.isMainThread { return NSWorkspace.shared.frontmostApplication?.processIdentifier }
        return DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    }

    // MARK: - Yöntemler

    /// Uygulamanın gerçekten öne gelmesini en çok bu kadar bekleriz.
    private static let activationWait: TimeInterval = 0.25

    private static func focusWithAX(_ target: WindowInfo, app: AXUIElement, window: AXUIElement?) -> [String] {
        var steps: [String] = []
        let wasFrontmost = frontmostPID() == target.pid
        if let window {
            // Önce ana pencere yap: uygulama öne geldiğinde bu pencere gelsin.
            steps.append("main=\(text(AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)))")
            steps.append("raise=\(text(AXUIElementPerformAction(window, kAXRaiseAction as CFString)))")
        }
        steps.append("frontmost=\(text(AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)))")
        guard let window else { return steps }

        // AXFrontmost hemen döner, uygulama ise kendi döngüsünde biraz sonra öne gelir. Electron
        // (VS Code) öne gelirken en son "key" olan penceresini geri getirir; hemen ardından yapılan
        // raise bu yüzden boşa gider. Önce uygulamanın gerçekten öne gelmesini bekle, sonra hedef
        // pencereyi yeniden ana pencere yapıp öne al.
        if !wasFrontmost {
            let waited = waitUntilFrontmost(target.pid, timeout: activationWait)
            steps.append(waited.map { "öne geldi=\($0) ms" } ?? "öne gelmedi(\(Int(activationWait * 1000)) ms)")
        }
        let main = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        let raise = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        steps.append("tekrar main=\(text(main)) raise=\(text(raise))")
        return steps
    }

    /// Uygulama öne gelene kadar kısa aralıklarla bakar. Öne geldiyse geçen süre (ms), gelmediyse nil.
    /// `queue` üzerinde çağrılır; bu kuyruk yalnız odaklama içindir, kısa beklemesi sorun değil.
    private static func waitUntilFrontmost(_ pid: pid_t, timeout: TimeInterval) -> Int? {
        let start = CACurrentMediaTime()
        while true {
            let elapsed = CACurrentMediaTime() - start
            if frontmostPID() == pid { return Int(elapsed * 1000) }
            if elapsed >= timeout { return nil }
            Thread.sleep(forTimeInterval: 0.015)
        }
    }

    private static func refocusWindow(app: AXUIElement, window: AXUIElement) -> [String] {
        [
            "focusedWindow=\(text(AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, window)))",
            "main=\(text(AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)))",
            "raise=\(text(AXUIElementPerformAction(window, kAXRaiseAction as CFString)))",
        ]
    }

    private static func focusWithSkyLight(_ target: WindowInfo, window: AXUIElement?) -> [String] {
        guard let getPSN = Private.getProcessForPID,
              let setFront = Private.setFrontProcess,
              let post = Private.postEventRecord
        else { return ["skylight=bulunamadı"] }

        var steps: [String] = []
        var psn: (UInt32, UInt32) = (0, 0)  // ProcessSerialNumber
        withUnsafeMutableBytes(of: &psn) { raw in
            guard let p = raw.baseAddress else { return }
            guard getPSN(target.pid, p) == noErr else {
                steps.append("psn=hata")
                return
            }
            let kCPSUserGenerated: UInt32 = 0x200
            steps.append("front=\(text(setFront(p, target.id, kCPSUserGenerated)))")

            // Pencereyi "key window" yapan iki olay kaydı (yabai'deki teknik).
            for kind: UInt8 in [0x01, 0x02] {
                var bytes = [UInt8](repeating: 0, count: 0xf8)
                bytes[0x04] = 0xf8
                bytes[0x08] = kind
                bytes[0x3a] = 0x10
                for i in 0x20..<0x30 { bytes[i] = 0xff }
                withUnsafeBytes(of: target.id.littleEndian) { idBytes in
                    for (i, b) in idBytes.enumerated() { bytes[0x3c + i] = b }
                }
                bytes.withUnsafeMutableBytes { buf in
                    if let base = buf.baseAddress { _ = post(p, base) }
                }
            }
            steps.append("key=gönderildi")
        }
        if let window {
            steps.append("raise=\(text(AXUIElementPerformAction(window, kAXRaiseAction as CFString)))")
        }
        return steps
    }

    /// Odaklamadan sonra gözlenen durum.
    private struct FocusState {
        let appOK: Bool
        /// Uygulamanın AX'e göre odaklı penceresi (okunamadıysa nil).
        let focusedID: CGWindowID?
        /// Uygulamanın ekranda en üstteki normal penceresi (CGWindowList sırasına göre).
        let topID: CGWindowID?
        let target: CGWindowID

        /// AX odaklı pencereyi okuyamazsak (Electron bazen geç yanıt verir) üstteki pencereye bakarız.
        var windowOK: Bool { (focusedID ?? topID) == target }
        var ok: Bool { appOK && windowOK }

        var summary: String {
            func id(_ v: CGWindowID?) -> String { v.map { "#\($0)" } ?? "?" }
            let window = windowOK ? "✓" : "✗"
            let source = focusedID == nil ? " (AX okunamadı, üstteki pencereye göre)" : ""
            return "uygulama \(appOK ? "✓" : "✗")  pencere \(window)\(source)"
                + "  [odaklı=\(id(focusedID)) üstte=\(id(topID)) hedef=#\(target)]"
        }
    }

    /// Doğrulama anları (odaklamadan sonra, saniye). Hedefe ulaşılınca erken biter; ulaşılmazsa
    /// son bakıştaki durum geçerlidir. Tek bir erken bakış, geç öne gelen Electron pencerelerini
    /// yanlışlıkla başarısız sayıyordu.
    private static let verifyDelays: [TimeInterval] = [0.08, 0.16, 0.26, 0.4]

    /// Gerçekten odak geçti mi diye bakar, sonucu günlüğe yazar ve `then`'e verir.
    private static func verify(_ target: WindowInfo, then: ((FocusState) -> Void)?) {
        let start = CACurrentMediaTime()
        func check(_ index: Int) {
            let state = FocusState(appOK: frontmostPID() == target.pid,
                                   focusedID: focusedWindowID(of: target.pid),
                                   topID: topWindowID(of: target.pid),
                                   target: target.id)
            let isLast = index == verifyDelays.count - 1
            if state.ok || isLast {
                let ms = Int((CACurrentMediaTime() - start) * 1000)
                Log.info("  doğrulama: \(state.summary) (\(ms) ms)")
                then?(state)
                return
            }
            queue.asyncAfter(deadline: .now() + (verifyDelays[index + 1] - verifyDelays[index])) {
                check(index + 1)
            }
        }
        queue.asyncAfter(deadline: .now() + verifyDelays[0]) { check(0) }
    }

    /// Uygulamanın ekranda en üstteki normal penceresi.
    private static func topWindowID(of pid: pid_t) -> CGWindowID? {
        WindowHitTester.onScreenWindows().first { w in
            w.pid == pid && w.layer == 0 && w.alpha > 0.01
                && w.bounds.width >= WindowHitTester.minWindowSize.width
                && w.bounds.height >= WindowHitTester.minWindowSize.height
        }?.id
    }

    // MARK: - Erişilebilirlik yardımcıları

    /// CGWindowList'teki pencereye karşılık gelen AX penceresini bulur.
    private static func axWindow(for target: WindowInfo, app: AXUIElement) -> (element: AXUIElement, how: String)? {
        guard let windows = rawAttribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        if let w = windows.first(where: { windowID(of: $0) == target.id }) {
            return (w, "kimlik")
        }
        if let w = windows.first(where: { frame(of: $0).map { roughlyEqual($0, target.bounds) } ?? false }) {
            return (w, "konum")
        }
        return nil
    }

    private static func focusedWindowID(of pid: pid_t) -> CGWindowID? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let window = elementAttribute(app, kAXFocusedWindowAttribute) else { return nil }
        return windowID(of: window)
    }

    private static func rawAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = rawAttribute(element, name),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let fn = Private.axGetWindow else { return nil }
        var id: CGWindowID = 0
        return fn(element, &id) == .success ? id : nil
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let posValue = rawAttribute(element, kAXPositionAttribute),
              let sizeValue = rawAttribute(element, kAXSizeAttribute),
              CFGetTypeID(posValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posValue as! AXValue, .cgPoint, &origin)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    private static func roughlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2
            && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    private static func text(_ e: AXError) -> String { e == .success ? "ok" : "hata(\(e.rawValue))" }
    private static func text(_ e: CGError) -> String { e == .success ? "ok" : "hata(\(e.rawValue))" }
}

/// macOS'un belgelenmemiş fonksiyonları. Çalışma anında aranır; bulunamazsa nil olur
/// ve uygulama çökmeden resmî yola devam eder.
private enum Private {
    typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> OSStatus
    typealias SetFrontProcessFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32) -> CGError
    typealias PostEventRecordFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> CGError

    private static let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func load<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as type: T.Type) -> T? {
        guard let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    static let axGetWindow = load(defaultHandle, "_AXUIElementGetWindow", as: AXGetWindowFn.self)
    static let getProcessForPID = load(defaultHandle, "GetProcessForPID", as: GetProcessForPIDFn.self)
    static let setFrontProcess = load(skyLight, "_SLPSSetFrontProcessWithOptions", as: SetFrontProcessFn.self)
    static let postEventRecord = load(skyLight, "SLPSPostEventRecordTo", as: PostEventRecordFn.self)

    static var summary: String {
        "AXGetWindow=\(axGetWindow != nil) GetProcessForPID=\(getProcessForPID != nil) "
            + "SetFront=\(setFrontProcess != nil) PostEvent=\(postEventRecord != nil)"
    }
}

enum PrivateAPI {
    static var summary: String { Private.summary }
}
