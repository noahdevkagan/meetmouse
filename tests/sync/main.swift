import CryptoKit
import Foundation

private var failed = false

private func check(_ condition: Bool, _ label: String, _ detail: String = "") {
    print("sync \(label): \(condition ? "PASS" : "FAIL\(detail.isEmpty ? "" : " — \(detail)")")")
    if !condition { failed = true }
}

@main
struct SyncTests {
    static func main() throws {
        // Vectors shared with web-share/test/sync.test.mjs: account key is
        // bytes 0..31, recovery key 100..119, salt 0x10..0x1f, nonce 0xa0..0xab.
        let accountKey = Data((0..<32).map { UInt8($0) })
        let recovery = Data((0..<20).map { UInt8(100 + $0) })
        let salt = Data((0..<16).map { UInt8(0x10 + $0) })
        let nonce = try AES.GCM.Nonce(data: Data((0..<12).map { UInt8(0xa0 + $0) }))

        check(SyncCrypto.base64URL(SyncCrypto.itemsKey(accountKey: accountKey))
                == "7aH-bMMP_JwPySR1KUpMoMtE2rNNGxQpdZUtXd8h4zE", "items key matches WebCrypto")
        let id = SyncCrypto.itemID(accountKey: accountKey, app: "meetmouse",
                                   fileName: "2026-01-02T10-00_demo.md")
        check(id == "5Xvq7xibLB8LR49xYwt24A", "item id matches WebCrypto", id)
        // Same vectors as web-share/test/app.test.mjs (the one-time pairing).
        let secret = Data((0x40...0x5f).map { UInt8($0) })
        let wrapped = try SyncCrypto.sealPairing(accountKey: accountKey, secret: secret,
                                                 nonce: AES.GCM.Nonce(data: Data((0xa0...0xab).map { UInt8($0) })))
        check(wrapped == "oKGio6SlpqeoqaqrtI9N3DNo2gUqMVLu_3-QptCQGG0z6s2GXIqzV0uYTyN2Hz3fSeQwweNpzWQTtrOn",
              "pairing seals the items key under the one-time secret", wrapped)
        let webApp = SyncCrypto.webAppBase(apiBase: URL(string: "https://meetmouse.com")!)
        let pairing = SyncCrypto.webPairingURL(webApp: webApp, pairingID: "AAAAAAAAAAAAAAAAAAAAAA", secret: secret)
        check(pairing?.absoluteString
              == "https://app.meetmouse.com/#pair=AAAAAAAAAAAAAAAAAAAAAA.QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl8",
              "pairing link carries only the id and the secret", pairing?.absoluteString ?? "nil")
        check(!(pairing?.absoluteString ?? "").contains("7aH-bMMP_JwPySR1KUpMoMtE2rNNGxQpdZUtXd8h4zE"),
              "the items key is not in the link")
        let local = SyncCrypto.webAppBase(apiBase: URL(string: "http://localhost:8787")!)
        check(local.absoluteString == "http://localhost:8787", "a local Worker serves the web app itself")
        check(id.count == 22, "item id is 22 characters (the Worker's route shape)")
        check(SyncCrypto.itemID(accountKey: accountKey, app: "rhino", fileName: "2026-01-02T10-00_demo.md") != id,
              "the same file name in another app is another item")

        let blob = try SyncCrypto.seal(Data(#"{"hello":"sync"}"#.utf8), accountKey: accountKey,
                                       app: "meetmouse", itemID: id, nonce: nonce)
        check(SyncCrypto.base64URL(blob) == "AaChoqOkpaanqKmqqw4WOW6HbKpOHjUv7qF8xUlZdnZu6NktcvHWkZyubQvc",
              "sealed blob matches WebCrypto", SyncCrypto.base64URL(blob))
        check(try SyncCrypto.open(blob, accountKey: accountKey, app: "meetmouse", itemID: id)
                == Data(#"{"hello":"sync"}"#.utf8), "blob opens")
        check((try? SyncCrypto.open(blob, accountKey: accountKey, app: "meetmouse", itemID: "x" + id.dropFirst())) == nil,
              "a blob moved to another item id doesn't open")
        check((try? SyncCrypto.open(blob, accountKey: Data(repeating: 9, count: 32), app: "meetmouse", itemID: id)) == nil,
              "another account's key doesn't open it")
        var tampered = blob
        tampered[tampered.count - 1] ^= 1
        check((try? SyncCrypto.open(tampered, accountKey: accountKey, app: "meetmouse", itemID: id)) == nil,
              "a flipped bit is rejected")
        let fresh1 = try SyncCrypto.seal(Data("same".utf8), accountKey: accountKey, app: "meetmouse", itemID: id)
        let fresh2 = try SyncCrypto.seal(Data("same".utf8), accountKey: accountKey, app: "meetmouse", itemID: id)
        check(fresh1 != fresh2 && fresh1.first == 1, "every seal gets a fresh nonce")
        check((try? SyncCrypto.seal(Data(count: SyncCrypto.maxBlobBytes), accountKey: accountKey,
                                    app: "meetmouse", itemID: id)) == nil, "blobs over 8 MB are refused")

        let envelope = try SyncCrypto.makeEnvelope(accountKey: accountKey, recoveryKey: recovery,
                                                   salt: salt, nonce: nonce)
        check(envelope == SyncKeyEnvelope(v: 1, salt: "EBESExQVFhcYGRobHB0eHw", nonce: "oKGio6Slpqeoqaqr",
                                          ciphertext: "vSQzcLh_zB7RYP9gDZGp6sIu1VSvGQ_oCw_BlxtFMUsDT8GuYMhN2EJv8rTq1mw6"),
              "envelope matches WebCrypto", envelope.ciphertext)
        check(try SyncCrypto.openEnvelope(envelope, recoveryKey: recovery) == accountKey,
              "recovery key opens the envelope")
        var wrongKey = recovery
        wrongKey[0] ^= 1
        do {
            _ = try SyncCrypto.openEnvelope(envelope, recoveryKey: wrongKey)
            check(false, "a wrong recovery key is refused")
        } catch {
            check(error as? SyncError == .wrongRecoveryKey, "a wrong recovery key is refused", "\(error)")
        }
        let json = try JSONEncoder().encode(envelope)
        let keys = (try JSONSerialization.jsonObject(with: json) as? [String: Any])?.keys.sorted() ?? []
        check(keys == ["ciphertext", "nonce", "salt", "v"], "envelope JSON is exactly what the Worker accepts")

        // Recovery key text.
        let shown = RecoveryKey.format(recovery)
        check(shown.count == 39 && shown.split(separator: "-").count == 8, "recovery key shows as 8 groups of 4", shown)
        check(shown == "CHJP-CSV8-D5N6-PV3D-DSQQ-0WBJ-EDT7-AXKQ", "recovery key text matches the web app's vector", shown)
        check(RecoveryKey.parse(shown) == recovery, "recovery key round trips")
        check(RecoveryKey.parse(shown.lowercased().replacingOccurrences(of: "-", with: " ")) == recovery,
              "lowercase with spaces still parses")
        let withLookalikes = shown.replacingOccurrences(of: "0", with: "O").replacingOccurrences(of: "1", with: "l")
        check(RecoveryKey.parse(withLookalikes) == recovery, "O for 0 and l for 1 are forgiven")
        check(RecoveryKey.parse(String(shown.dropLast())) == nil, "a short key is refused")
        check(RecoveryKey.parse(shown + "U") == nil, "a stray character is refused")
        for _ in 0..<50 {
            let key = RecoveryKey.generate()
            if RecoveryKey.parse(RecoveryKey.format(key)) != key { check(false, "random keys round trip"); break }
        }

        // Payload.
        let payload = SyncMeetingPayload(fileName: "2026-01-02_10-00_demo-call.md",
                                         markdown: "# MeetMouse Session — 2026-01-02_10-00\n**Title:** Demo call\n",
                                         sidecar: "{}", chat: nil, title: "Demo call",
                                         startedAt: Date(timeIntervalSince1970: 1_767_348_000),
                                         durationMin: 12.5, participants: ["Alex Example"])
        let decoded = try SyncMeetingPayload.decode(payload.encoded())
        check(decoded == payload, "payload round trips")
        var edited = payload
        edited = SyncMeetingPayload(fileName: payload.fileName, markdown: payload.markdown + "\n## Notes\nMore",
                                    sidecar: payload.sidecar)
        check(edited.contentHash != payload.contentHash, "an edit changes the content hash")
        check(SyncMeetingPayload.isSafeFileName("2026-01-02_10-00_demo.md"), "a session file name is safe")
        for bad in ["../evil.md", "a/b.md", ".hidden.md", "notes.txt", ""] {
            check(!SyncMeetingPayload.isSafeFileName(bad), "unsafe name refused: \(bad)")
        }

        // Ledger and retry queue.
        var ledger = SyncLedger()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        check(ledger.noteContent(fileName: "a.md", hash: "h1"), "a new file is queued")
        check(!ledger.isSynced("a.md"), "a queued file isn't synced yet")
        ledger.noteContent(fileName: "a.md", hash: "h1")
        check(ledger.queue.count == 1, "queueing twice keeps one job")
        ledger.fail("a.md", now: now)
        check(ledger.nextJob(now: now) == nil, "a failed job waits")
        check(ledger.nextJob(now: now.addingTimeInterval(31))?.fileName == "a.md", "then retries after 30 s")
        ledger.fail("a.md", now: now)
        check(ledger.queue[0].attempts == 2 && ledger.queue[0].notBefore == now.addingTimeInterval(60),
              "the second failure waits a minute")
        check(SyncLedger.backoff(attempts: 30) == 6 * 60 * 60, "backoff caps at 6 hours")
        ledger.completeUpload("a.md", itemID: "ID-A", hash: "h1", version: 1)
        check(ledger.isSynced("a.md") && ledger.queue.isEmpty, "an upload marks it synced")
        check(!ledger.noteContent(fileName: "a.md", hash: "h1"), "unchanged content isn't sent again")
        check(ledger.noteContent(fileName: "a.md", hash: "h2"), "changed content is sent again")
        check(!ledger.isSynced("a.md", hash: "h2"), "until then it shows as not synced")
        ledger.enqueue("a.md", .delete)
        check(ledger.queue.count == 1 && ledger.queue[0].operation == .delete, "a delete replaces a pending upload")
        ledger.completeDelete("a.md")
        check(ledger.entries["a.md"] == nil && ledger.queue.isEmpty, "a delete forgets the file")
        ledger.enqueue("never-uploaded.md", .delete)
        check(ledger.queue.isEmpty, "deleting a file that was never uploaded sends nothing")
        // Backoff survives the next scan queueing the same file again.
        ledger.noteContent(fileName: "slow.md", hash: "s1")
        ledger.fail("slow.md", now: now)
        ledger.fail("slow.md", now: now)
        ledger.noteContent(fileName: "slow.md", hash: "s1")
        ledger.enqueue("slow.md", .upload)
        check(ledger.queue.count == 1 && ledger.queue[0].attempts == 2
                && ledger.queue[0].notBefore == now.addingTimeInterval(60),
              "re-queueing a waiting job keeps its backoff")
        ledger.drop("slow.md")

        // Scans: changed files upload, private ones never do, gone ones come off.
        var scanned = SyncLedger()
        scanned.applyScan([.init(fileName: "m1.md", signature: "s1", hash: "h1"),
                           .init(fileName: "secret.md", signature: "s2", hash: nil)],
                          missing: [], isPrivate: { $0 == "secret.md" })
        check(scanned.queue.map(\.fileName) == ["m1.md"], "a private meeting is never queued for upload")
        check(scanned.signatures["m1.md"] == "s1", "a scanned file remembers its size and date")
        scanned.completeUpload("m1.md", itemID: "ID-1", hash: "h1", version: 1)
        scanned.completeUpload("m2.md", itemID: "ID-2", hash: "h2", version: 1)
        scanned.applyScan([.init(fileName: "m1.md", signature: "s1", hash: nil),
                           .init(fileName: "m2.md", signature: "s3", hash: nil)],
                          missing: [], isPrivate: { $0 == "m2.md" })
        check(scanned.queue.map(\.fileName) == ["m2.md"] && scanned.queue[0].operation == .delete,
              "a synced meeting made private is deleted from the server")
        scanned.completeDelete("m2.md")
        scanned.applyScan([], missing: ["m1.md", "never.md"], isPrivate: { _ in false })
        check(scanned.queue.map(\.fileName) == ["m1.md"] && scanned.queue[0].operation == .delete
                && scanned.signatures["m1.md"] == nil,
              "a meeting deleted from this Mac (even while Sync was off) is deleted from the server")

        // Restore: a remote copy of a meeting this Mac uploaded under another
        // item doesn't take over the local link.
        var restoring = SyncLedger()
        restoring.completeUpload("local.md", itemID: "MINE", hash: "h", version: 1)
        restoring.signatures["local.md"] = "sig"
        restoring.recordRestored(fileName: "local.md", itemID: "THEIRS", hash: "h9", version: 3)
        check(restoring.entries["local.md"]?.itemID == "MINE" && restoring.knownItemIDs == ["MINE", "THEIRS"],
              "a duplicate remote item is remembered, not linked")
        restoring.recordRestored(fileName: "new.md", itemID: "NEW", hash: "h1", version: 1)
        check(restoring.entries["new.md"]?.itemID == "NEW" && restoring.signatures["new.md"] == nil,
              "a restored meeting is linked and hashed again on the next scan")

        // An older ledger without the newer fields still loads.
        let legacy = try JSONDecoder().decode(SyncLedger.self, from: Data(#"{"entries":{},"queue":[],"cursor":7}"#.utf8))
        check(legacy.cursor == 7 && legacy.knownRemote.isEmpty, "a ledger without newer fields loads")

        // Envelope fingerprint ties the Keychain key to the server's envelope.
        let other = try SyncCrypto.makeEnvelope(accountKey: accountKey, recoveryKey: recovery)
        check(SyncCrypto.envelopeFingerprint(envelope) == SyncCrypto.envelopeFingerprint(envelope)
                && SyncCrypto.envelopeFingerprint(envelope) != SyncCrypto.envelopeFingerprint(other),
              "a new envelope (Start over) has a different fingerprint")

        let roundTrip = try JSONDecoder().decode(SyncLedger.self, from: JSONEncoder().encode(ledger))
        check(roundTrip == ledger, "ledger round trips on disk")

        // Restore dedupe.
        let restored = SyncMeetingPayload(fileName: "2026-01-02_10-00_demo.md",
                                          markdown: "# MeetMouse Session — 2026-01-02_10-00\n**Imported-From:** granola:abc123\n\n## Transcript\n")
        check(SyncRestore.decide(restored, existingFileNames: [], existingImportMarkers: [:]) == .write,
              "a meeting this Mac lacks is written")
        check(SyncRestore.decide(restored, existingFileNames: ["2026-01-02_10-00_demo.md"], existingImportMarkers: [:])
                == .alreadyHere(fileName: "2026-01-02_10-00_demo.md"), "the same file name is not written twice")
        check(SyncRestore.decide(restored, existingFileNames: [],
                                 existingImportMarkers: ["granola:abc123": "2026-01-02_10-00_other.md"])
                == .alreadyHere(fileName: "2026-01-02_10-00_other.md"),
              "the same imported meeting under another name is not written twice")
        let evil = SyncMeetingPayload(fileName: "../../Library/x.md", markdown: "x")
        check(SyncRestore.decide(evil, existingFileNames: [], existingImportMarkers: [:]) == .unsafe,
              "a path outside the folder is refused")

        // Key check before every pass (review fix: a 404 mid-sync is usually
        // another Mac's Start over between its delete and its put).
        check(SyncKeyCheck.decide(envelopeFingerprint: "a", localFingerprint: "a") == .current, "same envelope: keep syncing")
        check(SyncKeyCheck.decide(envelopeFingerprint: "b", localFingerprint: "a") == .replaced,
              "new envelope: straight to the recovery key step")
        check(SyncKeyCheck.decide(envelopeFingerprint: nil, localFingerprint: "a") == .missing,
              "no envelope (Start over in progress elsewhere): wait, don't create one")
        check(SyncKeyCheck.decide(envelopeFingerprint: "a", localFingerprint: nil) == .replaced,
              "no local fingerprint: the key here isn't the account's")
        check(!SyncKeyCheck.mayCreateEnvelope(resetElsewherePending: true),
              "setup never creates an envelope while a reset from elsewhere is pending")
        check(SyncKeyCheck.mayCreateEnvelope(resetElsewherePending: false),
              "first setup (or Set up again) creates one")

        // Teams are part of Sync: the membership rides as a "team" item
        // (web-share/test/app.test.mjs opens the same shape).
        check(SyncCrypto.itemID(accountKey: accountKey, app: "meetmouse",
                                fileName: SyncTeamPayload.fileName(teamID: "EXAMPLEteamSpace000001"))
                == "t1tOfWgEBF4roNFJXtblog", "team item id vector")
        let team = SyncTeamPayload(teamID: "EXAMPLEteamSpace000001",
                                   secret: SyncCrypto.base64URL(Data(repeating: 42, count: 32)),
                                   teamName: "Example Co", memberName: "Pat", memberID: "member-pat",
                                   apiBaseURL: "https://meetmouse.com/api/teams",
                                   pageBaseURL: "https://meetmouse.com/t")
        if let data = try? team.encoded() {
            check(String(decoding: data, as: UTF8.self) == #"{"apiBaseURL":"https:\/\/meetmouse.com\/api\/teams","kind":"team","memberID":"member-pat","memberName":"Pat","pageBaseURL":"https:\/\/meetmouse.com\/t","schemaVersion":1,"secret":"KioqKioqKioqKioqKioqKioqKioqKioqKioqKioqKio","teamID":"EXAMPLEteamSpace000001","teamName":"Example Co"}"#,
                  "team payload encodes with sorted keys")
            check(SyncTeamPayload.kind(of: data) == "team", "team kind peeks")
            check((try? SyncTeamPayload.decode(data)) == team, "team payload round-trips")
            check(SyncTeamPayload.kind(of: (try? SyncMeetingPayload(fileName: "a.md", markdown: "x").encoded()) ?? Data()) == "meeting",
                  "meeting kind peeks")
        } else {
            check(false, "team payload encodes")
        }
        let badSecret = SyncTeamPayload(teamID: team.teamID, secret: "short", teamName: "x", memberName: "x",
                                    memberID: "x", apiBaseURL: "x", pageBaseURL: "x")
        check((try? SyncTeamPayload.decode(badSecret.encoded())) == nil, "a team item without a 32-byte secret is refused")

        // Switching teams: the old item's delete failed. It stays pending
        // (retried each pass), and the stored id moves to the new team, so
        // the old item's tombstone later doesn't read as "left elsewhere".
        var teams = SyncTeamState()
        teams.put("teamA", hash: "h1")
        check(teams.toDelete(onTeam: true).isEmpty, "nothing to delete while on the team")
        teams.put("teamB", hash: "h2")
        check(teams.itemID == "teamB" && teams.pendingDeletes == ["teamA"], "switch: the old item waits to be deleted")
        check(teams.toDelete(onTeam: true) == ["teamA"], "a failed delete is retried next pass")
        let oldTombstone = teams.observe(itemID: "teamA", deleted: true, isTeam: false)
        check(!oldTombstone, "the old item's own tombstone doesn't take this Mac off its new team")
        check(teams.pendingDeletes.isEmpty, "a tombstone settles the pending delete")
        teams.put("teamC", hash: "h3")
        teams.deleted("teamB")
        check(teams.pendingDeletes.isEmpty && teams.itemID == "teamC", "a delete that went through is done")
        // Leave: this Mac's own item is deleted, and only then forgotten.
        check(teams.toDelete(onTeam: false) == ["teamC"], "after Leave the team item is deleted")
        check(teams.itemID == "teamC", "the stored id stays until the delete goes through")
        teams.deleted("teamC")
        check(teams.itemID == nil && teams.toDelete(onTeam: false).isEmpty, "then it's forgotten")

        // A team item from another Mac while this one is on another team (or
        // the pass stopped): remembered, adopted once this Mac has no team.
        var elsewhere = SyncTeamState()
        elsewhere.put("teamX", hash: "hx")
        _ = elsewhere.observe(itemID: "teamY", deleted: false, isTeam: true)
        let whileOnX = elsewhere.adoptable(currentItemID: "teamX")
        check(whileOnX == nil, "a Mac on another team keeps it")
        check(elsewhere.candidate == "teamY", "but remembers the elsewhere team's item")
        let leftElsewhere = elsewhere.observe(itemID: "teamX", deleted: true, isTeam: false)
        check(leftElsewhere, "the old team's tombstone: left elsewhere")
        let onNoTeam = elsewhere.adoptable(currentItemID: nil)
        check(onNoTeam == "teamY", "a Mac with no team adopts the remembered item")
        elsewhere.resolveCandidate(as: "teamY", hash: "hy")
        check(elsewhere.itemID == "teamY" && elsewhere.candidate == nil, "adopted: it's this Mac's item now")
        let afterAdopt = elsewhere.adoptable(currentItemID: "teamY")
        check(afterAdopt == nil, "nothing more to adopt")
        // Our own put coming back is not something to adopt.
        _ = elsewhere.observe(itemID: "teamY", deleted: false, isTeam: true)
        let ownItem = elsewhere.adoptable(currentItemID: "teamY")
        check(ownItem == nil && elsewhere.candidate == nil, "own item clears the candidate")
        // A candidate deleted before this Mac took it is dropped.
        _ = elsewhere.observe(itemID: "teamZ", deleted: false, isTeam: true)
        _ = elsewhere.observe(itemID: "teamZ", deleted: true, isTeam: false)
        check(elsewhere.candidate == nil, "a deleted candidate is dropped")
        // Just left a team whose item came back before the delete: never re-adopted.
        var left = SyncTeamState()
        left.put("teamL", hash: "hl")
        _ = left.observe(itemID: "teamL", deleted: false, isTeam: true)
        let justLeft = left.adoptable(currentItemID: nil)
        check(justLeft == nil, "a team this Mac just left isn't re-adopted")
        check(left.toDelete(onTeam: false) == ["teamL"], "it's deleted instead")
        // Meetings never become candidates.
        var meetings = SyncTeamState()
        _ = meetings.observe(itemID: "meeting1", deleted: false, isTeam: false)
        check(meetings.candidate == nil, "meeting items aren't team candidates")
        if let state = try? JSONEncoder().encode(elsewhere), let back = try? JSONDecoder().decode(SyncTeamState.self, from: state) {
            check(back == elsewhere, "team state survives a relaunch")
        } else {
            check(false, "team state encodes")
        }

        // Claiming the free year: server reasons are shown as they are, and a
        // year that's over is never "free until" a past date.
        let claimTime = Date(timeIntervalSince1970: 1_800_000_000)
        let body = { (json: String) in Data(json.utf8) }
        check(TeamClaimReply.parse(status: 201, body: body(#"{"until":1830000000,"claimed":true}"#), now: claimTime)
                == .freeUntil(Date(timeIntervalSince1970: 1_830_000_000)), "a claim gives the end date")
        check(TeamClaimReply.parse(status: 200, body: body(#"{"until":1700000000,"claimed":false}"#), now: claimTime)
                == .refused(TeamClaimReply.used), "an expired year is refused, not 'free until' the past")
        check(TeamClaimReply.parse(status: 409, body: body(#"{"error":"Every free seat for this team has been claimed."}"#), now: claimTime)
                == .refused("Every free seat for this team has been claimed."), "409 shows the server's words")
        check(TeamClaimReply.parse(status: 404, body: Data(), now: claimTime)
                == .refused("That team wasn't found. It may have been removed."), "404 without a body reads as words")
        check(TeamClaimReply.parse(status: 410, body: body(#"{"error":"You've had your free year of Sync."}"#), now: claimTime)
                == .refused("You've had your free year of Sync."), "410 shows the server's words")
        check(TeamClaimReply.parse(status: 403, body: Data(), now: now)
                != .refused(""), "403 is never blank")

        if failed {
            print("SYNC GATE FAILED")
            exit(1)
        }
        print("sync: all checks passed")
    }
}
