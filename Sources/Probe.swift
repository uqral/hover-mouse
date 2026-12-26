import AppKit
import ApplicationServices
import QuartzCore

/// Komut satırından tanı: pencere tespitinin doğru çalışıp çalışmadığını gösterir.
enum Probe {
    static func run(listAll: Bool) {
        let windows = WindowHitTester.onScreenWindows()
        guard let point = WindowHitTester.mouseLocation() else {
            print("Fare konumu alınamadı.")
            return
        }
        print("Fare: \(Int(point.x)),\(Int(point.y))   ekrandaki pencere: \(windows.count)")
        print("Erişilebilirlik izni: \(AXIsProcessTrusted() ? "var" : "yok")")
        print("Açık menü: \(WindowHitTester.isMenuOpen(windows) ? "var" : "yok")")
        print("Özel API'ler: \(PrivateAPI.summary)")
        let front = WindowHitTester.frontmostPID()
        let frontName = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        print("Öndeki uygulama: \(frontName) [\(front.map(String.init) ?? "?")]")
        print("")
        let shown = listAll ? windows : windows.filter { $0.bounds.contains(point) }
        print(listAll ? "Ekrandaki tüm pencereler (önden arkaya):" : "İmlecin altındaki pencereler (önden arkaya):")
        for w in shown {
            let role = WindowHitTester.role(of: w, frontmostPID: front)
            print("  \(w) alpha=\(String(format: "%.2f", w.alpha))  → \(role)")
        }
        for w in windows where NotificationCenterPanel.owns(w) {
            print("")
            print("Bildirim Merkezi alanı: \(NotificationCenterPanel.region(of: w).map { "\($0)" } ?? "yok")")
        }
        for w in windows where DockPanel.owns(w) {
            print("")
            let start = CACurrentMediaTime()
            let area = DockPanel.area(of: w)
            print("Dock alanı (#\(w.id)): \(area)  [\(String(format: "%.1f", (CACurrentMediaTime() - start) * 1000)) ms]")
            if listAll { DockPanel.dump(pid: w.pid) }
        }
        print("")
        print("Sonuç → \(WindowHitTester.hit(at: point, in: windows, frontmostPID: front))")
    }
}
