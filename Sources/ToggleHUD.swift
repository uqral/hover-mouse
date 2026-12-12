import AppKit

/// ⌃⌥F ile açıp kapatınca ekranda kısa süre görünen bildirim (ses/parlaklık HUD'ı gibi).
/// Odağı çalmaz (etkinleştirmeyen panel), fareyi yakalamaz, tüm masaüstlerinde ve
/// tam ekran uygulamaların üstünde görünür. İmlecin bulunduğu ekranda, alt ortada çıkar.
final class ToggleHUD {
    private var panel: NSPanel?
    private var iconView: NSImageView!
    private var label: NSTextField!
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    private let size = NSSize(width: 200, height: 160)
    private let visibleSeconds: TimeInterval = 1.0

    func show(enabled: Bool) {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let symbol = enabled ? "cursorarrow.rays" : "cursorarrow"
        let config = NSImage.SymbolConfiguration(pointSize: 56, weight: .regular)
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        label.stringValue = enabled ? "Hover Mouse açık" : "Hover Mouse kapalı"

        position(panel)

        hideWork?.cancel()
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }

        generation += 1
        let shown = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                // Sönerken yeniden gösterildiyse kapatma.
                guard let self, self.generation == shown else { return }
                self.panel?.orderOut(nil)
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + visibleSeconds, execute: work)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 18
        background.layer?.masksToBounds = true

        iconView = NSImageView()
        iconView.contentTintColor = .labelColor
        iconView.imageScaling = .scaleProportionallyUpOrDown

        label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center

        let stack = NSStackView(views: [iconView, label])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            iconView.heightAnchor.constraint(equalToConstant: 64),
            iconView.widthAnchor.constraint(equalToConstant: 80),
        ])

        panel.contentView = background
        return panel
    }

    /// İmlecin bulunduğu ekranın alt ortasına yerleştirir.
    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let origin = NSPoint(x: frame.midX - size.width / 2,
                             y: frame.minY + frame.height * 0.14)
        panel.setFrameOrigin(origin)
    }
}
