import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var ollamaManager: OllamaManager
    // Owned by the App so the menu bar scene drives the same session.
    @Bindable var liveSession: LiveSessionViewModel
    @Bindable var settings: SettingsViewModel
    @State private var overlayPanel: CoachingOverlayPanel?
    /// The user closed the overlay this session — nudges stop re-asserting
    /// it until the next session starts.
    @State private var overlayDismissed = false
    @AppStorage("hasSeenDemo") private var hasSeenDemo = false
    @AppStorage("hasSeenMeetMouseRebrand") private var hasSeenMeetMouseRebrand = false
    @State private var showWelcome = false
    @State private var showRebrandAnnouncement = false
    @Bindable private var freeTier = FreeTier.shared
    @State private var searchQuery = ""
    /// Session open in the main pane; nil = whatever else is active.
    @State private var selectedSessionURL: URL?
    @State private var showingProgress = false
    /// The user navigated off an unsaved session's live pane (only an ended
    /// demo lingers there — a real meeting saves and opens its own detail).
    /// Cleared when the next session starts.
    @State private var leftLiveView = false
    @State private var sidebarVisible = true

    private var activeSearch: String {
        let q = searchQuery.trimmingCharacters(in: .whitespaces)
        return q.count >= 2 ? q : ""
    }

    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            // Custom 46px title bar (window uses .hiddenTitleBar; the
            // native traffic lights overlay the left edge).
            HStack {
                Spacer()
                HStack(spacing: 6) {
                    Image("MeetMouseBrandIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                    Text("MeetMouse")
                        .font(Dorado.barlowBold(14))
                        .foregroundStyle(Dorado.grey500)
                }
                Spacer()
            }
            .overlay(alignment: .leading) {
                Button { sidebarVisible.toggle() } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 15)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.leading, 82)
                .help(sidebarVisible ? "Hide sidebar" : "Show sidebar")
                .accessibilityLabel(sidebarVisible ? "Hide sidebar" : "Show sidebar")
                .keyboardShortcut("s", modifiers: [.command, .control])
            }
            .overlay(alignment: .trailing) {
                Button { openSettings() } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Dorado.grey500)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // No focus ring: as the window's first focusable control it
                // drew a blue box on launch.
                .focusEffectDisabled()
                .padding(.trailing, 16)
                .help("Settings")
            }
            .frame(height: 46)
            .background(Dorado.surface)

            // The transcript/chat owns the window; navigation can tuck away.
            HSplitView {
                if sidebarVisible {
                VStack(spacing: 0) {
                    SidebarView(settings: settings,
                                liveSession: liveSession, ollamaManager: ollamaManager,
                                searchQuery: $searchQuery,
                                selectedSession: $selectedSessionURL,
                                onToggleOverlay: toggleOverlay,
                                onMeetings: { selectedSessionURL = nil; searchQuery = ""; showingProgress = false; leftLiveView = true },
                                onProgress: { selectedSessionURL = nil; searchQuery = ""; showingProgress = true; leftLiveView = true })
                }
                .frame(minWidth: 240, idealWidth: 260, maxWidth: 290)
                .background(Dorado.surfaceSubtle)
                }

                // Main content — an opened session wins (closing returns
                // you), then search (clearing the box returns you), then
                // live session or progress
                if let sessionURL = selectedSessionURL {
                    SessionDetailView(url: sessionURL, highlightQuery: activeSearch,
                                      settings: settings, ollamaManager: ollamaManager,
                                      reviewRevision: sessionURL.path == liveSession.savedPath ? liveSession.meetingReview : nil,
                                      reviewInProgress: sessionURL.path == liveSession.savedPath && liveSession.isGeneratingSummary,
                                      automaticReviewError: sessionURL.path == liveSession.savedPath ? liveSession.reviewAIError : nil) {
                        selectedSessionURL = nil
                    }
                    .onReceive(NotificationCenter.default.publisher(for: TranscriptStore.didDeleteMeeting)) { notification in
                        guard let deleted = notification.object as? URL else { return }
                        if liveSession.savedPath == deleted.path {
                            liveSession.savedPath = nil
                            liveSession.dismissPostSession()
                        }
                        leftLiveView = true
                        searchQuery = ""
                    }
                    .id(sessionURL)
                    .frame(minWidth: 400)
                } else if !activeSearch.isEmpty {
                    SearchResultsView(query: activeSearch,
                                      settings: settings,
                                      ollamaManager: ollamaManager) { url in
                        selectedSessionURL = url
                    }
                    .frame(minWidth: 400)
                // An ended demo never saves, so its transcript would pin this
                // branch forever — the sidebar's Meetings / Coaching progress
                // buttons have nothing else to clear. The result stays up
                // until the user navigates away on purpose.
                } else if liveSession.isLive
                            || (liveSession.hasSession && liveSession.savedPath == nil
                                && !leftLiveView) {
                    LiveTimelineView(liveSession: liveSession, settings: settings)
                        .frame(minWidth: 400)
                } else if showingProgress {
                    ProgressDashboardView(liveSession: liveSession, settings: settings)
                        .frame(minWidth: 400)
                } else {
                    MeetingsHomeView(liveSession: liveSession,
                                     settings: settings,
                                     refreshKey: liveSession.savedPath,
                                     onOpen: { selectedSessionURL = $0 },
                                     onSearch: { searchQuery = $0 })
                        .frame(minWidth: 400)
                }
            }
        }
        // The hidden title bar still reserves top safe-area; without this
        // the traffic lights sat in an empty strip ABOVE the custom 46px
        // bar (double-height header, Noah 2026-08-04). Ignoring it lets
        // the bar own the top edge with the lights overlaying its left.
        .ignoresSafeArea(.container, edges: .top)
        .task {
            // No longer wait for Ollama before allowing app use.
            // Refresh models in background for when post-call review is needed.
            settings.ollamaManager = ollamaManager
            // Fetch the transcription model off the critical path so the
            // first real session starts on Parakeet instead of the fallback.
            // (Also kicked off from the menu bar label for windowless
            // launches — startIfNeeded coalesces the two.)
            ParakeetDownloadState.shared.startIfNeeded(
                for: settings.resolvedMeetingLanguage.preferredEngine)
            // Welcome (or rebrand) sheet first; the one-time "Bought MeetMouse
            // on AppSumo?" prompt follows when it's dismissed (see onDismiss
            // below), or here on a launch with nothing else to show. Both are
            // gated on persisted flags, so a closed window can't skip either:
            // the prompt is only marked shown once it actually appears.
            if !hasSeenDemo {
                // A fresh install has only ever known MeetMouse; don't explain
                // a rename from a product this person never used.
                hasSeenMeetMouseRebrand = true
                showWelcome = true
            } else if !hasSeenMeetMouseRebrand {
                showRebrandAnnouncement = true
            } else {
                freeTier.checkAppSumoPrompt(isLive: liveSession.isLive)
            }
            await settings.refreshModels()
        }
        // Watching the demo counts as live, so the AppSumo prompt then
        // waits for the next launch instead of covering the demo.
        .sheet(isPresented: $showWelcome, onDismiss: {
            freeTier.checkAppSumoPrompt(isLive: liveSession.isLive)
        }) {
            WelcomeSheet {
                hasSeenDemo = true
                showWelcome = false
                liveSession.startDemo()
            } onSkip: {
                hasSeenDemo = true
                showWelcome = false
            }
        }
        .sheet(isPresented: $showRebrandAnnouncement, onDismiss: {
            freeTier.checkAppSumoPrompt(isLive: liveSession.isLive)
        }) {
            RebrandAnnouncementSheet {
                hasSeenMeetMouseRebrand = true
                showRebrandAnnouncement = false
            }
        }
        .onChange(of: liveSession.isLive) { _, isLive in
            // A new session gets a fresh overlay — a close only ever means
            // "not this meeting".
            if isLive {
                selectedSessionURL = nil; searchQuery = ""; showingProgress = false
                leftLiveView = false
                overlayDismissed = false; showOverlay()
            } else { hideOverlay() }
        }
        .onChange(of: settings.talkBubblePlacement) { _, placement in
            overlayPanel?.setPlacement(placement)
        }
        .onChange(of: settings.showCoachOverlay) { _, on in
            if !on { hideOverlay() } else if liveSession.isLive { showOverlay() }
        }
        // Route an already-ended meeting when its window first opens.
        // Start clears the flag so every Stop is a false→true change; the
        // live guard still covers a window opened mid-call.
        .onChange(of: liveSession.showPostSession, initial: true) { _, shown in
            guard !liveSession.isLive else { return }
            if shown, let path = liveSession.savedPath {
                selectedSessionURL = URL(fileURLWithPath: path)
            }
        }
        // A start was refused by the free tier's weekly limit.
        .sheet(isPresented: $freeTier.showLimitReached) {
            GiveMeetMouseView(limitReached: true)
        }
        .sheet(isPresented: $freeTier.showTrialEnded) {
            GiveMeetMouseView(trialEnded: true)
        }
        // A limit hit while the prompt was up is raised once it has closed.
        .sheet(isPresented: $freeTier.showAppSumoPrompt, onDismiss: {
            freeTier.appSumoPromptDismissed()
        }) {
            AppSumoCodePrompt()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            freeTier.checkTrialEnded(isLive: liveSession.isLive)
        }
        // Typing a new search closes an open session so results show.
        .onChange(of: liveSession.savedPath) { old, new in
            if new == nil, let old, selectedSessionURL?.path == old { selectedSessionURL = nil }
        }
        .onChange(of: searchQuery) { _, _ in
            selectedSessionURL = nil
        }
        .onChange(of: liveSession.activeNudge?.id) { _, id in
            // Re-assert the overlay whenever a nudge fires — but never
            // against an explicit close: Noah closed it repeatedly and it
            // kept coming back. Close now holds for the rest of the
            // session; nudges still land in the coach rail.
            if id != nil, liveSession.isLive, !overlayDismissed { showOverlay() }
        }
        .onChange(of: liveSession.speakerNameSuggestions.first?.key) { _, key in
            // Same rule as nudges: the card lives on the bubble.
            if key != nil, liveSession.isLive, !overlayDismissed { showOverlay() }
        }
        .onAppear {
            // The window can open into an already-live session (started from
            // the menu bar with no window) — onChange never fires for that.
            if liveSession.isLive { showOverlay() }
            freeTier.checkTrialEnded(isLive: liveSession.isLive)
        }
    }

    private func toggleOverlay() {
        if overlayPanel?.isVisible == true {
            overlayDismissed = true
            hideOverlay()
        } else {
            overlayDismissed = false
            showOverlay()
        }
    }

    private func showOverlay() {
        guard settings.showCoachOverlay else { return }
        if overlayPanel == nil {
            overlayPanel = CoachingOverlayPanel()
        }
        guard let panel = overlayPanel else { return }
        panel.setPlacement(settings.talkBubblePlacement)
        // Install content BEFORE ordering front (NSPanel ships a placeholder
        // contentView, so assign unconditionally). The view observes the
        // session (@Observable), so one hosting view tracks nudges and the
        // talk meter for the whole session without being rebuilt.
        if !(panel.contentView is NSHostingView<CoachingOverlayView>) {
            let view = CoachingOverlayView(liveSession: liveSession, settings: settings, onClose: { [weak panel] in
                // Close = gone for the rest of this session (the per-nudge
                // re-show checks the flag); a new session resets it.
                overlayDismissed = true
                panel?.orderOut(nil)
            }, onSizeChange: { [weak panel] size in
                panel?.fitContent(size)
            }, onOpenApp: openMainWindow)
            panel.contentView = NSHostingView(rootView: view)
            panel.onDoubleClick = openMainWindow
            panel.isShowingSuggestion = { !liveSession.speakerNameSuggestions.isEmpty }
        }
        // Follow the user's attention: position on the screen holding the
        // frontmost app's window (the call) — unless the user has dragged
        // the panel somewhere, which wins permanently.
        panel.orderFront(nil)
        panel.repositionToActiveScreen()
    }

    // The main window may have been closed during the call.
    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func hideOverlay() {
        overlayPanel?.orderOut(nil)
    }
}

// MARK: - Live Timeline View

struct LiveTimelineView: View {
    @Bindable var liveSession: LiveSessionViewModel
    // For the basic-mode banner's fallback-model download.
    @Bindable var settings: SettingsViewModel

    @State private var showCoach = true
    @State private var followLive = true

    var body: some View {
        VStack(spacing: 0) {
            meetingHeader
            HSplitView {
                transcriptPanel
                    .frame(minWidth: 360)
                if showCoach {
                    VStack(spacing: 0) {
                        AmbientStatsStrip(liveSession: liveSession).padding(12)
                        nudgesPanel
                    }
                    .frame(minWidth: 300, idealWidth: 320, maxWidth: 440)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Dorado.surface)
        .onChange(of: liveSession.isLive) { _, isLive in
            // Each meeting starts with the coach available for routine glances.
            if isLive { showCoach = true }
        }
    }

    private var meetingHeader: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(liveSession.isDemo ? "Demo meeting" : (liveSession.isLive ? "This meeting" : "Meeting transcript"))
                    .font(.system(size: 24, weight: .semibold))
                HStack(spacing: 7) {
                    Circle().fill(liveSession.isLive ? Dorado.dollar : Dorado.grey500)
                        .frame(width: 6, height: 6)
                    Text(liveSession.isLive ? "Listening" : "Ended")
                    Text("·")
                    ElapsedClock(liveSession: liveSession)
                    Text(liveSession.isDemo ? "· Sample transcript" : "· On this Mac")
                    if liveSession.isLive, !liveSession.isDemo,
                       PlatformSupport.neuralModelsSupported,
                       let language = liveSession.sessionLanguage {
                        Text("·")
                        MeetingLanguageChip(title: liveLanguageTitle(language),
                                            current: language.language,
                                            highlighted: language.isAuto) {
                            liveSession.switchLanguage(to: $0, settings: settings)
                        }
                        .disabled(liveSession.isSwitchingLanguage)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let change = liveSession.languageSwitch {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(languageSwitchMessage(change))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption)
                    .foregroundStyle(Dorado.grey800)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Dorado.doradoTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.top, 6)
                }
            }
            Spacer(minLength: 8)
            Toggle(isOn: $followLive) {
                Image(systemName: "arrow.down.to.line")
            }
            .toggleStyle(.button)
            .help(followLive ? "Auto-scroll on — turn off to read earlier turns" : "Resume auto-scroll")
            .accessibilityLabel("Auto-scroll transcript")
            Button { showCoach.toggle() } label: {
                Image(systemName: "sparkles")
            }
            .buttonStyle(.bordered)
            .help(showCoach ? "Hide coaching and talk time" : "Show coaching and talk time")
            .accessibilityLabel(showCoach ? "Hide coaching" : "Show coaching")
        }
        .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 16)
    }

    /// "English", or in Auto what's actually being heard.
    private func liveLanguageTitle(_ language: ResolvedMeetingLanguage) -> String {
        guard language.isAuto else { return language.englishName }
        let heard = liveSession.languageTally.spoken.prefix(3).map(\.englishName)
        return heard.isEmpty ? "Auto-detect" : "Auto · hearing \(heard.joined(separator: ", "))"
    }

    private func languageSwitchMessage(_ change: LiveSessionViewModel.LanguageSwitchState) -> String {
        switch change {
        case .downloading(let name):
            "Downloading \(name) transcription (~600 MB, once). The transcript continues in the current language until it's ready."
        case .loading(let name):
            "Switching to \(name). The transcript picks up again in a few seconds; nothing said meanwhile is lost."
        }
    }

    private var nudgesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("COACH")
                    .font(.caption.weight(.semibold))
                    .kerning(1.0)
                    .foregroundStyle(.tertiary)
                Spacer()
                if !liveSession.nudges.isEmpty {
                    Text("\(liveSession.nudges.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 2)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        // A review built from a fallback-engine transcript
                        // inherits its gaps — say so before anyone reads
                        // "disjointed conversation" as a verdict on their
                        // meeting instead of on the transcription.
                        if !liveSession.isLive && liveSession.usedFallbackEngine {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "arrow.down.circle")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(PlatformSupport.neuralModelsSupported
                                         ? "This session used the basic transcription engine — the transcript (and this review) missed words. The high-accuracy engine will be ready for your next session."
                                         : "This session used Apple's built-in transcription — the transcript (and this review) missed words. The high-accuracy engine needs Apple Silicon, so Intel Macs always run this way.")
                                        .font(.caption2).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if PlatformSupport.neuralModelsSupported {
                                        ParakeetProgressLine(engine: .parakeetV2)
                                    }
                                }
                            }
                            .padding(8)
                            .background(Color.blue.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        if let error = liveSession.reviewAIError {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(.orange)
                                if !settings.aiReady || ClaudeAccount.isSetupProblem(error) {
                                    SetUpAINotesButton(settings: settings)
                                }
                            }
                        }
                        // Review card
                        if let draft = liveSession.meetingReview, liveSession.isGeneratingSummary {
                            Label("Draft · Checking speakers", systemImage: "person.wave.2")
                                .font(.callout).foregroundStyle(.secondary)
                            MeetingReviewView(review: draft)
                        } else if let review = liveSession.meetingReview {
                            MeetingReviewView(review: review, recapText: recapText(review)) { id in
                                liveSession.toggleActionItem(id)
                            }
                            .id("summary")
                            Divider().padding(.vertical, 4)
                        } else if liveSession.isGeneratingSummary {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Generating review...").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.bottom, 4).id("summary-loading")
                        }

                        // Nudge feed — the empty state says the quiet part:
                        // silence is the default, not a malfunction.
                        if liveSession.nudges.isEmpty {
                            VStack(spacing: 8) {
                                if liveSession.isLive {
                                    Image(systemName: "waveform.badge.mic")
                                        .font(.system(size: 28))
                                        .foregroundStyle(Dorado.dollar.opacity(0.4))
                                        // Legacy: pulsed forever while live with an
                                        // empty feed (always, with the coach off).
                                        .symbolEffect(.pulse, isActive: UIPerf.legacy)
                                    Text("Quiet unless something's\nworth saying")
                                        .font(.caption).foregroundStyle(.tertiary)
                                        .multilineTextAlignment(.center)
                                } else if liveSession.hasSession {
                                    Text("Session ended").font(.caption).foregroundStyle(.tertiary)
                                } else {
                                    Text("Nudges appear here —\nonly the ones that matter")
                                        .font(.caption).foregroundStyle(.tertiary)
                                        .multilineTextAlignment(.center)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                        }

                        ForEach(liveSession.nudges) { nudge in
                            NudgeCardView(nudge: nudge,
                                          quoteTurns: nudge.type.showsQuote
                                              ? liveSession.turnsAround(nudge.quoteTimestamp ?? nudge.timestamp)
                                              : []) { feedback in
                                liveSession.recordFeedback(nudgeId: nudge.id, feedback: feedback)
                            }
                            .id(nudge.id)
                        }

                        Color.clear.frame(height: 1).id("feed-bottom")
                    }
                    .padding()
                }
                .onChange(of: liveSession.nudges.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("feed-bottom")
                    }
                }
            }
        }
        .background(MCTheme.canvas)
    }

    private var transcriptPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Slim utility row — no pane title, the transcript IS the pane.
            if !liveSession.isLive && liveSession.hasSession && !liveSession.turns.isEmpty {
                HStack {
                    Spacer()
                    TranscriptHeaderStats(liveSession: liveSession)
                    CopyButton(help: "Copy transcript") { transcriptText() }

                    Button {
                        exportTranscript()
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Export transcript as a text file")
                }
            }

            // Degraded capture is easy to miss in the status caption — make
            // it loud. Two distinct causes, two distinct fixes: an Apple
            // call (macOS never exposes call audio to capture — the fix is
            // speakers, not a permission) vs. missing Screen Recording.
            if liveSession.isLive && liveSession.micOnly {
                // Red for the call card: coaching is NOT happening and no
                // action inside the app can fix it. Orange stays for the
                // degraded-but-working permission case.
                let call = liveSession.appleCallCapture
                CaptureWarningBanner(
                    icon: call ? "phone.circle.fill" : "exclamationmark.triangle.fill",
                    tint: call ? .red : .orange,
                    title: call ? "macOS blocks apps from hearing this call"
                                : "Only hearing your mic — not the meeting",
                    detail: call
                        ? "FaceTime and phone calls taken on a Mac are off-limits to every app — even the microphone goes silent for them. To get coached: answer on your iPhone on speakerphone near the Mac, or use Zoom, Meet, or another meeting app."
                        : "MeetMouse can't hear the other participants, so it can't tell who's speaking. Grant Screen Recording, then restart the session.") {
                    if !call {
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .font(.caption)
                    }
                }
            }

            // We can't hear the user's mic. Without this a disallowed or
            // lid-closed mic looked like a working session — "Listening",
            // the other side transcribing — for whole meetings.
            if liveSession.isLive, let warning = liveSession.micWarning {
                let denied = warning.cause == .permissionDenied
                // Mic-only sessions have no other channel: nothing at all is
                // being transcribed, not just the user's side.
                let lost = liveSession.micOnly ? "so nothing in this meeting is being transcribed"
                                               : "so your side of the conversation isn't transcribed"
                CaptureWarningBanner(
                    icon: "mic.slash.fill",
                    tint: .red,
                    title: denied ? "MeetMouse can't use your microphone"
                                  : "No sound from your microphone",
                    detail: denied
                        ? "Microphone access is off for MeetMouse, \(lost). Turn it on under Privacy & Security → Microphone, then restart MeetMouse."
                        : "MeetMouse hasn't heard anything from \(warning.deviceName ?? "your microphone") for \(Int(MicSilenceMonitor.warnAfter)) seconds, \(lost). Your meeting app may use a different mic: pick a working one under Sound → Input (a MacBook's built-in mic is off while its lid is closed), and check MeetMouse is allowed under Privacy & Security → Microphone. Muted on purpose? Dismiss this.") {
                    VStack(alignment: .trailing, spacing: 4) {
                        if !denied {
                            Button("Sound Settings") { PermissionStatus.openSoundSettings() }
                                .font(.caption)
                        }
                        Button(denied ? "Open Settings" : "Mic Access") {
                            PermissionStatus.openMicrophoneSettings()
                        }
                        .font(.caption)
                        if !denied {
                            Button("Dismiss") { liveSession.dismissMicWarning() }
                                .font(.caption)
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // Built-in speakers: the mic hears the far side, so their words
            // can land in "You" lines and both sides can blend into one
            // block. One quiet line, dismissible for the session.
            if liveSession.isLive && liveSession.showsHeadphonesNotice {
                HStack(spacing: 8) {
                    Image(systemName: "headphones")
                        .foregroundStyle(.blue)
                    // Hedged: the meeting app may route its audio to another
                    // device than the Mac default (e.g. Zoom set to AirPods).
                    Text("On a call through your Mac's speakers? Use headphones so MeetMouse can tell you and them apart.")
                        .font(.caption)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("Without headphones your mic also hears the other side, so their words can show up as yours.")
                    Spacer(minLength: 4)
                    Button {
                        liveSession.dismissHeadphonesNotice()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Dismiss for this meeting")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // Fallback engine: fragmented transcripts are EXPECTED here —
            // without this banner users read them as broken settings. The
            // one-line status that said so vanishes under the first nudge.
            if liveSession.isLive && liveSession.usedFallbackEngine && !liveSession.leftFallbackEngine {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: PlatformSupport.neuralModelsSupported
                          ? "arrow.down.circle" : "cpu")
                        .foregroundStyle(PlatformSupport.neuralModelsSupported ? .blue : .orange)
                    VStack(alignment: .leading, spacing: 4) {
                        // Intel gets the truth, not a promise: the
                        // high-accuracy engine needs Apple Silicon and will
                        // never be ready on this Mac.
                        Text(PlatformSupport.neuralModelsSupported
                             ? "Transcript accuracy is reduced this session"
                             : "Intel Macs aren't fully supported")
                            .font(.caption.bold())
                        Text(PlatformSupport.neuralModelsSupported
                             ? "The high-accuracy engine wasn't ready when this session started. Expect missing words today — your next session will be much better."
                             : "High-accuracy transcription and speaker identification need Apple Silicon. On this Mac, sessions use Apple's built-in transcription — expect missing words, and remote speakers won't be told apart.")
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if PlatformSupport.neuralModelsSupported {
                            ParakeetProgressLine(engine: .parakeetV2)
                        }
                    }
                    Spacer()
                }
                .padding(8)
                .background((PlatformSupport.neuralModelsSupported ? Color.blue : Color.orange)
                    .opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // Basic-mode coaching is otherwise invisible: nudges just never
            // arrive and the user reads six quiet minutes as "broken".
            // Only degraded causes show here — chosen modes stay silent.
            if liveSession.isLive, let notice = liveSession.basicModeNotice {
                let suggestion = notice.lowMemory ? settings.fallbackModelSuggestion : nil
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "bolt.slash.circle")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Coaching is in basic mode — \(notice.cause)")
                            .font(.caption.bold())
                        Text(notice.detail)
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if suggestion == nil, notice.lowMemory,
                           // Smallest installed ladder rung: the model a
                           // restart would actually reach. Present exactly
                           // when the download button isn't (installed ⇒ no
                           // suggestion), including right after the banner's
                           // own pull completes mid-meeting.
                           let ready = recommendationLadder.reversed().first(where: { name in
                               settings.availableModels.contains { $0.name == name }
                           }) {
                            Text("\(ready) is installed — a new session checks available memory before loading it.")
                                .font(.caption2).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let suggestion {
                            if settings.downloadingModel == suggestion.fullName {
                                HStack(spacing: 6) {
                                    ProgressView(value: settings.downloadProgress)
                                        .controlSize(.small)
                                        .frame(width: 120)
                                    Text(settings.downloadStatus)
                                        .font(.caption2).foregroundStyle(.tertiary)
                                }
                            } else if let error = settings.downloadError {
                                Text(error)
                                    .font(.caption2).foregroundStyle(.red)
                                    .lineLimit(2)
                            } else {
                                Text("A lighter model (\(suggestion.diskSize)) would fit busy days like this. It downloads in the background and kicks in from your next session.")
                                    .font(.caption2).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        // The lighter way out of a struggling Mac: make the
                        // degradation a choice. Persisting the setting means
                        // future sessions are transcript-first and silent.
                        if notice.lowMemory {
                            Text("Or turn off advanced live coaching — sessions start faster and use far less memory. AI notes generate automatically after each call.")
                                .font(.caption2).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Turn off advanced live coaching") {
                                settings.semanticCoachEnabled = false
                                liveSession.dismissBasicModeNotice()
                            }
                            .font(.caption)
                            .buttonStyle(.plain)
                            .foregroundStyle(.blue)
                        }
                    }
                    Spacer()
                    if let suggestion, settings.downloadingModel == nil {
                        Button("Get \(suggestion.parameterSize) model") {
                            settings.downloadModel(suggestion, forSessionFallback: true)
                        }
                        .font(.caption)
                    }
                }
                .padding(8)
                .background(Color.orange.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // 🐢 The common slow-Mac case the basic-mode banner can't catch:
            // the model DID load and is now squeezing the machine. Accepting
            // sheds it immediately — the memory comes back this call, not
            // next session.
            if liveSession.isLive, liveSession.memoryPressureTipVisible {
                HStack(alignment: .top, spacing: 8) {
                    Text("🐢")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your Mac is under memory pressure")
                            .font(.caption.bold())
                        Text("Turning off advanced live coaching frees several GB right now — the transcript and built-in nudges keep going, and AI notes generate automatically after the call.")
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Button("Turn off advanced live coaching") {
                            liveSession.shedSessionModel(settings: settings)
                        }
                        .font(.caption)
                        Button("Keep it on") {
                            liveSession.declineMemoryPressureTip()
                        }
                        .font(.caption2)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .background(Color.blue.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // Ambient strip: elapsed + talk split as calm, always-on info —
            // never a judgment (no warning colors here; the overlay keeps
            // its own cue). Isolated in a child view so per-second clock
            // ticks and talkStats mutations re-render only this strip.
            // Talk-share stats live with the optional coach.

            // Pre-loaded questions as a live checklist, ticking off as the
            // transcript covers them.
            if liveSession.isLive && !liveSession.preCallContext.plannedQuestions.isEmpty {
                PlannedQuestionsCard(liveSession: liveSession)
            }

            if liveSession.isLive && !liveSession.isDemo && !liveSession.micOnly {
                VisualSpeakerAssistView(liveSession: liveSession)
            }

            LiveTranscriptPane(liveSession: liveSession, followLive: $followLive)
        }
        .background(Dorado.surface)
    }

    private func recapText(_ review: MeetingReview) -> String {
        RecapExporter.markdown(
            summary: review.recapMarkdown,
            context: liveSession.preCallContext,
            durationMinutes: max(1, Int(liveSession.elapsedTime) / 60),
            talkShare: liveSession.talkStats.sessionShare
        )
    }

    // Per-utterance blocks with real time-of-day ranges — reads like a
    // Zoom transcript, not a wall of coalesced turns. Shared by the copy
    // and download buttons so the two can never drift apart.
    private func transcriptText() -> String {
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        let start = liveSession.sessionStartDate
        func stamp(_ offset: TimeInterval) -> String {
            if let start {
                return clock.string(from: start.addingTimeInterval(offset))
            }
            let s = Int(offset)
            return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return liveSession.utterances
            .map { u in
                "\(stamp(u.t)) --> \(stamp(max(u.endT, u.t + 1)))\n\(u.speaker): \(u.text)"
            }
            .joined(separator: "\n\n")
    }

    private func exportTranscript() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        panel.nameFieldStringValue = "transcript_\(formatter.string(from: Date())).txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? transcriptText().write(to: url, atomically: true, encoding: .utf8)
    }
}

/// The header's running clock, in its own view: reading the elapsed time
/// inside LiveTimelineView's body re-ran the whole live screen (every nudge
/// card and its transcript lookup) once a second.
private struct ElapsedClock: View {
    var liveSession: LiveSessionViewModel

    var body: some View {
        Text(liveSession.elapsedFormatted).monospacedDigit()
    }
}

/// Ambient stats for the transcript panel: elapsed time and the You/Them
/// talk split, always visible during a session with no setup. Deliberately
/// neutral — this is information, not coaching; the talkTime nudge and the
/// floating overlay own the judgment. Reads talkStats itself so its
/// ~per-second updates don't re-render the parent panel.
private struct AmbientStatsStrip: View {
    var liveSession: LiveSessionViewModel

    var body: some View {
        if liveSession.isLive || liveSession.hasSession {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(liveSession.elapsedFormatted)
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                    Text(liveSession.isLive ? "ELAPSED" : "DURATION")
                        .font(.caption2).kerning(0.8).foregroundStyle(.tertiary)
                }

                if let share = liveSession.talkStats.recentShare ?? liveSession.talkStats.sessionShare {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("You ").font(.caption2.weight(.semibold)).foregroundStyle(Color.blue)
                            + Text("\(Int(share * 100))%").font(.caption2.monospacedDigit().weight(.semibold))
                            Spacer()
                            Text("Them ").font(.caption2.weight(.semibold)).foregroundStyle(Color.purple)
                            + Text("\(100 - Int(share * 100))%").font(.caption2.monospacedDigit().weight(.semibold))
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.purple.opacity(0.3))
                                Capsule()
                                    .fill(Color.blue.opacity(0.65))
                                    .frame(width: max(3, geo.size.width * share))
                            }
                        }
                        .frame(height: 5)
                        .animation(.easeOut(duration: 0.4), value: share)
                    }
                } else if liveSession.isLive {
                    Text("listening…")
                        .font(.caption).foregroundStyle(.tertiary)
                    Spacer()
                } else {
                    Spacer()
                }

                if liveSession.isLive {
                    HStack(spacing: 5) {
                        Circle().fill(Dorado.dollar).frame(width: 6, height: 6)
                        Text("Listening")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Dorado.dollar)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Dorado.dollar.opacity(0.12)))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .cardStyle()
        }
    }
}

/// Live checklist of the questions entered in pre-call setup. Coverage is
/// detected from the transcript, and rows are tappable — a tap overrides
/// the detection in either direction.
private struct PlannedQuestionsCard: View {
    var liveSession: LiveSessionViewModel
    @State private var collapsed = false

    var body: some View {
        let questions = liveSession.preCallContext.plannedQuestions
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("QUESTIONS TO ASK")
                    .font(.caption2.weight(.semibold))
                    .kerning(1.0)
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("\(liveSession.askedPlannedQuestions.count)/\(questions.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { collapsed.toggle() }
                } label: {
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
            }
            if !collapsed {
                ForEach(Array(questions.enumerated()), id: \.offset) { i, question in
                    let asked = liveSession.askedPlannedQuestions.contains(i)
                    Button {
                        liveSession.togglePlannedQuestion(i)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: asked ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                                .foregroundStyle(asked ? Dorado.dollar : Color.secondary)
                            Text(question)
                                .font(.caption)
                                .strikethrough(asked)
                                .foregroundStyle(asked ? Color.secondary : Color.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(asked ? "Mark as not asked" : "Mark as asked")
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .cardStyle()
    }
}

/// Isolated so per-utterance updates only re-render this Text, not the
/// whole transcript panel. Elapsed time lives in the ambient strip now.
private struct TranscriptHeaderStats: View {
    var liveSession: LiveSessionViewModel

    var body: some View {
        Text("\(liveSession.utterances.count) lines")
            .font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
    }
}

/// Renders the pre-built turns from the view model — no per-frame re-joining,
/// stable identity per turn.
/// One committed turn in the live transcript. Extracted into its own view
/// so SwiftUI's struct diffing skips unchanged rows: the paragraph split
/// (an O(text) sentence/word pass) re-runs only for the turn whose text is
/// still coalescing — not for every turn on every utterance, which made the
/// pane O(session²) over an hour-long call.
private struct TranscriptTurnRow: View, Equatable {
    /// Rows re-render only when the turn's CONTENT changed — the stored
    /// closures defeat SwiftUI's automatic struct diffing, so without this
    /// every partial tick re-evaluated (and re-laid-out) every row, which
    /// made long transcripts feel sluggish once words became link runs.
    /// Paired with .equatable() at the use site. `nonisolated` because
    /// Equatable's requirement lives outside the view's main-actor
    /// isolation — which also means it may only touch Sendable lets, so
    /// it compares the turn and deliberately ignores the closures (the
    /// pane always passes the same handlers).
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.turn.id == rhs.turn.id
            && lhs.turn.text == rhs.turn.text
            && lhs.turn.speaker == rhs.turn.speaker
            && lhs.displayName == rhs.displayName
            && lhs.namesRowOnly == rhs.namesRowOnly
            && lhs.languageTag == rhs.languageTag
    }

    let turn: Turn
    /// What the speaker gutter shows — the one-on-one alias resolves here
    /// while `turn.speaker` stays the raw label renames are keyed on.
    let displayName: String
    /// The speech on this row is not matched to a voice yet, so a name
    /// given here lands on this row alone (the view model decides).
    var namesRowOnly = false
    /// Short language code ("PL") — only passed when the meeting is
    /// genuinely multilingual, so single-language transcripts stay clean.
    var languageTag: String?
    /// Present = this speaker can be given a real name (click the label).
    var onRename: ((Turn, String) -> Void)?
    /// Present = words are click-to-fix (wrote, shouldBe): clicking a
    /// misheard word opens the fix popover with it pre-filled; right-click
    /// covers multi-word phrases. Fixes land in the vocabulary and rewrite
    /// the transcript in place — corrections happen where the mistake is
    /// seen, not in a settings field.
    var onFixTerm: ((String, String) -> Void)?

    @State private var showRenamePopover = false
    @State private var nameField = ""
    @State private var hoveringLabel = false
    /// Everyone the app knows a name for — loaded once per popover open
    /// (decoding voice profiles reads whole clips off disk).
    @State private var nameCandidates: [String] = []
    @State private var showFixPopover = false
    @State private var fixWrote = ""
    @State private var fixShouldBe = ""
    @FocusState private var focusShouldBe: Bool

    private var renameable: Bool { onRename != nil && !turn.isYou }

    /// The speaker gutter: a real button (keyboard/VoiceOver reachable, not
    /// a bare tap gesture) whose pencil fades in on hover — always present
    /// in layout so rows never shift.
    @ViewBuilder private var speakerLabel: some View {
        let label = HStack(spacing: 3) {
            Text(displayName)
                .font(Dorado.barlowBold(13))
                .foregroundStyle(speakerColor(displayName))
            if renameable {
                Image(systemName: "pencil")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .opacity(hoveringLabel ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .frame(minWidth: 42, alignment: .leading)
        .contentShape(Rectangle())

        if renameable {
            Button {
                nameField = ""
                nameCandidates = ParticipantStore.typeaheadCandidates()
                showRenamePopover = true
            } label: {
                label
            }
            .buttonStyle(.plain)
            .onHover { hoveringLabel = $0 }
            .help("Click to name this speaker")
            .accessibilityLabel("Rename \(displayName)")
        } else {
            label
        }
    }

    private var renamePopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            // A bare label is speech not matched to a voice, so the name
            // goes on this row, not on everyone showing the same label.
            Text(namesRowOnly ? "Who said this?" : "Who is \(displayName)?")
                .font(.caption.bold())
            TextField("Name", text: $nameField)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .onSubmit { submitRename() }
            // Known people (participant history + saved voices) matching
            // what's typed — one click applies the name.
            ForEach(ParticipantStore.typeaheadMatches(nameField, in: nameCandidates),
                    id: \.self) { name in
                Button {
                    nameField = name
                    submitRename()
                } label: {
                    Label(name, systemImage: "person.crop.circle")
                        .font(.caption)
                        .frame(width: 160, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("Their voice is saved locally so future meetings label them automatically.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 160)
            Button("Save") { submitRename() }
                .keyboardShortcut(.defaultAction)
                .disabled(nameField.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(12)
    }

    var body: some View {
        // Speaker and time sit above the text, leaving a full reading column.
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
            speakerLabel
                .popover(isPresented: $showRenamePopover, arrowEdge: .bottom) {
                    renamePopover
                }
            Text(turn.formattedTime)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)
            if let languageTag {
                Text(languageTag)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Dorado.grey500)
                    .padding(.horizontal, 4)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Dorado.divider))
                    .help("Detected language")
            }
            Spacer(minLength: 0)
            }
            // Long unattributed turns (mic-only mode) read as a wall —
            // break into paragraphs for display only; signal analysis
            // still sees one turn.
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(paragraphs(turn.text).enumerated()), id: \.offset) { _, para in
                    Text(onFixTerm != nil ? Self.clickableWords(para) : AttributedString(para))
                        .font(.system(size: 15))
                        .foregroundStyle(Dorado.grey800)
                        .lineSpacing(6)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Every word carries an invisible mcfix:// link (see
            // clickableWords) — clicking a misheard word opens the fix
            // popover with that word pre-filled, so the user only types
            // what it SHOULD be.
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "mcfix" else { return .systemAction }
                fixWrote = url.lastPathComponent
                fixShouldBe = ""
                showFixPopover = true
                return .handled
            })
            .contextMenu {
                if onFixTerm != nil {
                    // Multi-word garbles ("tidy khac viet") — start blank
                    // and type the phrase.
                    Button("Fix a misheard phrase…") {
                        fixWrote = ""
                        fixShouldBe = ""
                        showFixPopover = true
                    }
                }
            }
            .popover(isPresented: $showFixPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(fixWrote.isEmpty ? "Fix a misheard phrase"
                                          : "Fix \u{201C}\(fixWrote)\u{201D}")
                        .font(.caption.bold())
                        .lineLimit(1)
                        .frame(maxWidth: 190, alignment: .leading)
                    TextField("It wrote…", text: $fixWrote)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                    TextField("It should be…", text: $fixShouldBe)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                        .focused($focusShouldBe)
                        .onSubmit { submitFix() }
                    Text("Fixed in this transcript now, and on every future one. Manage terms in Settings → General → Vocabulary.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 190)
                    Button("Fix it") { submitFix() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(fixWrote.trimmingCharacters(in: .whitespaces).isEmpty
                                  || fixShouldBe.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(12)
                .onAppear {
                    // Word-click pre-fills what was written — the only thing
                    // left to type is the correction.
                    if !fixWrote.isEmpty { focusShouldBe = true }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func submitFix() {
        let wrote = fixWrote.trimmingCharacters(in: .whitespaces)
        let shouldBe = fixShouldBe.trimmingCharacters(in: .whitespaces)
        guard !wrote.isEmpty, !shouldBe.isEmpty else { return }
        showFixPopover = false
        onFixTerm?(wrote, shouldBe)
    }

    /// Built word-link paragraphs, keyed by text. A turn's text is stable
    /// once it stops coalescing, so everything but the actively-growing
    /// turn hits this cache. Main-actor confined (only View bodies touch
    /// it); crudely capped so an hours-long session can't grow it forever.
    @MainActor private static var wordLinkCache: [String: AttributedString] = [:]

    /// The paragraph with every word wrapped in an invisible `mcfix://`
    /// link, styled as plain text. SwiftUI's Text can't report which word
    /// was clicked, but it CAN route link activations — so words become
    /// their own click targets while the row stays one cheap Text view
    /// (no per-word subviews). Separator runs stay UNLINKED: clicking the
    /// gap between words must not pop a fix for the word before it.
    @MainActor
    static func clickableWords(_ para: String) -> AttributedString {
        if let hit = wordLinkCache[para] { return hit }
        var out = AttributedString()
        var word = ""
        var gap = ""
        func flushGap() {
            guard !gap.isEmpty else { return }
            out += AttributedString(gap)
            gap = ""
        }
        func flushWord() {
            guard !word.isEmpty else { return }
            var run = AttributedString(word)
            if let encoded = word.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
               let url = URL(string: "mcfix://w/\(encoded)") {
                run.link = url
                run.foregroundColor = .primary
            }
            out += run
            word = ""
        }
        for ch in para {
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "\u{2019}" || ch == "-" {
                flushGap()
                word.append(ch)
            } else {
                flushWord()
                gap.append(ch)
            }
        }
        flushWord()
        flushGap()
        if wordLinkCache.count > 4000 { wordLinkCache.removeAll() }
        wordLinkCache[para] = out
        return out
    }

    private func submitRename() {
        let name = nameField.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        showRenamePopover = false
        onRename?(turn, name)
    }
}

/// One-tap confirmation for an LLM-inferred speaker name ("Them 1 sounds
/// like Sarah") or a probable same-person merge ("anna and Anna Jones
/// sound like the same person"). Never auto-applied — a wrong name (or a
/// wrong merge) would be saved with the voice and poison future sessions.
private struct NameSuggestionBar: View {
    var liveSession: LiveSessionViewModel

    var body: some View {
        ForEach(liveSession.speakerNameSuggestions) { s in
            HStack(spacing: 8) {
                Image(systemName: s.kind == .samePerson
                      ? "person.2.circle" : "person.crop.circle.badge.questionmark")
                    .foregroundStyle(.secondary)
                (s.kind == .samePerson
                 ? Text(s.label).bold() + Text(" and ") + Text(s.name).bold()
                    + Text(" sound like the same person")
                 : Text(s.label).bold() + Text(s.kind == .visualName ? " may be " : " sounds like ")
                    + Text(s.name).bold()
                    + Text(s.kind == .visualName ? " · from speaker snapshots" : ""))
                    .font(.caption)
                Spacer(minLength: 4)
                Button {
                    liveSession.confirmNameSuggestion(s)
                } label: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Dorado.dollar)
                }
                .buttonStyle(.plain)
                .help(s.kind == .samePerson
                      ? "Yes — merge \(s.label) into \(s.name)"
                      : "Yes — label \(s.label) as \(s.name)")
                Button {
                    liveSession.dismissNameSuggestion(s)
                } label: {
                    Image(systemName: "xmark.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("No, dismiss")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.primary.opacity(0.04))
            .clipShape(Capsule())
        }
    }
}

private struct LiveTranscriptPane: View {
    var liveSession: LiveSessionViewModel
    @Binding var followLive: Bool
    /// One-time hint that speaker labels are editable — set here on
    /// dismiss, and by the view model on the first successful rename.
    @AppStorage("hasSeenSpeakerNamingHint") private var hasSeenNamingHint = false

    /// The hint shows once, on the first REAL session with a nameable
    /// (non-You) speaker on screen — never during the demo.
    private var showNamingHint: Bool {
        !hasSeenNamingHint && !liveSession.isDemo
            && liveSession.turns.contains { !$0.isYou }
    }

    /// Pending recognizer text, stable order (You before Them).
    private var pendingLines: [(speaker: String, text: String)] {
        liveSession.livePartials
            .sorted { $0.key < $1.key }
            .map { (speaker: $0.key, text: $0.value) }
            .reversed()
    }

    var body: some View {
        if liveSession.turns.isEmpty && pendingLines.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "mic")
                    .font(.title2).foregroundStyle(.tertiary)
                Text("Speak to see your\ntranscript appear here")
                    .font(.caption).foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Dorado.surface)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    // The outer stack stays a plain VStack: lazy layout caches
                    // row positions, and removing the tall pending row when it
                    // commits leaves phantom blank space mid-list (Parakeet
                    // partials grow into full paragraphs, so the hole is big).
                    // Only the committed turns inside it are lazy.
                    VStack(alignment: .leading, spacing: 0) {
                        // Perf: committed turns go in a LazyVStack (only
                        // visible rows are laid out per partial update, so
                        // the cost no longer grows with meeting length).
                        // The pending lines stay OUTSIDE it in this plain
                        // VStack, so removing the tall pending row on commit
                        // can't leave the lazy-layout hole described above.
                        if showNamingHint {
                            HStack(spacing: 8) {
                                Image(systemName: "pencil.circle")
                                    .foregroundStyle(.secondary)
                                Text("Click a speaker label to name them. List your guests before the next call to reuse saved voices.")
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                Button {
                                    hasSeenNamingHint = true
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Dismiss")
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.primary.opacity(0.04))
                            .clipShape(Capsule())
                            .padding(.horizontal, 14).padding(.top, 10)
                        }
                        if !liveSession.speakerNameSuggestions.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                NameSuggestionBar(liveSession: liveSession)
                            }
                            .padding(.horizontal, 14).padding(.top, 10)
                        }
                        TranscriptTurnStack(lazy: !UIPerf.legacy) {
                        ForEach(liveSession.turns) { turn in
                            TranscriptTurnRow(
                                turn: turn,
                                displayName: liveSession.displaySpeaker(turn.speaker),
                                namesRowOnly: liveSession.isUnmatchedSpeech(turn.speaker),
                                languageTag: liveSession.languageTally.isMultilingual
                                    ? TranscriptLanguageDetector.cachedLanguage(of: turn.text)?
                                        .rawValue.uppercased()
                                    : nil,
                                onRename: { turn, name in
                                    liveSession.renameSpeaker(in: turn, to: name)
                                },
                                onFixTerm: { wrote, shouldBe in
                                    liveSession.fixMisheardTerm(wrote: wrote, canonical: shouldBe)
                                })
                                .equatable()
                                .padding(.vertical, 14)
                        }
                        }
                        // Live pending line(s): what the recognizer hears right
                        // now, before it's committed as a turn — dictation feel.
                        ForEach(pendingLines, id: \.speaker) { line in
                            let pendingName = liveSession.displaySpeaker(line.speaker)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(line.speaker == "Meeting" ? "" : pendingName)
                                    .font(.caption.bold())
                                    .foregroundStyle(speakerColor(pendingName).opacity(0.6))
                                    .frame(minWidth: 42, alignment: .leading)
                                Text(line.text)
                                    .font(.system(size: 15))
                                    .lineSpacing(6)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 14)
                        }
                        Color.clear.frame(height: 1).id("transcript-bottom")
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 28).padding(.vertical, 8)
                    .background(LiveScrollObserver {
                        followLive = false
                    })
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Dorado.surface)
                .overlay(alignment: .bottom) {
                    if !followLive {
                        Button {
                            followLive = true
                            proxy.scrollTo("transcript-bottom", anchor: .bottom)
                        } label: {
                            Label(liveSession.isLive ? "Back to live" : "Latest turn", systemImage: "arrow.down")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .cardStyle(cornerRadius: 16)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 12)
                    }
                }
                .onAppear {
                    if followLive { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                }
                .onChange(of: followLive) { _, follow in
                    if follow { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                }
                .onChange(of: liveSession.turns.count) { _, _ in
                    if followLive { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                }
                .onChange(of: liveSession.turns.last?.text) { _, _ in
                    if followLive { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                }
                .onChange(of: pendingLines.first?.text) { _, _ in
                    if followLive { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                }
            }
        }
    }
}

/// Listen only to native user scrolling. Content growth and scrollTo calls must
/// not pause following; geometry-only observers cannot distinguish those cases.
private struct LiveScrollObserver: NSViewRepresentable {
    var onReadHistory: () -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onReadHistory = onReadHistory
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onReadHistory = onReadHistory
    }

    static func dismantleNSView(_ view: TrackingView, coordinator: ()) {
        view.stopObserving()
    }

    final class TrackingView: NSView {
        var onReadHistory: (() -> Void)?
        private weak var observed: NSScrollView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stopObserving(); return }
            // SwiftUI attaches this background before installing the scroll ancestor.
            DispatchQueue.main.async { [weak self] in self?.observeScrollView() }
        }

        private func observeScrollView() {
            guard window != nil, let scroll = enclosingScrollView, observed !== scroll else { return }
            stopObserving()
            observed = scroll
            NotificationCenter.default.addObserver(self, selector: #selector(userScrolled),
                name: NSScrollView.didLiveScrollNotification, object: scroll)
        }

        func stopObserving() {
            NotificationCenter.default.removeObserver(self)
            observed = nil
        }

        @objc private func userScrolled(_ notification: Notification) {
            guard let scroll = observed, let document = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            let distance = document.isFlipped
                ? document.bounds.maxY - visible.maxY
                : visible.minY - document.bounds.minY
            if distance > 8 { onReadHistory?() }
        }
    }
}

// MARK: - Nudge Card View

struct NudgeCardView: View {
    let nudge: Nudge
    /// The transcript moment behind the nudge (trigger turn + reply), when
    /// the session has it — reveals what was actually said on demand.
    var quoteTurns: [Turn] = []
    let onFeedback: (NudgeFeedback) -> Void
    @State private var showQuote = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // Timestamp
            Text(nudge.formattedTime)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)

            // Urgency indicator
            Circle()
                .fill(urgencyColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)

            // Content
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 8) {
                    Text(nudge.text)
                        .font(.system(.body, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    // "Wrong" is a dismissal, not a rating — it lives at the
                    // card's corner, away from the thumbs.
                    if nudge.feedback == nil {
                        feedbackButton(.wrong, help: "Wrong call — dismiss", icon: "xmark")
                    }
                }

                HStack(spacing: 8) {
                    // Type label — quiet small caps, no pill chrome. Fixed
                    // so a tight card can never fold it into a letter column.
                    Text(nudge.badgeLabel.uppercased())
                        .font(.caption2.weight(.medium))
                        .kerning(0.6)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()

                    // Window the signal reasons over — "last 5 min" vs "this
                    // meeting" was genuinely ambiguous before.
                    // Unlike the badge, the hint may truncate in a tight
                    // card — a rigid hint widens the card's floor past
                    // what a narrow rail can hold.
                    if let hint = scopeHint {
                        Text("· \(hint)")
                            .font(.caption2)
                            .foregroundStyle(.quaternary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if !quoteTurns.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { showQuote.toggle() }
                        } label: {
                            Label(showQuote ? "Hide" : "What was said",
                                  systemImage: "quote.opening")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Show the transcript behind this nudge")
                    }

                    // Feedback — thumbs, or the recorded result.
                    if let feedback = nudge.feedback {
                        HStack(spacing: 4) {
                            Image(systemName: feedbackIcon(feedback))
                            Text(feedbackLabel(feedback))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 2) {
                            feedbackButton(.useful, help: "Useful", icon: "hand.thumbsup")
                            feedbackButton(.annoying, help: "Not useful", icon: "hand.thumbsdown")
                        }
                    }
                }

                if showQuote && !quoteTurns.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(quoteTurns) { turn in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(turn.speaker)
                                    .font(.caption2.bold())
                                    .foregroundStyle(speakerColor(turn.speaker))
                                Text(excerpt(turn))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .cardStyle()
    }

    /// Trim long turns to the part near the nudge: the tail of the turn
    /// that triggered it, the head of the reply.
    private func excerpt(_ turn: Turn) -> String {
        let text = turn.text.trimmingCharacters(in: .whitespaces)
        guard text.count > 220 else { return text }
        if turn.t <= nudge.timestamp && nudge.timestamp <= turn.endT {
            return "…" + String(text.suffix(217))
        }
        return String(text.prefix(217)) + "…"
    }

    /// What window the signal reasons over — nil when "now" is obvious.
    private var scopeHint: String? {
        switch nudge.type {
        case .voiceShare: return "last 5 min"
        case .talkTime: return "current stretch"
        default: return nudge.type.isPositive ? "just now" : nil
        }
    }

    private func feedbackButton(_ feedback: NudgeFeedback, help: String, icon: String) -> some View {
        Button {
            onFeedback(feedback)
        } label: {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func feedbackLabel(_ feedback: NudgeFeedback) -> String {
        switch feedback {
        case .useful: return "Useful"
        case .annoying: return "Not useful"
        case .wrong: return "Wrong"
        }
    }

    private func feedbackIcon(_ feedback: NudgeFeedback) -> String {
        switch feedback {
        case .useful: return "hand.thumbsup.fill"
        case .annoying: return "hand.thumbsdown.fill"
        case .wrong: return "xmark.circle.fill"
        }
    }

    private var urgencyColor: Color {
        if nudge.type.isPositive { return Dorado.dollar }
        switch nudge.urgency {
        case .low: return .gray
        case .med: return .blue
        case .high: return .orange
        }
    }
}

/// Small icon button that copies text and flashes a "Copied ✓" confirmation
/// for 2s — shared by the transcript header and the recap card.
struct CopyButton: View {
    let help: String
    let text: () -> String
    @State private var copied = false

    var body: some View {
        if copied {
            Label("Copied", systemImage: "checkmark")
                .font(.caption)
                .foregroundStyle(Dorado.dollar)
        }
        Button {
            RecapExporter.copyToPasteboard(text())
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.caption)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }
}

struct SidebarView: View {
    @Bindable var settings: SettingsViewModel
    @Bindable var liveSession: LiveSessionViewModel
    @Bindable var ollamaManager: OllamaManager
    @Binding var searchQuery: String
    @Binding var selectedSession: URL?
    var onToggleOverlay: () -> Void
    var onMeetings: () -> Void
    var onProgress: () -> Void
    // Configuration stays secondary; the user's disclosure preference persists.
    @AppStorage("sidebarAdvancedExpanded") private var showAdvanced = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    Button(action: onMeetings) {
                        Label("Meetings", systemImage: "bubble.left.and.text.bubble.right")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                    .buttonStyle(.plain)
                    // Engine auto-starts when Go Live / review needs it,
                    // so only surface transient or error states here
                    switch ollamaManager.status {
                    case .stopped, .running:
                        EmptyView()
                    case .starting, .error:
                        OllamaStatusBar(manager: ollamaManager)
                    }

                    // A compact primary action above the meeting library.
                    LiveSection(liveSession: liveSession,
                                settings: settings,
                                onToggleOverlay: onToggleOverlay,
                                ollamaManager: ollamaManager)
                        .padding(.horizontal, 8)

                    FreeTierCard { openWindow(id: "give") }
                        .padding(.horizontal, 8)
                    if !FreeTier.shared.isUnlocked {
                        Button {
                            openWindow(id: "give")
                            FreeTier.shared.requestCodeFocus()
                        } label: {
                            Label("Enter unlock code…", systemImage: "ticket")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 18)
                    }

                    SessionsSection(searchQuery: $searchQuery,
                                selectedSession: $selectedSession,
                                liveSession: liveSession)
                }
                .padding(12)
            }
            .background(MCTheme.canvas)

            Divider()
            Button(action: onProgress) {
                Label("Coaching progress", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            .buttonStyle(.plain)
            DisclosureGroup(isExpanded: $showAdvanced) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        FeedbackSection(liveSession: liveSession,
                                        settings: settings, ollamaManager: ollamaManager)
                        Divider()
                        ModelSection(settings: settings, liveSession: liveSession)
                        // Shown for cloud AI; with a local model working there is nothing to
                        // explain, and without one the home screen carries the setup.
                        if settings.usesCloudAI {
                            Text("Cloud AI is enabled for \(settings.semanticCoachEnabled ? "coaching, reviews" : "reviews") and questions. Audio stays on this Mac.")
                                .font(.caption2).foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if !settings.aiReady {
                            Text("Set up AI notes on the home screen.")
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.top, 10)
                }
                .frame(maxHeight: 320)
            } label: {
                // Whole row toggles, not just the chevron — the label is a
                // full-width tap target.
                HStack {
                    Label("Advanced", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation { showAdvanced.toggle() }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(MCTheme.canvas)

            Divider()
            // Real bundle version (stamped from the release tag by CI) — never
            // hardcode here again; a stale footer in an auto-updating app is
            // worse than none. Debug builds are marked so a dev copy is never
            // mistaken for the installed release.
            Text(Self.versionLabel)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.quaternary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
    }

    static var versionLabel: String {
        #if DEBUG
        // Dev builds carry a placeholder MARKETING_VERSION (CI stamps the
        // real one only at release), which made every dev build read as
        // ancient. Show the commit instead (stamped by project.yml).
        let sha = Bundle.main.object(forInfoDictionaryKey: "MCBuildCommit") as? String
        return "dev @ \(sha ?? "local") · unreleased"
        #else
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return "v\(v)"
        #endif
    }

}

// MARK: - Sessions (search + recent chats)

/// Sidebar card: one search box over every saved chat, plus the most recent
/// sessions a click away. The transcript archive is the product — it should
/// never feel like files in a folder.
private struct SessionsSection: View {
    @Binding var searchQuery: String
    @Binding var selectedSession: URL?
    var liveSession: LiveSessionViewModel
    /// URL + resolved display title (header title falling back to the date)
    /// loaded together so a rename can refresh what's on screen.
    @State private var recent: [(url: URL, title: String)] = []
    @State private var loadedRecent = false
    @State private var reloadTask: Task<Void, Never>?
    @State private var renameTarget: URL?
    @State private var renameText = ""
    /// Collapsed = the 4 most recent; "See all" reveals the full archive
    /// in place (the sidebar already scrolls).
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search or ask…", text: $searchQuery)
                    .textFieldStyle(.plain)
                if !searchQuery.isEmpty {
                    Button { searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12).padding(.vertical, 10)
            .cardStyle(cornerRadius: 8)
            .padding(.bottom, 12)

            Text("Recent meetings")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.bottom, 2)

            if liveSession.isLive {
                HStack {
                    Text("This meeting").font(.caption)
                    Spacer()
                    Text("live").font(.caption2.bold()).foregroundStyle(Dorado.dollar)
                }
            }

            ForEach(showAll ? recent : Array(recent.prefix(4)), id: \.url) { item in
                Button {
                    // Opens in the main pane — the file is one more click
                    // away (context menu) for people who want the editor.
                    selectedSession = item.url
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.system(size: 13, weight: selectedSession == item.url ? .semibold : .regular))
                                .foregroundStyle(.primary).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if let date = TranscriptSearch.shortDate(for: item.url) {
                                Text(date)
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(selectedSession == item.url ? Dorado.doradoTint : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the saved transcript — \(TranscriptSearch.title(for: item.url))")
                .contextMenu {
                    Button("Rename…") {
                        renameText = TranscriptSearch.headerTitle(at: item.url) ?? ""
                        renameTarget = item.url
                    }
                    Button("Open File in Editor") {
                        NSWorkspace.shared.open(item.url)
                    }
                }
            }

            if recent.count > 4 {
                Button {
                    withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.15)) {
                        showAll.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(showAll ? "Show recent" : "See all \(recent.count)")
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(showAll ? 180 : 0))
                        Spacer()
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10).padding(.top, 8)
            }

            if loadedRecent && recent.isEmpty && !liveSession.isLive {
                Text("Saved chats appear here.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 6)
        .onReceive(NotificationCenter.default.publisher(for: TranscriptStore.didDeleteMeeting)) { _ in
            reloadRecent()
        }
        .onReceive(NotificationCenter.default.publisher(for: TranscriptSearch.didChangeTitle)) { _ in
            reloadRecent()
        }
        // Refresh when a session ends and saves.
        .task(id: liveSession.hasSession && !liveSession.isLive) {
            reloadRecent()
        }
        .alert("Name this session", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Person · subject", text: $renameText)
            Button("Save") {
                if let url = renameTarget {
                    TranscriptSearch.setTitle(renameText, for: url)
                    reloadRecent()
                }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        } message: {
            Text("Shown in the sessions list instead of the date. Clear it to go back to the date.")
        }
    }

    private func reloadRecent() {
        // AI reviews supply semantic titles. Until then use the saved title
        // or date, rather than persisting guesses from word frequency.
        // Off the main thread: a file per meeting, and with iCloud Documents
        // an evicted one downloads on first read.
        reloadTask?.cancel()
        reloadTask = Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                TranscriptSearch.sessionFiles().map { url in
                    (url: url, title: TranscriptSearch.displayTitle(for: url))
                }
            }.value
            guard !Task.isCancelled else { return }
            recent = loaded
            loadedRecent = true
        }
    }
}

// MARK: - Ollama Status Bar

struct OllamaStatusBar: View {
    @Bindable var manager: OllamaManager

    var body: some View {
        HStack(spacing: 6) {
            switch manager.status {
            case .stopped:
                Image(systemName: "circle.fill").foregroundStyle(.gray).font(.caption2)
                Text("Ollama stopped").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Start") { manager.start() }.font(.caption)
            case .starting:
                ProgressView().controlSize(.mini)
                Text("Starting engine...").font(.caption).foregroundStyle(.secondary)
                Spacer()
            case .running:
                Image(systemName: "circle.fill").foregroundStyle(Dorado.dollar).font(.caption2)
                Text("Engine running").font(.caption).foregroundStyle(.secondary)
                Spacer()
            case .error(let msg):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow).font(.caption2)
                Text(msg).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Retry") { manager.start() }.font(.caption)
            }
        }
        .padding(8)
        .cardStyle(cornerRadius: 8)
    }
}

// MARK: - Questions to Ask (standing checklist)

/// Tiny (?) that reveals a one-paragraph explanation on click.
struct HelpDot: View {
    let text: String
    @State private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 230, alignment: .leading)
                .padding(12)
        }
    }
}

// MARK: - Model Section

struct ModelSection: View {
    @Bindable var settings: SettingsViewModel
    var liveSession: LiveSessionViewModel

    private var hasModels: Bool { !settings.availableModels.isEmpty }

    /// A live session pins its model exactly once, at start (see
    /// activateSessionModel) — a picker change mid-meeting silently applies
    /// to the *next* session, which reads as "ignored" unless said here.
    private var liveSelectionHint: String? {
        guard liveSession.isLive, !liveSession.isDemo, !settings.useMock,
              settings.semanticCoachEnabled,
              let state = liveSession.sessionModelState else { return nil }
        switch state {
        case .preparing:
            return nil
        case .deterministic:
            return "This session is coaching without AI. Your selected model will be checked again when you start a new session."
        case .pinned(_, let model):
            guard model != settings.selectedModel else { return nil }
            return "This session keeps using \(model). Your new selection will be checked when you start the next session."
        }
    }

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsLink { Label("AI provider settings…", systemImage: "gear") }
                .labelStyle(.iconOnly)
                .help("AI provider settings…")
                .font(.caption)
            // Transcript-first switch: off means no LLM during live sessions
            // (no preload, no engine launch) — transcript, speaker labels and
            // built-in nudges keep working, and AI notes generate after the call.
            HStack(spacing: 6) {
                Label("Advanced live coaching", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                HelpDot(text: "Off keeps your calls smooth: the live transcript, speaker labels, and built-in nudges keep working, and AI notes generate automatically after each meeting in the Notes tab. On adds AI nudges and speaker names picked up from the conversation. \(settings.liveCoachingCostNote)")
                Spacer(minLength: 0)
                Toggle("", isOn: $settings.semanticCoachEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    // Off takes effect NOW, not next session: a pinned model
                    // is shed mid-call (no-op when nothing is pinned). On
                    // mid-call stays next-session — nothing cold-loads
                    // mid-meeting — which liveSelectionHint already says.
                    .onChange(of: settings.semanticCoachEnabled) { _, enabled in
                        if !enabled { liveSession.shedSessionModel(settings: nil) }
                    }
            }
            Text(settings.liveCoachingCostNote)
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if settings.usesCloudAI {
                Label(settings.aiConfiguration.provider.title, systemImage: "cloud")
                Text("\(AIProvider.modelTitle(settings.aiConfiguration.model)) · Meeting text is sent to this provider. Manage your key in Settings → AI.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if hasModels {
                DisclosureGroup(isExpanded: $isExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $settings.selectedModel) {
                            // One Text per row on purpose: the macOS menu
                            // picker drops an HStack's trailing column, so
                            // the size used to vanish from the dropdown
                            // (Noah, 2026-09-04).
                            ForEach(settings.availableModels) { model in
                                Text("\(model.name) (\(model.sizeLabel))")
                                    .tag(model.name)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: settings.selectedModel) { _, _ in
                            settings.save()
                        }

                        Text("Installed models are checked for available memory and loaded when a meeting starts. Selecting a model does not mean it is running.")
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if let hint = liveSelectionHint {
                            Text(hint)
                                .font(.caption2).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Toggle("Use sample coach (no download)", isOn: $settings.useMock)
                            .font(.caption)

                        Button("Browse all models...") {
                            settings.showModelCatalog = true
                        }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                    }
                    .padding(.top, 8)
                } label: {
                    HStack(spacing: 6) {
                        Label("Model", systemImage: "cpu")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        // Collapsed state still answers "which model?"
                        Text(settings.useMock ? "mock" : settings.selectedModel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation { isExpanded.toggle() }
                    }
                }
                // Dimmed, not hidden: on-demand AI reviews of saved sessions
                // still use this model even with live coaching off.
                .opacity(settings.semanticCoachEnabled ? 1 : 0.55)
            } else if settings.downloadingModel != nil {
                // Downloading state (shown below)
            } else if !settings.hasCheckedModels {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking models...").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 10) {
                    VStack(spacing: 4) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 28))
                            .foregroundStyle(Dorado.dollar)
                        Text("Built-in coaching is already on")
                            .font(.callout.bold())
                        Text("Add a local model for AI notes after each call — optional. It only loads after calls unless you turn on advanced live coaching, and nothing leaves this computer.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)

                    // RAM-aware recommendation — a 16 GB Mac is offered the
                    // light Qwen, not the 6.6 GB flagship.
                    let recommended = recommendedCatalogModel
                    Group {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 4) {
                                Text("Recommended for this Mac")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.blue)
                                Spacer()
                                Text(recommended.diskSize)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(recommended.fullName)
                                .font(.body.bold())
                            Text(recommended.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Button {
                                settings.downloadModel(recommended)
                            } label: {
                                Label("Download Model", systemImage: "arrow.down.circle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(10)
                        .background(Color.blue.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.blue.opacity(0.15), lineWidth: 1)
                        )
                    }

                    Button {
                        settings.showModelCatalog = true
                    } label: {
                        Text("Browse all models")
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundStyle(.blue)

                    Toggle("Use sample coach (no download)", isOn: $settings.useMock)
                        .font(.caption)
                }
            }

            // The clear error that replaces the old freeze: selection too
            // big for this Mac's RAM, or the launch-time model load failed.
            if let memoryNote = settings.modelFitNote ?? settings.modelWarmupError {
                Label(memoryNote, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Download progress
            if let downloading = settings.downloadingModel {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(downloading).font(.caption).bold().lineLimit(1)
                    }
                    ProgressView(value: settings.downloadProgress)
                        .tint(.blue)
                    HStack {
                        Text(settings.downloadStatus)
                            .font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.0f%%", settings.downloadProgress * 100))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        Button("Cancel") {
                            settings.cancelDownload()
                        }
                        .font(.caption2)
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                    }
                }
                .padding(10)
                .cardStyle(cornerRadius: 8)
            }

            if let error = settings.downloadError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .sheet(isPresented: $settings.showModelCatalog) {
            ModelCatalogView(settings: settings)
        }
    }
}

// MARK: - Model Catalog Sheet

struct ModelCatalogView: View {
    @Bindable var settings: SettingsViewModel
    @Environment(\.dismiss) private var dismiss

    // Models that can't run in this Mac's RAM aren't offered at all —
    // downloading one ends in a mid-meeting freeze, not a quality upgrade.
    private var visibleCatalog: [CatalogModel] { modelCatalog.filter(\.fitsThisMac) }
    private var hiddenCount: Int { modelCatalog.count - visibleCatalog.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Download Models").font(.title2.bold())
                    Text("Choose a model to run locally via Ollama")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()

            Divider()

            if !settings.availableModels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Installed").font(.caption.bold()).foregroundStyle(.secondary)
                        .padding(.horizontal)
                        .padding(.top, 8)

                    ForEach(settings.availableModels) { model in
                        InstalledModelRow(model: model, settings: settings)
                    }
                }
            }

            Divider().padding(.vertical, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Available to Download").font(.caption.bold()).foregroundStyle(.secondary)
                        .padding(.horizontal)

                    ForEach(visibleCatalog) { model in
                        CatalogModelRow(model: model, settings: settings)
                    }

                    if hiddenCount > 0 {
                        Text("\(hiddenCount) larger model\(hiddenCount == 1 ? "" : "s") hidden — they need more memory than this Mac's \(ModelMemory.physicalRAMGB) GB.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal)
                            .padding(.top, 4)
                    }
                }
                .padding(.bottom)
            }

            if let downloading = settings.downloadingModel {
                Divider()
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Downloading \(downloading)").font(.caption).lineLimit(1)
                        ProgressView(value: settings.downloadProgress)
                    }
                    Text(settings.downloadStatus).font(.caption2).foregroundStyle(.secondary)
                        .frame(width: 100, alignment: .trailing)
                    Button("Cancel") { settings.cancelDownload() }
                        .font(.caption2).buttonStyle(.plain).foregroundStyle(.red)
                }
                .padding()
            }
        }
        .frame(width: 520, height: 500)
    }
}

struct InstalledModelRow: View {
    let model: OllamaModel
    @Bindable var settings: SettingsViewModel

    var isSelected: Bool { settings.selectedModel == model.name }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.name).font(.body.bold()).lineLimit(1)
                    if isSelected {
                        Text("selected")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Dorado.dollar.opacity(0.15))
                            .foregroundStyle(Dorado.dollar)
                            .clipShape(Capsule())
                    }
                    // Installed before the RAM checks existed (or on another
                    // Mac) — flag it instead of letting "Use" cause a freeze.
                    if !ModelMemory.fits(model) {
                        Text("too big for this Mac")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.orange.opacity(0.15))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                }
                HStack(spacing: 8) {
                    if !model.parameterSize.isEmpty {
                        Text(model.parameterSize).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(model.sizeLabel).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !isSelected {
                Button("Use") {
                    settings.selectedModel = model.name
                    settings.save()
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }
            Button {
                Task { await settings.deleteModel(model.name) }
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red.opacity(0.7))
            }
            .font(.caption)
            .buttonStyle(.plain)
            .help("Delete model")
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.05) : .clear)
    }
}

struct CatalogModelRow: View {
    let model: CatalogModel
    @Bindable var settings: SettingsViewModel

    var isInstalled: Bool { settings.isInstalled(model) }
    var isDownloading: Bool { settings.downloadingModel == model.fullName }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.fullName).font(.body.bold()).lineLimit(1)
                Text(model.description)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 8) {
                    Text(model.parameterSize).font(.caption2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.blue.opacity(0.1))
                        .foregroundStyle(.blue)
                        .clipShape(Capsule())
                    Text(model.diskSize).font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if isInstalled {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Dorado.dollar)
                    .help("Already installed")
            } else if isDownloading {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    settings.downloadModel(model)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .disabled(settings.downloadingModel != nil)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

// MARK: - Live Section

/// Optional prep for the next call (PreCallFormView). Invisible until used:
/// opened from Start meeting's right-click menu, shown as a small "Next call"
/// card only once prep is saved. Start itself stays one click.
private struct NextCallPrepRow: View {
    @Bindable var liveSession: LiveSessionViewModel
    let onStart: () -> Void
    private var editing: Binding<Bool> {
        Binding(get: { liveSession.showPrepForm }, set: { liveSession.showPrepForm = $0 })
    }

    var body: some View {
        Group {
            if liveSession.nextCallPrepared {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Next call").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button("Edit") { liveSession.showPrepForm = true }
                            .buttonStyle(.plain).font(.system(size: 12))
                            .foregroundStyle(Dorado.dollar)
                        Button {
                            liveSession.clearNextCallPrep()
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Clear the goal, people and questions for the next call")
                        .accessibilityLabel("Clear next call prep")
                    }
                    ForEach(summaryLines, id: \.self) { line in
                        Text(line).font(.system(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(cornerRadius: 8)
            } else {
                // Hidden by default: most people never prep. The way in is
                // Start meeting's right-click menu (and the detection pill).
                Color.clear.frame(height: 0)
            }
        }
        .onAppear { liveSession.adoptStandingQuestions() }
        .sheet(isPresented: editing) {
            PreCallFormView(context: $liveSession.preCallContext, onStart: onStart,
                            onSave: { liveSession.nextCallPrepared = true })
        }
    }

    private var summaryLines: [String] {
        let context = liveSession.preCallContext
        var lines: [String] = []
        if !context.meetingGoal.isEmpty { lines.append("Goal: \(context.meetingGoal)") }
        let names = context.participants.map(\.name).filter { !$0.isEmpty }
        if !names.isEmpty { lines.append("With " + names.joined(separator: ", ")) }
        let count = context.plannedQuestions.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        if count > 0 { lines.append(count == 1 ? "1 question to ask" : "\(count) questions to ask") }
        return lines.isEmpty ? ["Nothing added yet"] : lines
    }
}

struct LiveSection: View {
    @Bindable var liveSession: LiveSessionViewModel
    @Bindable var settings: SettingsViewModel
    var onToggleOverlay: () -> Void
    @Bindable var ollamaManager: OllamaManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if liveSession.isLive {
                // Active session
                HStack(spacing: 8) {
                    Circle()
                        .fill(Dorado.dollar)
                        .frame(width: 8, height: 8)
                    Text(liveSession.isDemo ? "Demo" : "Live")
                        .font(.caption.bold()).foregroundStyle(Dorado.dollar)
                    Spacer()
                    Text(liveSession.elapsedFormatted)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                // Status
                if !liveSession.status.isEmpty {
                    Text(liveSession.status)
                        .font(.caption2).foregroundStyle(.tertiary)
                }

                // Stats — one line; the transcript panel already shows what's heard
                Text("\(liveSession.utterances.count) heard · \(liveSession.nudges.count) nudges")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if liveSession.showSilenceWarning {
                    HStack(spacing: 6) {
                        Image(systemName: liveSession.silenceLooksLikeCaptureGap
                              ? "ear.trianglebadge.exclamationmark" : "speaker.slash.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            // Same trigger, two diagnoses: a transcript that
                            // flowed and stopped means the room went quiet; one
                            // that never started means WE can't hear (call audio
                            // on the iPhone or a headset) — say so, or the user
                            // reads "Listening" all call and gets no transcript.
                            Text(liveSession.silenceLooksLikeCaptureGap
                                 ? "Can't hear this meeting" : "Meeting ended?")
                                .font(.caption.bold())
                            Text(liveSession.silenceLooksLikeCaptureGap
                                 ? "If you're on a call, its audio may be playing on your iPhone or headset — take it on this Mac (or speakerphone) to get a transcript."
                                 : "No speech detected for 3+ minutes")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            liveSession.dismissSilenceWarning()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                TeamPrivateToggle()

                HStack {
                    Button {
                        liveSession.stopLive()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)

                    Button {
                        onToggleOverlay()
                    } label: {
                        Image(systemName: "rectangle.inset.filled.on.rectangle")
                    }
                    .buttonStyle(.bordered)
                    .help("Toggle floating overlay")
                }
            } else {
                // One click, no ritual — starts with the last-used context.
                // The goal/participants form is opt-in below.
                Button {
                    liveSession.startLive(
                        context: liveSession.preCallContext,
                        settings: settings,
                        ollamaManager: ollamaManager
                    )
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Start meeting")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Dorado.dollar)
                .help("Listens to your meeting audio and coaches you in real time. Instant nudges (talk time, interruptions, unanswered questions) are always on. Right-click to prepare a goal and questions first.")
                .contextMenu {
                    Button("Prepare next call (goal, people, questions)…") {
                        liveSession.showPrepForm = true
                    }
                }
                .sheet(isPresented: $liveSession.showPreCallForm) {
                    PreCallFormView(context: $liveSession.preCallContext) {
                        // The guest list was just reviewed for this call —
                        // enrollment may scope to it.
                        liveSession.startLive(
                            context: liveSession.preCallContext,
                            settings: settings,
                            ollamaManager: ollamaManager,
                            participantsConfirmed: true
                        )
                    }
                }

                // No goal step, no AI-nudges toggle: the app decides. Goal
                // setup lives under Advanced; the semantic coach runs
                // automatically whenever a local model is installed.
                // Language is set here, before the call, so a multilingual
                // user never detours through Settings. Intel is English-only.
                if PlatformSupport.neuralModelsSupported {
                    HStack(spacing: 8) {
                        MeetingLanguageChip(title: settings.meetingLanguage.quickName,
                                            current: settings.meetingLanguage.resolved().language,
                                            highlighted: settings.meetingLanguage == .auto) {
                            settings.meetingLanguage = $0
                        }
                        Spacer(minLength: 4)
                        if !liveSession.showPostSession {
                            Text("Saves on this Mac")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                } else if !liveSession.showPostSession {
                    Text("Saves automatically on this Mac")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                NextCallPrepRow(liveSession: liveSession) {
                    liveSession.startLive(
                        context: liveSession.preCallContext,
                        settings: settings,
                        ollamaManager: ollamaManager,
                        participantsConfirmed: true
                    )
                }
            }

            // Post-session: save/delete + review
            if !liveSession.isLive && liveSession.hasSession {
                if liveSession.showPostSession {
                    HStack(spacing: 6) {
                        if liveSession.savedPath != nil {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Dorado.dollar)
                            Text("Meeting saved").foregroundStyle(.secondary)
                        } else {
                            Text("Meeting ended").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            Button("Dismiss") { liveSession.dismissPostSession() }
                            if let path = liveSession.savedPath {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                }
                            }
                            Divider()
                            Button("Delete meeting", role: .destructive) { liveSession.deleteSession() }
                                .help("Deletes the meeting and removes its team copy. Shared links remain manageable from Meetings → Shared links.")
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Saved meeting actions")
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 4).padding(.top, 2)
                }

                if liveSession.isGeneratingSummary {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Generating review...").font(.caption).foregroundStyle(.secondary)
                    }
                } else if !liveSession.showPostSession {
                    Button {
                        liveSession.generateReview(ollamaManager: ollamaManager, settings: settings)
                    } label: {
                        Label("Generate Review", systemImage: "doc.text.magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }

            if let error = liveSession.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
}

// MARK: - Feedback Section

struct FeedbackSection: View {
    @Bindable var liveSession: LiveSessionViewModel
    var settings: SettingsViewModel
    var ollamaManager: OllamaManager
    @State private var feedbackText = ""
    @State private var feedbackSaved = false
    /// Loaded once on appear (and bumped on save) — TrainingStore.load()
    /// hits disk + JSON-decodes, far too heavy for a view body that
    /// re-renders per utterance during a live session.
    @State private var trainingCount = 0

    private var activeUtterances: [Utterance] {
        liveSession.hasSession ? liveSession.utterances : []
    }

    private var sourceLabel: String {
        liveSession.hasSession ? "live session" : "transcript"
    }

    @State private var isExpanded = false
    /// Display names of the signal types the last save taught, e.g.
    /// "Talk Time, Pin the Date" — feedback that the paste was understood.
    @State private var savedSignalNames = ""
    /// The distiller's progress/result line — free-form notes that name no
    /// signals go through the local model, and the user should see that the
    /// paste was understood (or that nothing watchable was found).
    @State private var distillStatus: String?

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            sectionContent
                .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                Label("Coaching Notes", systemImage: "text.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                HelpDot(text: "Tell the coach what to work on — your own notes, or feedback pasted from another AI tool. Signals you call out get more sensitive; this is how your nudges become yours. Everything stays private on your Mac.")
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation { isExpanded.toggle() }
            }
        }
    }

    private var sectionContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What should the coach watch for? Mention signals by name (\u{201C}talk time\u{201D}, \u{201C}stacked questions\u{201D}) and they tune up for you.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !activeUtterances.isEmpty {
                Text("Will pair with: \(sourceLabel)")
                    .font(.caption2).foregroundStyle(.tertiary)
            }

            TextEditor(text: $feedbackText)
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 80, maxHeight: 160)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(.background))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.secondary.opacity(0.2))
                )

            HStack {
                Button {
                    saveTraining()
                } label: {
                    Label("Save as Training", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .disabled(feedbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if feedbackSaved {
                    Label(savedSignalNames.isEmpty
                            ? "Saved"
                            : "Saved — tunes \(savedSignalNames)",
                          systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Dorado.dollar)
                }

                Spacer()

                if trainingCount > 0 {
                    Text("\(trainingCount) example\(trainingCount == 1 ? "" : "s")")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }

            if let distillStatus {
                Label(distillStatus, systemImage: "sparkles")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { trainingCount = TrainingStore.load().count }
    }

    private func saveTraining() {
        // Notes stand on their own — a transcript excerpt is attached when
        // one is around, but "watch my talk time" needs no meeting paired.
        let text = feedbackText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let excerpt = activeUtterances.prefix(80)
            .map { "[\($0.formattedTime)] \($0.speaker): \($0.text)" }
            .joined(separator: "\n")

        let signals = TrainingStore.parseFeedback(text)

        let example = TrainingExample(
            date: Date(),
            transcriptExcerpt: String(excerpt.prefix(3000)),
            feedback: text,
            signals: signals
        )

        TrainingStore.append(example)
        trainingCount += 1
        feedbackSaved = true
        savedSignalNames = Array(
            signals.compactMap { TrainingStore.canonicalType(for: $0.signalId)?.displayName }
                .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .prefix(4)
        ).joined(separator: ", ")
        mclog("[Training] Saved example with \(signals.count) parsed signals, source=\(sourceLabel)")

        distillNote(text: text, exampleId: example.id)
    }

    // MARK: - Note distillation (LLM)

    /// Free-form notes rarely name signals, so the keyword parse alone
    /// leaves most pastes teaching nothing. Run the note through the local
    /// model: built-in matches join the example's signals (the normal
    /// training effect), and genuinely new patterns become addSignal
    /// suggestions the user approves on the Progress dashboard — a note
    /// never changes what the coach watches silently.
    private func distillNote(text: String, exampleId: UUID) {
        guard !settings.useMock else { return }
        distillStatus = "Reading your note with AI…"
        let model = settings.effectiveModel

        Task { @MainActor in
            guard await settings.prepareAI(ollamaManager: ollamaManager) else { distillStatus = nil; return }
            do {
                let extraction = try await NoteDistiller.distill(note: text, model: model)
                applyExtraction(extraction, exampleId: exampleId)
            } catch {
                mclog("[Distill] AI unavailable")
                distillStatus = "AI could not read this note: \(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func applyExtraction(_ extraction: NoteDistiller.Extraction, exampleId: UUID) {
        // Built-in matches merge into the saved example — from here on they
        // behave exactly like a keyword hit: sensitivity boost at session
        // start plus few-shot evidence for the semantic coach.
        var taughtNames: [String] = []
        if !extraction.builtin.isEmpty {
            var all = TrainingStore.load()
            if let idx = all.firstIndex(where: { $0.id == exampleId }) {
                let old = all[idx]
                let existing = Set(old.signals.map(\.signalId))
                let fresh = extraction.builtin.filter { !existing.contains($0.signalId) }
                if !fresh.isEmpty {
                    all[idx] = TrainingExample(
                        id: old.id, date: old.date,
                        transcriptExcerpt: old.transcriptExcerpt,
                        feedback: old.feedback,
                        signals: old.signals + fresh)
                    TrainingStore.save(all)
                }
            }
            taughtNames = extraction.builtin
                .compactMap { TrainingStore.canonicalType(for: $0.signalId)?.displayName }
                .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        }

        // New patterns become pending suggestions — same approval rail as
        // the rubric advisor's own proposals.
        let rubric = (try? settings.loadRubricOrDefault()) ?? .builtInDefault
        let existingIds = Set(rubric.signals.map(\.id))
        var stored = RubricAdvisor.loadAll()
        var proposed = 0
        for p in extraction.custom {
            let key = "custom:\(p.id)"
            guard !existingIds.contains(p.id),
                  !stored.contains(where: { $0.signalKey == key && $0.kind == .addSignal })
            else { continue }
            stored.append(RubricSuggestion(
                kind: .addSignal, signalKey: key,
                rationale: p.description,
                evidence: p.evidence.isEmpty ? "From your coaching note." : "From your note: “\(p.evidence)”",
                newSignalDescription: p.description,
                newSignalNudge: p.nudge))
            proposed += 1
        }
        if proposed > 0 { RubricAdvisor.saveAll(stored) }

        var parts: [String] = []
        if !taughtNames.isEmpty { parts.append("tunes \(taughtNames.prefix(3).joined(separator: ", "))") }
        if proposed > 0 { parts.append("\(proposed) new signal\(proposed == 1 ? "" : "s") to approve on the Progress dashboard") }
        distillStatus = parts.isEmpty
            ? "No watchable signals found in this note"
            : "Coach read your note — " + parts.joined(separator: " · ")
        mclog("[Distill] builtin=\(extraction.builtin.count) custom-proposed=\(proposed)")
    }
}

// MARK: - Welcome Sheet

/// First-launch welcome: one paragraph of what the app is, and the demo as
/// the default action — the aha moment should come before any setup.
struct WelcomeSheet: View {
    var onDemo: () -> Void
    var onSkip: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image("MeetMouseBrandIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
            Text("Welcome to MeetMouse")
                .font(.title2.bold())
            Text("A live transcript and recap for every meeting — zero setup. The coach stays quiet unless something's genuinely worth saying. Transcription runs on your Mac. For AI notes, connect Claude or download a local model.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 400)
            HStack(spacing: 12) {
                Button("Skip") { onSkip() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                Button {
                    onDemo()
                } label: {
                    Label("Watch a 15-second demo", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(32)
        .frame(width: 480)
    }
}

// MARK: - Rebrand announcement

/// Existing users see this once after updating from Meeting Coach. Fresh
/// installs skip it because they have no old name to unlearn.
struct RebrandAnnouncementSheet: View {
    var onContinue: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image("MeetMouseBrandIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 88, height: 88)
                .accessibilityLabel("MeetMouse app icon")

            VStack(spacing: 8) {
                Text("Meeting Coach is now MeetMouse")
                    .font(Dorado.barlowXBold(25))
                    .foregroundStyle(Dorado.midnight)
                Text("Same private meeting coach. New name, new mouse.")
                    .font(Dorado.roboto(15))
                    .foregroundStyle(Dorado.grey600)
            }
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 14) {
                rebrandDetail(
                    icon: "tray.full.fill",
                    text: "Your transcripts, settings, models, and meeting history are right where you left them.")
                rebrandDetail(
                    icon: "lock.shield.fill",
                    text: "MeetMouse is still private and local — your meeting audio never leaves your Mac.")
                rebrandDetail(
                    icon: "menubar.rectangle",
                    text: "Look for the gray mouse in your Dock and menu bar.")
            }
            .padding(18)
            .background(Dorado.surfaceSubtle)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button("Got it") { onContinue() }
                .buttonStyle(DoradoPillButtonStyle())
                .frame(width: 220)
                .keyboardShortcut(.defaultAction)
        }
        .padding(32)
        .frame(width: 500)
        .interactiveDismissDisabled()
    }

    private func rebrandDetail(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundStyle(Dorado.dollar)
            Text(text)
                .font(Dorado.roboto(14))
                .foregroundStyle(Dorado.grey800)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Shared design language

/// App-wide surfaces and type. The look is paper-light: a warm off-white
/// canvas with pure-white cards floating on it (dark mode stays on system
/// surfaces). Section titles are serif — calm editorial, not chrome.
enum MCTheme {
    /// Pane background. Dorado repaint (2026-08-04): white-first — the
    /// cream paper era ended with the design handoff. (The app currently
    /// forces light appearance; the dark branch stays for a future
    /// dark-mode pass.)
    static let canvas = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .underPageBackgroundColor
            : .white
    })
    /// Card surface (light: white, dark: system control background).
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .controlBackgroundColor
            : .white
    })
    /// Pane/section title. Was the one serif flourish; the Dorado repaint
    /// (2026-08-04) makes it Barlow like every other heading.
    static let paneTitle = Dorado.barlowBold(18)
}

/// One card language for the whole app: adaptive surface, continuous
/// corners, hairline border — quiet CleanShot-style polish, no shadows.
struct CardStyle: ViewModifier {
    var cornerRadius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .background(MCTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
            )
    }
}

extension View {
    func cardStyle(cornerRadius: CGFloat = 10) -> some View {
        modifier(CardStyle(cornerRadius: cornerRadius))
    }
}

// MARK: - Helpers

private func speakerColor(_ speaker: String) -> Color {
    let lower = speaker.trimmingCharacters(in: .whitespaces).lowercased()
    if ["you", "me", "self", "noah kagan"].contains(lower) { return .blue }
    if lower == "them" { return .purple }
    if lower == "meeting" { return .secondary }
    // Diarized speakers: stable distinct color per slot index.
    let palette: [Color] = [.blue, .orange, .purple, .teal, .pink, .indigo, .brown, .mint]
    for prefix in ["speaker ", "them "] where lower.hasPrefix(prefix) {
        if let n = Int(lower.dropFirst(prefix.count)) {
            return palette[(n - 1 + palette.count) % palette.count]
        }
    }
    // Named speakers: deterministic hash → stable color across sessions.
    // Skips blue (slot 0) — that reads as "You" in the gutter.
    var hash: UInt64 = 5381
    for b in lower.utf8 { hash = hash &* 33 &+ UInt64(b) }
    return palette[1 + Int(hash % UInt64(palette.count - 1))]
}

/// Split a long turn into readable paragraphs at sentence boundaries,
/// roughly `maxWords` each. Short turns come back unchanged.
private func paragraphs(_ text: String, maxWords: Int = 70) -> [String] {
    guard text.split(separator: " ").count > maxWords + maxWords / 2 else { return [text] }
    var sentences: [String] = []
    var current = ""
    for ch in text {
        current.append(ch)
        if ch == "." || ch == "?" || ch == "!" {
            let s = current.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { sentences.append(s) }
            current = ""
        }
    }
    let tail = current.trimmingCharacters(in: .whitespaces)
    if !tail.isEmpty { sentences.append(tail) }

    var paras: [String] = []
    var chunk: [String] = []
    var count = 0
    for sentence in sentences {
        let words = sentence.split(separator: " ").count
        if count > 0, count + words > maxWords {
            paras.append(chunk.joined(separator: " "))
            chunk = []
            count = 0
        }
        chunk.append(sentence)
        count += words
    }
    if !chunk.isEmpty { paras.append(chunk.joined(separator: " ")) }
    return paras.isEmpty ? [text] : paras
}

/// A loud live-session notice for degraded capture (no meeting audio, no
/// mic): icon, bold title, explanation, and the actions that fix it.
private struct CaptureWarningBanner<Actions: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.bold())
                Text(detail)
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            actions
        }
        .padding(8)
        .background(tint.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Turn list container: LazyVStack unless the legacy-UI perf switch is on.
struct TranscriptTurnStack<Content: View>: View {
    let lazy: Bool
    @ViewBuilder let content: Content
    var body: some View {
        if lazy {
            LazyVStack(alignment: .leading, spacing: 0) { content }
        } else {
            VStack(alignment: .leading, spacing: 0) { content }
        }
    }
}
