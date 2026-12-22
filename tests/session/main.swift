import Foundation

// Session-lifecycle checks: drive the REAL LiveSessionViewModel through
// start → speech → stop using the same hooks live capture uses, and assert
// what the transcript pane renders (turns + livePartials) survives Stop.
//
// Born from a real regression (2026-07-20): hitting Stop blanked the
// transcript — partials were wiped without committing, and turns only
// rebuilt during live evaluation, so late words never reached the pane.

var fail = false
func check(_ ok: Bool, _ label: String, _ detail: String = "") {
    print("session \(label): \(ok ? "PASS" : "FAIL\(detail.isEmpty ? "" : " — \(detail)")")")
    if !ok { fail = true }
}

@MainActor
func runTests() async {
    // Session saves land in a scratch dir, never ~/Documents.
    let scratch = FileManager.default.temporaryDirectory
        .appendingPathComponent("mc-session-tests-\(ProcessInfo.processInfo.processIdentifier)")
    UserDefaults.standard.set(scratch.path, forKey: "sessionFolderPath")
    defer {
        try? FileManager.default.removeItem(at: scratch)
        UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
    }
    LiveSessionViewModel.recoveryDirectory = scratch.appendingPathComponent("Recovery")
    do {
        let root = LiveSessionViewModel.recoveryDirectory
        let destination = scratch.appendingPathComponent("Recovered")
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        for _ in 0..<100 where vm.sessionStartDate == nil { await Task.yield() }
        let capture = AudioCaptureManager.last
        capture?.remoteSpeechPending = true
        capture?.onUtterance?(Utterance(t: 0, speaker: "You", text: "Who owns it? What is the price?"))
        capture?.onUtterance?(Utterance(t: 6, speaker: "You", text: "When do we ship?"))
        check(!vm.nudges.contains { $0.type == .stackedQuestions }, "remote energy defers questions before first partial")
        capture?.remoteSpeechPending = false
        capture?.onPartialText?("Them", "The blue team")
        capture?.onUtterance?(Utterance(t: 7, speaker: "You", text: "Tell me more."))
        check(!vm.nudges.contains { $0.type == .stackedQuestions }, "partial keeps delayed reply pending")
        vm.checkpointSession()
        try? await Task.sleep(for: .milliseconds(100))
        let drafts = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let draft = drafts.first { $0.pathExtension == "draft" }
        let body = draft.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        check(body.contains("Who owns it?") && body.contains("The blue team") && vm.savedPath == nil,
              "checkpoint includes committed and partial text without publishing")
        check(SessionCheckpoint.recover(in: root, to: destination).isEmpty, "checkpoint of another live process stays locked")
        let orphan = root.appendingPathComponent("2026-12-12T10-10_recovered-example.draft")
        try? draft.map { try FileManager.default.copyItem(at: $0, to: orphan) }
        let recovered = SessionCheckpoint.recover(in: root, to: destination)
        check(recovered.count == 1 && recovered.first.flatMap { TranscriptStore.metadataByParsing($0) }?.title?.contains("Recovered") == true
              && SessionCheckpoint.recover(in: root, to: destination).isEmpty, "orphan checkpoint recovers once into library")
        capture?.onUtterance?(Utterance(t: 3, speaker: "Them", text: "The blue team owns it."))
        capture?.onPartialText?("Them", "")
        vm.checkpointSession()
        vm.stopLive()
        check(vm.savedPath != nil && SessionCheckpoint.recover(in: root, to: destination).isEmpty,
              "Stop drains pending checkpoint and removes it")
        vm.deleteSession()
    }
    do {
        // A regular file in place of a directory makes final saving fail
        // independently of the permissions of the account running the test.
        let unavailable = scratch.appendingPathComponent("unavailable")
        try? "occupied".write(to: unavailable, atomically: true, encoding: .utf8)
        AppSupport.setSessionsDir(unavailable)
        defer { AppSupport.setSessionsDir(scratch) }
        let vm = LiveSessionViewModel()
        for delete in [true, false] {
            vm.startLive(context: PreCallContext())
            for _ in 0..<100 where vm.sessionStartDate == nil { await Task.yield() }
            AudioCaptureManager.last?.onUtterance?(Utterance(t: 1, speaker: "You", text: "Fallback transcript"))
            vm.stopLive()
            check(vm.savedPath == nil && vm.error?.contains("local backup") == true,
                  "failed final write never reports a saved path")
            if delete { vm.deleteSession() }
            else { vm.startLive(context: PreCallContext()); vm.stopLive() }
            let restored = SessionCheckpoint.recover(in: LiveSessionViewModel.recoveryDirectory, to: scratch)
            check(restored.count == (delete ? 0 : 1), delete
                  ? "deleting an unsaved call discards the backup"
                  : "unavailable meeting folder retains a recoverable transcript")
            for file in restored { try? TranscriptStore.deleteMeeting(at: file) }
        }
    }
    await teamDeletionChecks(scratch: scratch)
    await visualSpeakerChecks(scratch: scratch)

    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        for _ in 0..<100 where vm.sessionStartDate == nil { await Task.yield() }
        check(!vm.visualSpeakerCapture.isRunning, "visual: default-off meeting start takes no screenshots")
        let window = SpeakerWindowChoice(id: 0, pid: 0, app: "Synthetic", title: "Synthetic")
        vm.startVisualSpeakerAssistance(window: window)
        check(vm.visualSpeakerCapture.isRunning, "visual: explicit consent enables assistance")
        AudioCaptureManager.last?.onSystemAudioLost?()
        check(vm.micOnly && !vm.visualSpeakerCapture.isRunning && vm.visualSpeakerCapture.count == 0,
              "visual: system audio loss cancels screenshots before first capture")
        vm.startVisualSpeakerAssistance(window: window)
        check(!vm.visualSpeakerCapture.isRunning, "visual: mic-only cannot opt into mismatched visual evidence")
        AudioCaptureManager.last?.onSystemAudioRestored?()
        check(!vm.micOnly, "capture: a recovered system-audio stream flips the session back to dual-channel")
        vm.stopLive()
        vm.startLive(context: PreCallContext())
        check(vm.visualSpeakerCapture.status.isEmpty && !vm.visualSpeakerCapture.isRunning,
              "visual: without remembered consent subsequent meeting takes no screenshots")
        vm.stopLive()
    }

    // Built-in speakers (field reports Oct 2026: far side labeled "You",
    // both sides merged into one block): the live session suggests
    // headphones, once, dismissible, only while both channels are captured.
    do {
        let bltn = OutputRoute.builtInTransport
        check(OutputRoute.isBuiltInSpeakers(transport: bltn, dataSource: OutputRoute.internalSpeakerSource),
              "route: MacBook internal speakers are flagged")
        check(OutputRoute.isBuiltInSpeakers(transport: bltn, dataSource: nil),
              "route: built-in output without a data source is the speakers")
        check(!OutputRoute.isBuiltInSpeakers(transport: bltn, dataSource: OutputRoute.headphoneSource),
              "route: headphones in the built-in jack are not flagged")
        check(!OutputRoute.isBuiltInSpeakers(transport: bltn, dataSource: nil,
                                             uid: "BuiltInHeadphoneOutputDevice"),
              "route: Apple Silicon wired headphones (separate built-in device) are not flagged")
        check(OutputRoute.isBuiltInSpeakers(transport: bltn, dataSource: nil,
                                            uid: "BuiltInSpeakerDevice"),
              "route: Apple Silicon built-in speakers are flagged")
        check(!OutputRoute.isBuiltInSpeakers(transport: 0x626C_7565 /* 'blue' */, dataSource: nil),
              "route: Bluetooth output (AirPods) is not flagged")
        check(!OutputRoute.isBuiltInSpeakers(transport: 0x7573_6220 /* 'usb ' */, dataSource: nil),
              "route: USB output is not flagged")

        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        for _ in 0..<100 where vm.sessionStartDate == nil { await Task.yield() }
        check(!vm.showsHeadphonesNotice, "headphones: no notice before the route is known")
        AudioCaptureManager.last?.onOutputRoute?(true)
        check(vm.showsHeadphonesNotice, "headphones: built-in speakers show the notice")
        AudioCaptureManager.last?.onOutputRoute?(false)
        check(!vm.showsHeadphonesNotice, "headphones: switching to headphones hides it")
        AudioCaptureManager.last?.onOutputRoute?(true)
        AudioCaptureManager.last?.onSystemAudioLost?()
        check(!vm.showsHeadphonesNotice, "headphones: mic-only sessions never show it")
        AudioCaptureManager.last?.onSystemAudioRestored?()
        check(vm.showsHeadphonesNotice, "headphones: back to dual-channel shows it again")
        vm.dismissHeadphonesNotice()
        check(!vm.showsHeadphonesNotice, "headphones: dismiss hides it")
        AudioCaptureManager.last?.onOutputRoute?(false)
        AudioCaptureManager.last?.onOutputRoute?(true)
        check(!vm.showsHeadphonesNotice, "headphones: dismissal lasts for the meeting")
        let stale = AudioCaptureManager.last
        vm.stopLive()
        vm.startLive(context: PreCallContext())
        for _ in 0..<100 where vm.sessionStartDate == nil { await Task.yield() }
        check(!vm.showsHeadphonesNotice, "headphones: a new meeting starts clean")
        stale?.onOutputRoute?(true)
        check(!vm.showsHeadphonesNotice, "headphones: a stale session's route callback is ignored")
        AudioCaptureManager.last?.onOutputRoute?(true)
        check(vm.showsHeadphonesNotice, "headphones: a new meeting shows it again")
        vm.stopLive()
    }

    do {
        UserDefaults.standard.set(true, forKey: VisualSpeakerCapture.automaticDefaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: VisualSpeakerCapture.automaticDefaultsKey) }
        var discovered = 0
        var shots = 0
        let automatic = VisualSpeakerCapture(findWindows: {
            discovered += 1
            return [.init(id: 1, pid: 1, app: "zoom.us", title: "Zoom Meeting")]
        }, snapshot: { _ in
            shots += 1
            return .init(name: nil, start: Date(), end: Date())
        }, pause: { _ in })
        let vm = LiveSessionViewModel(visualSpeakerCapture: automatic)
        vm.startLive(context: PreCallContext())
        for _ in 0..<200 where shots < 6 { await Task.yield() }
        check(discovered == 1 && shots == 6,
              "visual: remembered opt-in discovers window and captures after meeting starts")
        vm.stopLive()
        vm.startLive(context: PreCallContext())
        for _ in 0..<200 where shots < 12 { await Task.yield() }
        check(discovered == 2 && shots == 12,
              "visual: next opted-in meeting starts a fresh bounded run")
        vm.stopLive()
    }

    // One-on-one roster evidence reaches the live suggestion card, and a
    // second remote voice withdraws it.
    do {
        var shot = 0
        let rosterCapture = VisualSpeakerCapture(snapshot: { _ in
            shot += 1
            let at = Date().addingTimeInterval(Double(shot) * 15)
            return .init(name: nil, start: at, end: at, roster: ["Sam Rivera"])
        }, pause: { _ in })
        let vm = LiveSessionViewModel(visualSpeakerCapture: rosterCapture)
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (roster)"); return
        }
        capture.onUtterance?(Utterance(t: 6, speaker: "Them",
            text: "Here is the ideal flow for self submissions.", endT: 40))
        try? await Task.sleep(for: .milliseconds(50))
        // Roster evidence needs at least 20 s of the lone voice's speech.
        capture.onSpeakerSegments?(.system, [SpeakerSegment(speaker: "Them 1", start: 5.8, end: 40)])
        vm.startVisualSpeakerAssistance(window: .init(id: 0, pid: 0, app: "Zoom", title: "Zoom Meeting"))
        for _ in 0..<200 where rosterCapture.isRunning { await Task.yield() }
        let suggestion = vm.speakerNameSuggestions.first { $0.kind == .visualName }
        check(suggestion?.label == "Them 1" && suggestion?.name == "Sam Rivera",
              "visual: one-on-one roster suggests the remote voice's name",
              "\(vm.speakerNameSuggestions.map(\.key))")
        check(vm.utterances.map(\.speaker).contains("Them 1"), "visual: roster suggestion never renames on its own")
        capture.onSpeakerSegments?(.system, [SpeakerSegment(speaker: "Them 1", start: 5.8, end: 40),
                                             SpeakerSegment(speaker: "Them 2", start: 42, end: 44)])
        check(!vm.speakerNameSuggestions.contains { $0.kind == .visualName },
              "visual: second remote voice withdraws roster suggestion")
        vm.stopLive()
    }

    // Automatic titles may improve; explicit names (even legacy-looking ones)
    // and clears must survive later AI completions.
    do {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let file = scratch.appendingPathComponent("title-regression.md")
        let body = "# Meeting\n\n## Transcript\n- [00:01] You: Spanish team Spanish team Spanish team\n- [00:05] Them: Spanish team Spanish team Spanish team\n"
        try body.write(to: file, atomically: true, encoding: .utf8)
        let title = "Sales chat with Diego (AppSumo)"
        TranscriptSearch.adoptGeneratedTitle(title, for: file)
        check(TranscriptSearch.headerTitle(at: file) == title, "semantic title includes purpose, participant and company")
        TranscriptSearch.adoptGeneratedTitle("Sales follow-up with Diego (AppSumo)", for: file)
        check(TranscriptSearch.headerTitle(at: file) == "Sales follow-up with Diego (AppSumo)", "regeneration improves an automatic title")
        TranscriptSearch.setTitle("My chosen title", for: file)
        TranscriptSearch.adoptGeneratedTitle(title, for: file)
        check(TranscriptSearch.headerTitle(at: file) == "My chosen title", "manual title survives regeneration")
        TranscriptSearch.setTitle("", for: file)
        TranscriptSearch.adoptGeneratedTitle(title, for: file)
        check(TranscriptSearch.headerTitle(at: file) == nil, "cleared title survives regeneration")
        let legacy = TranscriptSearch.suggestedTitle(in: body)!
        try body.replacingOccurrences(of: "# Meeting", with: "# Meeting\n**Title:** \(legacy)").write(to: file, atomically: true, encoding: .utf8)
        TranscriptSearch.adoptGeneratedTitle(title, for: file)
        check(TranscriptSearch.headerTitle(at: file) == title, "legacy keyword title upgrades")
        TranscriptSearch.setTitle(legacy, for: file)
        TranscriptSearch.adoptGeneratedTitle(title, for: file)
        check(TranscriptSearch.headerTitle(at: file) == legacy, "explicit legacy-looking rename stays protected")
        try body.replacingOccurrences(of: "# Meeting", with: "# Meeting\n**Title:** Customer appointment").write(to: file, atomically: true, encoding: .utf8)
        TranscriptSearch.adoptGeneratedTitle(title, for: file)
        check(TranscriptSearch.headerTitle(at: file) == "Customer appointment", "existing window or human title stays protected")
        try body.write(to: file, atomically: true, encoding: .utf8)
        TranscriptSearch.adoptGeneratedTitle(" ", for: file)
        check(TranscriptSearch.headerTitle(at: file) == nil, "empty AI title cannot clear a meeting")
        let parsed = MeetingReview.parse(llmText: "TITLE:\n\(title)\nSUMMARY:\nReviewed the sales pipeline.")
        check(parsed.title == title, "review parser preserves natural title and company")
        try FileManager.default.removeItem(at: file)
    } catch {
        check(false, "title regression fixtures", error.localizedDescription)
    }

    // 1. The regression: speech still in the recognizers' pending line
    //    (nothing committed yet) must survive Stop — as committed
    //    utterances AND as visible turns. Before the fix the pane
    //    collapsed to its empty state the moment Stop was hit.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))   // let start settle
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired"); return
        }
        capture.onPartialText?("You", "let's see if when I hit stop it")
        check(vm.livePartials["You"] != nil, "partial visible while live")

        vm.stopLive()
        check(vm.utterances.contains { $0.text.contains("when I hit stop") },
              "pending words committed on Stop", "utterances: \(vm.utterances.count)")
        check(!vm.turns.isEmpty, "pane still has turns after Stop (partial-only session)",
              "turns empty — the pane would blank")
        check(vm.hasSession, "hasSession still true (view doesn't switch away)")
        check(capture.stopped, "capture actually stopped")
    }

    // 1b. A short mic line still held for the speaker-bleed check when Stop
    //     is hit (ShortEchoGate) is real: it must reach utterances, the
    //     pane and the saved file, not arrive on the main actor after the save.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (1b)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "We can wrap the pilot review here for today.", endT: 4))
        let gate = capture.shortEchoGate
        gate.noteFarVoiced(from: 1, to: 4)
        let held = Utterance(t: 3.5, speaker: "You", text: "Sounds good.", endT: 3.9)
        check(gate.submit(held, onSpeakers: true, now: 4.8) == .hold, "short line held (1b)")
        try? await Task.sleep(for: .milliseconds(50))
        // Its hold timer is overdue but its main block has not run yet when
        // Stop executes (the race): the drain must still carry it.
        vm.stopLive()
        check(vm.utterances.filter { $0.isYou && $0.text == "Sounds good." }.count == 1,
              "held short line committed on Stop", "utterances: \(vm.utterances.map(\.text))")
        // The overdue release block then runs: nothing left to deliver twice.
        capture.releaseHeldShortLines(now: 60)
        check(vm.utterances.filter { $0.text == "Sounds good." }.count == 1,
              "late release after Stop delivers nothing")
        // A mic line still passing through deliver at Stop is not held.
        let inFlight = Utterance(t: 4.0, speaker: "You", text: "Thanks.", endT: 4.3)
        check(gate.submit(inFlight, onSpeakers: true, now: 5.2) == .deliver && gate.heldCount == 0,
              "line in flight after the drain passes straight through")
        check(vm.turns.contains { $0.text.contains("Sounds good") },
              "held short line in the pane after Stop")
        var body = ""
        if let saved = try? FileManager.default.contentsOfDirectory(atPath: scratch.path) {
            for file in saved where file.hasSuffix(".md") {
                let content = (try? String(
                    contentsOfFile: scratch.appendingPathComponent(file).path,
                    encoding: .utf8)) ?? ""
                if content.contains("pilot review") { body = content }
            }
        }
        check(body.contains("Sounds good."), "saved session includes the held short line")
    }

    // 1c. The recognizers finish their last pass after Stop. It replaces
    //     the preview saved at Stop, in the transcript and in the file.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (1c)"); return
        }
        capture.onUtterance?(Utterance(t: 0.1, speaker: "You", text: "Let us settle the zebra invoice.", endT: 0.2))
        capture.onPartialText?("You", "I will send")
        capture.onPartialText?("Them", "Perfect talk")
        capture.finalWords = [Utterance(t: 0.25, speaker: "You", text: "I will send the zebra invoice on Friday.", endT: 0.3)]
        capture.finalWordsDelay = .milliseconds(100)
        vm.stopLive()
        let read = { vm.savedPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "" }
        check(read().contains("I will send"), "preview is saved at once on Stop")
        check(vm.finalWordsPending, "Quit right after Stop knows to wait")
        await vm.waitForFinalWords()
        check(!vm.finalWordsPending, "and stops waiting once they are in")
        let texts = vm.utterances.map(\.text)
        check(texts.filter { $0.contains("I will send") } == ["I will send the zebra invoice on Friday."],
              "final words replace the preview, once", "\(texts)")
        check(texts.contains("Perfect talk"), "a preview with no final text is kept", "\(texts)")
        check(read().contains("zebra invoice on Friday.") && vm.turns.contains { $0.text.contains("on Friday") },
              "final words reach the saved file and the pane", read())
        vm.deleteSession()
    }

    // 1d. A line recognized but not delivered when Stop is hit is kept, and
    //     its own preview is not saved next to it.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (1d)"); return
        }
        capture.onPartialText?("Them", "We start Monday")
        capture.undelivered = [Utterance(t: 0.1, speaker: "Them", text: "We start Monday morning.", endT: 0.3)]
        vm.stopLive()
        await vm.waitForFinalWords()
        check(vm.utterances.map(\.text) == ["We start Monday morning."],
              "undelivered line kept without its preview", "\(vm.utterances.map(\.text))")
        vm.deleteSession()
    }

    // 1e. Final words of a meeting never land in the next one.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(200))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (1e)"); return
        }
        capture.onUtterance?(Utterance(t: 0.1, speaker: "You", text: "First call.", endT: 0.2))
        capture.finalWords = [Utterance(t: 0.3, speaker: "You", text: "Late words.", endT: 0.4)]
        capture.finalWordsDelay = .milliseconds(150)
        vm.stopLive()
        let first = vm.savedPath
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        check(vm.utterances.isEmpty, "late final words stay out of the next meeting")
        vm.stopLive()
        if let first { try? FileManager.default.removeItem(atPath: first) }
    }

    // Titles come from the header alone, however long the file.
    do {
        let file = scratch.appendingPathComponent("2026-01-02T03-04_header.md")
        let long = String(repeating: "- [00:01] You: é long line of talk\n", count: 5_000)
        func title(_ header: String) -> String? {
            try? (header + long).write(to: file, atomically: true, encoding: .utf8)
            return TranscriptSearch.headerTitle(at: file)
        }
        check(title("# S\n**Title:** Café plan\n\n## Transcript\n") == "Café plan", "title read from a long file")
        check(title("# S\n**Goal:** " + String(repeating: "é", count: 9_000)
                    + "\n**Title:** After a long line\n## Transcript\n") == "After a long line",
              "title found past the first chunk")
        check(title("# S\n\n## Transcript\n**Title:** not a title\n") == nil, "a transcript line is never a title")
        try? "# S\n**Title:** Short".write(to: file, atomically: true, encoding: .utf8)
        check(TranscriptSearch.headerTitle(at: file) == "Short", "title on an unterminated last line")
        try? FileManager.default.removeItem(at: file)
    }

    // 2. Committed speech before the first 5s signal tick must also stay
    //    visible: per-utterance evaluation builds turns immediately, and
    //    Stop must not lose them (or the final pending tail on top).
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (2)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "You",
            text: "Alright, we are talking again for the second test.", endT: 4))
        capture.onUtterance?(Utterance(t: 6, speaker: "Meeting",
            text: "Looks like they did fix it this time around.", endT: 9))
        capture.onPartialText?("You", "and this tail was still pending")
        try? await Task.sleep(for: .milliseconds(50))

        let turnsBefore = vm.turns.count
        check(turnsBefore > 0, "turns build per-utterance while live", "got \(turnsBefore)")

        vm.stopLive()
        let joined = vm.turns.map(\.text).joined(separator: " ")
        check(joined.contains("talking again") && joined.contains("did fix it"),
              "committed speech still in the pane after Stop")
        check(joined.contains("still pending"),
              "pending tail reaches the pane after Stop", "turns: \(joined.prefix(120))")
        check(vm.utterances.count == 3, "all words in the saved record", "got \(vm.utterances.count)")

        // The saved session file contains the tail too — stop must not
        // drop the last thing someone said. Matched by content — same-minute
        // saves now coexist under suffixed names instead of overwriting.
        var savedFile = ""
        var body = ""
        if let saved = try? FileManager.default.contentsOfDirectory(atPath: scratch.path) {
            for file in saved where file.hasSuffix(".md") {
                let content = (try? String(
                    contentsOfFile: scratch.appendingPathComponent(file).path,
                    encoding: .utf8)) ?? ""
                if content.contains("talking again") { savedFile = file; body = content }
            }
        }
        check(!savedFile.isEmpty, "session file written to the scratch folder")
        check(body.contains("still pending"), "saved session includes the pending tail")
        check(body.contains("**Language:** en"),
              "saved session persists resolved ISO language")
        check(savedFile.first?.isNumber == true && savedFile.contains("T"),
              "date-led AI-toolable filename", "got \(savedFile)")
        let sidecarPath = scratch
            .appendingPathComponent(String(savedFile.dropLast(3)) + ".json").path
        check(FileManager.default.fileExists(atPath: sidecarPath),
              "metadata sidecar written next to the transcript")
        let index = (try? String(
            contentsOfFile: scratch.appendingPathComponent("index.jsonl").path,
            encoding: .utf8)) ?? ""
        check(index.contains("\"transcript\":\"\(savedFile)\""),
              "index.jsonl gained the meeting's line", "index: \(index.prefix(200))")
    }

    // 3. Speaker identity: system-channel diarization splits "Them" into
    //    Them 1/2, renaming survives later (stale-label) segment passes,
    //    and renames reach the capture manager (voice-profile path).
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (3)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "You",
            text: "Welcome everyone, thanks for making the time today.", endT: 4))
        capture.onUtterance?(Utterance(t: 6, speaker: "Them",
            text: "Hello from the first remote person on the call.", endT: 9))
        capture.onUtterance?(Utterance(t: 12, speaker: "Them",
            text: "And hello from the second remote voice as well.", endT: 15))
        try? await Task.sleep(for: .milliseconds(50))

        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 5.8, end: 9.2),
            SpeakerSegment(speaker: "Them 2", start: 11.8, end: 15.2),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        let labels = vm.utterances.map(\.speaker)
        check(labels == ["You", "Them 1", "Them 2"],
              "system channel splits Them into speakers", "got \(labels)")

        vm.renameSpeaker("Them 2", to: "Owen")
        check(vm.utterances.map(\.speaker) == ["You", "Them 1", "Owen"],
              "rename relabels the transcript",
              "got \(vm.utterances.map(\.speaker))")
        check(vm.turns.contains { $0.speaker == "Owen" },
              "rename rebuilds the visible turns")
        check(capture.renames.contains { $0 == ("Them 2", "Owen") },
              "rename routed to capture (voice profile path)")

        // A publish that raced the rename still says "Them 2" — it must
        // not revert Owen.
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 5.8, end: 9.2),
            SpeakerSegment(speaker: "Them 2", start: 11.8, end: 15.4),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.utterances.map(\.speaker) == ["You", "Them 1", "Owen"],
              "stale segment labels don't revert a rename",
              "got \(vm.utterances.map(\.speaker))")

        // Renames still work from the post-session view.
        vm.stopLive()
        vm.renameSpeaker("Them 1", to: "Priya")
        check(vm.utterances.map(\.speaker) == ["You", "Priya", "Owen"],
              "rename works after Stop",
              "got \(vm.utterances.map(\.speaker))")
        vm.deleteSession()
    }

    // 4. Stopping an empty session (mic never heard anything) stays sane:
    //    no crash, no phantom turns, pane shows its empty state honestly.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        vm.stopLive()
        check(vm.turns.isEmpty && vm.utterances.isEmpty && !vm.hasSession,
              "empty session stops clean")
    }

    // 5. Saved transcripts coalesce fragments into turns (2026-07-29 field
    //    report): the far side commits in 1-3 word chunks, and a saved file
    //    of shredded lines is unreadable next to any other tool's export.
    //    Same-speaker fragments inside the join gap save as ONE line;
    //    speaker changes still split.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (5)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them", text: "Can you hear", endT: 2))
        capture.onUtterance?(Utterance(t: 2.4, speaker: "Them", text: "me?", endT: 2.8))
        capture.onUtterance?(Utterance(t: 4, speaker: "Them", text: "I went on", endT: 5))
        capture.onUtterance?(Utterance(t: 5.5, speaker: "Them", text: "Friday night.", endT: 6.5))
        capture.onUtterance?(Utterance(t: 8, speaker: "You", text: "Loud and clear.", endT: 9))
        try? await Task.sleep(for: .milliseconds(50))
        vm.stopLive()

        var body = ""
        if let saved = try? FileManager.default.contentsOfDirectory(atPath: scratch.path) {
            for file in saved where file.hasSuffix(".md") {
                let content = (try? String(
                    contentsOfFile: scratch.appendingPathComponent(file).path,
                    encoding: .utf8)) ?? ""
                if content.contains("Can you hear") { body = content }
            }
        }
        check(body.contains("- [00:01] Them: Can you hear me? I went on Friday night."),
              "far-side fragments save as one coalesced line",
              "transcript: \(body.components(separatedBy: "## Transcript").last?.prefix(200) ?? "")")
        check(!body.contains("Them: me?"),
              "no shredded fragment lines in the saved file")
        check(body.contains("- [00:08] You: Loud and clear."),
              "speaker change still starts a new line")
        vm.deleteSession()
    }

    // 6. "Fix a misheard term" (transcript right-click): persists into the
    //    custom vocabulary, rewrites the current transcript in place, and
    //    hands the capture manager an updated normalizer for the rest of
    //    the call.
    do {
        UserDefaults.standard.removeObject(forKey: "customVocabularyText")
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (6)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "We can sync on rock furred tomorrow.", endT: 3))
        try? await Task.sleep(for: .milliseconds(50))

        vm.fixMisheardTerm(wrote: "rock furred", canonical: "Rockford")
        check(vm.utterances.first?.text == "We can sync on Rockford tomorrow.",
              "fix rewrites the committed transcript in place",
              "got \(vm.utterances.first?.text ?? "nil")")
        check(vm.turns.first?.text.contains("Rockford") == true,
              "fix reaches the visible turns")
        let stored = UserDefaults.standard.string(forKey: "customVocabularyText") ?? ""
        check(stored.contains("Rockford = rock furred"),
              "fix persists into the custom vocabulary", "stored: \(stored)")
        check(capture.vocabulary?.normalize("more rock furred talk")
              == "more Rockford talk",
              "running capture gets the updated normalizer")
        vm.stopLive()
        vm.deleteSession()
        UserDefaults.standard.removeObject(forKey: "customVocabularyText")
    }

    // 7. One-on-one alias (display layer): renaming the sole diarized
    //    remote voice makes later RAW "Them" speech display — and save —
    //    under the same name, while stored labels stay raw so the alias
    //    can be dropped without provenance tracking.
    do {
        let vm = LiveSessionViewModel()
        var ctx = PreCallContext()
        ctx.participants = [.init(name: "Jamie", role: "")]
        vm.startLive(context: ctx, participantsConfirmed: true)
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (7)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "Hi there, can you hear me alright today?", endT: 3))
        try? await Task.sleep(for: .milliseconds(50))
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 0.9, end: 3.1),
        ])
        try? await Task.sleep(for: .milliseconds(50))

        vm.renameSpeaker("Them 1", to: "Jamie")
        check(vm.displaySpeaker("Them") == "Jamie",
              "sole remote name aliases raw Them",
              "got \(vm.displaySpeaker("Them"))")

        // Later far-side words the diarizer hasn't refined yet.
        capture.onUtterance?(Utterance(t: 5, speaker: "Them",
            text: "Great, let us get going then.", endT: 7))
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.utterances.last?.speaker == "Them",
              "stored label stays raw (display-layer alias only)",
              "got \(vm.utterances.last?.speaker ?? "nil")")

        // Even without committed words, another diarized voice may be a
        // guest joining the call. Suspend broad aliases until resolved.
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Jamie", start: 0.9, end: 3.1),
            SpeakerSegment(speaker: "Them 2", start: 8.0, end: 8.2),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        capture.onUtterance?(Utterance(t: 9, speaker: "Them",
            text: "Yeah.", endT: 9.2))
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.displaySpeaker("Them") == "Them",
              "a second diarized voice suspends even a confirmed one-on-one alias",
              "got \(vm.displaySpeaker("Them"))")

        vm.stopLive()
        var body = ""
        if let saved = try? FileManager.default.contentsOfDirectory(atPath: scratch.path) {
            for file in saved where file.hasSuffix(".md") {
                let content = (try? String(
                    contentsOfFile: scratch.appendingPathComponent(file).path,
                    encoding: .utf8)) ?? ""
                if content.contains("hear me alright") { body = content }
            }
        }
        check(body.contains("Jamie: Hi there, can you hear me alright today?")
              && body.contains("Them: Great, let us get going then. Yeah."),
              "saved group-call speech keeps unassigned words separate",
              "transcript: \(body.components(separatedBy: "## Transcript").last?.prefix(200) ?? "")")
        check(!body.contains("] Them 1:"),
              "explicitly named speaker keeps her name in the saved file")
        vm.deleteSession()
    }

    // 8. A second remote voice retires the alias: raw "Them" reverts to
    //    numbered/raw labels instantly, while the explicitly named
    //    speaker's turns stay named.
    do {
        let vm = LiveSessionViewModel()
        var ctx = PreCallContext()
        ctx.participants = [.init(name: "Jamie", role: "")]
        vm.startLive(context: ctx, participantsConfirmed: true)
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (8)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "First remote voice speaking here now.", endT: 3))
        try? await Task.sleep(for: .milliseconds(50))
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 0.9, end: 3.1),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        vm.renameSpeaker("Them 1", to: "Jamie")

        capture.onUtterance?(Utterance(t: 5, speaker: "Them",
            text: "And a totally different second voice.", endT: 7))
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.displaySpeaker("Them") == "Jamie", "alias active before second voice")

        // Diarizer now separates two people (stale "Them 1" label rides in).
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 0.9, end: 3.1),
            SpeakerSegment(speaker: "Them 2", start: 4.9, end: 7.1),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.displaySpeaker("Them") == "Them",
              "second remote voice retires the alias")
        check(vm.utterances.map(\.speaker) == ["Jamie", "Them 2"],
              "named speaker keeps her turns; second voice gets its own label",
              "got \(vm.utterances.map(\.speaker))")

        // Chained rename stays stable alongside the alias machinery.
        vm.renameSpeaker("Jamie", to: "Jamie K")
        check(vm.utterances.map(\.speaker) == ["Jamie K", "Them 2"],
              "chained rename relabels cleanly",
              "got \(vm.utterances.map(\.speaker))")
        vm.stopLive()
        vm.deleteSession()
    }

    // 9. Pre-call seeding: exactly one named participant provisionally
    //    names the far side; an enrolled real name beats the guess; and
    //    multiple voices appearing revert to honest numbered labels.
    do {
        var ctx = PreCallContext()
        ctx.participants = [.init(name: "Priya", role: "designer")]
        let vm = LiveSessionViewModel()
        vm.startLive(context: ctx, participantsConfirmed: true)
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (9)"); return
        }
        check(vm.displaySpeaker("Them") == "Priya",
              "single pre-call participant seeds the provisional alias")
        check(vm.displaySpeaker("You") == "You", "alias never touches You")

        // A diarized voice carrying a real (enrolled) name outranks the seed.
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Dana", start: 1, end: 4),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.displaySpeaker("Them") == "Dana",
              "enrolled real name beats the pre-call seed",
              "got \(vm.displaySpeaker("Them"))")

        // Two distinct voices → never guess.
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 1, end: 4),
            SpeakerSegment(speaker: "Them 2", start: 5, end: 8),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.displaySpeaker("Them") == "Them",
              "multiple voices revert to numbered labels")

        // Attribution lag: one ASR utterance spans both remote voices and
        // lands wholly on Them 1, so transcript evidence sees one label —
        // the diarizer's two-voice count must still veto the pre-call guess.
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "Long stretch of far side speech spanning both people.", endT: 9))
        try? await Task.sleep(for: .milliseconds(50))
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 1.0, end: 8.2),
            SpeakerSegment(speaker: "Them 2", start: 8.3, end: 8.9),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.displaySpeaker("Them") == "Them",
              "group call with lagging attribution never shows the pre-call guess",
              "got \(vm.displaySpeaker("Them"))")
        vm.stopLive()
        vm.deleteSession()
    }

    // 10. Renaming after Stop rewrites ONLY the saved file's transcript
    //     section — title and review survive byte-for-byte.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (10)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "You",
            text: "Kicking off the design review now.", endT: 3))
        capture.onUtterance?(Utterance(t: 5, speaker: "Them",
            text: "Thanks, sharing my screen in a second.", endT: 7))
        try? await Task.sleep(for: .milliseconds(50))
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 4.9, end: 7.1),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        vm.stopLive()

        guard let path = vm.savedPath else {
            check(false, "session file saved (10)"); return
        }
        let url = URL(fileURLWithPath: path)
        // What the app would have added by now: a human title + a review.
        TranscriptSearch.setTitle("Design review · Priya", for: url)
        var content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        content += "\n\n## Review\n\n- Notable: they drove the demo\n"
        try? content.write(to: url, atomically: true, encoding: .utf8)

        vm.renameSpeaker("Them 1", to: "Priya")
        let after = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        check(after.contains("Priya: Thanks, sharing my screen"),
              "post-stop rename lands in the saved transcript",
              "file: \(after.prefix(300))")
        check(!after.contains("] Them 1:"), "old label gone from the saved transcript")
        check(after.contains("**Title:** Design review · Priya"),
              "title survives the transcript rewrite")
        check(after.contains("## Review") && after.contains("they drove the demo"),
              "review survives the transcript rewrite")
        vm.deleteSession()
    }

    // 11. Participant memory: renames persist names immediately (no voice
    //     profile needed), case-insensitively deduped, roles preserved;
    //     typeahead ranks prefix matches before substring matches.
    do {
        UserDefaults.standard.removeObject(forKey: "savedParticipants")
        ParticipantStore.save([.init(name: "Jamie", role: "founder")])
        ParticipantStore.remember(name: "  jamie ")
        var people = ParticipantStore.load()
        check(people.count == 1, "remember dedupes case-insensitively",
              "got \(people.map(\.name))")
        check(people.first?.role == "founder", "existing role preserved")

        ParticipantStore.remember(name: "Sam")
        people = ParticipantStore.load()
        check(people.map(\.name) == ["Jamie", "Sam"], "new name appended",
              "got \(people.map(\.name))")

        // A real rename reaches the store the moment it happens.
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        AudioCaptureManager.last?.onUtterance?(Utterance(
            t: 1, speaker: "Them", text: "Hello over there.", endT: 2))
        try? await Task.sleep(for: .milliseconds(50))
        vm.renameSpeaker("Them", to: "Dana")
        check(ParticipantStore.load().contains { $0.name == "Dana" },
              "rename persists the name into participant memory immediately")
        vm.stopLive()
        vm.deleteSession()

        let ranked = ParticipantStore.typeaheadMatches(
            "ly", in: ["Molly", "Lydia", "Waly", "Lyle"])
        check(ranked == ["Lydia", "Lyle", "Molly", "Waly"],
              "typeahead ranks prefix before substring, stable within groups",
              "got \(ranked)")
        check(ParticipantStore.typeaheadMatches("", in: ["A", "B", "C", "D", "E", "F"])
              == ["A", "B", "C", "D", "E"],
              "empty query offers the first five candidates")
        check(ParticipantStore.typeaheadMatches("zz", in: ["Molly"]).isEmpty,
              "no match, no suggestions")
        UserDefaults.standard.removeObject(forKey: "savedParticipants")
    }

    // 12. PendingProfileSaves: naming before 3s of clip loses nothing —
    //     the save fires once the clip is viable, and session end refreshes
    //     only when the clip actually grew.
    do {
        var p = PendingProfileSaves()
        p.name(slot: 0, as: "Dana")
        check(p.due(clipSeconds: [0: 1.2], minSeconds: 3, final: false).isEmpty,
              "no save before the clip is viable")
        let first = p.due(clipSeconds: [0: 3.4], minSeconds: 3, final: false)
        check(first.map(\.name) == ["Dana"], "first viable save fires",
              "got \(first)")
        check(p.due(clipSeconds: [0: 3.4], minSeconds: 3, final: false).isEmpty,
              "no rewrite on every publish")
        check(p.due(clipSeconds: [0: 6.0], minSeconds: 3, final: false).isEmpty,
              "mid-session growth alone doesn't rewrite")
        check(p.due(clipSeconds: [0: 11.8], minSeconds: 3, final: true).map(\.name) == ["Dana"],
              "session end refreshes with the fuller clip")
        check(p.due(clipSeconds: [0: 11.8], minSeconds: 3, final: true).isEmpty,
              "final refresh is a no-op unless the clip grew")
        p.name(slot: 0, as: "Kate")
        check(p.due(clipSeconds: [0: 11.8], minSeconds: 3, final: true).map(\.name) == ["Kate"],
              "renaming owes a save under the new name")
        // A slot never named never saves, however long its clip.
        check(p.due(clipSeconds: [1: 12.0], minSeconds: 3, final: true).isEmpty,
              "unnamed slots (enrolled profiles) are never auto-refreshed")
    }
    // ---- Session model lifecycle -------------------------------------
    //
    // One coherent lifecycle per meeting: preparing -> (deterministic |
    // pinned). Activation runs after capture is up, refreshes the installed
    // list, reads free memory, preloads, and only then pins. Every await is
    // a place Stop or a replacing session can land, so these drive the races
    // directly rather than asserting the stored value alone.

    let gb = 1_073_741_824.0
    func installed(_ name: String, _ sizeGB: Double) -> OllamaModel {
        OllamaModel(name: name, size: Int64(sizeGB * gb), parameterSize: "")
    }
    /// Restore production seams between cases.
    func resetSeams() {
        LiveSessionViewModel.availableMemoryGB = { ModelMemory.availableGB }
        LiveSessionViewModel.preloadModel = { _ in nil }
        LiveSessionViewModel.unloadModel = { _ in }
        LiveSessionViewModel.completeReview = { _, _, _ in "" }
    }
    /// A settings stub wired for the real (non-mock) path.
    func liveSettings(_ model: String = "qwen3.5:4b") -> SettingsViewModel {
        let s = SettingsViewModel()
        s.useMock = false
        s.semanticCoachEnabled = true
        s.hasCheckedModels = true
        s.selectedModel = model
        s.availableModels = [installed("qwen3.5:9b", 6.6), installed("qwen3.5:4b", 3.4)]
        return s
    }

    // Policy, injected at exact pressures — no dependence on this machine.
    do {
        let pool = [installed("qwen3.5:9b", 6.6), installed("qwen3.5:4b", 3.4),
                    installed("granite4:3b", 2.1)]
        // The originating incident: 32 GB Mac, ~8 GB actually free. 9b passes
        // every static check (minRAMGB 16 on 32 GB) and still swaps.
        check(ModelMemory.modelForCurrentMemory(chosen: "qwen3.5:9b",
                                                installed: pool, availableGB: 8) == "qwen3.5:4b",
              "busy 32GB selects 4B instead of 9B",
              "got: \(ModelMemory.modelForCurrentMemory(chosen: "qwen3.5:9b", installed: pool, availableGB: 8) ?? "nil")")
        check(ModelMemory.modelForCurrentMemory(chosen: "qwen3.5:9b",
                                                installed: pool, availableGB: 24) == "qwen3.5:9b",
              "idle 32GB keeps 9B")
        check(ModelMemory.modelForCurrentMemory(chosen: "qwen3.5:9b",
                                                installed: pool, availableGB: 3) == nil,
              "nothing fits -> no model")
        check(ModelMemory.modelForCurrentMemory(chosen: "ghost:model",
                                                installed: pool, availableGB: 24) == "qwen3.5:9b",
              "a missing model is unsafe and steps down")
        check(ModelMemory.modelForCurrentMemory(chosen: "mystery:model",
                                                installed: [installed("mystery:model", 0)],
                                                availableGB: 64) == nil,
              "unknown size is unsafe, not assumed small")
        // The reported 16 GB Mac has 5 GB available AFTER transcription loads.
        // Keep the pre-capture policy conservative, but don't reserve ASR twice.
        let granite = installed("granite4:3b", 2.1)
        check(ModelMemory.modelForCurrentMemory(chosen: granite.name,
                                                installed: [granite], availableGB: 5) == nil,
              "pre-capture policy still reserves room for transcription")
        let reserve = ModelMemory.postCaptureHeadroomGB
        let boundary = ModelMemory.runtimeNeedGB(installedBytes: granite.size) + reserve
        for (available, expected) in [(5.0, true), (boundary, true), (boundary - 0.01, false), (3.0, false)] {
            check((ModelMemory.modelForCurrentMemory(chosen: granite.name,
                                                     installed: [granite], availableGB: available,
                                                     headroomGB: reserve) == granite.name) == expected,
                  "post-capture Granite eligibility at \(available) GB")
        }
        check(ModelMemory.modelForCurrentMemory(chosen: "qwen3.5:9b",
                                                installed: pool, availableGB: 8,
                                                headroomGB: reserve) == "qwen3.5:4b",
              "post-capture policy still blocks the original oversized 9B case")
        // Candidate order: the selection first, then strictly smaller
        // installed rungs as preload fallbacks — never a larger one, which
        // would fail harder than the model that just OOMed.
        check(ModelMemory.candidatesForCurrentMemory(chosen: "qwen3.5:9b",
                                                     installed: pool, availableGB: 24)
              == ["qwen3.5:9b", "qwen3.5:4b", "granite4:3b"],
              "candidates step down in size below the selection",
              "got: \(ModelMemory.candidatesForCurrentMemory(chosen: "qwen3.5:9b", installed: pool, availableGB: 24))")
        check(ModelMemory.candidatesForCurrentMemory(chosen: "qwen3.5:4b",
                                                     installed: pool, availableGB: 24)
              == ["qwen3.5:4b", "granite4:3b"],
              "a larger rung is never a fallback for a smaller selection",
              "got: \(ModelMemory.candidatesForCurrentMemory(chosen: "qwen3.5:4b", installed: pool, availableGB: 24))")
        check(ModelMemory.candidatesForCurrentMemory(chosen: "qwen3.5:9b",
                                                     installed: pool, availableGB: 3).isEmpty,
              "nothing fits -> no candidates")
        // The low-memory banner's download offer: the smallest ladder rung,
        // only while it isn't installed. Installed-and-still-didn't-fit means
        // no download can help — offer nothing.
        check(ModelMemory.fallbackSuggestion(installed: [installed("qwen3.5:9b", 6.6),
                                                         installed("qwen3.5:4b", 3.4)],
                                             ramGB: 16)?.fullName
              == "granite4:3b",
              "missing smallest rung is offered as a download")
        check(ModelMemory.fallbackSuggestion(installed: pool, ramGB: 16) == nil,
              "smallest rung installed -> nothing to offer")
        check(ModelMemory.fallbackSuggestion(installed: [installed("qwen3.5:9b", 6.6)],
                                             ramGB: 4) == nil,
              "a Mac too small for the smallest rung is offered nothing")
    }

    // Happy path: refresh -> preload -> pin, in that order, and the SAME
    // model reaches preload, the pin, and the unload.
    do {
        resetSeams()
        var preloaded: [String] = []
        var unloaded: [String] = []
        LiveSessionViewModel.availableMemoryGB = { 24 }
        LiveSessionViewModel.preloadModel = { preloaded.append($0); return nil }
        LiveSessionViewModel.unloadModel = { unloaded.append($0) }

        let vm = LiveSessionViewModel()
        let settings = liveSettings("qwen3.5:9b")
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(500))

        check(vm.sessionModelState?.pinnedModel == "qwen3.5:9b",
              "activation pins the preloaded model",
              "state: \(String(describing: vm.sessionModelState))")
        check(settings.callLog.contains("refresh"),
              "installed list is refreshed before selection", "log: \(settings.callLog)")
        check(preloaded == ["qwen3.5:9b"],
              "exactly the selected model is preloaded", "preloaded: \(preloaded)")

        capture: do {
            guard let cap = AudioCaptureManager.last else { break capture }
            cap.onUtterance?(Utterance(t: 1, speaker: "You", text: "Some words here.", endT: 3))
        }
        vm.stopLive()
        try? await Task.sleep(for: .milliseconds(500))
        check(unloaded == ["qwen3.5:9b"],
              "warm-up, heartbeat, recap and unload all receive the same model",
              "preloaded: \(preloaded), unloaded: \(unloaded)")
        vm.deleteSession()
    }

    // Preload failure cannot produce a heartbeat, and it tells the user.
    do {
        resetSeams()
        LiveSessionViewModel.availableMemoryGB = { 24 }
        LiveSessionViewModel.preloadModel = { _ in "out of memory" }
        let vm = LiveSessionViewModel()
        let settings = liveSettings()
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(500))
        check(vm.sessionModelState == .deterministic(vm.sessionModelState!.sessionID),
              "preload failure settles deterministic",
              "state: \(String(describing: vm.sessionModelState))")
        check(vm.sessionModelState?.pinnedModel == nil,
              "preload failure cannot produce a heartbeat — nothing is pinned")
        check(vm.basicModeNotice?.cause == "low memory",
              "exhausted preloads surface a basic-mode notice",
              "notice: \(String(describing: vm.basicModeNotice))")
        vm.stopLive()
        vm.deleteSession()
    }

    // BYOK does not need an installed model, readable memory, or Ollama.
    do {
        resetSeams()
        var preloaded = false
        var unloaded = false
        var reviewed: String?
        LiveSessionViewModel.availableMemoryGB = { nil }
        LiveSessionViewModel.preloadModel = { _ in preloaded = true; return "must not load" }
        LiveSessionViewModel.unloadModel = { _ in unloaded = true }
        LiveSessionViewModel.completeReview = { model, _, _ in reviewed = model; return "SUMMARY\nA cloud recap." }
        let vm = LiveSessionViewModel()
        let settings = liveSettings()
        let target = AIConfiguration(provider: .openai, model: "gpt-4.1-mini").modelReference
        settings.usesCloudAI = true
        settings.selectedModel = target
        settings.availableModels = []
        settings.hasCheckedModels = true
        settings.ollamaReachable = true
        let manager = OllamaManager()
        manager.engineAvailable = false
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(500))
        check(vm.sessionModelState?.pinnedModel == target, "cloud pins without local models or memory")
        check(!preloaded && manager.status == .stopped, "cloud activation never starts Ollama")
        AudioCaptureManager.last?.onPartialText?("You", "We agreed to follow up tomorrow.")
        vm.stopLive()
        settings.selectedModel = "changed-after-start"
        vm.generateReview(ollamaManager: manager, settings: settings)
        try? await Task.sleep(for: .milliseconds(150))
        check(reviewed == target, "cloud recap keeps session's pinned provider with empty local inventory")
        check(!unloaded && manager.status == .stopped, "cloud recap never loads or unloads Ollama")
        vm.deleteSession()
    }

    // Real activation must use the post-capture budget, not just the pure helper.
    // A successful load pins Granite; a failed load still leaves built-in coaching.
    for loadFails in [false, true] {
        resetSeams()
        var preloaded: [String] = []
        LiveSessionViewModel.availableMemoryGB = { 5 }
        LiveSessionViewModel.preloadModel = {
            preloaded.append($0)
            return loadFails ? "out of memory" : nil
        }
        let settings = liveSettings("granite4:3b")
        settings.availableModels = [installed("granite4:3b", 2.1)]
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: OllamaManager())
        try? await Task.sleep(for: .milliseconds(500))
        check(preloaded == ["granite4:3b"], "Granite at 5 GB reaches preload")
        check(vm.sessionModelState?.pinnedModel == (loadFails ? nil : "granite4:3b"),
              "Granite is pinned only when preload succeeds")
        check((vm.basicModeNotice != nil) == loadFails,
              "Granite load failure still explains basic mode")
        vm.stopLive()
        vm.deleteSession()
    }

    // A failed preload steps down to the next smaller installed rung instead
    // of giving up — the heuristic is a snapshot, the OOM verdict is the
    // engine's. The step-down happens at session start, never mid-meeting.
    do {
        resetSeams()
        var preloaded: [String] = []
        LiveSessionViewModel.availableMemoryGB = { 24 }
        LiveSessionViewModel.preloadModel = { model in
            preloaded.append(model)
            return model == "qwen3.5:9b" ? "out of memory" : nil
        }
        let vm = LiveSessionViewModel()
        let settings = liveSettings("qwen3.5:9b")
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(500))
        check(vm.sessionModelState?.pinnedModel == "qwen3.5:4b",
              "failed preload steps down to the smaller installed rung",
              "state: \(String(describing: vm.sessionModelState)), preloaded: \(preloaded)")
        check(preloaded == ["qwen3.5:9b", "qwen3.5:4b"],
              "rungs are tried largest-selected first, in order",
              "preloaded: \(preloaded)")
        check(vm.basicModeNotice == nil,
              "a session that pinned a model shows no basic-mode notice",
              "notice: \(String(describing: vm.basicModeNotice))")
        vm.stopLive()
        vm.deleteSession()
    }

    // Engine that won't start is the same outcome.
    do {
        resetSeams()
        LiveSessionViewModel.availableMemoryGB = { 24 }
        let manager = OllamaManager()
        manager.engineAvailable = false
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext(), settings: liveSettings(), ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(500))
        check(vm.sessionModelState?.pinnedModel == nil,
              "engine failure settles deterministic",
              "state: \(String(describing: vm.sessionModelState))")
        vm.stopLive()
        vm.deleteSession()
    }

    // Live memory rejection does not prevent AI notes after capture stops.
    do {
        resetSeams()
        var preloaded: [String] = []
        var reviewed: String?
        LiveSessionViewModel.completeReview = { model, _, _ in
            reviewed = model
            return "SUMMARY:\nAutomatic AI notes after capture."
        }
        LiveSessionViewModel.availableMemoryGB = { 2 }        // nothing fits
        LiveSessionViewModel.preloadModel = { preloaded.append($0); return nil }
        let vm = LiveSessionViewModel()
        let settings = liveSettings()
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(500))
        check(vm.sessionModelState?.pinnedModel == nil,
              "no fitting model -> deterministic",
              "state: \(String(describing: vm.sessionModelState))")
        check(vm.basicModeNotice?.cause == "low memory",
              "nothing-fits surfaces a low-memory basic-mode notice",
              "notice: \(String(describing: vm.basicModeNotice))")
        if let cap = AudioCaptureManager.last {
            cap.onUtterance?(Utterance(t: 1, speaker: "You", text: "Words for a recap.", endT: 3))
        }
        vm.stopLive()
        try? await Task.sleep(for: .milliseconds(500))
        check(preloaded.isEmpty,
              "post-call generation does not preload live coaching",
              "preloaded: \(preloaded)")
        check(reviewed == settings.effectiveModel, "memory-rejected coaching still generates AI notes after stop")
        check(vm.meetingReview != nil, "automatic AI recap is produced",
              "utterances: \(vm.utterances.count), state: \(String(describing: vm.sessionModelState)), generating: \(vm.isGeneratingSummary)")
        vm.deleteSession()
    }

    // Coaching-off calls still prepare notes; failures retain the transcript
    // and basic recap. No real AI or audio hardware is used in these checks.
    for mode in ["local", "cloud", "unavailable", "failure", "empty"] {
        resetSeams()
        var reviewed: String?
        var unloaded: [String] = []
        LiveSessionViewModel.unloadModel = { unloaded.append($0) }
        LiveSessionViewModel.completeReview = { model, _, _ in
            reviewed = model
            if mode == "failure" { throw NSError(domain: "test", code: 1) }
            return mode == "empty" ? "" : "SUMMARY:\nAutomatic notes are ready."
        }
        let settings = liveSettings()
        settings.semanticCoachEnabled = false
        if mode == "cloud" {
            settings.usesCloudAI = true
            settings.selectedModel = AIConfiguration(provider: .openai, model: "gpt-4.1-mini").modelReference
            settings.availableModels = []
        }
        let manager = OllamaManager()
        manager.engineAvailable = mode != "unavailable" && mode != "cloud"
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(150))
        check(vm.sessionModelState?.pinnedModel == nil, "coaching off never pins a model (\(mode))")
        AudioCaptureManager.last?.onUtterance?(Utterance(t: 1, speaker: "You", text: "Send the proposal tomorrow.", endT: 3))
        vm.stopLive()
        try? await Task.sleep(for: .milliseconds(150))
        check(!vm.isGeneratingSummary && vm.meetingReview != nil, "stop produces notes without a click (\(mode))")
        check((reviewed != nil) == (mode != "unavailable"), "automatic AI attempts follow availability (\(mode))")
        check((vm.reviewAIError != nil) == ["unavailable", "failure", "empty"].contains(mode), "fallback reports retryable error (\(mode))")
        check(unloaded.isEmpty == ["cloud", "unavailable"].contains(mode), "post-call local model is released (\(mode))")
        if let path = vm.savedPath, let saved = try? String(contentsOfFile: path, encoding: .utf8) {
            check(saved.contains("## Review"), "automatic notes persist (\(mode))")
        } else { check(false, "automatic notes have a saved file (\(mode))") }
        vm.deleteSession()
    }

    // A delayed post-call result must never become the next meeting's notes.
    do {
        resetSeams()
        let gate = AsyncStream<Void>.makeStream()
        var calls = 0
        LiveSessionViewModel.completeReview = { _, _, _ in
            calls += 1
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
            return "SUMMARY:\nOld meeting result."
        }
        let settings = liveSettings()
        settings.semanticCoachEnabled = false
        let manager = OllamaManager()
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(150))
        AudioCaptureManager.last?.onUtterance?(Utterance(t: 1, speaker: "You", text: "Old meeting transcript.", endT: 3))
        vm.stopLive()
        try? await Task.sleep(for: .milliseconds(100))
        vm.generateReview(ollamaManager: manager, settings: settings)
        check(calls == 1, "automatic notes reject duplicate generation while busy")
        vm.deleteSession()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(100))
        gate.continuation.yield(())
        gate.continuation.finish()
        try? await Task.sleep(for: .milliseconds(100))
        check(vm.meetingReview == nil && !vm.isGeneratingSummary,
              "late notes cannot overwrite a new meeting")
        vm.stopLive()
        vm.deleteSession()
    }

    // Mock mode never constructs an LLM client.
    do {
        resetSeams()
        var preloaded: [String] = []
        LiveSessionViewModel.availableMemoryGB = { 64 }
        LiveSessionViewModel.preloadModel = { preloaded.append($0); return nil }
        let vm = LiveSessionViewModel()
        let settings = liveSettings()
        settings.useMock = true
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(500))
        check(vm.sessionModelState?.pinnedModel == nil,
              "mock mode is deterministic",
              "state: \(String(describing: vm.sessionModelState))")
        check(preloaded.isEmpty, "mock mode never constructs an LLM client",
              "preloaded: \(preloaded)")
        check(vm.basicModeNotice == nil,
              "mock mode is a choice, not a degradation — no notice",
              "notice: \(String(describing: vm.basicModeNotice))")
        vm.stopLive()
        vm.deleteSession()
    }

    // Stop during the model refresh: the continuation must stand down.
    do {
        resetSeams()
        var preloaded: [String] = []
        LiveSessionViewModel.availableMemoryGB = { 24 }
        LiveSessionViewModel.preloadModel = { preloaded.append($0); return nil }
        let vm = LiveSessionViewModel()
        let settings = liveSettings()
        let (stream, cont) = AsyncStream<Void>.makeStream()
        settings.refreshGate = (stream, cont)
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(400))   // parked inside refresh
        vm.stopLive()
        cont.yield(())                                    // release the refresh
        try? await Task.sleep(for: .milliseconds(400))
        check(vm.sessionModelState?.pinnedModel == nil,
              "Stop during model refresh never pins",
              "state: \(String(describing: vm.sessionModelState))")
        check(preloaded.isEmpty,
              "Stop during model refresh never preloads", "preloaded: \(preloaded)")
        vm.deleteSession()
    }

    // Stop during preload: the load lands, but for a session that has ended,
    // so it must be released rather than pinned.
    do {
        resetSeams()
        var unloaded: [String] = []
        LiveSessionViewModel.availableMemoryGB = { 24 }
        let (stream, cont) = AsyncStream<Void>.makeStream()
        LiveSessionViewModel.preloadModel = { _ in
            var it = stream.makeAsyncIterator()
            _ = await it.next()
            return nil
        }
        LiveSessionViewModel.unloadModel = { unloaded.append($0) }
        let vm = LiveSessionViewModel()
        let settings = liveSettings()
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(400))   // parked inside preload
        vm.stopLive()
        cont.yield(())                                    // preload completes late
        try? await Task.sleep(for: .milliseconds(500))
        check(vm.sessionModelState?.pinnedModel == nil,
              "Stop during preload never pins",
              "state: \(String(describing: vm.sessionModelState))")
        check(unloaded.contains("qwen3.5:4b"),
              "a preload that lands after Stop is released, not left resident",
              "unloaded: \(unloaded)")
        vm.deleteSession()
    }

    // Session B starts while A is still activating: A must not pin, and A's
    // model must be released.
    do {
        resetSeams()
        var unloaded: [String] = []
        LiveSessionViewModel.availableMemoryGB = { 24 }
        let (stream, cont) = AsyncStream<Void>.makeStream()
        var firstPreload = true
        LiveSessionViewModel.preloadModel = { _ in
            if firstPreload {
                firstPreload = false
                var it = stream.makeAsyncIterator()
                _ = await it.next()
            }
            return nil
        }
        LiveSessionViewModel.unloadModel = { unloaded.append($0) }
        let vm = LiveSessionViewModel()
        let settingsA = liveSettings("qwen3.5:9b")
        let managerA = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settingsA, ollamaManager: managerA)
        try? await Task.sleep(for: .milliseconds(400))   // A parked in preload
        let idA = vm.sessionModelState?.sessionID

        vm.stopLive()
        let settings = liveSettings("qwen3.5:4b")
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        let idB = vm.sessionModelState?.sessionID
        check(idA != nil && idB != nil && idA != idB,
              "each session gets its own UUID", "A: \(String(describing: idA)), B: \(String(describing: idB))")
        cont.yield(())                                    // A's preload lands late
        try? await Task.sleep(for: .milliseconds(600))
        check(vm.sessionModelState?.sessionID == idB,
              "the completing A activation does not overwrite B's state",
              "state: \(String(describing: vm.sessionModelState))")
        check(vm.sessionModelState?.pinnedModel != "qwen3.5:9b",
              "A's model is never pinned onto B",
              "state: \(String(describing: vm.sessionModelState))")
        check(unloaded.contains("qwen3.5:9b"),
              "A's late preload is released", "unloaded: \(unloaded)")
        vm.stopLive()
        vm.deleteSession()
    }

    // An empty session (mis-click, no words) still frees its model.
    do {
        resetSeams()
        var unloaded: [String] = []
        LiveSessionViewModel.availableMemoryGB = { 24 }
        LiveSessionViewModel.preloadModel = { _ in nil }
        LiveSessionViewModel.unloadModel = { unloaded.append($0) }
        let vm = LiveSessionViewModel()
        let settings = liveSettings("qwen3.5:4b")
        let manager = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(500))
        check(vm.sessionModelState?.pinnedModel == "qwen3.5:4b", "precondition: pinned")
        vm.stopLive()                                     // no utterances at all
        try? await Task.sleep(for: .milliseconds(500))
        check(unloaded.contains("qwen3.5:4b"),
              "empty session unloads its model", "unloaded: \(unloaded)")
        vm.deleteSession()
    }

    // Multilingual review content keeps the parser's five English headers,
    // while legacy files (no Language header) ask for dominant-language output.
    let spanishPrompt = PromptBuilder.buildPostCallReviewPrompt(
        nudges: [], transcript: "Them: El presupuesto está aprobado.",
        context: PreCallContext(), durationMinutes: 10, languageName: "Spanish")
    check(spanishPrompt.system.contains("Write all section content in Spanish"),
          "review prompt pins Spanish content")
    check(spanishPrompt.system.contains("five literal header lines")
          && spanishPrompt.user.hasSuffix("starting with TITLE:."),
          "review prompt preserves five-header parser contract")
    let legacyPrompt = PromptBuilder.buildPostCallReviewPrompt(
        nudges: [], transcript: "Them: Bonjour.", context: PreCallContext(),
        durationMinutes: 5)
    check(legacyPrompt.system.contains("transcript's dominant language"),
          "legacy review infers dominant transcript language")

    // Notes budget: cloud keeps the whole meeting, roomy local keeps up to
    // 72K, everything else keeps today's 32K head+tail trim.
    let longTranscript = String(repeating: "Them: filler words here.\n", count: 2_000)
        + "Them: MIDDLE-DECISION fourteen dollars.\n"
        + String(repeating: "You: more filler words.\n", count: 2_000)
    check(longTranscript.count > 72_000, "fixture is longer than every local budget")
    let trimmed = PromptBuilder.buildPostCallReviewPrompt(
        nudges: [], transcript: longTranscript, context: PreCallContext(),
        durationMinutes: 50, budget: .standard).user
    check(!trimmed.contains("MIDDLE-DECISION") && trimmed.contains("middle of the meeting trimmed"),
          "standard budget trims the middle")
    let cloudPrompt = PromptBuilder.buildPostCallReviewPrompt(
        nudges: [], transcript: longTranscript, context: PreCallContext(),
        durationMinutes: 50, budget: ReviewBudget.forModel("cloud:anthropic:claude-sonnet-5")).user
    check(cloudPrompt.contains("MIDDLE-DECISION") && !cloudPrompt.contains("trimmed"),
          "cloud budget sends the whole meeting")
    check(ReviewBudget.forModel("qwen3.5:9b", ramGB: 32) == .roomy
          && ReviewBudget.forModel("qwen3.5:4b", ramGB: 16) == .standard,
          "local window grows only on >=32 GB Macs")
    check(ReviewBudget.roomy.fit(String(repeating: "x", count: 60_000)).count == 60_000,
          "roomy budget keeps a 60K-char meeting whole")

    // Regenerate reads the saved goal and guests back (roles may hold commas).
    let savedContext = PreCallContext.saved(in: """
        # Meeting
        **Duration:** 50:00

        ## Pre-Call Context
        **Goal:** Agree launch pricing
        **Participants:** Ana Example (Head of Ops, Acme), Bo ()

        ## Transcript
        **Goal:** not this one
        """)
    check(savedContext.meetingGoal == "Agree launch pricing"
          && savedContext.participants.map(\.name) == ["Ana Example", "Bo"]
          && savedContext.participants.first?.role == "Head of Ops, Acme",
          "saved pre-call context round-trips goal and participants",
          "\(savedContext.meetingGoal) \(savedContext.participants)")
    check(PreCallContext.saved(in: "## Transcript\n[00:01] You: hi").meetingGoal.isEmpty,
          "files without pre-call context give an empty context")

    // Saved notes are user data, not model output: no preamble/cap losses.
    do {
        let draft = (1...9).map { "### Topic \($0)\n- Detail \($0)\n" }.joined(separator: "\n")
            + "\n**Suggested Next Steps**\n"
            + (1...9).map { "- [ ] Task \($0)" }.joined(separator: "\n")
        let parsed = MeetingReview.parseSavedMarkdown(draft)
        check(parsed.sections.count == 9 && parsed.actionItems.count == 9,
              "human notes preserve nine topics and steps without a summary")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rewrite-\(UUID())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("meeting.md")
        let original = MeetingNotesFile.settingEdited(true, in:
            MeetingNotesFile.replacingReview(in: "# Meeting\n\n## Transcript\n", with: parsed))
        try? original.write(to: url, atomically: true, encoding: .utf8)
        check(MeetingNotesFile.review(in: original)?.sections.count == 9,
              "saved notes reload all topics without summary")
        let followUp = MeetingNotesFile.FollowUp(url: url, index: 8, text: "Task 9",
                                                meetingTitle: "Meeting", date: nil)
        check(MeetingNotesFile.setDone(followUp, true), "home can tick ninth human-authored step")
        let changed = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        check(MeetingNotesFile.review(in: changed)?.actionItems.last?.isDone == true
              && MeetingNotesFile.review(in: changed)?.sections.count == 9,
              "home checkbox rewrite preserves every topic and step")
        var rewritten = parsed
        rewritten.summary = "Rewritten summary"
        do {
            let rejected = try MeetingNotesFile.saveRewrite(rewritten, to: url, expectedContent: original)
            check(rejected == nil && (try? String(contentsOf: url, encoding: .utf8)) == changed,
                  "late AI rewrite cannot overwrite a newer home checkbox change")
            let saved = try MeetingNotesFile.saveRewrite(rewritten, to: url, expectedContent: changed)
            check(saved?.contains("Rewritten summary") == true
                  && saved.map(MeetingNotesFile.isEdited) == true,
                  "unchanged file accepts rewrite and preserves edited marker")
        } catch { check(false, "rewrite persistence succeeds", "\(error)") }
    }

    // Default starts (menu bar/detection) must consume saved participant prep.
    do {
        let vm = LiveSessionViewModel()
        var context = PreCallContext()
        context.participants = [.init(name: "Morgan Example", role: "Designer")]
        vm.nextCallPrepared = true
        vm.startLive(context: context)
        try? await Task.sleep(for: .milliseconds(300))
        check(AudioCaptureManager.last?.expectedParticipants == ["Morgan Example"]
              && vm.displaySpeaker("Them") == "Morgan Example",
              "default start honors saved prep for capture and speaker naming")
        AudioCaptureManager.last?.onUtterance?(Utterance(t: 1, speaker: "Them", text: "We agreed on the design.", endT: 3))
        try? await Task.sleep(for: .milliseconds(50))
        vm.stopLive()
        let content = vm.savedPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        check(PreCallContext.saved(in: content).participants.map(\.name) == ["Morgan Example"],
              "default start saves prepared participants for later notes")
        vm.deleteSession()
        vm.startLive(context: context)
        try? await Task.sleep(for: .milliseconds(300))
        check(AudioCaptureManager.last?.expectedParticipants.isEmpty == true
              && vm.displaySpeaker("Them") == "Them",
              "next unprepared meeting does not reuse last call's guests")
        vm.stopLive()
        vm.deleteSession()
    }

    // Edit notes + redo one section.
    do {
        var notes = MeetingReview.parse(llmText: """
            TITLE:
            Pricing with Ana
            SUMMARY:
            Price agreed.
            NOTES:
            ### Pricing
            - $14 per seat
            ### Hiring
            - Two finalists
            NEXT STEPS:
            - Chase legal (You) — retention answer
            - Book review (Them) — after launch
            """)
        notes.actionItems[1].isDone = true
        // A hand edit round-trips through the saved markdown shape.
        var edited = MeetingReview.parse(llmText: notes.recapMarkdown)
        check(edited.sections.map(\.heading) == ["Pricing", "Hiring"]
              && edited.actionItems.map(\.isDone) == [false, true],
              "edited notes markdown round-trips sections and ticks")
        edited.sections[0].bullets.append("Five-seat minimum")
        let reparsed = MeetingReview.parse(llmText: edited.recapMarkdown)
        check(reparsed.sections[0].bullets == ["$14 per seat", "Five-seat minimum"],
              "a hand-added bullet survives save and reload")

        let topic = notes.replacing(.topic(1), withRewrite: "- Two finalists; decide by start date\n- Backend role still open")
        check(topic?.sections[1].bullets == ["Two finalists; decide by start date", "Backend role still open"]
              && topic?.sections[0] == notes.sections[0] && topic?.summary == notes.summary
              && topic?.actionItems.map(\.text) == notes.actionItems.map(\.text),
              "redo replaces only the chosen topic")
        let echoed = notes.replacing(.topic(0), withRewrite: "### Pricing\n- $14 per seat, five-seat minimum")
        check(echoed?.sections[0].bullets == ["$14 per seat, five-seat minimum"]
              && echoed?.sections.count == 2,
              "a rewrite that repeats its heading still lands in that topic")
        let steps = notes.replacing(.nextSteps, withRewrite: "- Chase legal (You) — retention answer\n- Book review (Them) — after launch\n- Send summary (You) — tomorrow morning")
        check(steps?.actionItems.map(\.isDone) == [false, true, false],
              "redo of next steps keeps ticks on unchanged steps")
        check(notes.replacing(.summary, withRewrite: "Teams launches at $14 per seat.")?.summary
              == "Teams launches at $14 per seat.", "redo replaces the summary")
        check(notes.replacing(.nextSteps, withRewrite: "") == nil
              && notes.replacing(.topic(9), withRewrite: "- x") == nil,
              "an empty or misaddressed rewrite leaves notes unchanged")

        let longMeeting = String(repeating: "Them: filler words here.\n", count: 2_000)
            + "Them: MIDDLE-DECISION.\n" + String(repeating: "You: more filler.\n", count: 2_000)
        let redoPrompt = PromptBuilder.buildSectionRewritePrompt(
            section: .topic(1), review: notes, request: .custom("Use first names"),
            transcript: longMeeting, context: PreCallContext.saved(in: "## Pre-Call Context\n**Goal:** Agree pricing\n"),
            languageName: "English", budget: ReviewBudget.forModel("cloud:openai:gpt-4.1"))
        check(redoPrompt.user.contains("Section: Hiring") && redoPrompt.user.contains("- Two finalists")
              && redoPrompt.user.contains("Use first names") && redoPrompt.user.contains("Meeting goal: Agree pricing")
              && redoPrompt.user.contains("MIDDLE-DECISION")
              && redoPrompt.user.contains("do not repeat their content): Pricing")
              && redoPrompt.system.contains("Never invent facts"),
              "section rewrite prompt carries the section, request, context and whole transcript")
    }

    // Home "needs attention": follow-ups from current and legacy notes,
    // statuses, ticking writes the file, and the edited marker round-trips.
    do {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-attention-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        func stamp(_ daysAgo: Double) -> String {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd'T'HH-mm"
            return f.string(from: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let current = dir.appendingPathComponent("\(stamp(1))_pricing.md")
        let legacy = dir.appendingPathComponent("\(stamp(3))_legacy.md")
        let bare = dir.appendingPathComponent("\(stamp(2))_bare.md")
        let old = dir.appendingPathComponent("\(stamp(45))_old.md")
        let header = "# Meeting\n**Talk ratio:** 40% you\n\n## Transcript\n- [00:01] You: hi\n"
            + (2...6).map { "- [00:0\($0)] Them: line \($0)\n" }.joined()
        try? (header + "\n## Review\n\n**Summary**\nPrice agreed.\n\n### Pricing\n- $14 per seat\n\n**Suggested Next Steps**\n- [ ] Chase legal on retention (You)\n- [x] Book the review (Them)\n")
            .write(to: current, atomically: true, encoding: .utf8)
        try? (header + "\n## Review\n\n**Key Takeaways**\n- Old flat notes\n\n**Suggested Next Steps**\n- Send the deck (You)\n- “I'll send it over” — Them, 01:23\n")
            .write(to: legacy, atomically: true, encoding: .utf8)
        try? header.write(to: bare, atomically: true, encoding: .utf8)
        let tiny = dir.appendingPathComponent("\(stamp(2))_tiny.md")
        try? "# Test\n\n## Transcript\n- [00:01] You: Uh\n".write(to: tiny, atomically: true, encoding: .utf8)
        try? (header + "\n## Review\n\n**Suggested Next Steps**\n- [ ] Too old (You)\n")
            .write(to: old, atomically: true, encoding: .utf8)
        let files = [current, bare, tiny, legacy, old]
        let found = MeetingNotesFile.attention(files: files, opened: [], now: now) { url, _ in url.lastPathComponent }
        check(found.followUps.map(\.text) == ["Chase legal on retention (You)", "Send the deck (You)"],
              "follow-ups: unticked steps from current and legacy notes, last 14 days, no recap quotes",
              "\(found.followUps.map(\.text))")
        check(found.statuses.map(\.kind) == [.notesReady, .noNotes, .noNotes],
              "statuses: notes ready, no notes, legacy flat notes count as no AI notes",
              "\(found.statuses.map(\.kind))")
        let seen = MeetingNotesFile.attention(files: files, opened: [current.lastPathComponent], now: now) { u, _ in u.lastPathComponent }
        check(!seen.statuses.contains { $0.url == current }, "opened notes leave notes-to-review")
        if let first = found.followUps.first {
            check(MeetingNotesFile.setDone(first, true), "ticking a follow-up writes the file")
            let after = (try? String(contentsOf: current, encoding: .utf8)) ?? ""
            check(after.contains("- [x] Chase legal on retention (You)")
                  && after.contains("Talk split (whole meeting): you 40%")
                  && after.contains("## Transcript\n- [00:01] You: hi\n- [00:02] Them: line 2"),
                  "ticked follow-up persists; transcript and talk split kept", after)
            var moved = first
            moved = .init(url: first.url, index: first.index, text: "Changed text",
                          meetingTitle: first.meetingTitle, date: first.date)
            check(!MeetingNotesFile.setDone(moved, false), "a follow-up whose line changed is not written")
        }
        let marked = MeetingNotesFile.settingEdited(true, in: header)
        check(MeetingNotesFile.isEdited(marked) && !MeetingNotesFile.isEdited(header)
              && marked.contains("**Talk ratio:** 40% you\n**Notes edited:** yes\n\n## Transcript"),
              "edited marker goes at the end of the header block", marked)
        check(MeetingNotesFile.settingEdited(false, in: marked) == header,
              "edited marker removes cleanly")
        try? FileManager.default.removeItem(at: dir)
    }

    let parsedSpanish = MeetingReview.parse(llmText: """
        TITLE:
        Presupuesto aprobado
        SUMMARY:
        El equipo aprobó el presupuesto.
        KEY TAKEAWAYS:
        - El lanzamiento sigue previsto.
        NEXT STEPS:
        - Ana — enviar el contrato — viernes
        NEXT MEETING FOCUS:
        Confirmar la fecha final.
        """)
    check(parsedSpanish.summary == "El equipo aprobó el presupuesto."
          && parsedSpanish.takeaways.count == 1
          && parsedSpanish.actionItems.count == 1,
          "Spanish content parses under English headers")

    do {
        let settings = SettingsViewModel()
        settings.meetingLanguage = .spanish
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext(), settings: settings)
        try? await Task.sleep(for: .milliseconds(300))
        AudioCaptureManager.last?.onPartialText?("You", "Confirmamos el presupuesto.")
        vm.stopLive()
        let saved = vm.savedPath.flatMap {
            try? String(contentsOfFile: $0, encoding: .utf8)
        } ?? ""
        check(vm.sessionLanguage?.code == "es" && saved.contains("**Language:** es"),
              "explicit Spanish is snapshotted and persisted")
        vm.deleteSession()
    }

    // Mid-call language switch (2026-10-01): an English call switched to
    // Polish adopts Polish, remembers it for next time, drops English-only
    // coaching, and saves as "auto" so notes regeneration re-detects.
    do {
        let settings = SettingsViewModel()
        settings.meetingLanguage = .english
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext(), settings: settings)
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (language switch)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "You",
            text: "Let's quickly confirm the launch date for next week.", endT: 4))
        capture.switchPhases = [.loading]
        vm.switchLanguage(to: .polish, settings: settings)
        check(vm.isSwitchingLanguage, "switch in progress is flagged")
        vm.switchLanguage(to: .german, settings: settings)
        try? await Task.sleep(for: .milliseconds(100))
        check(capture.languageSwitches == ["pl"],
              "a second switch during a swap is ignored", "got \(capture.languageSwitches)")
        check(vm.sessionLanguage?.code == "pl" && !vm.isSwitchingLanguage && vm.languageSwitch == nil,
              "switch adopts Polish and clears the banner")
        check(settings.meetingLanguage == .german,
              "the latest pick is remembered for the next meeting")
        capture.onUtterance?(Utterance(t: 6, speaker: "Them",
            text: "Dobra, to w takim razie przesuwamy launch na przyszły tydzień.", endT: 10))
        capture.onUtterance?(Utterance(t: 11, speaker: "You",
            text: "Tak, ale najpierw muszę to potwierdzić z zespołem w Berlinie.", endT: 15))
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.languageTally.isMultilingual && vm.languageTally.dominant == .polish,
              "tally hears Polish and English, Polish dominant",
              "spoken \(vm.languageTally.spoken.map(\.rawValue))")
        vm.switchLanguage(to: .polish, settings: settings)
        try? await Task.sleep(for: .milliseconds(50))
        check(capture.languageSwitches == ["pl"], "switching to the current language is a no-op")
        capture.switchError = CocoaError(.featureUnsupported)
        vm.switchLanguage(to: .french, settings: settings)
        try? await Task.sleep(for: .milliseconds(50))
        check(vm.sessionLanguage?.code == "pl" && vm.error != nil && !vm.isSwitchingLanguage,
              "a failed switch keeps the current language and reports it")
        vm.error = nil
        vm.stopLive()
        let saved = vm.savedPath.flatMap {
            try? String(contentsOfFile: $0, encoding: .utf8)
        } ?? ""
        check(saved.contains("**Language:** auto"),
              "a switched meeting saves as auto for re-detection")
        vm.deleteSession()
        UserDefaults.standard.removeObject(forKey: MeetingLanguageSelection.defaultsKey)
        UserDefaults.standard.removeObject(forKey: MeetingLanguageSelection.recentDefaultsKey)
    }

    // 9b. Granola-class review (2026-09-04): NOTES topic sections parse,
    //     round-trip through recapMarkdown, and pre-0.22 persisted
    //     reviews stay readable.
    do {
        let parsed = MeetingReview.parse(llmText: """
            TITLE:
            Nick · performance comp
            SUMMARY:
            Nick will own one number — contribution profit from performance.
            NOTES:
            ### Role and focus
            - Nick acting as head of marketing since Alona left; prefers performance work.
            - Noah's concern: hard to tell what Nick is winning while the company declines.
            ### Agency review
            - 565 would be fired first: ~$6-7k/month, lowest last-click Meta profit.
            Nick would step in and run Meta directly.
            NEXT STEPS:
            - Propose revised comp for Erica (Nick) — lower base, remove the $2k cap
            NEXT MEETING FOCUS:
            Let Nick finish his pushback before responding.
            """, talkShare: 0.4)
        check(parsed.sections.count == 2
              && parsed.sections[0].heading == "Role and focus"
              && parsed.sections[0].bullets.count == 2
              && parsed.sections[1].bullets.count == 1
              && parsed.sections[1].bullets[0].hasSuffix("run Meta directly."),
              "NOTES topic sections parse (headings, bullets, prose continuation)",
              "sections: \(parsed.sections)")
        check(parsed.takeaways.isEmpty && parsed.actionItems.count == 1
              && parsed.actionItems[0].text.contains("(Nick)"),
              "owner-tagged next steps survive, no takeaways leak")

        let reparsed = MeetingReview.parse(llmText: parsed.recapMarkdown, talkShare: 0.4)
        check(reparsed.sections == parsed.sections
              && reparsed.summary == parsed.summary
              && reparsed.nextFocus == parsed.nextFocus
              && reparsed.actionItems.map(\.text) == parsed.actionItems.map(\.text),
              "review round-trips through recapMarkdown (sections, focus, steps)",
              "got \(reparsed)")
        check(!reparsed.summary.contains("Talk split"),
              "talk split line never re-enters summary text")

        let legacy = MeetingReview.parse(llmText: """
            **Summary**
            Old review body.
            **Key Takeaways**
            - Existing point
            **Suggested Next Steps**
            - [x] Done thing
            **Next meeting:** Keep it shorter.
            """)
        check(legacy.takeaways == ["Existing point"] && legacy.sections.isEmpty
              && legacy.actionItems.first?.isDone == true
              && legacy.nextFocus == "Keep it shorter.",
              "pre-0.22 persisted reviews still parse (takeaways, checked step, focus)",
              "got \(legacy)")
    }

    // 9c. Smarter search (2026-09-04): multi-word queries need every word
    //     on one line; MeetingAsk retrieval picks the covering session.
    do {
        let dir = scratch.appendingPathComponent("ask-tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let older = """
        # Meeting Coach Session
        **Title:** Chad · budget
        ## Transcript
        - [00:10] You: The budget for ads is fine.
        """
        let newer = """
        # Meeting Coach Session
        **Title:** Nick · creative testing
        ## Transcript
        - [00:05] Them: JR should launch one creative per day in September.
        - [00:20] You: Daily creative testing starts Monday.
        ## Review
        ### Team direction
        - JR owns one lane: one AI-assisted creative per day.
        """
        try? older.write(to: dir.appendingPathComponent("2026-09-01T09-00_budget.md"),
                         atomically: true, encoding: .utf8)
        try? newer.write(to: dir.appendingPathComponent("2026-09-03T10-00_creative.md"),
                         atomically: true, encoding: .utf8)

        let hits = TranscriptSearch.search("creative daily", in: dir)
        check(hits.count == 1 && hits[0].text == "Daily creative testing starts Monday.",
              "multi-word search matches all words in any order",
              "hits: \(hits.map(\.text))")
        check(TranscriptSearch.search("creative budget", in: dir).isEmpty,
              "words split across sessions don't fake a line match")

        let (excerpts, sources) = MeetingAsk.buildContext(
            question: "what did we decide about JR's creative testing?", dir: dir)
        check(sources.count == 1 && sources[0].title == "Nick · creative testing"
              && excerpts.contains("JR owns one lane")
              && excerpts.contains("[00:05] Them:"),
              "ask retrieval picks the covering session with review + moments",
              "sources: \(sources.map(\.title))")
        let (sys, user) = MeetingAsk.prompt(question: "q", excerpts: "e")
        check(sys.contains("ONLY the meeting excerpts") && user.contains("Question: q"),
              "ask prompt grounds the model in the excerpts")

        // In-session ask: keyword-scored lines win; a question with no
        // content-word hits falls back to sampling the whole meeting.
        let tLines = ["[00:05] Them: JR should launch one creative per day.",
                      "[00:10] You: Sounds good.",
                      "[00:20] You: Daily creative testing starts Monday."]
        let scopedHit = MeetingAsk.sessionExcerpts(
            question: "what about creative testing?", transcriptLines: tLines,
            review: "### Team direction\n- JR owns one lane.")
        check(scopedHit.contains("JR owns one lane")
              && scopedHit.contains("[00:20]") && scopedHit.contains("Sounds good"),
              "session ask keeps notes + neighboring context around matching moments")
        let scopedGeneric = MeetingAsk.sessionExcerpts(
            question: "how did it go?", transcriptLines: tLines, review: "")
        check(scopedGeneric.contains("[00:05]"),
              "generic question samples the meeting instead of going empty")
        let longLines = (0..<100).map { "[\($0):00] Them: Routine update \($0)." }
        let genericLong = MeetingAsk.sessionExcerpts(question: "summarize", transcriptLines: longLines, review: "")
        check(genericLong.contains("[0:00]") && genericLong.contains("[99:00]"),
              "generic session retrieval includes the beginning and final decisions")
        let withTopic = longLines + ["[100:00] You: The renewal is assigned to Alex."]
        let followContext = MeetingAsk.sessionExcerpts(question: "who owns it?", transcriptLines: withTopic,
                                                       review: "", priorQuestions: ["What about the renewal?"])
        check(followContext.contains("assigned to Alex"), "follow-up retrieval retains the earlier question's subject")
        let bounded = MeetingAsk.sessionExcerpts(question: "update", transcriptLines: longLines,
                                                 review: String(repeating: "notes ", count: 500), budget: 150)
        check(bounded.count <= 150, "session retrieval honors the entire context budget")
        let longTurn = "[04:12] Them: " + String(repeating: "Background discussion. ", count: 40)
            + "The launch deadline is October 15."
        let lateAnswer = MeetingAsk.sessionExcerpts(question: "What is the launch deadline?",
                                                    transcriptLines: [longTurn], review: "")
        check(lateAnswer.contains("October 15") && lateAnswer.contains("[04:12] Them:")
              && lateAnswer.count <= 720,
              "long-turn retrieval keeps late evidence and its citation within the cap")
        let unicodeTurn = "[05:00] José: Budget discussion. " + String(repeating: "👩🏽‍💻 café discussion. ", count: 60)
            + "The budget for launch is €5000."
        let strongest = MeetingAsk.sessionExcerpts(question: "What is the budget for launch?",
                                                   transcriptLines: [unicodeTurn], review: "")
        check(strongest.contains("€5000") && strongest.contains("[05:00] José:"),
              "long-turn retrieval prefers clustered matches and handles Unicode")
        let smallWindow = MeetingAsk.sessionExcerpts(question: "launch deadline",
                                                     transcriptLines: [longTurn], review: "", budget: 150)
        check(smallWindow.count <= 150 && smallWindow.contains("October 15"),
              "matching windows preserve evidence with a small context budget")
        check(MeetingAsk.sessionExcerpts(question: "q", transcriptLines: longLines, review: "notes", budget: 0).isEmpty,
              "zero context budget produces empty context")
        let (_, followUp) = MeetingAsk.sessionPrompt(
            question: "and the second one?", excerpts: "e",
            history: [(q: "first?", a: "answer one")])
        check(followUp.contains("Earlier question: first?")
              && followUp.contains("Question: and the second one?"),
              "follow-ups carry the prior turn")
    }

    // Durable meeting chats and exact source links.
    do {
        let file = scratch.appendingPathComponent("chat-persistence.md")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try "Transcript".write(to: file, atomically: true, encoding: .utf8)
        let turns = [MeetingChatTurn(q: "Who owns it?", a: "Zoë will send it [00:12].")]
        check(try MeetingChatStore.load(for: file).isEmpty, "missing chat starts empty")
        try MeetingChatStore.save(turns, for: file)
        check(try MeetingChatStore.load(for: file) == turns, "chat round-trips IDs and Unicode answers")
        let second = scratch.appendingPathComponent("other-meeting.md")
        check(try MeetingChatStore.load(for: second).isEmpty, "chat stays scoped to its meeting")
        try "Updated notes".write(to: file, atomically: true, encoding: .utf8)
        check(try MeetingChatStore.load(for: file) == turns, "rewriting meeting notes preserves chat")
        try MeetingChatStore.remove(for: file)
        check(try MeetingChatStore.load(for: file).isEmpty, "clear chat survives reopening")
        check(FileManager.default.fileExists(atPath: file.path), "clear chat preserves transcript")
        try "broken JSON".write(to: MeetingChatStore.file(for: file), atomically: true, encoding: .utf8)
        do {
            _ = try MeetingChatStore.load(for: file)
            check(false, "corrupt chat reports an error")
        } catch { check(true, "corrupt chat reports an error") }
        try MeetingChatStore.remove(for: file)
        try FileManager.default.removeItem(at: file)
        do {
            try MeetingChatStore.save(turns, for: file)
            check(false, "deleted meeting cannot recreate a chat")
        } catch { check(true, "deleted meeting cannot recreate a chat") }
        let answer = "Zoë 🐭 [0:12], again [00:12], later [1:02:03], unknown [99:59], invalid [01:75]."
        let refs = MeetingCitations.references(in: answer, stamps: ["00:12", "62:03"])
        check(refs.map(\.line) == [0, 0, 1], "citations match exact times including hour notation")
        check(refs.first.map { (answer as NSString).substring(with: $0.range) } == "[0:12]",
              "citation ranges handle Unicode before timestamps")
        check(MeetingCitations.references(in: "[04:12]", stamps: ["04:11", "04:13"]).isEmpty,
              "unmatched citations never jump to a fabricated source")
        let vm = LiveSessionViewModel()
        try "Transcript".write(to: file, atomically: true, encoding: .utf8)
        try MeetingChatStore.save(turns, for: file)
        vm.savedPath = file.path
        vm.deleteSession()
        check(!FileManager.default.fileExists(atPath: MeetingChatStore.file(for: file).path),
              "deleting a meeting removes its saved chat")
    } catch { check(false, "chat persistence fixture", error.localizedDescription) }

    // 10. Same-person merge still works without treating an unknown call
    //     as one-on-one.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (10)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "Let me walk you through the numbers first.", endT: 4))
        capture.onUtterance?(Utterance(t: 6, speaker: "Them",
            text: "And the second half is where it gets interesting.", endT: 9))
        try? await Task.sleep(for: .milliseconds(50))
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "anna", start: 0.9, end: 4.1),
            SpeakerSegment(speaker: "Anna Jones", start: 5.8, end: 9.2),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        let merge = vm.speakerNameSuggestions.first { $0.kind == .samePerson }
        check(merge?.label == "anna" && merge?.name == "Anna Jones",
              "same-person labels surface a merge card (longer name survives)",
              "got \(String(describing: merge))")

        if let merge { vm.confirmNameSuggestion(merge) }
        check(vm.utterances.map(\.speaker) == ["Anna Jones", "Anna Jones"],
              "confirming the merge relabels the transcript",
              "got \(vm.utterances.map(\.speaker))")
        check(vm.displaySpeaker("Them") == "Them",
              "merging two labels does not establish a one-on-one guest list",
              "got \(vm.displaySpeaker("Them"))")
        vm.stopLive()
        vm.deleteSession()
    }

    // 11. Merge card in an expected 1:1 — and the overlap veto: labels
    //     whose speech overlaps in time are two real people, never merged.
    do {
        var ctx = PreCallContext()
        ctx.participants = [.init(name: "Anna Jones", role: "")]
        let vm = LiveSessionViewModel()
        vm.startLive(context: ctx, participantsConfirmed: true)
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (11)"); return
        }
        check(capture.expectedParticipants == ["Anna Jones"],
              "pre-call participants reach the capture manager (enrollment scoping)")
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "Thanks for making the time again today.", endT: 4))
        capture.onUtterance?(Utterance(t: 6, speaker: "Them",
            text: "Of course, happy to go over it together.", endT: 9))
        try? await Task.sleep(for: .milliseconds(50))

        // Overlapping speech: a real second guest talking over Anna.
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Anna Jones", start: 0.9, end: 4.1),
            SpeakerSegment(speaker: "Anna Jones", start: 5.8, end: 6.5),
            SpeakerSegment(speaker: "Them 2", start: 5.8, end: 9.2),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        check(!vm.speakerNameSuggestions.contains { $0.kind == .samePerson },
              "overlapping voices are two people — no merge card",
              "got \(vm.speakerNameSuggestions.map(\.key))")

        // Refined publish: no overlap after all → phantom slot merges into
        // the expected guest.
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Anna Jones", start: 0.9, end: 4.1),
            SpeakerSegment(speaker: "Them 2", start: 5.8, end: 9.2),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        let merge = vm.speakerNameSuggestions.first { $0.kind == .samePerson }
        check(merge?.label == "Them 2" && merge?.name == "Anna Jones",
              "expected 1:1 pairs the stray slot with the named guest",
              "got \(String(describing: merge))")
        vm.stopLive()
        vm.deleteSession()
    }

    // 12. Last-used guests cannot supply names, merge evidence, or saved
    //     attendance metadata for a new call without confirmation.
    do {
        var ctx = PreCallContext()
        ctx.participants = [.init(name: "Anna Jones", role: "")]
        let vm = LiveSessionViewModel()
        vm.startLive(context: ctx)   // "Go live" / menu bar — no form
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (12)"); return
        }
        check(capture.expectedParticipants.isEmpty,
              "an unconfirmed (last-used) guest list never scopes enrollment",
              "got \(capture.expectedParticipants)")
        capture.onPartialText?("Them", "We have been building a database for AI agents.")
        check(vm.displaySpeaker("Them") == "Them",
              "stale Anna context never labels Tadeas's live partial")
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "Here are the numbers from this week.", endT: 4))
        capture.onUtterance?(Utterance(t: 6, speaker: "Them",
            text: "Let us discuss those numbers together.", endT: 9))
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Anna Jones", start: 0.9, end: 4.1),
            SpeakerSegment(speaker: "Them 2", start: 5.9, end: 9.1),
        ])
        check(!vm.speakerNameSuggestions.contains { $0.kind == .samePerson },
              "stale one-on-one context never proposes merging different guests")
        vm.renameSpeaker("Anna Jones", to: "Tadeáš")
        vm.renameSpeaker("Them 2", to: "Jarrett")
        vm.stopLive()
        if let path = vm.savedPath {
            let body = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            check(!path.lowercased().contains("anna") && !body.contains("Anna Jones"),
                  "stale guest never leaks into saved title, filename, or transcript")
            let sidecar = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("json")
            let data = (try? Data(contentsOf: sidecar)) ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            check(json?["participants"] as? [String] == ["Tadeáš", "Jarrett"],
                  "saved metadata uses speakers from this call")
        } else { check(false, "stale-context meeting saved") }
        check(vm.preCallContext.participants.first?.name == "Anna Jones",
              "last-used form remains available without becoming attendance evidence")
        vm.deleteSession()
    }

    // 13. An expected 1:1 that turns out to have two real guests: once one
    //     slot carries a name that ISN'T the expected guest, the other slot
    //     must not be offered as a merge into it — confirming would save
    //     the second guest's voice clip under the first one's profile.
    do {
        var ctx = PreCallContext()
        ctx.participants = [.init(name: "Anna Jones", role: "")]
        let vm = LiveSessionViewModel()
        vm.startLive(context: ctx, participantsConfirmed: true)
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "capture manager wired (13)"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "Chad here, I pulled the latest numbers.", endT: 4))
        capture.onUtterance?(Utterance(t: 6, speaker: "Them",
            text: "Great, let us walk through them one by one.", endT: 9))
        try? await Task.sleep(for: .milliseconds(50))
        // Colleague named from transcript evidence; Anna is still a slot.
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Chad", start: 0.9, end: 4.1),
            SpeakerSegment(speaker: "Them 2", start: 5.8, end: 9.2),
        ])
        try? await Task.sleep(for: .milliseconds(50))
        check(!vm.speakerNameSuggestions.contains { $0.kind == .samePerson },
              "a name that is not the expected guest never absorbs the other slot",
              "got \(vm.speakerNameSuggestions.map(\.key))")
        vm.stopLive()
        vm.deleteSession()
    }

    // A named first voice is not evidence that the call has only one guest.
    for confirmedGroup in [false, true] {
        var ctx = PreCallContext()
        ctx.participants = [.init(name: "Tadeáš", role: ""), .init(name: "Jarrett", role: "")]
        let vm = LiveSessionViewModel()
        vm.startLive(context: ctx, participantsConfirmed: confirmedGroup)
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else {
            check(false, "group capture wired"); return
        }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them",
            text: "We have been building a database for agents.", endT: 4))
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
        ])
        vm.renameSpeaker("Them 1", to: "Tadeáš")
        capture.onPartialText?("Them", "Jarrett speaking next, before diarization catches up.")
        check(vm.displaySpeaker("Them") == "Them" && vm.displaySpeaker("Them 2") == "Them 2",
              "first named speaker never claims group/unknown live speech (confirmed=\(confirmedGroup))")
        check(vm.utterances.first?.speaker == "Tadeáš",
              "group-call naming preserves the identified speaker")
        capture.onUtterance?(Utterance(t: 6, speaker: "Them",
            text: "I have another question about the database.", endT: 9))
        capture.onSpeakerSegments?(.system, [
            SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
            SpeakerSegment(speaker: "Them 2", start: 5.9, end: 9.1),
        ])
        vm.renameSpeaker("Them 2", to: "Jarrett")
        check(vm.utterances.map(\.speaker) == ["Tadeáš", "Jarrett"],
              "both remote people retain separate named turns")
        vm.stopLive()
        vm.deleteSession()
    }

    // Renaming an undiarized line must not label every future remote voice.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        guard let capture = AudioCaptureManager.last else { return }
        capture.onUtterance?(Utterance(t: 1, speaker: "Them", text: "Tadeas here.", endT: 3))
        vm.renameSpeaker("Them", to: "Tadeáš")
        capture.onUtterance?(Utterance(t: 5, speaker: "Them", text: "Jarrett here.", endT: 7))
        check(vm.utterances.map(\.speaker) == ["Tadeáš", "Them"],
              "base-label rename does not claim future unknown voices")
        check(vm.displaySpeaker("Them") == "Them", "base-label rename leaves group partials neutral")
        vm.stopLive()
        vm.deleteSession()
    }

    // One person saved under two names must enroll ONCE (2026-09-01 field
    // report: "anna" + "Anna Jones" both enrolled → her turns flipped
    // between the two names and short replies fell back to raw "Them").
    do {
        check(VoiceProfileStore.samePerson("anna", "Anna Jones")
              && VoiceProfileStore.samePerson("Anna Jones", "anna")
              && VoiceProfileStore.samePerson("Nick C", "nick")
              && !VoiceProfileStore.samePerson("Anna Smith", "Anna Jones")
              && !VoiceProfileStore.samePerson("anna", "Ayman"),
              "same-person name matching")

        func profile(_ name: String) -> VoiceProfile {
            VoiceProfile(name: name, sampleRate: 16_000, audio: Data(),
                         createdAt: Date(), lastUsedAt: Date())
        }
        let collapsed = VoiceProfileStore.collapseSamePerson(
            [profile("anna"), profile("Ayman"), profile("Anna Jones")])
        check(collapsed.map(\.name) == ["anna", "Ayman"],
              "duplicate profiles collapse for enrollment, first in order wins",
              "got \(collapsed.map(\.name))")

        // Enrollment scoping: named pre-call participants enroll ONLY
        // matching profiles; nobody named means nobody enrolled.
        let scoped = VoiceProfileStore.selectForEnrollment(
            [profile("Anna Jones"), profile("Ayman"), profile("Chad Boyda")],
            expecting: ["anna"])
        check(scoped.map(\.name) == ["Anna Jones"],
              "pre-call participants scope enrollment to matching profiles",
              "got \(scoped.map(\.name))")
        check(VoiceProfileStore.selectForEnrollment([profile("anna")], expecting: []).isEmpty,
              "even a single remembered voice needs a confirmed guest")
        check(VoiceProfileStore.selectForEnrollment([profile("anna")], expecting: ["Tadeáš"]).isEmpty,
              "an unknown guest cannot enroll an absent remembered voice")
        let capped = VoiceProfileStore.selectForEnrollment(
            (1...6).map { profile("Person \($0)") }, expecting: [])
        check(capped.isEmpty,
              "no confirmed participants never enrolls recent contacts",
              "got \(capped.map(\.name))")
    }

    // Deleting a saved meeting removes only its own files, including chat.
    do {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let transcript = folder.appendingPathComponent("2026-09-24T10-00_delete.md")
        let metadata = transcript.deletingPathExtension().appendingPathExtension("json")
        let chat = MeetingChatStore.file(for: transcript)
        let index = folder.appendingPathComponent("index.jsonl")
        let neighbor = folder.appendingPathComponent("2026-09-24T11-00_keep.md")
        for file in [transcript, metadata, chat, index, neighbor] {
            try "fixture".write(to: file, atomically: true, encoding: .utf8)
        }
        try TranscriptStore.deleteMeeting(at: transcript)
        check([transcript, metadata, chat].allSatisfy { !fm.fileExists(atPath: $0.path) },
              "delete removes transcript, notes metadata and saved chat")
        check([index, neighbor].allSatisfy { fm.fileExists(atPath: $0.path) },
              "delete preserves append-only index and neighboring meetings")
        try TranscriptStore.deleteMeeting(at: transcript)
        check(true, "delete tolerates already removed files")
        do {
            try MeetingChatStore.save([], for: transcript)
            check(false, "late chat save cannot resurrect deleted meeting")
        } catch {
            check(!fm.fileExists(atPath: chat.path), "late chat save cannot resurrect deleted meeting")
        }
        // A regular file as a parent is an actual filesystem error, not a missing meeting.
        do {
            try TranscriptStore.deleteMeeting(at: neighbor.appendingPathComponent("meeting.md"))
            check(false, "delete surfaces filesystem errors")
        } catch {
            check(true, "delete surfaces filesystem errors")
        }
    } catch {
        check(false, "saved meeting deletion fixtures", error.localizedDescription)
    }

    // Mixed-channel profile audio must exclude every overlapping voice.
    do {
        check(VoiceClipSelection.soloRanges(start: 0, end: 10, excluding: []) == [0..<10],
              "solo voice keeps its full clip")
        check(VoiceClipSelection.soloRanges(start: 0, end: 10,
                  excluding: [4..<7, 2..<5, 9..<12, -2..<1]) == [1..<2, 7..<9],
              "overlapping, unordered interruptions leave only clean speech")
        check(VoiceClipSelection.soloRanges(start: 1, end: 3, excluding: [0..<4]).isEmpty,
              "fully overlapping speech cannot become a saved voice")
        check(VoiceClipSelection.soloRanges(start: 1, end: 3,
                  excluding: [0..<1, 3..<4]) == [1..<3],
              "adjacent turns do not discard solo speech")
        check(VoiceClipSelection.soloRanges(start: 2, end: 2, excluding: []).isEmpty,
              "empty speech produces no clip")
    }

    // A capture gap must advance the diarizer's clock by the whole gap. The
    // backfill used to go in as 16 kHz samples through a 48 kHz source's
    // decimator, so a 6 s gap counted as 2 s and later speakers landed 4 s
    // early.
    do {
        var intake = DiarizerIntake()
        var fed = 0.0
        func add(_ chunk: (samples: [Float], rate: Double)?) {
            if let chunk { fed += Double(chunk.samples.count) / chunk.rate }
        }
        for _ in 0..<100 {   // 1 s of 48 kHz capture in 10 ms buffers
            add(intake.audio([Float](repeating: 0.1, count: 480), sampleRate: 48_000))
        }
        fed += Double(intake.silence(seconds: 6).samples) / intake.modelRate
        for _ in 0..<100 {
            add(intake.audio([Float](repeating: 0.1, count: 480), sampleRate: 48_000))
        }
        check(abs(fed - 8) < 0.01, "diarizer clock: 48 kHz capture with a 6 s gap counts 8 s",
              "got \(fed)")

        var passthrough = DiarizerIntake()
        let chunk = passthrough.audio([Float](repeating: 0.1, count: 4410), sampleRate: 44_100)
        check(chunk?.rate == 44_100 && chunk?.samples.count == 4410,
              "diarizer intake: non-multiple rates pass through for the model to resample")
        let quiet = passthrough.silence(seconds: 2.5)
        check(quiet.rate == 16_000 && quiet.samples == 40_000
              && quiet.fullChunks == 2 && quiet.remainder == 8_000,
              "diarizer intake: silence is sized at the model rate, in one-second chunks")
        let hour = passthrough.silence(seconds: 3600)
        check(hour.chunk == 16_000 && hour.fullChunks == 3600 && hour.remainder == 0,
              "diarizer intake: an hour-long gap is never one allocation")

        // The microphone comes back at a different rate (AirPods connect):
        // the clock must keep real time, not reuse the first rate's factor.
        var switching = DiarizerIntake()
        var clock = 0.0
        for _ in 0..<100 {
            if let c = switching.audio([Float](repeating: 0.1, count: 480), sampleRate: 48_000) {
                clock += Double(c.samples.count) / c.rate
            }
        }
        for _ in 0..<100 {
            if let c = switching.audio([Float](repeating: 0.1, count: 240), sampleRate: 24_000) {
                clock += Double(c.samples.count) / c.rate
            }
        }
        check(abs(clock - 2) < 0.01, "diarizer clock: a mid-call rate change keeps real time",
              "got \(clock)")
    }

    // The notes written at Stop must see the same speaker names as the saved
    // file. In a confirmed one-on-one the model used to get "Them 1:".
    do {
        resetSeams()
        var prompt: String?
        LiveSessionViewModel.availableMemoryGB = { nil }
        LiveSessionViewModel.completeReview = { _, _, user in prompt = user; return "SUMMARY\nA recap." }
        let vm = LiveSessionViewModel()
        let settings = liveSettings()
        settings.usesCloudAI = true
        settings.selectedModel = AIConfiguration(provider: .openai, model: "gpt-4.1-mini").modelReference
        settings.availableModels = []
        settings.ollamaReachable = true
        let manager = OllamaManager()
        manager.engineAvailable = false
        var ctx = PreCallContext()
        ctx.participants = [.init(name: "Jamie", role: "")]
        vm.startLive(context: ctx, settings: settings, ollamaManager: manager,
                     participantsConfirmed: true)
        try? await Task.sleep(for: .milliseconds(500))
        if let capture = AudioCaptureManager.last {
            capture.onUtterance?(Utterance(t: 1, speaker: "Them",
                text: "I will send the contract over by Friday.", endT: 3))
            try? await Task.sleep(for: .milliseconds(50))
            capture.onSpeakerSegments?(.system, [
                SpeakerSegment(speaker: "Them 1", start: 0.9, end: 3.1),
            ])
            try? await Task.sleep(for: .milliseconds(50))
            vm.renameSpeaker("Them 1", to: "Jamie")
            capture.onUtterance?(Utterance(t: 5, speaker: "You",
                text: "Perfect, thank you.", endT: 6))
            capture.onUtterance?(Utterance(t: 8, speaker: "Them",
                text: "Anything else you need from me?", endT: 10))
            try? await Task.sleep(for: .milliseconds(50))
        } else {
            check(false, "capture manager wired (notes names)")
        }
        vm.stopLive()
        vm.generateReview(ollamaManager: manager, settings: settings)
        try? await Task.sleep(for: .milliseconds(200))
        let sent = prompt ?? ""
        check(sent.contains("Jamie: I will send the contract over by Friday.")
              && sent.contains("Jamie: Anything else you need from me?"),
              "notes prompt names the one-on-one guest", "prompt: \(sent.suffix(400))")
        check(!sent.contains("Them 1:") && !sent.contains("Them:"),
              "notes prompt carries no raw Them labels in a one-on-one",
              "prompt: \(sent.suffix(400))")
        check(sent.contains("You: Perfect, thank you."), "notes prompt keeps You as You")
        vm.deleteSession()
    }

    // Planned questions tick off from what was said, reading each turn once:
    // a turn that grows is read again, a hand-unticked question stays off,
    // and a question added mid-call is checked against earlier turns.
    do {
        resetSeams()
        let vm = LiveSessionViewModel()
        var ctx = PreCallContext()
        ctx.plannedQuestions = ["What is your budget for this quarter?",
                                "Do you run Kubernetes clusters?"]
        vm.startLive(context: ctx)
        try? await Task.sleep(for: .milliseconds(300))
        if let capture = AudioCaptureManager.last {
            capture.onUtterance?(Utterance(t: 1, speaker: "You",
                text: "Before we start, who signs the contract on your side?", endT: 3))
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.askedPlannedQuestions.isEmpty, "planned question: unrelated speech ticks nothing")
            capture.onUtterance?(Utterance(t: 4, speaker: "You",
                text: "And tell me about the budget", endT: 5))
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.askedPlannedQuestions.isEmpty, "planned question: half the keywords is not enough")
            capture.onUtterance?(Utterance(t: 6, speaker: "You",
                text: "you have set aside for this quarter.", endT: 8))
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.turns.count == 1 && vm.askedPlannedQuestions == [0],
                  "planned question: a turn that grows is read again",
                  "turns \(vm.turns.count), asked \(vm.askedPlannedQuestions)")

            vm.togglePlannedQuestion(0)
            capture.onUtterance?(Utterance(t: 9, speaker: "You",
                text: "So the budget this quarter is fixed.", endT: 11))
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.askedPlannedQuestions.isEmpty, "planned question: a hand-unticked question stays off")

            vm.preCallContext.plannedQuestions.append("Who signs the contract?")
            capture.onUtterance?(Utterance(t: 13, speaker: "Them",
                text: "That makes sense.", endT: 14))
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.askedPlannedQuestions == [2],
                  "planned question: one added mid-call is checked against earlier turns",
                  "asked \(vm.askedPlannedQuestions)")

            // A misheard-term fix rewrites the turn in place at the same
            // length; the corrected text must be read again.
            capture.onUtterance?(Utterance(t: 15, speaker: "You",
                text: "On our side,", endT: 16))
            capture.onUtterance?(Utterance(t: 16, speaker: "You",
                text: "we run Kubernetis in production.", endT: 18))
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.askedPlannedQuestions == [2], "planned question: a misheard keyword does not tick")
            vm.fixMisheardTerm(wrote: "Kubernetis", canonical: "Kubernetes")
            capture.onUtterance?(Utterance(t: 20, speaker: "Them",
                text: "Good to know.", endT: 21))
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.askedPlannedQuestions == [1, 2],
                  "planned question: a same-length term fix is read again",
                  "asked \(vm.askedPlannedQuestions), turn \(vm.turns.dropLast().last?.text ?? "")")
        } else {
            check(false, "capture manager wired (planned questions)")
        }
        vm.stopLive()
        vm.deleteSession()
    }

    // Naming a second person must not move the first person's lines
    // (customer report 2026-11-24). The newest remote line is still bare
    // "Them" while the diarizer catches up; naming it used to rename
    // voice slot 0, which already belonged to the first named person.
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        if let capture = AudioCaptureManager.last {
            capture.onUtterance?(Utterance(t: 1, speaker: "Them",
                text: "Morning all, Riya here with the numbers.", endT: 4))
            capture.onSpeakerSegments?(.system, [
                SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
            ])
            try? await Task.sleep(for: .milliseconds(50))
            vm.renameSpeaker("Them 1", to: "Riya")

            capture.onUtterance?(Utterance(t: 6, speaker: "Them",
                text: "Thanks, Marek speaking, one question on that.", endT: 9))
            try? await Task.sleep(for: .milliseconds(50))
            var rows = TurnBuilder()
            rows.rebuild(vm.utterances)
            if let row = rows.turns.last {
                vm.renameSpeaker(in: row, to: "Marek")
            }
            check(vm.utterances.map(\.speaker) == ["Riya", "Marek"],
                  "naming an unmatched row leaves the first person's lines alone",
                  "got \(vm.utterances.map(\.speaker))")
            check(!capture.renames.contains { $0.0 == "Them" },
                  "a bare label is not sent to the diarizer once voices have labels",
                  "got \(capture.renames)")

            capture.onUtterance?(Utterance(t: 11, speaker: "Them", text: "Okay.", endT: 11.4))
            check(vm.utterances.last?.speaker == "Them",
                  "naming one unmatched row does not name the next one")

            // The diarizer catches up: the named row was a second voice.
            capture.onSpeakerSegments?(.system, [
                SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
                SpeakerSegment(speaker: "Them 2", start: 5.9, end: 9.1),
            ])
            try? await Task.sleep(for: .milliseconds(50))
            check(capture.renames.contains { $0 == ("Them 2", "Marek") },
                  "the voice that owns a named row takes the name",
                  "got \(capture.renames)")
            check(vm.utterances.map(\.speaker) == ["Riya", "Marek", "Them"],
                  "attribution keeps the name the user gave the row",
                  "got \(vm.utterances.map(\.speaker))")

            capture.onUtterance?(Utterance(t: 13, speaker: "Them",
                text: "Marek again with a follow up on timing.", endT: 16))
            capture.onSpeakerSegments?(.system, [
                SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
                SpeakerSegment(speaker: "Them 2", start: 5.9, end: 9.1),
                SpeakerSegment(speaker: "Them 2", start: 12.9, end: 16.1),
            ])
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.utterances.map(\.speaker) == ["Riya", "Marek", "Them", "Marek"],
                  "later speech from that voice carries the name",
                  "got \(vm.utterances.map(\.speaker))")

            // A label-wide bare rename (a suggestion made before the split).
            vm.renameSpeaker("Them", to: "Lena")
            check(vm.utterances.map(\.speaker) == ["Riya", "Marek", "Lena", "Marek"]
                  && !capture.renames.contains { $0.0 == "Them" },
                  "a bare-label rename touches only unmatched lines",
                  "got \(vm.utterances.map(\.speaker)), \(capture.renames)")
        } else {
            check(false, "capture manager wired (second speaker naming)")
        }
        vm.stopLive()
        vm.deleteSession()
    }

    // Review follow-ups on row naming (2026-11-24).
    do {
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext())
        try? await Task.sleep(for: .milliseconds(300))
        if let capture = AudioCaptureManager.last {
            // Named before the diarizer's first publish: the name holds and
            // the voice that owns those lines takes it (profile path).
            capture.onUtterance?(Utterance(t: 1, speaker: "Them",
                text: "Hello, Dana here from the design team.", endT: 4))
            vm.renameSpeaker("Them", to: "Dana")
            check(!capture.renames.contains { $0.0 == "Them" },
                  "a bare label is never sent to the diarizer", "got \(capture.renames)")
            capture.onSpeakerSegments?(.system, [
                SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
            ])
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.utterances.map(\.speaker) == ["Dana"]
                  && capture.renames.contains { $0 == ("Them 1", "Dana") },
                  "an early name survives the first publish and reaches the voice",
                  "got \(vm.utterances.map(\.speaker)), \(capture.renames)")

            // A row given a name a voice already carries stays that way.
            capture.onUtterance?(Utterance(t: 6, speaker: "Them", text: "Right, agreed on that.", endT: 8))
            var rows = TurnBuilder()
            rows.rebuild(vm.utterances)
            if let row = rows.turns.last { vm.renameSpeaker(in: row, to: "Dana") }
            capture.onSpeakerSegments?(.system, [
                SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
                SpeakerSegment(speaker: "Them 2", start: 5.9, end: 8.1),
            ])
            try? await Task.sleep(for: .milliseconds(50))
            check(vm.utterances.map(\.speaker) == ["Dana", "Dana"]
                  && !capture.renames.contains { $0.0 == "Them 2" },
                  "a row the user labeled is not relabeled by a later pass",
                  "got \(vm.utterances.map(\.speaker)), \(capture.renames)")

            // A row name that a voice is then given must not go on to
            // claim a third voice.
            capture.onUtterance?(Utterance(t: 10, speaker: "Them", text: "Ines speaking, quick point.", endT: 12))
            rows.rebuild(vm.utterances)
            if let row = rows.turns.last { vm.renameSpeaker(in: row, to: "Ines") }
            vm.renameSpeaker("Them 2", to: "Ines")
            capture.onSpeakerSegments?(.system, [
                SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
                SpeakerSegment(speaker: "Them 2", start: 5.9, end: 8.1),
                SpeakerSegment(speaker: "Them 3", start: 9.9, end: 12.1),
            ])
            try? await Task.sleep(for: .milliseconds(50))
            check(!capture.renames.contains { $0.0 == "Them 3" },
                  "a name a voice already carries does not bind a second voice",
                  "got \(capture.renames)")

            // The row was attributed while the popover was open: the name
            // goes to the voice it became.
            capture.onUtterance?(Utterance(t: 14, speaker: "Them", text: "And one more thing from me.", endT: 17))
            rows.rebuild(vm.utterances)
            let stale = rows.turns.last
            capture.onSpeakerSegments?(.system, [
                SpeakerSegment(speaker: "Them 1", start: 0.9, end: 4.1),
                SpeakerSegment(speaker: "Them 2", start: 5.9, end: 8.1),
                SpeakerSegment(speaker: "Them 3", start: 9.9, end: 12.1),
                SpeakerSegment(speaker: "Them 4", start: 13.9, end: 17.1),
            ])
            try? await Task.sleep(for: .milliseconds(50))
            if let stale { vm.renameSpeaker(in: stale, to: "Odile") }
            check(vm.utterances.last?.speaker == "Odile"
                  && capture.renames.contains { $0 == ("Them 4", "Odile") },
                  "a row attributed mid-rename names the voice it became",
                  "got \(vm.utterances.map(\.speaker)), \(capture.renames)")
        } else {
            check(false, "capture manager wired (row naming follow-ups)")
        }
        vm.stopLive()
        vm.deleteSession()
    }

    // Name suggestions: bare "Them" is one person only until voices are
    // told apart.
    do {
        check(SpeakerNameInference.nameableLabels(in: ["You", "Them", "Them"]) == ["Them"],
              "an undiarized call can still get a name suggestion")
        check(SpeakerNameInference.nameableLabels(in: ["You", "Them", "Them 1", "Riya"]) == ["Them 1"],
              "no name suggestion for bare Them once speakers are told apart")
        check(SpeakerNameInference.nameableLabels(in: ["You", "Speaker 1", "Them"]) == ["Speaker 1", "Them"],
              "numbered in-room speakers do not hide the remote side from suggestions")
    }

    // Speaker names in a saved meeting: every line or one line, transcript
    // lines only.
    do {
        let file = """
        # Weekly sync

        ## Transcript
        - [00:01] You: Hello there
        - [00:05] Them 1: Hi, Riya here
        - [00:09] Them 1: Marek here too

        ## Nudges
        - [00:07] Them 1: not a transcript line

        ## Review

        - [00:05] Them 1: quoted in the notes

        """
        let all = MeetingNotesFile.renamingSpeaker("Them 1", to: "Riya", in: file)
        check(all.contains("- [00:05] Riya: Hi, Riya here")
              && all.contains("- [00:09] Riya: Marek here too"),
              "saved rename covers every line by that speaker", all)
        check(all.contains("- [00:07] Them 1: not a transcript line")
              && all.contains("- [00:05] Them 1: quoted in the notes"),
              "saved rename leaves nudges and notes as written", all)
        let one = MeetingNotesFile.renamingSpeaker("Them 1", to: "Marek", onlyLine: 2, in: file)
        check(one.contains("- [00:05] Them 1: Hi, Riya here")
              && one.contains("- [00:09] Marek: Marek here too"),
              "saved rename can fix a single line", one)
        let stamped = MeetingNotesFile.renamingSpeaker("Them 1", to: "Marek", atStamp: "00:09", in: file)
        check(stamped == one, "saved rename can target a line by its time", stamped)
        check(MeetingNotesFile.renamingSpeaker("Them 1", to: "  ", in: file) == file,
              "an empty name changes nothing")
        check(MeetingNotesFile.renamingSpeaker("Them 1", to: "Riya: PM", in: file)
                .contains("- [00:05] Riya  PM: Hi, Riya here"),
              "a colon in a name cannot break the saved line")
    }

    // Final speaker pass: mapping the offline clusters onto live names.
    do {
        func seg(_ who: String, _ a: Double, _ b: Double) -> SpeakerSegment {
            SpeakerSegment(speaker: who, start: a, end: b)
        }
        func span(_ c: String, _ a: Double, _ b: Double) -> FinalSpeakerPass.ClusterSpan {
            .init(cluster: c, start: a, end: b)
        }
        // Two named people whose lines the live model mixed up: cluster A is
        // really Jonas, cluster B really Petra.
        let live = [seg("Jonas", 0, 30), seg("Petra", 30, 40), seg("Jonas", 40, 50),
                    seg("Petra", 50, 80), seg("Jonas", 80, 90)]
        let offline = [span("A", 0, 40), span("B", 40, 90)]
        let fixed = FinalSpeakerPass.relabel(offline: offline, live: live, labelPrefix: "Them")
        check(fixed == [seg("Jonas", 0, 40), seg("Petra", 40, 90)],
              "final pass: each voice keeps the name it mostly carried", "\(String(describing: fixed))")

        // A voice the live model never told apart gets the next free slot,
        // not a slot label that is already in use.
        let oneLive = [seg("Jonas", 0, 60), seg("Them 2", 60, 61)]
        let twoVoices = FinalSpeakerPass.relabel(offline: [span("A", 0, 35), span("B", 35, 60)],
                                                 live: oneLive, labelPrefix: "Them")
        check(twoVoices == [seg("Jonas", 0, 35), seg("Them 1", 35, 60)],
              "final pass: a newly separated voice takes a free slot label", "\(String(describing: twoVoices))")

        // A voice the live model invented disappears.
        let phantom = [seg("Jonas", 0, 20), seg("Them 2", 20, 24), seg("Jonas", 24, 60)]
        let merged = FinalSpeakerPass.relabel(offline: [span("A", 0, 60)], live: phantom, labelPrefix: "Them")
        check(merged == [seg("Jonas", 0, 60)], "final pass: a phantom live voice is dropped")

        // A new voice never takes a slot label the diarizer could read as
        // one of its own slots, and a merge the user made is kept.
        let above = FinalSpeakerPass.relabel(offline: [span("A", 0, 35), span("B", 35, 60)],
                                             live: [seg("Jonas", 0, 60)], labelPrefix: "Them", firstFreeSlot: 3)
        check(above?.map(\.speaker) == ["Jonas", "Them 3"],
              "final pass: a new voice is numbered above the diarizer's slots", "\(String(describing: above))")
        let kept = FinalSpeakerPass.relabel(offline: [span("A", 0, 35), span("B", 35, 60)],
                                            live: [seg("Jonas", 0, 60)], labelPrefix: "Them", shared: ["Jonas"])
        check(kept?.map(\.speaker) == ["Jonas", "Jonas"],
              "final pass: two voices merged under one name stay merged", "\(String(describing: kept))")

        check(FinalSpeakerPass.relabel(offline: [], live: live, labelPrefix: "Them") == nil
              && FinalSpeakerPass.relabel(offline: [span("A", 0, 5)], live: live, labelPrefix: "Them") == nil,
              "final pass: an empty or thin result keeps the live labels")
        check(FinalSpeakerPass.relabel(offline: [span("A", 0, 50), span("B", 50, 70)], live: [],
                                       labelPrefix: "Speaker")?.map(\.speaker) == ["Speaker 1", "Speaker 2"],
              "final pass: works when the live model produced nothing")

        let truth = [seg("a", 0, 40), seg("b", 40, 90)]
        check(FinalSpeakerPass.confusion(truth: truth, hypothesis: fixed ?? []) < 0.01,
              "confusion: a relabeling with other names scores zero")
        let liveScore = FinalSpeakerPass.confusion(truth: truth, hypothesis: live)
        check(liveScore > 0.3 && liveScore < 0.36, "confusion: swapped stretches are counted", "\(liveScore)")
    }

    // The call's audio archive: clock in seconds, whatever the source rate.
    do {
        let dir = scratch.appendingPathComponent("archive")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let archive = SpeakerAudioArchive(directory: dir) {
            archive.append([Float](repeating: 0.1, count: 16_000), rate: 16_000)
            archive.append([Float](repeating: 0.1, count: 44_100), rate: 44_100)
            archive.append([Float](repeating: 0.1, count: 24_000), rate: 24_000)
            check(abs(archive.seconds - 3) < 0.001, "archive: seconds follow the audio at any rate",
                  "\(archive.seconds)")
            // Many odd-sized chunks: rounding each one must not add up.
            for _ in 0..<600 { archive.append([Float](repeating: 0.1, count: 4_096), rate: 24_000) }
            let expected = 3 + 600 * 4_096 / 24_000.0
            check(abs(archive.seconds - expected) < 0.001, "archive: no drift over many chunks",
                  "\(archive.seconds) vs \(expected)")
            archive.close()
            let size = (try? FileManager.default.attributesOfItem(atPath: archive.url.path)[.size] as? Int) ?? 0
            check(size == archive.samples * 4, "archive: 16 kHz Float32 on disk", "\(size)")
            SpeakerAudioArchive.removeLeftovers(in: dir)
            check(FileManager.default.fileExists(atPath: archive.url.path),
                  "archive: a recent file is not treated as a leftover")
            SpeakerAudioArchive.removeLeftovers(in: dir, now: Date().addingTimeInterval(24 * 3600))
            check(!FileManager.default.fileExists(atPath: archive.url.path),
                  "archive: an old leftover is removed")
        } else {
            check(false, "archive: temp file can be created")
        }
    }

    // After Stop the whole-call pass relabels the transcript, the saved
    // file, and what the notes are written from.
    do {
        resetSeams()
        var prompt = ""
        var attempts = 0
        LiveSessionViewModel.completeReview = { _, _, user in
            attempts += 1
            prompt = user
            return attempts == 1 ? "SUMMARY:\nDraft before relabel." : "SUMMARY:\nFinal pass notes."
        }
        let settings = liveSettings()
        settings.semanticCoachEnabled = false
        let vm = LiveSessionViewModel()
        // Held here: the session keeps its engine weakly.
        let engine = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: engine)
        try? await Task.sleep(for: .milliseconds(150))
        if let capture = AudioCaptureManager.last {
            capture.onUtterance?(Utterance(t: 1, speaker: "Them", text: "The budget is approved for next quarter.", endT: 5))
            capture.onUtterance?(Utterance(t: 6, speaker: "Them", text: "I will send the contract on Friday.", endT: 10))
            capture.onUtterance?(Utterance(t: 11, speaker: "Them", text: "Thanks, that works for our team.", endT: 15))
            // Live: everything lands on one voice, which the user names.
            capture.onSpeakerSegments?(.system, [SpeakerSegment(speaker: "Them 1", start: 0.5, end: 15.5)])
            try? await Task.sleep(for: .milliseconds(50))
            vm.renameSpeaker("Them 1", to: "Jonas")
            check(vm.utterances.map(\.speaker) == ["Jonas", "Jonas", "Jonas"], "live labels before the final pass")
            // Final pass: the middle line was someone else.
            capture.finalPass = [(.system, [
                SpeakerSegment(speaker: "Jonas", start: 0.5, end: 5.5),
                SpeakerSegment(speaker: "Them 1", start: 5.6, end: 10.4),
                SpeakerSegment(speaker: "Jonas", start: 10.6, end: 15.5),
            ])]
            capture.finalPassDelay = .milliseconds(250)
            vm.stopLive()
            try? await Task.sleep(for: .milliseconds(100))
            let firstSave = vm.savedPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
            check(vm.isGeneratingSummary && attempts == 1 && vm.meetingReview?.summary.contains("Draft before relabel") == true
                  && !firstSave.contains("Draft before relabel"), "notes draft visible during speaker pass but absent from saved file")
            try? await Task.sleep(for: .milliseconds(400))
            check(vm.utterances.map(\.speaker) == ["Jonas", "Them 1", "Jonas"],
                  "final pass relabels the transcript (a reused slot label is not the renamed voice)",
                  "got \(vm.utterances.map(\.speaker))")
            check(vm.turns.map(\.speaker) == ["Jonas", "Them 1", "Jonas"], "final pass rebuilds the turns",
                  "got \(vm.turns.map(\.speaker))")
            let saved = vm.savedPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
            check(saved.contains("Them 1: I will send the contract on Friday.")
                  && saved.contains("Jonas: The budget is approved"),
                  "final pass rewrites the saved transcript", saved)
            check(prompt.contains("Them 1: I will send the contract on Friday.")
                  && !vm.isGeneratingSummary && vm.meetingReview != nil,
                  "notes are written from the final speakers", prompt)
            check(attempts == 2 && saved.contains("Final pass notes.") && !saved.contains("Draft before relabel"),
                  "changed speaker labels replace draft before publishing")
            check(vm.nudges.isEmpty || !vm.isLive, "no nudge fires from a relabel after Stop")
        } else {
            check(false, "capture manager wired (final pass)")
        }
        vm.deleteSession()
    }

    do {
        resetSeams()
        var attempts = 0
        LiveSessionViewModel.completeReview = { _, _, _ in
            attempts += 1
            return "SUMMARY:\nUnchanged speakers."
        }
        let settings = liveSettings()
        settings.semanticCoachEnabled = false
        let vm = LiveSessionViewModel()
        let engine = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: engine)
        try? await Task.sleep(for: .milliseconds(100))
        AudioCaptureManager.last?.onUtterance?(Utterance(t: 1, speaker: "You", text: "Ship the update Tuesday."))
        AudioCaptureManager.last?.finalPassDelay = .milliseconds(150)
        vm.stopLive()
        try? await Task.sleep(for: .milliseconds(350))
        check(attempts == 1 && !vm.isGeneratingSummary && vm.meetingReview?.summary.contains("Unchanged speakers") == true,
              "unchanged speakers reuse one AI draft")
        vm.deleteSession()
    }

    // The next meeting starting must not drop the previous meeting's notes.
    do {
        resetSeams()
        let gate = AsyncStream<Void>.makeStream()
        LiveSessionViewModel.completeReview = { _, _, _ in
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
            return "SUMMARY:\nNotes for the first meeting."
        }
        let settings = liveSettings()
        settings.semanticCoachEnabled = false
        let manager = OllamaManager()
        let vm = LiveSessionViewModel()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(150))
        AudioCaptureManager.last?.onUtterance?(Utterance(t: 1, speaker: "You", text: "First meeting, ship it Tuesday.", endT: 3))
        vm.stopLive()
        let firstPath = vm.savedPath
        try? await Task.sleep(for: .milliseconds(100))
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: manager)
        try? await Task.sleep(for: .milliseconds(100))
        gate.continuation.yield(())
        gate.continuation.finish()
        try? await Task.sleep(for: .milliseconds(150))
        let first = firstPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        check(first.contains("## Review") && first.contains("Notes for the first meeting."),
              "notes still land in a meeting's file after the next meeting starts", first)
        check(vm.meetingReview == nil, "and never become the new meeting's notes")
        vm.stopLive()
        vm.deleteSession()
        if let firstPath { try? FileManager.default.removeItem(atPath: firstPath) }
    }

    // A failed automatic generation is queued and retried from the file.
    do {
        resetSeams()
        var failing = true
        LiveSessionViewModel.completeReview = { _, _, _ in
            if failing { throw NSError(domain: "test", code: 1) }
            return "SUMMARY:\nNotes from the automatic retry."
        }
        let settings = liveSettings()
        settings.semanticCoachEnabled = false
        let vm = LiveSessionViewModel()
        // Held here: the session keeps its engine weakly.
        let engine = OllamaManager()
        vm.startLive(context: PreCallContext(), settings: settings, ollamaManager: engine)
        try? await Task.sleep(for: .milliseconds(150))
        AudioCaptureManager.last?.onUtterance?(Utterance(t: 1, speaker: "You", text: "Send the proposal tomorrow.", endT: 3))
        vm.stopLive()
        try? await Task.sleep(for: .milliseconds(200))
        let path = vm.savedPath ?? ""
        check(vm.reviewAIError?.contains("retry the AI notes automatically") == true
              && NotesBackfill.entries()[path] != nil,
              "a failed automatic generation is queued", "\(String(describing: vm.reviewAIError))")
        check(NotesBackfill.due().isEmpty, "the first retry waits; it does not run right behind the failure")
        failing = false
        // Stand in for the 45 s wait.
        UserDefaults.standard.set([path: ["attempts": 0.0]], forKey: NotesBackfill.defaultsKey)
        vm.runNotesBackfill()
        try? await Task.sleep(for: .milliseconds(200))
        let saved = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        check(saved.contains("Notes from the automatic retry.") && NotesBackfill.entries()[path] == nil,
              "the retry writes AI notes into the saved meeting", saved)
        check(vm.meetingReview?.recapMarkdown.contains("Notes from the automatic retry.") == true
              && vm.reviewAIError == nil,
              "the session showing that meeting takes the retried notes")
        vm.deleteSession()
    }

    // What the retry reads out of a saved meeting.
    do {
        let file = """
        # MeetMouse Session — 2026-11-02_10-00
        **Duration:** 1:02:30
        **Language:** en

        ## Transcript
        - [00:01] You: Hello there
        - [00:05] Riya: Hi, the launch is on Monday

        ## Nudges
        - [00:07] **talk_time** (low): not a transcript line

        ## Review

        - [00:05] Riya: quoted in the notes
        """
        let source = NotesBackfill.source(in: file)
        check(source?.transcript == "You: Hello there\nRiya: Hi, the launch is on Monday"
              && source?.durationMinutes == 62 && source?.languageCode == "en",
              "backfill reads transcript lines, duration and language", "\(String(describing: source))")
        check(NotesBackfill.source(in: "# Empty\n\n## Transcript\n") == nil,
              "backfill skips a meeting with no transcript")
        check(NotesBackfill.minutes("32:10") == 32 && NotesBackfill.minutes("0:20") == 1
              && NotesBackfill.minutes("45 min") == 45, "backfill duration parsing")
        let defaults = UserDefaults(suiteName: "mc-backfill-test")!
        defaults.removePersistentDomain(forName: "mc-backfill-test")
        NotesBackfill.enqueue("/tmp/a.md", defaults: defaults)
        NotesBackfill.enqueue("/tmp/a.md", defaults: defaults)
        check(NotesBackfill.due(defaults: defaults) == ["/tmp/a.md"], "a queued meeting is due at once")
        defaults.set(["/tmp/a.md": ["attempts": 1.0, "last": Date().timeIntervalSince1970]],
                     forKey: NotesBackfill.defaultsKey)
        check(NotesBackfill.due(defaults: defaults).isEmpty
              && NotesBackfill.due(now: Date().addingTimeInterval(50), defaults: defaults) == ["/tmp/a.md"],
              "a failed attempt waits before the next one")
        NotesBackfill.resolve("/tmp/a.md", defaults: defaults)
        check(NotesBackfill.entries(defaults: defaults).isEmpty, "resolved meetings leave the queue")
        defaults.removePersistentDomain(forName: "mc-backfill-test")
    }

    resetSeams()
}

await runTests()
exit(fail ? 1 : 0)
