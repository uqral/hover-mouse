import AppKit
import CoreGraphics

/// Ekrandaki bir pencerenin özeti (CGWindowList'ten).
struct WindowInfo: CustomStringConvertible {
    let id: CGWindowID
    let pid: pid_t
    let owner: String
    let layer: Int
    let alpha: Double
    let bounds: CGRect

    var description: String {
        "\(owner)[\(pid)] #\(id) katman=\(layer) "
            + "\(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))x\(Int(bounds.height))"
    }
}

/// İmlecin altında ne olduğu.
enum HitResult: CustomStringConvertible {
    /// Odaklanabilecek normal bir pencere (katman 0).
    case window(WindowInfo)
    /// Üstte normal olmayan bir şey var: menü çubuğu, Dock, açılır pencere vb.
    case blocked(WindowInfo)
    /// Hiçbir pencere yok (masaüstü).
    case nothing

    /// Pencere değişimini anlamak için kullanılan anahtar. Pencere değilse 0.
    var key: CGWindowID {
        if case .window(let w) = self { return w.id }
        return 0
    }

    var description: String {
        switch self {
        case .window(let w): return "pencere: \(w)"
        case .blocked(let w): return "engel: \(w)"
        case .nothing: return "masaüstü / pencere yok"
        }
    }
}

/// Bir pencerenin isabet testinde nasıl ele alındığı.
enum WindowRole: CustomStringConvertible {
    /// Normal pencere: odaklanabilir.
    case candidate
    /// Üzerindeyken odak değişmemeli (menü çubuğu, Dock, açık menü, aktif uygulamanın paneli).
    case blocker(String)
    /// Yok sayılır, altına bakılır (arka plan uygulamalarının kaplamaları, masaüstü öğeleri).
    case passThrough(String)

    var description: String {
        switch self {
        case .candidate: return "aday"
        case .blocker(let why): return "engel: \(why)"
        case .passThrough(let why): return "geç: \(why)"
        }
    }
}

enum WindowHitTester {
    static let popUpMenuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))
    static let mainMenuLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
    static let statusLayer = Int(CGWindowLevelForKey(.statusWindow))

    static func frontmostPID() -> pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    /// Bundan küçük normal pencereler odak hedefi sayılmaz (ör. tarayıcıların 298×47'lik yardımcı pencereleri).
    static let minWindowSize = CGSize(width: 100, height: 50)

    static func role(of w: WindowInfo, frontmostPID: pid_t?) -> WindowRole {
        if w.alpha <= 0.01 { return .passThrough("görünmez") }
        if w.layer == 0 {
            if w.bounds.width < minWindowSize.width || w.bounds.height < minWindowSize.height {
                return .passThrough("küçük pencere")
            }
            return .candidate
        }
        if w.layer < 0 { return .passThrough("masaüstü katmanı") }
        if w.layer == popUpMenuLayer { return .blocker("açık menü") }
        if w.layer == mainMenuLayer || w.layer == statusLayer { return .blocker("menü çubuğu") }
        if w.owner == "Dock" { return .blocker("Dock / Mission Control") }
        if let frontmostPID, w.pid == frontmostPID { return .blocker("aktif uygulamanın paneli") }
        // Arka plandaki uygulamaların üst katman pencereleri çoğunlukla tıklamayı geçiren
        // kaplamalardır (çentik uygulamaları, ekran araçları).
        return .passThrough("arka plan kaplaması")
    }

    /// Ekrandaki pencereler, önden arkaya sıralı. Ekran kaydı izni gerektirmez
    /// (pencere başlıklarını okumuyoruz).
    static func onScreenWindows() -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap(parse)
    }

    private static func parse(_ d: [String: Any]) -> WindowInfo? {
        guard let id = (d[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let pid = (d[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let layer = (d[kCGWindowLayer as String] as? NSNumber)?.intValue,
              let boundsDict = d[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
        else { return nil }
        let alpha = (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
        let owner = d[kCGWindowOwnerName as String] as? String ?? "?"
        return WindowInfo(id: id, pid: pid, owner: owner, layer: layer, alpha: alpha, bounds: bounds)
    }

    /// Fare konumu: sol üst köşe orijinli global koordinat (CGWindowList ile aynı sistem).
    static func mouseLocation() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    /// Cocoa ekran koordinatını (sol alt orijin, `NSEvent.mouseLocation`) CGWindowList'in
    /// sol üst orijinli global koordinatına çevirir. İki sistem de ana ekranı (menü çubuklu
    /// ekran) temel alır; yalnız y ekseni ters.
    static func cgPoint(fromCocoa p: NSPoint) -> CGPoint {
        CGPoint(x: p.x, y: CGDisplayBounds(CGMainDisplayID()).height - p.y)
    }

    /// Noktanın altındaki, kurallara göre ilk anlamlı pencere.
    static func hit(at point: CGPoint, in windows: [WindowInfo], frontmostPID: pid_t?) -> HitResult {
        // Mission Control'de pencereler küçülüp yer değiştirir: hiçbirine odaklanma.
        if let overlay = missionControl(windows) { return .blocked(overlay) }
        for w in windows where w.bounds.contains(point) {
            // Bildirim Merkezi'nin penceresi tüm ekranı kaplar: yalnız balonların ya da
            // açık panelin üstünde engel sayılır, saydam kısmında altına bakılır.
            if w.alpha > 0.01, NotificationCenterPanel.owns(w) {
                if let region = NotificationCenterPanel.region(of: w), region.contains(point) { return .blocked(w) }
                continue
            }
            // Dock'un penceresi de tüm ekranı kaplar: yalnız çubuğun üstünde engel sayılır.
            if w.alpha > 0.01, DockPanel.owns(w) {
                if DockPanel.area(of: w).contains(point) { return .blocked(w) }
                continue
            }
            switch role(of: w, frontmostPID: frontmostPID) {
            case .candidate: return .window(w)
            case .blocker: return .blocked(w)
            case .passThrough: continue
            }
        }
        return .nothing
    }

    /// Mission Control / App Exposé açık mı? macOS 27'de bunları Dock değil WindowManager çizer:
    /// açıkken bir ekranı tam kaplayan, 19. (açılıp kapanırken 18.) katmanda bir penceresi olur.
    /// WindowManager'ın öbür pencereleri (pencere döşeme, Sahne Yöneticisi) buna takılmamalı:
    /// sürekli açık kalan biri uygulamayı her yerde durdururdu.
    static func missionControl(_ windows: [WindowInfo]) -> WindowInfo? {
        windows.first { w in
            w.owner == "WindowManager" && (18...19).contains(w.layer) && w.alpha > 0.01
                && coversDisplay(w.bounds)
        }
    }

    /// Bu alan ekranlardan birini tam kaplıyor mu?
    static func coversDisplay(_ r: CGRect, displays: [CGRect] = displayBounds()) -> Bool {
        displays.contains { d in
            abs(r.minX - d.minX) < 2 && abs(r.minY - d.minY) < 2
                && abs(r.width - d.width) < 2 && abs(r.height - d.height) < 2
        }
    }

    /// Ekranların yerleri (CGWindowList ile aynı koordinat sistemi).
    static func displayBounds() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    /// Odak başka yere geçince kapanan başlatıcı panelleri.
    static let launcherOwners: Set<String> = ["Spotlight", "Raycast", "Alfred", "LaunchBar"]

    /// Ekranda açık bir Spotlight / Raycast / Alfred paneli varsa onu döndürür.
    static func openLauncherPanel(_ windows: [WindowInfo]) -> WindowInfo? {
        windows.first { w in
            launcherOwners.contains(w.owner) && w.layer > 0
                && w.layer != mainMenuLayer && w.layer != statusLayer
                && w.alpha > 0.01 && w.bounds.width >= 200 && w.bounds.height >= 40
        }
    }

    /// Ekranda açık bir menü (menü çubuğu menüsü, sağ tık menüsü) var mı?
    static func isMenuOpen(_ windows: [WindowInfo]) -> Bool {
        windows.contains { $0.layer == popUpMenuLayer && $0.alpha > 0.01 }
    }
}
