import AppKit

/// Menünün içinde duran gecikme kaydırıcısı: başlık, anlık değer ve kaydırıcı.
/// Kaydırıcı karesel ölçeklidir: küçük değerlerde (ör. 30, 74 ms) hassas, büyüklerde kaba.
final class DelayMenuView: NSView {
    /// (milisaniye, sürükleme bitti mi)
    var onChange: ((Int, Bool) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "Durduktan sonra bekleme")
    private let valueLabel = NSTextField(labelWithString: "")
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)

    init(ms: Int) {
        super.init(frame: NSRect(x: 0, y: 0, width: 270, height: 54))

        titleLabel.font = .menuFont(ofSize: 0)
        titleLabel.textColor = .labelColor
        titleLabel.frame = NSRect(x: 20, y: 30, width: 170, height: 18)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        valueLabel.textColor = .labelColor
        valueLabel.alignment = .right
        valueLabel.frame = NSRect(x: 176, y: 30, width: 78, height: 18)

        slider.frame = NSRect(x: 18, y: 6, width: 236, height: 22)
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderMoved)

        addSubview(titleLabel)
        addSubview(valueLabel)
        addSubview(slider)
        set(ms: ms)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmıyor") }

    func set(ms: Int) {
        slider.doubleValue = AppSettings.sliderPosition(for: ms)
        valueLabel.stringValue = "\(ms) ms"
    }

    @objc private func sliderMoved() {
        let ms = AppSettings.delay(forSliderPosition: slider.doubleValue)
        valueLabel.stringValue = "\(ms) ms"
        onChange?(ms, NSApp.currentEvent?.type == .leftMouseUp)
    }
}
