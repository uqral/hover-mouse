import AppKit
import ApplicationServices
import QuartzCore

/// Bildirim Merkezi'nin ekranda gerçekten kapladığı alan.
/// Pencere listesinde Bildirim Merkezi, tek bir balon gösterirken bile tüm ekranı kaplayan
/// saydam bir penceredir. Balonların, bildirimlerin ve araç takımlarının gerçek yerleri
/// yalnız Erişilebilirlik ağacından okunabiliyor.
/// Ana iş parçacığında, yalnız fare durunca ve bu pencere ekrandayken çalışır.
enum NotificationCenterPanel {
    private static let bundleID = "com.apple.notificationcenterui"
    private static var pid: pid_t = 0

    /// Bundan geniş öğeler kap sayılır (içine bakılır), dar olanlar bildirim ya da araç takımıdır.
    private static let containerWidth: CGFloat = 500
    /// Kartların kenarındaki boşluk da panele dahil.
    private static let margin: CGFloat = 16
    /// Bildirim Merkezi yanıt vermezse fareyi takip eden iş parçacığını bekletmemek için süre sınırı.
    private static let budget: CFTimeInterval = 0.15

    /// Aynı duruşta birden çok sorulduğu için kısa süre saklanır.
    private static var cached: (id: CGWindowID, time: CFTimeInterval, region: CGRect?)?

    /// Bildirim Merkezi'nin balon / panel penceresi mi? (Masaüstü araç takımları eksi katmandadır.)
    static func owns(_ w: WindowInfo) -> Bool {
        guard w.layer > 0 else { return false }
        if w.pid == pid { return true }
        guard NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier == bundleID else { return false }
        pid = w.pid
        return true
    }

    /// Görünen balonları ya da açık paneli çevreleyen alan. nil: görünen bir şey yok ya da okunamadı.
    static func region(of w: WindowInfo) -> CGRect? {
        let now = CACurrentMediaTime()
        if let cached, cached.id == w.id, now - cached.time < 0.1 { return cached.region }
        let region = readRegion(of: w, until: now + budget)
        cached = (w.id, CACurrentMediaTime(), region)
        return region
    }

    private static func readRegion(of w: WindowInfo, until limit: CFTimeInterval) -> CGRect? {
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        var union = CGRect.null
        for window in windows {
            guard CACurrentMediaTime() < limit else { break }
            guard let node = read(window), matches(node.frame, w.bounds) else { continue }
            collect(node.children, depth: 0, until: limit, into: &union)
        }
        let visible = union.intersection(w.bounds)
        guard !visible.isNull, !visible.isEmpty else { return nil }
        return visible.insetBy(dx: -margin, dy: -margin)
    }

    private static func collect(_ elements: [AXUIElement], depth: Int, until limit: CFTimeInterval,
                                into union: inout CGRect) {
        guard depth < 8 else { return }
        for element in elements {
            guard CACurrentMediaTime() < limit else { return }
            guard let node = read(element) else { continue }
            if node.frame.width > containerWidth {
                collect(node.children, depth: depth + 1, until: limit, into: &union)
            } else if node.frame.width > 1, node.frame.height > 1 {
                union = union.union(node.frame)
            }
        }
    }

    /// Çerçeve ve alt öğeler tek mesajda okunur.
    private static func read(_ element: AXUIElement) -> (frame: CGRect, children: [AXUIElement])? {
        AXUIElementSetMessagingTimeout(element, 0.1)
        var values: CFArray?
        let names = ["AXFrame", kAXChildrenAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &values) == .success,
              let list = values as? [AnyObject], list.count == 2,
              CFGetTypeID(list[0]) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(list[0] as! AXValue, .cgRect, &frame) else { return nil }
        return (frame, list[1] as? [AXUIElement] ?? [])
    }

    private static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3
            && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3
    }
}
