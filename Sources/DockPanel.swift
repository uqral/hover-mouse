import AppKit
import ApplicationServices
import QuartzCore

/// Dock'un ekranda gerçekten kapladığı alan.
/// Dock görünürken ("otomatik gizle" kapalıyken hep) pencere listesinde tüm ekranı kaplayan
/// saydam bir penceresi vardır. Çubuğun gerçek yeri yalnız Erişilebilirlik ağacından okunabiliyor.
/// Ana iş parçacığında, yalnız fare durunca ve bu pencere ekrandayken çalışır.
enum DockPanel {
    enum Area: Equatable, CustomStringConvertible {
        /// Yalnız Dock çubuğu (ve büyüyen simgeler).
        case bar(CGRect)
        /// Dock çubuktan başka bir şey de gösteriyor (⌘Tab değiştiricisi gibi): her yer engel.
        case everything(String)
        /// Dock zamanında yanıt vermedi. Her yer engel sayılır ama bu geçicidir: `HoverController`
        /// durulan yeri kaydetmez, fare yeniden oynayınca odak geçebilir.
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
            case .unreadable: return "tüm ekran (okunamadı)"
            }
        }
    }

    private static let layer = Int(CGWindowLevelForKey(.dockWindow))
    private static let margin: CGFloat = 8
    /// Dock geç yanıt verirse ana iş parçacığını bekletmemek için süre sınırı.
    private static let budget: CFTimeInterval = 0.15
    /// Aynı duruşta birden çok sorulduğu için kısa süre saklanır.
    private static var cached: (pid: pid_t, time: CFTimeInterval, area: Area)?

    /// Dock'un kendi katmanında, bir ekranı tam kaplayan penceresi mi? (Dock menüleri başka
    /// katmandadır.) Daha küçük bir Dock penceresi `role(of:)`'ta olduğu gibi engel sayılır.
    static func owns(_ w: WindowInfo) -> Bool {
        w.owner == "Dock" && w.layer == layer && WindowHitTester.coversDisplay(w.bounds)
    }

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
            return .unreadable
        }
        // Çubuk tek bir listedir. ⌘Tab değiştiricisi açıkken Dock ikinci bir liste daha gösterir;
        // o sırada hiçbir yerde odak değişmemeli, yoksa kullanıcının seçtiği uygulamadan geri alınır.
        guard children.count == 1 else { return .everything("çubuk dışında öğe var") }
        let limit = CACurrentMediaTime() + budget
        var bar = CGRect.null
        for child in children {
            AXUIElementSetMessagingTimeout(child, 0.1)
            guard let role = attribute(child, kAXRoleAttribute) as? String else { return .unreadable }
            // Liste değilse (eski macOS'lerde Mission Control'ü Dock çiziyordu) güvenli tarafta
            // kalıp her yeri engel say.
            guard role == kAXListRole else { return .everything("çubuk dışında öğe var") }
            // Çubuğun çerçevesi okunamadıysa simgelerin bir kısmını bütün çubuk sanma.
            guard let f = frame(child) else { return .unreadable }
            bar = bar.union(f)
            // Üzerine gelince büyüyen simgeler çubuğun dışına taşar.
            for item in attribute(child, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                guard CACurrentMediaTime() < limit else { break }
                AXUIElementSetMessagingTimeout(item, 0.1)
                if let f = frame(item), f.width > 1, f.height > 1 { bar = bar.union(f) }
            }
        }
        guard !bar.isNull, !bar.isEmpty else { return .unreadable }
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
