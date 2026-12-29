# Decisions log

Why choices were made — append-only, newest last. One short entry per
decision: what was decided and the reason that would otherwise be lost.
Agents: append here when a non-obvious choice is made (or reversed);
never rewrite old entries — supersede them with a new one.

## 2026-07-20 — Zero-config pivot
Repositioned as a live Granola alternative: transcript + ambient stats
primary, default nudges cut ~20→5, config behind an Advanced disclosure.
Why: nudge volume read as nagging in real use; transcript value landed
immediately with zero setup.

## 2026-07-28 — Speaker names are never auto-applied
LLM name suggestions require a one-tap confirm. Why: a wrong name gets
saved with a voice profile and poisons every future session's enrollment.

## 2026-07-28 — Voice profiles stored at 16kHz
Audio is FIR-decimated 48k→16k at the capture boundary. Why: the LS-EEND
model runs at 16kHz natively, so higher rates only cost memory (3×) and
internal resampling — verified zero quality loss (voice band unity gain,
aliasing −52dB).

## 2026-07-29 — Referral codes are one shared code, counted locally
`coachfree` on AppSumo, 3 invites tracked on-device, never enforced.
Why: no backend exists (local-first constraint); scarcity drives sharing
but blocking generosity would be user-hostile. Unique per-user codes need
an API — revisit only if attribution becomes worth running a service.

## 2026-07-30 — End-of-meeting veto is capped at 45s (dual mode only)
Room speech used to veto the auto-stop forever — a TV near the mic kept a
session recording (and transcribing the TV) a minute past the call,
because the junk speech itself blocked every stop (Nick's 2026-07-29
report). MeetingEndArbiter now stops after 45s of sustained end evidence
regardless of mic-side speech. Mic-only sessions keep the unlimited veto:
they have no Screen Recording, so no window evidence corroborates the
end, and a muted participant listening via speakers→mic would be cut off.
45s = 2× the longest post-release goodbye observed before the veto
existed.

## 2026-07-30 — Transcripts save as coalesced turns, not raw utterances
The far side commits in 1-3 word fragments (real-call corpus: median 4
words, 40% of Them lines ≤3 words), so saved files were unreadable next
to Granola's export even though the PANE coalesces. saveSession and the
LLM-review prompt now run TurnBuilder over the utterance record (fixed
corpus: median 26 words, 5% tiny lines, word accuracy unchanged). Raw
utterances still drive signals and diarization — only the human/LLM-facing
renders changed.

## 2026-07-30 — Parakeet commits are sentence-aware
A silence gap only commits the window when the partial ends in terminal
punctuation; otherwise the window holds up to 3× the gap (window cap
still bounds it). Why: meeting apps noise-gate the remote stream
mid-thought, and committing on those gaps produced context-free 1-3 word
transcriptions ("rived" for "riveted"). Parakeet punctuates reliably, so
a missing terminator is strong mid-sentence evidence. Partials stream to
the UI regardless — only commit timing changed.

## 2026-07-30 — Ship scorecard on every push and release, informational
Noah wants the benchmark comparison IN FRONT of him before anything
ships, every time. bench/scorecard.py renders one report — transcription
accuracy + Them turn shape per committed corpus (vs bench/asr-history
.jsonl) and nudge quality (vs bench/history.jsonl) — printed by push-gate
stage 4 (which records fresh ASR scores) and rendered into the CI gate's
job summary on every release run. Kept informational (WARN, not block):
real-session numbers move for non-code reasons, and the existing stage-4
philosophy already settled that; the point is visibility, not automation.
Fragmentation (median words/line, % tiny lines) was added to the recorded
schema so the 2026-07-29 regression class shows up as a trend, not an
anecdote.

## 2026-07-30 — Vocabulary fixes are a post-ASR dictionary, not model work
Parakeet takes no contextual hints, so known-term garbles ("app sumo",
"Tidy Khắc Việt", "epsom") are repaired by VocabularyNormalizer after
transcription; SFSpeech gets the same terms as contextualStrings. One
user-editable list (Advanced → Vocabulary) drives both. Built-in defaults
carry only observed garbles narrow enough that ordinary English never
matches — "utc" → UGC was explicitly rejected (real timezone, said in
real meetings); users who want it add `UGC = utc` themselves. Vietnamese
diacritics fold to ASCII only for words carrying Vietnamese-specific
codepoints — Western names (Mbappé, Dembélé) pass through untouched.

## 2026-07-30 — Gate streamlined by cutting ritual, not tests
Noah asked whether the push pipeline had grown too heavy. Answer: the
suites stay (each blocking suite is sub-minute or guards transcription
quality — the product); the ritual goes. Three changes: docs/markdown-
only pushes short-circuit to the changelog check (site pages and
redemption-code batches were paying ~4 min of build+audio for files no
code touches); stage 1 runs xcodegen itself (kills the stale-.xcodeproj
failure class); stage 4 auto-commits its benchmark records (the manual
"Gate benchmark record" commit is gone — records ride along with the
next push). Balance principle going forward: new checks join existing
suites rather than becoming new ones; no new recorded metrics unless
they would change a ship decision.

## 2026-07-30 — Transcript words are click-to-fix via invisible links
Noah's ask: click the misheard word itself, don't retype it. SwiftUI's
Text can't report which word was clicked, so every word carries an
mcfix:// link styled as plain text and an OpenURLAction routes the click
to the fix popover with the word pre-filled (focus jumps to "should be").
Chosen over per-word subviews (hundreds of turns × dozens of words would
wreck the pane's rendering budget) and over NSTextView rows (heavyweight,
sizing quirks). Right-click stays for multi-word phrases. Vocabulary
management moved from the sidebar Advanced list to Settings → General —
it's set-and-forget, not per-call.

## 2026-07-30 — Synthetic hard-conversation ASR fixture is a trend, not a gate
`tests/asr/hard.sh` runs a ~2-min scripted two-speaker stress case
(tight handoffs, backchannels, proper nouns, numbers, 155–210 wpm) and
appends WER to `bench/asr-history.jsonl` (corpus `synthetic-hard`).
Why non-blocking: unlike the conv/silence/cut/long gates it is built to
be hard, so its absolute WER is meaningless — only movement across
commits matters. Same generated audio every run means any movement is
the code, unlike the real-meeting corpus where Zoom's own errors and new
meetings confound the number.

## 2026-08-03 — Launch at login: default on, register release builds only
Noah's ask: the app should be running again after a restart. Toggle in
Settings → General → Startup, backed by SMAppService.mainApp; default
on, applied once when the pref is first unset (existing users get it on
their first launch after updating), then only on explicit toggle — never
re-applied every launch, so turning the item off in System Settings →
Login Items is respected instead of fought. Registration is compiled out
of Debug builds: dev and installed app share bundle ID + UserDefaults,
so a dev build registering itself would point the login item at the
Debug build path and hijack the installed app's registration.

## 2026-08-04 — Model downloads start at launch, sequential, Parakeet first
Noah: "do what's best for the person" — both models now download with zero
clicks. Kick-off lives in the menu bar label's onAppear (the only
always-alive view, so login/menu-bar-only launches fetch too). Sequential
on purpose: Parakeet (~600 MB) is the core product — transcription IS the
first-session value, the LLM only upgrades nudges which have a
deterministic fallback — and parallel multi-GB pulls halve each other's
bandwidth. If Parakeet fails, the LLM pull is skipped that launch (a link
that can't do 600 MB can't do 6.6 GB); a successful Retry still chains it.

## 2026-08-04 — Auto-LLM pull: attempted-flag set at pull start only
The once-only `autoModelPullAttempted` flag is written the moment a pull
genuinely starts, not when the attempt is evaluated. An engine that can't
come up (dev build without the vendored runtime) logs and retries next
launch — that's not a user decision. A user Cancel after a real start is
one, and is never re-fought. Low-disk (<12 GB free) also defers without
setting the flag.

## 2026-08-04 — Referral prompt moved to the 2nd meeting
First-meeting ask landed mid-first-impression (Noah). New
`referralCompletedMeetingCount` increments on real non-empty sessions;
the sheet fires at >= 2, still once ever. The legacy Bool key
(`referralFirstSessionPromptShown`) stays as the shown-gate — it also
grandfathers everyone who already saw the prompt under the old rule. The
counter seeds itself from saved session files on first read so existing
users' history counts.

## 2026-08-04 — Granola import: meeting-date filenames + header dedupe marker
Imported sessions are ordinary session_yyyy-MM-dd_HH-mm.md files stamped
with the meeting's ORIGINAL date — the filename is the only date the
dashboard/search parsers read, so imports sort into history correctly with
zero parser changes. Filename collisions bump forward one minute (a suffix
would make the file invisible to the parsers). Dedupe is an
`**Imported-From:** granola:<id>` header line (ignored by every parser);
re-import skips matching ids. Notes bodies are sanitized (checkboxes
`- [ ]` → `- ☐`, `## ` headings demoted) so task lists can't parse as
transcript lines and a "Nudges" heading can't trip the nudge counter.
Docs with no resolvable date are skipped and counted — a wrong date in a
date-keyed archive is worse than absence. Granola v6+ encrypts the cache:
that surfaces as a clear error plus a file-import fallback for Granola
exports.

## 2026-08-04 — Demo demoted from empty-state centerpiece to footer link
Noah: demo-as-centerpiece was "kind of confusing" as onboarding. The empty
main pane is now a live checklist (permissions with grant buttons, both
model downloads with real progress, "join a meeting", privacy line);
the demo survives as a caption link. The first-launch WelcomeSheet keeps
the demo as the aha moment — only the persistent empty state changed.

## 2026-08-04 — Granola import is CSV-only
Noah's call while live-testing the onboarding branch: one button, one
format. The cache-scrape path (cache-v3.json) and the markdown-file
fallback are gone — the user enables data export in Granola and picks the
CSV here. Rationale: newer Granola encrypts the cache anyway (the primary
path was already dead on current installs, surfacing as the red error in
testing), and two buttons + a fallback that appears after a failure is
onboarding noise. Columns are matched by name, not position (Granola owns
the format); dedupe markers stay `granola:<id>` so pre-CSV imports don't
duplicate; id-less rows fall back to `granola-csv:<title>@<iso-date>`.

## 2026-08-04 — Coach rail can never be narrower than a nudge card
The live-session right rail clipped ALL its content on both sides at
narrow widths (Noah hit it on first branch test). Cause: NudgeCardView's
badge row uses .fixedSize() so the card's minimum width (~315pt with the
timestamp gutter) exceeded the rail's 200pt minWidth — SwiftUI centers
the overflowing ScrollView content, clipping every card in the rail,
review included. Fix: rail minWidth 200 → 280 (the card's real floor) and
the scope hint ("· last 5 min") may truncate; the type badge keeps its
never-fold guarantee.

## 2026-08-04 — How to simulate a "new user" for onboarding tests
Faking $HOME does NOT work on this macOS: UserDefaults (cfprefsd),
homeDirectoryForCurrentUser, AND urls(for:.applicationSupportDirectory)
all resolve the real account home and ignore the env var (verified
empirically — three separate leaks found this way). Working recipe:
argument-domain defaults overrides at launch (`-hasSeenDemo NO
-autoModelPullAttempted NO -sessionFolderPath <empty dir>`), rename the
real model stores aside (`FluidAudio/Models`,
`MeetingCoach/ollama/manifests` → `.pretest`), and run a scratch
`ollama serve` (the installed bundle's binary) with OLLAMA_MODELS at an
empty dir so the app adopts an engine with zero models. TCC rows
(mic/Screen Recording) cannot be faked per-launch — they're keyed to the
bundle. Restore = rename back, kill scratch engine.

## 2026-08-04 — Row bindings in editable lists are id-keyed, never positional
A user crash report (0.10.1, `Array._checkSubscript` via
`Binding.subscript.getter` under `SystemTextField`) exposed that the
element bindings `ForEach($array)` vends read `array[index]` positionally
on every access: delete a row while one of its TextFields has a pending
edit and the next layout pass indexes past the end — hard crash. All three
editable-row lists (pre-call participants, custom rubric rows, Settings
vocabulary) now go through `Binding.safeElement(_:)`
(Views/SafeElementBinding.swift), which resolves the element by id — reads
of a deleted row return its last value, writes no-op. The vocabulary
screen was the likeliest crash site: its `.onChange(of: vocabularyText)`
sync rebuilds `vocabEntries` wholesale and `parseVocab` drops
term-less rows, so the transcript fix-flow writing to the same store could
shrink the array mid-edit with no user action. `builtinRows` keeps plain
bindings — that list never shrinks. Rule: any ForEach whose array can
shrink while a row control is focused must use id-keyed bindings.

## 2026-08-04 — Vocabulary saves get visible feedback
Vocab rows persist on every keystroke but did so silently, and rows
missing "Corrected to…" are silently skipped by serialization — Noah
couldn't tell whether an added term saved at all. The section now shows a
transient green "Saved" label when an edit actually reaches storage, and
an orange "Fill in 'Corrected to…' to save the row" hint when a row won't
serialize. Matches the RubricBuilder footer's existing green-checkmark
saved idiom.

## 2026-08-04 — Verify on CI's toolchain before tagging (Xcode gap)
The v0.11.1 release failed twice at the tag: CI pins Xcode 16.2
(Swift 6 strict concurrency on the macOS 15.2 SDK) while local Macs run
Xcode 17 (macOS 26 SDK, View fully @MainActor) — code can build clean
locally and still fail the release gate. Lesson applied: `Binding`
get/set closures formed in nonisolated helpers need Sendable captures on
the old SDK (fix: @MainActor on the helper), and hand-rolled `Task {}` in
nonisolated View methods breaks the same way (prefer `.task(id:)`).
Process rule: after any Swift change that touches concurrency or new
helpers, dispatch "Test Gate" on main (workflow_dispatch) and wait for
green BEFORE pushing the tag — a failed release run means deleting and
re-pushing the tag. The gate's failure output now shows real `error:`
lines and uploads build.log as an artifact.

## 2026-08-04 — Dorado redesign: deviations from the design handoff
Built option 2a pixel-close, with five deliberate deviations: SF Symbols
instead of Font Awesome (README allowed the codebase's icon set); the
0.11.0 onboarding checklist stays as the zero-sessions state (a shipped
feature beats the spec's "single centered line"); light-only appearance
forced (the design has no dark variant — revisit if users complain);
live/post-session rail controls reuse the proven LiveSection because the
handoff explicitly left the live state undesigned ("ask before
inventing"); and — per Noah's review — home is the restyled Your
Progress dashboard, not an auto-opened session (the handoff killed the
stats pane, Noah wants it as "the main thing"). Fonts are bundled TTFs
registered via ATSApplicationFontsPath with a folder-type resource
reference — flat resource files silently never register.

## 2026-08-04 — CSV parsing in Swift: CRLF is ONE Character
Granola's export terminates its header with CRLF and body rows with LF.
Swift's Character is a grapheme cluster, so "\r\n" matches neither a
"\r" nor a "\n" switch case — the hand-rolled CSV parser glued the whole
file into one row and the importer rejected real exports as "not a
Granola CSV". Any future character-wise text scanning needs an explicit
"\r\n" case (see GranolaImporter.parseCSV). Locked by tests/granola.

## 2026-08-05 — Meeting reviews are chief-of-staff notes, not recaps
Noah compared the review card to a colleague's hand-written Slack notes and
called it useless. Root causes and the calls made: (1) selectedModel can
point at a model that never finished downloading — every LLM feature
silently degraded; LLM calls now go through settings.effectiveModel
(selection if installed, else first installed). (2) The review prompt now
demands headline-first TL;DR, takeaways with specifics, and
"Owner — action — deadline" steps, explicitly BANS coach-mode outside the
one focus line (gemma4:e4b otherwise lectures about talk time), and
carries an inline example — the single thing that makes a 4B model hold
the section shape. (3) MeetingReview.parse tolerates renamed headers and
drops preambles rather than fighting the model. (4) Transcript budget
8K → 24K chars — the old cap amputated the middle where decisions live.
Ceiling note: reviews only know what was SAID; the next level is feeding
pre-call context + prior sessions with the same person.

## 2026-08-05 — Dark palette is invented, tokens are dynamic pairs
The design handoff only drew light. Dark mode = same hierarchy on
near-black (#1E2126 surface), accents unchanged except Bolt lightened
(#5B9BFF) for contrast; every Dorado token is a light/dark NSColor pair
resolved at draw time. The app follows the system (forced-light removed).

## 2026-08-05 — Check core.hooksPath before trusting "gate green"
The local push gate never ran this session: core.hooksPath was unset on
this clone (likely lost in a re-clone/sync), so pushes skipped the gate
silently and CI's release gate caught a broken test stub instead. The
ASR suites don't run on CI at all — so a bad transcription change could
have shipped. Rule: verify `git config core.hooksPath` returns
scripts/githooks at the start of any session that will push.

## 2026-08-05 — RAM-aware models: one fit formula, hide (don't disable), warm at launch

A model "fits" when weights + ~1.5 GB (KV/runner) stay within ~70% of
unified memory (`ModelMemory` in OllamaClient.swift); every catalog
`minRAMGB` was derived from that same formula, and non-catalog installed
models use it directly on their on-disk size. Chosen because the failure
mode of "almost fits" is not an error but a whole-machine swap freeze —
so the line is drawn with meeting headroom (Zoom + browser + Parakeet),
not at bare load-ability. Catalog models that don't fit are *hidden*
(Noah's call) rather than shown-disabled, with a one-line footnote so
the shorter list is explainable. Default is RAM-tiered: qwen3.5:9b only
on 32 GB+, qwen3.5:4b otherwise. effectiveModel now also skips
installed-but-oversized selections (largest fitting model wins) with an
orange banner instead of a silent swap-storm. The model preloads at app
launch via /api/generate keep_alive=2h (re-warmed at session start and
after downloads): mmap'd weights are file-backed and reclaimable, so
residency is cheap, and load time moves off minute-one of a call — the
worst possible moment. Warm-up doubles as the memory preflight: Ollama's
own OOM message is surfaced in Settings instead of discovered mid-call.

## 2026-08-05 — Deleted the code behind the hidden entry points (rubric builder, transcript-drop)

Commit f336099 (2026-07-24, "transcript upload and Coaching Style entry
points hidden") removed the UI doors but left ~1,100 lines shipping
unreachable: CoachingStyleSection → RubricBuilderView +
RubricBuilderViewModel, and TranscriptSection → SimulationTimelineView +
SimulationViewModel + CoachingCall (loadTranscript had its only call
site inside the dead section; no onDrop existed anywhere). Deleted all
of it rather than leaving "maybe later" code: three releases shipped
without the doors and nobody missed them, and git history is the
archive — `git log -S CoachingStyleSection` finds everything if a
rubric-builder v2 ever returns. The rubric *system* (YAML, active.yaml,
round-trip, migration) is untouched; only the builder UI died.
FeedbackSection (Coaching Notes) kept its feature but now owns
feedbackText/feedbackSaved as @State instead of borrowing the dead
SimulationViewModel. Also dropped: three zero-reference funcs
(splitWords, VoiceProfileStore.allNames, Dorado.sectionLabel) and the
empty coach//overlay/ placeholder dirs from the original PLAN phases.

## 2026-08-06 — Mic capture survives input-device changes (notification + watchdog, restart forever)

Noah handed a live phone call to his Mac mid-session ("From Your
iPhone") and MeetingCoach kept saying "Listening" while transcribing
nothing: AVAudioEngine stops permanently when the default input device
changes (`AVAudioEngineConfigurationChange`), and nothing restarted it.
Recovery is two-layered on purpose: the notification is the documented
signal, but a 3s watchdog on buffer arrival backstops it — a running
engine delivers buffers continuously (silence included), so a quiet tap
is proof of death even if the notification never fires. Restart builds
a fresh engine rather than reusing the stopped one (the input node's
format/device binding is stale) and retries forever with capped backoff
instead of giving up: a call handoff can hold the mic for several
seconds, and "comes back whenever a device does" beats a dead session.
The pipelines are deliberately NOT restarted — Parakeet resamples per
buffer and SFSpeech reads each buffer's format, so transcript state
survives the swap; the mic-only diarizer gets the dead gap backfilled
with silence because its clock is fed-audio-relative. stop() tears the
mic down inside the restart queue so an in-flight recovery can't
resurrect the engine after the session ends.

## 2026-08-05 — Continuity call handoff: pin the built-in mic, ignore self-inflicted config changes

The 0.15.0 device-change recovery rebuilt capture on "the new device" —
but a phone call handed to the Mac makes the iPhone's Continuity mic
(transport 'ccwd'/'ccwl') the system DEFAULT input, and that device
delivers silent buffers to every app but the call. Rebuilding onto it
is indistinguishable from working (buffers flow, watchdog happy,
"Listening" shown) while transcribing nothing — Noah's 2026-08-05
report. Fix: when the default input is a Continuity capture device,
pin the AUHAL to the Mac's built-in mic (kAudioOutputUnitProperty_
CurrentDevice), pre-start plus a post-start read-back re-assert
(start() can silently undo a pre-start pin). Hard-won detail: pinning
away from the default makes AVAudioEngine post a config change for
ITSELF — rebuilding on that notification spiraled into a rebuild storm
(~10/s). The notification handler now ignores config changes while the
engine is still running on the chosen device; genuinely dead capture is
still caught (isRunning false, or the 5s buffer watchdog). We do NOT
change the system default input back — a user may have deliberately
chosen the iPhone mic for another app (Continuity Camera), and the
call itself may be using it. Also: mclog now reopens its file handle
when /tmp/mc_debug.log vanishes — a deleted log left long-running apps
writing to the unlinked inode, which is why today's live bug report
had no log evidence.

## 2026-08-06 — LLM memory: warm around meetings, not at launch; smallest-sufficient model, not largest

Field data (Noah, 32 GB Mac, live call): llama-server 7.19 GB resident,
app 16.4% CPU, and the 60s semantic heartbeat made 62 LLM passes over a
72-min call with every one returning zero calls. Three reversals/fixes:

1. **Warm-on-detect replaces warm-at-launch** (reverses part of
   2026-08-05). The launch warm-up's justification ("mmap'd weights are
   file-backed and reclaimable, so residency is cheap") missed that KV
   cache + compute buffers are dirty anonymous memory macOS cannot
   reclaim — multi-GB pinned for 2h on a Mac not in any meeting. The
   original problem (model load at minute one of a call = freeze) stays
   solved: the meeting-detection pill fires the warm-up, so the model is
   resident before the user even clicks Start. startLive re-warms as a
   no-op backstop (hand-started sessions, engine restarts). After the
   post-call review the model is explicitly unloaded (keep_alive 0,
   guarded by /api/ps so an unloaded model is never loaded just to
   unload it); app quit evicts models from an adopted system engine too
   (stop() previously no-op'd there, leaving 7 GB pinned after quit).

2. **effectiveModel fallback prefers the RAM-tiered recommendation,
   then the smallest fitting install** (was: largest fitting). The
   "largest that fits" rule silently overrode recommendedCatalogModel's
   whole point — a 24 GB Mac with gemma4:e4b (9.6 GB) lying around ran
   it instead of the intended qwen3.5:4b (3.4 GB). An explicit
   user selection that fits is still always honored.

3. **KV memory is now configured, not defaulted.** Spawned engine gets
   OLLAMA_NUM_PARALLEL=1 (the app is strictly one-request-at-a-time; the
   auto default allocates KV per slot), OLLAMA_MAX_LOADED_MODELS=1,
   OLLAMA_FLASH_ATTENTION=1 + OLLAMA_KV_CACHE_TYPE=q8_0 (~halves KV).
   In-call clients (SemanticCoach, SpeakerNameInference) request
   num_ctx 4096 — their prompt is a 180s window — while the post-call
   review keeps 8192 for long transcripts; the one runner respawn this
   causes lands post-call, when it's harmless. preload() now sends the
   same options as generation: a mismatched num_ctx made Ollama respawn
   the runner on the first real call, double-paying the load the
   warm-up existed to save. Generation requests carry keep_alive
   explicitly (10m) — they used to silently reset the server default
   (5m), making actual residency an accident of whichever request came
   last.

CPU (same batch): heartbeat gates on conversation change (skip when <3
new utterances since last pass; empty passes stretch the interval
60→90→120s, any fired nudge snaps back to 60 — worst case one stretched
beat of extra latency on a signal that stays in the 180s window);
Parakeet partial refresh throttles on long windows (every 2nd tick >12s,
3rd >22s — commit checks still run every tick, so transcript/test-visible
commit timing is unchanged); RMS loops moved to vDSP; mclog's NSLog is
DEBUG-only and off the calling thread (it was a synchronous
unified-logging round-trip per utterance on audio-adjacent threads).
Deferred, evidence-gathered but not done: FluidAudio streaming decoder
(fresh TdtDecoderState per pass re-transcribes the whole window today),
incremental applyDiarization/turn rebuild, SCK audio-only capture,
event-driven idle meeting detection (2s CoreAudio poll), coalescing the
per-utterance + 5s signal evaluations. corespeechd CPU during Noah's
call was NOT MeetingCoach (session log shows pure Parakeet) — likely
Live Captions or the meeting app's own captions.

## 2026-08-06 — Apple calls become first-class meetings; silence warning stops blaming the room

Customer report + Noah repro (relayed iPhone call, "From Your iPhone"):
no detection pill, one utterance, then "Meeting ended? No speech
detected" while 30+ minutes of call went untranscribed. Root causes and
choices:

1. **The com.apple.* mic-holder filter was hiding every phone call.**
   The filter exists so Siri/dictation/Voice Memos never look like
   meetings — correct — but FaceTime and iPhone-relayed cellular calls
   are also com.apple.*. Fix: a narrow allowlist (FaceTime, Phone,
   avconferenced, callservicesd) through the filter, same IDs added to
   meetingBundlePrefixes. The exact mic-holding process for relayed
   calls varies by macOS version and could not be verified live (Noah's
   call kept its audio on the iPhone — no Mac process ever held call
   audio, confirmed via CoreAudio process-object probe during the call),
   so detection also logs each unrecognized Apple mic holder once per
   run: the field names the daemon for us. Daemons can't false-positive
   the pre-14.4 fallback (NSWorkspace.runningApplications never lists
   them). FaceTime call windows (owner "FaceTime", title ≠ "FaceTime")
   count as meeting-window evidence and title the session with the
   caller's name.

2. **A call answered on the iPhone is UNFIXABLE capture** — the Mac has
   no audio path (probe: default input/output stayed iMac mic/speakers,
   zero call processes doing audio IO). The only correct behavior is
   honesty: the 3-minute silence card now distinguishes "transcript
   flowed then stopped" (Meeting ended?) from "transcript never started"
   (≤3 utterances → "Can't hear this meeting — call audio may be on
   your iPhone or headset; take it on this Mac or speakerphone").
   Threshold is utterance count, not audio energy: faint across-the-desk
   speech still commits occasional fragments, so energy alone can't
   separate the cases.

3. **Bleed gate required a loud speaker to justify a drop.** The gate
   dropped any mic utterance after 3s of mic quiet — but bleed is by
   definition speaker leakage; with the system channel silent for 6s+
   there is nothing to leak, and the drop was deleting real-but-faint
   near speech (the across-the-desk call case). Now: drop only when the
   system side was recently loud (new lastLoudSystemAt, floor 0.002).

4. **Mid-session SCK death now flips micOnly.** stream(didStopWithError)
   only emitted a status string; isMicOnly stayed false, so the arbiter
   kept the dual-mode 45s end cap (losing mic-only's unlimited veto) and
   echo suppression kept filtering against a dead channel. New
   onSystemAudioLost callback sets session.micOnly = true.

Also confirmed in the same probe: corespeechd CPU belongs to
com.apple.CoreSpeech holding the mic system-wide (Siri/Live Captions),
not to MeetingCoach.

## 2026-08-06 — Session titles from the review LLM; machine titles are the only ones it may replace

The word-frequency titler can only see which words recur, not what was
decided — it titled today's team meeting after the person being FIRED
("Steinberg · flow & email"). The post-call review already reads the
whole meeting, so it now leads with a TITLE: section (format verified
against qwen3.5:9b on a real transcript before shipping) and the app
adopts it. The precedence trick: there is no provenance recorded for
titles, but machine titles are REPRODUCIBLE — if the current header
title equals what TranscriptSearch.suggestedTitle would produce for the
same content, the sidebar heuristic wrote it and upgrading loses
nothing; anything else (user rename, window/caller title, pre-call
person·subject, the bare-Title cleared sentinel) was chosen by a human
or a real meeting name and always wins. This also resolves the race
where the sidebar writes its heuristic title seconds after save, long
before the LLM review finishes.

Operational, learned twice now (v0.15.0, v0.17.0): pushing a tag does
NOT trigger the Release workflow on this repo — the tag arrives but no
run is created. Ship via Actions → Release → Run workflow (version
input attaches to the existing tag). Root cause still unknown.
[CORRECTED 2026-08-09 — this was a myth; see the autopsy below.]

## 2026-08-09 — Tag-push "doesn't trigger releases" was a myth

Autopsy from GitHub's own records (run list + events feed): every tag
ever pushed from a normal user credential triggered the Release
workflow — v0.8.0 through v0.14.0, AND v0.15.0 (push-triggered run at
20:48Z on Aug 5, right after the lesson was first "learned"), AND
v0.16.0 (pushed the day the lesson was re-recorded). The two "failures"
were something else entirely:

- v0.15.0: the tag was pushed from a REMOTE Claude session whose
  credentials 403'd — the tag never reached GitHub, so of course no run
  appeared. Once pushed from a real machine, it triggered normally.
- v0.17.0: no tag was ever pushed (events feed shows zero tag-push
  events that day). Believing the v0.15.0 lore, the operator went
  straight to workflow_dispatch — and that run CREATES the tag itself
  via action-gh-release using GITHUB_TOKEN, which GitHub deliberately
  exempts from triggering further workflows (recursion guard). The
  absence of a push-run was the system working as designed.

The real rule: `git tag vX.Y.Z && git push origin vX.Y.Z` from a
machine with user credentials works and is the primary path (AGENTS.md
was right all along). workflow_dispatch is the fallback for remote
sessions that can't push tags. Nothing to fix in the workflow.

## 2026-08-09 — Apple calls: SCK cannot hear call audio → mic-only

Field reports twice in two days (Noah's FaceTime; a user's email:
"it said I talked 100% of the time, but I talked the least"): on a
FaceTime call taken on the Mac, the far side never transcribes. Root
cause: macOS renders FaceTime/Phone audio through the privacy-protected
call path (avconferenced) that ScreenCaptureKit cannot capture — the
SCK stream starts cleanly and delivers digital silence for the call.
Dual mode then fails three ways at once: the "Them" pipeline never
speaks; the bleed gate never arms (it requires a recently-loud system
channel); the echo filter's far-text pool stays empty. Net effect: the
far side leaking speakers → mic is transcribed and labeled "You" —
the app hears the whole call and attributes every word to the user.
That is how "100% talk time" happens to the quietest person on the
call, with no banner (the capture-gap card only fires when the
transcript never starts, and here it flows continuously).

Decision: when an Apple call daemon (appleCallBundleIDs) holds the mic
at session start, skip SCK entirely and run the mic-only path — label
"Meeting", mic diarizer splits the room into Speaker 1/2/enrolled
names. On speakers this captures BOTH sides correctly attributed; on
headphones it captures only the user, and a dedicated orange card
("Call detected — listening through your Mac's mic") says the fix is
speakers, not a permission — replacing the misleading "grant Screen
Recording" banner for this case. This also answers Ned's "tell it what
my output is" ask: no output setting can help; capture is impossible.

Deliberately NOT done: (a) mid-session flip when a call starts after
Go Live — the mic pipeline's "You" label and diarizer clock make a
live swap messy, and every reported case starts the session from the
call's detection pill; logged-only for now. (b) Core Audio process
taps (macOS 14.4+ AudioHardwareCreateProcessTap) as a way to actually
capture call audio — worth an experiment someday, but unverifiable
without a live call and may be privacy-blocked for the call path too.
Scenario 5 of tests/calls-manual.md now records the evidence to revisit.

ADDENDUM, same day, after live testing on a real FaceTime call (Noah +
Mafe, ~15 min, RMS telemetry added to the mic tap): the mic-only
strategy is DEAD for calls taken on the Mac. macOS hard-walls the
microphone from every other client while FaceTime/Phone owns it — not
attenuates: pure digital zeros. Measured: plain AUHAL client, 3ch,
zeros; VPIO client (voice-processing mode, 7ch), zeros; rebuild after
rebuild via the new zero-audio watchdog, zeros. Audio flowed perfectly
until the instant the call connected (the transcript caught "I'm
calling you again. Should I answer?" and went silent on the answer).
The two brief exceptions earlier (peak RMS 0.0063–0.027, single words
committed) rode transient 1ch device states FaceTime itself created —
not requestable. So: no capture strategy exists for Mac-taken calls;
speakers vs headphones is irrelevant; Ned's "tell it my output" ask
can't help. Final behavior: detect the call (start-time AND
mid-session via the zero-audio watchdog + daemon check), skip SCK,
show the truth card with real workarounds (iPhone speakerphone near
the Mac — that mic path works and is already handled — or a meeting
app). Kept: the call-mode low voice floor (0.0012) — harmless, and it
catches words if a transient whisper state ever appears; the
zero-audio watchdog doubles as general dead-mic recovery and brings
capture back the moment a call ends. VPIO experiment reverted.
Process-tap exploration remains the only open thread for real capture.

## 2026-08-10 — Menu-bar red dot for pending updates rides on a non-template icon

Added a CleanShot-style red dot on the menu bar icon while a Sparkle
update is pending, plus an "Update Available — Install…" item at the
top of the dropdown. The Sparkle popup is unchanged — the dot exists
because the popup is dismissible and then nothing reminds the user.
Mechanism: `UpdateBadgeModel` is the `SPUUpdaterDelegate`
(didFindValidUpdate sets, updaterDidNotFindUpdate clears — which also
covers "Skip This Version", since the next scheduled check reports
no update; installing clears by relaunch). Non-obvious part: macOS
strips ALL color from menu bar template images, so the badged state
hand-draws a non-template NSImage (glyph tinted white/black from
SwiftUI's colorScheme + a systemRed oval) while the normal state stays
a plain SF Symbol template. Cost of non-template: wallpaper-tinted
menu bars won't recolor the glyph — accepted, it only shows while an
update is pending. Debug hook to see it on demand:
`defaults write com.coach.MeetingCoach ForceUpdateBadge -bool true`.
Verified 2026-08-10 via window-scoped screenshot (dot renders red) and
AX menu dump (item present, first position).

## 2026-08-10 — Intel Macs: block CoreML models entirely, don't try to catch the crash

Customer crash report (0.17.0, iMac20,1): SIGFPE divide-by-zero inside
Apple's Espresso x86 CPU padding kernel, on CoreMLBatchProcessingQueue,
~28s after launch — the first real Parakeet/LS-EEND inference window.
FluidAudio's maintainer confirms the models were never validated on
Intel ("I don't think the models support Intel devices", issue #173).
Key constraint: SIGFPE is a signal, not a thrown error — no Swift
catch around `transcribe()`/`process()` can survive it, so recovery
in-place is impossible; the only defense is never starting inference.
Decision: one compile-time gate (`PlatformSupport.neuralModelsSupported`,
`#if arch(arm64)`) consulted at every model entry point — ParakeetEngine
(load + cached check), ParakeetDownloadState (skip the 600 MB download),
SpeakerDiarizer (start() marks itself stopped so enqueue drops audio
instead of growing a preload no model will read). Intel sessions run
SFSpeech with diarization off, and the UI says so honestly (onboarding
row, live banner, post-session review note, site FAQ) instead of
promising "next session will be better". Rejected: shipping arm64-only
(existing Intel customers would lose the app entirely) and runtime
input validation (the divide is inside Apple's kernel; no input shape
is documented safe on x86).

## 2026-08-10 — Updates install themselves; stale updates escalate at session end

A field report (friend on an M4 Air) traced "the app slows my computer"
to a pre-0.12.0 build still running the two-engine CPU bug a week after
the fix shipped — Sparkle only auto-checked, so a dismissed panel meant
staying stale indefinitely. Three changes: (1) SUAutomaticallyUpdate on
— updates download in the background and install at quit/reboot with no
click needed; (2) because a login-item menu-bar app can run for weeks
without quitting, an update pending 3+ days re-surfaces the Sparkle
panel when a session ends (never mid-call, once a day max) and the
menu-bar item escalates to "Update waiting N days"; (3) every launch now
logs "[App] MeetingCoach vX (build N) @ commit" — that field session had
to fingerprint the running version from log-line *ordering* because
nothing ever logged it. Rejected: force-relaunch after install-on-idle
(too aggressive for an app that may be mid-workday context) and nagging
on a timer (interrupts meetings; session end is the one natural pause).
Sparkle persists the master switch in UserDefaults, so the new
Settings → General → "Install updates automatically" toggle (on by
default) binds straight to updater.automaticallyDownloadsUpdates — no
parallel preference key to drift.

## 2026-08-11 — One-on-one remote alias is display-layer only, never a mutation
In a dual-channel one-on-one, "Them"-family labels alias to the sole
remote name (renamed voice > enrolled name > single pre-call participant)
via `LiveSessionViewModel.displaySpeaker`; stored utterance labels stay
raw. Why: when a second remote voice appears, dropping the alias reverts
every guessed label instantly with zero provenance tracking — a mutation
path would need to know which turns were aliased vs. diarizer-assigned
and un-relabel them. Explicit renames keep the existing mutation path;
saved files serialize through the same resolver (alias applied before
turn coalescing, so "Them"/"Them 1" fragments of one person merge under
their real name). Two or more distinct remote voices always show
numbered labels — never guess on a group call.

## 2026-08-11 — Deferred voice-profile saves, scoped to speakers named this session
Naming a speaker before 3s of clip exists keeps the name pending
(`PendingProfileSaves`, pure state in the diarizer); the save fires from
publish() when the clip crosses the minimum, with one refresh at stop
using the fullest clip (≤12s cap). Why: the early, most natural rename
("Them" → Dana in the first minute) used to silently save no profile.
Scope is ONLY slots the user named this session — enrolled profiles are
never auto-refreshed from session audio, because one misattributed
session (speaker bleed) would silently poison a good profile.

## 2026-08-11 — Post-stop rename rewrites only the saved file's `## Transcript` section
Accepted limitation: old labels inside nudge lines, the `## Review`
section, and the `**Participants:**` header line are not rewritten. Why:
those sections quote history (what the nudge/review actually said at the
time); splicing just the transcript keeps the rewrite atomic and the
title/review byte-identical.

## 2026-08-11 — One model per meeting: pin it, don't re-read it
`settings.effectiveModel` is computed over `availableModels`, and the recap
calls `refreshModels()` before generating. So every late read of it could
name a different model than the heartbeat actually loaded — a Settings
change mid-call or a refresh that alters what fits was enough. The recap
then loaded a second runner beside the resident one, and the unload that
follows freed whichever name it happened to resolve, leaving the other held
until keep_alive expired. Two multi-GB runners, and the cleanup missing.

`LiveSessionViewModel.activeSessionModel` is now pinned once at session start
and drives the heartbeat, name inference, the recap request, and the existing
`unloadIfLoaded()` call. The rule is that load, use, and unload must always
name the same model; nothing may re-read the preference mid-meeting. Reviews
re-run outside a session (session detail view) still fall back to
`effectiveModel`, since nothing was pinned for them.

Deliberately NOT done: sizing against *free* RAM at session start. Today's
`ModelMemory` sizes against physical RAM (70% budget + 1.5 GB), which cannot
see that another app is holding 20 GB right now — the case that started this
was a 32 GB Mac swapping with a model that passes the physical-RAM test. A
free-RAM check is the real remaining gap, but doing it honestly means
measuring after capture/Parakeet is initialized, which is a session-start
restructure rather than a constant. A guessed "capture reserve" constant was
prototyped and rejected: it double-counts the 30% ModelMemory already holds
back, and its value would have been invented rather than measured.

## 2026-08-11 — Size against free memory too, not just installed RAM
`ModelMemory.fits(_:)` asks whether a Mac COULD run a model: weights + 1.5 GB
inside 70% of physical RAM. It cannot see what is resident right now. The
incident that opened this thread was a 32 GB Mac swapping hard (28.5 GB used,
2.7 GB swap, 10.9 GB compressed) on qwen3.5:9b — minRAMGB 16, so it passes
that rule with room to spare, while a browser, a video call and two Electron
apps held the memory it needed.

So there are now two rules and a model must pass both. They are complementary,
not duplicated: the 70% rule reserves a fraction of TOTAL memory for the
machine's general needs, while the new check reserves headroom inside what is
actually free at this moment.

- `ModelMemory.availableGB` — free + inactive pages via host_statistics64,
  documented as a heuristic. Inactive pages are reclaimable, not free, and the
  number moves under us; compressed and purgeable pages are excluded rather
  than counted so the estimate does not inflate.
- Need = installed size + 1.5 GB KV/runner, taken from the installed list
  (refreshed first) rather than from a catalog guess.
- `currentHeadroomGB` = 3, for live capture (Parakeet, diarizer, buffers) plus
  growth over a meeting. Provisional and labelled as such — chosen
  conservatively, NOT measured, and wants calibration against a real session.
- Unsafe -> step down `recommendationLadder` to the best INSTALLED rung that
  fits. Never the largest that fits (same trap the 2026-08-06 effectiveModel
  fix removed), and never a rung that isn't downloaded — pulling gigabytes
  mid-meeting is worse than the fallback.
- Nothing fits -> `.deterministic`, and that decision is binding. It is a
  distinct case from "no session pinned anything" precisely so the recap —
  the heaviest call, running when memory is tightest — cannot quietly load
  the model session start refused.

Verified on the machine that produced the original freeze: 9.1 GB free, 9b
needs 8.0 + 3 = 11.0 (unsafe), 4b needs 4.8 + 3 = 7.8 (safe) -> steps to 4b.
Policy is pure and injectable, so the busy-32GB, 16GB and nothing-fits cases
are tested at exact pressures instead of depending on the test machine.

## 2026-08-11 — One session-model lifecycle, replacing three patched layers
The previous three passes (pin, then free-memory sizing, then "make it
authoritative") each patched the one before and left seams between them:
resolution ran before capture, warm-up was advisory, and cleanup was spread
across warm bookkeeping in SettingsViewModel plus an unload in the recap.
Replaced with a single lifecycle owned by LiveSessionViewModel.

State is exactly `preparing(id)` -> `deterministic(id)` | `pinned(id, model)`,
every case carrying the session UUID. Activation is one stored Task, started
after capture returns — so free memory is read with Parakeet and the diarizer
already resident rather than guessed at — and it refreshes the installed list,
reads the heuristic, selects with the 3 GB growth reserve, preloads that exact
model, and only then pins and starts coaching. Every continuation after an
await re-checks the UUID: Stop clears it and cancels the task, and a preload
that lands late is unloaded instead of pinned.

Anything short of a successful preload is deterministic: missing model,
unknown size, insufficient memory, engine failure, load failure. Nothing may
cold-load later, which is why no coach object is created in those cases — an
object is all a heartbeat needs to pull gigabytes in at minute one. Mock mode
is deterministic too and never constructs a real SemanticCoach.

Meeting-detection warm-up is gone. It guessed a model before capture was up,
so it could hold gigabytes for a meeting that never started, or load one the
session then rejected and had to unload. Correctness beat the preload latency
it bought. The only remaining non-session load is a post-download check in
Settings that a freshly pulled model runs at all.

`releaseSessionModel` is the single cleanup, called from all five exits:
normal recap, failed activation, empty session, cancellation, and a replaced
session. The recap may use only the pinned model — preparing or deterministic
gets the instant review, never effectiveModel — while session-detail review
stays independent and still uses the current effective model.

Four seams (memory read, preload, unload, review completion) default to the
live implementations and are substituted by the harness, so the races are
tested exactly rather than depending on the test machine's memory or a running
engine. The 3 GB reserve remains provisional and unmeasured.

## 2026-08-12 — Meeting language is an explicit session policy, not detection
Multilingual V1 defaults to “Mac language,” resolving the Mac's primary locale
exactly once when a meeting starts. An unsupported locale resolves to English
and Settings explains the fallback. This is intentionally not audio-language
detection: preserving known English quality and avoiding a silently wrong
language guess matter more than convenience in V1. A typed resolved-language
snapshot drives engine routing, cleanup, signals, review prompts, and the saved
ISO header, so changing the global picker cannot mutate a call already running.

English remains on Parakeet v2 and may start immediately with the existing
local SFSpeech fallback while v2 downloads. The other 24 supported European
languages use Parakeet v3 with its script hint, require Apple Silicon, and wait
for v3 rather than feeding non-English audio to an English fallback. v2 and v3
downloads serialize; passive Settings requests coalesce to the latest choice,
but a queued session-start waiter is never discarded. Both caches remain on
disk because eviction UI is outside V1.

## 2026-08-12 — Non-English mode keeps only language-independent evidence
The English deterministic suite depends on lexicons, punctuation, or discourse
shape in ways that are unsafe to generalize. Non-English sessions therefore run
exactly Talk Time, Voice Share, and Overrun. The semantic coach may still reason
over any transcript with a local model, but its protocol surface — JSON keys,
signal IDs, and nudge text — stays English.

Parakeet v3 output bypasses the Vietnamese-artifact fold at every session-bound
normalization path; otherwise legitimate Romanian `ă` and Croatian `đ` are
destroyed. Reviews put content in the snapshotted language while retaining the
five exact English headers required by the parser. Saved ISO codes reproduce
that policy during regeneration; sessions without a code (legacy and imports)
ask the model to follow the transcript's dominant language.

## 2026-08-12 — Capture readiness, not button press, starts the meeting clock
Non-English session start may wait minutes for the first Parakeet v3 download.
The capture manager now stamps its start only after engine selection succeeds,
before any pipeline is constructed, and the view model adopts that timestamp
for its wall clock and saved session time. This keeps pipeline-relative
utterance times and the visible session timer on the same zero point without
counting model setup as meeting time.

When a later session switches between Parakeet v2 and v3, the old FluidAudio
manager is cleaned up before the other model loads. It cannot serve the new
session because transcription already gates on the loaded version, and keeping
it alive only creates a two-model peak in memory.

## 2026-08-12 — Intel Macs always resolve to English (reverses the refusal)
The entry above shipped "non-English requires Apple Silicon and waits for v3
rather than refusing," which on Intel meant *refusing* — and because the
default selection is the Mac's language, any Intel Mac set to French, German,
Spanish, … would throw `multilingualRequiresAppleSilicon` on every Start with
no recovery except finding the Settings picker. Those users previously
transcribed fine on SFSpeech. Language resolution is now gated on
`PlatformSupport.neuralModelsSupported`: on Intel every selection resolves to
English, because Parakeet v3 cannot run there at all, so honoring the choice
buys the user nothing and costs them the app.

The override is silent in the transcript path but never silent in the UI:
`ResolvedMeetingLanguage.intelFallbackFrom` carries the language that was
wanted (kept separate from `selection`, which is `.system` — "Mac language" —
when the Mac locale supplied it), and Settings names it. The Apple Silicon
gate is injectable alongside the locale identifier so `tests/language` covers
both platforms from whichever machine runs the gate; the Intel guard in
`AudioCaptureManager.start()` is now unreachable and kept deliberately, since
its branch is the one that would otherwise feed non-English audio to an en-US
recognizer.

## 2026-08-13 — MeetMouse is a public rename, not an identity or data migration
The shipped product, app bundle filename, website, artwork, and MCP helper are
now MeetMouse. The Xcode target and scheme, bundle identifier
`com.coach.MeetingCoach`, Application Support and Documents directories, and
the existing public Sparkle feed remain unchanged internally. Keeping those
identifiers preserves macOS permissions, preferences, downloaded models,
transcripts, and the update chain for installed users. The app includes a
legacy `meetingcoach-mcp` helper alias alongside `meetmouse-mcp` so existing
agent configurations continue to work.

## 2026-08-13 — MeetMouse uses a literal animal, not an abstract logo
The approved visual direction is the first RhinoVoice-inspired concept: a
full-bodied charcoal-gray side-profile mouse on coral, rendered with chunky
3D/emoji-like character. The earlier flat front-facing mark felt generic. The
same principle applies in the menu bar, where Apple's literal `🐁` glyph is
more recognizable at 16 px than either the detailed raster or a custom mouse
outline. Status remains separate in small live, detection, update, and debug
dots. Coral replaces the previous yellow primary accent so the icon, app, and
site read as one brand.

## 2026-08-13 — Invalid microphone formats retry briefly, then fail cleanly

A 0.17.0 customer crash reached `AVAudioNode.installTap` while starting the
microphone. AVFAudio raises an Objective-C exception for a zero-channel input
format, so Swift `do/catch` cannot recover after the call. The capture boundary
now validates finite positive sample rate plus at least one channel before the
tap. Initial setup recreates the engine three times over 850 ms because Core
Audio commonly exposes zero channels transiently while a headset connects or
changes profiles; after that it surfaces the existing microphone-unavailable
error rather than waiting indefinitely or crashing. Mid-session recovery keeps
its existing independently backed-off rebuild loop.

## 2026-08-13 — v0.19.0 shipped with the known onReady/retry regression
Pre-ship review found that the multiversion rewrite of
`ParakeetDownloadState` walked back a documented contract: the old
`startIfNeeded` kept its `onReady` callbacks across a download failure so
that a Retry that succeeded still fired them; the new code consumes
completions on failure, so MenuBarLabel's chained recommended-LLM
auto-download silently never runs for the rest of the app session after
one transient network failure. Noah chose to ship anyway: the trigger is
narrow (first model download must fail), transcription is unaffected, and
it self-heals on the next launch because the chain re-arms at startup.
The fix (re-register surviving completions on failure, or have retry
re-enqueue them) is deliberately deferred to the next batch, not hotfixed.

## 2026-08-13 — Release mechanics: squash merge + cherry-picked changelog
0.19.0 went out through GitHub's squash-merge of PR #1 (Noah merged it in
the UI mid-session) rather than the usual fast-forward. The changelog and
gate benchmark-record commits landed after the squash, so they were
cherry-picked onto origin/main from a temp worktree and the tag was cut
there — never from the feature branch, whose pre-squash history no longer
matches main. Two gate gotchas discovered on the way, recorded in
HANDOFF Outstanding: Conductor clones don't inherit `core.hooksPath`, so
`git push` runs no gate at all; and the gate's docs-only short-circuit
diffs `@{u}..HEAD`, so once the code commits are pushed, a follow-up
changelog commit false-skips the full suite — unset the upstream to force
a real run before tagging.

## 2026-08-13 — Remote identity count requires transcript evidence

The one-on-one display alias now prefers remote labels that actually claimed
transcript utterances over every label in LS-EEND's audio timeline. Why: in a
real Noah/Chad 1:1, a stray second diarizer slot with no transcribed words made
the call look like a group, disabled the Chad alias, and rendered an unaligned
"Yeah." as raw `Them` beside correctly named Chad turns. A second label still
drops the alias as soon as it owns transcript speech, preserving honest group
calls; the full diarizer label set remains the fallback before any utterance
has been attributed. One veto survives from the old order: when transcript
evidence has only a numbered label but the diarizer heard ≥2 voices, the
rename/pre-call fallbacks are skipped — otherwise a group call whose
attribution lags the diarizer would display under the pre-call guess.

## 2026-08-13 — Basic mode is named, and a failed preload steps down
Reverses one clause of the silent-progressive-enhancement stance: a Mac
that *chose* no LLM (mock mode, kill-switch) still gets no ritual, but a
session that *degraded* into deterministic coaching now says so — an
orange "Coaching is in basic mode — low memory" banner in the transcript
pane and a compact orange line in the overlay's ambient state. Driven by
a real meeting on 2026-08-13: Noah sat six minutes with zero nudges on a
busy 32 GB Mac (7.4 GB free, nothing installed fit) with no way to tell
"working, nothing to say" from "coach never loaded". The notice lives in
`basicModeNotice` and is set only on degraded exits (memory, engine,
exhausted preloads), never on chosen ones.

Second change: activation no longer settles deterministic on the first
failed preload. `ModelMemory.candidatesForCurrentMemory` returns the
selection plus strictly *smaller* installed ladder rungs (never larger —
those would fail harder than the model that just OOMed), and activation
walks them in order. The 2026-08-11 invariant is untouched: all attempts
happen at session start inside the one activation task, every await
still re-checks the session UUID, and nothing may cold-load later.

Third (same session, Noah: "can we prompt that"): when the degradation is
memory and the ladder's smallest rung (granite4:3b, ~2.1 GB) isn't
installed, the banner offers a one-click download with inline progress.
The pull uses `downloadModel(_, forSessionFallback: true)`, which skips
two Settings-flow behaviors that would be wrong here: it does NOT switch
`selectedModel` (the rung is a fallback, not a preference — the ladder
finds it on its own), and it skips the post-pull verification load (the
user is mid-meeting on a machine that just proved it has no memory to
spare). The downloaded model is only ever picked up at a future session
start. If the smallest rung is already installed and still didn't fit,
no button — a download can't help.

## 2026-08-18 — AI coaching is a user choice, and a pressured Mac gets a 🐢 tip

Field complaint: "the app slows my computer." The measured cost is the LLM
(~7.2 GB resident; 62 heartbeat passes over a 72-min call producing zero
nudges — see 2026-08-06 entry), while transcription and tier-1 signals are
comparatively cheap. Noah's framing: transcript-first users should be able
to turn the AI off, run fast, and get the review after the call.

`semanticCoachEnabled` — until now an internal kill-switch — is surfaced in
the Model card as an "AI coaching" toggle (same defaults key, so existing
installs keep default-on). Off is a *chosen* mode and stays silent per the
basic-mode convention. It gates only the automatic LLM paths: session
activation and the one-time recommended-model auto-pull (flag left unset so
re-enabling restores the zero-click setup). Explicit actions — saved-session
"Generate AI review", note distillation — deliberately stay available: the
toggle means "no LLM unless I ask."

Discovery has three tiers, because the people who need it least read
settings the most: (1) a HelpDot on the toggle; (2) the low-memory basic-mode
banner gains "Turn off AI coaching" next to the small-model download; and
(3) a 🐢 memory-pressure tip for the common case neither catches — the model
*loaded fine* and is now squeezing the Mac. A DispatchSource memory-pressure
watcher runs only while a model is pinned (the tip claims the LLM's memory,
so it must only appear when the LLM is resident), plus an at-pin check
(<2 GB free after load). Post-call was rejected as the primary surface
(Noah: "post call most times is too late").

Accepting the tip sheds the model MID-CALL: pinned → deterministic, heartbeat
cancelled, model unloaded — memory back this call, not next session. This is
safe under the 2026-08-11 one-lifecycle invariant, which forbids cold-*loading*
mid-meeting, not unloading (recap already unloads mid-flow). "Keep it on" is
quiet for the session; three declines across sessions mute the tip forever.

## 2026-09-01 — AI-toolable transcripts folder (subfolder, new names, sidecars)

The default transcript location moves from the ~/Documents/MeetingCoach root
into its `transcripts/` subfolder, so the folder a user grants an AI tool
(Claude, ChatGPT, Cursor) contains transcripts and nothing else — no rubric
exports, no future app files. Migration COPIES (never moves) old session
files in on the first launch after updating, one-shot flag
`didMigrateTranscriptsSubfolder`; originals stay put because external tools
may already point at them, and a copy can't lose data. The copy keeps its
filename and a name already present in `transcripts/` is skipped, so the
migration is idempotent on its own — the flag can't be the only guard, since
a second Mac on the same iCloud-synced Documents (or a Documents-only
restore) starts with the flag unset and both folders already populated, and
suffixed re-copies would double every meeting in the list and the index. A
custom Settings-chosen folder is never migrated — it's the user's own choice.

New files are named `2026-08-31T14-30_partner-sync_chad-anna.md` (ISO
date-time, slugified title, slugified participant first names) so a plain
listing sorts chronologically and globs find meetings by name. Old
`session_*.md` files are NEVER renamed — every parser
(TranscriptSearch.sessionDate) reads both shapes forever, and sorting is by
parsed date, not filename string, since the two shapes interleave. Collisions
get a numeric suffix now (Granola's old bump-a-minute trick existed only
because a suffix used to hide the file from the `session_` prefix filter;
the new filter keys on the date stamp, so suffixes are safe).

Each save also writes a `.json` sidecar and appends one line to
`index.jsonl` (append-only by contract — deletes leave stale lines rather
than rewriting history; readers resolve against files that exist).
TranscriptStore.swift owns naming + sidecars + migration and is
Foundation-only so test rigs compile it standalone.

## 2026-09-01 — One voice, one enrollment: same-person profile dedupe

Field report (1:1 with Anna): her turns flipped between "anna" and
"Anna Jones" all call, with short replies falling back to raw "Them".
The store held BOTH profiles (saved in different sessions), and both
enrolled. FluidAudio's `enrollSpeaker` deliberately prefers assigning an
unnamed slot, so two clips of the same voice always pin two slots to that
person — LS-EEND then oscillates between them, and the phantom second
"distinct" remote speaker disables the one-on-one alias (evidence ≥ 2
labels), leaking bare "Them" on undiarized fragments.

Fix is non-destructive and name-based: `VoiceProfileStore.samePerson`
(equal names, or a bare first name matching the other's first word —
"anna" ~ "Anna Jones", but "Anna Smith" ≠ "Anna Jones") collapses
duplicates at enrollment only (`loadForEnrollment`; first in
hint-then-recency order wins). Files are never merged or deleted: the
heuristic can be wrong (two people genuinely named just "anna"), and a
wrong silent delete would violate the 2026-07-28 "never auto-apply names"
principle. Worst case of a wrong collapse: the second Anna shows as
"Them N" and can be renamed — strictly better than the split-identity
failure. SpeakerNameInference applies the same matcher to taken names so
a confirmed LLM suggestion can't mint the duplicate in the first place
(that's the likely origin: "anna" enrolled + unnamed ghost slot → model
suggests "Anna Jones" from intro evidence → confirm saved profile #2).
Embedding-distance dedupe was considered and rejected: LS-EEND exposes no
enrollment embeddings (attractors are internal).

## 2026-09-02 — Scoped enrollment + one-tap merge card (speaker labeling)

Follow-up to the 2026-09-01 dedupe, approved by Noah ("just do 1 + 2").

**Scoped enrollment.** Every saved profile used to enroll into every call
(8 people on a 1:1, including the user's own voice on the far-side
channel) — each one a live attractor for misattribution. Now: named
pre-call participants enroll ONLY same-person-matching profiles — an
unmatched real guest shows as "Them N" and is renameable, strictly better
than an absent person's name claiming their words. No participants named
→ cap at the 4 most recently used (`recentEnrollmentCap`; recency is the
only signal available, and `touch()` keeps it honest). Participant names
ride a new `AudioCaptureManager.expectedParticipants`, NOT
`contextualHints` — hints mix in vocabulary canonicals, which must never
scope people.

**Merge card.** When exactly two remote labels own transcript words and
they're probably one person — same-person names anywhere, or ANY pair in
a call the pre-call form said was 1:1 — the existing suggestion bar shows
"X and Y sound like the same person" (`SpeakerNameSuggestion.kind ==
.samePerson`). Confirm routes through `renameSpeaker`, so transcript,
live timeline, voice profile, and the returning 1:1 alias all follow;
dismiss lands in the rejected set like any suggestion. Never
auto-applied (2026-07-28 principle). Two guards keep it honest: the
surviving label must be a real name (merging INTO "Them 2" would save a
profile named "Them 2"), and the pair is vetoed when the labels' diarized
speech overlaps >0.5s in total — one voice cannot talk over itself, so
overlap means a real second guest the form didn't mention. Two full
names neither matching the expected guest stay untouched: no evidence
which is right.

## 2026-09-02 — Review fixes: enrollment scoping needs consent; merge card needs the named guest

Two review findings on the change above, both about the pre-call form
being trusted more than it earns.

**Enrollment scopes only on a confirmed guest list.** `preCallContext`
deliberately outlives a session — `endSession` clears `plannedQuestions`
and explicitly leaves goal/participants as the "last-used context", and
the "Go live" button plus the menu-bar/detection starts all reuse it
without reopening the form. Scoping enrollment to that list therefore
meant: fill the form in once, and every later formless call silently
enrolls the *previous* meeting's guests, so the people actually on the
call lose their saved voices and come back as "Them 1" — the exact
failure this branch set out to fix. `startLive` now takes
`participantsConfirmed`, passed true only from `PreCallFormView`'s start
closure; otherwise `expectedParticipants` is empty and the recency cap
applies. Clearing `participants` in `endSession` was the other option
and was rejected — it would throw away the last-used context the form
deliberately keeps for the goal/participants fields.

**A mixed slot/name pair merges only into the expected guest.** In the
one-slot-one-name case, `samePerson` can never be true (a slot label
never reads as the same person as a name), so the ONLY thing letting
that pair through is "the form said 1:1". The surviving name was not
checked against the form, so a 1:1 that turned out to have two guests —
form says Anna, colleague Chad gets named from transcript evidence,
Anna is still "Them 2" — offered "Them 2 and Chad sound like the same
person", and confirming would have saved Anna's voice clip under Chad's
profile. Now the surviving name must `samePerson`-match
`preCallRemoteName`, matching the guard the two-full-names branch
already had.

## 2026-09-04 — Granola-class reviews + ask-your-meetings search

Noah benchmarked our output against Granola (attachments in the shanghai
workspace). Three decisions:

**Review body is topic sections, not a flat takeaway list.** The header
contract stays five labels (parser survival on small models), but
KEY TAKEAWAYS became `NOTES:` containing `### topic` lines with dense
factual bullets. Parse rule that matters: a `#`-prefixed line becomes a
topic heading UNLESS its cleaned text is a canonical section name —
checked BEFORE the fuzzy sectionFor, because "Role and focus" is a topic,
not the NEXT MEETING FOCUS header (found by a real test failure). Legacy
persisted reviews (flat **Key Takeaways**) still parse; `takeaways` stays
as the deterministic/legacy bucket. Review call budget is 10240 ctx /
1200 predict — 1024 truncated a real 52-min transcript's last section.

**Hallucination guards earned by real runs, not theory.** Tested the
prompt against the real Noah/Nick transcript on qwen3.5:9b and :4b:
models invented a name ("Chad", who was merely *mentioned*) and
deadlines ("by Friday" — copied from the example's own next step). Fixes
that worked: an explicit mentioned≠speaker rule, owners restricted to
transcript names/You/Them/(owner unclear), and stripping the deadline
from the in-prompt example. Residual: models still occasionally glue on
soft deadlines; accepted for now.

**Search = all-words matching + an opt-in local Ask card, not embeddings.**
Multi-word queries now require every token on a line (any order) —
Foundation-only so the MCP server rig keeps compiling TranscriptSearch
standalone. "Ask AI" lives in SearchResultsView and is deliberately
retrieval-then-LLM with no index: score sessions by distinct question
words (coverage beats volume), take the 14 best-matching lines per
session (best, not first — "team" filled the cap before multi-word lines)
plus the saved ## Review, cap 4 sessions/12k chars, answer grounded
"ONLY the excerpts" with meeting citations. Degraded modes are visible
(no model / no matching meetings say why), per the standing rule.

## 2026-09-15 — MeetMouse is layered onto current main, not restored as an August snapshot

The MeetMouse redesign branch diverged before 24 later product commits. It is
merged with its original history intact, while conflict resolution keeps the
current transcript store, date-led filenames, session review/search behavior,
and benchmark history. The redesign supplies the public MeetMouse name, coral
mouse visual system, site/package copy, and compatibility choices. Why: taking
the old branch wholesale would silently discard shipped 0.19–0.22 behavior;
reapplying only visual/name changes preserves both the redesign and current app.

## 2026-09-15 — Rebrand context is for existing users; green comes from NoahKagan.com

The “Meeting Coach is now MeetMouse” announcement is a once-per-install sheet
shown only when `hasSeenDemo` proves the person used the app before the rename.
Fresh installs mark the announcement handled and go straight to the ordinary
MeetMouse welcome; explaining an old name they never saw would add confusion.
The acknowledgment is explicit (“Got it”) and cannot be dismissed accidentally,
so quitting before reading makes it return on the next launch. The sheet promises
only compatibility guarantees the rebrand actually preserves: transcripts,
settings, models, history, and local privacy.

All success/live/positive green now resolves through one token at `#2BBD3E`,
the current `--bs-primary` value in NoahKagan.com’s production stylesheet.
System green and the old `#00C838` token were close but visibly inconsistent;
coral remains MeetMouse’s primary action color.

## 2026-09-15 — Noah green replaces coral, and the phone-listening mouse is the mark

Reverses the last clause above after Noah reviewed the announcement live: the
NoahKagan.com green is the whole MeetMouse brand color, not just a semantic
success color. Primary, hover, pressed, tint, meeting-detection, live, and
positive states now share the site’s production green scale (`#2BBD3E` base,
`#4BC75B` hover, `#55CA65` active). This keeps the app visually inside the Noah
Kagan family instead of running a competing coral identity.

The selected icon is the existing phone-listening concept, recolored onto the
green tile. Why: a generic mouse says only “mouse”; a mouse holding a phone to
its ear instantly adds the meeting/listening story and matches the original
MeetMouse direction Noah remembered. The side-profile, phone-call, and headset
sources remain tracked as alternates.

## 2026-09-15 — In-app branding uses a named asset, not the application icon API

The header, welcome, and rebrand views load `MeetMouseBrandIcon` directly from
the asset catalog. `NSApp.applicationIconImage` is reserved for OS-owned app
identity because Launch Services may cache an older bundle icon after a local
rebuild, which made the already-green MeetMouse build appear coral inside the
app. A named asset makes in-app branding deterministic while leaving macOS to
manage the Dock and Finder icon caches.

## 2026-09-15 — The MeetMouse tile has true transparent corners

The generated green source declared an alpha channel but every pixel was still
opaque, with black RGB pixels surrounding the rounded tile. The production
master now makes only the dark matte connected to the image boundary
transparent; the mouse, phone, shadows, and green tile remain unchanged. All
app, in-app, and site sizes are regenerated from that corrected master so the
mark sits cleanly on both light and dark UI surfaces.

## 2026-09-16 — AppSumo media leads with the product, not decorative mockups

The AppSumo set uses one dominant, readable MeetMouse product surface per 16:9
frame, with a bold green brand field and short benefit-led copy. This combines
the clearest patterns from the current top two homepage deals: immediate brand
recognition in the hero and focused feature proof in the gallery. The exact
one-word `MeetMouse` name is used throughout. Product captures come only from
the bundled synthetic demo or aggregate dashboard metrics, so no personal
meeting data ships in marketing assets. Generative imagery is limited to the
subtle green audio-wave background; the logo, product UI, and claims remain
deterministic and directly inspectable.

## 2026-09-16 — MeetMouse reuses the established Cloudflare Pages project

The public site now serves from `meetmouse.com`, but the Cloudflare Pages project
keeps its internal `meetcoach` name. Renaming by replacement would throw away
deployment history, preview URLs, and working legacy-domain attachments without
changing anything customers see. Both apex and `www` are attached as Pages
custom domains through proxied CNAMEs; `www` receives a permanent redirect to
the apex with path and query preservation so canonical URLs remain singular.
The old `getmeetingcoach.com` domains remain attached for continuity.

The root `wrangler.toml`, downloaded from the live project and completed with
`pages_build_output_dir = "./docs"`, is now the deployment source of truth.
This keeps manual and release deploys on the same checked-in configuration while
leaving credentials out of the repository.

## 2026-09-16 — The GitHub repository is named MeetMouse; Conductor paths stay managed

The GitHub repository is renamed from `noahdevkagan/coach` to
`noahdevkagan/meetmouse`, with its description and homepage updated to the
current product. GitHub's automatic redirect keeps old clone links working,
while the canonical remote and README now use the new name. The local
`.../workspaces/coach/prague` path is intentionally unchanged because Conductor
owns workspace directory structure; renaming it underneath the app could break
workspace bookkeeping without improving public branding.

## 2026-09-16 — MeetMouse owns the public support and download identity

Customer-facing support now uses `support@meetmouse.com`, forwarded through
Cloudflare Email Routing to Noah's already-verified Gmail destination. Public
site footers, AppSumo redemption help, the download thank-you page, and the
in-app feedback form all expose the branded address rather than a personal one.

Every historical GitHub release asset was renamed from `MeetingCoach-*.dmg` to
`MeetMouse-*.dmg`, and the live Sparkle appcast was changed in the same operation
so existing installs keep a valid update URL. The packaging script already
derives future DMG names from the `MeetMouse` app name. Legacy apex and `www`
requests receive one Cloudflare 301 rule to `https://meetmouse.com` that carries
the original path and query string, avoiding split canonical URLs.

## 2026-09-16 — The changelog generator never publishes the Unreleased section

`CHANGELOG.md` keeps an `## Unreleased` staging section for notes written before
a version number exists, but `build-changelog.py` previously only skipped
*empty* sections, so the first bullet landed on meetmouse.com/changelog as a
release literally titled "Unreleased", above 0.22.0. The generator now drops
that section by name: notes reach the site only once they ship, under their real
version. The section still has to be renamed to `## X.Y.Z` before tagging —
`package-release.sh` matches the version heading to build the Sparkle update
dialog, and falls back to commit subjects when it finds none.

## 2026-09-16 — The menu-bar mouse is placed against its ink, not its line box

`NSAttributedString.size()` reports Apple Color Emoji's line box (20x25 at
15.5pt), which is several points taller than the glyph itself, so
centring on it pushed the mouse's feet and tail below the 18pt canvas. At 15.5pt
the ink alone is 19.4pt and cannot fit that canvas at any offset. The mark is now
drawn at 14pt from `y: 0`, which seats the whole animal with the status dot clear
of it.

## 2026-09-16 — Rebranded installs rename themselves after exit

Sparkle updates the contents of the existing bundle URL and, with its standard
Swift Package Manager build, does not normalize a renamed app on disk. That left
upgraded users with a correctly branded MeetMouse binary inside a Finder item
named `MeetingCoach.app`. Release builds now detect only that exact legacy path,
spawn a helper that waits for the running process to exit, rename it to
`MeetMouse.app`, and relaunch it. The bundle identifier and compatibility data
paths remain unchanged; Debug builds never touch an installed bundle. The
Sparkle `SUBundleName` is also explicit so update archives continue to resolve
the new bundle name.


## 2026-09-17 — Guest names need this call's evidence; one voice does not prove one-on-one

Field report: a Meet call shows Tadeáš highlighted while MeetMouse labels the
live partial “anna.” Two code paths permit this: the pre-call remote alias
ignored `participantsConfirmed`, and unknown calls enrolled four recent saved
voices. Enrollment itself refreshed their recency, even if they never attended.

Supersedes the September 2 recent-contact fallback: no confirmed guest list
means no named enrollment. Saved profiles remain intact and in-call naming
still works. Enrollment no longer touches lastUsedAt; explicit profile saves
still do. Keep last-used form values for editing, but exclude unconfirmed
participants from aliases, merge hints, ASR hints, coaching/review prompts,
saved titles, filenames, and sidecar participants.

Only a confirmed one-on-one may name unassigned remote speech. A first named
voice in an unknown or declared group call is not evidence that everyone else
is absent. Either audio or transcript evidence of a second speaker suspends
that alias. This deliberately supersedes the August phantom-slot exception:
brief neutral labels are preferable to confidently assigning a new guest's
words to the first person. Remote base-label renames no longer permanently
relabel later raw utterances; confirmed one-on-one aliases stay reversible.
Named, diarized turns and manual corrections continue to carry their names.

Saved profile samples now subtract other slots' finalized and tentative speech intervals,
because the source audio still contains both voices during overlap. This
protects against detected overlap, not diarization errors the model misses;
only explicit naming can create/refresh a profile, as before.

No screen-reading or browser integration is included in this fix. Meet tile
names plus timestamped active-speaker cues remain a separate integration to
prototype and validate on real calls; the app does not infer a stranger's
name from audio alone.

## 2026-09-17 — Release uploads are bare-create-then-retry, never delete-first

The v0.24.0 release died three runs in a row on uploads.github.com 500s
("Error uploading", "Error creating asset temp dir", "Error saving asset"),
and both upload paths made a transient failure destructive: the softprops
action deletes the existing DMG before uploading its replacement (retry 2's
good asset was destroyed by retry 3's failed upload), and `gh release create`
with assets attached rolls the entire release back when an asset upload
fails, which left the fallback `gh release upload` with "release not found".
release.yml now creates each release bare, then uploads the DMG (and the
appcast PUT) under a 5-attempt backoff retry — a flaky upload can retry
freely and can never remove anything already live. workflow_dispatch is the
recovery path for an already-pushed tag: it runs the workflow from main, so
fixes apply without deleting/re-pushing the tag.


## 2026-09-17 — Meeting chat is the primary experience; coaching is secondary

Noah explicitly prefers chat over coaching as the main product. Saved meetings
now open into Chat (search matches still open Transcript), and a meetings home
replaces the progress dashboard. Progress remains in secondary navigation; the
existing coaching and local-only inference behavior stays available. The shared
card style and green palette remain, with simpler typography and a pinned composer.

Reused the existing on-device Q&A rather than adding another provider. Retrieval
carries recent question subjects into follow-ups, includes neighboring turns, and
samples through the final turn for broad questions. Prompts require evidence and
separate proposed follow-ups from explicit commitments. Chat is in-memory for the
open meeting, as before; it does not modify the saved transcript. Request tasks
cancel with view identity changes and check cancellation after each suspension so
late answers cannot appear under a different meeting.

Conductor's installed UI exposes no repository rename command (actions and Git /
Misc settings checked); its CLI renames workspaces/sessions only. No managed paths
or internal database records were altered to force a cosmetic rename.


## 2026-09-17 — The live transcript owns the window

Following Noah's request to extend the chat-first redesign into meetings, the
always-visible coach rail becomes an on-demand popover. Live text gets a centered
reading column with names/times above paragraphs rather than a three-column log.
Talk-share moves beside coaching; capture warnings remain in the main pane. An
explicit auto-scroll toggle lets users read earlier turns without new words pulling
them away. Sidebar visibility is independent of recording, with Stop always in the
meeting header. Presentation only: coalescing, speaker identity, word correction,
and capture/coaching engines retain their existing behavior.


## 2026-09-20 — Coaching stays open during meetings

Supersedes the on-demand popover decision: Noah checks coaching routinely during
calls and wants it visible by default. Restore a resizable pane beside the live
transcript, with talk-share and coaching history. The header toggle can hide it
for the current meeting; starting another meeting opens it again. Keep the compact
header above both panes so its controls do not crowd the transcript. Chat remains
the primary post-meeting experience.


## 2026-09-20 — Sidebar navigation uses rows rather than stacked cards

Noah's dark-mode screenshot showed an oversized Start pill, nested boxed sections,
low-contrast captions, cramped dates, and a saved-file management block competing
with meeting navigation. Removed the outer sidebar cards, used a compact native
primary button, enlarged the search field, and stacked dates below meeting titles.
Selected meetings get a subtle green fill. Saved status is one quiet row; the
existing dismiss/reveal/delete actions live in its overflow menu. Keep never saved
anything (the transcript was already saved); Dismiss now names that action honestly.


## 2026-09-20 — Meeting chats persist separately; citations require an exact source

Completed Q&A turns now live in an atomically written <meeting-stem>.chat.json
sidecar beside the transcript. This survives title edits, regenerated notes, and
reopening without mixing AI answers into source material or search results. Clear
chat removes only that sidecar (with confirmation), and deleting a session removes
its chat too. Failed reads report an error instead of silently replacing unreadable
history; failed writes keep the answer visible and offer retry. Drafts/in-flight
requests are not persisted.

Bracketed timestamps become links only when their normalized time matches an actual
transcript row. Clicking opens Transcript, scrolls to that row, and highlights it;
unmatched model citations remain plain text. Never guess a nearby source.

Live following pauses on native NSScrollView user-scroll notifications when the
reader leaves the bottom. Content growth and programmatic scrollTo are not treated
as user intent. Back to live explicitly restores following; the manual toggle
remains available. Uses AppKit for macOS 14 compatibility.


## 2026-09-20 — Restore the existing opt-in sharing loop in the redesigned app

Noah remembered the viral sharing work in the milan workspace and asked to enable
it here. Ported its encryption, share preview/success sheet, saved owner controls,
Worker/D1 source, and regression tests without replacing redesigned session views.
This is the explicitly requested exception to offline-only networking: no background
upload or meeting sync; users preview and publish one curated notes snapshot.
Transcript, coaching, audio, and persisted chat are excluded from the wire payload.

Keep the established Cloudflare service/database and rhinovoice.app routes for
compatibility. Both dev and release default to these HTTPS endpoints, so rebuilding
does not silently point sharing to a missing localhost server. Recipient source is
rebranded to MeetMouse with a meetmouse.com discovery CTA; deployment is still needed
for that source change, since this sandbox has no outbound DNS. Existing live page
branding may remain Rhino until deployed. No real meeting was uploaded in this task.


## 2026-09-20 — Grow through useful, voluntarily forwarded notes

The user asked for maximum respectful virality. Make Send prominent once a user
creates a link, let recipients copy a complete useful recap or forward the complete
private link, and place one MeetMouse invitation after the notes. Copied recaps
include a small attribution that the user can edit in the destination. Preserve
fragment keys during forwarding; cancelled native shares do not silently copy.
No forced signup, contact import, automatic sending, tracking, or referral gates.
Encrypted snapshots, expiry, revocation, and preview remain unchanged. This makes
recipient value the reason to share, without pressuring senders or recipients.


## 2026-09-20 — Durable sharing ownership and consistent recipient appearance

Sharing capabilities are persisted before network I/O and retained on ambiguous
failures. A stable flock lock file protects reload/mutate/atomic-write transactions
across installed and dev processes. Records are keyed by share ID, so creating a
second snapshot never discards the first snapshot's revocation token. Pending
records do not expire locally until explicitly resolved. A Shared links manager
on Meetings retains revocation access after local transcript deletion without
forcing local deletion to require networking.

The Worker keeps empty-ciphertext revocation tombstones until expiry, including for
unknown IDs: a cancelled in-flight upload cannot arrive late and resurrect a link.
No new schema or service is needed. Open meeting notes observe the latest session's
review completion and show its generation state rather than encouraging duplicate
work. The web viewer now follows system appearance using Dorado light/dark tokens,
app-sized headings, neutral surfaces, and restrained green accents; no remote fonts.


## 2026-09-21 — Isolate dependency Git from the push hook environment

The app build passed in the user's Terminal but the SwiftPM ASR rig could not read
its pinned FluidAudio tree. That tree exists; inheriting the app's GIT_DIR reproduces
failed dependency lookup. Clear Git's declared repository-local environment in the
push gate after entering the workspace, so nested dependency commands discover their
own repositories. Also retain full Xcode diagnostics and its exit code instead of
piping the build into grep -q. This preserves the gate rather than skipping tests.

## 2026-09-21 — Bound cancellation storage and retain long-turn evidence

Missing-ID revocations consume the same client-IP quota as share creation because
both allocate database rows. Existing records remain revocable even when that
quota is exhausted; owner-token checks still apply. Tombstones continue to block
late uploads after cancellation.

Long chat excerpts retain their original timestamp/speaker and choose a bounded
window with the most distinct query matches. This preserves late decisions in
coalesced turns while keeping the existing 700-character and total-context caps.

## 2026-09-21 — Ended demo yields the main pane to explicit navigation

A finished demo leaves `hasSession` true with no `savedPath`, which pinned the
main pane to the live view and made the sidebar's Meetings / Coaching progress
buttons silent no-ops. Rejected excluding demos from that branch outright: the
"Demo meeting · Ended" header exists to keep the replayed result visible.
Instead a `leftLiveView` flag records deliberate navigation away and is cleared
when the next session starts, so the demo result persists until the user leaves
it on purpose.

## 2026-09-21 — Explicit BYOK is an optional exception to local inference

The user requested Claude and OpenAI API keys in Settings. Local AI remains the
default; transcription/audio and telemetry policy are unchanged. Settings → AI
requires a text-sharing acknowledgment plus Save and enable. Keys live only in
device-only Keychain; testing uses a synthetic prompt and does not enable cloud.
Direct HTTPS provider requests need no MeetMouse account/backend. OpenAI requests
set store:false, sessions are ephemeral, redirects are refused, and provider
error bodies are never displayed/logged. Provider retention rules still apply.

AIClient wraps existing Ollama completions and the two cloud APIs. The existing
string-based lifecycle pins namespaced cloud model references, preserving its
review/test seams and ensuring local sessions never switch to cloud mid-call.
Cloud references bypass local memory/preload/unload and require the matching
active preference before every request; disabling/switching stops future sends.
In-flight requests cannot be recalled. Built-in signals and transcription survive
cloud failure. Initial model choices favor small, fast models for recurring
coaching, with one larger option per provider. No subscription-login support.

## 2026-09-21 — Share notes prepares missing notes in one click

Share notes now generates missing AI notes with the configured provider and opens
its preview on completion. It waits for an active review instead of duplicating it;
failed background reviews can fall through to explicit generation. Generation lives
on the meeting view rather than the Notes tab so switching tabs cannot restart it.
Unavailable AI/empty results show errors and allow retry. Existing curated notes
open immediately; encryption and explicit Create private link remain unchanged.


## 2026-09-21 — Share notes directly prepares the private link

The user explicitly requested skipping Create private link and going directly
to the ready/copied screen. Share notes now authorizes creation of the curated,
encrypted 30-day snapshot; no second preview confirmation is required. Show a
brief progress state and explicit retry on failure, retaining durable pending
ownership and all existing payload exclusions. Existing shared-link controls
remain available. This supersedes the prior mandatory preview checkpoint.

## 2026-09-21 — Merge automatic note generation with direct sharing

Preserve main's explicitly authorized direct-link flow while retaining this branch's
missing-note generation, duplicate-request guard, and retryable errors. Once notes
are ready, the existing sharing sheet creates/copies the encrypted snapshot; there
is no restored preview checkpoint. Update help text and changelog to match.

## 2026-09-23 — Notes is the default for saved meetings

The user wants meeting notes immediately after a call rather than the meetings
home or empty chat. Saved meeting details now default to Notes; transcript search
continues to open Transcript, and Chat remains available as a tab. Observe the
post-session flag on initial window presentation too, so calls ended with the
window closed still open their saved detail. Skip that initial replay while a
call is live: the flag and saved path outlive the next Start, so they would
cover the live transcript with the previous meeting. This supersedes the September 17
Chat-default choice without changing capture, saving, or review generation.

## 2026-09-23 — Claude subscription through the official local CLI

User explicitly requested enabling their Claude account for in-app coaching and
reviews. Add a separate Claude account provider to shared AIClient, retaining
local defaults and the existing consent/pinned-provider checks. Anthropic's
current support notice says CLI/SDK subscription usage continues while its planned
billing changes are paused:
https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan

Use the installed official CLI (minimum 2.1.280, which supports safe mode), never
extract tokens or build a private OAuth client. Subscription auth is verified on
each completion; inherited API/provider/proxy/debug settings are excluded. Safe
mode, no tools, strict empty MCP, no skills/browser integration or file-mention expansion, no session
persistence and disabled nonessential traffic prevent coding-agent behavior.
Prompts travel on stdin, not argv/files. Bound output, terminate only the owned
process on timeout/cancellation, and redact raw CLI failures. Haiku is the default
for latency; Sonnet is optional. CLI/plan limits remain provider-controlled.
The UI's sample test is the only explicit path that bypasses meeting-text consent.

The installed release is actively recording during implementation. Do not replace,
restart, or change its running session mid-call. Official browser login and live
synthetic Haiku/Sonnet checks subsequently succeeded. At the user's explicit
request, save Claude account / Haiku for the next launch of the updated build;
the old running release/session remains local. No real meeting content was sent.

### Claude account: hard output cap far above the soft target; reject multi-turn results (2026-09-23)
Root cause of the truncated long-meeting notes: when a reply exceeds
CLAUDE_CODE_MAX_OUTPUT_TOKENS, CLI 2.1.280 silently continues in new turns and
`--output-format json` reports success (`stop_reason: end_turn`, `num_turns: 3`)
with `result` holding only the last turn — e.g. only NEXT MEETING FOCUS. Verified
with a synthetic five-section prompt: cap 256 → only section five; cap 8192 → all
five, `num_turns: 1`. The cap is now max(8192, 4× budget) as a runaway guard only
(length is steered by the prompt's soft target), and `parse` requires
`num_turns == 1` so any recovery fails loudly instead of saving partial notes.


## 2026-09-24 — Compact ambient overlay with cumulative share edges

The user selected a 144 × 44 bubble with no speaker labels. Use 7-point green
(You) and blue (Them) edges, filled top-down by session share; only the waveform
changes color with the active speaker. Reuse TalkStats' existing word-based
estimate, not elapsed meeting time or a new capture-derived metric. Silence does
not add share, and absent/unknown attribution stays unfilled instead of inventing
50/50. The tooltip and accessibility value call this an estimated talk share.
Recognition events drive the decorative waveform, with a 2.5-second expiry;
it is not a raw audio-level/VAD meter and can lag speech recognition.

Nudges and actionable memory/basic-mode notices retain their expanded presentation.
A borderless NSPanel fits its content while anchoring the top-right corner and
preserving saved drag positions. The ambient bubble has a Hide overlay context
menu and accessibility action, keeping a persistent close icon out of the design.

The push gate exposed an existing backtest build-list omission: AIClient now
references ClaudeAccount but bench/backtest.sh did not compile that file. Add
its source to the harness so nudge golden replays can run; no signal behavior
or golden expectations change.


## 2026-09-24 — Delete from saved meeting details

Expose a discreet, accessible trash button beside Export, with a named confirmation
and visible filesystem failures. Remove chat and metadata before the transcript so
cleanup failures leave the meeting available to retry (some sidecars may already
be gone). Preserve the append-only index contract and shared-link ownership so
existing links can still be revoked from Meetings → Shared links, as explained
in the confirmation. Disable deletion during notes/chat generation to avoid racing
writes. Notify the sidebar and clear the latest saved path after successful removal.

## 2026-09-25 — Separate post-capture growth from pre-capture memory reserve

A 16 GB M4 user reported Granite installed but rejected with 5 GB available.
The 3 GB provisional reserve includes capture even though session activation now
reads free + inactive memory after capture initializes. Keep that reserve for
pre-capture callers; explicitly pass a 1 GB growth-only reserve at activation.
Weights and 1.5 billion bytes of runtime overhead remain budgeted separately.
This admits ~2.1 GiB Granite at 5 GiB while still rejecting the original 9B/8 GiB
case. Preload must succeed before pinning, and pressure monitoring remains.
The growth allowance is still a heuristic, not claimed hardware calibration;
this development host has 32 GB, so real 16 GB M4 meeting validation remains.
Use selected/installed wording instead of claiming active/ready before loading,
and explain safety-budget rejection rather than asserting a proven load failure.


## 2026-09-25 — Semantic meeting titles, no new keyword guesses

The screenshot's “Spanish · spanish & team” comes from the sidebar's frequency
heuristic, which confuses capitalized words and mentioned people with attendees.
Stop creating those titles; use the date until AI notes provide a purpose-based
name with confirmed participant/company context. Keep the legacy heuristic frozen
for recognizing and upgrading existing machine titles when notes are regenerated.
Record new AI titles in a header comment so regeneration can improve them; manual
renames/clears remove that provenance. Existing unmarked non-heuristic names remain
protected because their origin is ambiguous. No extra AI requests or provider changes.

Legacy topic order varied across launches because dictionary ties were unsorted.
Migration compares the topic words independent of order while requiring the same
participant prefix; otherwise real old keyword titles can be stranded.

## 2026-09-29 — SEO landing pages: /best/ hub, no duplicate intents

Use-case pages ("best X for Y") live in `docs/best/`. New head-to-heads are
"MeetMouse vs X" first; third-party "X vs Y" pages (e.g. Granola vs Fireflies)
are kept as traffic plays that pitch MeetMouse in "The part neither fixes".
`docs/alternatives/` is only a hub indexing every comparison and Granola/Fathom page. Before adding a page, check its search intent against the
existing blog posts — a first draft of "Fathom without a bot", "private Granola/
Fathom alternative", "Granola without a subscription", "offline transcription for
Mac", and two "for sales" alternative pages was cut because
`blog/ai-notetaker-without-bot`, `blog/private-ai-meeting-notes`,
`blog/free-granola-alternatives`, and `best/ai-meeting-assistant-for-sales-calls`
already own those intents. Voice follows the live posts (first person, disclosure
up front, competitors win where they win, refund line); MeetMouse claims stick to
what the homepage states. No compliance claims (HIPAA, legal ethics) on vertical pages.

## 2026-09-30 — Marketing pages are generated from one template, shared with Rhino Voice

`/best`, `/compare`, `/blog` and the hubs were hand-written HTML with inline styles,
so each page drifted and none matched the homepage. They are now built by
`site/build.py` from data (`site/content/best.py`, `compare.py`, `links.py`) and
freeform fragments (`site/articles/*.html`, extracted once from the old pages),
styled by one `docs/site.css` ported from rhinovoice.app's doc pages (same tokens,
green accent). This copies Rhino's 2026-09-17/09-29 decisions: page = content
object, one component owns breadcrumb, answer box, table, JSON-LD, buy form,
checked-on note and cross-links, and a single page list drives hubs, llms.txt and
the check. `site/build.py --check` (run by deploy-site.yml before every deploy)
fails on broken internal links, invalid JSON-LD, stale output, sitemap gaps, or a
guide without a "mine" pick. Writing and cross-linking rules live in
`SITE-PLAYBOOK.md`, kept identical in both repos. Invented anecdotes were removed
from the guides per the playbook (Rhino's "no invented anecdotes" rule).


## 2026-09-30 — AI notes run automatically without live coaching

The user had to click Regenerate with AI after meetings to get useful notes.
Automatic review required a model pinned during capture, so coaching-off and
basic-mode meetings silently received deterministic notes. Post-call review now
prepares AI independently using the saved-detail regeneration preparation path
when nothing was pinned. This supersedes the older "no LLM unless I ask" meaning
of coaching-off: the toggle controls live coaching, while notes run after capture
stops. Existing pinned providers remain stable; AIClient still checks cloud consent.
No automatic model downloads or new cloud enablement. Failure/empty output keeps a
basic recap and a retry message. A generation identity prevents delayed completions
from overwriting another meeting, and local notes models are unloaded on completion.


## 2026-10-01 — Independent talk bubble placement and shape

Keep Floating + Horizontal as defaults so existing bubble positioning survives.
Right edge pins the panel to the vertical center of the display’s usable right
edge and disables dragging; switching back restores the saved floating position.
Docking, resizing, and display changes never overwrite that position. Placement
and shape are independent and apply live. Vertical stacks the waveform and timer
with the same You/Them share edges; actionable notices still use the readable
expanded card instead of squeezing text into a narrow column.


## 2026-10-01 — Slim vertical bubble and flush physical edge

User found the 76-point vertical bubble bulky and docking insufficiently close.
Reduce it to 44 × 96 with 4-point share edges and a smaller scalable timer.
Docked placement now uses the physical screen’s right edge, not visibleFrame
(which reserves room for a side Dock), removes the 6-point trailing inset,
and squares the compact bubble’s trailing corners to look attached. Keep the
usable vertical midpoint and preserve floating position memory.


## 2026-10-01 — Re-anchor after native hosting resizes

Live inspection found a 50-point panel at x=2084 on a 2240-point screen, a
106-point gap equal to its initial 156-to-50 width change. NSHostingView can
resize outside fitContent while keeping the left edge. Observe native didResize,
re-anchor docked panels even when fitContent sees the same size, and position
after ordering front. Native hosting and expanded/compact resize checks now
verify zero edge gap. Reapplying Floating → Right edge corrected the currently
running meeting without restarting it; permanent code takes effect on relaunch.


## 2026-10-01 — Rounded docked bubble, shorter vertical shape

User prefers a bubble silhouette over squared attachment corners. Restore all
four 16-point corners even when docked, retain zero trailing inset and physical
edge anchoring, and shorten vertical height from 96 to 84 points (width stays 44).


## 2026-10-01 — Ship vertical/right-edge as the default

After live review, the user approved the slim rounded bubble and asked to make
it the default and ship. Missing/invalid placement and layout preferences now
resolve to Right edge and Vertical. Existing explicit selections remain intact;
no migration overwrites a user’s choice. Release 0.28.0 includes the automatic
AI notes change already merged on main.

## 2026-10-01 — Meeting language: opt-in Auto-detect + mid-call switch (amends 2026-08-12)
User feedback (multilingual users changing Settings before every call; Granola
offers multi-language mode plus an in-meeting switch). The 2026-08-12 policy
stands for the default: Mac language → English stays the default, because v2
English accuracy and full English coaching matter most to most users. What
changes:

- **Auto-detect is an explicit option**, not the default. It is Parakeet v3
  with *no* script hint — v3 already identifies the language per window; the
  hint was only a Latin/Cyrillic/Greek token filter. It runs as a non-English
  session (multilingual-safe signals only). Intel resolves it to English.
- **The session language may change mid-call, but only from the live header.**
  Settings changes still never touch a running call. Same-model switches (any
  v3 language ↔ Auto) only retarget the decoder hint. v2↔v3 holds both
  Parakeet pipelines (audio keeps buffering; the whole tick is the in-flight
  unit so no window is cleared then sent to a model being unloaded), swaps the
  single loaded model, then transcribes the held audio with the new one. A
  missing v3 downloads while the current engine keeps transcribing. English
  with v2 not on disk stays on v3 (it hears English) rather than blocking on a
  download. Failure reloads the old model and keeps the old language.
- **Coaching downgrade is one-way within a call.** Switching to a non-English
  language drops the English-tuned monitors; switching back does not re-arm
  them, because their turn history now holds non-English text.
- **Every language control remembers the pick** (like Granola) and feeds a
  three-item recent list, so a trilingual user's languages are one click away.
- **Detection is text-only, on-device NLLanguageRecognizer**, constrained to
  the 25 languages with a 0.6 confidence floor. Tested on meeting lines: all
  2+ word sentences correct except Slovenian→Croatian; one-word lines fall
  below the floor. It names what Auto hears, tags lines only when ≥2 languages
  each hold ≥15% of words, and picks the notes language for Auto/switched
  meetings. Those save `**Language:** auto` and regeneration re-detects.
- **Notes language** is a two-way setting (meeting's language / English):
  cheap, and the one Granola option multilingual teams rely on.
- **Parakeet model loads are serialized; the last request wins.** A mid-call
  switch's load can outlive its meeting. Before this, a new meeting starting in
  that window raced the stale load on the shared engine, and if the stale one
  finished last, every transcribe in the new meeting returned nil. The switch
  also skips the load if the meeting stopped during the hold, and a pipeline's
  final flush waits for the hold to end so it isn't sent to an unloaded model.

## 2026-10-02 — Ranked alternatives pages live in site/build.py

- The ranked "<tool> alternatives" posts (PR #29) were a standalone generator
  (scripts/build-alternatives.py) with their own chrome and CSS. Merging main's
  one-template site, their data moved to `site/content/alternatives.py` and
  `render_alternatives()` in `site/build.py` renders them with the shared
  header/footer, breadcrumb, answer box, compare-table, pick cards and FAQ
  blocks. The old freeform fragments and the standalone script are gone.
- MeetMouse is marked with the playbook's "mine" badge instead of a
  "Best overall" pill; its rank position already says where it lands.
- Blog posts get a founder byline with photo (`.byline` in docs/site.css);
  comparisons and guides keep the dek-only disclosure.
- Facts: Granola free = 30 days of meeting history (not a 25-note cap);
  tl;dv free keeps data up to 3 months, AI notes on 10 meetings, Pro
  $29/seat/month. Applied in best.py, compare.py and every article.

## 2026-10-05 — Echo removal requires ordered phrase evidence

A synthetic French coaching exchange reproduced the reported pattern: after
"Vous ne voulez pas rester dans cette équipe ?", the reply "Non. Je veux rester
dans cette équipe." was saved as only "Non." The old 60% pooled-word rule ignored
order, sentence boundaries, and repeated-word counts. Replace it with token edit
distance against a contiguous span of one far-side utterance: at most 25% edits,
exact matching for 3–4 tokens, and the existing exemption for 1–2 tokens. The
budget retains existing contraction/number ASR divergence fixtures while saving
the reproduced reply. This is a conservative text heuristic, not proof that two
similar phrases are acoustic echo; genuine near-identical repetitions can still
be ambiguous, and more degraded echo may survive. Real-call quality remains to
be checked before release; the customer's actual cause is not yet established.

Store each far utterance and each complete partial hypothesis as one ordered
phrase, not split per sentence: ordered contiguous matching already blocks
pooling, and degraded echo often loses the far side's punctuation, so a mic
sentence can span two far sentences (per-sentence storage let that echo through
as "You"). Keep partial hypotheses separate so revisions cannot form invented
phrases. Preserve prefix token timestamps when partials grow, so old words don't
become recent evidence again. Enforce retention at read time even after far-side
speech stops. Added false-positive, echo, revision, and timing regressions; no
microphone selection, audio thresholds, language policy, or networking changes.

## 2026-10-06 — Window-scoped, per-meeting speaker snapshots
The user requested a few discreet, opt-in screenshots to improve speaker naming.
Consent is per meeting and pins an explicitly selected window/title/owner, rather
than a persistent permission to scan the desktop. Six snapshots maximum, 15 seconds
apart, no focus changes or sound; macOS capture indicators remain visible. Images
and raw OCR never touch disk, logs, the pasteboard, or AIClient, including when
cloud AI is enabled. Only candidate names/timestamps live in session memory.

The first adapter recognizes complete green/yellow Zoom-style tile outlines and
reads a single name along the tile's bottom edge using local Vision OCR. Side
borders are measured at mid-height and corner arcs skipped, because Zoom's tiles
have rounded corners (a square-only check never fired at radius ≥ 8px). Unsupported
layouts simply produce no match. Two samples must agree with one finalized remote
voice away from transitions; overlaps and conflicting names veto suggestions.
Recompute against revised diarization and late mic text. Keep the existing one-tap
confirmation before transcript renaming or voice-profile enrollment: screenshots
provide evidence, not proof of identity. This does not repair diarization itself.
Real-call layout/accuracy validation remains necessary before release.

## 2026-10-06 — Automatically select a unique meeting window
User requested removing manual window selection. Reuse meeting-window heuristics
for Zoom, Meet, Hangouts, Slack huddles and FaceTime; when exactly one visible
candidate exists, show its app/title in consent and preselect it. No screenshot
is taken before Allow. Multiple candidates or unrecognized windows retain manual
selection, rather than guessing from window order/frontmost app. The selected
window remains pinned for the run; detection does not silently switch targets.
This improves selection only; screenshot OCR still supports Zoom-style outlines.

## 2026-10-07 — A silent mic is surfaced, not just rebuilt

A customer's log (v0.24.0–v0.29.0) showed mic RMS exactly 0.0000 in every
session and 1,831 silent "zero-audio zombie" rebuilds; the transcript had no
"You" lines and nothing told her. The fix was on her Mac (mic input/permission),
not in the echo filter. `MicSilenceMonitor` now warns after 30 s without one
non-zero mic sample since session start — rebuilds don't restart that clock,
because the question is how long we've gone without hearing the user, not how
long one capture lived. Exact zero is the signal (a live room never reads 0),
so a quiet mic does not trigger it — but a hardware-muted mic (mute button,
input volume 0) also reads exactly 0, so the warning is dismissible until the
mic is heard again or its cause changes. A dead device that stops delivering
buffers counts as silence from its last buffer. Denied access (re-read every
watchdog tick, since the prompt can be answered mid-call) warns immediately
with its own copy. Suppression follows whether an Apple call holds the mic
*now* (re-checked each zero-audio rebuild), not `isAppleCall`, which dual
sessions never set and which never clears. Real audio clears the warning. The
tap (clear) and watchdog (show) both publish, so the main actor re-reads the
current state on delivery instead of carrying a value — otherwise a stale
"can't hear" could land after the clear and stick. The warning names the
system default input (the AUHAL reports a private "CADefaultDeviceAggregate"),
and session start now logs mic permission + device so the next field log
answers "which mic, allowed or not" directly. Rebuild cadence is unchanged.


## 2026-10-07 — Remembered opt-in for automatic speaker snapshots
User explicitly requested speaker-name snapshots automatically when meetings start.
Amends per-meeting consent: a disclosed, default-off preference can authorize future
meetings. Detect only a unique recognized window after system audio starts; ambiguity
requires manual selection. Keep window pinning, six attempts per meeting, local-only
OCR, no stored images, and confirmation before naming. Enable the preference for
this user; do not restart their active meeting.


## 2026-10-08 — Share links mint on meetmouse.com; rhinovoice.app stays as a legacy route
A recipient read a rhinovoice.app share link as a different product
and asked whether he should buy Rhino Voice. The app now defaults both the viewer
and API base to meetmouse.com; the same Worker and D1 database serve both hosts,
with the rhinovoice.app routes kept so pre-change links and their revocation
tokens keep working. No new service or database. Both zones are in the same
Cloudflare account (verified via the API); the release token must carry Workers
Routes on the meetmouse.com zone or the Worker deploy step fails loudly.

## 2026-10-08 — System audio rebuilds itself instead of going mic-only
Field report: a Teams call on a headset lost the other person for 30 minutes
while the UI kept saying "Listening (you + them)". Before, a stopped SCK stream
flipped the session to mic-only permanently, and a stream that stalled without
erroring was never noticed. Measured 2026-10-08: SCK delivers ~53 audio buffers/s
during total silence, so "no buffers for 5s" is a reliable dead-stream signal —
the same backstop the mic path uses. Now: a 3s watchdog rebuilds a quiet stream;
didStopWithError rebuilds instead of giving up. A default-output-device change
is only logged: measured the same day, SCK kept delivering real audio across a
speakers ↔ virtual-device switch, so a proactive rebuild would only add a gap
(it was built, then removed on that evidence). Three failed
or silent rebuilds degrade the session to mic-only (arbiter veto, echo filter
stand-down, visual assistance off) while retries continue with capped backoff;
success flips it back. The far-side diarizer gets the dead stretch backfilled
with silence so segment times stay aligned. Not reproduced on real hardware yet —
scenario 5b in tests/calls-manual.md covers it.
## 2026-10-09 — Meeting windows match by bundle id, owner name is a fallback
Auto-stop had silently stopped working for Zoom: every Zoom session since at
least 2026-10-07 logged `end-watch … windowSeen=false`, because Zoom
Workplace 7.x reports its CGWindowList owner as "Zoom" while the heuristic
matched the literal "zoom.us". Without a seen window the detector can only
end on a mic release, and a Zoom that keeps the input warm after the call
never releases it. `WindowInfo` now carries the owner's bundle id (resolved
from the window's owner PID; SCK's owning app for speaker snapshots), and
Zoom/Slack/FaceTime match on `us.zoom.xos` / `com.tinyspeck.slackmacgap` /
`com.apple.FaceTime` first, name second — a resolved id for another app never
falls through to the name check, so a Notes window titled "Zoom Meeting"
stays non-meeting. Browser windows keep name matching (Chrome's owner name
has been stable; the title is what identifies a Meet tab).

## 2026-10-09 — /tmp/mc_debug.log opens with O_APPEND
The log was opened as a plain write handle and seeked to the end once, so
each process kept a private offset: the installed app, a dev build and every
tests/* binary overwrote each other's lines, and a truncation left the app
writing 5 MB past the new end (NUL padding). The log that should have shown
the auto-stop failure was mostly test output. O_APPEND makes every write land
at the current end atomically across processes; the reopen-when-deleted
behavior is unchanged.


## 2026-10-09 — One-on-one roster evidence for speaker snapshots
A real 1:1 Zoom call in screen-share layout showed two filmstrip tiles with name
labels but no active-speaker outline, so the outline adapter read nothing. Add a
second, weaker evidence type: who is present, not who is talking. Anchor on the
user's own tile label (new "Your name on calls" setting; NSFullUserName is only a
fallback — on the maintainer's Mac it is "Home Mac"). Keep only white-on-dark
labels in the anchor's column (filmstrip) or, when the column is empty, its row
(two-tile gallery), at a similar text size. The column preference and the colour
test exist because the real screenshot's shared doc had a dark-mode bookmarks bar
at label size and a doc row level with the user's tile. Suggest only when ≥2
snapshots ≥10 s apart all show the same single other name AND diarization has
exactly one remote voice (Them N); any second visible name or voice vetoes, and
outline evidence outranks roster evidence. Still a one-tap suggestion, never an
automatic rename. Speaker view (big remote tile + floating self) does not align
and stays unsupported.

## 2026-10-17 — MeetMouse goes free (Rhino's model)

Noah: "make meetmouse the same as rhinovoice… free usage but you can refer or some limit." Decided:
unlimited first 7 days, then 3 meetings/week (Monday reset), counted at Stop when the session has
words. Only *starting* a meeting is refused; notes/transcripts/search/chat are never locked (a
deliberate contrast with Granola's 30-day history cap). Unlock = invite 2 friends (per-install code,
meetmouse.com/r/<code>, counted in the web-share Worker's D1 `referral_clicks`), $20 PayPal (code
MOUSE-5KC5-7EDA on /thanks, SHA-256 in UsageGate.swift), or an AppSumo code (bundled
docs/appsumo-hashes.json). Honor-based and local-only like Rhino: no network calls from the app.
Grandfathering: any install with `hasSeenDemo` or saved sessions at first launch of this build is
unlocked (the app was paid-only, and paid vs. pirated can't be told apart). The old shared-coupon
"give 3 copies" invite and its after-2nd-meeting popup are removed (no popup, per Noah's Rhino call).
Site CTAs go to /get (Worker: counts, then 302s to the newest DMG); this overrides the 2026-10-02
"keep 'Buy — $20'" note because Noah asked for free. 30-day refund pitch dropped from copy: the free
tier is the try-first.

## 2026-10-20 — SEO pages from Search Console + download CTA in the top third

- Pages picked from GSC (Jul 21–Oct 19): Fireflies vs Otter (~55 impressions across variants, pos ~80), Fathom alternatives/pricing (~45, pos 66–91), financial advisors (~35), interview note takers (~30, new page), lawyers long-tail (pos 7–9, FAQ answers). Pricing pages for Fathom, Granola, Otter target buyers comparing plans.
- Competitor prices re-read from each vendor's own pricing page on Oct 20 (fathom.ai, granola.ai, otter.ai, fireflies.ai). tl;dv's page didn't render its prices to a plain fetch, so tl;dv paid prices are now described without a number until someone checks it in a browser.
- Fathom now lists bot-free capture (beta) on its free plan, and Otter lists "call objectives + live coaching". Edited pages say so; older pages still say "Fathom joins as a bot" and imply only MeetMouse coaches live. Fix those when touched.
- Every generated page now has a "Download MeetMouse free" button right under the TL;DR (Noah's rule: CTA in the top third, desktop and mobile). The mobile header was hiding its own Download button (`nav > a` matched it); it now stays visible.

## 2026-10-20 — AI meeting coach head page, first Spanish page, Otter/Poised facts
- New /best/ai-meeting-coach targets "meeting coach" / "meetingcoach" searches (GSC: pos 5–7, the old brand name). It's the broad page; /best/meeting-coach-for-managers stays the 1:1 page and is linked from it. It names the five default cues from DefaultBuiltins.cut and says the rest are off by default. The homepage still mentions "someone got cut off" and "a buried worry", which are off by default; flagged, not changed here.
- First Spanish page, /es/alternativas-a-fathom (GSC: "alternativa a fathom"). Rendered by render_es from site/content/es.py with minimal Spanish chrome, not a translated site. hreflang en/es/x-default sits in both heads and in the sitemap (build-sitemap.py reads it from the page head). It says plainly that the menus are English and that live coaching in non-English meetings is limited to language-neutral cues (CHANGELOG 0.19.0).
- Otter now advertises a bot-free desktop app (otter.ai, Oct 20). Every "Otter always joins as a bot" claim now says "by default". Poised's coach is a free trial then Pro $19/mo ($13 annual), so its "free tier" claims were replaced. tl;dv prices are back ($29/seat, $18 annual) now that they've been verified in a browser.

## 2026-10-20 — Ask to share at the recap, never post for the user

Sharing was ~5 notes/week (33 total since Sep 21). Noah: "ask at the right moment for meetmouse
share" and he dislikes tools that go viral by posting into Slack or the meeting chat. So: one quiet
inline card on the Notes tab ("Send these notes to the people in the meeting?" + Copy share link),
only for a meeting from the last 24h that has real AI notes and no link yet. Shown until the user
shares or dismisses it for that meeting; 3 dismissals in a row turn it off for good (any share resets
the streak). The button runs the normal Share notes flow; nothing is ever sent or posted
automatically. Rules live in Models/SharePrompt.swift (tests/sharing/share_prompt.swift). The shared
note viewer now says "Notes by MeetMouse · Free meeting notes for Mac, no bot joins the call" and links
to meetmouse.com/?src=shared-note.

## 2026-10-20 — Global shortcut opens the existing main window
Use Control–Command–M, enabled by default with an opt-out in General settings.
Not Control–Option–M: Control–Option is VoiceOver's modifier and VO-M is its
"move to menu bar" command, which a default-on global hotkey would steal. Also
avoided Option–Command–M (Minimize All) and Command–Shift–M (Chrome profiles,
Mail mailbox list); ⌃⌘M is not a macOS system shortcut.
Register a Carbon hotkey from the always-alive menu-bar label so it works while
another app is active and after the main window closes, without Accessibility
permission or a keyboard monitor. Reuse SwiftUI's existing main-window action;
never start recording as a side effect. A fully quit app cannot receive hotkeys;
the existing launch-at-login option keeps the menu-bar app available. Surface
registration conflicts in settings and release the key/handler before toggling
or reconfiguring, so retries and disabling work without restarting the app.

## 2026-10-27: Built-in speakers: suggest headphones, don't guess a software fix yet

Field reports Oct 15 to 21 (3 users, v0.31 to v0.33, MacBook speakers, no
headphones): the far side's words labeled "You" (even while muted), and both
sides blended into one block. Read the capture path for a code-level cause:

- Voice processing is off on purpose (2026-08 decision: it ducks the call and
  forces call-mode formats), so on open speakers the mic hears the far side
  at speech level. The file header still claimed it was on; corrected.
- The bleed gate keys on absolute mic energy: it drops a mic chunk only when
  the mic has been below 0.005 RMS for 3 s at delivery. The mic pipeline only
  transcribes audio above 0.006, so any bleed loud enough to transcribe also
  keeps the mic "loud": the gate cannot fire during active bleed. It catches
  only chunks that commit late.
- EchoFilter is a text match against far-side partials (25% edit budget,
  exact match for 3 to 4 word sentences). Speaker-to-mic echo transcribes
  worse than the clean system stream, and the mic (0.9 s commit gap) can
  commit before the far pipeline (2.0 s gap, partial refresh every 2 to 3
  ticks on long windows) has published the matching words. Mixed sentences
  (user + echo with no punctuation between) fail the match and stay "You".

No change here is small AND verifiable without real hardware: an energy
gate that needs "near-only" mic energy would drop real double-talk and
backchannels; delaying mic delivery to let far partials catch up changes
transcript timing for every session. So this change is the mitigation:
detect built-in speakers (default output transport 'bltn' and data source
not 'hdpn', checked at start, on default-device change and every 3 s via the
system-audio watchdog, since a jack plug changes only the data source) and
show a one-line, per-meeting dismissible "use headphones" tip in the live
view. Only in dual-channel sessions: in mic-only and Apple-call sessions
speakers are the supported setup. External/USB/HDMI speakers are not
flagged (could be headphones; no reliable signal). Known undetected setups:
aggregate and multi-output devices (transport is not built-in even when they
play through the Mac's speakers) and Studio Display speakers (USB/DisplayPort
transport). Apple Silicon wired headphones are a separate built-in device,
excluded by UID ("BuiltInHeadphoneOutputDevice"). The tip copy is hedged
("On a call through your Mac's speakers?") because a meeting app can route
its audio to another device than the Mac default. Follow-ups to evaluate
with real recordings: a relative (mic vs system) energy gate, and holding a
mic commit up to ~2 s while the far side is active so EchoFilter sees the
far partials. Manual check: tests/calls-manual.md scenario 8.

## 2026-11-04 — Advanced live coaching defaults off for new installs

Noah: the product story is smooth, low-RAM calls for most people, with AI for
notes afterward. So the toggle is named "Advanced live coaching" and states its
cost wherever it can be turned on, using the model's size plus the fit rules'
runtime overhead (an estimate, not a measurement). In onboarding it is a switch,
not a checklist row, so leaving it off doesn't read as unfinished setup.

Noah: most in-call coaching doesn't need an LLM; a connected Claude account after
the meeting is the better experience. The evidence agrees: the model is the app's
largest measured memory cost (7.19 GB resident on a 32 GB Mac), and one 72-minute
call made 62 LLM passes with zero nudges. Reverses the default in the 2026-08-18
entry, which kept default-on for everyone.

New installs get coaching off and no automatic model pull. Installs with any sign
of prior use (hasSeenDemo, the pull flag, saved sessions, installed models) keep
coaching on unless they turned it off: silently removing a feature someone relies
on is a worse surprise than a heavier default. The value is stored on first read
because those signals turn true during onboarding.

The checklist had been stranded behind Coaching progress since the chat-first home
became the front door, so a new person never saw it. It now also fills the home
screen's empty state, or the new Claude row would go unseen.

Claude account stays an explicit two-step opt-in (sign in, then a separate Turn on
with the data disclosure) because connecting must not by itself permit sending
meeting text. Local download stays alongside it because Claude account needs the
Claude Code CLI, which most non-developers don't have; local notes load after the
call and unload when done. Without the CLI the local download is the main action
and Claude is a quiet link, so nobody hits a dead-end error on the main path. Known costs of coaching off: speaker names inferred
from conversation stop (SpeakerNameInference only runs with a pinned coach), custom
semantic rubric signals don't fire, and non-English calls drop to Talk Time, Voice
Share and Overrun.

## 2026-10-20 — Google Meet speaker outlines are a separate OCR adapter

The user's Zoom snapshots ran with hidden tile names. Enabled Zoom's persistent
name display with explicit approval and visually verified both labels; this is
not proof of a name suggestion. Window discovery already recognized Google Meet,
but OCR only accepted Zoom green/yellow borders. Add blue-outline recognition
only for recognized Meet browser windows, retaining full-border geometry, one
highlight, repeated samples, voice alignment and confirmation. Google's docs
describe outlined speaking tiles and blue outlines on both paired interpreter
tiles (https://support.google.com/a/users/answer/9850339 and
https://support.google.com/meet/answer/14074665); multiple outlines remain a veto.

Do not reuse Zoom's roster fallback for Meet: Meet's self label and dynamic
layouts need their own validated adapter. A Meet "You" label cannot name remote
audio. Keep the six-request meeting cap and local-only image handling; exhausted
feedback offers manual naming rather than implying a visibility change retries.
Synthetic Vision checks establish supported geometry, not live-call accuracy.

## 2026-10-20 — Find a call by switching to it; support the Meet PWA

Live inspection found the user's Chrome-installed Google Meet window has owner
`Google Meet` and title `Google Meet - Meet - <code>`, which the browser-only
heuristic rejected. Recognize that app/title combination, retaining rejection
of its home screen and unrelated resolved bundle IDs. It uses the Meet OCR
adapter and shared meeting detection, rather than silently falling back to Zoom.

The user finds the all-window dropdown difficult. Show recognized call windows
as direct choices and put the full list behind a disclosure. Also offer an
explicit five-second switch-to-call action: read the front app's first normal
window, require it to be a recognized call, then return to the consent sheet.
Do not scan behind an unrelated front browser window, pick between multiple
calls automatically, or capture previews before Allow. This keeps selection
easy without widening screenshot consent or the six-snapshot budget.

## 2026-11-04 — Name suggestions go on the talk bubble; platform colors are measured
On a real Zoom call the suggestion was right but sat in the main window behind
the call. Show the next suggestion as a Yes/No card beside the bubble, for every
suggestion kind since all share one confirm path. It opens toward the screen so
the bubble doesn't move, honors a closed overlay, and the transcript bar stays.
That call also saved the guest's name with a wrong leading l: Vision reads a
sans-serif capital I as l, and confirming a name also saves it to a voice
profile. Restore I for a leading lowercase l before a consonant, excepting
Lloyd/Llewellyn.

While a suggestion card is up, repeat clicks are ignored and don't open the main
window. The next card lands under the cursor, so a second quick click must not
answer a suggestion the user hasn't read or cover the call. The first click of
the sequence decides, because answering the last card leaves none showing.

Participant names from real calls stay out of this public repo: use made-up
names in tests and "a guest" in docs.

Microsoft and Slack docs don't state active-speaker styling or call-window
titles. Don't add Teams or Slack adapters from guesses: measure them on real
calls first. Google Meet refuses an automated guest ("You can't join this video
call"); that is an anti-automation control, so don't evade it. Live checks need
a real second participant or a browser the platform allows, and a free desktop.

## 2026-11-04 — Real meeting transcripts and room codes stay out of this public repo
The repo is public and carried real meeting transcripts naming participants, plus
Meet room codes from live testing. Deleted the leadership and Zoom samples (no test
reads them) and replaced the room codes. They remain in git history and in forks
until that is cleaned separately. Use made-up transcripts and codes in fixtures.

## 2026-11-04 — Scrub real names from the public repo; drop the real-call benchmark
Removed the last committed real call from `bench/asr-corpus/` and made that folder
gitignored, so real pairs can still be benchmarked locally. CI's scorecard now has
no real-call accuracy row until a publishable corpus exists (a staged call); the
old rows stay under a neutral name. Real names in tests and comments became made-up
ones, and the review prompt's example was rewritten because it used real-call terms.
All of this remains in git history and forks until cleaned separately.

## 2026-11-08 — Notes budget: whole meeting for cloud, bigger window only on >=32 GB Macs
A customer said notes weren't accurate. The prompt trimmed every transcript over
32K characters (~40 minutes) to its first 10K and last 22K, and Regenerate sent an
empty context. On a made-up 50-minute meeting (`bench/notes/`) the trimmed prompt
caught 0 of 6 mid-meeting decisions on qwen3.5:9b and invented a deadline; untrimmed
with goal and guests it caught 6 of 6. Rules (`ReviewBudget` in PromptBuilder.swift):
- Cloud (Claude account, Claude API, OpenAI): no trim up to 400K characters (a guard
  against all-day captures, ~100K tokens, inside every supported model's window).
- Local on >=32 GB: 72K characters in a 24K-token window. Notes run after capture
  stops, so the extra KV cache competes only with other apps; the 70% fit rule
  already left room on these Macs. Timeout 480s: a non-streamed local reply over
  ~20K prompt tokens takes minutes on a base M-series chip.
- Local under 32 GB: today's 32K trim in a 12K window, unchanged, because 8-16 GB
  Macs are the ones the RAM-aware model work (2026-08-05/08-11) protected.
The budget depends only on the model reference and installed RAM, not free memory
at that moment, so the prompt and the window it runs in can never disagree.
Regenerate now reads the goal, participants and tendencies back from the file's
`## Pre-Call Context`; that section is now also written when guests were confirmed
without a goal. The bench is informational (`bench/notes/run.sh`), never in the gate.

## 2026-11-08 — Prep lives beside Start; goal is per-meeting
The review said prep was a missed opportunity, but the goal/guests/questions form
already existed and opened only from the meeting-detected pill, while Questions to
Ask sat under Advanced. Now an optional "Add goal / questions" link under Start opens
the same PreCallFormView, which gained "Save for later". Saved prep shows as a small
"Next call" card (Edit / clear). Start stays one click and passes the prepared guests
as confirmed for that call only (`nextCallPrepared`, cleared at Stop). The Advanced
box is gone; anything still pasted there is adopted as prepared questions when the
sidebar appears, so nothing joins a meeting unseen.
The goal is now cleared at Stop like questions. Before, it silently carried into
every later one-click meeting's coaching and notes with nothing on screen showing
it; guests already had this rule (2026-09-02). The ended call's context is kept in
`endedSessionContext` so its own notes still see the goal after Stop clears it.
Verification note: pressing sheet buttons by AX index is unsafe (SwiftUI exposes no
titles there). An index press on the prep sheet started a real capture once; it was
killed within seconds, before anything was saved or sent. Identify buttons by AXHelp,
or avoid sheets that contain Start.

## 2026-11-08 — Home shows what needs attention, read from the files
The review asked for "what needs attention, what comes next and what's completed";
home repeated the sidebar's meeting list. Home now shows (MeetingNotesFile):
- Open follow-ups: unticked next steps from the last 14 days of notes. Ticking one
  rewrites that meeting's `## Review` exactly like the checkbox in its Notes tab.
  Lines are re-identified by index + text, so a changed file is never mis-ticked.
- Recent meetings to look at (7 days): notes not yet opened (opened file names in
  UserDefaults `openedMeetingNotes`), or no AI notes (no topic sections).
The basic recap's "next steps" are quoted transcript lines (`“…” — Speaker, 01:23`);
on the maintainer's real archive they were most of the 119 "follow-ups" a 30-day
window listed, so they're excluded (14 days without them: 35). Captures with fewer
than 6 transcript lines don't get a "Generate notes" row. No statuses, projects or
calendar: everything is derived from what the files already say.

## 2026-11-08 — Notes are editable; one section can be redone; edits are never silently replaced
The review asked to "correct mistakes, refine summaries and regenerate specific
sections"; the only option was regenerating everything. Choices:
- Edit is a markdown editor over the saved `## Review` text (the same shape the file
  stores and MeetingReview.parse reads back), not per-bullet inline editing: one
  code path, nothing the parser can't round-trip, and every field survives.
- A hand edit writes `**Notes edited:** yes` into the file's header block (not into
  the notes, which are copied and shared). While it's there, Regenerate with AI asks
  "Replace your edited notes?" and the Share notes path refuses to regenerate. A
  confirmed regenerate removes the marker.
- Redo section rewrites only the summary, one topic, or the next steps, using the
  same provider, ReviewBudget, saved context and parser as Regenerate, plus a short
  section prompt (PromptBuilder.buildSectionRewritePrompt). It replaces just that
  section and keeps ticks on next steps whose text didn't change. If the notes
  changed while the model worked (a tick, an edit, another meeting opened), the late
  reply is discarded. Redo doesn't set the edited marker; it's AI text the user
  asked for, and the rest of their edits are untouched.
Live check on qwen3.5:9b: a next-steps redo parsed and left every other section
identical. The model still kept a deadline it had invented, so redo is not a fix
for model quality; item 1's whole-transcript budget is.

## 2026-11-09 — Prep is hidden until someone looks for it (amends 2026-11-08)
Noah: about 90% of people won't prep, so a visible "Add goal / questions" link under
Start is default clutter for most to serve a few. The link is gone. The way in is
Start meeting's right-click menu ("Prepare next call…", mentioned in its tooltip),
plus the existing "Start with goal" on the meeting-detected pill. The "Next call"
card appears only after someone saves prep. Questions to Ask stays out of Advanced:
it now lives only in the prep form, so it adds nothing to the default screen.
A chevron on Start was rejected as still visible on every launch.

## 2026-11-09 — Human notes and delayed rewrites preserve saved changes
Saved notes use a parsing mode without the LLM's eight-item limits or preamble
stripping, including reloads and Home checkbox writes. Model replies retain their
existing limits. Section rewrites cancel when the detail view disappears and
compare the full saved file before writing, so another writer's changes win.
Saved next-call prep is honored inside startLive, shared by sidebar, menu bar,
and detection starts; unprepared last-used guests remain unconfirmed.

## 2026-11-10 — Releases pause for approval in a `release` environment
A CHANGELOG.md push to main used to sign, notarize and publish an update that
Sparkle auto-installs on every Mac, using repo-level secrets with no human in
the loop. The `release` job now runs in a GitHub Environment with a required
reviewer (the gate job still runs first, unapproved, so approval comes after
green tests), and the secrets move into that environment. The dispatch version
input goes through `env:` and is validated instead of being interpolated into
the shell. Signing and Cloudflare deploys share one job, so the whole job is
gated; splitting them would limit what a compromised step can reach but was
left out of scope.

Follow-ups after review: the `gate` job gets a read-only token and only
`release` gets contents: write. `run-name` carries the version so auto-release
can match the specific version; if a different release is in flight it fails
loudly rather than dispatching a second one (two releases racing for one
appcast could publish the older version last) or skipping silently. Version
check is a whole-string bash match (a line-wise grep let newlines through into
$GITHUB_OUTPUT). The docs-push site deploy moved to a separate repo-level
Pages-only token, `CLOUDFLARE_PAGES_API_TOKEN`, so the full-power
`CLOUDFLARE_API_TOKEN` can live only in the `release` environment.
## 2026-11-10 — AI notes setup: one flow, Claude Code installed in-app on click
Setup is two choices (Claude account / local model) shared by onboarding, a home card
that stays until AI works, and a sheet behind "Set up AI notes" buttons. Installing Claude
Code runs Anthropic's documented `curl -fsSL https://claude.ai/install.sh | bash` as a fixed
string with a scrubbed environment, only after a click, never sudo, and falls back to the docs
link on failure; the CLI is not bundled. Consent to send meeting text stays an explicit
unticked toggle before `enableCloudAI`. "AI ready" = cloud enabled or a local model
installed. Not done: Settings reorganisation (out of scope), so Settings -> AI keeps its own
Claude controls.

2026-11-10 follow-up: the installer is no longer `curl | bash` in one string. It downloads to a temp file over HTTPS-only curl, checks the exit code and size, then runs bash on the file, each in its own process group that is killed whole on cancel or timeout, so a partial download never executes and cancel really stops it. `cliStatus()` throws on timeout/cancel/launch failure; only a real version below the minimum is "outdated". The local-model choice switches provider only after the download succeeds.

## 2026-11-10 — First-run checklist cut to three rows

Noah: the checklist was "long and confusing". It is now Microphone, Call audio, AI notes, one short line each. Removed: the Transcription engine row (downloads automatically; a slim status line shows only while downloading or after a failure), the Join a meeting row (not an action; nothing depended on it), and the Advanced live coaching toggle (still in Settings -> AI and the sidebar; this reverses the 2026-11-04 choice to show it in onboarding). The AI row shows both buttons inline; the long facts live in the consent and install steps after the click. Consent is unchanged: required and unticked.

## 2026-11-10 — AI setup consent: labelled button plus short disclosure, no checkbox

Noah: the consent step was "a lot of text" and "I have no clue what 'Allow AI features' means". In the setup flow only (checklist row, home card, sheet) the unticked checkbox is replaced by two plain lines (transcripts and notes go to Anthropic; audio stays here; Claude plan limits), plus a third line when advanced live coaching is on, a "What's sent?" popover holding the unchanged `cloudConsentText`, and one primary "Turn on AI notes" button directly under the disclosure. The button click is the explicit opt-in: `enableClaude` takes `userConfirmed`, passed true only by that button, so nothing else can enable cloud AI through the setup model; nothing is sent before the click. Settings -> AI is unchanged (full text, own toggle). Local-model setup has no consent step.

## 2026-11-10 — Short bleed duplicates on built-in speakers (narrows "never filter 1-2 words")

A real call on the Mac's speakers showed the guest's "Okay." twice at the same
moment: You (speaker bleed into the mic) and Them (system audio), You first.
EchoFilter never treats 1-2 word sentences as echo (both sides truly say
"Okay."/"Yeah."), and the bleed gate cannot fire during loud bleed (2026-10-27
entry), so the duplicate survived. This narrows the "never filter 1-2 words"
rule: text alone is still never evidence, but the system channel is.

Rule (`Engine/ShortEchoGate.swift`): only while the output route is the
built-in speakers, system audio is captured (not degraded to mic-only) and the
session is live, a mic line of 1-2 words in total is dropped when every
sentence equals a Them sentence (same normalized words) within 2 s of the mic
span. Mic copy dropped, Them copy kept. Any other route: the gate returns
"deliver" for everything. A short line with no twin is always kept.

Clock and window: both pipelines stamp spans with the wall time of the first
and last voiced buffer minus the same session start, so the channels are
directly comparable. Bleed is acoustically simultaneous, so real twins
overlap; the residual is buffer delivery latency (~85 ms mic tap, tens of ms
SCK) and the voice floors (mic 0.006 catches only the loud core of the bleed,
system 0.002 the whole word, so the mic span sits inside the system one). 2 s
is slack on top of that, and it is the real window: far sentences are placed
on the far side's VOICED time (the gate records system buffers above 0.002,
the Them pipeline's own voice floor), not on the wall-clock span. A Them chunk
with several sentences places each by word offset over its voiced stretches
(+-20% of the voiced time), so "Bye." before a pause does not claim a "Bye."
the user says after it. A sentence first seen in a Them partial is placed on
the voiced audio since the previous partial's snapshot (at most 3 s back),
not on "the 3 s before the partial" (that made the effective window ~5 s and
ate the user's own "Bye." said 3 s after the guest's). Partials are diffed
in order against the previous one: unchanged sentences keep their stamp, a
revised sentence takes the place of the text it replaced, and only trailing
new sentences get a new time (a revision early in a long chunk used to
restamp an old "Yeah." as just said).

Hold, not retract: the mic commits after 0.9 s of silence, the system after
2.0 s plus inference, so the mic copy usually lands first. Retracting would
mean undoing a line that signals, talk stats, turns and possibly a nudge had
already consumed. Instead a short mic line is held, but only when the far
side was voiced during the line's span (+-0.5 s); far audio that starts after
the line does not hold it. Held lines are re-checked on every Them commit and
every new sentence in a Them partial, and released (kept, original
timestamps, the view model inserts by time) as soon as far text arrives at
least 1 s after the line ended without its words: that text was transcribed
from audio including the line, so no twin is coming. Partials tick every 1 s
while the far side talks, so a backchannel said over the guest is typically
released 0-1 s after its mic commit (~0.5 s on average; up to 3 s when the
far window is long and partials are throttled to every 2nd/3rd tick). 3 s is
only the backstop. Route leaving the speakers, or system audio degrading to
mic-only, releases held lines.

Stop: lines leave the hold only on the main thread (the release block hands
them to the session synchronously) or through the session's drain at Stop
(also main, before the save), never through an async hop. Background threads
only drop a line (twin found) or mark it releasable. The drain closes the
gate atomically with submit: a line already in the hold is returned to the
save, a line still passing through deliver is passed straight through, and
nothing is held or released after it (a later release block finds nothing).
A bleed partial matching a known twin is also hidden from the live pending
line.

Known cost: if both people truly say the same 1-2 words within about 2 s of
each other on speakers while the far side is voiced, the user's copy is lost.
A short reply said while the guest is talking appears up to ~1 s late
(3 s worst case). A twin the recognizer only adds after the line was released
stays as a duplicate (we prefer that to losing real words). Mixed chunks (a
short phrase inside a longer mic utterance) are not handled; EchoFilter's
rules still apply there. Not verified on real hardware.

## 2026-11-10 — Window discovery retries; Teams is a recognized call window
A real two-person Zoom call showed "No unique meeting window found" and never
suggested the guest: the session started about 6 s before the Zoom meeting
window existed, and automatic discovery listed windows exactly once. Discovery
now re-checks on a backing-off cadence (2, 3, 5, 8, 13, 20, then every 30 s)
until exactly one recognized call window exists or the session ends. Zero
candidates shows no "choose your call" banner; two or more show it with a
Choose... button and keep checking, so the question withdraws itself. A pinned
window is never swapped automatically: automatic mode resumes discovery only when the pinned
window no longer exists anywhere (CGWindowList by id, so a minimized or
off-Space window counts as present and ends assistance as before); the six
snapshot cap and collected evidence carry over. A manually chosen window never
resumes. Consent, remembered opt-in, local-only OCR and nothing-stored are
unchanged. Discovery logs counts, platform names and a reason to
/tmp/mc_debug.log (only when they change), never titles.
Teams matches by bundle id first (`com.microsoft.teams2`, `com.microsoft.teams`,
read from the installed apps' Info.plist) and in browsers by title. The title
rule is an allowlist, "Meeting with/in ...", "Meeting compact view", "Call with
..." followed by "| Microsoft Teams" (unread badge stripped), English only and
UNVERIFIED against a live call. A denylist of main-window sections was rejected:
a false match turns every auto-stop into "ended?" and makes Zoom calls look
ambiguous. Cost: a meeting titled only by its subject is missed (end-watch falls
back to the 60 s mic path, same as before). Teams has no outline reader, so
it is never screenshotted (automatic or manual) and never ends discovery: a
Teams-only screen keeps re-checking with a "names can't be read" status, and a
readable Zoom/Meet window that opens later is used. Teams plus exactly one
readable call window pins the readable one rather than asking; that is what
happened before Teams was recognized, and the Teams window could never be
captured anyway. Two or more readable windows still ask. Teams browser tabs
also match with Chromium's profile segment and "and N more pages" title
decorations.

Review follow-up (same day). The draft let a bare "Them" receive a roster
suggestion; that was wrong. Bare "Them" means the diarizer has not published
(or never will: Intel, model unavailable), so in a group call every remote
voice is "Them" and "exactly one voice" passed by default: two snapshots of a
tile row showing one other name would have offered that name for all remote
speech and saved a mixed voice as one profile. Roster evidence now needs a
numbered diarizer voice ("Them N") that is the only remote voice in audio and
transcript with at least 20 s of its own diarized speech; bare "Them" never
counts as the voice and never vetoes. No pre-call exception: a confirmed
one-on-one already names remote speech through the display alias, and a
same-name roster suggestion is suppressed, so it would only add a conflicting
name. Manual choice wins: Allow ends discovery and replaces a window
discovery pinned while the sheet was open (the same window keeps its run and
evidence; the six-shot cap carries). An automatic pin is still never swapped
silently.
## Simplified Settings → AI

Settings → AI now offers two choices (Claude account or local model). On the Claude-account path the "Turn on Claude notes" button doubles as consent, with an adjacent sentence saying meeting text goes to Claude, matching onboarding, so the separate consent toggle and Test connection are gone. API-key providers moved under a collapsed "Use an API key instead" group that keeps its explicit consent toggle (keys are billed and less common); Save validates with a sample call before enabling. The data-policy paragraphs collapsed into one "About data" disclosure.

After merging main (#74): when Claude Code is missing, or Connect fails with a setup problem (outdated/broken CLI), the Claude choice shows the shared "Set up AI notes" button, which opens the #74 setup sheet with the in-app installer and its own consent step; "Install it yourself" keeps the docs link. The API-key group uses the shared `cloudConsentText`, and the Claude choice adds the live-coaching line when advanced coaching is on, matching the setup sheet.

## 2026-11-09 — Claude Desktop: merge into claude_desktop_config.json, not a .mcpb extension
Claude's "Add custom connector" dialog only accepts remote HTTPS MCP URLs, so the
stdio helper can't go there. Settings → General → Agent access now has "Add to
Claude Desktop", which merges `mcpServers.meetmouse.command` (the in-bundle
`meetmouse-mcp` path) into the config file (only that key touched; one-time
`.meetmouse-backup`; invalid JSON is never overwritten, snippet is copied instead).
Chose this over a .mcpb Desktop Extension because an extension copies the binary
and would not auto-update with the app; the config points at the bundle path, so
Sparkle updates just work. The app is unsandboxed (ENABLE_APP_SANDBOX NO), so the
direct write is allowed. Logic lives in Engine/ClaudeDesktopConfig.swift, tested by
tests/claude-desktop (wired into push-gate).

## 2026-11-17 — AppSumo code prompt after the welcome sheet

AppSumo buyers redeemed on the site, installed, and never entered their code; the 7-day free week hid it until day 8, when the app locked and the purchase looked broken. Every install that isn't unlocked now gets a one-time "Bought MeetMouse on AppSumo?" sheet. It follows the welcome (or rebrand) sheet when that is dismissed, and waits for the next launch if the demo is running (review on PR #85: new users should meet the welcome/demo first). It is marked shown only once it actually appears, so a closed window can't skip it. Existing free installs see it once on their next launch too, which catches buyers already stuck in the trial. Grandfathered/unlocked installs never see it. A start refused while it is up closes it and raises the limit sheet afterwards. The code box also moved to the top of Get MeetMouse Unlimited and got a direct "Enter AppSumo code…" entry in the sidebar and menu bar.

## 2026-11-23 — Parakeet download: resume rounds + manual fallback, not a mirror (yet)

A user could download Qwen (Ollama registry) and app updates (GitHub) but Parakeet v3 always
failed with "connection lost": the path from their network to Hugging Face's file servers kept
dropping. FluidAudio retries each file 4x and then throws, but keeps `<file>.partial`, so calling
`AsrModels.download` again resumes with Range. `ParakeetDownloadState` now runs up to 6 rounds on
transient errors (3/10/20/40/60 s pauses, under 3 min total) before showing a failure. The failure
names huggingface.co instead of the raw "network connection was lost" (which read as the user's
own internet), and offers a copyable Terminal command (Python `huggingface_hub.snapshot_download` in a private venv,
since Homebrew's Python refuses `pip --user`, into FluidAudio's own `AsrModels.defaultCacheDirectory`,
which is `Models/parakeet-tdt-0.6b-v3` with no `-coreml`); Retry
then finds the files because the cache check runs first. Policy is Foundation-only in
`Engine/ParakeetDownloadRetry.swift`, tested by `tests/download` and the network e2e
`tests/download-e2e` (real download through a connection-dropping proxy). Not done: hosting a copy of the
model on our own Cloudflare (`ModelRegistry.baseURL` supports it) for networks where no
Hugging Face path works. Revisit if reports continue after this ships.

## 2026-11-24 — A bare "Them" row is named on its own; the voice follows later

Customer report: naming a second speaker relabeled the whole transcript as that person. Cause: the newest remote line is bare "Them" until the diarizer finalizes it, and `SpeakerDiarizer.slotFromLabel` mapped bare "Them" to slot 0 always, so naming that line renamed slot 0, which already belonged to the first named person. The 2026-08-04 slot-0 mapping stays only while no slot has a label (the early first rename it was written for). Once the channel has diarized labels, a bare label is speech nobody was matched to: the transcript row passes its `Turn`, only that row takes the name, and the name is held in `unboundNames` until a diarization pass attributes the row to an unnamed slot, which is then renamed through the normal path (profile saved). A name is never bound from weak overlap at click time, because a wrong binding saves a wrong voice profile. Name inference skips bare labels once any speaker is numbered or named, for the same reason. Saved meetings get their own rename (`MeetingNotesFile.renamingSpeaker`, transcript lines only, all lines or one), since the live view model's rename is gone once another meeting starts. Not settled: whether LS-EEND separates voices on the customer's Mac; that needs their log.

Review follow-up, same day: the view model no longer sends a bare label to the diarizer at all. A bare rename before the first publish also waits in `unboundNames` and reaches the voice through the binding, because with an enrolled profile slot 0 is the enrolled person, not the new voice. Rows the user labeled one at a time are remembered by utterance id (`userLabeledRows`) and never relabeled or split, so typing an existing person's name on an unmatched row sticks. A rename on a saved meeting's page marks the file (`MeetingNotesFile.speakerRenamedPaths`); the session still in memory then applies its own later renames to the file line by line and does not write its whole transcript over the page's changes.

## 2026-11-24 — Auto release replaces a stale same-version run instead of skipping

0.37.0's release run was dispatched, then the download fix was folded into the still-untagged
0.37.0 section. Auto release saw "Release v0.37.0" already waiting and skipped, but that run was
pinned to the older commit: approving it would have shipped and tagged the old code. It took a
manual cancel plus a re-run. Now, when the waiting same-version run is on a different commit and
its `release` job hasn't started, auto-release cancels it and dispatches a fresh one on the new
commit, so the only click left is the normal approval. A run already publishing is never
cancelled (error instead); a different version in flight still fails loudly, as before.

## 2026-11-24 — Notarization attempts get a watchdog and retries

Release v0.37.0 hung for 2h: the app was notarized in 5 min, then the DMG submission stuck at
"initiating connection to the Apple notary service" with no submission id, and nothing timed it
out (`notarytool submit --wait` piped through tee). `notarize_file` in `scripts/package-release.sh`
now runs each attempt under a 35-minute watchdog (`NOTARY_ATTEMPT_LIMIT`), with `--timeout 30m` on
the wait, and retries an attempt that ends without a verdict up to `NOTARY_ATTEMPTS` (3) times.
A real Invalid/Rejected verdict still fails at once with Apple's log.

## 2026-11-26 — Fireflies import goes through Fireflies' API with a pasted key

Noah asked for a Fireflies import. Fireflies has no single-file export of every meeting (its
account export is a zip by email request, format not documented in detail), so the import reads
`api.fireflies.ai/graphql` with the user's API key. This is a new, explicit network exception:
the request goes from the Mac to Fireflies only when the user clicks Import, the key is held in
memory for that run and never stored, and nothing goes to MeetMouse. Files are ordinary sessions
written by the shared import writer with `**Imported-From:** fireflies:<id>`. Because Free/Pro
keys are limited per day, the import lists ids first (50 per request) and only downloads pages
that hold a meeting not yet imported, 10 full meetings per request; a rate limit mid-run keeps
what was imported and says to run again. Sentences are joined into speaker turns. Not verified
against a live Fireflies account: field names come from Fireflies' API docs (the docs host was
blocked in the build session, so they were checked through search results only).

## 2026-11-26 — Team space: one encrypted team page, joined by a link

A customer asked for a team license so notes are shared; Noah asked whether a centralized place
was wanted and said to build it. Decided: a team is one private page,
`meetmouse.com/t/<id>#<secret>`, on the existing share Worker. The link is the invite, the page,
and the key. From the 32-byte secret, HMAC-SHA256 derives an access token (Bearer; the server
stores its SHA-256) and the AES-GCM key for notes and the team name, so D1 holds only ciphertext.
A note is the same curated payload as a private link plus the author's name; nothing is shared
until the owner clicks Share with team on a meeting (no automatic upload, consistent with the
2026-10-20 "never post for the user" rule). Sharing again replaces the note (id derived from
member + session file). Notes expire after a year and a team holds 1000; the original always
stays on the author's Mac. Reading happens on the web page, not in the app, so teammates
can read from any device and the app needed no second notes viewer.
Trade-offs accepted: anyone holding the link can read, add and remove notes, there are no
per-member accounts or removal of one member (make a new team), and leaving is local.
A shared synced folder was the alternative; rejected because it needs every member to set up the
same Drive/Dropbox folder and gives a team license nothing to deliver.

## 2026-11-26 — Team license is honor-based: joining a team unlocks

Same model as the purchase and AppSumo codes (local, no license server). Creating a team needs
an unlocked install; joining with a valid invite (checked against the Worker) unlocks the
member's install (`UsageGate.unlockViaTeam`). No seat limit or team price is enforced in code:
those are Noah's to set, and a seat cap would need the server to count members.

## 2026-11-26 — Team license is $40 once, unlimited seats, by a team code

Noah set the price: $40, unlimited seats. This replaces "creating a team needs an unlocked
install" from earlier today. The buyer pays on meetmouse.com/team (same PayPal form as the $20
purchase) and lands on /team-thanks, which carries the team code (SHA-256 in
`UsageGate.teamCodeHash`). Entering it unlocks that Mac and sets `usage.teamLicense`, which is
what allows Create team. Teammates never see a code: joining unlocks them, with no seat count.
A $20, AppSumo or referral unlock does not allow creating a team, and joining a team does not
either. Still honor-based: the code is one shared code in a public page, and the Worker cannot
tell a licensed creator from an unlicensed one, same as every other MeetMouse unlock.

## 2026-11-26 — Team space review fixes

From a code review before release. Worker: note writes are rate-limited per client IP as well
as per team (more teams no longer buys more write capacity), the first write is an upsert, and
the daily sweep drops teams older than 90 days that hold no notes. App: a `meetmouse://team`
link looks the team up and names it in the question before joining (any web page can open such
a link); leaving or switching keeps the old membership in `team-previous.json`, so re-joining
restores the member id and shared list; deleting a meeting removes its team copy (best effort),
because its only removal control was on the deleted meeting. Fireflies: a meeting with no
transcript or summary yet is not written (it would have been marked imported and stayed empty),
a reply with both data and errors uses the data, numeric ids are accepted, speaker names are
cut to 39 characters (the transcript parser's limit), and a 429 is waited out (20 s, 4 tries)
before the run stops. Fireflies' documented limits are now 500 requests/day on Free.

## 2026-11-26 — Team sharing is on by default, with an opt-out

Noah: "Have team setting. So opt out and it's default in and make easy to add people." This
reverses, for team members only, the click-to-share choice made earlier today and the
2026-10-20 "never post for the user" rule (which still holds for private links). Joining a team
is the consent: the join question and Settings say that notes for new meetings are shared. When
a meeting's AI notes are written (live review finished, or notes generated on a saved meeting),
the app posts `MeetMouse.meetingNotesReady` and `TeamSpace.autoShare` uploads the curated notes.
Limits kept on purpose: only meetings dated after `joinedAt` (older and imported meetings are
never sent on their own), never a meeting the member took off the page (`excluded`), never the
transcript or coaching, and one toggle in Settings -> Team turns it off. A failed automatic
upload is silent; the Share with team button remains. Adding people: Settings has an
"Invite people…" share button (system share sheet) beside Copy invite link.

## 2026-11-28: The saved record gets a whole-call speaker pass; live labels are a draft

The same customer wrote back after 0.37: with two remote people named, each still gets some of the
other's lines. The naming fixes of 2026-11-24 were about which voice a name lands on; this is the
voices themselves. Live labels come from LS-EEND, a streaming model that commits within a fraction
of a second, works at 8 kHz, and by FluidAudio's own numbers is about twice as wrong as its offline
pipeline (AMI: 20.7% DER vs 10.6%, speaker error 5.9% vs 3.3%). No tuning of the streaming model
closes that. So the saved transcript no longer depends on it: `SpeakerDiarizer` keeps the audio it
was fed (16 kHz mono) and at Stop runs `OfflineDiarizerManager` (pyannote community-1 segmentation,
WeSpeaker embeddings, VBx clustering) over the whole call. `FinalSpeakerPass.relabel` maps each
cluster to the live label it shares the most speech with, one cluster per label, so names given
during the call carry over; a voice the live model never separated gets the next free slot label
and a live voice no cluster claims is dropped. The view model applies the result through the same
`applyDiarization` path (without the stale-rename remap, because a new voice may reuse a slot label
the user renamed earlier), rewrites the saved transcript, and only then writes the notes. Notes
wait at most 120 s for it; the pass still finishes and fixes the file after that.

Choices: the audio goes to a temp file, not memory (an hour is 230 MB beside Parakeet), mode 0600,
deleted when the pass ends, leftovers older than 12 h removed at launch (the temp dir is shared
with a dev build's live call). This is the first time call audio touches disk outside voice
profiles; it never leaves the Mac. Every failure (no network for the first model download, model
error, a result with under 40% of the live speech) keeps the live labels. Calls under 45 s or over
4 h skip it. FluidAudio's clustering preset is used as is; its docs say 0.7 counts speakers better
on far-field meeting-room audio, the rig prints both, and nothing here has measured real calls.
Not done: the voice clips saved as profiles still come from the live segments, so a profile can
contain a slice of someone else; re-harvesting them from the final segments is the next step for
"recognized by name next time". Live labels during the call are unchanged.

The customer quoted "Speaker 2/3" labels. Those only exist in mic-only sessions (no Screen
Recording permission, or an Apple call): one mixed stream that includes his own voice and room
echo, and no speaker snapshots at all. The final pass runs on that stream too, but the real fix
there is granting Screen Recording. Ask before assuming.

Checked: mapping and archive logic under Swift 6 on Linux; tests/session cases with a stubbed
pass. `tests/diarization` runs the real models on a scripted three-voice `say` call and scores
live vs final (CI: informational step, numbers in the job summary). Synthetic voices are easier
than a real call, so that is a floor. Not checked: any real call, an M1, a long meeting's timing.

## 2026-11-28: Automatic speaker snapshots apply names (reverses "confirmation before naming")

The customer turned on "Automatically take speaker-name screenshots" and expected names to be
picked up. They were only ever suggested (2026-10-06: "screenshots provide evidence, not proof"),
and only from six snapshots in the first 90 seconds, when most people on a group call have not
spoken yet. With the automatic preference on: a match that passes the existing evidence rules (the
same name on the highlighted tile in two snapshots at least 10 s apart while only that voice is
talking, no competing name or voice) is applied through `renameSpeaker` without a card (the
one-on-one roster rule stays a suggestion: it says who is present, not who is talking, and the
live model undercounting voices is this customer's case); after the first six, a snapshot is taken every 30 s while any
remote voice is still unnamed, up to 40 per meeting; and after the final speaker pass the
highlighted-tile sightings are matched again against the final voices. Manual (per-meeting Allow)
mode keeps six snapshots and one-tap suggestions. Cost accepted: a wrong match now also saves a
voice profile under that name; the evidence threshold is unchanged and a rename fixes both.
Images are still never stored or sent anywhere. Still requires names visible on tiles and a
speaker outline (Zoom, Meet); Teams and Slack have no adapter.

## 2026-11-28: AI notes belong to the saved file, not the live session

Customer: with a Claude account, AI notes appear automatically for some meetings only; Regenerate
always works. Two causes in the code. (1) `generateReview` dropped its result when
`reviewGenerationID` changed, which happens when the next meeting starts: back-to-back calls left
the earlier one with no notes at all. (2) One failed AI call (the CLI's 15 s auth check on a busy
Mac, a usage limit after an hour of live coaching, a network blip) left the basic recap for good.
Now a generation carries its file path: if the session moved on, finished notes are saved to that
file and unfinished ones are queued. `NotesBackfill` writes queued notes from the saved file the
way Regenerate does: 45 s and 5 min after a failure, when a later meeting ends, and 20 s after
launch; six attempts per meeting, at least 15 min apart after the first two. Never over
hand-edited notes, never a local model beside a live meeting, setup problems (CLI missing, not
signed in) are not queued because retrying cannot fix them. Not confirmed with the customer's
log which of the two causes he hit.

## 2026-11-28 (later): the final speaker pass ships off by default

`tests/diarization` ran on the macOS CI runner with the real models (three distinct `say` voices,
129 s, 38 turns): live LS-EEND found 2 voices and put 37% of speech on the wrong person; the
final pass found 2 voices and 32%. Clustering threshold 0.45 to 1.0, a speaker-count minimum and
"exactly 3" all gave the same 2 voices and 32%; step 0.1 with no minimum segment found 3 voices
but 33%. Time: 18 to 30 s for 129 s of audio on the runner (embedding about 140 ms per window),
which is minutes for an hour-long call there; unknown on a real M1 with the Neural Engine. So the
pass works end to end and is not worse, but it does not separate the third voice, and synthetic
voices may be a poor stand-in for people either way. It therefore ships behind
`FinalSpeakerPass.enabledKey` ("Re-check who said what after the call (experimental)" in
Settings -> General), default off, and no audio is archived while it is off. The multi-speaker
attribution complaint is NOT fixed by this release. Next: record or obtain a real multi-person
call with known speakers (bench/asr-corpus style, kept out of the public repo), score live vs
final on it on real hardware, and only then decide between turning the pass on, a different
embedding model, or per-speaker enrollment from the final clusters.

## 2026-11-28 (evening): real meetings in the rig; final pass on by default; live model is callhome

The scripted `say` call could not tell settings apart, so `tests/diarization` now also scores the
first 8 minutes of three AMI test meetings (four people, headset mix, hand-made RTTM; downloaded
at run time, CC BY 4.0, never committed). Share of speech on the wrong person, macOS CI runner:

| call | live dihard3 | live ami | live callhome | final pass |
|---|---|---|---|---|
| scripted, 3 voices | 37.2% | 64.7% | 33.3% | 32.3% |
| ES2004a | 46.9% | 27.6% | 30.8% | 12.3% |
| IS1009a | 42.6% | 35.1% | 35.3% | 12.6% |
| TS3003a | 31.4% | 4.6% | 7.7% | 9.4% |

So on real speech the final pass cuts wrong attribution from 31-47% to 9-13%, and it is now on by
default (`FinalSpeakerPass.isEnabled`; the Settings toggle turns it off). This reverses the
"(later)" entry above, which rested on synthetic voices only. Time was about 60 s per 8 minutes
on the runner; notes now wait up to 300 s for it, and on a longer call than that covers, notes
are written from live labels and the transcript is corrected afterwards. Real-Mac timing is still
unmeasured.

Live model: `.callhome` instead of `.dihard3`. It was better on all four calls. `.ami` was best on
the AMI meetings but it was trained on that corpus, and it collapsed the scripted call to one
voice, so it is not the pick. callhome tracks 7 speakers, dihard3 10. Caveat: three meetings and
one scripted call is a small sample, and none is a compressed Zoom/Meet stream.

## 2026-11-28: Team notes: a Private switch and a 10-minute hold (default stays shared)

A customer objected that every member's notes go to the team page. Noah keeps default-on sharing
(2026-11-26) and approved two additions. (1) A Private switch on the live meeting
(`TeamPrivateToggle`, a per-meeting UserDefaults flag the session clears at start; at save the
session posts `MeetMouse.meetingSavedPrivate` and TeamSpace adds the file to `excluded`).
(2) Finished notes no longer upload at once: `TeamMembership.hold` records `pending[file]` =
now + 10 min, the meeting page shows the countdown with Keep private / Share now, and the upload
runs when the hold ends (holds survive a restart; one whose time passed while the app was closed
shares at the next launch). Before this the only way to keep one meeting off the page was to
remove it after it had already been shared. Not done: private-by-default for one-on-ones, which
needs speaker counts we do not trust yet.

## 2026-11-29: Code review fixes on the final pass, notes retry and archive

A review of the branch found, and this commit fixes: a voice the final pass newly separated was
labeled "Them N" with N inside the diarizer's own slot range, so renaming it saved another
person's voice clip under the new name (new voices are now numbered above the diarizer's slots);
a pass longer than the notes wait was discarded because `generateReview` replaces
`reviewGenerationID` (the ended meeting is now identified by `sessionToken`); a merge the user
made was undone by the one-cluster-per-name rule (names on more than one slot may keep several
clusters); the transcript pane kept old labels after a stop-time publish (turns rebuild when not
live); a meeting whose session moved on could end with no recap (the basic recap is written to
the file at Stop, before anything waits); queued notes were not retried when a later meeting
ended and a backfill left its local model loaded (both fixed; an entry with no AI set up is
dropped); the previous meeting's pass kept running at high priority into the next meeting (now
utility priority and cancelled at the next start); archives could outlive a quit (discarded on
termination, and leftovers are judged by the writing pid, not only age); and non-16 kHz chunks
were rounded one by one, running the archive clock fast (fraction carried). Still open: a pass
cancelled by the next meeting leaves that meeting's saved transcript on live labels.

## 2026-12-02: Transcript quality against Granola: bleed at the signal, a Stop-time pass, pause-aligned windows

Noah ran one call (two guests, Mac speakers) through MeetMouse and Granola. Granola read better:
no guest sentences under "You", his own words intact, lines in order. MeetMouse only won on
telling the two guests apart. Four causes were found by reading the code; each has its own fix.

1. Out-of-order and cut lines. `splitByDiarization` returned a line's parts in place, each at its
   own start time, so `utterances` stopped being sorted, and `insertUtterance` (which assumes a
   sorted array) then put later lines in wrong places too. It also divided the words by each
   voice's share of time, which cut mid-sentence. Now the array is re-sorted after a relabel and
   the cut moves to the nearest sentence end (`TranscriptReconciler.snappedCut`), since word
   timings are not available from the recogniser as we call it.

2. Speaker bleed (this reverses the 2026-10-27 "no change without real hardware" position on a
   signal-level gate). Every existing defence works on text after transcription and loses in
   three known ways: the mic commits before the system channel has the words, bleed transcribes
   worse than the clean stream, and a mixed sentence fails the match. `BleedSuppressor` works on
   the audio with the system stream as reference: 16 ms frames, 11 bands; it learns the delay
   (envelope correlation), the bleed level per band (median mic/system ratio while the far side
   talks; head-room from the spread of the lower half, which the user's voice cannot inflate) and
   the noise floor, and silences mic frames the far side accounts for. Chosen over a real echo
   canceller because an adaptive filter needs sample-accurate alignment of two capture paths and
   can diverge on double talk; a gate cannot corrupt audio it lets through. Chosen over Apple's
   voice processing because that decision stands (it ducks the call).
   Safety rules: nothing is silenced until coupling was confirmed three times; frames pass while
   the far side is silent; the delay search does not go further back than -100 ms, because a
   remote participant's speakers returning the user's voice puts it in the system stream after
   the mic, and accepting that would silence the user; a path is dropped when the far side talks
   and the mic no longer picks it up (not on poor correlation alone, which the user talking over
   the far side also causes); kill switch `bleedSuppressor` in defaults. It is attached on every
   output route, not only built-in speakers, because route detection misses external speakers
   and the coupling test is the stronger signal.
   Cost: mic lines arrive 0.5 s later (taken off their timestamps); when both talk at once and
   the bleed is as loud as the user, about half of the user's words in that moment are silenced.
   Measured only on simulated calls (`tests/bleed`): 96 to 100% of bleed energy removed with
   synthetic and espeak voices in a small room, 88 to 98% in a very reverberant one, the user
   alone untouched in all of them. Not run on a Mac or a real call: `tests/calls-manual.md`
   scenario 9 is the check. EchoFilter, ShortEchoGate and the bleed gate stay as backstops.

3. Stop-time pass (`TranscriptReconciler.finalize`, before the save and the notes). With both
   channels complete the live rule is applied again (25% word edits against far lines within
   3 s), which removes what lost the race. A "You" line spoken mostly while the far side was
   talking is matched at 40%, and runs of 5 or more copied words are cut out of its sentences.
   Words said after the far side finished keep the strict rule: repeating something back is
   normal. A sentence split by a one-to-three-word interjection is rejoined (same speaker, first
   half unfinished, gap of 2 s or less). Retracting lines live was rejected again for the 11-10
   reason: signals and nudges have consumed them. So the live pane can still show an echo the
   saved transcript no longer has.

4. Pause-aligned Parakeet windows. FluidAudio runs windows over 15 s as several encoder chunks
   and stitches tokens at the seams; "It' msainly"-style scrambles in long answers look like a
   seam, though that is a guess from the output, not a measurement. Past 10 s a window is now
   committed up to its longest recent pause (160 ms or more) and the rest carries on; with no
   pause it grows as before and is cut at its quietest moment at 28 s instead of wherever the
   30 s cap fell. A silent remainder is discarded, not transcribed. CI does not run `tests/asr`
   (needs real hardware), so the first Mac push gate is the first WER check of this; the `long`
   case's utterance band went from 1-4 to 1-6.

Not done: custom-word biasing (a company name heard three different ways). Parakeet takes no
vocabulary; "Fix a misheard term" remains the answer.


## 2026-12-03: Team gets its own Settings tab

The first team customer could not create a team for a week after buying. The server was checked
end to end against production and works, and the code on /team-thanks is valid, so the fault is
on the Mac, in UI nobody had looked at (no Mac in any session that built it). Every instruction
said "Settings → Team" while Team was the fifth section of the General tab and Settings opened
on AI; the code row and the member row each packed a field or four buttons into one 460 pt line;
a team code pasted in the MeetMouse Unlimited window unlocked without mentioning teams. Which
one stopped him is unknown. Decision: make the instructions true instead of rewording them
everywhere (a Team tab, one field per row), remember the selected Settings tab
(`settingsTab` default) so accepting a team code can point Settings at Team, and say on the
team page what to do when "Open in MeetMouse" does nothing. Opening Settings from the URL
handler was left out: `showSettingsWindow:` is not dependable on macOS 14 and the handler has
no SwiftUI environment.


## 2026-12-11: Sync sign-in and billing (PR #95)

- **App sign-in uses a PKCE-style grant, not a session in the URL.** The emailed link's
  page redirects to `meetmouse://auth?grant=…`; the grant is worthless without the verifier
  only the app that started sign-in holds (challenge = base64url SHA-256). A custom-scheme
  URL can be read by any app that registers the scheme, so a session there would be stealable.
- **Founders' price is a stopgap list.** Nothing server-side can prove a $20 unlock or an
  AppSumo code yet (unlocks are verified on the Mac), so only addresses in the
  `FOUNDER_EMAILS` secret qualify until a proof exists. A secret, not a var: the repo is public.
- **Codes: any live code works; caps are per requester.** Accepting only the newest code let
  anyone lock a person out by asking for codes. Now every unexpired code for the address is
  accepted, each guess counts against all of them (5 each), and the send cap is 5/hour per
  address per IP bucket plus 30/hour per address against mail bombing.
- **Webhooks apply Stripe's current state.** Stripe events can arrive out of order and share
  a `created` second, so each subscription/invoice event re-fetches the subscription and
  applies that, rather than trusting payload order.
- **Sign-in email is SendFox transactional.** Our own product, Idempotency-Key = login token
  id; Resend dropped (never configured, nothing to keep).

## 2026-12-11: Mouse+Rhino Sync PR 2 (MeetMouse sync)

- **AES-GCM + HMAC/HKDF, not ChaCha20.** The web app (PR 3) must open items with WebCrypto,
  which has AES-GCM and HKDF but no ChaCha20-Poly1305. Format and vectors: header of
  `Models/SyncCore.swift`, `tests/sync`, `web-share/test/sync.test.mjs`.
- **Item ids are an HMAC of the file name** (16 bytes, base64url): stable across Macs, so the
  same meeting is one item, and the server learns nothing from them. AAD binds app + id so a
  blob can't be moved to another item.
- **Recovery key = 20 random bytes in Crockford base32** (8 groups of 4), wrapping the account
  key via HKDF-SHA256 with a random salt. The envelope is create-once on the server: a second
  Mac must ask for the recovery key instead of silently making a second key. Lost key → Start
  over (server wipes envelope + items; local files untouched).
- **Restore writes the original markdown verbatim, not via `GranolaImporter.write`.** That
  writer rebuilds a file from notes + transcript and would drop the AI review and coaching.
  Dedupe instead: same file name, or the same `**Imported-From:**` marker
  (`existingImportMarkers`), means already here. `TranscriptStore.record` indexes it.
- **Uploads follow content hashes, not just "meeting ended".** A scan every 5 minutes (and on
  notesReady) queues any session whose markdown/chat hash changed, which covers backfill,
  notes generated later and edits. The queue backs off 30 s doubling to 6 h and never gives
  up.
- **Restore never overwrites or deletes local files.** Last write wins on the server; local
  data is the user's and stays put. Remote tombstones are ignored on other Macs: deleting a
  meeting on one Mac removes it from the server, not from other Macs' disks. Confirmed after
  review (Dec 11, decided for Noah, two-way): a sync bug or a mistaken delete can never wipe
  meetings off a second Mac.
- **Private-switch meetings don't sync** (review follow-up, Dec 11, decided for Noah,
  two-way; reverses "Private meetings DO sync"). A meeting the team Private switch or Keep
  private marked (`TeamSpace.isPrivate`) is never uploaded or backfilled, and one made private
  after it synced is deleted from the server on the next scan. "Private" should mean it stays
  on this Mac; Settings → Sync says so.
- **The Keychain key carries the fingerprint of its envelope** (`syncKeyFingerprint`). On
  setup and before every sync pass the Mac compares it with the server's envelope; a mismatch
  (Start over on another Mac, or another account) drops the key and ledger and asks for the
  recovery key, instead of sealing meetings nobody else can open. One extra GET per pass.
- **The unconfirmed recovery key stays in Keychain until "I saved it"**, so quitting before
  Done shows the same key again rather than turning Sync on with a key nobody wrote down. Same
  device-only protection as the account key it unwraps, so nothing is weakened.
- **R2 objects are one per write, keyed by the write's seq**, and D1 writes are conditional on
  the version read (409 on a lost race, the app retries). A PUT and a DELETE racing can no
  longer leave a live row with no bytes, and no two writes share an object.
- **Scans skip files whose .md and chat size+date are unchanged** (stored in the ledger);
  only changed files are read and hashed every 5 minutes.
- **Sync Keychain items are AfterFirstUnlockThisDeviceOnly**, so uploads continue while the
  screen is locked; never synchronizable.
- **Sync web app lives on its own origin, app.meetmouse.com** (PR 3 review, Dec 11; reverses
  the earlier "meetmouse.com/app" call, Noah's decision). meetmouse.com also serves the share
  pages (/p/, /t/), which render user content; one XSS there, on the same origin, could read
  the web app's IndexedDB (the items key, usable even though non-extractable) and ride its
  session cookie. On its own origin neither is reachable. The session cookie is host-only on
  app.meetmouse.com and ignored on meetmouse.com (`cookie: true` verify is refused there);
  app.meetmouse.com answers only the page, its assets and /api/auth|me|billing|sync,
  /auth/*, /billing/* (404 otherwise); meetmouse.com/app 301s there (the fragment survives).
  Web sign-in links and web Checkout/portal returns use APP_BASE_URL. Declared in
  wrangler.toml as a Custom Domain (Cloudflare creates DNS + cert on deploy). The Macs keep
  calling meetmouse.com/api/*.
- **The browser holds only the items key, never the account or recovery key.** It can decrypt
  items but can't open the envelope or derive item IDs, so a stolen browser profile can't
  re-key anything. Imported non-extractable into IndexedDB; Lock/Sign out delete it.
- **Mac → browser pairing is one-time** (PR 3 review, Dec 11; replaces "the items key in
  the fragment"). The old link kept the permanent items key in browser history and history
  sync for good. Now the Mac seals the items key under a fresh 32-byte secret
  (HKDF "meetmouse-sync-pairing-v1", AES-GCM, vector in tests/sync + test/app.test.mjs),
  parks it at `POST /api/sync/pairings`, and the link/QR is
  `app.meetmouse.com/#pair=<id>.<secret>`. `GET /api/sync/pairings/<id>` hands the sealed bytes
  out once, to the same account, within 10 minutes (max 10 open per account, swept daily).
  The server alone can't open them; the secret alone opens nothing once used. A new pairing
  in an already-unlocked tab drops the old key and checks the new one against the account.
- **Lapse time comes from the move out of active/trialing/past_due, stored as
  `subscriptions.lapsed_at`** (migration 0006), not `updated_at`, which any later webhook
  (metadata, a late cancel note) moved, extending the 30-day read window. Old rows fall back
  to period end + grace. `incomplete`/`incomplete_expired` (never paid) get no read window.
- **The paywall offers the trial only when `/api/me.trial_available`** (no subscription ever
  on the account), matching Checkout, which gives one trial per account.
- **Web sign-in returns an HttpOnly cookie (`cookie: true` on verify), refused cross-origin**
  so script on the page never sees the session token and another site can't log a visitor
  into the attacker's account (login CSRF).

## 2026-12-11 — Sync: no envelope = wait, never create (Rhino port review)

- **A missing envelope mid-sync stops Sync; it never creates one.** A 404 from
  `/api/sync/key` is usually another Mac's Start over between its DELETE and its PUT. The old
  `keyStillCurrent` called `continueSetup`, which made a new envelope + recovery key, so the
  Mac that started over got a 409 and was asked for a key it never saw. Now `SyncKeyCheck`
  (SyncCore) decides: `.missing` → stage `.resetElsewhere` + persisted `syncResetElsewhere`;
  `.replaced` → straight to `.enterRecoveryKey`. While the flag is set, `continueSetup` with
  no envelope shows `.resetElsewhere` instead of creating one; only "Set up again from this
  Mac…" (with a confirm), Start over here, a new envelope appearing, or signing in with a
  different email clears it. Same fix as Rhino 4c6e381.
- **In-flight upload/delete ledger race not ported.** Here a delete that arrives during a
  first upload is lost from the queue, but the next scan queues a delete for any tracked file
  gone from disk, so it self-heals within one pass. Rhino needed the `uploading` marker
  because its scan can't tell a delete from retention.

## 2026-12-11: Sync PR 5, Teams folded into Sync

- **Team spaces stay as they are; Sync adds an account layer on top.** Same `teams` /
  `team_notes` tables, same /t/ pages and `/api/teams` routes, same secret-derived crypto.
  A Sync account's team is the old team plus a sealed `kind: "team"` sync item holding the
  secret, so a new Mac and the web app (which only ever has the items key) can read it.
- **Web reads go through `/api/sync/teams/...`, not `/api/teams`.** The app origin
  authenticates with the session cookie, so the team token moves to `X-Team-Access`, and
  the route can check Sync read access (402) server-side. No team content on meetmouse.com
  share pages.
- **Join doesn't need Sync.** Joining by link still works on any Mac (the Team tab must keep
  working without Sync); reading the team on the web is what needs Sync.
- **Create:** Sync accounts create via `POST /api/sync/teams` while Sync is writable; the old
  account-free `/api/teams/create` stays open for good (Noah, Dec 11): team-license holders
  without Sync, or whose Sync lapsed, keep creating teams with it. `TEAMS_LEGACY_CREATE =
  "closed"` remains only as an emergency switch; nothing plans to flip it. The Mac picks Sync
  create only when `isWritable` (on and not paused), else the license path
  (`TeamService.CreateRoute`); no writable Sync and no license, no Create button.
- **Free year for old team seats is a comp grant, not a Stripe coupon.** `sync_grants` row per
  account, one year from the claim, `TEAM_GRANT_SEATS` (25) per team. `effectiveSubscription`
  merges it with Stripe: an entitled real subscription wins; an expired grant reads as
  canceled at `until` with no grace (so the 30-day read window counts from then). No card
  needed, nothing to cancel. A claim never answers "free until" a past date: an account whose
  year is over gets 410.
- **Eligibility can't depend on closing legacy create** (it has no license check, so anyone
  can mint teams). Migration 0007 snapshots `team_grant_teams`: teams that existed and had at
  least one shared note at the moment it runs; that moment is the cutoff, so it's never later
  than the deploy (apply 0007 before deploying the Worker). Teams made later are never
  eligible, however they were made, and a snapshot survives notes expiring or being removed.
  The server doesn't record membership or who shared which note (notes are opaque, and
  joining is just holding the secret), so per-member proof isn't possible: the bound is
  had-notes-before-cutoff + the per-team seat cap + one grant per account. The seat cap is
  one conditional `INSERT … SELECT … WHERE count < seats`, so racing claims can't overshoot.
  Residual: anyone who mints teams with notes before the migration runs gets them listed.
- **Team item bookkeeping on the Mac is `SyncTeamState` (SyncCore.swift, tested in
  tests/sync).** A switch puts the new item, then deletes the old; a failed delete stays in
  `pendingDeletes` and is retried every pass (the stored `itemID` moves to the new team right
  away, because a tombstone for the stored id means "left elsewhere"). A team item from
  another Mac that this Mac can't take yet (it's on another team, or the pass stopped) is
  remembered as `candidate` and adopted on a later pass once this Mac has no team, so it's
  never skipped for good when the cursor moves past it. A candidate equal to a team this Mac
  just left is not re-adopted.
- **One team per account, membership follows the account.** Leave on one Mac deletes the item;
  other Macs see the tombstone and leave too. A Mac that is already on another team never gets
  switched by a synced item; a Mac with no team adopts the newest unadopted one (`candidate`). Adopted
  memberships set `joinedAt` to now, so only new meetings auto-share from that Mac.


## 2026-12-14: Recovery and accuracy work from the app audit

* Checkpoint a live transcript, including pending words, to a private Application Support
  directory after speech starts and every 30 seconds thereafter. Atomic writes on a serial
  queue keep the previous snapshot readable. A separate file lock protects calls in another
  running copy of MeetMouse. Recovered transcripts appear in Meetings at launch and stay
  private. The normal Quit path asks before stopping and saves synchronously. This protects
  text without extending audio retention or putting live drafts in search, AI or team queues.
* Delay question and interruption checks while the system channel is voiced or has pending
  text. Other signals and the transcript keep updating. For corrective questions, ignore
  listener checks and err toward silence when a long reply gives a direct answer, a concrete
  detail or uses the question's subject. The demo now demonstrates an actual diversion.
* Team cleanup listens to the transcript store's successful delete notification so both
  screens behave alike. Persist the remote ID before removal and wait for any outstanding
  upload first. The Worker accepts repeated deletes, so a missed response is safe to retry.
* Start the AI request alongside offline diarization. Show early results as read-only drafts
  and regenerate only if the displayed transcript changes. This may cost a second request
  to the selected provider. The saved basic recap stays available until publication. After
  the existing five-minute timeout, cancel a late pass to keep notes and speakers consistent.

## 2026-12-29: Dictations tab in the Sync web app

- **Same key, other app name.** Both apps seal under one items key, with the app name in the AAD, so the
  browser opens Rhino's items with the key it already has. No Worker change.
- **Loaded only when opened.** Dictations are one small item each and can run to thousands, so they are
  fetched the first time the tab opens, not with the meetings. Rows are drawn 200 at a time.
- **A Rhino-only account opens on Dictations.** With no meetings and no team, the first load checks for
  dictations and goes there instead of showing an empty Meetings list.
- **One web app, named for both.** The page is branded "Mouse+Rhino Sync" and rhinovoice.app/app redirects
  to app.meetmouse.com. A second origin would mean a second session, key and deploy for the same data.

## 2026-12-29: Sync trial is 30 days with no card

- **Noah's call:** let people just use it. Was 14 days with a card up front.
- **Stripe still runs the trial.** Checkout with `payment_method_collection=if_required` and
  `missing_payment_method=cancel`: no card at day 30 means canceled, never billed, and the existing webhook
  stops uploads and opens the 30-day read window. No timer of our own to get wrong.
- **One trial per account.** Many trials will now end unpaid, so both Mac apps read `/api/me.trial_available`
  and say "Restart Sync … starting today" instead of offering a trial Checkout won't give.
