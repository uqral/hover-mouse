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
        /// Alan okunamadı ya da Dock çubuktan başka bir şey gösteriyor: her yer engel.
        case everything(String)

        func contains(_ point: CGPoint) -> Bool {
            switch self {
            case .bar(let r): return r.contains(point)
            case .everything: return true
            }
        }

        var description: String {
            switch self {
            case .bar(let r): return "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))"
            case .everything(let why): return "tüm ekran (\(why))"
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
        let area = readArea(pid: w.pid)
        cached = (w.pid, CACurrentMediaTime(), area)
        return area
    }

    private static func readArea(pid: pid_t) -> Area {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let children = attribute(app, kAXChildrenAttribute) as? [AXUIElement], !children.isEmpty else {
            return .everything("okunamadı")
        }
        let limit = CACurrentMediaTime() + budget
        var bar = CGRect.null
        for child in children {
            AXUIElementSetMessagingTimeout(child, 0.1)
            // Çubuk tek bir listedir. Yanında başka bir öğe varsa (eski macOS'lerde Mission
            // Control'ü Dock çiziyordu) güvenli tarafta kalıp her yeri engel say.
            guard attribute(child, kAXRoleAttribute) as? String == kAXListRole else {
                return .everything("çubuk dışında öğe var")
            }
            if let f = frame(child) { bar = bar.union(f) }
            // Üzerine gelince büyüyen simgeler çubuğun dışına taşar.
            for item in attribute(child, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                guard CACurrentMediaTime() < limit else { break }
                AXUIElementSetMessagingTimeout(item, 0.1)
                if let f = frame(item), f.width > 1, f.height > 1 { bar = bar.union(f) }
            }
        }
        guard !bar.isNull, !bar.isEmpty else { return .everything("okunamadı") }
        return .bar(bar.insetBy(dx: -margin, dy: -margin))
    }

    private static func attribute(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        guard let value = attribute(e, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &r) ? r : nil
    }

    /// `--probe` için: Dock'un Erişilebilirlik ağacının ilk iki düzeyi.
    static func dump(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        for child in attribute(app, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            let items = attribute(child, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let union = items.compactMap(frame).reduce(CGRect.null) { $0.union($1) }
            print("  \(attribute(child, kAXRoleAttribute) ?? "?" as AnyObject)"
                + " kimlik=\(attribute(child, "AXIdentifier") ?? "-" as AnyObject)"
                + " çerçeve=\(frame(child).map { "\($0)" } ?? "?") öğe=\(items.count) öğelerin alanı=\(union)")
        }
    }
}
