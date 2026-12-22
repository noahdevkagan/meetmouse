import SwiftUI
import Combine
import Sparkle
import ServiceManagement

@main
struct MeetMouseApp: App {
    @State private var ollamaManager = OllamaManager()
    // Session + settings live at app scope so the menu bar scene and the
    // main window drive the same coaching session.
    private var liveSession: LiveSessionViewModel { appDelegate.liveSession }
    @State private var settings = SettingsViewModel()
    @State private var detection = MeetingDetectionService()

    // Sparkle auto-updater. startingUpdater: true schedules the background
    // check (respects SUEnableAutomaticChecks in Info.plist); the standard
    // controller shows the familiar "A new version is available" panel with
    // release notes, Download & Install — no custom UI needed.
    private let updaterController: SPUStandardUpdaterController
    // Menu-bar red dot while an update is pending. The badge model is the
    // updater's delegate, so it must exist before the controller does.
    @StateObject private var updateBadge: UpdateBadgeModel
    @NSApplicationDelegateAdaptor(MeetMouseDelegate.self) private var appDelegate
    // Settings tab; a team code being accepted points it at Team.
    @AppStorage(TeamSpace.settingsTabKey) private var settingsTab = "ai"

    init() {
        DispatchQueue.global(qos: .utility).async { ClaudeAccount.removeStaleInstallerFiles() }
        // Call audio kept for the final speaker pass is deleted when the pass
        // ends; this clears what a crash or force-quit left behind.
        DispatchQueue.global(qos: .utility).async { SpeakerAudioArchive.removeLeftovers() }
        // Quitting mid-meeting (or mid-check) must not leave call audio behind.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: nil) { _ in
            SpeakerAudioArchive.discardAll()
        }
        HangMonitor.shared.start()
        // First line of every run: which binary produced this log. Field
        // debugging 2026-08-10 had to fingerprint the version from log-line
        // *ordering* because nothing ever logged it.
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let commit = info?["MCBuildCommit"] as? String
        mclog("[App] MeetMouse v\(version) (build \(build))"
              + (commit.map { " @ \($0)" } ?? ""))

        // One-time copy of pre-0.21 transcripts from ~/Documents/MeetingCoach
        // into its transcripts/ subfolder (originals stay put).
        let migrated = TranscriptStore.migrateLegacyDefaultIfNeeded()
        if migrated > 0 {
            mclog("[App] Copied \(migrated) transcript(s) into \(AppSupport.sessionsDir.path)")
        }

        // Free tier: stamp the install date once; installs already in use
        // before the free tier (paid-only era) are unlocked for good.
        FreeTier.shared.bootstrap()
        let team = TeamSpace.shared
        let recovered = SessionCheckpoint.recover()
        for file in recovered { team.keepPrivate(sessionURL: file) }
        if !recovered.isEmpty {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = recovered.count == 1 ? "Recovered an interrupted meeting" : "Recovered \(recovered.count) interrupted meetings"
                alert.informativeText = "Look for “Recovered” in Meetings. The transcript ends at the last autosave. Recovered meetings stay private unless you share them."
                alert.runModal()
            }
        }

        let badge = UpdateBadgeModel()
        _updateBadge = StateObject(wrappedValue: badge)
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: badge, userDriverDelegate: nil)

        // Sparkle preserves an installed app's filesystem URL across updates.
        // Existing users therefore received MeetMouse inside a bundle still
        // named MeetingCoach.app. Rename only the signed release after it has
        // exited, then immediately relaunch from the canonical path.
        #if !DEBUG
        if let renamePlan = AppBundleNameMigration.plan() {
            mclog("[App] Scheduling bundle rename: \(renamePlan.source.lastPathComponent) -> \(renamePlan.destination.lastPathComponent)")
            DispatchQueue.main.async {
                do {
                    try AppBundleNameMigration.launchRenameHelper(for: renamePlan)
                    NSApplication.shared.terminate(nil)
                } catch {
                    mclog("[App] Bundle rename helper failed to launch: \(error.localizedDescription)")
                }
            }
        }
        #endif

        // An always-available meeting detector must survive "I quit it
        // once": register as a login item on first launch (release builds
        // only — a dev build at login would fight the installed copy).
        // The menu bar toggle can turn it off; that choice is respected.
        #if !DEBUG
        let key = "didSetupLoginItem"
        if UserDefaults.standard.object(forKey: key) == nil {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: key)
        }
        #endif
        #if DEBUG
        // Dock icon gets a "D" badge so a dev build is never mistaken for
        // the installed copy when both are running (the menu-bar mouse gets
        // an amber dev dot; the Dock and app switcher need the same tell).
        DispatchQueue.main.async { Self.applyDevDockBadge() }
        #endif
    }

    #if DEBUG
    private static func applyDevDockBadge() {
        guard let base = NSImage(named: "MeetMouseBrandIcon") ?? NSApp.applicationIconImage else {
            return
        }
        let badged = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            let d = rect.width * 0.44
            let inset = rect.width * 0.04
            let badgeRect = NSRect(x: rect.maxX - d - inset, y: inset,
                                   width: d, height: d)
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: badgeRect).fill()
            let label = NSAttributedString(
                string: "D",
                attributes: [
                    .font: NSFont.boldSystemFont(ofSize: d * 0.66),
                    .foregroundColor: NSColor.white,
                ])
            let size = label.size()
            label.draw(at: NSPoint(x: badgeRect.midX - size.width / 2,
                                   y: badgeRect.midY - size.height / 2))
            return true
        }
        NSApp.applicationIconImage = badged
    }
    #endif

    var body: some Scene {
        // Window, not WindowGroup: openWindow(id:) on a WindowGroup mints a
        // fresh window per call (the detection pill + menu bar both open it),
        // while Window raises the one existing instance.
        Window("MeetMouse", id: "main") {
            ContentView(ollamaManager: ollamaManager,
                        liveSession: liveSession,
                        settings: settings)
            // Ollama is no longer auto-started on launch.
            // It will be started lazily when post-call review is requested
            // or when running the legacy LLM-based simulation.
        }
        .defaultSize(width: 1120, height: 740)
        // Dorado redesign: the content view draws its own 46px title bar
        // (centered app name + gear); hiding the native bar keeps only the
        // traffic lights, which overlay the custom bar's left edge.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: updaterController.updater)
            }
        }

        // Menu bar: session status, the auto-detect prompt ("Meeting
        // detected — start MeetMouse?"), and quick start/stop. Detection only
        // ever prompts; capture starts exclusively from an explicit click.
        MenuBarExtra {
            MenuBarView(liveSession: liveSession, settings: settings,
                        ollamaManager: ollamaManager, detection: detection,
                        updater: updaterController.updater,
                        updateBadge: updateBadge)
        } label: {
            // The label view is the app's only always-alive SwiftUI view, so
            // it also owns the floating "Meeting Detected" prompt panel.
            MenuBarLabel(liveSession: liveSession, settings: settings,
                         ollamaManager: ollamaManager, detection: detection,
                         updater: updaterController.updater,
                         updateBadge: updateBadge)
        }

        // Feedback form, opened from the menu bar dropdown.
        Window("Send Feedback", id: "feedback") {
            FeedbackFormView()
        }
        .windowResizability(.contentSize)

        // Free tier: invite 2 friends / buy / enter a code (unlocked users
        // only see the share link). Opened from the menu bar and the sidebar
        // card; the same view runs as a sheet when the weekly limit is hit.
        Window("MeetMouse Unlimited", id: "give") {
            GiveMeetMouseView()
        }
        .windowResizability(.contentSize)

        // Preferences (⌘,): AI, General (transcript folder, detection
        // behavior), Team, and Stats (session trends + learned sensitivity).
        Settings {
            TabView(selection: $settingsTab) {
                AISettingsView(settings: settings, liveSession: liveSession)
                    .tabItem { Label("AI", systemImage: "sparkles") }
                    .tag("ai")
                GeneralSettingsView(detection: detection, settings: settings,
                                    updater: updaterController.updater)
                    .tabItem { Label("General", systemImage: "gear") }
                    .tag("general")
                TeamSettingsView()
                    .tabItem { Label("Team", systemImage: "person.2") }
                    .tag("team")
                ScrollView {
                    SessionTrendsView()
                        .padding()
                }
                .tabItem { Label("Stats", systemImage: "chart.bar.xaxis") }
                .tag("stats")
            }
            .frame(width: 460, height: 520)
        }
    }

}

// MARK: - Menu bar label + detection prompt

/// The menu bar icon. Lives for the whole app lifetime (unlike the menu
/// content, which only exists while open), so it also drives the floating
/// "Meeting Detected — Start MeetMouse" pill.
struct MenuBarLabel: View {
    @Bindable var liveSession: LiveSessionViewModel
    @Bindable var settings: SettingsViewModel
    @Bindable var ollamaManager: OllamaManager
    @Bindable var detection: MeetingDetectionService
    let updater: SPUUpdater
    @ObservedObject var updateBadge: UpdateBadgeModel
    @Environment(\.openWindow) private var openWindow
    @State private var promptPanel: MeetingPromptPanel?
    @AppStorage(OpenWindowShortcut.defaultsKey) private var openShortcutEnabled = true

    var body: some View {
        // A custom mouse silhouette is the brand at menu-bar scale. Drawing
        // it locally keeps the 20px mark crisp and lets live/detected/update
        // states stay legible without depending on an unrelated SF Symbol.
        Image(nsImage: Self.mouseIcon(
            live: liveSession.isLive,
            detected: detection.meetingDetected,
            updateAvailable: updateBadge.updateAvailable))
            .accessibilityLabel("MeetMouse")
            .onAppear {
                configureOpenShortcut()
                detection.bind(liveSession: liveSession)
                // Countdown expiry uses the same start path as the pill's
                // "Start MeetMouse" button.
                detection.onAutoStart = { startFromDetection() }
                // Real meeting names (window titles seen while live) title
                // the saved session; weak capture — detection outlives any
                // one session but not the app.
                liveSession.meetingTitleProvider = { [weak detection] in
                    detection?.detectedMeetingTitle
                }
                // Meetings left with the basic recap (AI failed, or the app
                // quit before their notes were written) get AI notes now.
                Task {
                    try? await Task.sleep(for: .seconds(20))
                    await NotesBackfill.run(settings: settings, ollamaManager: ollamaManager,
                                            meetingInProgress: { liveSession.isLive })
                }
                // Downloads start at launch, not first use — this label is
                // the app's only always-alive view, so login/menu-bar-only
                // launches fetch too. Sequential on purpose: Parakeet
                // (~600 MB, the core product) first, then the recommended
                // LLM — parallel multi-GB pulls would just halve each other.
                if PlatformSupport.neuralModelsSupported {
                    ParakeetDownloadState.shared.startIfNeeded(
                        for: settings.resolvedMeetingLanguage.preferredEngine) {
                        Task { await settings.autoDownloadRecommendedIfNeeded() }
                    }
                } else {
                    // Intel: no Parakeet download to sequence behind — go
                    // straight to the LLM.
                    Task { await settings.autoDownloadRecommendedIfNeeded() }
                }
                // ContentView also assigns this, but on a login/menu-bar-only
                // launch the main window never opens — without it the engine
                // handle is nil and launch flows silently no-op.
                settings.ollamaManager = ollamaManager
            }
            .onChange(of: openShortcutEnabled) { _, _ in
                configureOpenShortcut()
            }
            .onChange(of: liveSession.isLive) { wasLive, isLive in
                // Session-end update reminder: a login-item menu-bar app can
                // run for weeks without the quit that lets Sparkle install
                // its downloaded update (field report 2026-08-10: a week-old
                // CPU fix sitting undelivered). The end of a call is the one
                // natural pause — never during one — so a stale update
                // (3+ days, once a day max) re-surfaces the panel here. The
                // delay lets session teardown and the review UI settle first.
                if wasLive && !isLive && updateBadge.shouldNagNow() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        updater.checkForUpdates()
                    }
                }
            }
            .onChange(of: detection.meetingDetected) { _, detected in
                if detected {
                    showPrompt()
                    // The LLM loads the moment a meeting is detected — early
                    // enough that startLive finds it resident (loading at
                    // minute one of a call froze small-RAM Macs), late
                    // enough that an idle Mac isn't holding multi-GB of
                    // model memory all day (it was: 2h keep-alive from
                    // launch). No-op when no model is installed, one is
                    // downloading, or the pick doesn't fit.
                    // No speculative warm here (2026-08-11). Preloading on
                    // detection guesses at a model before capture is up, so
                    // it can hold gigabytes for a meeting that never starts,
                    // or load one the session then rejects on memory grounds
                    // and has to unload. The session preloads its own choice
                    // once Parakeet is resident and memory is real.
                } else {
                    hidePrompt()
                }
            }
    }

    private func startFromDetection() {
        guard !refusedByFreeTier() else { return }
        detection.sessionStarted()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        liveSession.startLive(context: liveSession.preCallContext,
                              settings: settings,
                              ollamaManager: ollamaManager)
    }

    /// Use the literal animal as the menu-bar brand, matching the app icon's
    /// character-first direction. Apple's mouse glyph is designed to survive
    /// menu-bar scale far better than a reduced fur render or an abstract
    /// outline. Status stays in tiny corner dots so the mouse itself never
    /// changes identity: green = live, gold = detected, red = update.
    private static func mouseIcon(live: Bool, detected: Bool,
                                  updateAvailable: Bool) -> NSImage {
        let size = NSSize(width: 24, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let font = NSFont(name: "Apple Color Emoji", size: 14)
                ?? NSFont.systemFont(ofSize: 14)
            let mouse = NSAttributedString(string: "🐁", attributes: [.font: font])
            // Placed against the ink, not size()'s line box: the emoji's line
            // height runs several points taller than the glyph, and centring
            // on it pushed the mouse's feet and tail off the bottom edge.
            mouse.draw(at: NSPoint(x: 0.5, y: 0))

            if updateAvailable {
                let d: CGFloat = 5.5
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - d,
                                            y: rect.maxY - d,
                                            width: d, height: d)).fill()
            } else if detected {
                NSColor.systemYellow.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 5.2,
                                            y: rect.maxY - 5.2,
                                            width: 5.2, height: 5.2)).fill()
            } else if live {
                NSColor(hex: 0x2BBD3E).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 5.2,
                                            y: rect.maxY - 5.2,
                                            width: 5.2, height: 5.2)).fill()
            }
            #if DEBUG
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 4.8, height: 4.8)).fill()
            #endif
            return true
        }
        image.isTemplate = false
        return image
    }

    private func configureOpenShortcut() {
        OpenWindowShortcut.shared.configure(enabled: openShortcutEnabled) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func showPrompt() {
        if promptPanel == nil { promptPanel = MeetingPromptPanel() }
        guard let panel = promptPanel else { return }
        // Rebuild content each detection — the source app can differ.
        let view = MeetingPromptView(detection: detection,
                                     source: detection.detectedSource,
                                     icon: detection.detectedIcon,
                                     settings: PlatformSupport.neuralModelsSupported ? settings : nil) {
            startFromDetection()
        } onStartWithGoal: {
            guard !refusedByFreeTier() else { return }
            detection.sessionStarted()
            liveSession.showPreCallForm = true
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        } onDismiss: {
            detection.dismissPrompt()
        }
        panel.contentView = NSHostingView(rootView: view)
        panel.orderFront(nil)
    }

    /// Weekly free meetings used up: show the unlock sheet once and quiet
    /// the detector for its cooldown. Without the dismiss, detection sees a
    /// live meeting with no session, re-arms, and auto-start would pop the
    /// window over the call every few seconds.
    private func refusedByFreeTier() -> Bool {
        guard !FreeTier.shared.allowMeetingStart() else { return false }
        detection.dismissPrompt()
        openWindow(id: "main")
        return true
    }

    private func hidePrompt() {
        promptPanel?.orderOut(nil)
    }
}

// MARK: - Menu bar content

struct MenuBarView: View {
    @AppStorage(OpenWindowShortcut.defaultsKey) private var openShortcutEnabled = true
    @Bindable var liveSession: LiveSessionViewModel
    @Bindable var settings: SettingsViewModel
    @Bindable var ollamaManager: OllamaManager
    @Bindable var detection: MeetingDetectionService
    let updater: SPUUpdater
    @ObservedObject var updateBadge: UpdateBadgeModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // The red dot's landing spot: same Sparkle panel the daily check
        // shows, but reachable the moment the user comes looking. Once the
        // update has sat unclaimed a few days the label says so — "available"
        // reads as optional, "waiting N days" reads as overdue.
        if updateBadge.updateAvailable {
            Button {
                updater.checkForUpdates()
            } label: {
                if let days = updateBadge.daysWaiting, days >= UpdateBadgeModel.staleAfterDays {
                    Text("Update waiting \(days) days — Install…")
                } else {
                    Text("Update Available — Install…")
                }
            }
            Divider()
        }

        if detection.meetingDetected && !liveSession.isLive {
            Button("Meeting detected — Start MeetMouse") {
                startCoaching()
            }
            Button("Not now") {
                detection.dismissPrompt()
            }
            Divider()
        }

        if liveSession.isLive {
            Button(liveSession.isDemo
                   ? "Stop demo"
                   : "Stop coaching (\(liveSession.elapsedFormatted))") {
                liveSession.stopLive()
            }
        } else if !detection.meetingDetected {
            Button("Start MeetMouse") {
                startCoaching()
            }
        }

        Divider()
        Toggle("Auto-detect meetings", isOn: $detection.isEnabled)
        Toggle("Auto-start MeetMouse", isOn: $detection.autoStartEnabled)
            .disabled(!detection.isEnabled)
        Button(openShortcutEnabled
               && OpenWindowShortcut.shared.registrationError == nil
               ? "Open MeetMouse    ⌃⌘M" : "Open MeetMouse") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button(FreeTier.shared.isUnlocked
               ? "Share MeetMouse with Friends…"
               : "Get MeetMouse Unlimited for Free…") {
            openWindow(id: "give")
            NSApp.activate(ignoringOtherApps: true)
        }
        if !FreeTier.shared.isUnlocked {
            Button("Enter Unlock Code…") {
                openWindow(id: "give")
                FreeTier.shared.requestCodeFocus()
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        Button("Send Feedback…") {
            openWindow(id: "feedback")
            NSApp.activate(ignoringOtherApps: true)
        }
        CheckForUpdatesView(updater: updater)
        Divider()
        // Stops everything: live session teardown and the embedded AI
        // engine both hook app termination.
        Button("Quit MeetMouse") {
            NSApp.terminate(nil)
        }
    }

    /// Start with the last-used (or default) pre-call context — the setup
    /// ritual is optional from here. The main window is (re)opened first:
    /// ContentView owns the floating overlay, so a session started with no
    /// window would otherwise coach invisibly.
    private func startCoaching() {
        // Manual start: show the unlock sheet and quiet any pending prompt.
        guard FreeTier.shared.allowMeetingStart() else {
            detection.dismissPrompt()
            openWindow(id: "main")
            return
        }
        detection.sessionStarted()
        openWindow(id: "main")
        liveSession.startLive(context: liveSession.preCallContext,
                              settings: settings,
                              ollamaManager: ollamaManager)
    }
}

// MARK: - Update badge

/// Sparkle updater delegate that drives the menu-bar red dot. The scheduled
/// (daily) check sets it; a later check that finds nothing — including after
/// the user hits "Skip This Version" — clears it. An installed update clears
/// it by relaunching the app. The Sparkle panel still appears as before; the
/// dot just persists after the panel is dismissed.
///
/// It also remembers *when* each update version was first seen (persisted, so
/// relaunches don't reset the clock). A login-item menu-bar app can run for
/// weeks without the quit that lets Sparkle auto-install, so once an update
/// has been waiting `staleAfterDays` the app escalates: the menu item says
/// how long, and the end of a session re-surfaces the update panel (at most
/// once a day, never mid-meeting) — see MenuBarLabel.
final class UpdateBadgeModel: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published var updateAvailable = false

    static let staleAfterDays = 3
    private static let firstSeenVersionKey = "updateFirstSeenVersion"
    private static let firstSeenDateKey = "updateFirstSeenDate"
    private static let lastNagDateKey = "updateLastNagDate"

    /// Days the currently-offered update has been waiting, or nil when none.
    var daysWaiting: Int? {
        guard updateAvailable,
              let seen = UserDefaults.standard.object(forKey: Self.firstSeenDateKey) as? Date
        else { return nil }
        return Calendar.current.dateComponents([.day], from: seen, to: Date()).day
    }

    var isStale: Bool { (daysWaiting ?? 0) >= Self.staleAfterDays }

    /// True at most once per day while an update is stale — the session-end
    /// reminder consumes this so ending three calls in an afternoon doesn't
    /// nag three times.
    func shouldNagNow() -> Bool {
        guard isStale else { return false }
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: Self.lastNagDateKey) as? Date,
           Calendar.current.isDateInToday(last) { return false }
        defaults.set(Date(), forKey: Self.lastNagDateKey)
        return true
    }

    #if DEBUG
    // GUI verification hook — the dot can't be triggered on demand otherwise:
    // Bundle ID intentionally remains the compatibility identifier:
    // defaults write com.coach.MeetingCoach ForceUpdateBadge -bool true
    override init() {
        super.init()
        updateAvailable = UserDefaults.standard.bool(forKey: "ForceUpdateBadge")
    }
    #endif

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let defaults = UserDefaults.standard
        // Keyed by version so a newer release restarts the staleness clock
        // instead of inheriting the previous update's age.
        if defaults.string(forKey: Self.firstSeenVersionKey) != item.versionString {
            defaults.set(item.versionString, forKey: Self.firstSeenVersionKey)
            defaults.set(Date(), forKey: Self.firstSeenDateKey)
        }
        DispatchQueue.main.async { self.updateAvailable = true }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        UserDefaults.standard.removeObject(forKey: Self.firstSeenVersionKey)
        UserDefaults.standard.removeObject(forKey: Self.firstSeenDateKey)
        DispatchQueue.main.async { self.updateAvailable = false }
    }
}

// MARK: - Sparkle menu item

/// "Check for Updates…" menu command, enabled/disabled in sync with the
/// updater (e.g. disabled while an update session is already in progress).
@MainActor
final class CheckForUpdatesViewModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }
}

struct CheckForUpdatesView: View {
    @ObservedObject private var viewModel: CheckForUpdatesViewModel
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        self.viewModel = CheckForUpdatesViewModel(updater: updater)
    }

    var body: some View {
        Button("Check for Updates…", action: updater.checkForUpdates)
            .disabled(!viewModel.canCheckForUpdates)
    }
}

// MARK: - Session lifecycle and unlock links

@MainActor
final class MeetMouseDelegate: NSObject, NSApplicationDelegate {
    let liveSession = LiveSessionViewModel()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard liveSession.isLive, !liveSession.isDemo else {
            // Quit right after Stop: the last words may still be on their way.
            return liveSession.finalWordsPending ? quitAfterFinalWords(sender) : .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = "Stop and save this meeting before quitting?"
        alert.informativeText = "MeetMouse is still listening. Quitting now saves the transcript and ends coaching. You can generate AI notes later from Meetings."
        alert.addButton(withTitle: "Keep listening")
        alert.addButton(withTitle: "Stop, save and quit")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        if liveSession.isLive { liveSession.stopLive() }
        if !liveSession.utterances.isEmpty && liveSession.savedPath == nil {
            let warning = NSAlert()
            warning.messageText = "The meeting couldn’t be saved to your meetings folder."
            warning.informativeText = liveSession.error ?? "Copy the transcript before quitting."
            warning.runModal()
            return .terminateCancel
        }
        return quitAfterFinalWords(sender)
    }

    /// Saved already; a moment more puts the last words in the file.
    private func quitAfterFinalWords(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            await liveSession.waitForFinalWords()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls where url.scheme == "meetmouse" {
                // meetmouse://team?id=…&key=… from a team page's "Open in MeetMouse".
                if url.host == "team" {
                    NSApp.activate(ignoringOtherApps: true)
                    TeamSpace.shared.handleInvite(url)
                    continue
                }
                let hadTeamLicense = FreeTier.shared.hasTeamLicense
                let ok = FreeTier.shared.handle(url: url)
                let teamLicense = ok && !hadTeamLicense && FreeTier.shared.hasTeamLicense
                NSApp.activate(ignoringOtherApps: true)
                if teamLicense {
                    TeamSpace.licenseTurnedOnAlert()
                    continue
                }
                let alert = NSAlert()
                alert.messageText = ok ? "MeetMouse Unlimited is unlocked" : "That unlock link didn't work"
                alert.informativeText = ok
                    ? "Record as many meetings as you like. Thanks for supporting MeetMouse."
                    : "Open MeetMouse Unlimited from the menu bar and paste your code instead."
                alert.runModal()
            }
        }
    }
}
