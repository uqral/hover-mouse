import AppKit

// Tanı modu: imlecin altındaki pencereleri yazdırıp çıkar. İzin gerektirmez.
//   HoverMouse --probe        → imlecin altındakiler
//   HoverMouse --probe --all  → ekrandaki tüm pencereler
if CommandLine.arguments.contains("--probe") {
    Probe.run(listAll: CommandLine.arguments.contains("--all"))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)  // Dock'ta görünmez, yalnız menü çubuğunda
app.run()
