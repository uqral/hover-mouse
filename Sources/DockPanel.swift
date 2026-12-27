import AppKit
import ApplicationServices
import QuartzCore

/// Dock'un ekranda gerçekten kapladığı alan.
/// Dock görünürken ("otomatik gizle" kapalıyken hep) pencere listesinde tüm ekranı kaplayan
/// saydam bir penceresi vardır. Çubuğun gerçek yeri yalnız Erişilebilirlik ağacından okunabiliyor.
/// Ana iş parçacığında, yalnız fare durunca ve bu pencere ekrandayken çalışır.
enum DockPanel {
    enum Area: CustomStringConvertible {
        /// Yalnız Dock çubuğu (ve büyüyen simgeler).
        case bar(CGRect)
        /// Dock çubuktan başka bir şey gösteriyor (ya da Erişilebilirlik izni yok): her yer engel.
        case everything(String)
        /// Dock zamanında yanıt vermedi (meşgul ya da yeniden başlıyor): alan bilinmiyor.
        case unreadable

        func contains(_ point: CGPoint) -> Bool {
            switch self {
            case .bar(let r): return r.contains(point)
            case .everything, .unreadable: return true
            }
        }

        var description: String {
            switch self {
            case .bar(let r): return "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))"
            case .everything(let why): return "tüm ekran (\(why))"
            case .unreadable: return "okunamadı"
            }
        }
    }

    private static let layer = Int(CGWindowLevelForKey(.dockWindow))
    private static let margin: CGFloat = 8
    /// Dock geç yanıt verirse ana iş parçacığını bekletmemek için süre sınırı.
    private static let budget: CFTimeInterval = 0.15
    /// Aynı duruşta birden çok sorulduğu için kısa süre saklanır.
    private static var cached: (pid: pid_t, time: CFTimeInterval, area: Area)?

    /// Dock'un kendi katmanındaki penceresi mi? (Dock menüleri başka katmandadır.)
    static func owns(_ w: WindowInfo) -> Bool { w.owner == "Dock" && w.layer == layer }

    static func area(of w: WindowInfo) -> Area {
        let now = CACurrentMediaTime()
        if let cached, cached.pid == w.pid, now - cached.time < 0.1 { return cached.area }
        let area = (try? readArea(pid: w.pid)) ?? .unreadable
        cached = (w.pid, CACurrentMediaTime(), area)
        return area
    }

    /// Dock yanıt vermediği için okuma yarım kaldı.
    private struct NotResponding: Error {}

    /// Yarım kalan okumadan küçük bir çubuk çıkarmaz, `NotResponding` atar: yoksa okunmayan
    /// simgelerin üzerinde durunca arkadaki pencere odaklanırdı.
    private static func readArea(pid: pid_t) throws -> Area {
        guard AXIsProcessTrusted() else { return .everything("Erişilebilirlik izni yok") }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let children = try attribute(app, kAXChildrenAttribute) as? [AXUIElement], !children.isEmpty else {
            throw NotResponding()
        }
        let limit = CACurrentMediaTime() + budget
        var bar = CGRect.null
        for child in children {
            AXUIElementSetMessagingTimeout(child, 0.1)
            // Çubuk tek bir listedir. Yanında başka bir öğe varsa (eski macOS'lerde Mission
            // Control'ü Dock çiziyordu) güvenli tarafta kalıp her yeri engel say.
            guard try attribute(child, kAXRoleAttribute) as? String == kAXListRole else {
                return .everything("çubuk dışında öğe var")
            }
            if let f = try frame(child) { bar = bar.union(f) }
            // Üzerine gelince büyüyen simgeler çubuğun dışına taşar.
            for item in try attribute(child, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                guard CACurrentMediaTime() < limit else { throw NotResponding() }
                AXUIElementSetMessagingTimeout(item, 0.1)
                if let f = try frame(item), f.width > 1, f.height > 1 { bar = bar.union(f) }
            }
        }
        guard !bar.isNull, !bar.isEmpty else { throw NotResponding() }
        return .bar(bar.insetBy(dx: -margin, dy: -margin))
    }

    /// Öğede bu öznitelik yoksa nil; Dock yanıt vermediyse ya da öğe artık yoksa hata atar.
    private static func attribute(_ e: AXUIElement, _ name: String) throws -> AnyObject? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(e, name as CFString, &value) {
        case .success: return value
        case .cannotComplete, .invalidUIElement: throw NotResponding()
        default: return nil
        }
    }

    private static func frame(_ e: AXUIElement) throws -> CGRect? {
        guard let value = try attribute(e, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &r) ? r : nil
    }

    /// `--probe` için: Dock'un Erişilebilirlik ağacının ilk iki düzeyi.
    static func dump(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        for child in (try? attribute(app, kAXChildrenAttribute)) as? [AXUIElement] ?? [] {
            let items = (try? attribute(child, kAXChildrenAttribute)) as? [AXUIElement] ?? []
            let union = items.compactMap { try? frame($0) }.reduce(CGRect.null) { $0.union($1) }
            print("  \((try? attribute(child, kAXRoleAttribute)) ?? "?" as AnyObject)"
                + " kimlik=\((try? attribute(child, "AXIdentifier")) ?? "-" as AnyObject)"
                + " çerçeve=\((try? frame(child)).map { "\($0)" } ?? "?") öğe=\(items.count) öğelerin alanı=\(union)")
        }
    }
}
