# Manual call matrix — run before any capture-adjacent release

CI cannot simulate FaceTime or iPhone-relayed calls, and capture failures
in this area are silent by design (silent buffers keep every watchdog
happy). This checklist is the coverage. It takes ~10 minutes with a
second phone. Run it on real hardware whenever a release touches
`AudioCaptureManager`, `MeetingDetectionService`, `MeetingDetector`, or
the silence/end logic — and record the date + build at the bottom.

Watch the log during every scenario:

```bash
tail -f /tmp/mc_debug.log | grep -E "Detect|Mic|Capture|Silence|Apple process"
```

## Scenarios

### 1. FaceTime call answered on the Mac
Calls taken on the Mac are UNCAPTURABLE, full stop: macOS hard-walls
the mic (digital zeros to every other client — AUHAL and VPIO both)
and SCK from call audio. Live-verified 2026-08-09 (decisions.md).
Expected behavior is the truth card, immediately:
- [ ] "Meeting detected" pill appears (labeled FaceTime), chirp plays
- [ ] Start coaching: orange card reads **"macOS blocks apps from
      hearing this call"** (iPhone-speakerphone / meeting-app guidance,
      NO "Open Settings" button); log: `[Capture] Apple call in progress`
- [ ] No fake transcript: nothing labeled "You"/"Them", talk-time does
      NOT climb while you talk
- [ ] Log shows periodic `all-zero ... rebuilding capture` lines (the
      zero-audio watchdog probing for the mic to come back)
- [ ] Hang up, keep the session running: capture recovers by itself
      within ~15s (watchdog rebuild lands on a live mic; room speech
      transcribes again)

### 2. iPhone cellular call answered ON the Mac (relay)
- [ ] Pill appears (FaceTime/Phone call label). If it does NOT, check the
      log for `Apple process holding mic (ignored): <id>` — that id
      belongs in `appleCallBundleIDs` (MeetingDetectionService); add it.
- [ ] Same truth card as scenario 1
- [ ] BONUS check: answer the same call on the iPhone instead, on
      speakerphone next to the Mac — session transcribes both sides via
      the room mic (this is the workaround the card recommends)

### 3. Call answered on the iPhone, Mac shows the call widget
This is the **uncapturable** case — the Mac has no audio path. Expected
behavior is honesty, not magic:
- [ ] Within ~3 minutes of a started session: orange card reads
      **"Can't hear this meeting"** with the iPhone/headset guidance —
      NOT "Meeting ended?"
- [ ] Log: `showing capture-gap warning`
- [ ] Session is NOT auto-stopped while the call is live

### 4. Handoff mid-call (iPhone → Mac)
- [ ] Start on the iPhone mid-session, hand off to the Mac
- [ ] Log shows mic recovery (`[Mic] Capture restarted` or pin lines),
      and transcription resumes within ~10s of the handoff
- [ ] Default input pinned away from the Continuity mic
      (`ccwd`/`ccwl`) — check the `[Mic]` lines

### 5. Call answered mid-session (Go Live first, then answer)
The mic zeros out the moment the call connects, with no config-change
notification — only the zero-audio watchdog catches it:
- [ ] Start a session, then answer a FaceTime call
- [ ] Within ~10s the log shows `all-zero ... rebuilding capture` and
      `Apple call grabbed the mic mid-session ... adopting call mode`
- [ ] Hang up: capture recovers, transcription resumes

### 5b. Far side lost mid-call: headset / output device change (2026-10-08 field report)
A Teams call on a headset lost the other person for 30 minutes with the
status still reading "Listening (you + them)". SCK delivers buffers
continuously while alive, so the new watchdog treats a quiet stream as dead.
- [ ] On a Zoom/Meet/Teams call with the other side talking, connect a
      Bluetooth headset (or switch output in Sound settings) mid-session
- [ ] Log: `Default output device changed → <name>`; "Them" text keeps
      arriving after the switch with NO restart line (SCK survives the
      switch). If a `no buffers for … rebuilding stream` line follows the
      switch instead, the watchdog has caught a real stall — note the
      headset model
- [ ] Lock the screen for 15s, unlock: log shows `System audio stream
      stopped` → `System audio restarted (stream stopped…)`; "Them" resumes
- [ ] Revoke Screen Recording mid-call: within ~20s the status reads
      "Can't hear the other side — reconnecting…"; re-grant and the log
      shows `System audio back — dual pipelines active again`

### 6. Speaker names on a three-person Meet call (2026-09-17 regression)
- [ ] Leave Anna in the last-used setup, then start via Go Live without
      submitting setup. On a call with two different remote guests, neither
      live partials nor new diarized slots should display Anna
- [ ] Name the first guest's numbered speaker. Before the second guest has
      spoken, unassigned live text still says Them; once both speak, their
      turns retain separate numbered/named labels
- [ ] Repeat with both guests confirmed in setup: saved voices may name
      their own turns, but unassigned text never borrows the first name
- [ ] Confirm a single guest in setup: provisional naming works, then
      suspends if a second remote voice is detected
- [ ] Rename both speakers, stop, and inspect the saved transcript and JSON:
      unknown-call participant metadata uses this call's named speakers,
      never the unconfirmed last-used guest
- [ ] Include overlapping speech before naming a speaker; verify their
      saved voice clip contains solo speech (or no profile saves when less
      than three seconds of solo speech is available)

### 7. Opt-in speaker snapshots (Zoom green/yellow and Google Meet blue outlines)
- [ ] With automatic speaker snapshots off (default), start a real meeting:
      no screenshot assistance runs until explicitly
      allowed. Open the consent sheet, cancel, and verify it remains off
- [ ] With one recognized meeting window, consent automatically names the app
      and window. With two calls, choose from the detected calls; unrelated
      windows appear only under "Choose from all windows"
- [ ] "Find the call I switch to…" gives five seconds to activate the desired
      call, then returns with it selected. An unrelated foreground browser
      window must not select a Meet call behind it. Cancel/dismiss stops discovery
- [ ] The standalone Google Meet app is recognized with a live `Google Meet -
      Meet - <code>` window; its home window is not offered as a call
- [ ] Allow the detected meeting window (or choose another call). Observe no focus changes, sounds,
      or window movement; macOS capture indicators remain available
- [ ] Two remote guests take sustained turns with visible name labels and
      active-speaker outlines. Up to six snapshots produce tentative matches;
      verify each proposed name against the actual speaker before confirming
- [ ] Dismiss a match: it stays dismissed. Confirm a match: only that voice is
      renamed, with the existing voice-profile behavior
- [ ] Chat/sidebar names, multiple highlighted tiles, missing names, and
      overlapping voices do not produce confident automatic renames
- [ ] Minimize/close the selected window or switch a browser tab to a different
      title: capture stops without switching to another window or the desktop
- [ ] Stop assistance mid-run; stop the meeting; force mic-only fallback:
      each cancels pending capture and removes unconfirmed visual matches
- [ ] Enable automatic speaker snapshots in General settings or the consent sheet.
      Next meeting starts snapshots of one recognized window without a new prompt;
      two/no recognized windows require manual selection. Disable the setting and
      verify the next meeting takes no snapshots until explicitly allowed
- [ ] Stop while “Finding your meeting window” is visible: delayed discovery must
      not start capture. New meetings and mic-only fallback also cancel discovery
- [ ] Restarting assistance in the same meeting never exceeds six total requests
- [ ] When a name suggestion appears, a Yes/No card shows beside the talk bubble
      with the call in front. One click on Yes names the speaker without
      activating MeetMouse or moving the call; No dismisses it. Check floating
      and docked bubbles. A closed overlay stays closed. With two suggestions
      queued, double-clicking Yes or No answers only the first and doesn't open
      MeetMouse; double-clicking the bubble with no card up still opens it
- [ ] Zoom Settings → Meetings & webinars → Keep participant names visible is
      enabled before starting snapshots. Verify visible labels are actually read
      and yield a correct suggestion; the setting alone is not a passing test
- [ ] Google Meet in a supported browser, with the meeting tab active and visible:
      two remote guests take sustained turns. Blue outlined tiles with visible
      names produce correct suggestions after repeated voice-aligned samples.
      A highlighted "You" tile, multiple outlines (including paired interpreter
      tiles), missing names, and a blue frame outside a tile produce no match
- [ ] No names after all six attempts: feedback explains that visible names are
      needed next meeting and that the user can name a transcript speaker now.
      It does not imply that changing visibility will restart snapshots
- [ ] One-on-one Zoom call, remote guest shares their screen (filmstrip, no
      outline). With "Your name on calls" set in General settings, the live
      transcript offers "Them 1 may be <guest>" after two snapshots; with the
      name empty (or not matching your Zoom label) it offers nothing. A shared
      page showing other names never becomes the suggestion. A third guest
      joining (visible tile or second voice) withdraws it
- [ ] With cloud AI selected, verify no images or raw OCR enter provider
      requests or saved files. Confirmed speaker names are ordinary transcript
      text and follow the existing cloud-text consent

### 8. Built-in speakers vs headphones (Oct 2026 field reports: far side labeled "You")
- [ ] MacBook, no headphones, Zoom/Meet call with one remote person: within
      ~5 s of Go Live the live view shows the one-line "On a call through your
      Mac's speakers" headphones tip; `/tmp/mc_debug.log` has
      `[Capture] Output route: built-in speakers`
- [ ] Mute yourself in the meeting app and let the other side talk for a
      minute: record how many of their lines land in "You" (baseline for the
      bleed gate / echo filter follow-up)
- [ ] Plug wired headphones into the jack mid-call: the tip disappears within
      ~3 s. Unplug: it returns. Connect AirPods: it disappears
- [ ] Dismiss with the x: it stays hidden for the rest of the meeting, and
      shows again in the next meeting on speakers
- [ ] Start with AirPods connected: no tip at any point
- [ ] Apple Silicon MacBook: plug wired headphones in (they appear as a
      separate "External Headphones" output): no tip
- [ ] Mic-only session (Screen Recording off): no tip

### 9. Speaker bleed is silenced before transcription (2026-12-02)

Dual-channel call (Meet or Zoom), Parakeet engine, Mac speakers at normal
volume, no headphones. Let the guest talk alone for 20 seconds first.

- [ ] `/tmp/mc_debug.log` (or the app log) shows `[Bleed] Mic hears the system
      audio (delay N ms, correlation 0.x)` within about 10 seconds of the guest
      talking. No such line: the suppressor never engaged; note the route and
      devices.
- [ ] While the guest talks and you stay silent, no "You" lines appear.
- [ ] Talk alone: your lines are complete, and appear about half a second later
      than before.
- [ ] Say a short sentence over the guest: it should still appear under "You".
      With the volume at maximum, part of it may be missing (known cost).
- [ ] Plug in headphones mid-call: the log shows `[Bleed] Mic no longer hears
      the system audio` within about 10 seconds, and your lines are unaffected.
- [ ] After Stop the log's `[Bleed] Session total` line gives seconds judged
      and seconds silenced; `[VM] Stop-time transcript pass` appears if any
      echoed words were removed from the saved transcript.
- [ ] Kill switch if a call goes wrong:
      `defaults write com.coach.MeetingCoach bleedSuppressor -bool NO`.

## Record of runs

| Date | Build | Scenarios passed | Notes |
|------|-------|------------------|-------|
| —    | —     | —                | first run pending |
