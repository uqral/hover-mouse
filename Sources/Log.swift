import Foundation
import os

/// Basit günlük: hem Console'a (os_log) hem ~/Library/Logs/HoverMouse.log dosyasına yazar.
enum Log {
    private static let logger = Logger(subsystem: "com.hovermouse.HoverMouse", category: "main")
    private static let queue = DispatchQueue(label: "hovermouse.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static let fileURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/HoverMouse.log")

    /// Dosya bu boyutu geçince bir önceki günlük `HoverMouse.old.log` olur, yenisi başlar.
    private static let maxSize: UInt64 = 1_000_000
    static let oldFileURL: URL = fileURL.deletingLastPathComponent().appendingPathComponent("HoverMouse.old.log")

    /// Uygulama açılışında çağrılır: dosya sınırı geçtiyse döndürür.
    static func start() {
        queue.async {
            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?
                .uint64Value ?? 0
            if size > maxSize { rotate() }
        }
    }

    /// `queue` üzerinde çağrılır.
    private static func rotate() {
        try? FileManager.default.removeItem(at: oldFileURL)
        try? FileManager.default.moveItem(at: fileURL, to: oldFileURL)
    }

    static func info(_ message: String) {
        let now = Date()
        logger.info("\(message, privacy: .public)")
        queue.async {
            let line = "\(formatter.string(from: now)) \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                // Uygulama haftalarca açık kalabilir: sınır yalnız açılışta değil, yazarken de denetlenir.
                let size = (try? handle.seekToEnd()) ?? 0
                try? handle.write(contentsOf: data)
                try? handle.close()
                if size > maxSize { rotate() }
            } else {
                try? data.write(to: fileURL)
            }
        }
    }
}
