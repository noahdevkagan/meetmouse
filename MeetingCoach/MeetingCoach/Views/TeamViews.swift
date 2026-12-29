import AppKit
import SwiftUI

/// This Mac's team membership, for SwiftUI. See Models/TeamSpace.swift for
/// what a team is and what leaves the Mac.
@MainActor @Observable
final class TeamSpace {
    static let shared = TeamSpace()

    private(set) var membership: TeamMembership?
    private let store: TeamStore
    private let service: TeamService
    @ObservationIgnored private var uploads = Set<String>()
    @ObservationIgnored private var removals = Set<String>()
    /// The server rejected this Mac's key for a removal; shown in Settings.
    private(set) var removalsRejected = false

    init(store: TeamStore = .standard, service: TeamService = TeamService()) {
        self.store = store
        self.service = service
        membership = store.load()
        // Posted when a meeting's notes are written (live review finished,
        // or notes generated on a saved meeting). See `autoShare`.
        NotificationCenter.default.addObserver(
            forName: Self.notesReady, object: nil, queue: .main
        ) { [weak self] note in
            guard let path = note.userInfo?["path"] as? String else { return }
            Task { @MainActor [weak self] in
                self?.holdThenShare(sessionURL: URL(fileURLWithPath: path))
            }
        }
        // A meeting saved with the live Private switch on.
        NotificationCenter.default.addObserver(
            forName: Self.savedPrivate, object: nil, queue: .main
        ) { [weak self] note in
            guard let path = note.userInfo?["path"] as? String else { return }
            Task { @MainActor [weak self] in
                self?.keepPrivate(sessionURL: URL(fileURLWithPath: path))
            }
        }
        // Both the live recap and the library delete through TranscriptStore.
        // Persist the removal synchronously before a subsequent Quit can win.
        NotificationCenter.default.addObserver(
            forName: TranscriptStore.didDeleteMeeting, object: nil, queue: .main
        ) { [weak self] note in
            guard let url = note.object as? URL else { return }
            MainActor.assumeIsolated { self?.meetingDeleted(url) }
        }
        Task { @MainActor [weak self] in
            self?.resumeHolds()
            self?.resumeRemovals()
        }
    }

    /// Posted by the live session when a meeting is saved with the Private
    /// switch on (raw string there, like `notesReady`).
    static let savedPrivate = Notification.Name("MeetMouse.meetingSavedPrivate")
    /// The live Private switch. The session clears it at the next start.
    static let privateMeetingKey = "teamPrivateMeeting"

    /// Finished notes wait `TeamMembership.shareHold` before they go to the
    /// team page; the meeting page shows the countdown with Keep private.
    func holdThenShare(sessionURL: URL) {
        guard FileManager.default.fileExists(atPath: sessionURL.path),
              var current = membership,
              current.hold(sessionFile: sessionURL.lastPathComponent,
                           sessionDate: TranscriptSearch.sessionDate(for: sessionURL)) else { return }
        try? store.save(current)
        membership = current
        scheduleShare(sessionURL: sessionURL, after: TeamMembership.shareHold)
    }

    private func scheduleShare(sessionURL: URL, after delay: TimeInterval) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, delay)))
            await self?.shareIfStillHeld(sessionURL: sessionURL)
        }
    }

    private func shareIfStillHeld(sessionURL: URL) async {
        let file = sessionURL.lastPathComponent
        guard var current = membership, let due = current.pending?[file], due <= Date() else { return }
        current.pending?[file] = nil
        try? store.save(current)
        membership = current
        await autoShare(sessionURL: sessionURL)
    }

    private func resumeHolds() {
        for (file, due) in membership?.pending ?? [:] {
            scheduleShare(sessionURL: AppSupport.sessionsDir.appendingPathComponent(file),
                          after: due.timeIntervalSinceNow)
        }
    }

    /// When a held meeting shares, for the countdown on its page.
    func shareDate(_ sessionURL: URL) -> Date? {
        membership?.pending?[sessionURL.lastPathComponent]
    }

    func isPrivate(_ sessionURL: URL) -> Bool {
        membership?.isPrivate(sessionFile: sessionURL.lastPathComponent) ?? false
    }

    func keepPrivate(sessionURL: URL) {
        guard var current = membership else { return }
        current.keepPrivate(sessionFile: sessionURL.lastPathComponent)
        try? store.save(current)
        membership = current
    }

    /// Same name the live session and the meeting page post (kept as a raw
    /// string there so they don't depend on this file).
    static let notesReady = Notification.Name("MeetMouse.meetingNotesReady")

    /// Team sharing is default-on: when a meeting recorded after joining
    /// gets its AI notes, they go to the team page. Quiet on failure; the
    /// Share with team button on the meeting stays available.
    func autoShare(sessionURL: URL) async {
        guard let current = membership,
              current.shouldAutoShare(sessionFile: sessionURL.lastPathComponent,
                                      sessionDate: TranscriptSearch.sessionDate(for: sessionURL)),
              let content = try? String(contentsOf: sessionURL, encoding: .utf8),
              let review = MeetingNotesFile.review(in: content),
              let meta = TranscriptStore.metadataByParsing(sessionURL),
              let payload = SharedNotePayload.make(
                  title: meta.title ?? "Meeting notes", date: meta.startedAt,
                  durationMinutes: Int(meta.durationMin.rounded()), review: review)
        else { return }
        try? await share(payload, sessionURL: sessionURL)
    }

    func setAutoShare(_ on: Bool) {
        guard var current = membership else { return }
        current.autoShare = on
        try? store.save(current)
        membership = current
    }

    static var defaultMemberName: String {
        let name = NSFullUserName().trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? NSUserName() : name
    }

    /// Teams are part of Sync: a Sync account creates the team, members
    /// join by link. A team license still creates one without Sync (the
    /// account-free create stays open for license holders).
    var createRoute: TeamService.CreateRoute {
        .choose(syncWritable: SyncManager.shared.isWritable, hasLicense: FreeTier.shared.hasTeamLicense)
    }

    var canCreateTeam: Bool { createRoute != .unavailable }

    /// Which Settings tab is selected ("ai", "general", "team", "stats").
    static let settingsTabKey = "settingsTab"

    /// Settings opens on the Team tab the next time it is shown.
    static func selectSettingsTab() {
        UserDefaults.standard.set("team", forKey: settingsTabKey)
    }

    /// Shown wherever a team code was just accepted outside the Team tab
    /// (website button, MeetMouse Unlimited window): the code only allows
    /// creating a team, so say where that happens.
    static func licenseTurnedOnAlert() {
        selectSettingsTab()
        let alert = NSAlert()
        alert.messageText = "Your team license is on"
        alert.informativeText = "Next, create your team: open Settings (\u{2318},), click the Team tab, type a team name and click Create team. Then send the invite link to your teammates; joining unlocks MeetMouse on their Macs."
        alert.runModal()
    }

    func create(teamName: String, memberName: String) async throws {
        let created: TeamMembership
        switch createRoute {
        case .unavailable:
            throw TeamError.syncNeedsSubscription
        case .license:
            created = try await service.create(teamName: teamName, memberName: memberName)
        case .sync:
            guard let via = SyncManager.shared.teamCreate() else { throw TeamError.syncSignedOut }
            do {
                created = try await service.create(teamName: teamName, memberName: memberName, via: via)
            } catch TeamError.syncNeedsSubscription where FreeTier.shared.hasTeamLicense {
                // Sync lapsed since the last pass: the license still creates.
                created = try await service.create(teamName: teamName, memberName: memberName)
            }
        }
        try store.save(created)
        membership = created
        syncMembership()
    }

    /// A team another Mac on the same Sync account is on (see SyncManager).
    /// Shares only meetings from now on, like joining by link.
    func adopt(_ team: SyncTeamPayload) throws {
        guard membership == nil else { return }
        try commit(TeamMembership(teamID: team.teamID, secret: team.secret, teamName: team.teamName,
                                  memberName: team.memberName, memberID: team.memberID, shared: [:],
                                  apiBaseURL: team.apiBaseURL, pageBaseURL: team.pageBaseURL,
                                  autoShare: nil, joinedAt: Date(), excluded: nil), sync: false)
    }

    /// The membership rides along with Sync, when it's on.
    private func syncMembership() {
        guard SyncManager.shared.isOn else { return }
        Task { await SyncManager.shared.syncNow() }
    }

    func join(link: String, memberName: String) async throws {
        guard let invite = TeamInvite.parse(link) else { throw TeamError.invalidInvite }
        try await join(invite, memberName: memberName)
    }

    private func join(_ invite: TeamInvite, memberName: String) async throws {
        let checked = try await service.join(invite, memberName: memberName)
        try commit(checked)
    }

    /// Makes a membership the server has confirmed the current one.
    private func commit(_ checked: TeamMembership, sync: Bool = true) throws {
        var joined = checked
        // Re-joining a team (still on it, or one this Mac left) keeps the
        // member id and the record of what was shared.
        let known = [membership, store.archived(teamID: joined.teamID, secret: joined.secret)]
            .compactMap { $0 }
            .first { $0.teamID == joined.teamID && $0.secret == joined.secret }
        if let known {
            joined = TeamMembership(teamID: known.teamID, secret: known.secret,
                                    teamName: joined.teamName, memberName: joined.memberName,
                                    memberID: known.memberID, shared: known.shared,
                                    apiBaseURL: joined.apiBaseURL, pageBaseURL: joined.pageBaseURL,
                                    autoShare: known.autoShare,
                                    joinedAt: known.joinedAt ?? joined.joinedAt,
                                    excluded: known.excluded, pending: known.pending,
                                    attemptedUploads: known.attemptedUploads,
                                    pendingRemovals: known.pendingRemovals)
        }
        if let current = membership, current.teamID != joined.teamID { store.archive(current) }
        try store.save(joined)
        membership = joined
        removalsRejected = false
        resumeHolds()
        resumeRemovals()
        FreeTier.shared.unlockViaTeam()
        if sync { syncMembership() }
    }

    /// Takes this Mac off the team. Notes already on the team page stay
    /// there for the team; remove them first to take them down. The
    /// membership is kept aside so joining again restores it.
    /// With Sync on, this Mac's other devices leave too (the membership
    /// is the account's); `propagate: false` is that arriving from another Mac.
    func leave(propagate: Bool = true) {
        if let membership { store.archive(membership) }
        store.clear()
        membership = nil
        if propagate { syncMembership() }
    }

    private func meetingDeleted(_ sessionURL: URL) {
        guard var current = membership else { return }
        current.meetingDeleted(sessionURL.lastPathComponent)
        guard current != membership else { return }
        membership = current
        do { try store.save(current) }
        catch { mclog("[Team] Could not persist pending team removal") }
        resumeRemovals()
    }

    /// A DELETE must follow any PUT already in flight, even if that PUT
    /// times out. Keep its ID on disk until the server confirms removal.
    private func resumeRemovals() {
        guard let current = membership else { return }
        for (file, id) in current.pendingRemovals ?? [:] {
            guard !uploads.contains(id), removals.insert(id).inserted else { continue }
            Task { [weak self, service] in
                var delay = 60
                while self?.membership?.teamID == current.teamID,
                      self?.membership?.pendingRemovals?[file] == id {
                    do {
                        do {
                            try await service.remove(noteID: id, as: current)
                        } catch TeamError.notFound {
                            // The team itself is gone (swept or deleted): nothing is left to remove.
                        }
                        guard let self, var latest = self.membership, latest.teamID == current.teamID,
                              latest.pendingRemovals?[file] == id else { break }
                        latest.removed(file, noteID: id)
                        try self.store.save(latest)
                        self.membership = latest
                        break
                    } catch TeamError.wrongLink {
                        // Retrying can't fix a rejected key. Keep the removal on disk:
                        // rejoining with a fresh invite resumes it.
                        mclog("[Team] Team removal rejected (access key); waiting for a rejoin")
                        self?.removalsRejected = true
                        break
                    } catch {
                        mclog("[Team] Team removal pending, retrying in \(delay)s")
                        try? await Task.sleep(for: .seconds(delay))
                        delay = min(900, delay * 2)
                    }
                }
                self?.removals.remove(id)
            }
        }
    }

    func isShared(_ sessionURL: URL) -> Bool {
        membership?.shared[sessionURL.lastPathComponent] != nil
    }

    func share(_ note: SharedNotePayload, sessionURL: URL) async throws {
        guard var current = membership else { return }
        let file = sessionURL.lastPathComponent
        guard FileManager.default.fileExists(atPath: sessionURL.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let id = current.noteID(forSessionFile: file)
        guard uploads.insert(id).inserted else { return }
        defer {
            uploads.remove(id)
            resumeRemovals()
        }
        try current.beginUpload(file)
        try store.save(current)
        membership = current
        let noteID = try await service.share(note, sessionFile: file, as: current)
        guard let latest = membership, latest.teamID == current.teamID else { return }
        current = latest
        current.uploaded(file, noteID: noteID)
        try store.save(current)
        membership = current
    }

    func unshare(sessionURL: URL) async throws {
        guard var current = membership else { return }
        let file = sessionURL.lastPathComponent
        guard let noteID = current.shared[file] else { return }
        try await service.remove(noteID: noteID, as: current)
        guard membership?.teamID == current.teamID else { return }
        current = membership ?? current
        current.removed(file, noteID: noteID)
        try store.save(current)
        membership = current
    }

    func copyInviteLink() {
        guard let link = membership?.inviteLink else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }

    /// meetmouse://team?id=…&key=… — asks first, then joins.
    func handleInvite(_ url: URL) {
        guard let invite = TeamInvite.parse(url.absoluteString) else {
            alert("That team link didn't work",
                  "Open Settings and paste the invite link under Team instead.")
            return
        }
        if let current = membership, current.teamID == invite.teamID {
            alert("You're already on \(current.teamName)",
                  "Nothing to do. Manage sharing in Settings, under Team.")
            return
        }
        // Look the team up first so the question can name it: a link can be
        // opened by any web page, and joining decides where notes go.
        Task {
            do {
                let checked = try await self.service.join(invite, memberName: Self.defaultMemberName)
                let confirm = NSAlert()
                confirm.messageText = "Join the team \u{201C}\(checked.teamName)\u{201D}?"
                if let current = self.membership {
                    confirm.informativeText = "This Mac is on \u{201C}\(current.teamName)\u{201D} now and will switch: notes for your meetings from now on will go to \u{201C}\(checked.teamName)\u{201D} instead. You can turn automatic sharing off in Settings. Only join a team you were invited to by someone you know."
                } else {
                    confirm.informativeText = "From now on, the notes MeetMouse writes for your meetings (summary, topics, next steps) are shared to this team's page. Transcripts and coaching stay on this Mac. You can turn this off in Settings, or take any meeting off the page. Only join a team you were invited to by someone you know."
                }
                confirm.addButton(withTitle: "Join")
                confirm.addButton(withTitle: "Cancel")
                guard confirm.runModal() == .alertFirstButtonReturn else { return }
                try self.commit(checked)
                self.alert("You joined \(checked.teamName)",
                           "MeetMouse is unlocked on this Mac. Notes for your meetings from now on are shared with the team; change that in Settings, under Team.")
            } catch {
                self.alert("Couldn't join the team", error.localizedDescription)
            }
        }
    }

    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

// MARK: - Settings

/// The Team tab of Settings. Every instruction (website, thanks page,
/// alerts) says "Settings → Team", so it is a tab of its own.
struct TeamSettingsView: View {
    var body: some View {
        Form { TeamSettingsSection() }
            .formStyle(.grouped)
    }
}

/// One field per row: in a 460 pt form a labeled field that shares its row
/// with two buttons is left with almost no width to type in.
struct TeamSettingsSection: View {
    @State private var team = TeamSpace.shared
    @State private var memberName = TeamSpace.defaultMemberName
    @State private var teamName = ""
    @State private var inviteLink = ""
    @State private var teamCode = ""
    @State private var busy = false
    @State private var message: String?
    @State private var messageIsError = false
    @State private var confirmingLeave = false

    var body: some View {
        if let membership = team.membership {
            Section("Team") {
                LabeledContent("Team") { Text(membership.teamName) }
                if let count = membership.pendingRemovals?.count, count > 0 {
                    Text(team.removalsRejected
                         ? "The team page rejected this Mac’s access, so \(count) deleted meeting(s) are still there. Rejoin with a fresh invite link to remove them."
                         : "Waiting to remove \(count) deleted meeting(s) from the team page. MeetMouse retries automatically while you’re on this team.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Sharing as") { Text(membership.memberName) }
                Toggle("Share my meeting notes with the team automatically", isOn: Binding(
                    get: { team.membership?.sharesAutomatically ?? true },
                    set: { team.setAutoShare($0) }))
                HStack {
                    if let url = membership.pageURL {
                        ShareLink(item: url,
                                  subject: Text("Join \(membership.teamName) on MeetMouse"),
                                  message: Text("Join our MeetMouse team so our meeting notes land in one place. Open this link and click Open in MeetMouse (it also unlocks MeetMouse on your Mac):")) {
                            Label("Invite people…", systemImage: "person.badge.plus")
                        }
                    }
                    Button("Copy invite link") {
                        team.copyInviteLink()
                        show("Invite link copied. Send it only to your team.")
                    }
                }
                HStack {
                    Button("Open team page") {
                        if let url = membership.pageURL { NSWorkspace.shared.open(url) }
                    }
                    Spacer()
                    Button("Leave team…") { confirmingLeave = true }
                }
                .confirmationDialog("Leave \(membership.teamName)?", isPresented: $confirmingLeave,
                                    titleVisibility: .visible) {
                    Button("Leave team", role: .destructive) {
                        team.leave()
                        message = nil
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This Mac leaves the team. Notes you already shared stay on the team page; remove them from each meeting first if you want them gone. Joining again with the invite link brings your shared list back.")
                }
                statusLine
                Text("While this is on, notes for meetings you record from now on go to the team page as soon as they're written. Teammates get the notes (summary, topics, next steps), never the transcript or coaching. Take any meeting off the page from its Shared with team menu, and share older meetings with Share with team. Notes are encrypted on this Mac and stay on the team page for a year. Anyone with the invite link can read and add notes, and joining unlocks MeetMouse for them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Section("You") {
                TextField("Your name", text: $memberName, prompt: Text("Shown on notes you share"))
            }
            Section("Start a team") {
                if team.canCreateTeam {
                    // A prompt, because an empty field in a grouped form is
                    // invisible: the first customer saw a label, a greyed
                    // Create team button and nowhere to type.
                    TextField("Team name", text: $teamName, prompt: Text("Type a name, e.g. Acme Sales"))
                        .onSubmit { create() }
                    // Stays clickable with an empty name: create() then says
                    // what is missing instead of a button that does nothing.
                    Button("Create team") { create() }
                        .disabled(busy)
                    Text(FreeTier.shared.hasTeamLicense
                         ? "Your team license is on. Name the team and click Create team; the invite link is copied for you to send to your teammates."
                         : "Teams come with Sync. Name the team and click Create team; the invite link is copied for you to send to your teammates. Each teammate needs Sync to read the team's notes on the web.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button(SyncManager.shared.isOn ? "Renew Sync…" : "Turn on Sync…") {
                        UserDefaults.standard.set("sync", forKey: TeamSpace.settingsTabKey)
                    }
                    Text(SyncManager.shared.isOn
                         ? "Sync has lapsed on this account, and starting a team takes active Sync. Renew it in the Sync tab, then name your team here. Have a team license? Paste its code below."
                         : "Teams come with Sync ($5/month or $48/year). Turn on Sync, then name your team here. Have a team license? Paste its code below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Team code", text: $teamCode, prompt: Text("TEAM-XXXX-XXXX"))
                        .onSubmit { redeemTeamCode() }
                    Button("Unlock") { redeemTeamCode() }
                        .disabled(trimmed(teamCode).isEmpty)
                    Text("A team license starts a team without Sync. Teams that were already sharing notes before Sync get a free year of Sync for each teammate (Settings → Sync).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Join a team") {
                TextField("Invite link", text: $inviteLink, prompt: Text("Paste the link a teammate sent you"))
                    .onSubmit { join() }
                HStack {
                    Button("Join team") { join() }
                        .disabled(busy || trimmed(inviteLink).isEmpty || trimmed(memberName).isEmpty)
                    if busy { ProgressView().controlSize(.small) }
                }
                statusLine
                Text("A team gets one private page where everyone's shared meeting notes live. Teammates don't need a code: joining with the invite link unlocks MeetMouse on their Macs. Once on a team, notes for new meetings are shared automatically (you can turn that off).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var canCreate: Bool {
        !busy && !trimmed(teamName).isEmpty && !trimmed(memberName).isEmpty
    }

    @ViewBuilder
    private var statusLine: some View {
        if let message {
            Text(message)
                .font(.caption)
                .foregroundStyle(messageIsError ? .red : .secondary)
        }
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func show(_ text: String, isError: Bool = false) {
        message = text
        messageIsError = isError
    }

    private func redeemTeamCode() {
        guard !trimmed(teamCode).isEmpty else { return }
        if FreeTier.shared.unlock(code: teamCode), team.canCreateTeam {
            teamCode = ""
            show("Team license is on. Name your team and click Create team.")
        } else {
            show("That isn't a team code. It starts with TEAM- and is on the page you saw after paying (meetmouse.com/team-thanks).", isError: true)
        }
    }

    private func create() {
        guard canCreate else {
            if trimmed(teamName).isEmpty { show("Type a team name first.", isError: true) }
            else if trimmed(memberName).isEmpty { show("Type your name first.", isError: true) }
            return
        }
        busy = true
        message = nil
        Task {
            do {
                try await team.create(teamName: teamName, memberName: memberName)
                team.copyInviteLink()
                show("Team created and the invite link is copied. Paste it to your teammates, or click Invite people.")
                teamName = ""
            } catch {
                show(error.localizedDescription, isError: true)
            }
            busy = false
        }
    }

    private func join() {
        guard !busy, !trimmed(inviteLink).isEmpty else { return }
        busy = true
        message = nil
        Task {
            do {
                try await team.join(link: inviteLink, memberName: memberName)
                show("You're on the team. Notes for your meetings from now on are shared with it; turn that off above if you prefer.")
                inviteLink = ""
            } catch {
                show(error.localizedDescription, isError: true)
            }
            busy = false
        }
    }
}

// MARK: - Live meeting

/// "Private" on a meeting in progress: its notes stay off the team page
/// unless shared by hand later. Hidden unless this Mac shares automatically.
struct TeamPrivateToggle: View {
    @State private var team = TeamSpace.shared
    @AppStorage(TeamSpace.privateMeetingKey) private var isPrivate = false

    var body: some View {
        if let membership = team.membership, membership.sharesAutomatically {
            Toggle(isOn: $isPrivate) {
                Label(isPrivate ? "Private: not shared with \(membership.teamName)"
                                : "Notes will be shared with \(membership.teamName)",
                      systemImage: isPrivate ? "lock.fill" : "person.2")
                    .font(.caption)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help("Turn on to keep this meeting's notes off the team page. You can still share it later from the meeting.")
        }
    }
}

// MARK: - Meeting page

/// "Share with team" beside Share notes. Hidden when this Mac isn't on a
/// team. `payload` is nil when the meeting has no shareable AI notes yet.
struct TeamShareControl: View {
    let sessionURL: URL
    let payload: SharedNotePayload?

    @State private var team = TeamSpace.shared
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        if let membership = team.membership {
            Group {
                if team.isShared(sessionURL) {
                    Menu {
                        Button("Update team copy") { share() }
                        Button("Copy team invite link") { team.copyInviteLink() }
                        Button("Open team page") {
                            if let url = membership.pageURL { NSWorkspace.shared.open(url) }
                        }
                        Divider()
                        Button("Remove from team page", role: .destructive) { remove() }
                    } label: {
                        label(icon: "checkmark.circle", tint: Dorado.dollar, text: "Shared with team")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .fixedSize()
                } else if let due = team.shareDate(sessionURL) {
                    // Notes are written and waiting out the hold.
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        Menu {
                            Button("Keep private") { team.keepPrivate(sessionURL: sessionURL) }
                            Button("Share now") { share() }
                        } label: {
                            label(icon: "clock", tint: Dorado.grey500,
                                  text: Self.countdown(to: due, now: context.date))
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                    Button("Keep private") { team.keepPrivate(sessionURL: sessionURL) }
                } else if team.isPrivate(sessionURL) {
                    Menu {
                        Button("Share with team") { share() }
                    } label: {
                        label(icon: "lock", tint: Dorado.grey500, text: "Private")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .fixedSize()
                } else {
                    Button { share() } label: {
                        label(icon: "person.2", tint: Dorado.grey500, text: "Share with team")
                    }
                }
            }
            .buttonStyle(DoradoOutlineButtonStyle())
            .disabled(busy)
            .help("Put these notes on \(membership.teamName)'s team page. The transcript and coaching stay on this Mac.")
            .alert("Team sharing", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    static func countdown(to due: Date, now: Date) -> String {
        let minutes = Int((due.timeIntervalSince(now) / 60).rounded(.up))
        return minutes <= 1 ? "Shares with team in under a minute" : "Shares with team in \(minutes) min"
    }

    private func label(icon: String, tint: Color, text: String) -> some View {
        HStack(spacing: 7) {
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(tint)
            }
            Text(text)
        }
    }

    private func share() {
        guard let payload else {
            errorMessage = "This meeting has no AI notes yet. Generate them on the Notes tab (or click Share notes), then share with the team."
            return
        }
        busy = true
        Task {
            do { try await team.share(payload, sessionURL: sessionURL) }
            catch { errorMessage = error.localizedDescription }
            busy = false
        }
    }

    private func remove() {
        busy = true
        Task {
            do { try await team.unshare(sessionURL: sessionURL) }
            catch { errorMessage = error.localizedDescription }
            busy = false
        }
    }
}
