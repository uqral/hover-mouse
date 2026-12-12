import AppKit
import QuartzCore

/// Fareyi izler. Fare hareket ederken hiçbir şey yapmaz; durduktan sonra bekleme süresi kadar
/// kıpırdamazsa ve altındaki pencere en son durduğu yerden farklıysa odağı oraya geçirir.
/// Bu sınıf ana iş parçacığında çalışır; Erişilebilirlik çağrıları `Focuser.queue`'da yapılır.
final class HoverController {
    private let settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
    }

    var enabled = false {
        didSet {
            guard enabled != oldValue else { return }
            cancelPending()
            if enabled { record(hit(at: WindowHitTester.mouseLocation()).key) }
            Log.info(enabled ? "Etkinleştirildi" : "Kapatıldı")
        }
    }

    private var delay: TimeInterval { Double(settings.delayMs) / 1000 }

    private var monitors: [Any] = []
    /// Farenin en son durduğu yerdeki pencere (pencere değilse 0).
    /// Odak yalnız fare bundan farklı bir pencerede durunca değişir.
    private var settledKey: CGWindowID = 0
    /// ⌥ basılı olduğu için atlanan pencere: ⌥ bırakılıp fare biraz oynatılınca odak ona geçebilsin.
    private var skippedKey: CGWindowID = 0
    private var pending: DispatchWorkItem?
    /// Sayacın başladığı nokta. Bundan küçük oynamalar (touchpad titremesi) hareket sayılmaz.
    private var anchor: CGPoint?
    private let jitterTolerance: CGFloat = 3
    /// Son fare konumu.
    private var lastPoint: CGPoint?
    /// Bu hareket başlamadan önce farenin durduğu yer.
    private var restPoint: CGPoint?
    /// Bu hareketin başladığı an (yazarken koruma için).
    private var movementStart: CFTimeInterval = 0

    func start() {
        guard monitors.isEmpty else { return }
        record(hit(at: WindowHitTester.mouseLocation()).key)
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.mouseMoved(to: event.cgEvent?.location)
        }) { monitors.append(m) }
        // Kullanıcı kendisi tıklarsa bekleyen odaklamayı iptal et (tıklama zaten odaklar).
        // Bırakma da iptal eder: sürüklemenin sonu "fare durdu" sayılmaz. Bırakınca açılan
        // pencereler (ör. Shottr'ın alıntı penceresi) bir sonraki harekette yeni başlangıç olur.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                             .leftMouseUp, .rightMouseUp, .otherMouseUp]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.cancelPending()
        }) { monitors.append(m) }
        Log.info("Fare izleme başladı (\(monitors.count) dinleyici)")
    }

    // MARK: - Fare hareketi

    /// Her harekette sayaç baştan başlar; yani sayaç ancak fare durunca dolabilir.
    private func mouseMoved(to location: CGPoint?) {
        guard enabled, let point = location ?? WindowHitTester.mouseLocation() else { return }
        if pending == nil {
            // Fare duruyordu ve şimdi hareket etmeye başladı.
            movementStart = CACurrentMediaTime()
            restPoint = lastPoint ?? point
        }
        lastPoint = point
        if pending != nil, let anchor, hypot(point.x - anchor.x, point.y - anchor.y) < jitterTolerance {
            return  // titreme: sayaç devam etsin
        }
        anchor = point
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.settled() }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Farenin bu hareketten önce durduğu yerdeki pencere değiştiyse orası yeni başlangıç sayılır.
    /// Örnekler: Shottr'ın alıntı penceresi açıldı, imlecin altındaki pencere kapandı, ⌘Tab,
    /// masaüstü değişti. Böylece fareyi biraz oynatmak odağı geri almaz; odak ancak fare gerçekten
    /// başka bir pencereye gidip durunca değişir. Kontrol fare durunca yapılır: hareket başladığı
    /// anda ekranda geçici bir kaplama (Shottr'ın seçim katmanı) olabilir.
    private func rebaseIfChanged(windows: [WindowInfo], frontmostPID: pid_t?) {
        guard let restPoint else { return }
        self.restPoint = nil
        let current = WindowHitTester.hit(at: restPoint, in: windows, frontmostPID: frontmostPID)
        guard current.key != settledKey else { return }
        if skippedKey != 0 && current.key == skippedKey { return }
        Log.info("Fare dururken pencere değişti → yeni başlangıç: \(current)")
        record(current.key)
    }

    private func record(_ key: CGWindowID) {
        settledKey = key
        skippedKey = 0
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
        anchor = nil
    }

    private func hit(at point: CGPoint?) -> HitResult {
        guard let point else { return .nothing }
        return WindowHitTester.hit(at: point, in: WindowHitTester.onScreenWindows(),
                                   frontmostPID: WindowHitTester.frontmostPID())
    }

    /// Bu hareketten hemen önce ya da hareket sırasında tuşa basıldı mı?
    private func typedRecently() -> Bool {
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let sinceMovementStart = CACurrentMediaTime() - movementStart
        return sinceKey < sinceMovementStart + Double(settings.typingGuardMs) / 1000
    }

    // MARK: - Fare durdu

    private func settled() {
        pending = nil
        anchor = nil
        guard enabled else { return }

        let windows = WindowHitTester.onScreenWindows()
        guard let point = WindowHitTester.mouseLocation() else { return }
        lastPoint = point
        let frontApp = NSWorkspace.shared.frontmostApplication
        let hit = WindowHitTester.hit(at: point, in: windows, frontmostPID: frontApp?.processIdentifier)
        rebaseIfChanged(windows: windows, frontmostPID: frontApp?.processIdentifier)

        // Sürükleme / seçim sırasında odak değiştirme; ama durduğu yeri kaydet ki
        // bırakınca odak atlamasın.
        if NSEvent.pressedMouseButtons != 0 {
            record(hit.key)
            return
        }

        // Fare yine aynı pencerede durduysa bir şey yapma.
        guard hit.key != settledKey else { return }

        guard case .window(let target) = hit else {
            record(hit.key)  // menü çubuğu, Dock, masaüstü
            return
        }

        // ⌥: durulan yeri kaydetmiyoruz; ⌥ bırakılınca fareyi biraz oynatmak odağı geçirsin.
        if settings.pauseWithOption && NSEvent.modifierFlags.contains(.option) {
            skippedKey = target.id
            Log.info("Durdu: \(target.owner) #\(target.id) → atlandı: ⌥ basılı")
            return
        }

        // Aşağıdakilerde durulan yer kaydedilir: odak ancak fare başka bir pencereye gidince değişir.
        if WindowHitTester.isMenuOpen(windows) {
            record(target.id)
            Log.info("Durdu: \(target.owner) #\(target.id) → atlandı: açık bir menü var")
            return
        }
        if settings.protectLaunchers, let panel = WindowHitTester.openLauncherPanel(windows) {
            record(target.id)
            Log.info("Durdu: \(target.owner) #\(target.id) → atlandı: \(panel.owner) paneli açık")
            return
        }
        if settings.typingGuard && typedRecently() {
            record(target.id)
            Log.info("Durdu: \(target.owner) #\(target.id) → atlandı: yazıyorsun")
            return
        }

        record(target.id)
        if target.pid == ProcessInfo.processInfo.processIdentifier { return }  // kendi pencerelerimiz

        if settings.isExcluded(frontApp?.bundleIdentifier) {
            Log.info("Durdu: \(target.owner) → atlandı: öndeki uygulama (\(frontApp?.localizedName ?? "?")) hariç tutuluyor")
            return
        }
        if settings.isExcluded(NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier) {
            Log.info("Durdu: \(target.owner) → atlandı: bu uygulama hariç tutuluyor")
            return
        }

        guard AXIsProcessTrusted() else {
            Log.info("Durdu: \(target.owner) → atlandı: Erişilebilirlik izni yok")
            return
        }
        Focuser.focusIfNeeded(target, method: settings.method,
                              note: "Durdu: \(target.owner) #\(target.id) (\(settings.delayMs) ms hareketsiz)")
    }
}
