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

    /// Pencereyi öne alır ve klavye odağını ona verir (tıklamanın etkisi, tıklama göndermeden).
    /// `queue` üzerinde çağrılır.
    private static func focus(_ target: WindowInfo, method: FocusMethod) {
        let start = CACurrentMediaTime()
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let match = axWindow(for: target, app: app)

        var steps = ["eşleşme=\(match?.how ?? "yok")"]
        switch method {
        case .auto, .ax: steps += focusWithAX(app: app, window: match?.element)
        case .skylight: steps += focusWithSkyLight(target, window: match?.element)
        }
        let ms = Int((CACurrentMediaTime() - start) * 1000)
        Log.info("ODAK → \(target) [\(method.rawValue)] \(steps.joined(separator: " ")) (\(ms) ms)")

        verify(target) { appOK, windowOK in
            if !appOK {
                guard method == .auto else { return }
                let fallback = focusWithSkyLight(target, window: match?.element)
                Log.info("  yedek SkyLight: \(fallback.joined(separator: " "))")
                verify(target, then: nil)
            } else if !windowOK, let window = match?.element {
                // Uygulama öne geldi ama başka penceresi odakta kaldı (Electron'da görülüyor):
                // hedef pencereyi uygulamanın odaklı penceresi yapıp bir kez daha dene.
                let retry = refocusWindow(app: app, window: window)
                Log.info("  pencere tekrar: \(retry.joined(separator: " "))")
                verify(target, then: nil)
            }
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

    private static func focusWithAX(app: AXUIElement, window: AXUIElement?) -> [String] {
        var steps: [String] = []
        if let window {
            // Önce ana pencere yap: uygulama öne geldiğinde bu pencere gelsin.
            steps.append("main=\(text(AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)))")
            steps.append("raise=\(text(AXUIElementPerformAction(window, kAXRaiseAction as CFString)))")
        }
        steps.append("frontmost=\(text(AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)))")
        if let window {
            // Uygulama öne gelirken başka penceresini öne almış olabilir; hedefi tekrar öne al.
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        return steps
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

    /// Kısa bir süre sonra gerçekten odak geçti mi diye bakar ve günlüğe yazar.
    private static func verify(_ target: WindowInfo, then: ((_ appOK: Bool, _ windowOK: Bool) -> Void)?) {
        queue.asyncAfter(deadline: .now() + 0.12) {
            let appOK = frontmostPID() == target.pid
            let windowOK = focusedWindowID(of: target.pid) == target.id
            Log.info("  doğrulama: uygulama \(appOK ? "✓" : "✗")  pencere \(windowOK ? "✓" : "✗")")
            then?(appOK, windowOK)
        }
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
