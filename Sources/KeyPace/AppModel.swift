import os
import AppKit
import Observation
import ServiceManagement

@Observable
@MainActor
final class AppModel {
    static let shared = AppModel()

    private(set) var sessions: [TypingSession] = []
    private(set) var live: LiveSession?
    private(set) var hasPermission = KeyMonitor.hasPermission
    private(set) var monitorRunning = false
    var paused: Bool = UserDefaults.standard.bool(forKey: Prefs.paused) {
        didSet {
            UserDefaults.standard.set(paused, forKey: Prefs.paused)
            if paused { finishLiveSession() } else { pausedUntil = nil }
        }
    }
    /// When a timed pause ends. Nil while not paused, or paused until resumed.
    private(set) var pausedUntil: Date? {
        didSet { UserDefaults.standard.set(pausedUntil?.timeIntervalSince1970 ?? 0, forKey: Prefs.pausedUntil) }
    }
    /// Pause automatically while a game is in front (see GameDetector).
    var pauseWhileGaming: Bool = true {
        didSet {
            UserDefaults.standard.set(pauseWhileGaming, forKey: Prefs.pauseWhileGaming)
            updateGaming(for: frontApp)
        }
    }
    /// Name of the game being played while tracking is paused for it.
    private(set) var gamingApp: String?
    @ObservationIgnored private var gamingPID: pid_t = 0
    var unit: SpeedUnit = Prefs.currentUnit {
        didSet { UserDefaults.standard.set(unit.rawValue, forKey: Prefs.unit) }
    }

    let monkeytype = MonkeytypeSync()

    @ObservationIgnored let store = Store()
    @ObservationIgnored private let monitor = KeyMonitor()
    @ObservationIgnored private let games = GameDetector()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var frontApp: NSRunningApplication? = NSWorkspace.shared.frontmostApplication

    private init() {
        Prefs.register()
        unit = Prefs.currentUnit
        paused = UserDefaults.standard.bool(forKey: Prefs.paused)
        let until = UserDefaults.standard.double(forKey: Prefs.pausedUntil)
        pausedUntil = paused && until > 0 ? Date(timeIntervalSince1970: until) : nil
        pauseWhileGaming = UserDefaults.standard.bool(forKey: Prefs.pauseWhileGaming)
        sessions = store.all()
        shortBursts = loadShortBursts()
        monitor.onKey = { [weak self] kind, t, pid in self?.handle(kind, at: t, target: pid) }

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.frontApp = app
                self?.log.info("app activated: \(app?.bundleIdentifier ?? "nil", privacy: .private)")
                self?.finishLiveSession()  // a session never spans two apps
                // The "Game Mode on" banner activates briefly; the game is still being played.
                if app?.bundleIdentifier != "com.apple.GameOverlayUI" { self?.updateGaming(for: app) }
            }
        }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self, let pid = app?.processIdentifier else { return }
                self.games.forget(pid)
                self.appsByPID[pid] = nil
                if pid == self.gamingPID { self.updateGaming(for: nil) }
            }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finishLiveSession() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishLiveSession() }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        startMonitoring()
        updateGaming(for: frontApp)
        monkeytype.autoSyncIfDue()
    }

    // MARK: Permission / monitor

    func startMonitoring() {
        // Only assign on change: every assignment re-renders observing views.
        let granted = KeyMonitor.hasPermission
        if granted != hasPermission { hasPermission = granted }
        // Without permission, or when macOS switched the tap off for good, drop the dead tap so
        // that a new one is made once it can work again.
        if !granted || !monitor.isRunning { monitor.stop() }
        if !granted {
            if monitorRunning { monitorRunning = false }
            return
        }
        let running = monitor.start()
        if running != monitorRunning { monitorRunning = running }
    }

    func requestPermission() {
        if !KeyMonitor.requestPermission() { KeyMonitor.openPrivacySettings() }
        startMonitoring()
    }

    private func tick() {
        // Notice permission granted or taken away in System Settings without a relaunch.
        startMonitoring()
        monkeytype.autoSyncIfDue()
        if let pausedUntil, Date() >= pausedUntil {
            paused = false
        }
        guard let live else { return }
        let timeout = UserDefaults.standard.double(forKey: Prefs.sessionTimeout)
        if ProcessInfo.processInfo.systemUptime - live.lastUptime > timeout {
            finishLiveSession()
        }
    }

    // MARK: Pause

    /// Pauses tracking for `duration` seconds, or until resumed when nil.
    func pause(for duration: TimeInterval?) {
        paused = true
        pausedUntil = duration.map { Date().addingTimeInterval($0) }
    }

    func resume() { paused = false }

    /// Starts or ends the automatic gaming pause for the app now receiving keys or in front.
    private func updateGaming(for app: NSRunningApplication?) {
        let game = pauseWhileGaming ? app.flatMap { games.isGame($0) ? $0 : nil } : nil
        let name = game.map { $0.localizedName ?? $0.bundleIdentifier ?? "a game" }
        gamingPID = game?.processIdentifier ?? 0
        if name != gamingApp {
            gamingApp = name
            log.info("gaming pause \(name == nil ? "ended" : "started", privacy: .public)")
            if name != nil { finishLiveSession() }
        }
    }

    // MARK: Session tracking

    private var excludedApps: Set<String> {
        let raw = UserDefaults.standard.string(forKey: Prefs.excludedApps) ?? ""
        return Set(raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Session start/finish diagnostics (app and counts only, never keys):
    /// `log stream --predicate 'subsystem == "com.charl.keypace"' --level info`
    @ObservationIgnored private let log = Logger(subsystem: "com.charl.keypace", category: "sessions")

    /// The app that receives a key. Spotlight and launcher panels take keys without becoming
    /// the frontmost app, so the event's target process wins over the frontmost app.
    private func receivingApp(_ pid: pid_t) -> NSRunningApplication? {
        if let app = process(pid), app.bundleIdentifier != nil { return app }
        return frontApp ?? NSWorkspace.shared.frontmostApplication
    }

    /// The process behind a pid, with or without a bundle (games often have none).
    private func process(_ pid: pid_t) -> NSRunningApplication? {
        guard pid > 0 else { return nil }
        if let cached = appsByPID[pid], !cached.isTerminated { return cached }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        appsByPID[pid] = app
        return app
    }
    @ObservationIgnored private var appsByPID: [pid_t: NSRunningApplication] = [:]

    /// Bursts too short to save on their own (a Spotlight search, a quick reply), pooled per
    /// app until they add up to a full session. Kept for the current day only, and on disk so
    /// that quitting doesn't lose them (counts and timing only, like sessions).
    @ObservationIgnored private var shortBursts: [String: LiveSession] = [:] {
        didSet { try? JSONEncoder().encode(shortBursts).write(to: shortBurstsURL, options: .atomic) }
    }
    @ObservationIgnored private let shortBurstsURL = AppPaths.dataDir.appendingPathComponent("short-bursts.json")

    private func loadShortBursts() -> [String: LiveSession] {
        guard let data = try? Data(contentsOf: shortBurstsURL),
              let saved = try? JSONDecoder().decode([String: LiveSession].self, from: data) else { return [:] }
        return saved.filter { Calendar.current.isDateInToday($0.value.start) }
    }

    private func handle(_ kind: KeyKind, at t: TimeInterval, target: pid_t) {
        guard !paused else { return }
        if pauseWhileGaming {
            if let app = process(target) ?? frontApp, games.isGame(app) {
                if app.processIdentifier != gamingPID { updateGaming(for: app) }
                return
            }
        }
        let app = receivingApp(target)
        let bundleID = app?.bundleIdentifier ?? "unknown"
        if bundleID == Bundle.main.bundleIdentifier || excludedApps.contains(bundleID) { return }

        let defaults = UserDefaults.standard
        if let live, t - live.lastUptime > defaults.double(forKey: Prefs.sessionTimeout) || live.appBundleID != bundleID {
            finishLiveSession()
        }
        if live == nil {
            // A session starts with a character, not with deleting.
            guard kind == .char else { return }
            live = LiveSession(at: t, appBundleID: bundleID, appName: app?.localizedName ?? bundleID)
            log.info("session started in \(bundleID, privacy: .public) (target pid \(target))")
        }
        live?.record(kind, at: t, pauseThreshold: defaults.double(forKey: Prefs.pauseThreshold))
    }

    func finishLiveSession() {
        guard let s = live else { return }
        live = nil
        let minChars = UserDefaults.standard.integer(forKey: Prefs.minChars)
        var toSave = s
        if s.finished(minChars: minChars) == nil {
            // Too short alone: pool it with earlier short bursts from the same app today.
            var pooled = s
            if var earlier = shortBursts[s.appBundleID], Calendar.current.isDateInToday(earlier.start) {
                earlier.absorb(s)
                pooled = earlier
            }
            guard pooled.finished(minChars: minChars) != nil else {
                shortBursts[s.appBundleID] = pooled
                log.info("short burst pooled in \(s.appBundleID, privacy: .public): \(pooled.chars) chars so far")
                return
            }
            shortBursts[s.appBundleID] = nil
            toSave = pooled
        }
        guard var session = toSave.finished(minChars: minChars) else { return }
        session.id = store.insert(session)
        guard session.id != 0 else {
            // Not saved (database busy or disk full): keep it and try again with the next burst.
            log.error("session could not be saved")
            toSave.burstWindow = []
            shortBursts[s.appBundleID] = toSave
            return
        }
        log.info("session saved in \(s.appBundleID, privacy: .public): \(session.chars) chars")
        sessions.append(session)
    }

    func delete(ids: Set<Int64>) {
        guard store.delete(ids: ids) else { return Self.showDeleteError() }
        sessions.removeAll { ids.contains($0.id) }
    }

    func deleteAll() {
        guard store.deleteAll() else { return Self.showDeleteError() }
        sessions.removeAll()
        live = nil
        shortBursts = [:]
    }

    private static func showDeleteError() {
        let alert = NSAlert()
        alert.messageText = "The sessions couldn't be deleted"
        alert.informativeText = "Another program may be using KeyPace's database. Nothing was removed. Try again in a moment."
        alert.runModal()
    }

    // MARK: Derived

    /// Live speed shown in the menu bar (only once there is enough data to be meaningful).
    var liveWPM: Double? {
        guard let live, live.activeSeconds >= 3, live.netChars >= 10 else { return nil }
        return live.wpm
    }

    var today: Aggregate {
        let start = Calendar.current.startOfDay(for: Date())
        return Aggregate(sessions.filter { $0.start >= start })
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("KeyPace: launch at login failed: \(error)")
            }
        }
    }

    // MARK: Export

    func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "keypace-sessions.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let iso = ISO8601DateFormatter()
        var csv = "start,end,app,bundle_id,chars,backspaces,active_seconds,net_wpm,bpm,peak_wpm,accuracy\n"
        for s in sessions {
            let name = s.appName.replacingOccurrences(of: "\"", with: "\"\"")
            csv += "\(iso.string(from: s.start)),\(iso.string(from: s.end)),\"\(name)\",\(s.appBundleID),\(s.chars),\(s.backspaces),"
            csv += String(format: "%.1f,%.1f,%.0f,%.1f,%.3f\n", s.activeSeconds, s.wpm, s.cpm, s.peakWPM, s.accuracy)
        }
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
