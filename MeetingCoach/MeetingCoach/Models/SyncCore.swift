import CryptoKit
import Foundation

// Mouse+Rhino Sync, the parts with no UI, network or Keychain: sealing,
// the recovery key, the meeting payload, the upload ledger/retry queue and
// restore dedupe. Pure so tests/sync can compile it on its own.
//
// Format (pinned by vectors shared with web-share/test/sync.test.mjs, and
// chosen so the web app can open items with WebCrypto):
//   items key  = HMAC-SHA256(accountKey, "meetmouse-sync-items-v1")
//   item id    = base64url(HMAC-SHA256(accountKey, "meetmouse-sync-id-v1:<app>:<file>")[0..<16])
//   blob       = 0x01 ‖ nonce(12) ‖ AES-GCM ciphertext ‖ tag(16),
//                AAD "meetmouse-sync-v1:<app>:<item id>"
//   wrap key   = HKDF-SHA256(recoveryKey, salt(16), "meetmouse-sync-recovery-v1")
//   envelope   = {v:1, salt, nonce, ciphertext}: the account key sealed with
//                the wrap key, AAD "meetmouse-sync-envelope-v1"
//   pairing    = nonce(12) ‖ AES-GCM(items key) ‖ tag(16) under
//                HKDF-SHA256(one-time secret(32), no salt, "meetmouse-sync-pairing-v1"),
//                AAD "meetmouse-sync-pairing-v1"; link = <web app>/#pair=<id>.<secret>

enum SyncError: Error, Equatable {
    case badBlob
    case badEnvelope
    case wrongRecoveryKey
    case tooLarge
}

enum SyncCrypto {
    static let blobVersion: UInt8 = 1
    static let maxBlobBytes = 8 * 1024 * 1024

    static func randomBytes(count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    static func hmac(_ key: Data, _ label: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8), using: SymmetricKey(data: key)))
    }

    static func itemsKey(accountKey: Data) -> Data {
        hmac(accountKey, "meetmouse-sync-items-v1")
    }

    /// Stable per account, app and file name, and says nothing about either.
    static func itemID(accountKey: Data, app: String, fileName: String) -> String {
        base64URL(hmac(accountKey, "meetmouse-sync-id-v1:\(app):\(fileName)").prefix(16))
    }

    static func seal(_ plaintext: Data, accountKey: Data, app: String, itemID: String,
                     nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: itemsKey(accountKey: accountKey)),
                                   nonce: nonce, authenticating: Data("meetmouse-sync-v1:\(app):\(itemID)".utf8))
        let blob = Data([blobVersion]) + Data(nonce) + box.ciphertext + box.tag
        guard blob.count <= maxBlobBytes else { throw SyncError.tooLarge }
        return blob
    }

    static func open(_ blob: Data, accountKey: Data, app: String, itemID: String) throws -> Data {
        let bytes = Data(blob)
        guard bytes.count >= 1 + 12 + 16, bytes.first == blobVersion else { throw SyncError.badBlob }
        do {
            let box = try AES.GCM.SealedBox(combined: bytes.dropFirst())
            return try AES.GCM.open(box, using: SymmetricKey(data: itemsKey(accountKey: accountKey)),
                                    authenticating: Data("meetmouse-sync-v1:\(app):\(itemID)".utf8))
        } catch {
            throw SyncError.badBlob
        }
    }

    static func wrapKey(recoveryKey: Data, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: recoveryKey), salt: salt,
                               info: Data("meetmouse-sync-recovery-v1".utf8), outputByteCount: 32)
    }

    static func makeEnvelope(accountKey: Data, recoveryKey: Data,
                             salt: Data = randomBytes(count: 16),
                             nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> SyncKeyEnvelope {
        let box = try AES.GCM.seal(accountKey, using: wrapKey(recoveryKey: recoveryKey, salt: salt),
                                   nonce: nonce, authenticating: Data("meetmouse-sync-envelope-v1".utf8))
        return SyncKeyEnvelope(v: 1, salt: base64URL(salt), nonce: base64URL(Data(nonce)),
                               ciphertext: base64URL(box.ciphertext + box.tag))
    }

    static func openEnvelope(_ envelope: SyncKeyEnvelope, recoveryKey: Data) throws -> Data {
        guard envelope.v == 1, let salt = dataFromBase64URL(envelope.salt),
              let nonce = dataFromBase64URL(envelope.nonce),
              let sealed = dataFromBase64URL(envelope.ciphertext) else { throw SyncError.badEnvelope }
        do {
            let box = try AES.GCM.SealedBox(combined: nonce + sealed)
            let key = try AES.GCM.open(box, using: wrapKey(recoveryKey: recoveryKey, salt: salt),
                                       authenticating: Data("meetmouse-sync-envelope-v1".utf8))
            guard key.count == 32 else { throw SyncError.badEnvelope }
            return key
        } catch let error as SyncError {
            throw error
        } catch {
            throw SyncError.wrongRecoveryKey
        }
    }

    // One-time pairing: opens the web app already unlocked. The items key
    // (not the account key: the browser can read items but not derive item
    // IDs or open the envelope) is sealed under a fresh random secret and
    // parked on the server for one fetch within 10 minutes; the link's
    // fragment (never sent to the server) carries only the pairing id and
    // the secret. Once used or expired, a copy of the link in browser
    // history opens nothing.

    static let pairingLabel = "meetmouse-sync-pairing-v1"

    static func pairingKey(secret: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(),
                               info: Data(pairingLabel.utf8), outputByteCount: 32)
    }

    /// base64url(nonce ‖ ciphertext ‖ tag), 80 characters.
    static func sealPairing(accountKey: Data, secret: Data,
                            nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> String {
        let box = try AES.GCM.seal(itemsKey(accountKey: accountKey), using: pairingKey(secret: secret),
                                   nonce: nonce, authenticating: Data(pairingLabel.utf8))
        return base64URL(Data(nonce) + box.ciphertext + box.tag)
    }

    static func webPairingURL(webApp: URL, pairingID: String, secret: Data) -> URL? {
        URL(string: "/#pair=\(pairingID).\(base64URL(secret))", relativeTo: webApp)?.absoluteURL
    }

    /// The web app has its own origin, app.meetmouse.com (so nothing on
    /// meetmouse.com's share pages can reach its key). A local Worker
    /// (MC_SYNC_API_BASE_URL=http://localhost:8787) serves both on one origin.
    static func webAppBase(apiBase: URL) -> URL {
        let local = ["localhost", "127.0.0.1"].contains(apiBase.host ?? "")
        return local ? apiBase : URL(string: "https://app.meetmouse.com")!
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func dataFromBase64URL(_ value: String) -> Data? {
        var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text)
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Names the envelope this Mac's account key came from. Kept beside the
    /// key so a key left over from before a Start over (on any Mac) or from
    /// another account is noticed and dropped instead of sealing meetings
    /// nobody else can open.
    static func envelopeFingerprint(_ envelope: SyncKeyEnvelope) -> String {
        sha256Hex(Data("\(envelope.v)|\(envelope.salt)|\(envelope.nonce)|\(envelope.ciphertext)".utf8))
    }
}

struct SyncKeyEnvelope: Codable, Equatable, Sendable {
    let v: Int
    let salt: String
    let nonce: String
    let ciphertext: String
}

/// 20 random bytes shown as 8 groups of 4 Crockford base32 characters
/// (no I, L, O or U), e.g. "7K2M-...". Typing is forgiving: case, spaces,
/// dashes, O for 0 and I/L for 1 are all accepted.
enum RecoveryKey {
    static let byteCount = 20
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func generate() -> Data { SyncCrypto.randomBytes(count: byteCount) }

    static func format(_ key: Data) -> String {
        var bits = 0, value = 0
        var out: [Character] = []
        for byte in key {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return stride(from: 0, to: out.count, by: 4)
            .map { String(out[$0..<min($0 + 4, out.count)]) }
            .joined(separator: "-")
    }

    static func parse(_ text: String) -> Data? {
        var bits = 0, value = 0
        var bytes: [UInt8] = []
        for raw in text.uppercased() {
            if raw == " " || raw == "-" || raw == "\n" || raw == "\t" { continue }
            let char: Character = raw == "O" ? "0" : (raw == "I" || raw == "L") ? "1" : raw
            guard let index = alphabet.firstIndex(of: char) else { return nil }
            value = ((value << 5) | index) & 0xFFFF
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((value >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        return bytes.count == byteCount ? Data(bytes) : nil
    }
}

/// This Mac's team membership as a synced item (Teams are part of Sync): a
/// new Mac signed in to the same account joins the team by itself, and the
/// web app reads the team's notes with the secret. Item id from file name
/// `team:<teamID>`. Sealed like every item, so the server sees only bytes.
/// Per-Mac state (what was shared, auto-share, the hold) stays on the Mac.
struct SyncTeamPayload: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var kind = "team"
    let teamID: String
    let secret: String
    let teamName: String
    let memberName: String
    let memberID: String
    let apiBaseURL: String
    let pageBaseURL: String

    static func fileName(teamID: String) -> String { "team:\(teamID)" }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> SyncTeamPayload {
        let payload = try JSONDecoder().decode(SyncTeamPayload.self, from: data)
        guard payload.kind == "team", payload.teamID.count == 22,
              SyncCrypto.dataFromBase64URL(payload.secret)?.count == 32 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "not a team"))
        }
        return payload
    }

    /// The `kind` of an opened item ("meeting", "team"); nil if unreadable.
    static func kind(of data: Data) -> String? {
        struct Kind: Decodable { let kind: String? }
        return (try? JSONDecoder().decode(Kind.self, from: data))?.kind
    }
}

/// This Mac's side of the account's team item, kept in UserDefaults. Pure,
/// so tests/sync can drive it; SyncManager does the network calls.
///
/// - `itemID`/`hash`: this Mac's team item as last put. Its tombstone in
///   /changes means another Mac left the team, so this one leaves too.
/// - `pendingDeletes`: old team items (after switching teams) whose delete
///   hasn't gone through yet; retried every pass until done or gone.
/// - `candidate`: the newest team item put by another Mac that this Mac
///   hasn't adopted (it was on another team, or the pass stopped). A Mac
///   with no team adopts it on a later pass, so it's never skipped for good.
struct SyncTeamState: Codable, Equatable, Sendable {
    var itemID: String?
    var hash: String?
    var pendingDeletes: [String] = []
    var candidate: String?

    /// Feed every change from /changes, in order. `isTeam`: a live item that
    /// opened as a team. Returns true when it's the deletion of this Mac's
    /// team item (left elsewhere): the caller takes this Mac off the team.
    mutating func observe(itemID id: String, deleted: Bool, isTeam: Bool) -> Bool {
        guard deleted else {
            if isTeam { candidate = id }
            return false
        }
        pendingDeletes.removeAll { $0 == id }
        if candidate == id { candidate = nil }
        guard id == itemID else { return false }
        itemID = nil
        hash = nil
        return true
    }

    /// After a pull: the team item this Mac should adopt, if any.
    /// `currentItemID` is this Mac's own team's item id (nil: no team). A
    /// candidate that is this Mac's own team is done with; one this Mac is
    /// about to delete (it just left that team) is never adopted.
    mutating func adoptable(currentItemID: String?) -> String? {
        guard let candidate else { return nil }
        if candidate == currentItemID { self.candidate = nil; return nil }
        guard currentItemID == nil, candidate != itemID, !pendingDeletes.contains(candidate) else { return nil }
        return candidate
    }

    /// The candidate was adopted (or turned out gone or unreadable: `as: nil`).
    mutating func resolveCandidate(as adopted: String?, hash: String? = nil) {
        candidate = nil
        if let adopted { itemID = adopted; self.hash = hash }
    }

    /// This Mac's team item was put. A different old one moves to
    /// `pendingDeletes`, where it stays until its delete goes through.
    mutating func put(_ id: String, hash: String) {
        if let old = itemID, old != id, !pendingDeletes.contains(old) { pendingDeletes.append(old) }
        itemID = id
        self.hash = hash
    }

    /// A delete went through (or the item was already gone).
    mutating func deleted(_ id: String) {
        pendingDeletes.removeAll { $0 == id }
        if itemID == id { itemID = nil; hash = nil }
    }

    /// Ids to delete this pass: old team items, plus this Mac's own item
    /// once it has left the team (`onTeam` false).
    func toDelete(onTeam: Bool) -> [String] {
        var ids = pendingDeletes
        if !onTeam, let itemID, !ids.contains(itemID) { ids.append(itemID) }
        return ids
    }
}

/// The answer to POST /api/sync/teams/<id>/claim, as words for Settings.
enum TeamClaimReply {
    enum Outcome: Equatable, Sendable {
        case freeUntil(Date)
        case refused(String)
    }

    /// `status` and `body` from the server; 401 is handled by the caller.
    static func parse(status: Int, body: Data, now: Date = Date()) -> Outcome {
        struct Granted: Decodable { let until: Double }
        struct Refusal: Decodable { let error: String }
        if status == 200 || status == 201, let granted = try? JSONDecoder().decode(Granted.self, from: body) {
            let until = Date(timeIntervalSince1970: granted.until)
            // Never "free until" a day that's gone: the year was used.
            guard until > now else { return .refused(Self.used) }
            return .freeUntil(until)
        }
        if let message = (try? JSONDecoder().decode(Refusal.self, from: body))?.error, !message.isEmpty {
            return .refused(message)
        }
        switch status {
        case 403: return .refused("The free year is for teams that were sharing notes before Sync. This team isn't one of them.")
        case 404: return .refused("That team wasn't found. It may have been removed.")
        case 409: return .refused("Every free seat for this team has been claimed.")
        case 410: return .refused(Self.used)
        default: return .refused("The Sync server answered \(status). Try again in a minute.")
        }
    }

    static let used = "You've had your free year of Sync. It ended, so Sync needs a subscription now."
}

/// What one synced meeting carries: the session file verbatim (notes, AI
/// review and transcript all live in the .md), its sidecar and chat, plus
/// the few fields a list view needs without parsing markdown.
struct SyncMeetingPayload: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var kind = "meeting"
    let fileName: String
    let markdown: String
    var sidecar: String?
    var chat: String?
    var title: String?
    var startedAt: Date?
    var durationMin: Double?
    var participants: [String]?

    /// Changes whenever the content that matters changes, so an edit or
    /// notes generated later upload a new version.
    var contentHash: String { Self.contentHash(markdown: markdown, chat: chat) }

    static func contentHash(markdown: String, chat: String?) -> String {
        SyncCrypto.sha256Hex(Data((markdown + "\u{0}" + (chat ?? "")).utf8))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> SyncMeetingPayload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SyncMeetingPayload.self, from: data)
    }

    /// Only plain session file names may be restored: no paths, no hidden
    /// files, the extension the app writes.
    static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255 && !name.hasPrefix(".")
            && !name.contains("/") && !name.contains("\\") && !name.contains("\u{0}")
            && name.hasSuffix(".md")
    }
}

/// What this Mac has uploaded, what still has to go, and the change cursor.
/// Lives in one JSON file in Application Support.
struct SyncLedger: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var itemID: String
        var hash: String
        var version: Int?
    }

    enum Operation: String, Codable, Sendable { case upload, delete }

    struct Job: Codable, Equatable, Sendable {
        var fileName: String
        var operation: Operation
        var attempts = 0
        var notBefore: Date = .distantPast
    }

    /// File name → what the server holds for it.
    var entries: [String: Entry] = [:]
    var queue: [Job] = []
    /// Last change seq seen from the server (for restore).
    var cursor = 0
    /// Remote items this Mac has but under another item (the same imported
    /// meeting uploaded from two Macs under two names): not fetched again.
    var knownRemote: Set<String> = []
    /// File name → modification date and size of the .md and chat at the
    /// last scan, so a scan only reads files that changed.
    var signatures: [String: String] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([String: Entry].self, forKey: .entries) ?? [:]
        queue = try c.decodeIfPresent([Job].self, forKey: .queue) ?? []
        cursor = try c.decodeIfPresent(Int.self, forKey: .cursor) ?? 0
        knownRemote = try c.decodeIfPresent(Set<String>.self, forKey: .knownRemote) ?? []
        signatures = try c.decodeIfPresent([String: String].self, forKey: .signatures) ?? [:]
    }

    static let maxAttempts = 12

    /// True when the file is on the server as it is now.
    func isSynced(_ fileName: String, hash: String? = nil) -> Bool {
        guard let entry = entries[fileName] else { return false }
        if let hash, entry.hash != hash { return false }
        return !queue.contains { $0.fileName == fileName }
    }

    /// Queue an upload when the content differs from what was sent.
    @discardableResult
    mutating func noteContent(fileName: String, hash: String) -> Bool {
        if entries[fileName]?.hash == hash { return false }
        enqueue(fileName, .upload)
        return true
    }

    /// A job already waiting for the same file and operation is kept as it
    /// is, so its backoff survives the next scan queueing it again.
    mutating func enqueue(_ fileName: String, _ operation: Operation) {
        if queue.contains(where: { $0.fileName == fileName && $0.operation == operation }) { return }
        queue.removeAll { $0.fileName == fileName }
        if operation == .delete && entries[fileName] == nil { return }
        queue.append(Job(fileName: fileName, operation: operation))
    }

    /// One session file as a scan saw it. `hash` is nil when the file was
    /// not read (unchanged since the last scan, or private).
    struct Scanned: Sendable {
        var fileName: String
        var signature: String
        var hash: String?
    }

    /// Applies a scan of the sessions folder: changed files upload, private
    /// meetings never do (and come off the server if they were synced), and
    /// meetings deleted from this Mac come off the server. `missing` must be
    /// files checked to be gone, not merely unlisted.
    mutating func applyScan(_ files: [Scanned], missing: [String], isPrivate: (String) -> Bool) {
        for file in files {
            if isPrivate(file.fileName) {
                queue.removeAll { $0.fileName == file.fileName && $0.operation == .upload }
                if entries[file.fileName] != nil { enqueue(file.fileName, .delete) }
                signatures[file.fileName] = nil   // read again if it stops being private
                continue
            }
            guard let hash = file.hash else { continue }
            noteContent(fileName: file.fileName, hash: hash)
            signatures[file.fileName] = file.signature
        }
        for name in missing {
            signatures[name] = nil
            if entries[name] != nil { enqueue(name, .delete) } else { drop(name) }
        }
    }

    /// A meeting fetched from the server that this Mac now has as
    /// `fileName`. When that file already belongs to another item (this
    /// Mac uploaded its own copy), keep that link and just remember the
    /// remote one so it isn't fetched again.
    mutating func recordRestored(fileName: String, itemID: String, hash: String, version: Int?) {
        if let existing = entries[fileName], existing.itemID != itemID {
            knownRemote.insert(itemID)
            return
        }
        entries[fileName] = Entry(itemID: itemID, hash: hash, version: version)
        // Hash it on the next scan: a local copy that differs uploads.
        signatures[fileName] = nil
    }

    func nextJob(now: Date) -> Job? {
        queue.first { $0.notBefore <= now }
    }

    mutating func completeUpload(_ fileName: String, itemID: String, hash: String, version: Int?) {
        entries[fileName] = Entry(itemID: itemID, hash: hash, version: version)
        queue.removeAll { $0.fileName == fileName && $0.operation == .upload }
    }

    mutating func completeDelete(_ fileName: String) {
        entries[fileName] = nil
        queue.removeAll { $0.fileName == fileName && $0.operation == .delete }
    }

    /// Drops a job for good (the file is gone, or it can never upload).
    mutating func drop(_ fileName: String) {
        queue.removeAll { $0.fileName == fileName }
    }

    /// Backs the job off: 30 s, 1 min, 2 min … capped at 6 h. After
    /// `maxAttempts` it waits the full 6 h each time rather than giving up,
    /// so a long outage still ends with everything uploaded.
    mutating func fail(_ fileName: String, now: Date) {
        guard let index = queue.firstIndex(where: { $0.fileName == fileName }) else { return }
        var job = queue.remove(at: index)
        job.attempts += 1
        job.notBefore = now.addingTimeInterval(Self.backoff(attempts: job.attempts))
        queue.append(job)
    }

    static func backoff(attempts: Int) -> TimeInterval {
        min(30 * pow(2, Double(max(0, attempts - 1))), 6 * 60 * 60)
    }

    var knownItemIDs: Set<String> { Set(entries.values.map(\.itemID)).union(knownRemote) }
}

/// Before every pass: is the account key this Mac holds still the account's?
/// A missing envelope is usually another device's Start over in progress (it
/// deletes the envelope, then puts a new one): this Mac stops and waits, and
/// never creates an envelope on its own, or it would race that device.
enum SyncKeyCheck: Equatable {
    case current
    /// A different envelope: the key here opens nothing. Ask for the new
    /// recovery key.
    case replaced
    /// No envelope: reset on another device. Wait for the person.
    case missing

    static func decide(envelopeFingerprint: String?, localFingerprint: String?) -> SyncKeyCheck {
        guard let envelopeFingerprint else { return .missing }
        return envelopeFingerprint == localFingerprint ? .current : .replaced
    }

    /// Setup with no envelope on the server: make one only when no reset
    /// from elsewhere is pending (or the person chose "Set up again").
    static func mayCreateEnvelope(resetElsewherePending: Bool) -> Bool {
        !resetElsewherePending
    }
}

/// Restore on a new Mac: which remote items to fetch, and whether a fetched
/// meeting should be written or is already here.
enum SyncRestore {
    enum Decision: Equatable {
        case write
        /// Already on this Mac (same file name, or the same imported
        /// meeting under another name): remember it, don't write.
        case alreadyHere(fileName: String)
        case unsafe
    }

    static func decide(_ payload: SyncMeetingPayload, existingFileNames: Set<String>,
                       existingImportMarkers: [String: String]) -> Decision {
        guard SyncMeetingPayload.isSafeFileName(payload.fileName) else { return .unsafe }
        if existingFileNames.contains(payload.fileName) { return .alreadyHere(fileName: payload.fileName) }
        if let marker = importMarker(in: payload.markdown), let local = existingImportMarkers[marker] {
            return .alreadyHere(fileName: local)
        }
        return .write
    }

    /// The `**Imported-From:**` marker in a session's header, if any: a
    /// Granola or Fireflies meeting imported on both Macs is one meeting.
    static func importMarker(in markdown: String) -> String? {
        for line in markdown.components(separatedBy: .newlines).prefix(12) {
            if line.hasPrefix("**Imported-From:**") {
                return line.dropFirst("**Imported-From:**".count).trimmingCharacters(in: .whitespaces)
            }
            if line.hasPrefix("## ") { break }
        }
        return nil
    }
}
