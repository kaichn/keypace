import Foundation

/// Typing currently in progress (not yet saved). Holds all of KeyPace's speed maths,
/// kept free of AppKit and UserDefaults so it can be unit-tested.
///
/// Definitions (same as Monkeytype where they overlap):
/// - 1 word = 5 characters.
/// - Net characters = characters typed − backspaces (each backspace undoes one character).
///   Backspaces beyond the characters typed here delete older text and are ignored.
/// - Active time = sum of gaps between keystrokes, leaving out any gap longer than the
///   pause threshold (thinking time). The first key after such a pause has no gap of its own,
///   so it counts with the average gap; otherwise every pause would give away a free character.
/// - Speed = net characters / 5 per active minute (WPM).
/// - Peak burst = most net characters within any 10 s of active time, as WPM.
struct LiveSession: Codable {
    var start: Date
    var startUptime: TimeInterval
    var lastUptime: TimeInterval
    /// Wall-clock time of the last key. Uptime stops during sleep, so pooled bursts need this.
    var end: Date
    var appBundleID: String
    var appName: String
    var chars = 0
    var backspaces = 0
    /// Measured gaps between keys, without pauses.
    var timedSeconds: Double = 0
    /// Keys without a measured gap: the first one, and the first after each pause.
    var untimedKeys = 0
    var peakWPM: Double = 0
    /// Recent keystrokes for the peak-burst window: (active-time stamp, +1 char / −1 backspace, has a gap).
    var burstWindow: [(at: TimeInterval, delta: Int, timed: Bool)] = []

    /// Everything except `burstWindow`, which pooled bursts don't need.
    private enum CodingKeys: String, CodingKey {
        case start, startUptime, lastUptime, end, appBundleID, appName
        case chars, backspaces, timedSeconds, untimedKeys, peakWPM
    }

    static let burstSeconds: Double = 10
    /// Sessions shorter than this many active seconds are not saved.
    static let minimumActiveSeconds: Double = 5

    init(start: Date = Date(), at t: TimeInterval, appBundleID: String, appName: String) {
        self.start = start
        self.startUptime = t
        self.lastUptime = t
        self.end = start
        self.appBundleID = appBundleID
        self.appName = appName
    }

    var netChars: Int { max(0, chars - backspaces) }
    var activeSeconds: Double {
        let keys = chars + backspaces
        return keys > untimedKeys ? timedSeconds * Double(keys) / Double(keys - untimedKeys) : 0
    }
    var wpm: Double { activeSeconds > 0 ? Double(netChars) / 5 / activeSeconds * 60 : 0 }

    /// Adds one keystroke at monotonic time `t` (seconds).
    mutating func record(_ kind: KeyKind, at t: TimeInterval, pauseThreshold: Double) {
        let gap = t - lastUptime
        lastUptime = max(lastUptime, t)
        end = start.addingTimeInterval(lastUptime - startUptime)
        if kind == .backspace && backspaces >= chars { return }

        let timed = chars + backspaces > 0 && gap <= pauseThreshold
        if timed { timedSeconds += max(0, gap) } else { untimedKeys += 1 }

        switch kind {
        case .backspace: backspaces += 1
        case .char: chars += 1
        }

        burstWindow.append((timedSeconds, kind == .char ? 1 : -1, timed))
        burstWindow.removeAll { timedSeconds - $0.at > Self.burstSeconds }
        if timedSeconds >= Self.burstSeconds {
            let net = max(0, burstWindow.reduce(0) { $0 + $1.delta })
            let timedShare = Double(burstWindow.count(where: \.timed)) / Double(burstWindow.count)
            peakWPM = max(peakWPM, Double(net) / 5 * (60 / Self.burstSeconds) * timedShare)
        }
    }

    /// Adds a short burst from the same app (e.g. one Spotlight search). Only counts and
    /// active time are added, so the gaps between bursts never count as typing time.
    mutating func absorb(_ other: LiveSession) {
        chars += other.chars
        backspaces += other.backspaces
        timedSeconds += other.timedSeconds
        untimedKeys += other.untimedKeys
        peakWPM = max(peakWPM, other.peakWPM)
        lastUptime = max(lastUptime, other.lastUptime)
        end = max(end, other.end)
        burstWindow = []
    }

    /// The session to save, or nil when it is too short to be meaningful.
    func finished(minChars: Int) -> TypingSession? {
        guard netChars >= minChars, activeSeconds >= Self.minimumActiveSeconds else { return nil }
        return TypingSession(
            start: start,
            end: end,
            appBundleID: appBundleID, appName: appName,
            chars: chars, backspaces: backspaces,
            activeSeconds: activeSeconds,
            // The best 10 s is never slower than the session as a whole (and short sessions
            // never fill a 10 s window), so the session's own speed is the floor.
            peakWPM: max(peakWPM, wpm)
        )
    }
}
