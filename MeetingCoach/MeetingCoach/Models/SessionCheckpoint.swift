import Foundation

/// A transcript draft is local to this Mac. No audio, indexing, coaching
/// feedback, AI requests or sharing until the user actually stops the call.
final class SessionCheckpoint: Sendable {
    static let directory = AppSupport.root.appendingPathComponent("Recovery", isDirectory: true)
    private let queue = DispatchQueue(label: "MeetMouse.checkpoint", qos: .utility)
    private let file: URL
    private let lock: FileHandle

    init(in root: URL, startedAt: Date) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let stem = TranscriptStore.filenameStem(date: startedAt, title: nil, participants: [])
        file = root.appendingPathComponent("\(stem)_recovered-\(UUID().uuidString).draft")
        lock = try Self.acquire(file)
    }

    // The installed and debug apps may run together. The kernel releases
    // this lock on crash. Lock a sibling because atomic writes replace inodes.
    private static func acquire(_ file: URL) throws -> FileHandle {
        let fd = open(file.appendingPathExtension("lock").path,
                      O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    struct Document: Sendable {
        let header: [String]
        let rows: [Utterance]
        let footer: [String]

        var markdown: String {
            var builder = TurnBuilder()
            builder.rebuild(rows)
            let lines = builder.turns.map { "- [\($0.formattedTime)] \($0.speaker): \($0.text)" }
            return (header + lines + footer).joined(separator: "\n")
        }
    }

    func write(_ document: Document, onFailure: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            do { try document.markdown.write(to: file, atomically: true, encoding: .utf8) }
            catch { onFailure() }
        }
    }

    /// Drain any pending writes. Keep a failed save locked until the user
    /// moves on or quits, so deleting the meeting can discard its backup too.
    func saveFallback(_ document: Document) throws {
        try queue.sync {
            try document.markdown.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    func discard() throws {
        try queue.sync {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            try? FileManager.default.removeItem(at: file.appendingPathExtension("lock"))
            try lock.close()
        }
    }

    /// Recover into the user's normal library exactly once, before its first
    /// scan. Leave an unreadable draft in place for the next launch.
    static func recover(in root: URL = directory, to destination: URL = AppSupport.sessionsDir) -> [URL] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var recovered: [URL] = []
        for draft in files where draft.pathExtension == "draft" {
            guard let lock = try? acquire(draft) else { continue }
            defer { try? lock.close() }
            let file = destination.appendingPathComponent(draft.deletingPathExtension().lastPathComponent + ".md")
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                // Unique per draft, including if the app quit during recovery.
                if !fm.fileExists(atPath: file.path) {
                    try Data(contentsOf: draft).write(to: file, options: .atomic)
                }
                if let meta = TranscriptStore.metadataByParsing(file),
                   !fm.fileExists(atPath: file.deletingPathExtension().appendingPathExtension("json").path) {
                    TranscriptStore.record(meta, for: file)
                }
                try fm.removeItem(at: draft)
                try? fm.removeItem(at: draft.appendingPathExtension("lock"))
                recovered.append(file)
            } catch {
                mclog("[Recovery] Could not restore an interrupted meeting: \(error.localizedDescription)")
            }
        }
        return recovered
    }
}
