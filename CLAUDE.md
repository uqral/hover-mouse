# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

**Hover Mouse**: a macOS menu bar app (AppKit + a SwiftUI settings window) that gives "focus follows mouse" with a delay. When the pointer *stops* over a different window and stays still for `delayMs`, that window is raised and focused, as if it had been clicked. No synthetic click is sent. Target: Apple Silicon, macOS 14+ (developed on macOS 27.2). The app is for personal use: it is unsandboxed and not for the App Store.

The user works in Turkish. UI strings, log messages and code comments are Turkish; keep them that way.

## Build and run

There is no Xcode, only the Command Line Tools. There is no SwiftPM package either: `build.sh` calls `swiftc` directly on `Sources/*.swift` and assembles the `.app` bundle by hand. There are no tests and no linter.

```bash
./build.sh                      # compile + sign → ~/Library/Caches/HoverMouse/build/Hover Mouse.app
./build.sh install              # (= run) also copies to /Applications/Hover Mouse.app, kills and relaunches it
./build.sh probe [--all]        # print what the hit-tester sees under the cursor (needs no permission)
./build.sh release              # publish a GitHub release (zip + .sha256) of the version in Resources/Info.plist
./scripts/create-signing-cert.sh   # one-time: creates "Hover Mouse Local Signing" in the login keychain
./scripts/make-app-icon.sh [png]   # logo PNG → branding/app-icon-1024.png + Resources/AppIcon.icns
```

- Runtime log: `~/Library/Logs/HoverMouse.log` (rotated to `HoverMouse.old.log` past 1 MB, also while running). Every focus attempt logs each AX step and a `doğrulama: uygulama ✓/✗ pencere ✓/✗` verification line. Read it to judge behavior.
- Launch flag `--show-settings` opens the settings window at startup.
- The project lives in `~/Documents`, which iCloud Drive syncs. iCloud keeps adding `com.apple.FinderInfo` to bundles there, and `codesign` then fails with "detritus not allowed" (a `.nosync` folder does not help). So `build.sh` builds into `BUILD_DIR`, by default `~/Library/Caches/HoverMouse/build`, outside iCloud.
- Any file in `Sources/` is compiled into the app. Standalone tools go elsewhere, like `tools/make-icon.swift`.

### Working from Claude Code's Bash sandbox

- The `swiftc`/`xcrun` shims fail in the sandbox. For compile checks, call the toolchain directly with ad-hoc signing:
  `BUILD_DIR="$TMPDIR/hm-build" SWIFTC=/Library/Developer/CommandLineTools/usr/bin/swiftc SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX27.3.sdk SIGN_ID=- ./build.sh`
  (`BUILD_DIR` because the default build folder under `~/Library/Caches` is not writable from the sandbox).
- Do not install an ad-hoc-signed build. Run `./build.sh install` in the user's terminal, outside the sandbox. There it signs with the keychain certificate and can write to `/Applications`.
- The following do not work inside the sandbox:
  - WindowServer access: `probe` reports 0 windows.
  - `open`.
  - `sips` and `iconutil`, which need a temp dir under `/var/folders`.

## Git, releases and updates

- GitHub: `uqral/hover-mouse` (public). Commits use the repo-local GitHub noreply email; keep it that way.
- Run `gh` and `git push` in the user's terminal: the Bash sandbox blocks `.git` writes and GitHub TLS.
- Release flow: bump `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`, commit on `main`, then `./build.sh release` in the user's terminal. It refuses ad-hoc signing, other branches, a dirty tree and an existing tag.
- `Updater` (settings window → "Güncellemeleri kontrol et", or the menu item) reads `releases/latest`. If the version is newer, it downloads `Hover-Mouse-<v>.zip` and its `.sha256`, unzips with `ditto`, and checks the bundle id, the version and the designated requirement. Then it replaces `Bundle.main.bundleURL` and relaunches through a detached `sh` that waits for the old pid to exit.
- With the self-signed certificate, `SecStaticCodeCheckValidity` always fails with `CSSMERR_TP_NOT_TRUSTED`, even for a tampered copy, and `kSecCodeInfoCertificates` stays empty. So the updater compares designated-requirement strings (which carry the leaf-cert hash) instead of doing full validation.

## Signing and the Accessibility permission

The app needs only the Accessibility permission. In macOS 27 System Settings it is listed under "Device Control and Data Access".

- TCC ties the grant to the designated requirement: `identifier "com.hovermouse.HoverMouse" and certificate leaf = H"…"`.
- With ad-hoc signing, the grant breaks on every rebuild. The self-signed certificate keeps it across rebuilds.
- Changing the bundle id or the certificate means the user has to grant the permission again.
- `codesign --verify --strict` reports `CSSMERR_TP_NOT_TRUSTED`. This is expected and harmless.
- If the user removes the app from the list, relaunching it shows the system prompt, which adds it back.

## Architecture

The pieces below only make sense together:

- **`AppSettings`**: the single `ObservableObject`, persisted to `UserDefaults`.
  - Shared by the menu, the SwiftUI settings window and `HoverController`.
  - The delay is changed only through `setDelay`, which clamps it to 0–2000 ms.
  - The quadratic slider mapping (`sliderPosition`/`delay(forSliderPosition:)`) is shared by the AppKit `DelayMenuView` and SwiftUI's `DelayEditor`.
  - Also handles launch at login through `SMAppService.mainApp`.
- **`AppDelegate`**: the status item, the AX-trust prompt and polling, and the toggle `HotKey` (Carbon `RegisterEventHotKey`).
  - The toggle shortcut is a `KeyShortcut` (Carbon key code + Carbon modifier bits, default ⌃⌥F) stored in `AppSettings.toggleShortcut`. It needs ⌘, ⌃ or ⌥ unless it is an F key. The hot key is re-registered whenever `hotkeyEnabled`, `toggleShortcut` or `isRecordingShortcut` changes; while the settings window records a new shortcut, the old one is unregistered so pressing it reaches the recorder. A registration failure is shown in settings through `hotkeyError`.
  - The menu is rebuilt on every open in `menuNeedsUpdate`.
  - Combine sinks connect settings to the controller and the icon.
  - `@Published` emits *before* the value is set. Sinks must use the emitted value, not re-read the property.
  - Toggling with the shortcut (not the menu) also shows `ToggleHUD`: a borderless, non-activating `NSPanel` at `.statusBar` level that ignores the mouse and fades out after ~1 s, at the bottom centre of the screen under the cursor. As a high-layer window of a background app it is pass-through for the hit-tester.
- **`HoverController`**: the core timing logic.
  - Global `NSEvent` monitors listen for moves and drags. Local monitors do the same for our own events, because global ones miss them while the settings window is active (it sets `acceptsMouseMovedEvents`). They are installed only while enabled; when disabled the app gets no mouse events at all.
  - Every move pushes `deadline` forward; moves under 3 px from the anchor are treated as trackpad jitter and ignored. One reused `DispatchSourceTimer` fires at the old deadline and re-arms itself for the remainder, so the hot path allocates nothing (no per-event `DispatchWorkItem`/`asyncAfter`, no `event.cgEvent` copy). So `settled()` runs only after the mouse has been still for the delay. No hit-testing happens while the mouse is moving.
  - `settledKey` holds the window ID where the mouse last settled. Focus changes only when the mouse settles in a *different* window. This is why a ⌘Tab switch survives nudging the mouse.
  - `rebaseIfChanged`: when the mouse starts moving, its rest point is stored. At the next settle (not at movement start, when a transient overlay such as Shottr's full-screen selection layer may still be up), the window now under that rest point is compared with `settledKey`. If it differs, something changed without the mouse moving (Shottr's capture window, a closed window, ⌘Tab, a Space switch), so that window becomes the new `settledKey` and a nudge won't steal focus. Exception: a rest point inside `dockBar` (the bar as measured, magnified, at the last settle on the Dock) is skipped, because there it is the Dock that shrank or hid, not a window that changed.
  - Mouse-up cancels the pending timer like mouse-down does, so the end of a drag never counts as a settle.
  - The order of the skip rules in `settled()` matters:
    - mouse button held → record the settle spot, don't focus;
    - ⌥ held → skip *without* recording (kept in `skippedKey`, which `rebaseIfChanged` leaves alone), so a nudge after ⌥ is released still focuses;
    - menu open, a Spotlight/Raycast/Alfred panel on screen, or a key pressed within `typingGuardMs` before the movement started → skip and record;
    - then skip an excluded frontmost or target app. The settings window (our only layer-0 window) is focused through `Focuser.focusOwnWindow`: `NSApp.activate` + `makeKeyAndOrderFront` on the main thread, then SkyLight if macOS refused the activation. No AX on our own process.
  - The hit-test runs on the main thread. All AX work (the already-focused check, focusing, verification) runs on `Focuser.queue`.
- **`WindowHitTester`**: walks `CGWindowListCopyWindowInfo` from front to back, using top-left global coordinates from `CGEvent.location`. `role(of:)` sorts windows into three groups:
  - **candidate**: layer 0, at least 100×50 (smaller layer-0 helper windows pass through).
  - **blocker**: pop-up menu layer, main menu or status layer, owner `Dock`, or a non-zero-layer window of the frontmost app.
  - **pass-through**: high-layer windows of background apps, negative layers, alpha 0.

  - **Notification Center** (`NotificationCenterPanel`, handled in `hit(at:)` before `role(of:)`): its layer-23 window covers the whole screen even for one banner, so only the area its content really covers is a blocker. That area is the union of the AX frames of the elements ≤500 pt wide inside the window, plus a 16 pt margin. `AXUIElementCopyElementAtPosition` is useless there (it returns the menu bar). This is the one AX read on the main thread, and it runs only on settle while that window is on screen (150 ms budget). `--probe` prints the area. Confirmed on macOS 27.3 for a banner (376×90) and for the open panel (408×944, the right-hand column); windows left of it still get focus.

  - **Dock** (`DockPanel`, also handled in `hit(at:)` before `role(of:)`): while the Dock is visible (always, when auto-hide is off) it has a transparent layer-20 window covering the whole screen. Only the bar is a blocker: the union of the AX frames of the Dock's list and its items, plus an 8 pt margin. The rule covers only Dock windows that fill a display; smaller ones block through `role(of:)`. While the ⌘Tab switcher is open the Dock's AX tree has a second list (and a separate, short-lived full-screen window), so any child beyond the single bar list makes the whole screen block (`.everything`); otherwise a focus started then could take focus back from the app the user picked. If AX can't read the bar (`.unreadable`), the whole screen blocks for that settle but nothing is recorded: `restPending` keeps the old rest point, so the next nudge can still focus. Costs about 8–16 ms on the main thread per settle. `--probe` prints the area. Until 0.5.4 the whole window was a blocker, so with auto-hide off nothing ever got focus.
  - **Mission Control / App Exposé** (`missionControl(_:)`, checked first): on macOS 27 `WindowManager` draws them, not the Dock. A `WindowManager` window on layer 18–19 that exactly fills a display exists only while they are open, and then everything blocks. The match is narrow on purpose: a permanent `WindowManager` window that matched would stop focusing everywhere. To measure: `open -a "Mission Control"` (`--args 2` for App Exposé), then `open -n -W --stdout <file> "/Applications/Hover Mouse.app" --args --probe --all` from the user's terminal (through `open` the probe has the Accessibility grant).

  Pass-through exists because overlay apps (the user runs **DynamicLake Pro**, which covers the top of the screen) would otherwise block focusing near title bars.
- **`Focuser`**: matches the CG window to its AX window, through private `_AXUIElementGetWindow` (looked up with `dlsym`) or by frame. It then sets `AXMain` → `AXRaise` → the app's `AXFrontmost`, waits (up to 250 ms, logged `öne geldi=N ms`) until the app is really frontmost, then sets `AXMain` + `AXRaise` again (`tekrar main=… raise=…`). Electron re-raises its last key window when it activates, so a raise sent right after `AXFrontmost` was lost.
  - Verification polls at 80/160/260/400 ms and stops early on success. The log line shows `[odaklı=#… üstte=#… hedef=#…]`: the AX focused window, the app's topmost layer-0 CG window and the target. If AX can't read the focused window, the topmost CG window decides.
  - Fallbacks: app not frontmost → SkyLight (`auto` only). App frontmost but wrong window → `pencere tekrar` (sets `AXFocusedWindow`), and if still wrong → `yedek SkyLight (pencere)` (`auto` only), which targets the window id directly.
  - Each focus has a generation number; a fallback is skipped if a newer focus started or the user clicked or pressed a key since (logged `… atlandı`).
  - The `auto` method's SkyLight path uses `_SLPSSetFrontProcessWithOptions` and `SLPSPostEventRecordTo` (the yabai technique).
  - All private symbols are looked up at runtime and degrade to nil.

## Known issues / next steps

- With VS Code (Electron) the verification sometimes showed `uygulama ✓ pencere ✗`. 0.3.0 added a `pencere tekrar` retry; the next version waits for activation before re-raising, polls the verification, and falls back to window-targeted SkyLight. Check the log to confirm which step fixes it.
- The launcher-panel owner names (`Spotlight`, `Raycast`, `Alfred`, `LaunchBar`) are not yet confirmed with `probe` on macOS 27.

## Branding

- `branding/` holds the 5 Codex-generated icon concepts. The chosen one is `icon-5-glass.png`, and its cleaned version is `app-icon-1024.png`.
- They were generated with the Codex CLI bundled in the ChatGPT app:
  `/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex exec --skip-git-repo-check -s workspace-write - < branding/codex-prompt.md`
- The menu bar keeps a monochrome SF Symbol; the app icon is only for Finder, the Dock and the permission lists.
