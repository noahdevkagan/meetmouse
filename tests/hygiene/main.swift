import Foundation

// TranscriptCleanup checks: the wake-word filter and the vocabulary
// normalizer are deterministic text transforms — table-test them straight.
// Cases come from the 2026-07-29 field report (two real test calls
// compared against another tool's export of the same meetings).

var fail = false
func check(_ ok: Bool, _ label: String, _ detail: String = "") {
    print("hygiene \(label): \(ok ? "PASS" : "FAIL\(detail.isEmpty ? "" : " — \(detail)")")")
    if !ok { fail = true }
}

// MARK: - Microphone input format

check(MicrophoneFormatPolicy.isUsable(sampleRate: 48_000, channelCount: 1),
      "accepts ordinary microphone format")
check(MicrophoneFormatPolicy.isUsable(sampleRate: 48_000, channelCount: 7),
      "accepts multichannel microphone format")
check(!MicrophoneFormatPolicy.isUsable(sampleRate: 48_000, channelCount: 0),
      "rejects zero-channel format before AVAudioEngine tap")
check(!MicrophoneFormatPolicy.isUsable(sampleRate: 0, channelCount: 1),
      "rejects zero sample rate before AVAudioEngine tap")
check(!MicrophoneFormatPolicy.isUsable(sampleRate: .infinity, channelCount: 1),
      "rejects non-finite sample rate before AVAudioEngine tap")

// MARK: - Rebranded app bundle name migration

let migrationRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("meetmouse-name-migration-\(ProcessInfo.processInfo.processIdentifier)")
let legacyApp = migrationRoot.appendingPathComponent("MeetingCoach.app", isDirectory: true)
let currentApp = migrationRoot.appendingPathComponent("MeetMouse.app", isDirectory: true)
try? FileManager.default.createDirectory(at: legacyApp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: migrationRoot) }

let renamePlan = AppBundleNameMigration.plan(
    bundleURL: legacyApp,
    bundleIdentifier: "com.coach.MeetingCoach",
    displayName: "MeetMouse")
check(renamePlan?.source == legacyApp && renamePlan?.destination == currentApp,
      "legacy MeetingCoach.app schedules a MeetMouse.app rename")
check(AppBundleNameMigration.plan(
    bundleURL: currentApp,
    bundleIdentifier: "com.coach.MeetingCoach",
    displayName: "MeetMouse") == nil,
      "canonical MeetMouse.app never relaunches")
check(AppBundleNameMigration.plan(
    bundleURL: legacyApp,
    bundleIdentifier: "com.example.OtherApp",
    displayName: "MeetMouse") == nil,
      "unrelated bundle is never renamed")
try? FileManager.default.createDirectory(at: currentApp, withIntermediateDirectories: true)
check(AppBundleNameMigration.plan(
    bundleURL: legacyApp,
    bundleIdentifier: "com.coach.MeetingCoach",
    displayName: "MeetMouse") == nil,
      "existing MeetMouse.app is never overwritten")

// Exercise the post-exit helper against scratch paths (including spaces).
let helperRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("meetmouse rename helper \(ProcessInfo.processInfo.processIdentifier)")
let helperSource = helperRoot.appendingPathComponent("MeetingCoach.app", isDirectory: true)
let helperDestination = helperRoot.appendingPathComponent("MeetMouse.app", isDirectory: true)
try? FileManager.default.createDirectory(at: helperSource, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: helperRoot) }
do {
    let helper = try AppBundleNameMigration.launchRenameHelper(
        for: .init(source: helperSource, destination: helperDestination),
        parentPID: Int32.max,
        relaunchExecutableURL: URL(fileURLWithPath: "/usr/bin/true"))
    helper.waitUntilExit()
    check(helper.terminationStatus == 0
          && !FileManager.default.fileExists(atPath: helperSource.path)
          && FileManager.default.fileExists(atPath: helperDestination.path),
          "post-exit helper renames paths with spaces")
} catch {
    check(false, "post-exit helper launches", error.localizedDescription)
}

// MARK: - Wake-word filter

// Pure activations — dropped.
for junk in ["Siri", "Siri.", "Hey Siri", "Hey Siri.", "hey siri",
             "Okay Google", "OK Google.", "Alexa", "Hey Siri, Siri"] {
    check(WakeWordFilter.isWakeNoise(junk), "drops \"\(junk)\"")
}

// Real speech that merely mentions an assistant — always kept.
for real in ["Siri, set a timer for ten minutes", "We integrated Siri support",
             "Google it after the call", "Google", "Hey", "Okay.",
             "Hey, so about the pricing", "Alexa integration is on the roadmap"] {
    check(!WakeWordFilter.isWakeNoise(real), "keeps \"\(real)\"")
}

// MARK: - Vocabulary normalizer (built-in defaults)

let vocab = VocabularyNormalizer()

// The field report's exact garbles.
check(vocab.normalize("There's no Tidy Khắc Việt branding on it")
      == "There's no TidyCal branding on it",
      "Vietnamese-script garble repaired to TidyCal")
check(vocab.normalize("no tidy cow branding") == "no TidyCal branding",
      "\"tidy cow\" → TidyCal")
check(vocab.normalize("Is that from their App Sumo account?")
      == "Is that from their AppSumo account?",
      "\"App Sumo\" → AppSumo")
check(vocab.normalize("the Epsom deal and the apsu listing")
      == "the AppSumo deal and the AppSumo listing",
      "\"Epsom\"/\"apsu\" → AppSumo")
check(vocab.normalize("we'll push it through send fox tomorrow")
      == "we'll push it through SendFox tomorrow",
      "\"send fox\" → SendFox")
check(vocab.normalize("about eight grand in MRI pay") == "about eight grand in MRR",
      "\"MRI pay\" → MRR")
check(vocab.normalize("mostly u g c content") == "mostly UGC content",
      "\"u g c\" → UGC")

// Casing self-heals; correct text is untouched.
check(vocab.normalize("appsumo and tidycal") == "AppSumo and TidyCal",
      "canonical casing enforced")
check(vocab.normalize("AppSumo bought TidyCal.") == "AppSumo bought TidyCal.",
      "already-correct text unchanged")

// Word boundaries: no substring bleeding.
check(vocab.normalize("the apps you mentioned") == "the apps you mentioned",
      "\"apps\" not mangled by AppSumo aliases")
check(vocab.normalize("a tidy calendar") == "a tidy calendar",
      "\"tidy calendar\" untouched (boundary after cal)")

// Correct proper nouns with Western diacritics survive — they were RIGHT.
check(vocab.normalize("Mbappé, Dembélé, and Tuchel") == "Mbappé, Dembélé, and Tuchel",
      "Western-diacritic names untouched")
check(vocab.normalize("a café tête-à-tête") == "a café tête-à-tête",
      "French diacritics untouched")

// Vietnamese-script artifacts fold to ASCII even outside known terms.
check(VocabularyNormalizer.foldVietnameseArtifacts("Khắc Việt đúng")
      == "Khac Viet dung",
      "Vietnamese marks fold to ASCII")

// Multilingual v3 output is real language, not an English-model artifact.
let multilingualVocab = VocabularyNormalizer(foldVietnameseArtifacts: false)
check(multilingualVocab.normalize("Română: bună dimineața")
      == "Română: bună dimineața",
      "v3 policy preserves Romanian ă")
check(multilingualVocab.normalize("Hrvatski đak") == "Hrvatski đak",
      "v3 policy preserves Croatian đ")
check(vocab.normalize("Khắc Việt đúng") == "Khac Viet dung",
      "default v2 folding behavior unchanged")

// "UTC" must never be rewritten by default — it's a real timezone.
check(vocab.normalize("let's sync at 3pm UTC") == "let's sync at 3pm UTC",
      "UTC untouched by default")

// MARK: - Custom vocabulary parsing

let custom = VocabularyNormalizer(customText: """
    # comment line
    Rockford = rock furred, rockferd
    UGC = utc
    Rollworks
    """)
check(custom.normalize("the rock furred pilot") == "the Rockford pilot",
      "custom alias applied")
check(custom.normalize("3pm utc works") == "3pm UGC works",
      "user-added utc alias merges into the UGC defaults")
check(custom.normalize("ROLLWORKS demo") == "Rollworks demo",
      "bare custom term normalizes casing")
check(custom.normalize("mostly u g c content") == "mostly UGC content",
      "defaults survive a custom list")

// MARK: - Hang detection

var hang = HangDetector(threshold: 4)
check(hang.check(now: 10, pingedAt: 9) == .none, "a late answer is not a hang yet")
check(hang.check(now: 13, pingedAt: 9) == .hung, "no answer for the threshold is a hang")
check(hang.check(now: 20, pingedAt: 9) == .none, "one stall is reported once")
check(hang.check(now: 21, pingedAt: nil) == .recovered(after: 12), "recovery reports the stall's length")
check(hang.check(now: 22, pingedAt: nil) == .none, "and only once")
check(hang.check(now: 40, pingedAt: 35) == .hung, "a second stall is reported again")

// The real thing: block this process's main thread and see a report appear.
do {
    let before = Set(HangMonitor.reports())
    HangMonitor.shared.start()
    RunLoop.main.run(until: Date().addingTimeInterval(6))
    // An alert opened from a main-queue block: that queue is held, but the
    // run loop still answers, so it is not a freeze.
    DispatchQueue.main.async { RunLoop.main.run(until: Date().addingTimeInterval(8)) }
    RunLoop.main.run(until: Date().addingTimeInterval(10))
    check(Set(HangMonitor.reports()) == before, "an open alert is not a freeze")
    Thread.sleep(forTimeInterval: 12)
    RunLoop.main.run(until: Date().addingTimeInterval(4))
    let new = HangMonitor.reports().filter { !before.contains($0) }
    let body = new.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    check(new.count == 1 && body.contains("Call graph"), "a blocked main thread leaves one stack report",
          "\(new.count) report(s), \(body.count) characters")
    for file in new { try? FileManager.default.removeItem(at: file) }
}

exit(fail ? 1 : 0)
