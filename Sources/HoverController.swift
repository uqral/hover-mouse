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
            updateMonitors()  // açılırken imlecin altındaki pencereyi başlangıç olarak kaydeder
            Log.info(enabled ? "Etkinleştirildi" : "Kapatıldı")
        }
    }

    /// `start()` çağrıldı mı (Erişilebilirlik izni geldikten sonra).
    private var running = false

    private var delay: TimeInterval { Double(settings.delayMs) / 1000 }

    private var monitors: [Any] = []
    /// Farenin en son durduğu yerdeki pencere (pencere değilse 0).
    /// Odak yalnız fare bundan farklı bir pencerede durunca değişir.
    private var settledKey: CGWindowID = 0
    /// ⌥ basılı olduğu için atlanan pencere: ⌥ bırakılıp fare biraz oynatılınca odak ona geçebilsin.
    private var skippedKey: CGWindowID = 0
    /// Sayacın dolacağı an (CACurrentMediaTime). nil: bekleyen sayaç yok.
    /// Her harekette yalnız bu sayı güncellenir; tek bir zamanlayıcı yeniden kullanılır.
    private var deadline: CFTimeInterval?
    /// Zamanlayıcı kurulu mu? Kuruluyken yeni hareket onu yeniden kurmaz: zamanlayıcı
    /// dolunca `deadline` henüz gelmediyse kalan süre için kendini yeniden kurar.
    private var timerArmed = false
    private lazy var timer: DispatchSourceTimer = {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.setEventHandler { [weak self] in self?.timerFired() }
        t.resume()
        return t
    }()
    /// Sayacın başladığı nokta. Bundan küçük oynamalar (touchpad titremesi) hareket sayılmaz.
    private var anchor: CGPoint?
    private let jitterTolerance: CGFloat = 4
    /// `anchor`'ın konduğu an.
    private var anchorTime: CFTimeInterval = 0
    /// Trackpad'de parmak dururken ya da kalkarken imleç birkaç piksel yavaşça kayar. Eskiden
    /// her kayma sayacı baştan başlatıyor, odak geç geliyordu. Titreme sınırını bundan yavaş
    /// (piksel/sn) geçen hareket "sürünme" sayılır: sayacı uzatmaz, yalnız başlangıç noktasını taşır.
    private let creepSpeed: Double = 60
    /// Bu bekleyişte sürünme sayılan son hareketin anı ve sayacın son gerçekten uzatıldığı an
    /// (günlükte ne kadar erken odaklandığımızı göstermek için).
    private var lastCreep: CFTimeInterval = 0
    private var lastExtend: CFTimeInterval = 0
    /// Son fare konumu.
    private var lastPoint: CGPoint?
    /// Bu hareket başlamadan önce farenin durduğu yer.
    private var restPoint: CGPoint?
    /// Son duruşta Dock okunamadı: `restPoint` daha karşılaştırılmadı, yeni hareket onu değiştirmesin.
    private var restPending = false
    /// Fare son olarak Dock çubuğunda durduysa çubuğun o anki (simgeler büyümüşken) alanı.
    private var dockBar: CGRect?
    /// Bu hareketin başladığı an (yazarken koruma için).
    private var movementStart: CFTimeInterval = 0

    func start() {
        guard !running else { return }
        running = true
        updateMonitors()
    }

    /// Dinleyiciler yalnız etkinken kurulu: kapalıyken uygulamaya hiç fare olayı gelmez (sıfır yük).
    private func updateMonitors() {
        if running && enabled {
            installMonitors()
        } else if !monitors.isEmpty {
            for m in monitors { NSEvent.removeMonitor(m) }
            monitors.removeAll()
            Log.info("Fare izleme durdu")
        }
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        dockBar = nil
        record(hit(at: WindowHitTester.mouseLocation()).key)
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] event in
            // event.cgEvent her olayda yeni bir CGEvent kopyası üretir; konumu doğrudan okuyoruz.
            self?.mouseMoved(to: WindowHitTester.cgPoint(fromCocoa: NSEvent.mouseLocation))
        }) { monitors.append(m) }
        // Kullanıcı kendisi tıklarsa bekleyen odaklamayı iptal et (tıklama zaten odaklar).
        // Bırakma da iptal eder: sürüklemenin sonu "fare durdu" sayılmaz. Bırakınca açılan
        // pencereler (ör. Shottr'ın alıntı penceresi) bir sonraki harekette yeni başlangıç olur.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                             .leftMouseUp, .rightMouseUp, .otherMouseUp]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.cancelPending()
        }) { monitors.append(m) }
        // Genel dinleyiciler yalnız başka uygulamalara giden olayları görür. Ayarlar penceresi
        // öndeyken fare olayları bize gelir; onları da yerel dinleyicilerle izliyoruz.
        if let m = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.mouseMoved(to: WindowHitTester.cgPoint(fromCocoa: NSEvent.mouseLocation))
            return event
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            self?.cancelPending()
            return event
        }) { monitors.append(m) }
        Log.info("Fare izleme başladı (\(monitors.count) dinleyici)")
    }

    // MARK: - Fare hareketi

    /// Her harekette sayaç baştan başlar; yani sayaç ancak fare durunca dolabilir.
    /// Bu fonksiyon fare hareket ettikçe saniyede yüzlerce kez çağrılır: içinde bellek ayırma,
    /// pencere listesi ya da günlük yazımı olmamalı.
    private func mouseMoved(to point: CGPoint) {
        guard enabled else { return }
        let now = CACurrentMediaTime()
        if deadline == nil {
            // Fare duruyordu ve şimdi hareket etmeye başladı.
            movementStart = now
            if !restPending { restPoint = lastPoint ?? point }
            restPending = false
        }
        lastPoint = point
        if deadline != nil, let anchor {
            let distance = Double(hypot(point.x - anchor.x, point.y - anchor.y))
            if distance < Double(jitterTolerance) {
                return  // titreme: sayaç devam etsin
            }
            if distance < Double(jitterTolerance) * 3,
               distance / max(now - anchorTime, 0.001) < creepSpeed {
                // sürünme: sayaç devam etsin, kayma birikip sonradan sayacı sıfırlamasın
                self.anchor = point
                anchorTime = now
                lastCreep = now
                return
            }
        } else {
            lastCreep = 0
        }
        anchor = point
        anchorTime = now
        lastExtend = now
        deadline = now + delay
        if !timerArmed { arm(after: delay) }
    }

    private func arm(after seconds: TimeInterval) {
        timerArmed = true
        timer.schedule(deadline: .now() + max(seconds, 0), leeway: .milliseconds(5))
    }

    private func timerFired() {
        timerArmed = false
        guard let deadline else { return }  // iptal edildi
        let remaining = deadline - CACurrentMediaTime()
        if remaining > 0.002 {
            arm(after: remaining)  // fare bu arada yine kıpırdadı: kalan süre kadar bekle
            return
        }
        settled()
    }

    /// Farenin bu hareketten önce durduğu yerdeki pencere değiştiyse orası yeni başlangıç sayılır.
    /// Örnekler: Shottr'ın alıntı penceresi açıldı, imlecin altındaki pencere kapandı, ⌘Tab,
    /// masaüstü değişti. Böylece fareyi biraz oynatmak odağı geri almaz; odak ancak fare gerçekten
    /// başka bir pencereye gidip durunca değişir. Kontrol fare durunca yapılır: hareket başladığı
    /// anda ekranda geçici bir kaplama (Shottr'ın seçim katmanı) olabilir.
    private func rebaseIfChanged(windows: [WindowInfo], frontmostPID: pid_t?) {
        guard let restPoint else { return }
        self.restPoint = nil
        // Fare Dock'tan geliyor. Simgeler küçülünce (ya da Dock gizlenince) o noktaya arkadaki pencere
        // denk gelir; değişen Dock'tur, pencere değil. Arkadaki pencereye geçince odak gelsin.
        if let dockBar, dockBar.contains(restPoint) { return }
        let current = WindowHitTester.hit(at: restPoint, in: windows, frontmostPID: frontmostPID)
        if dockArea(at: current) == .unreadable { return }
        guard current.key != settledKey else { return }
        if skippedKey != 0 && current.key == skippedKey { return }
        Log.info("Fare dururken pencere değişti → yeni başlangıç: \(current)")
        record(current.key)
    }

    private func record(_ key: CGWindowID) {
        settledKey = key
        skippedKey = 0
    }

    /// Zamanlayıcı kurulu kalabilir; dolduğunda `deadline` nil olduğu için hiçbir şey yapmaz.
    private func cancelPending() {
        deadline = nil
        anchor = nil
        restPending = false
    }

    /// Dock'un penceresine takıldıysa Dock'un o anki alanı (az önce okundu, önbellekten gelir).
    private func dockArea(at hit: HitResult) -> DockPanel.Area? {
        guard case .blocked(let w) = hit, DockPanel.owns(w) else { return nil }
        return DockPanel.area(of: w)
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

    /// Sürünme yüzünden sayaç uzatılmadıysa, eski kurala göre odağın ne kadar geç geleceği.
    private func creepNote() -> String {
        guard lastCreep > lastExtend else { return "" }
        return ", sürünme yok sayıldı: \(Int((lastCreep - lastExtend) * 1000)) ms erken"
    }

    /// Bildirim Merkezi ekrandayken yine de odaklandıysak, ölçülen alanı günlüğe yazar.
    private func notificationNote(_ windows: [WindowInfo]) -> String {
        guard let w = windows.first(where: NotificationCenterPanel.owns) else { return "" }
        let area = NotificationCenterPanel.region(of: w).map {
            "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))"
        } ?? "okunamadı"
        return ", Bildirim Merkezi alanı: \(area)"
    }

    // MARK: - Fare durdu

    private func settled() {
        deadline = nil
        anchor = nil
        guard enabled else { return }

        let windows = WindowHitTester.onScreenWindows()
        guard let point = WindowHitTester.mouseLocation() else { return }
        lastPoint = point
        let frontApp = NSWorkspace.shared.frontmostApplication
        let hit = WindowHitTester.hit(at: point, in: windows, frontmostPID: frontApp?.processIdentifier)
        let dock = dockArea(at: hit)
        if dock == .unreadable {
            // Altında ne olduğunu bilmiyoruz: durulan yeri kaydetme, fare oynayınca yeniden bak.
            restPending = restPoint != nil
            Log.info("Durdu: Dock yanıt vermedi → odak değiştirilmedi, fare oynayınca yeniden bakılacak")
            return
        }
        rebaseIfChanged(windows: windows, frontmostPID: frontApp?.processIdentifier)
        if case .bar(let r)? = dock { dockBar = r } else { dockBar = nil }

        // Sürükleme / seçim sırasında odak değiştirme; ama durduğu yeri kaydet ki
        // bırakınca odak atlamasın.
        if NSEvent.pressedMouseButtons != 0 {
            record(hit.key)
            return
        }

        // Fare yine aynı pencerede durduysa bir şey yapma.
        guard hit.key != settledKey else { return }

        guard case .window(let target) = hit else {
            record(hit.key)  // menü çubuğu, Dock, Bildirim Merkezi, masaüstü
            if case .blocked(let w) = hit, NotificationCenterPanel.owns(w) {
                Log.info("Durdu: Bildirim Merkezi → odak değiştirilmedi")
            }
            if let dock { Log.info("Durdu: Dock → odak değiştirilmedi (alan: \(dock))") }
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
        if settings.isExcluded(frontApp?.bundleIdentifier) {
            Log.info("Durdu: \(target.owner) → atlandı: öndeki uygulama (\(frontApp?.localizedName ?? "?")) hariç tutuluyor")
            return
        }
        if settings.isExcluded(NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier) {
            Log.info("Durdu: \(target.owner) → atlandı: bu uygulama hariç tutuluyor")
            return
        }

        let note = "Durdu: \(target.owner) #\(target.id) (\(settings.delayMs) ms hareketsiz\(creepNote())\(notificationNote(windows)))"
        if target.pid == ProcessInfo.processInfo.processIdentifier {  // ayarlar penceremiz
            Focuser.focusOwnWindow(target, method: settings.method, note: note)
            return
        }

        guard AXIsProcessTrusted() else {
            Log.info("Durdu: \(target.owner) → atlandı: Erişilebilirlik izni yok")
            return
        }
        Focuser.focusIfNeeded(target, method: settings.method, note: note)
    }
}
