import AppKit
import Carbon.HIToolbox

/// Aç/kapa kısayolu: Carbon sanal tuş kodu + Carbon değiştirici bitleri (cmdKey, optionKey…).
/// Bu biçim doğrudan RegisterEventHotKey'e verilir ve UserDefaults'ta iki tamsayı olarak saklanır.
struct KeyShortcut: Equatable {
    let keyCode: Int
    let modifiers: Int

    /// ⌃⌥F
    static let defaultToggle = KeyShortcut(keyCode: kVK_ANSI_F, modifiers: controlKey | optionKey)

    private static let modifierMask = cmdKey | shiftKey | optionKey | controlKey

    init(keyCode: Int, modifiers: Int) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.modifierMask
    }

    // MARK: - Değiştiriciler

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> Int {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.shift) { result |= shiftKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        return result
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & cmdKey != 0 { flags.insert(.command) }
        if modifiers & shiftKey != 0 { flags.insert(.shift) }
        if modifiers & optionKey != 0 { flags.insert(.option) }
        if modifiers & controlKey != 0 { flags.insert(.control) }
        return flags
    }

    /// macOS'un alışılmış sırası: ⌃⌥⇧⌘
    static func modifierSymbols(_ modifiers: Int) -> String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s
    }

    // MARK: - Geçerlilik

    /// Tek başına bir harf ya da yalnızca ⇧ ile basılan tuş, yazarken sürekli tetiklenirdi.
    /// Bu yüzden ⌘, ⌃ veya ⌥'den biri gerekir; F tuşları değiştiricisiz de kabul edilir.
    var isValid: Bool {
        modifiers & (cmdKey | optionKey | controlKey) != 0 || Self.functionKeys[keyCode] != nil
    }

    // MARK: - Görünen ad

    var displayString: String { Self.modifierSymbols(modifiers) + keyName }

    var keyName: String {
        if let name = Self.functionKeys[keyCode] { return name }
        if let name = Self.specialKeys[keyCode] { return name }
        if let char = Self.character(for: keyCode) {
            return char.uppercased(with: Locale.current)
        }
        return "#\(keyCode)"
    }

    /// Menüde "Etkin" öğesinin sağında gösterilecek tuş. Gösterilemiyorsa nil.
    var menuKeyEquivalent: String? {
        if let fIndex = Self.functionKeyOrder.firstIndex(of: keyCode) {
            return String(Character(UnicodeScalar(NSF1FunctionKey + fIndex)!))
        }
        if let scalar = Self.menuSpecialKeys[keyCode] {
            return String(Character(UnicodeScalar(scalar)!))
        }
        if Self.specialKeys[keyCode] != nil { return nil }
        return Self.character(for: keyCode)?.lowercased()
    }

    /// Tuş kodunu geçerli klavye düzenine göre karaktere çevirir (Türkçe Q'da ör. "ı", "ş").
    private static func character(for keyCode: Int) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawLayout = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(rawLayout).takeUnretainedValue() as Data

        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                                  UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                  &deadKeyState, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: length)
        return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s
    }

    private static let functionKeyOrder = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    private static let functionKeys: [Int: String] = Dictionary(
        uniqueKeysWithValues: functionKeyOrder.enumerated().map { ($0.element, "F\($0.offset + 1)") })

    private static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "Boşluk",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    private static let menuSpecialKeys: [Int: Int] = [
        kVK_Return: 0x0D, kVK_Tab: 0x09, kVK_Space: 0x20, kVK_Delete: 0x08, kVK_Escape: 0x1B,
        kVK_ForwardDelete: NSDeleteFunctionKey,
        kVK_LeftArrow: NSLeftArrowFunctionKey, kVK_RightArrow: NSRightArrowFunctionKey,
        kVK_UpArrow: NSUpArrowFunctionKey, kVK_DownArrow: NSDownArrowFunctionKey,
        kVK_Home: NSHomeFunctionKey, kVK_End: NSEndFunctionKey,
        kVK_PageUp: NSPageUpFunctionKey, kVK_PageDown: NSPageDownFunctionKey,
    ]
}
