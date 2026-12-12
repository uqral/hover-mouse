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

    /// Uygulama açılışında çağrılır: dosya 1 MB'ı geçtiyse sıfırlar.
    static func start() {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
        if size > 1_000_000 { try? FileManager.default.removeItem(at: fileURL) }
    }

    static func info(_ message: String) {
        let now = Date()
        logger.info("\(message, privacy: .public)")
        queue.async {
            let line = "\(formatter.string(from: now)) \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: fileURL)
            }
        }
    }
}
