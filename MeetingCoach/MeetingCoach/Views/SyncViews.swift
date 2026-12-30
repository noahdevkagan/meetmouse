import AppKit
import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI

// Mouse+Rhino Sync on this Mac. Off by default; while off nothing here
// touches the network. Sealing, the ledger and restore rules live in
// Models/SyncCore.swift, the HTTP calls in Engine/SyncService.swift.

/// Device-only Keychain items for Sync: the session token and the account
/// key. Never synchronizable (iCloud Keychain would copy the key off the Mac).
enum SyncKeychain {
    private static let service = "com.coach.MeetingCoach.sync"
    static let sessionAccount = "session"
    static let accountKeyAccount = "account-key"
    /// The recovery key shown at setup, kept until the person ticks "I saved
    /// it": quitting before Done shows it again instead of losing it.
    static let unconfirmedRecoveryAccount = "recovery-key-unconfirmed"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    static func read(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    static func save(_ data: Data, _ account: String) -> Bool {
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(query(account).merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

@MainActor @Observable
final class SyncManager {
    static let shared = SyncManager()

    enum Stage: Equatable {
        case off
        case code
        case subscribe
        case enterRecoveryKey
        case saveRecoveryKey(String)
        /// Another device deleted the envelope (Start over). Wait for the
        /// person: enter the new key, or set up again from this Mac.
        case resetElsewhere
        case on
    }

    private(set) var stage: Stage = .off
    private(set) var email = ""
    private(set) var busy = false
    private(set) var message: String?
    private(set) var messageIsError = false
    /// Uploads refused because Sync lapsed (reads still work for 30 days).
    private(set) var paused = false
    /// Whether Checkout will give this account its free month.
    private(set) var trialAvailable = true
    private(set) var lastSynced: Date?
    private(set) var pendingCount = 0
    /// Meetings whose current content is on the server (sidebar cloud icon).
    private(set) var syncedFiles: Set<String> = []

    static let enabledKey = "syncEnabled"
    static let emailKey = "syncEmail"
    /// `SyncCrypto.envelopeFingerprint` of the envelope the Keychain key
    /// belongs to.
    static let keyFingerprintKey = "syncKeyFingerprint"
    /// Set when the envelope vanished or changed under a running Sync. While
    /// set, setup never creates an envelope on its own (that would race the
    /// device doing Start over); only "Set up again from this Mac" does.
    static let resetElsewhereKey = "syncResetElsewhere"
    nonisolated static let app = "meetmouse"
    /// This Mac's side of the account's team item (SyncTeamState in
    /// SyncCore.swift; Teams are part of Sync, see SyncTeamPayload).
    static let teamStateKey = "syncTeamState"
    static let deviceName = Host.current().localizedName ?? "Mac"

    private let service: SyncService
    private var ledger: SyncLedger
    private var verifier: String?
    private var loop: Task<Void, Never>?
    private var running = false
    private var rerun = false
    private var pollTask: Task<Void, Never>?
    private var setupTask: Task<Void, Never>?

    var isOn: Bool { stage == .on }
    /// Sync is on and the account can write (not lapsed): what creating a
    /// team from this account takes.
    var isWritable: Bool { stage == .on && !paused }

    @ObservationIgnored private var teamState: SyncTeamState = SyncManager.loadTeamState() {
        didSet {
            guard teamState != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(teamState), forKey: Self.teamStateKey)
        }
    }

    private static func loadTeamState() -> SyncTeamState {
        guard let data = UserDefaults.standard.data(forKey: teamStateKey),
              let state = try? JSONDecoder().decode(SyncTeamState.self, from: data) else { return SyncTeamState() }
        return state
    }

    init(service: SyncService = SyncService()) {
        self.service = service
        ledger = Self.loadLedger()
        email = UserDefaults.standard.string(forKey: Self.emailKey) ?? ""
        refreshIndicators()

        NotificationCenter.default.addObserver(
            forName: TeamSpace.notesReady, object: nil, queue: .main
        ) { [weak self] note in
            guard let path = note.userInfo?["path"] as? String else { return }
            Task { @MainActor [weak self] in self?.meetingChanged(URL(fileURLWithPath: path)) }
        }
        NotificationCenter.default.addObserver(
            forName: TranscriptStore.didDeleteMeeting, object: nil, queue: .main
        ) { [weak self] note in
            guard let url = note.object as? URL else { return }
            Task { @MainActor [weak self] in self?.meetingDeleted(url) }
        }
        // Saved with the Private switch on: the scan keeps it off the server.
        NotificationCenter.default.addObserver(
            forName: TeamSpace.savedPrivate, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.syncNow() }
        }

        if UserDefaults.standard.bool(forKey: Self.enabledKey),
           SyncKeychain.read(SyncKeychain.sessionAccount) != nil,
           SyncKeychain.read(SyncKeychain.accountKeyAccount) != nil,
           SyncKeychain.read(SyncKeychain.unconfirmedRecoveryAccount) == nil {
            stage = .on
            startLoop()
        } else if SyncKeychain.read(SyncKeychain.sessionAccount) != nil {
            // Signed in but setup didn't finish (Checkout or the recovery
            // key step): pick up where it stopped.
            Task { await continueSetup() }
        }
    }

    // MARK: Turning Sync on

    func sendCode(to address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.contains("@"), trimmed.contains(".") else {
            return show("Type the email address you want to use for Sync.", error: true)
        }
        let verifier = SyncCrypto.base64URL(SyncCrypto.randomBytes(count: 32))
        let challenge = SyncCrypto.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        run {
            try await self.service.startSignIn(email: trimmed, challenge: challenge)
            if trimmed != self.email {
                // Another account: a reset seen on the old one says nothing here.
                UserDefaults.standard.removeObject(forKey: Self.resetElsewhereKey)
            }
            self.verifier = verifier
            self.email = trimmed
            UserDefaults.standard.set(trimmed, forKey: Self.emailKey)
            self.stage = .code
            self.show("We emailed a 6-digit code to \(trimmed).")
        }
    }

    func verify(code: String) {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { return show("Type the 6-digit code from the email.", error: true) }
        run {
            let token = try await self.service.verify(email: self.email, code: digits, deviceName: Self.deviceName)
            SyncKeychain.save(Data(token.utf8), SyncKeychain.sessionAccount)
            await self.continueSetup()
        }
    }

    /// meetmouse://auth?grant=… from the sign-in email's link.
    func handleAuthURL(_ url: URL) {
        guard let grant = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "grant" })?.value,
              let verifier else {
            return show("That sign-in link is for another window. Type the 6-digit code instead.", error: true)
        }
        run {
            let token = try await self.service.exchange(grant: grant, verifier: verifier, deviceName: Self.deviceName)
            SyncKeychain.save(Data(token.utf8), SyncKeychain.sessionAccount)
            self.verifier = nil
            await self.continueSetup()
        }
    }

    func useDifferentEmail() {
        stopPolling()
        if let token { Task { await service.logout(token: token) } }
        SyncKeychain.delete(SyncKeychain.sessionAccount)
        stage = .off
        message = nil
    }

    func openCheckout() {
        guard let token else { return useDifferentEmail() }
        run {
            NSWorkspace.shared.open(try await self.service.checkoutURL(token: token))
            guard self.stage == .subscribe else { return }   // Manage: the billing page
            self.show("Finish in your browser. This page moves on by itself once Sync is active.")
            self.pollForSubscription()
        }
    }

    func checkSubscription() {
        run { await self.continueSetup() }
    }

    /// "Sync was reset on another device": look again. Goes to the recovery
    /// key step once that device has put its new envelope.
    func checkAfterReset() {
        run {
            await self.continueSetup()
            if self.stage == .resetElsewhere {
                self.show("Sync isn't set up again yet. Finish on the other Mac, or set up again from this Mac.")
            }
        }
    }

    /// The explicit choice to make a new envelope from this Mac after a reset.
    func setUpAgainAfterReset() {
        UserDefaults.standard.removeObject(forKey: Self.resetElsewhereKey)
        run { await self.continueSetup() }
    }

    func enterRecoveryKey(_ text: String) {
        guard let recovery = RecoveryKey.parse(text) else {
            return show("That isn't a recovery key. It's 32 letters and numbers in groups of 4.", error: true)
        }
        guard let token else { return useDifferentEmail() }
        run {
            guard let envelope = try await self.service.keyEnvelope(token: token) else {
                await self.continueSetup()
                return
            }
            do {
                let key = try SyncCrypto.openEnvelope(envelope, recoveryKey: recovery)
                self.saveAccountKey(key, envelope: envelope)
                self.turnOn()
                self.show("Sync is on. Your meetings from your other Mac are coming down now.")
            } catch {
                self.show("That recovery key doesn't match this account. Check it and try again.", error: true)
            }
        }
    }

    func recoveryKeySaved() {
        SyncKeychain.delete(SyncKeychain.unconfirmedRecoveryAccount)
        turnOn()
        show("Sync is on. Your meetings upload in the background.")
    }

    /// Lost recovery key: wipe the envelope and every synced meeting, then
    /// set up fresh from this Mac. Meetings on this Mac are untouched.
    func startOver() {
        guard let token else { return useDifferentEmail() }
        run {
            try await self.service.deleteEverything(token: token)
            self.dropAccountKey()
            UserDefaults.standard.removeObject(forKey: Self.resetElsewhereKey)
            await self.continueSetup()
        }
    }

    /// Where setup goes next, from the server's view of the account. One
    /// at a time: the Checkout poll and "check again" can both ask, and a
    /// second pass racing the first would hit its own envelope's 409. The
    /// work runs in its own task, so cancelling a caller (the poll) can't
    /// cancel it halfway.
    private func continueSetup() async {
        if let setupTask { return await setupTask.value }
        let task = Task { @MainActor in await self.continueSetupOnce() }
        setupTask = task
        await task.value
        setupTask = nil
    }

    private func continueSetupOnce() async {
        guard let token else { stage = .off; return }
        do {
            let me = try await service.me(token: token)
            email = me.email
            trialAvailable = me.trialAvailable ?? true
            guard me.entitled else {
                if stage != .subscribe { stage = .subscribe }
                return
            }
            // No stopPolling() here: this may be running for the poll, which
            // ends by itself once the stage leaves .subscribe.
            let envelope = try await service.keyEnvelope(token: token)
            if let envelope, SyncKeychain.read(SyncKeychain.accountKeyAccount) != nil,
               UserDefaults.standard.string(forKey: Self.keyFingerprintKey) != SyncCrypto.envelopeFingerprint(envelope) {
                // A key from before a Start over (here or on another Mac) or
                // from another account: it opens nothing on the server.
                dropAccountKey()
            }
            if envelope != nil { UserDefaults.standard.removeObject(forKey: Self.resetElsewhereKey) }
            let localKey = SyncKeychain.read(SyncKeychain.accountKeyAccount)
            switch (envelope, localKey) {
            case (.some, .some):
                if let unconfirmed = SyncKeychain.read(SyncKeychain.unconfirmedRecoveryAccount)
                    .flatMap({ String(data: $0, encoding: .utf8) }) {
                    // Quit before "I saved it": show the same key again.
                    stage = .saveRecoveryKey(unconfirmed)
                } else {
                    // This Mac already holds the key (turned Sync off and on).
                    turnOn()
                }
            case (.some, .none):
                stage = .enterRecoveryKey
            case (.none, _) where !SyncKeyCheck.mayCreateEnvelope(
                resetElsewherePending: UserDefaults.standard.bool(forKey: Self.resetElsewhereKey)):
                // Reset on another Mac that hasn't put its new envelope yet
                // (or never will). Making one here would race it.
                stage = .resetElsewhere
            case (.none, _):
                // First Mac on this account, or after Start over. A key left
                // in Keychain can't be wrapped again without its old
                // recovery key, so start a new one.
                let accountKey = SyncCrypto.randomBytes(count: 32)
                let recovery = RecoveryKey.generate()
                let sealed = try SyncCrypto.makeEnvelope(accountKey: accountKey, recoveryKey: recovery)
                do {
                    try await service.putKeyEnvelope(sealed, token: token)
                } catch SyncService.Failure.conflict {
                    stage = .enterRecoveryKey
                    return
                }
                dropAccountKey()
                saveAccountKey(accountKey, envelope: sealed)
                let shown = RecoveryKey.format(recovery)
                SyncKeychain.save(Data(shown.utf8), SyncKeychain.unconfirmedRecoveryAccount)
                stage = .saveRecoveryKey(shown)
            }
        } catch SyncService.Failure.signedOut {
            SyncKeychain.delete(SyncKeychain.sessionAccount)
            stage = .off
            show("Your sign-in expired. Type your email to sign in again.", error: true)
        } catch {
            show(Self.describe(error), error: true)
        }
    }

    private func pollForSubscription() {
        stopPolling()
        pollTask = Task { [weak self] in
            for _ in 0..<120 {   // 10 minutes
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.stage == .subscribe else { return }
                await self.continueSetup()
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func saveAccountKey(_ key: Data, envelope: SyncKeyEnvelope) {
        SyncKeychain.save(key, SyncKeychain.accountKeyAccount)
        UserDefaults.standard.set(SyncCrypto.envelopeFingerprint(envelope), forKey: Self.keyFingerprintKey)
    }

    /// Forgets the account key and everything recorded under it. Meetings
    /// on this Mac are untouched.
    private func dropAccountKey() {
        SyncKeychain.delete(SyncKeychain.accountKeyAccount)
        SyncKeychain.delete(SyncKeychain.unconfirmedRecoveryAccount)
        UserDefaults.standard.removeObject(forKey: Self.keyFingerprintKey)
        ledger = SyncLedger()
        saveLedger()
        syncedFiles = []
        pendingCount = 0
    }

    private func turnOn() {
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        stage = .on
        paused = false
        startLoop()
    }

    /// Stops all uploads and downloads. Meetings on this Mac and on the
    /// server stay; the key stays in Keychain so turning on again is quick.
    func turnOff() {
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        loop?.cancel()
        loop = nil
        stopPolling()
        if let token { Task { await service.logout(token: token) } }
        SyncKeychain.delete(SyncKeychain.sessionAccount)
        stage = .off
        syncedFiles = []
        show("Sync is off. Nothing leaves this Mac.")
    }

    // MARK: The sync loop

    private var token: String? {
        SyncKeychain.read(SyncKeychain.sessionAccount).flatMap { String(data: $0, encoding: .utf8) }
    }

    private var accountKey: Data? { SyncKeychain.read(SyncKeychain.accountKeyAccount) }

    /// A fresh one-time link to app.meetmouse.com that opens already
    /// unlocked (see SyncCrypto.sealPairing). nil, with a message, on failure.
    func makeWebPairingURL() async -> URL? {
        guard let token, let accountKey else {
            show("Sign in to Sync on this Mac first.", error: true)
            return nil
        }
        let secret = SyncCrypto.randomBytes(count: 32)
        do {
            let wrapped = try SyncCrypto.sealPairing(accountKey: accountKey, secret: secret)
            let id = try await service.createPairing(wrapped: wrapped, token: token)
            return SyncCrypto.webPairingURL(webApp: SyncCrypto.webAppBase(apiBase: service.baseURL),
                                            pairingID: id, secret: secret)
        } catch {
            show(Self.describe(error), error: true)
            return nil
        }
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                try? await Task.sleep(for: .seconds(5 * 60))
            }
        }
    }

    func syncNow() async {
        guard stage == .on else { return }
        if running { rerun = true; return }
        running = true
        defer { running = false }
        repeat {
            rerun = false
            guard await keyStillCurrent() else { break }
            await scan()
            await pull()
            await adoptTeam()
            await syncTeam()
            await drainQueue()
        } while rerun && stage == .on
        refreshIndicators()
    }

    /// Start over on another Mac replaces the envelope (and wipes the
    /// items); a Mac still holding the old key would upload meetings nobody
    /// else can open, and read nothing. Checked before every pass.
    private func keyStillCurrent() async -> Bool {
        guard let token else { return false }
        let envelope: SyncKeyEnvelope?
        do {
            envelope = try await service.keyEnvelope(token: token)
        } catch SyncService.Failure.signedOut {
            signedOut()
            return false
        } catch {
            return true   // offline or a hiccup: the uploads will just retry
        }
        let check = SyncKeyCheck.decide(
            envelopeFingerprint: envelope.map(SyncCrypto.envelopeFingerprint),
            localFingerprint: UserDefaults.standard.string(forKey: Self.keyFingerprintKey))
        if check == .current { return true }
        // Replaced or missing: the key here opens nothing new. Stop, and never
        // make an envelope from here without the person asking (a missing one
        // is usually another Mac's Start over between its delete and its put).
        dropAccountKey()
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        UserDefaults.standard.set(true, forKey: Self.resetElsewhereKey)
        if check == .replaced {
            stage = .enterRecoveryKey
            show("Sync was reset on another Mac. Enter the new recovery key to keep syncing.", error: true)
        } else {
            stage = .resetElsewhere
            show("Sync was reset on another Mac. Enter the new recovery key once it's set up there, or set up again from this Mac.", error: true)
        }
        return false
    }

    private func signedOut() {
        stage = .off
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        SyncKeychain.delete(SyncKeychain.sessionAccount)
        show("Sync signed out. Type your email to sign in again.", error: true)
    }

    /// A meeting's notes were written: upload it now.
    func meetingChanged(_ url: URL) {
        guard stage == .on else { return }
        Task { await syncNow() }
    }

    /// Queued even while Sync is off (nothing is sent until it's on), so
    /// a meeting deleted then never lingers on the server.
    func meetingDeleted(_ url: URL) {
        ledger.enqueue(url.lastPathComponent, .delete)
        saveLedger()
        guard stage == .on else { return }
        Task { await syncNow() }
    }

    /// Queues every session file whose content differs from what was sent
    /// (the backfill of older meetings, and edits or notes written later),
    /// keeps private meetings off the server and takes deleted ones off.
    /// Files whose size and date haven't changed since the last scan aren't
    /// read again.
    private func scan() async {
        let dir = AppSupport.sessionsDir
        let known = ledger.signatures
        let tracked = Set(ledger.entries.keys).union(ledger.queue.map(\.fileName))
        let result = await Task.detached { Self.scanFiles(in: dir, known: known, tracked: tracked) }.value
        let team = TeamSpace.shared
        ledger.applyScan(result.files, missing: result.missing,
                         isPrivate: { team.isPrivate(dir.appendingPathComponent($0)) })
        saveLedger()
    }

    private func drainQueue() async {
        guard let token, let accountKey else { return }
        let dir = AppSupport.sessionsDir
        while stage == .on, !paused, let job = ledger.nextJob(now: Date()) {
            let itemID = ledger.entries[job.fileName]?.itemID
                ?? SyncCrypto.itemID(accountKey: accountKey, app: Self.app, fileName: job.fileName)
            do {
                switch job.operation {
                case .upload:
                    let file = dir.appendingPathComponent(job.fileName)
                    if TeamSpace.shared.isPrivate(file) {
                        ledger.drop(job.fileName)   // the next scan deletes it if it was synced
                        continue
                    }
                    guard let prepared = try await Task.detached(operation: {
                        try Self.sealedMeeting(at: file, accountKey: accountKey, itemID: itemID)
                    }).value else {
                        ledger.drop(job.fileName)   // gone or unreadable
                        continue
                    }
                    let result = try await service.putItem(prepared.blob, itemID: itemID, token: token)
                    ledger.completeUpload(job.fileName, itemID: itemID, hash: prepared.hash, version: result.version)
                case .delete:
                    try await service.deleteItem(itemID: itemID, token: token)
                    ledger.completeDelete(job.fileName)
                }
                lastSynced = Date()
            } catch SyncService.Failure.needsSubscription {
                paused = true
            } catch SyncService.Failure.signedOut {
                signedOut()
            } catch SyncError.tooLarge {
                ledger.drop(job.fileName)
            } catch {
                ledger.fail(job.fileName, now: Date())
            }
            saveLedger()
            refreshIndicators()
        }
    }

    /// Downloads meetings this Mac doesn't have (restore on a new Mac, and
    /// meetings recorded on another Mac). Never deletes or overwrites a
    /// local file. The cursor only moves past items that were restored or
    /// deliberately skipped; a network or disk failure stops the pass, and
    /// the next one starts again at that item.
    private func pull() async {
        guard let token, let accountKey else { return }
        let dir = AppSupport.sessionsDir
        // Team items only mark a candidate here (SyncTeamState); adopting
        // waits for adoptTeam after the pull, so a switch's delete of the old
        // team (later in the list, or in a later pass) is seen first, and a
        // team item this Mac couldn't take yet is remembered, not skipped.
        defer { saveLedger() }
        do {
            while stage == .on {
                let page = try await service.changes(since: ledger.cursor, token: token)
                paused = !page.writable
                for change in page.items {
                    var isTeam = false
                    if !change.deleted, !ledger.knownItemIDs.contains(change.id) {
                        do {
                            // nil: deleted since the list was made.
                            let blob = try await service.getItem(itemID: change.id, token: token)
                            if let blob, Self.openTeam(blob, itemID: change.id, accountKey: accountKey) != nil {
                                isTeam = true
                            } else if let blob, let restored = try await Task.detached(operation: {
                                   try Self.restore(blob, itemID: change.id, accountKey: accountKey, into: dir)
                               }).value {
                                ledger.recordRestored(fileName: restored.fileName, itemID: change.id,
                                                      hash: restored.hash, version: change.version)
                            }
                        } catch is SyncError {
                            // Can never open (damaged, or not sealed with this
                            // key): skip it rather than block every later item.
                        } catch is DecodingError {
                        }
                    }
                    if teamState.observe(itemID: change.id, deleted: change.deleted, isTeam: isTeam) {
                        teamLeftElsewhere()
                    }
                    ledger.cursor = max(ledger.cursor, change.seq)
                }
                ledger.cursor = max(ledger.cursor, page.cursor)
                saveLedger()
                if !page.more { break }
            }
        } catch SyncService.Failure.needsSubscription {
            paused = true
        } catch {
            // Offline, a server hiccup or a full disk: the next pass picks up
            // from the cursor, which stopped at this item.
        }
    }

    // MARK: Team membership (Teams are part of Sync)

    nonisolated static func openTeam(_ blob: Data, itemID: String, accountKey: Data) -> SyncTeamPayload? {
        guard let data = try? SyncCrypto.open(blob, accountKey: accountKey, app: app, itemID: itemID),
              SyncTeamPayload.kind(of: data) == "team" else { return nil }
        return try? SyncTeamPayload.decode(data)
    }

    private func teamItemID(_ teamID: String, accountKey: Data) -> String {
        SyncCrypto.itemID(accountKey: accountKey, app: Self.app, fileName: SyncTeamPayload.fileName(teamID: teamID))
    }

    /// A team another Mac on this account created or joined (the newest one
    /// not yet taken). A Mac on no team joins it; a Mac on another team keeps
    /// that one, and the candidate waits: if that Mac's team item is deleted
    /// later (another Mac switched), this one has no team and adopts it then.
    private func adoptTeam() async {
        guard let token, let accountKey else { return }
        let current = TeamSpace.shared.membership.map { teamItemID($0.teamID, accountKey: accountKey) }
        guard let candidate = teamState.adoptable(currentItemID: current) else { return }
        do {
            guard let blob = try await service.getItem(itemID: candidate, token: token),
                  let team = Self.openTeam(blob, itemID: candidate, accountKey: accountKey) else {
                teamState.resolveCandidate(as: nil)   // gone, or not a team after all
                return
            }
            try TeamSpace.shared.adopt(team)
            teamState.resolveCandidate(as: candidate, hash: (try? team.encoded()).map(SyncCrypto.sha256Hex))
        } catch {
            // Offline, or the membership couldn't be saved: next pass.
        }
    }

    /// The account's team item was deleted on another Mac: it left (or
    /// switched teams), and the account's membership goes with it.
    private func teamLeftElsewhere() {
        if TeamSpace.shared.membership != nil { TeamSpace.shared.leave(propagate: false) }
    }

    /// Puts this Mac's team membership up as a sealed item, and deletes the
    /// ones it no longer has (after Leave, or the old team after a switch).
    /// A failed delete stays in `pendingDeletes` and is retried every pass,
    /// so an old team item never lingers for other Macs to adopt.
    private func syncTeam() async {
        guard let token, let accountKey else { return }
        let membership = TeamSpace.shared.membership
        if let membership {
            let payload = SyncTeamPayload(membership)
            let itemID = teamItemID(membership.teamID, accountKey: accountKey)
            if let data = try? payload.encoded() {
                let hash = SyncCrypto.sha256Hex(data)
                if teamState.itemID != itemID || teamState.hash != hash {
                    do {
                        let blob = try SyncCrypto.seal(data, accountKey: accountKey, app: Self.app, itemID: itemID)
                        _ = try await service.putItem(blob, itemID: itemID, token: token)
                        teamState.put(itemID, hash: hash)
                    } catch {
                        // Offline or lapsed: the next pass tries again.
                    }
                }
            }
        }
        for id in teamState.toDelete(onTeam: membership != nil) {
            do {
                try await service.deleteItem(itemID: id, token: token)
                teamState.deleted(id)
            } catch SyncService.Failure.notFound {
                teamState.deleted(id)
            } catch {
                // Offline: keep it and try again next pass.
            }
        }
    }

    /// Where TeamSpace creates a team from this account; nil when Sync is
    /// off on this Mac.
    /// Only while the account can write: a lapsed account (paused) would
    /// get 402, so a license holder creates the old way instead.
    func teamCreate() -> TeamService.SyncCreate? {
        guard isWritable, let token else { return nil }
        return service.teamCreate(token: token)
    }

    /// Members of a team from before Sync get a year of Sync free.
    func claimTeamYear() {
        guard let membership = TeamSpace.shared.membership,
              let secret = WebShareCrypto.dataFromBase64URL(membership.secret) else { return }
        run {
            guard let token = self.token else { return self.useDifferentEmail() }
            let outcome = try await self.service.claimTeamYear(
                teamID: membership.teamID, teamAccessToken: TeamCrypto.accessToken(secret: secret), token: token)
            switch outcome {
            case let .freeUntil(until):
                await self.continueSetup()
                self.show("Sync is free until \(until.formatted(date: .abbreviated, time: .omitted)). Thanks for being on a team early.")
            case let .refused(reason):
                self.show(reason, error: true)
            }
        }
    }

    private func refreshIndicators() {
        guard stage == .on else { syncedFiles = []; pendingCount = 0; return }
        let queued = Set(ledger.queue.map(\.fileName))
        syncedFiles = Set(ledger.entries.keys).subtracting(queued)
        pendingCount = ledger.queue.filter { $0.operation == .upload }.count
    }

    func isSynced(_ url: URL) -> Bool { syncedFiles.contains(url.lastPathComponent) }

    // MARK: File work (off the main actor)

    nonisolated static func payload(for file: URL) -> SyncMeetingPayload? {
        guard let markdown = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let stem = file.deletingPathExtension()
        let meta = TranscriptStore.metadataByParsing(file)
        return SyncMeetingPayload(
            fileName: file.lastPathComponent, markdown: markdown,
            sidecar: try? String(contentsOf: stem.appendingPathExtension("json"), encoding: .utf8),
            chat: try? String(contentsOf: stem.appendingPathExtension("chat.json"), encoding: .utf8),
            title: meta?.title, startedAt: meta?.startedAt, durationMin: meta?.durationMin,
            participants: meta?.participants)
    }

    struct ScanResult: Sendable {
        var files: [SyncLedger.Scanned]
        var missing: [String]
    }

    /// Every session file with its size+date signature; only files whose
    /// signature changed are read and hashed.
    /// `missing` lists tracked files checked to be gone from disk, so an
    /// unreadable folder listing never deletes anything from the server.
    nonisolated static func scanFiles(in dir: URL, known: [String: String],
                                      tracked: Set<String>) -> ScanResult {
        let files = TranscriptSearch.sessionFiles(in: dir).map { file -> SyncLedger.Scanned in
            let name = file.lastPathComponent
            let signature = signature(of: file)
            guard known[name] != signature,
                  let markdown = try? String(contentsOf: file, encoding: .utf8) else {
                return .init(fileName: name, signature: signature, hash: nil)
            }
            let chat = try? String(contentsOf: file.deletingPathExtension().appendingPathExtension("chat.json"),
                                   encoding: .utf8)
            return .init(fileName: name, signature: signature,
                         hash: SyncMeetingPayload.contentHash(markdown: markdown, chat: chat))
        }
        let listed = Set(files.map(\.fileName))
        let missing = tracked.subtracting(listed).filter {
            !FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
        return ScanResult(files: files, missing: missing.sorted())
    }

    nonisolated static func signature(of file: URL) -> String {
        [file, file.deletingPathExtension().appendingPathExtension("chat.json")].map { url in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "-" }
            let date = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(date):\((attributes[.size] as? NSNumber)?.intValue ?? 0)"
        }.joined(separator: "|")
    }

    struct Sealed: Sendable { let blob: Data; let hash: String }

    nonisolated static func sealedMeeting(at file: URL, accountKey: Data, itemID: String) throws -> Sealed? {
        guard let payload = payload(for: file) else { return nil }
        let blob = try SyncCrypto.seal(payload.encoded(), accountKey: accountKey, app: app, itemID: itemID)
        return Sealed(blob: blob, hash: payload.contentHash)
    }

    struct Restored: Sendable { let fileName: String; let hash: String }

    /// Opens one downloaded meeting and writes it as an ordinary session
    /// file, unless this Mac already has it.
    nonisolated static func restore(_ blob: Data, itemID: String, accountKey: Data,
                                    into dir: URL) throws -> Restored? {
        let payload = try SyncMeetingPayload.decode(
            SyncCrypto.open(blob, accountKey: accountKey, app: app, itemID: itemID))
        let existing = Set(TranscriptSearch.sessionFiles(in: dir).map(\.lastPathComponent))
        let markers = GranolaImporter.existingImportMarkers(in: dir).mapValues(\.lastPathComponent)
        switch SyncRestore.decide(payload, existingFileNames: existing, existingImportMarkers: markers) {
        case .unsafe:
            return nil
        case .alreadyHere(let fileName):
            // Remember it under the local name so it isn't fetched again;
            // the hash is the remote one, so a differing local copy uploads.
            return Restored(fileName: fileName, hash: payload.contentHash)
        case .write:
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent(payload.fileName)
            try payload.markdown.write(to: file, atomically: true, encoding: .utf8)
            if let chat = payload.chat {
                try? chat.write(to: file.deletingPathExtension().appendingPathExtension("chat.json"),
                                atomically: true, encoding: .utf8)
            }
            // Index it like any meeting, then keep the original sidecar.
            if let meta = TranscriptStore.metadataByParsing(file) { TranscriptStore.record(meta, for: file) }
            if let sidecar = payload.sidecar {
                try? sidecar.write(to: file.deletingPathExtension().appendingPathExtension("json"),
                                   atomically: true, encoding: .utf8)
            }
            return Restored(fileName: payload.fileName, hash: payload.contentHash)
        }
    }

    // MARK: Ledger on disk

    private static var ledgerURL: URL { AppSupport.root.appendingPathComponent("sync-ledger.json") }

    private static func loadLedger() -> SyncLedger {
        guard let data = try? Data(contentsOf: ledgerURL),
              let ledger = try? JSONDecoder().decode(SyncLedger.self, from: data) else { return SyncLedger() }
        return ledger
    }

    private func saveLedger() {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        try? FileManager.default.createDirectory(at: AppSupport.root, withIntermediateDirectories: true)
        try? data.write(to: Self.ledgerURL, options: .atomic)
    }

    // MARK: Messages

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        message = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await work() } catch { show(Self.describe(error), error: true) }
        }
    }

    private func show(_ text: String, error: Bool = false) {
        message = text
        messageIsError = error
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case SyncService.Failure.signedOut: return "That code didn't work or has expired. Send a new one."
        case SyncService.Failure.needsSubscription: return "Sync needs an active subscription."
        case SyncService.Failure.server(_, let message?): return message
        case SyncService.Failure.server(let status, nil): return "The Sync server answered \(status). Try again in a minute."
        case let error as URLError where error.code == .notConnectedToInternet: return "You're offline. Try again when you're connected."
        default: return "Something went wrong: \(error.localizedDescription)"
        }
    }
}

// MARK: - Settings → Sync

struct SyncSettingsView: View {
    var body: some View {
        Form { SyncSettingsSection() }
            .formStyle(.grouped)
    }
}

struct SyncSettingsSection: View {
    @State private var sync = SyncManager.shared
    @State private var emailText = SyncManager.shared.email
    @State private var code = ""
    @State private var recovery = ""
    @State private var savedKey = false
    @State private var confirmingStartOver = false
    @State private var confirmingOff = false
    @State private var confirmingSetUpAgain = false
    @State private var showingQR = false
    @State private var qrURL: URL?

    var body: some View {
        switch sync.stage {
        case .off:
            Section("Mouse+Rhino Sync") {
                Text("Back up your meetings and read them on any Mac or the web. Encrypted on this Mac first: we store only scrambled data we can't read. 30 days free with no card, then $5/month, and it covers Rhino too.")
                    .font(.callout)
                // Prompts on every field: an empty field in a grouped form draws nothing.
                LabeledContent("Email") {
                    TextField("Email", text: $emailText, prompt: Text("you@example.com"))
                        .textContentType(.emailAddress)
                        .syncField()
                        .onSubmit { sync.sendCode(to: emailText) }
                }
                Button("Turn on Sync") { sync.sendCode(to: emailText) }
                    .buttonStyle(.borderedProminent).tint(Dorado.dollar)
                    .disabled(sync.busy)
                statusLine
            }
        case .code:
            Section("Check your email") {
                LabeledContent("Email") { Text(sync.email) }
                LabeledContent("Code") {
                    TextField("Code", text: $code, prompt: Text("6-digit code"))
                        .syncField()
                        .onSubmit { sync.verify(code: code) }
                }
                Button("Continue") { sync.verify(code: code) }
                    .buttonStyle(.borderedProminent).tint(Dorado.dollar)
                    .disabled(sync.busy)
                Button("Use a different email") { sync.useDifferentEmail() }
                    .buttonStyle(.link)
                statusLine
            }
        case .subscribe:
            Section(sync.trialAvailable ? "Start your free 30 days" : "Restart Sync") {
                LabeledContent("Signed in as") { Text(sync.email) }
                Text(sync.trialAvailable
                     ? "Free for 30 days, no card needed. After that Sync is $5/month if you add a card; if you don't, it just stops."
                     : "Your free trial has been used. Sync is $5/month, starting today. Cancel any time in the billing page.")
                    .font(.callout)
                Button(sync.trialAvailable ? "Start 30 days free…" : "Subscribe…") { sync.openCheckout() }
                    .buttonStyle(.borderedProminent).tint(Dorado.dollar)
                    .disabled(sync.busy)
                if let team = TeamSpace.shared.membership {
                    Button("On \(team.teamName) from before Sync? Claim your free year") { sync.claimTeamYear() }
                        .disabled(sync.busy)
                }
                Button("I've finished, check again") { sync.checkSubscription() }
                    .disabled(sync.busy)
                Button("Use a different email") { sync.useDifferentEmail() }
                    .buttonStyle(.link)
                statusLine
            }
        case .enterRecoveryKey:
            Section("Enter your recovery key") {
                Text("Sync is already set up on this account (in Rhino or on another Mac). Type the recovery key you saved then; it unlocks your meetings on this Mac.")
                    .font(.callout)
                TextField("Recovery key", text: $recovery, prompt: Text("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX"))
                    .font(.system(.body, design: .monospaced))
                    .syncField()
                    .onSubmit { sync.enterRecoveryKey(recovery) }
                Button("Unlock") { sync.enterRecoveryKey(recovery) }
                    .buttonStyle(.borderedProminent).tint(Dorado.dollar)
                    .disabled(sync.busy)
                Button("Lost it? Start over…") { confirmingStartOver = true }
                    .buttonStyle(.link)
                    .confirmationDialog("Start over?", isPresented: $confirmingStartOver, titleVisibility: .visible) {
                        Button("Delete synced meetings and start over", role: .destructive) { sync.startOver() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Without the recovery key nobody, including us, can read your synced meetings. Starting over deletes them from Sync and uploads this Mac's meetings fresh. Meetings saved on your Macs are not touched.")
                    }
                statusLine
            }
        case .resetElsewhere:
            Section("Sync was reset on another Mac") {
                Text("Someone chose Start over on another Mac, so this Mac stopped syncing. Once it's set up there, enter the new recovery key here. Or set up again from this Mac, which replaces that setup and gives you a new recovery key.")
                    .font(.callout)
                Button("Enter the new recovery key") { sync.checkAfterReset() }
                    .buttonStyle(.borderedProminent).tint(Dorado.dollar)
                    .disabled(sync.busy)
                Button("Set up again from this Mac…") { confirmingSetUpAgain = true }
                    .buttonStyle(.link)
                    .confirmationDialog("Set up Sync again from this Mac?", isPresented: $confirmingSetUpAgain,
                                        titleVisibility: .visible) {
                        Button("Set up again") { sync.setUpAgainAfterReset() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("If the other Mac is still setting up, wait for it and enter its recovery key instead. Two setups at once leave one Mac with a key that opens nothing.")
                    }
                statusLine
            }
        case .saveRecoveryKey(let key):
            Section("Save your recovery key") {
                Text("You need this to read your meetings on another Mac or on the web. We can't show it again or reset it, because we never have it.")
                    .font(.callout)
                Text(key)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                Button("Copy recovery key") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(key, forType: .string)
                }
                Toggle("I saved it somewhere safe, like a password manager", isOn: $savedKey)
                Button("Done") { sync.recoveryKeySaved() }
                    .buttonStyle(.borderedProminent).tint(Dorado.dollar)
                    .disabled(!savedKey)
            }
        case .on:
            Section("Mouse+Rhino Sync") {
                LabeledContent("Account") { Text(sync.email) }
                LabeledContent("Status") { Text(statusText) }
                HStack {
                    Button("Sync now") { Task { await sync.syncNow() } }
                    Button("Manage subscription…") { sync.openCheckout() }
                    Spacer()
                    Button("Turn off…") { confirmingOff = true }
                }
                .confirmationDialog("Turn off Sync?", isPresented: $confirmingOff, titleVisibility: .visible) {
                    Button("Turn off Sync") { sync.turnOff() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This Mac stops uploading and downloading. Meetings already synced stay in your account.")
                }
                HStack {
                    Button("Open on the web") {
                        Task {
                            if let url = await sync.makeWebPairingURL() { NSWorkspace.shared.open(url) }
                        }
                    }
                    Button(showingQR ? "Hide QR code" : "Show QR code for your phone") {
                        if showingQR {
                            showingQR = false
                            qrURL = nil
                        } else {
                            Task {
                                // Each QR is a new one-time link.
                                qrURL = await sync.makeWebPairingURL()
                                showingQR = qrURL != nil
                            }
                        }
                    }
                }
                if showingQR, let url = qrURL {
                    PairingQRCode(text: url.absoluteString)
                        .frame(maxWidth: .infinity)
                    Text("Scan with your phone's camera to read your meetings there. The code works once, for 10 minutes, and only on a phone signed in to this account. It hides after a minute.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                statusLine
                Text("Each meeting (notes, AI review, transcript) is encrypted on this Mac and uploaded when it ends; older meetings upload in the background. A cloud icon in the sidebar means a meeting is synced. Meetings you keep Private never sync, and making a synced meeting Private takes it out of Sync. Deleting a meeting here deletes it from Sync, not from your other Macs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .task(id: showingQR) {
                guard showingQR else { return }
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled {
                    showingQR = false
                    qrURL = nil
                }
            }
        }
    }

    private var statusText: String {
        if sync.paused { return "Paused: subscription ended (your synced meetings stay readable for 30 days)" }
        if sync.pendingCount > 0 { return "Uploading \(sync.pendingCount) meeting\(sync.pendingCount == 1 ? "" : "s")…" }
        if let last = sync.lastSynced { return "Up to date, \(last.formatted(.relative(presentation: .named)))" }
        return "Up to date"
    }

    @ViewBuilder private var statusLine: some View {
        if let message = sync.message {
            Text(message)
                .font(.caption)
                .foregroundStyle(sync.messageIsError ? .red : .secondary)
        }
    }
}

private extension View {
    /// A visible box: a plain field in a grouped form looks like static text.
    func syncField() -> some View {
        textFieldStyle(.roundedBorder).labelsHidden().multilineTextAlignment(.leading)
    }
}

/// QR code for the web app's pairing link, drawn crisp at any size.
struct PairingQRCode: View {
    let text: String

    var body: some View {
        if let image = Self.image(for: text) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: 180, height: 180)
                .padding(8)
                .background(Color.white)
                .accessibilityLabel("QR code that opens your meetings on the web")
        }
    }

    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// The small cloud next to a synced meeting in the sidebar.
struct SyncedBadge: View {
    let url: URL
    @State private var sync = SyncManager.shared

    var body: some View {
        if sync.isOn && sync.isSynced(url) {
            Image(systemName: "checkmark.icloud")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help("Synced")
                .accessibilityLabel("Synced")
        }
    }
}

extension SyncTeamPayload {
    init(_ membership: TeamMembership) {
        self.init(teamID: membership.teamID, secret: membership.secret, teamName: membership.teamName,
                  memberName: membership.memberName, memberID: membership.memberID,
                  apiBaseURL: membership.apiBaseURL, pageBaseURL: membership.pageBaseURL)
    }
}
