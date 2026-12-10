import AppKit
import ApplicationServices
import LocalAuthentication
import OrgScreenSaverCore

/// Owns the locked state and everything that happens when entering and leaving it.
final class LockCoordinator {
    static let shared = LockCoordinator()

    private(set) var isLocked = false
    var onStateChange: (() -> Void)?

    private let settings = Settings.shared
    private let tap = EventTap()
    private let keepAwake = KeepAwake()
    private let snapshots = SnapshotService()
    private var covers: [CoverWindow] = []
    private var buffer = ""
    private var limiter = AttemptLimiter()
    private var testMode = false
    private var bioInFlight = false
    private var bioContext: LAContext?
    private var bioGeneration = 0
    private var bioStartedAt = Date.distantPast
    private var cursorHidden = false
    private var bufferTimer: Timer?
    private var statusTimer: Timer?
    private var testTimer: Timer?
    private var guardProcess: Process?
    private var lockedAt = Date()
    private var screenObserver: NSObjectProtocol?
    private var screenDebounce: DispatchWorkItem?
    private var wakeObservers: [NSObjectProtocol] = []
    private var unfocusedTicks = 0
    private var lastBioError = ""
    private var lastBioErrorLogged = Date.distantPast
    private var lastBioFailureAt = Date.distantPast
    /// The system Touch ID dialog. It legitimately becomes the frontmost app while it is showing.
    private static let touchIDDialogBundleID = "com.apple.LocalAuthentication.UIAgent"
    private var lastAutoRefocus = Date.distantPast

    private init() {
        tap.isLocked = { [weak self] in self?.isLocked ?? false }
        tap.testMode = { [weak self] in self?.testMode ?? false }
        tap.onDecision = { [weak self] decision, input in self?.handle(decision, input) }
    }

    // MARK: Lock

    @discardableResult
    func lock(reason: String, resume: Bool = false) -> Bool {
        guard !isLocked else { return true }
        log("lock", "lock requested (reason: \(reason))")

        guard AXIsProcessTrusted() else {
            log("lock", "refused: Accessibility permission missing")
            if !resume { alert("Accessibility permission needed",
                               "Org Screen Saver needs Accessibility access to block keys while active. Open Settings > General > Permissions from the menu.") }
            return false
        }
        guard Auth.hasUnlockMethod else {
            log("lock", "refused: no unlock method (enable Touch ID or set a PIN)")
            if !resume { alert("No way to unlock yet",
                               "Enable Touch ID or set a PIN in Settings > Security before starting.") }
            return false
        }

        let config = AppConfig.load()
        testMode = config.testMode
        limiter.reset()
        buffer = ""
        lockedAt = Date()
        isLocked = true

        NSApp.activate(ignoringOtherApps: true)
        buildCovers()
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableForceQuit,
                                     .disableSessionTermination, .disableHideApplication, .disableAppleMenu]
        hideCursor()

        guard tap.start() else {
            log("lock", "aborting: could not install event tap")
            teardown(reason: "event tap failure")
            if !resume { alert("Could not block input", "The keyboard tap failed to start. Check Accessibility permission, then try again.") }
            return false
        }

        keepAwake.start(displayToo: settings.keepDisplayAwake)
        snapshots.beginLockSession()
        writeLockState()
        startGuard()
        startTimers(config: config)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensChanged()
        }
        let wsnc = NSWorkspace.shared.notificationCenter
        wakeObservers = [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification].map { name in
            wsnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.autoRecover(reason: "display/system wake")
            }
        }
        unfocusedTicks = 0
        refreshCovers()
        promptBiometrics()
        log("lock", "LOCKED (testMode: \(testMode), touchID: \(Auth.touchIDActive), pin: \(Auth.pinActive), displays: \(covers.count))")
        onStateChange?()
        return true
    }

    // MARK: Unlock

    func unlock(reason: String) {
        guard isLocked else { return }
        log("lock", "UNLOCKED (reason: \(reason), duration: \(Int(Date().timeIntervalSince(lockedAt)))s)")
        teardown(reason: reason)
        onStateChange?()
    }

    private func teardown(reason: String) {
        isLocked = false
        tap.stop()
        bufferTimer?.invalidate(); bufferTimer = nil
        statusTimer?.invalidate(); statusTimer = nil
        testTimer?.invalidate(); testTimer = nil
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
        wakeObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        wakeObservers.removeAll()
        screenDebounce?.cancel(); screenDebounce = nil
        showCursor()
        NSApp.presentationOptions = []
        covers.forEach { $0.coverView.tearDown(); $0.orderOut(nil); $0.close() }
        covers.removeAll()
        keepAwake.stop()
        snapshots.endLockSession()
        try? FileManager.default.removeItem(at: AppPaths.lockStateFile) // tells the guard this was a clean unlock
        guardProcess?.terminate()
        guardProcess = nil
        buffer = ""
    }

    // MARK: Covers

    /// Keeps one cover per display. Covers for unchanged displays are reused (just re-framed) so a display
    /// reconfiguration does not tear down and restart every video player.
    private func buildCovers() {
        var kept: [CoverWindow] = []
        var remaining = covers
        for screen in NSScreen.screens {
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            if let i = remaining.firstIndex(where: { $0.displayID != nil && $0.displayID == id }) {
                let w = remaining.remove(at: i)
                if w.frame != screen.frame { w.setFrame(screen.frame, display: true) }
                w.orderFrontRegardless()
                kept.append(w)
            } else {
                let w = CoverWindow(screen: screen, message: settings.message, testMode: testMode)
                w.onFallbackKey = { [weak self] event in self?.handleFallback(event) }
                w.orderFrontRegardless()
                kept.append(w)
            }
        }
        remaining.forEach { $0.coverView.tearDown(); $0.orderOut(nil); $0.close() }
        covers = kept
        covers.first?.makeKeyAndOrderFront(nil)
    }

    private func screensChanged() {
        guard isLocked else { return }
        // macOS often posts several notifications for one reconfiguration; coalesce them.
        screenDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isLocked else { return }
            log("lock", "display configuration changed; updating covers (\(NSScreen.screens.count))")
            self.buildCovers()
            self.refreshCovers()
            self.autoRecover(reason: "display change")
        }
        screenDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    private func refreshCovers() {
        let remaining = limiter.remainingLockout(now: Date())
        var text = ""
        if remaining > 0 {
            text = "Too many attempts. Try again in \(Int(remaining.rounded(.up)))s"
        } else if Auth.touchIDActive && Auth.pinActive {
            text = "Touch ID or enter your PIN"
        } else if Auth.touchIDActive {
            text = "Touch ID to unlock"
        } else if Auth.pinActive {
            text = "Enter your PIN"
        }
        let dotsToShow = Auth.recoveryActive ? 4 : DigitEntry.pinLength
        covers.forEach { $0.coverView.update(digitCount: buffer.count, dotsToShow: dotsToShow, statusText: text) }
    }

    // MARK: Cursor

    private func hideCursor() {
        guard !cursorHidden else { return }
        CGAssociateMouseAndMouseCursorPosition(0)
        CGDisplayHideCursor(CGMainDisplayID())
        NSCursor.hide()
        cursorHidden = true
    }

    private func showCursor() {
        guard cursorHidden else { return }
        CGAssociateMouseAndMouseCursorPosition(1)
        CGDisplayShowCursor(CGMainDisplayID())
        NSCursor.unhide()
        cursorHidden = false
    }

    // MARK: Input

    private func handle(_ decision: KeyDecision, _ input: KeyInput) {
        guard isLocked else { return }
        if decision.snapshot {
            snapshots.capture(trigger: input.kind == .systemDefined ? "media\(input.sysKeyCode)" : "key\(input.keyCode)")
            log("input", "foreign key pressed (code \(input.kind == .systemDefined ? input.sysKeyCode : input.keyCode))")
        }
        switch decision.action {
        case .digit(let d): appendDigit(d)
        case .backspace: clearBuffer(countAsAttempt: true)
        case .escapeUnlock: unlock(reason: "ESC (test mode)")
        case .refocusCover: refocusCover()
        case .pass, .drop: break
        }
        if decision.snapshot { promptBiometrics() }
    }

    /// Esc recovery (manual): the cover can lose key/active status for reasons outside our control. The event tap
    /// still sees keys then, so use it to take focus back instead of leaving the Mac unusable.
    private func refocusCover() {
        recoverFocus(reason: "ESC", restartTouchID: true)
    }

    /// Automatic recovery after a lid close/open, display change or wake: take focus back and keep retrying Touch ID,
    /// because the sensor can need a few seconds to come back (it reports "accessory disconnected" until then).
    private func autoRecover(reason: String) {
        guard isLocked else { return }
        log("lock", "auto-recover after \(reason)")
        recoverFocus(reason: reason, restartTouchID: true)
        for delay in [2.0, 5.0, 10.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                // Non-forced: only starts a prompt if the previous one already failed or stalled.
                self?.promptBiometrics()
            }
        }
    }

    /// Failsafe: if the cover has not been the key window for a couple of seconds, take focus back.
    private func focusWatchdog() {
        // The Touch ID dialog being in front is normal, not a lost-focus situation.
        guard !coverHasFocus, !touchIDDialogFrontmost else { unfocusedTicks = 0; return }
        unfocusedTicks += 1
        guard unfocusedTicks >= 2, Date().timeIntervalSince(lastAutoRefocus) > 5 else { return }
        lastAutoRefocus = Date()
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        log("lock", "cover not focused for \(unfocusedTicks)s (frontmost: \(front)); refocusing")
        // Touch ID is not force-restarted here: its system dialog may legitimately hold focus, and restarting it
        // in a loop would prevent unlocking. Display changes, wake and Esc restart it explicitly.
        recoverFocus(reason: "watchdog", restartTouchID: false)
    }

    private func recoverFocus(reason: String, restartTouchID: Bool) {
        raiseCovers()
        // Activation is asynchronous and macOS 14+ often ignores `activate(ignoringOtherApps:)` from a background
        // app, so check shortly after and escalate to a launch-services "open", which reliably activates the app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.isLocked else { return }
            if self.coverHasFocus || self.touchIDDialogFrontmost {
                log("lock", "\(reason): cover has focus (or the Touch ID dialog does)")
                // The Touch ID dialog is a separate system UI that can be orphaned by the focus change; replace it.
                if restartTouchID { self.promptBiometrics(force: true) }
                return
            }
            log("lock", "\(reason): activate() was ignored; asking Launch Services to activate the app")
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, error in
                DispatchQueue.main.async {
                    guard self.isLocked else { return }
                    self.raiseCovers()
                    let ok = self.coverHasFocus || self.touchIDDialogFrontmost
                    log("lock", ok ? "\(reason): refocused the cover (via Launch Services)"
                                   : "\(reason): refocus FAILED\(error.map { ": \($0.localizedDescription)" } ?? "")")
                    if restartTouchID { self.promptBiometrics(force: true) }
                }
            }
        }
    }

    private var coverHasFocus: Bool { NSApp.isActive && covers.first?.isKeyWindow == true }
    private var touchIDDialogFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.touchIDDialogBundleID
    }

    private func raiseCovers() {
        NSApp.activate(ignoringOtherApps: true)
        covers.forEach { $0.orderFrontRegardless() }
        covers.first?.makeKeyAndOrderFront(nil)
    }

    private func handleFallback(_ event: NSEvent) {
        guard isLocked else { return }
        let input = KeyInput(kind: .keyDown, keyCode: Int(event.keyCode),
                             command: event.modifierFlags.contains(.command),
                             control: event.modifierFlags.contains(.control),
                             option: event.modifierFlags.contains(.option))
        let decision = KeyClassifier.classify(input, locked: true, testMode: testMode)
        log("input", "fallback key path used (event tap not swallowing)")
        handle(decision, input)
    }

    private func appendDigit(_ d: Int) {
        guard Auth.pinActive || Auth.recoveryActive else { return }
        let now = Date()
        if limiter.isLockedOut(now: now) { refreshCovers(); return }
        buffer.append(String(d))
        restartBufferTimer()
        let outcome = DigitEntry.evaluate(
            buffer: buffer,
            pinEnabled: Auth.pinActive, recoveryEnabled: Auth.recoveryActive,
            verifyPIN: { SecretStore.verify($0, kind: .pin) },
            verifyRecovery: { SecretStore.verify($0, kind: .recovery) })
        switch outcome {
        case .pending: refreshCovers()
        case .unlock:
            let usedRecovery = buffer.count == DigitEntry.recoveryLength
            buffer = ""
            unlock(reason: usedRecovery ? "recovery code" : "PIN")
        case .fail: registerFailure()
        }
    }

    private func registerFailure() {
        let delay = limiter.recordFailure(now: Date())
        log("security", "wrong code entered (failure #\(limiter.failures)\(delay > 0 ? ", locked out \(Int(delay))s" : ""))")
        buffer = ""
        covers.forEach { $0.coverView.shake() }
        refreshCovers()
    }

    private func clearBuffer(countAsAttempt: Bool) {
        // Abandoning a >=4 digit entry counts as an attempt so pacing cannot dodge the limiter.
        if countAsAttempt && buffer.count >= DigitEntry.pinLength && Auth.recoveryActive {
            registerFailure()
            return
        }
        buffer = ""
        refreshCovers()
    }

    private func restartBufferTimer() {
        bufferTimer?.invalidate()
        bufferTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            self?.clearBuffer(countAsAttempt: true)
        }
    }

    // MARK: Touch ID

    /// `force` abandons a prompt the system may have silently dropped (display change) and starts a fresh one.
    private func promptBiometrics(force: Bool = false) {
        guard isLocked, Auth.touchIDActive else { return }
        if bioInFlight {
            // A prompt that never reports back must not block Touch ID for the rest of the session.
            guard force || Date().timeIntervalSince(bioStartedAt) > 15 else { return }
            log("security", "Touch ID prompt had no result; restarting it")
            bioContext?.invalidate()
        }
        bioGeneration += 1
        let generation = bioGeneration
        bioInFlight = true
        bioStartedAt = Date()
        bioContext = Biometrics.evaluate(reason: "Unlock Org Screen Saver") { [weak self] ok, error in
            guard let self, generation == self.bioGeneration else { return } // superseded prompt
            self.bioInFlight = false
            self.bioContext = nil
            guard self.isLocked else { return }
            if ok {
                self.unlock(reason: "Touch ID")
            } else {
                self.lastBioFailureAt = Date()
                let msg = error ?? "unknown"
                // Retries repeat the same error every few seconds; log it once, then again at most every 30 s.
                if msg != self.lastBioError || Date().timeIntervalSince(self.lastBioErrorLogged) > 30 {
                    log("security", "Touch ID not accepted: \(msg)")
                    self.lastBioError = msg
                    self.lastBioErrorLogged = Date()
                }
            }
        }
    }

    // MARK: Timers, guard, state

    private func startTimers(config: AppConfig) {
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.isLocked else { return }
            Heartbeat.beat()
            if self.bioInFlight {
                self.promptBiometrics() // only recovers a prompt stalled >15s
            } else if Auth.touchIDActive, Date().timeIntervalSince(self.lastBioFailureAt) > 2 {
                // The last prompt failed (sensor disconnected, cancelled, ...). Keep trying so a finger works the
                // moment the sensor is back, instead of needing a key press to start a new prompt.
                self.promptBiometrics()
            }
            self.tap.reenableIfNeeded()
            self.focusWatchdog()
            self.ensureGuardAlive()
            self.refreshCovers()
        }
        // The earlier of the test-mode timeout and the Settings timeout wins.
        var minutes: [Int] = []
        if testMode { minutes.append(config.testAutoUnlockMinutes) }
        if settings.autoUnlockEnabled { minutes.append(max(1, settings.autoUnlockMinutes)) }
        if let m = minutes.min() {
            let secs = TimeInterval(m * 60)
            log("lock", "auto-unlock timer set for \(m) min")
            testTimer = Timer.scheduledTimer(withTimeInterval: secs, repeats: false) { [weak self] _ in
                self?.unlock(reason: "auto-unlock timeout")
            }
        }
    }

    private func writeLockState() {
        AppPaths.ensureDirectories()
        try? Data("\(ProcessInfo.processInfo.processIdentifier)".utf8).write(to: AppPaths.lockStateFile, options: .atomic)
    }

    private func startGuard() {
        guard let exe = Bundle.main.executableURL else { return }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--guard", "\(ProcessInfo.processInfo.processIdentifier)"]
        do {
            try p.run()
            guardProcess = p
            log("guard", "guard process started (pid \(p.processIdentifier))")
        } catch {
            log("guard", "could not start guard: \(error.localizedDescription)")
        }
    }

    private func ensureGuardAlive() {
        if let g = guardProcess, g.isRunning { return }
        log("guard", "guard process not running; restarting")
        startGuard()
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
