import Foundation

/// When the main thread has stopped answering, and when it is back. Time is
/// system uptime, which does not run while the Mac sleeps.
struct HangDetector {
    enum Event: Equatable {
        case none
        case hung
        case recovered(after: TimeInterval)
    }

    let threshold: TimeInterval
    private var hungSince: TimeInterval?

    init(threshold: TimeInterval) { self.threshold = threshold }

    /// `pingedAt`: when the unanswered ping was sent, nil once answered.
    mutating func check(now: TimeInterval, pingedAt: TimeInterval?) -> Event {
        if let pingedAt {
            guard hungSince == nil, now - pingedAt >= threshold else { return .none }
            hungSince = pingedAt
            return .hung
        }
        guard let since = hungSince else { return .none }
        hungSince = nil
        return .recovered(after: now - since)
    }
}

/// Records what the app was doing when its window froze. Field reports of a
/// spinning cursor mid-call (0.39.0) came with nothing to go on. On a stall
/// of a few seconds this runs macOS's `sample` on our own process and keeps
/// the result in ~/Library/Logs/MeetMouse. Function names only, no
/// transcript text, and nothing is ever sent: the user mails it if asked.
final class HangMonitor: @unchecked Sendable {
    static let shared = HangMonitor()
    static let directory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        .appendingPathComponent("Logs/MeetMouse", isDirectory: true)

    private static let threshold: TimeInterval = 4
    private static let maxPerLaunch = 5
    private static let maxKept = 10

    private let queue = DispatchQueue(label: "com.coach.hangMonitor", qos: .userInitiated)
    private var timer: DispatchSourceTimer?          // queue-confined, like the rest
    private var detector = HangDetector(threshold: HangMonitor.threshold)
    private var pingedAt: TimeInterval?
    private var samples = 0

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 5, repeating: 1, leeway: .milliseconds(200))
            timer.setEventHandler { [self] in tick() }
            timer.resume()
            self.timer = timer
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        switch detector.check(now: now, pingedAt: pingedAt) {
        case .hung:
            mclog("[Hang] Main thread has not answered for \(Int(Self.threshold))s")
            sample()
        case .recovered(let seconds):
            mclog("[Hang] Main thread answered again after \(Int(seconds))s")
        case .none:
            break
        }
        guard pingedAt == nil else { return }
        pingedAt = now
        // Through the run loop, not DispatchQueue.main: an alert opened from
        // a main-queue block holds that queue while the app still answers.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [self] in
            queue.async { [self] in pingedAt = nil }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func sample() {
        guard samples < Self.maxPerLaunch else { return }
        samples += 1
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        for old in Self.reports().dropFirst(Self.maxKept - 1) { try? fm.removeItem(at: old) }
        let stamp = Int(Date().timeIntervalSince1970)
        let file = Self.directory.appendingPathComponent("hang-\(stamp).txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        process.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "3", "-file", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = {
            mclog("[Hang] sample exited \($0.terminationStatus): \(file.lastPathComponent)")
        }
        do { try process.run() } catch { mclog("[Hang] sample failed: \(error.localizedDescription)") }
    }

    /// Saved reports, newest first.
    static func reports() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("hang-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
